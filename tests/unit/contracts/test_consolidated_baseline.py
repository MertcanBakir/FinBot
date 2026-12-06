"""Contracts for the current consolidated Supabase migration chain."""
from tests.conftest import REPO_ROOT

MIGRATIONS = REPO_ROOT / 'supabase' / 'migrations'
BASELINE = MIGRATIONS / '20261204182623_consolidated_baseline.sql'


def test_migration_chain_starts_with_consolidated_baseline():
    files = sorted(MIGRATIONS.glob('*.sql'))
    assert files[0] == BASELINE
    versions = [path.name.split('_', 1)[0] for path in files]
    assert len(versions) == len(set(versions))


def test_current_snapshot_migrations_capture_daily_and_remove_hourly():
    daily = (MIGRATIONS / '20261206082944_daily_snapshot_at_0030.sql').read_text()
    removal = (MIGRATIONS / '20261206083028_remove_hourly_portfolio_snapshots.sql').read_text()
    assert 'FUNCTION "private"."build_daily_portfolio_snapshot"' in daily
    assert 'v_cutoff := clock_timestamp()' in daily
    assert "v_local_time >= time '00:30'" in daily
    assert "v_local_time < time '02:00'" in daily
    assert "'reused',true" in daily
    assert 'portfolio_snapshot_not_captured' in daily
    assert "cron.unschedule(jobid)" in removal
    assert "lucrari-portfolio-chart-snapshots" in removal
    assert 'DROP FUNCTION IF EXISTS private.capture_portfolio_chart_snapshots()' in removal
