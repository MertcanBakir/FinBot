"""Translate the monthly CPI job into shared tracking records."""

from datetime import datetime, timezone

from app.models.job_tracking import JobRunOutcome, ProviderRunOutcome
from app.services.job_tracking.adapters.base import JobResultAdapter


class InflationResultAdapter(JobResultAdapter[dict]):
    def to_outcome(self, result: dict) -> JobRunOutcome:
        failed = [code for code, value in result.items() if value["status"] == "failed"]
        writes = sum(value["writes"] for value in result.values())
        status = "failed" if len(failed) == len(result) else "partial" if failed else "success"
        return JobRunOutcome(
            status=status,
            sync_action="failed_no_write" if status == "failed" else "partial_update" if failed else "updated" if writes else "no_op",
            finished_at=datetime.now(timezone.utc),
            warnings=[f"{code} CPI kaynağı güncellenemedi." for code in failed],
            metrics={"database_writes": writes, "providers_failed": len(failed)},
            provider_outcomes=[
                ProviderRunOutcome(
                    provider_code="BLS" if code == "US_CPI" else "TUIK",
                    scope="ECONOMIC",
                    status=value["status"],
                    structure_validated=value["status"] == "success",
                    observed_count=value["observations"],
                    candidate_count=value["observations"],
                    metrics={"series_code": code, "database_writes": value["writes"]},
                )
                for code, value in result.items()
            ],
        )
