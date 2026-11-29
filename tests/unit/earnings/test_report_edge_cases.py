"""Email change descriptions preserve dates, sessions, and multiple schedules."""

from datetime import date, datetime

import pytest

from app.models.earnings_refresh import (
    EarningsEventChangeDetail,
    NasdaqScheduleSnapshot,
)
from app.services.earnings.earnings_refresh_report import (
    _format_friendly_added,
    _format_friendly_changed,
    _format_friendly_removed,
    format_turkish_date,
    format_turkish_date_short,
    format_turkish_time,
    humanize_session,
)


@pytest.mark.parametrize("formatter", [format_turkish_date, format_turkish_date_short])
def test_date_display_handles_empty_invalid_and_real_inputs(formatter):
    assert formatter(None) == ""
    assert formatter("not-a-date") == "not-a-date"
    assert formatter(date(2026, 8, 17)).startswith("17 Ağustos")
    assert formatter(datetime(2026, 8, 17, 12)).startswith("17 Ağustos")
    assert formatter("2026-08-17T12:30:00").startswith("17 Ağustos")
    assert format_turkish_time("broken") == ""
    assert humanize_session(None) == ""


@pytest.mark.parametrize("formatter,kind", [
    (_format_friendly_added, "added"),
    (_format_friendly_changed, "changed"),
    (_format_friendly_removed, "removed"),
])
def test_bist_change_description_with_and_without_period(formatter, kind):
    with_period = EarningsEventChangeDetail(market="BIST100", change_type=kind, symbol="THYAO",
                                              fiscal_period="Q2", fiscal_year=2026,
                                              old_date="2026-08-17", new_date="2026-08-18")
    without_period = with_period.model_copy(update={"fiscal_period": None, "fiscal_year": None,
                                              "old_date": None, "new_date": None})
    assert "Q2 2026" in formatter(with_period)["text_line"]
    assert formatter(without_period)["text_line"].startswith("THYAO")
    assert formatter(without_period)["badge"] == ""


@pytest.mark.parametrize("formatter,kind", [
    (_format_friendly_added, "added"),
    (_format_friendly_changed, "changed"),
    (_format_friendly_removed, "removed"),
])
def test_nasdaq_change_description_handles_missing_date_and_session(formatter, kind):
    detail = EarningsEventChangeDetail(market="NASDAQ100", change_type=kind, symbol="AAPL",
                                        old_date="2026-08-17", new_date="2026-08-18",
                                        old_session="pre_market", new_session="after_hours", session="pre_market")
    assert "AAPL" in formatter(detail)["text_line"]
    empty = detail.model_copy(update={"old_date": None, "new_date": None,
                                       "old_session": None, "new_session": None, "session": None})
    assert formatter(empty)["symbol"] == "AAPL"


def test_nasdaq_multiple_schedules_include_each_old_and_new_session():
    detail = EarningsEventChangeDetail(
        market="NASDAQ100", change_type="changed", symbol="AAPL",
        old_schedules=[NasdaqScheduleSnapshot(earnings_date="2026-08-17", session="pre_market"),
                       NasdaqScheduleSnapshot(earnings_date="2026-08-18")],
        new_schedules=[NasdaqScheduleSnapshot(earnings_date="2026-08-19", session="after_hours"),
                       NasdaqScheduleSnapshot(earnings_date="2026-08-20")],
    )
    result = _format_friendly_changed(detail)
    assert result["is_multiple_schedule"]
    assert len(result["old_schedule_lines"]) == 2
    assert len(result["new_schedule_lines"]) == 2
    assert "Önce:" in result["text_line"] and "Sonra:" in result["text_line"]


@pytest.mark.parametrize("suffix", [" (added)", " (removed)", " (aged out)"])
def test_legacy_change_strings_strip_suffix_and_normalize_arrow(suffix):
    assert _format_friendly_added("AAPL" + suffix)["symbol"] == "AAPL"
    assert _format_friendly_removed("AAPL" + suffix)["symbol"] == "AAPL"
    assert _format_friendly_changed("AAPL -> MSFT" + suffix)["symbol"] == "AAPL → MSFT"
