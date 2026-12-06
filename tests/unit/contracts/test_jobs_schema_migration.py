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
TABLES = (
    ("public", "refresh_runs"),
    ("public", "provider_run_results"),
    ("public", "data_providers"),
    ("private", "job_execution_keys"),
    ("private", "lambda_job_leases"),
)




def test_current_callers_and_seed_use_jobs_schema():
    for module in (job_tracking_repository, lambda_execution_repository, refresh_repository):
        content = Path(module.__file__).read_text()
        for source, table in TABLES:
            assert f"{source}.{table}" not in content
    assert {"jobs.refresh_runs", "jobs.provider_run_results", "jobs.data_providers"} <= set(EXPECTED_TABLES)
    assert "INSERT INTO jobs.data_providers" in (ROOT / "supabase/seed.sql").read_text()
    assert "FROM jobs.data_providers" in (ROOT / "scripts/export_reference_seed.py").read_text()
