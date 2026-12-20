import argparse
import json
from collections import Counter
from datetime import UTC, datetime
from time import monotonic
from uuid import UUID

from app.core.database import get_db_connection
from app.models.job_tracking import JobRunOutcome, JobRunSpecification
from app.repositories.memory_evaluation_repository import Repository
from app.services.job_tracking.adapters.base import JobResultAdapter
from app.services.job_tracking.notification.policy import JobNotificationRule
from app.services.job_tracking.notification.renderer import JobEmailRenderer
from app.services.job_tracking.runner import TrackedJobRunner
from app.services.memory_evaluation.market import Yahoo
from app.services.memory_evaluation.run import process
from app.services.notifications.email_service import EmailService


class Adapter(JobResultAdapter[JobRunOutcome]):
    def to_outcome(self, result):
        return result


class Renderer(JobEmailRenderer[JobRunOutcome]):
    def render(self, result):
        return (
            f"FinBot | Analiz Performans Değerlendirmesi | {result.status}",
            json.dumps(result.metrics, indent=2),
            None,
        )


def outcome(metrics, dry):
    errors = (
        metrics["retry"]
        + metrics["failed"]
        + metrics["status_save_failed"]
        + metrics["planning_deferred"]
    )
    status = "success"
    if errors and not metrics["completed"]:
        status = "failed"
    elif (
        errors or metrics["remaining"] or metrics["lost"] or metrics["scan_incomplete"]
    ):
        status = "partial"
    writes = bool(metrics["planned"] + metrics["completed"] + errors) and not dry
    action = (
        "dry_run"
        if dry
        else "partial_update"
        if status != "success" and writes
        else "updated"
        if writes
        else "no_op"
    )
    return JobRunOutcome(
        status=status,
        sync_action=action,
        metrics=dict(metrics, database_write_executed=writes, dry_run=dry),
        error="EVALUATION_ERRORS" if errors else None,
    )


def execute_tracked_job(
    *,
    dry_run=True,
    no_email=False,
    analysis_id=None,
    retry_failed=False,
    email_service=None,
    db_connection_factory=None,
    run_context=None,
    remaining_ms=None,
):
    if retry_failed and (not analysis_id or dry_run):
        raise ValueError("--retry-failed requires --analysis-id and --apply-db")
    factory = db_connection_factory or get_db_connection
    runner = TrackedJobRunner(
        spec=JobRunSpecification(
            job_name="memory_evaluation_job",
            operation_type="memory_evaluation",
            scope="ANALYSIS_MEMORY",
        ),
        adapter=Adapter(),
        renderer=Renderer(),
        notification_rule=JobNotificationRule.ALERT_ON_PARTIAL_OR_FAILED,
        email_service=email_service or EmailService(),
        db_connection_factory=factory,
    )

    def execute(_ctx):
        now = datetime.now(UTC)
        start = monotonic()

        def expired():
            return remaining_ms is not None and remaining_ms() < 45000

        provider = Yahoo(now, expired)
        metrics = Counter()
        try:
            with factory() as conn:
                metrics = process(
                    Repository(conn),
                    provider,
                    now,
                    dry_run,
                    analysis_id,
                    retry_failed,
                    expired,
                    metrics=metrics,
                )
            result = outcome(metrics, dry_run)
        except Exception:
            # Do not pass driver errors or provider payloads to tracking or mail.
            metrics["unique_symbols"] = len(metrics.pop("_symbols", set()))
            result = JobRunOutcome(
                status="partial" if metrics["completed"] else "failed",
                sync_action="partial_update"
                if metrics["completed"]
                else "write_failed",
                error="JOB_INFRASTRUCTURE",
                metrics={
                    **metrics,
                    "provider_requests": provider.requests,
                    "provider_retries": provider.retries,
                    "provider_cache_hits": provider.cache_hits,
                    "provider_exhausted_symbols": provider.exhausted,
                    "error_JOB_INFRASTRUCTURE": 1,
                },
            )
        result = result.model_copy(update={"duration_seconds": monotonic() - start})
        result.metrics["duration_seconds"] = result.duration_seconds
        return result

    return runner.run(execute, dry_run=dry_run, no_email=no_email, context=run_context)


def main():
    parser = argparse.ArgumentParser()
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--dry-run", action="store_true")
    modes.add_argument("--apply-db", action="store_true")
    parser.add_argument("--no-email", action="store_true")
    parser.add_argument("--analysis-id", type=UUID)
    parser.add_argument("--retry-failed", action="store_true")
    args = parser.parse_args()
    if args.retry_failed and not (args.analysis_id and args.apply_db):
        parser.error("--retry-failed requires --analysis-id and --apply-db")
    result = execute_tracked_job(
        dry_run=not args.apply_db,
        analysis_id=args.analysis_id,
        retry_failed=args.retry_failed,
        no_email=args.no_email,
    )
    print(result.model_dump_json())
    if result.status == "failed":
        raise SystemExit(1)


if __name__ == "__main__":
    main()
