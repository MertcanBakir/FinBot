"""Lambda entry point for the daily memory evaluation job."""

from app.core.database import get_db_connection
from app.jobs.memory_evaluation_job import execute_tracked_job
from app.lambda_handlers.common import run_tracked_lambda_job


def lambda_handler(event, context):
    return run_tracked_lambda_job(
        event,
        job_name="memory_evaluation_job",
        mode_name="MEMORY_EVALUATION_JOB_MODE",
        busy_message="Memory evaluation job is already running; retry later",
        failure_message="Memory evaluation job failed; inspect the job logs.",
        connection_factory=get_db_connection,
        execute_job=lambda **kw: execute_tracked_job(
            remaining_ms=getattr(context, "get_remaining_time_in_millis", None), **kw
        ),
        lambda_context=context,
    )
