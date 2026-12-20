"""Opt-in tests using the existing disposable PostgreSQL 17 fixture."""

import os
from datetime import UTC, datetime
from uuid import uuid4

import psycopg
import pytest

from app.repositories.memory_evaluation_repository import LeaseLost, Repository
from tests.conftest import REPO_ROOT
from tests.integration.test_daily_snapshot_postgres import CONNECT, cluster  # noqa: F401

pytestmark = pytest.mark.skipif(
    os.getenv("RUN_MEMORY_POSTGRES") != "1", reason="Opt-in memory PostgreSQL"
)
MIGRATIONS = REPO_ROOT / "supabase/migrations"


def migration(name):
    return next(MIGRATIONS.glob("*_" + name + ".sql")).read_text()


@pytest.fixture(scope="module")
def database(cluster):  # noqa: F811
    baseline = migration("consolidated_baseline")
    start = baseline.index('CREATE TABLE IF NOT EXISTS "analysis_backend"."memory"')
    memory = baseline[start : baseline.index(";", start) + 1]
    with CONNECT(**cluster, autocommit=True) as conn:
        conn.execute(
            """
            CREATE ROLE anon; CREATE ROLE authenticated; CREATE ROLE lucrari_analysis_backend;
            CREATE SCHEMA auth; CREATE SCHEMA analysis_backend; CREATE SCHEMA jobs;
            CREATE TABLE auth.users (id uuid primary key);
            CREATE TABLE analysis_backend.jobs(user_id uuid,id uuid,status text,request jsonb,unique(user_id,id));
            CREATE TABLE analysis_backend.schema_revision(revision int);
            INSERT INTO analysis_backend.schema_revision VALUES (2);
            CREATE TABLE jobs.refresh_runs(operation_type text CONSTRAINT refresh_runs_operation_type_check CHECK(operation_type='prices_sync'));
        """
            + memory
            + """
            ALTER TABLE analysis_backend.memory ADD PRIMARY KEY(analysis_id),
               ADD FOREIGN KEY(user_id,analysis_id) REFERENCES analysis_backend.jobs(user_id,id);
            ALTER TABLE analysis_backend.memory ENABLE ROW LEVEL SECURITY;
        """,
            prepare=False,
        )
        conn.execute(migration("mobile_system_health_expansion"), prepare=False)
        for _ in range(2):
            conn.execute(migration("central_memory"), prepare=False)
            conn.execute(migration("memory_evaluation"), prepare=False)
            conn.execute(migration("memory_evaluation_due_index"), prepare=False)
        for _ in range(2):
            conn.execute(migration("memory_evaluator_rls"), prepare=False)
        assert conn.execute(
            "select not has_table_privilege('authenticated','analysis_backend.trader_evaluations','UPDATE')"
        ).fetchone()[0]
        conn.execute(
            "insert into jobs.refresh_runs values ('prices_sync'),('memory_evaluation')"
        )
        with pytest.raises(psycopg.Error), conn.transaction():
            conn.execute(
                "alter table analysis_backend.memory drop column research_rating"
            )
            conn.execute(migration("memory_evaluation"), prepare=False)
    return cluster


def insert(conn, source, status="PENDING"):
    uid, aid = uuid4(), uuid4()
    conn.execute("INSERT INTO auth.users VALUES (%s)", (uid,))
    if source == "mobile":
        conn.execute(
            "INSERT INTO analysis_backend.jobs VALUES (%s,%s,'success','{}')",
            (uid, aid),
        )
    conn.execute(
        """INSERT INTO analysis_backend.memory
        (user_id,analysis_id,ticker,analysis_date,created_at,decision,source,job_id,analysis_horizon,
        target_trading_days,finbotagents_version,status,evaluation_due_date,next_evaluation_at)
        VALUES (%s,%s,'MSFT',current_date-60,now()-interval '60 days','{}',%s,%s,'short_1m',21,'1.2.0',%s,current_date-1,now()-interval '1 day')""",
        (uid, aid, source, aid if source == "mobile" else None, status),
    )
    conn.execute(
        """INSERT INTO analysis_backend.trader_evaluations
        (user_id,analysis_id,action,execution_status,price_status,created_at)
        VALUES (%s,%s,'Hold','wait','no_trade',now())""",
        (uid, aid),
    )
    return aid


def test_fencing_and_rollback(database):
    with (
        CONNECT(**database, autocommit=True) as conn,
        CONNECT(**database, autocommit=True) as other,
    ):
        aid = insert(conn, "cli")
        mobile = insert(conn, "mobile")
        for status in ("LEGACY", "EXCLUDED"):
            insert(conn, "cli", status)
        repo = Repository(conn)
        now = datetime.now(UTC)
        rows = next(repo.batches(now, None, False))
        assert {r["analysis_id"] for r in rows} == {aid, mobile}
        row = next(repo.batches(now, aid, False))[0]
        token, _ = repo.claim(row, now, False)
        with pytest.raises(LeaseLost):
            Repository(other).claim(row, now, False)
        conn.execute(
            "UPDATE analysis_backend.memory SET evaluation_until=now()-interval '1 minute' WHERE analysis_id=%s",
            (aid,),
        )
        renewed = next(repo.batches(now, aid, False))[0]
        fresh, _ = Repository(other).claim(renewed, now, False)
        result = {"evaluation_result": "NO_TRADE"}
        with pytest.raises(LeaseLost):
            repo.finish(row, token, {"outcome": {}}, result)
        with pytest.raises(psycopg.errors.NotNullViolation):
            repo.finish(
                row, fresh, {"outcome": {}, "evaluation_attempts": None}, result
            )
        assert (
            conn.execute(
                "SELECT count(*) FROM analysis_backend.trader_evaluations WHERE evaluated_at IS NOT NULL"
            ).fetchone()[0]
            == 0
        )
        repo.finish(row, fresh, {"outcome": {}}, result)
        assert not list(repo.batches(now, aid, False))
        assert conn.execute(
            "SELECT analysis_id FROM analysis_backend.trader_evaluations WHERE evaluated_at IS NOT NULL"
        ).fetchall() == [(aid,)]
        assert (
            conn.execute(
                "SELECT count(*) FROM analysis_backend.analysis_stats"
            ).fetchone()[0]
            == 0
        )


def test_failed_only(database):
    with CONNECT(**database, autocommit=True) as conn:
        repo = Repository(conn)
        aid = insert(conn, "cli", "FAILED")
        now = datetime.now(UTC)
        assert not list(repo.batches(now, aid, False))
        row = next(repo.batches(now, aid, True))[0]
        token, _ = repo.claim(row, now, True)
        repo.finish(row, token, {"outcome": {}})
        assert not list(repo.batches(now, aid, True))


def test_concurrent_claims_and_completed_immutability(database):
    from concurrent.futures import ThreadPoolExecutor
    from threading import Barrier

    with CONNECT(**database, autocommit=True) as conn:
        aid = insert(conn, "cli")
        row = next(Repository(conn).batches(datetime.now(UTC), aid, False))[0]
    barrier = Barrier(2)

    def claim():
        with CONNECT(**database, autocommit=True) as conn:
            barrier.wait(timeout=5)
            try:
                return Repository(conn).claim(row, datetime.now(UTC), False)[0]
            except LeaseLost:
                return None

    with ThreadPoolExecutor(max_workers=2) as pool:
        tokens = list(pool.map(lambda _: claim(), range(2)))
    assert sum(t is not None for t in tokens) == 1
    with CONNECT(**database, autocommit=True) as conn:
        repo = Repository(conn)
        token = next(t for t in tokens if t is not None)
        repo.finish(row, token, {"outcome": {}}, {"evaluation_result": "NO_TRADE"})
        with pytest.raises(LeaseLost):
            repo.finish(row, token, {"outcome": {}}, {"evaluation_result": "FAILURE"})


def test_real_data_error_rolls_back_trader(database):
    with CONNECT(**database, autocommit=True) as conn:
        aid = insert(conn, "cli")
        repo = Repository(conn)
        row = next(repo.batches(datetime.now(UTC), aid, False))[0]
        token, _ = repo.claim(row, datetime.now(UTC), False)
        with pytest.raises(psycopg.DataError):
            repo.finish(
                row,
                token,
                {"outcome": {}, "stock_return_pct": "not numeric"},
                {"evaluation_result": "NO_TRADE"},
            )
        assert (
            conn.execute(
                "SELECT evaluated_at FROM analysis_backend.trader_evaluations WHERE analysis_id=%s",
                (aid,),
            ).fetchone()[0]
            is None
        )
        assert (
            conn.execute(
                "SELECT status FROM analysis_backend.memory WHERE analysis_id=%s",
                (aid,),
            ).fetchone()[0]
            == "EVALUATING"
        )
        repo.finish(
            row,
            token,
            {"status": "FAILED", "last_evaluation_code": "RECORD_DATA_ERROR"},
        )
        assert (
            conn.execute(
                "SELECT status FROM analysis_backend.memory WHERE analysis_id=%s",
                (aid,),
            ).fetchone()[0]
            == "FAILED"
        )


def test_real_transient_lock_then_schedule_succeeds(database):
    from datetime import timedelta

    import psycopg.errors

    with (
        CONNECT(**database, autocommit=True) as conn,
        CONNECT(**database, autocommit=True) as blocker,
    ):
        aid = insert(conn, "cli")
        repo = Repository(conn)
        row = next(repo.batches(datetime.now(UTC), aid, False))[0]
        due = row["evaluation_due_date"]
        ready = row["next_evaluation_at"]
        with blocker.transaction():
            blocker.execute(
                "SELECT 1 FROM analysis_backend.memory WHERE analysis_id=%s FOR UPDATE",
                (aid,),
            )
            with pytest.raises(psycopg.errors.LockNotAvailable):
                repo.schedule(row, due, ready + timedelta(minutes=1))
        repo.schedule(row, due, ready + timedelta(minutes=1))
        assert conn.execute(
            "SELECT next_evaluation_at FROM analysis_backend.memory WHERE analysis_id=%s",
            (aid,),
        ).fetchone()[0] == ready + timedelta(minutes=1)


def test_mobile_role_cannot_write_memory(database):
    with CONNECT(**database, autocommit=True) as conn:
        with conn.transaction():
            conn.execute("SET LOCAL ROLE authenticated")
            with (
                pytest.raises(psycopg.errors.InsufficientPrivilege),
                conn.transaction(),
            ):
                conn.execute("UPDATE analysis_backend.memory SET status='FAILED'")


def test_completed_rows_are_not_mutable_by_evaluator(database):
    with CONNECT(**database, autocommit=True) as conn:
        aid = insert(conn, "cli")
        repo = Repository(conn)
        row = next(repo.batches(datetime.now(UTC), aid, False))[0]
        token, _ = repo.claim(row, datetime.now(UTC), False)
        repo.finish(row, token, {"outcome": {}}, {"evaluation_result": "NO_TRADE"})
        with conn.transaction():
            conn.execute("SET LOCAL ROLE finbot_memory_evaluator")
            result = conn.execute(
                "UPDATE analysis_backend.memory SET evaluation_summary='changed' WHERE analysis_id=%s",
                (aid,),
            )
            assert result.rowcount == 0
            result = conn.execute(
                "UPDATE analysis_backend.trader_evaluations SET evaluation_result='FAILURE' WHERE analysis_id=%s",
                (aid,),
            )
            assert result.rowcount == 0
        assert (
            conn.execute(
                "SELECT evaluation_result FROM analysis_backend.trader_evaluations WHERE analysis_id=%s",
                (aid,),
            ).fetchone()[0]
            == "NO_TRADE"
        )
