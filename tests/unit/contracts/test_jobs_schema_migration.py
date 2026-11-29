"""Contracts for the operational schema move after historical migrations."""
from pathlib import Path

from app.core.database import EXPECTED_TABLES
from app.repositories import (
    job_tracking_repository,
    lambda_execution_repository,
    refresh_repository,
)
from tests.conftest import REPO_ROOT

ROOT = REPO_ROOT
MIGRATION = ROOT / "supabase/migrations/20261128145444_consolidate_job_tracking_schema.sql"
TABLES = (
    ("public", "refresh_runs"),
    ("public", "provider_run_results"),
    ("public", "data_providers"),
    ("private", "job_execution_keys"),
    ("private", "lambda_job_leases"),
)


def test_migration_moves_and_protects_all_five_tables():
    sql = MIGRATION.read_text()
    assert "CREATE SCHEMA IF NOT EXISTS jobs;" in sql
    assert "REVOKE ALL ON SCHEMA jobs FROM PUBLIC, anon, authenticated;" in sql
    assert "GRANT USAGE ON SCHEMA jobs TO service_role;" in sql
    for source, table in TABLES:
        assert f"ALTER TABLE {source}.{table} SET SCHEMA jobs;" in sql
        assert f"ALTER TABLE jobs.{table} ENABLE ROW LEVEL SECURITY;" in sql
        assert f"jobs.{table}" in sql.split("GRANT SELECT, INSERT, UPDATE, DELETE ON", 1)[1].split("TO service_role;", 1)[0]
    assert "jobs.refresh_runs'::regclass" in sql
    assert "jobs.data_providers'::regclass" in sql


def test_current_callers_and_seed_use_jobs_schema():
    for module in (job_tracking_repository, lambda_execution_repository, refresh_repository):
        content = Path(module.__file__).read_text()
        for source, table in TABLES:
            assert f"{source}.{table}" not in content
    assert {"jobs.refresh_runs", "jobs.provider_run_results", "jobs.data_providers"} <= set(EXPECTED_TABLES)
    assert "INSERT INTO jobs.data_providers" in (ROOT / "supabase/seed.sql").read_text()
    assert "FROM jobs.data_providers" in (ROOT / "scripts/export_reference_seed.py").read_text()


def test_all_live_rpc_readers_are_rewritten_without_changing_security_modes():
    sql = MIGRATION.read_text()
    for signature in (
        "public.get_mobile_system_health()",
        "public.notification_worker_start_tracking(timestamptz,integer)",
        "public.notification_worker_finish_tracking(uuid,timestamptz,text,jsonb,text)",
        "notifications.earnings_source_fresh(date,timestamptz)",
    ):
        assert f"'{signature}'" in sql
    assert "pg_catalog.pg_get_functiondef(function_oid)" in sql
    assert "pg_catalog.replace(definition, 'public.refresh_runs', 'jobs.refresh_runs')" in sql
