"""Daily refresh for the two monthly inflation comparison indices."""

import argparse
import logging
import os
from contextlib import nullcontext
from datetime import datetime, timezone

import httpx

from app.core.database import get_db_connection
from app.models.job_tracking import JobRunSpecification
from app.providers.inflation import TUIK_GENERAL_CPI_KEY, fetch_tr_cpi, fetch_us_cpi
from app.repositories.inflation_benchmark_repository import save_monthly_indices
from app.services.job_tracking.adapters.inflation_adapter import InflationResultAdapter
from app.services.job_tracking.notification.policy import JobNotificationRule
from app.services.job_tracking.notification.renderer import (
    InflationBenchmarkEmailRenderer,
)
from app.services.job_tracking.runner import TrackedJobRunner

logger = logging.getLogger(__name__)


def run_job(*, apply_db=False, client=None, connection_factory=get_db_connection, today=None):
    today = today or datetime.now(timezone.utc).date()
    outcomes = {}
    with (nullcontext(client) if client is not None else httpx.Client(timeout=25, follow_redirects=False)) as http:
        providers = (
            ("US_CPI", "BLS", "1982-84=100", lambda: fetch_us_cpi(http, max(2020, today.year - 9), today.year)),
            ("TR_CPI", "TUIK", "2025=100", lambda: fetch_tr_cpi(
                http, os.environ.get("TUIK_API_KEY", ""),
                os.environ.get("TUIK_CPI_SERIES_KEY", TUIK_GENERAL_CPI_KEY), "2020-01",
            )),
        )
        for code, provider, base, fetch in providers:
            try:
                observations = fetch()
                if any(month > today.replace(day=1) for month, _ in observations):
                    raise ValueError("Future CPI reference month")
                count = 0
                if apply_db:
                    with connection_factory() as conn:
                        with conn.transaction():
                            count = save_monthly_indices(conn, code, provider, base, observations)
                outcomes[code] = {"status": "success", "observations": len(observations), "writes": count}
            except Exception as exc:
                logger.error("Inflation benchmark %s failed (error_type=%s)", code, type(exc).__name__)
                outcomes[code] = {"status": "failed", "observations": 0, "writes": 0, "error_type": type(exc).__name__}
    return outcomes


def main():
    parser = argparse.ArgumentParser(description="Refresh US and TR monthly CPI indices")
    parser.add_argument("--apply-db", action="store_true")
    parser.add_argument("--no-email", action="store_true")
    args = parser.parse_args()
    runner = TrackedJobRunner(
        spec=JobRunSpecification(job_name="inflation_benchmark_job", operation_type="prices_sync", scope="ECONOMIC"),
        adapter=InflationResultAdapter(),
        renderer=InflationBenchmarkEmailRenderer(),
        notification_rule=JobNotificationRule.ALERT_ON_PARTIAL_OR_FAILED,
    )
    outcomes = runner.run(
        lambda _ctx: run_job(apply_db=args.apply_db),
        dry_run=not args.apply_db,
        no_email=args.no_email,
    )
    for code, outcome in outcomes.items():
        print(f"{code}: {outcome['status']}, observations={outcome['observations']}, writes={outcome['writes']}")
    raise SystemExit(1 if any(item["status"] != "success" for item in outcomes.values()) else 0)


if __name__ == "__main__":
    main()
