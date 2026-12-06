import ast
import re
from pathlib import Path
from typing import Set

from tests.conftest import REPO_ROOT, TESTS_ROOT

MIGRATIONS_DIR = REPO_ROOT / "supabase" / "migrations"
MIGRATION_FILE = MIGRATIONS_DIR / "20261123071952_remove_morning_closing_jobs.sql"
SQL_TEST_FILE = TESTS_ROOT / "sql" / "mobile_system_health_rpc_test.sql"
JOBS_DIR = REPO_ROOT / "app" / "jobs"

EXPECTED_13_COLUMNS = [
    ("job_code", "text"),
    ("category", "text"),
    ("display_name", "text"),
    ("sort_order", "integer"),
    ("execution_status", "text"),
    ("health_status", "text"),
    ("last_started_at", "timestamp with time zone"),
    ("last_finished_at", "timestamp with time zone"),
    ("last_success_at", "timestamp with time zone"),
    ("duration_seconds", "numeric"),
    ("is_overdue", "boolean"),
    ("message_code", "text"),
    ("checked_at", "timestamp with time zone"),
]

FORBIDDEN_OUTPUT_COLUMNS = [
    "job_name",
    "last_status",
    "last_sync_action",
    "last_warnings",
    "last_error",
    "fresh_event_count",
    "final_event_count",
    "github_run_id",
    "notification_status",
]


def extract_job_names_from_source(job_dir: Path) -> Set[str]:
    """Inspect Python AST of all job files in app/jobs/ to extract actual JobRunSpecification.job_name arguments."""
    from app.core import job_names as jn
    job_names = set()
    for py_file in job_dir.glob("*.py"):
        if py_file.name.startswith("__"):
            continue
        tree = ast.parse(py_file.read_text(encoding="utf-8"), filename=str(py_file))
        for node in ast.walk(tree):
            if isinstance(node, ast.Call):
                for keyword in node.keywords:
                    if keyword.arg == "job_name":
                        if isinstance(keyword.value, ast.Constant):
                            job_names.add(keyword.value.value)
                        elif isinstance(keyword.value, ast.Name):
                            val = getattr(jn, keyword.value.id, None)
                            if val:
                                job_names.add(val)
    return job_names


def extract_catalog_job_names_from_sql(sql_content: str) -> Set[str]:
    """Extract all job_name strings from the SQL job_catalog CTE VALUES block."""
    matches = re.findall(r"\(\s*'([a-z0-9_]+)'::text\s*,\s*'([A-Z0-9_]+)'::text", sql_content)
    return {m[0] for m in matches}










def test_sql_acceptance_test_file_rigor():
    """Verify SQL test file contains role switching, error catching, and discriminative test blocks."""
    assert SQL_TEST_FILE.exists()
    content = SQL_TEST_FILE.read_text(encoding="utf-8")

    assert "SET LOCAL ROLE anon;" in content
    assert "SET LOCAL ROLE authenticated;" in content
    assert "RESET ROLE;" in content
    assert "insufficient_privilege" in content
    assert "authentication_required" in content
    assert "aclexplode" in content
    assert "ORDER BY a.attnum" in content
    assert "ROLLBACK;" in content
