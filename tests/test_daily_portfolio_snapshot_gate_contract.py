from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def test_notification_gate_uses_completed_matching_lambda_snapshot_run():
    migration = (
        ROOT / "supabase/migrations/20261128213712_daily_portfolio_after_snapshot.sql"
    ).read_text()
    assert "public.notification_worker_prepare(timestamptz,uuid,text)" in migration
    assert "from jobs.refresh_runs r" in migration
    assert "r.execution_platform = 'aws_lambda'" in migration
    assert "r.status in ('success', 'partial')" in migration
    assert "r.finished_at <= p_now" in migration
    assert "r.metrics ->> 'snapshot_date' = v_snapshot_day::text" in migration
    assert "r.metrics ->> 'dry_run' = 'false'" in migration
    assert "pg_catalog.replace(v_definition, v_old, v_new)" in migration
