from contextlib import contextmanager
from types import SimpleNamespace
from unittest.mock import MagicMock

import pytest

from app.lambda_handlers import memory_evaluation


@pytest.fixture
def connection(monkeypatch):
    conn = MagicMock()
    conn.cursor.return_value.__enter__.return_value.fetchone.return_value = (True,)

    @contextmanager
    def factory():
        yield conn

    monkeypatch.setattr(memory_evaluation, "get_db_connection", factory)
    return conn


def test_scheduled_memory_uses_tracked_lambda_context(monkeypatch, connection):
    job = MagicMock(return_value=SimpleNamespace(status="success"))
    monkeypatch.setattr(memory_evaluation, "execute_tracked_job", job)
    monkeypatch.setenv("MEMORY_EVALUATION_JOB_MODE", "apply-db")
    event = {
        "source": "finbot.scheduler",
        "schedule_arn": "arn:aws:scheduler:eu-west-1:123:schedule/default/memory-evaluation",
        "scheduled_time": "2026-11-28T21:30:00Z",
    }
    assert memory_evaluation.lambda_handler(event, None) == {
        "status": "success",
        "dry_run": False,
    }
    assert job.call_args.kwargs["dry_run"] is False
    assert job.call_args.kwargs["run_context"].trigger_type == "scheduled"
    assert job.call_args.kwargs["run_context"].execution_platform == "aws_lambda"


def test_manual_dry_run_and_invalid_live_request(monkeypatch, connection):
    job = MagicMock(return_value=SimpleNamespace(status="success"))
    monkeypatch.setattr(memory_evaluation, "execute_tracked_job", job)
    monkeypatch.delenv("MEMORY_EVALUATION_JOB_MODE", raising=False)
    assert memory_evaluation.lambda_handler({}, None)["dry_run"] is True
    monkeypatch.setenv("MEMORY_EVALUATION_JOB_MODE", "apply-db")
    with pytest.raises(ValueError, match="request_id"):
        memory_evaluation.lambda_handler({}, None)
