import re

from tests.conftest import REPO_ROOT

ROOT = REPO_ROOT
MIGRATIONS = ROOT / "supabase" / "migrations"
MIGRATION = MIGRATIONS / "20260831000000_portfolio_activity_rpc.sql"
SQL_TEST = ROOT / "tests" / "sql" / "portfolio_activity_rpc_test.sql"


SIGNATURE = (
    "public.get_my_portfolio_activity("
    "uuid,integer,text,text,timestamp with time zone,"
    "timestamp with time zone,text,uuid)"
)


def _sql() -> str:
    return MIGRATION.read_text(encoding="utf-8")














def test_portfolio_activity_real_sql_acceptance_suite_is_present():
    content = SQL_TEST.read_text(encoding="utf-8").lower()

    required_markers = (
        "set local role anon;",
        "set local role authenticated;",
        "portfolio_activity_authentication_required",
        "portfolio_activity_not_found_or_access_denied",
        "portfolio_activity_incomplete_cursor",
        "portfolio_activity_invalid_cursor_source",
        "collected_activity_ids",
        "inactive instrument history",
        "user b cannot access a's portfolio",
        "has_table_privilege",
        "has_function_privilege",
        "pg_get_functiondef",
        "rollback;",
    )
    for marker in required_markers:
        assert marker in content
