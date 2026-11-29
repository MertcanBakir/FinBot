
from tests.conftest import REPO_ROOT

ROOT = REPO_ROOT


def test_snapshot_migration_documents_modified_dietz_and_snapshot_fx_convention():
    migration = (
        ROOT / "supabase/migrations/20260825008000_portfolio_snapshot_engine.sql"
    ).read_text()
    assert "Daily Modified Dietz return" in migration
    assert "translated at snapshot FX" in migration
    assert "get_portfolio_position_summary_at" in migration
    assert "price_is_stale" in migration
