import re

from tests.conftest import REPO_ROOT

ROOT = REPO_ROOT
MIGRATIONS = ROOT / "supabase" / "migrations"
MIGRATION = MIGRATIONS / "20260830000000_user_watchlist_rpc.sql"
SQL_TEST = ROOT / "tests" / "sql" / "user_watchlist_rpc_test.sql"


def _sql() -> str:
    return MIGRATION.read_text(encoding="utf-8")










def test_watchlist_real_sql_acceptance_suite_is_present():
    content = SQL_TEST.read_text(encoding="utf-8")
    normalized = content.lower()

    required_markers = (
        "set local role anon;",
        "set local role authenticated;",
        "watchlist_authentication_required",
        "watchlist_instrument_inactive",
        "public.get_my_watchlist(20, 0)",
        "public.get_my_watchlist(20, 20)",
        "public.reset_my_investments(",
        "has_table_privilege",
        "has_function_privilege",
        "rollback;",
    )
    for marker in required_markers:
        assert marker.lower() in normalized

    assert "earnings_events" in content
    assert "pg_get_functiondef" in content
