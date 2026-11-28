"""Lambda entry point for the daily portfolio snapshot job."""

from app.core.database import get_db_connection
from app.jobs.portfolio_snapshots_job import execute_tracked_job
from app.lambda_handlers.common import run_tracked_lambda_job


def lambda_handler(event, context):
    return run_tracked_lambda_job(
        event,
        job_name="portfolio_snapshots_job",
        mode_name="PORTFOLIO_SNAPSHOTS_JOB_MODE",
        busy_message="Portfolio snapshot job is already running; retry later",
        failure_message="Portfolio snapshot job failed; inspect the job logs.",
        connection_factory=get_db_connection,
        execute_job=execute_tracked_job,
        lambda_context=context,
    )
