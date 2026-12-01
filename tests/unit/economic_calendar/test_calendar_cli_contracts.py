from datetime import date
from zoneinfo import ZoneInfo

import pytest

from app.jobs.earnings_refresh_job import parse_cli_args as earnings_args
from app.jobs.economic_calendar_refresh_job import (
    _parse_istanbul_date,
)
from app.jobs.economic_calendar_refresh_job import (
    parse_cli_args as economic_args,
)
from tests.conftest import REPO_ROOT


@pytest.mark.parametrize("parse", [economic_args, earnings_args])
def test_calendar_cli_requires_explicit_apply_for_writes(parse):
    assert parse([]).apply_db is False
    assert parse(["--dry-run"]).apply_db is False
    assert parse(["--apply-db"]).apply_db is True
    with pytest.raises(SystemExit):
        parse(["--apply-db", "--dry-run"])


def test_scheduled_workflows_explicitly_apply_database():
    for workflow in ("economic-calendar-refresh-daily.yml", "earnings-refresh-daily.yml"):
        content = (REPO_ROOT / ".github/workflows" / workflow).read_text()
        assert "--apply-db" in content
    economic = (REPO_ROOT / ".github/workflows/economic-calendar-refresh-daily.yml").read_text()
    assert "pip install -r requirements/jobs/economic-calendar.txt" in economic


def test_istanbul_date_handles_offsets_and_invalid_inputs():
    tz = ZoneInfo("Europe/Istanbul")
    assert _parse_istanbul_date("2026-08-31T22:30:00+00:00", tz) == date(2026, 9, 1)
    assert _parse_istanbul_date("2026-09-01T01:30:00", tz) == date(2026, 9, 1)
    assert _parse_istanbul_date("invalid", tz) is None
