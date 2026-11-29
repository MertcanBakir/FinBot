"""Fiscal calendar parser rejects malformed rows and accepts semantic headers."""

from unittest.mock import AsyncMock

import pytest

from app.models.earnings import KapEarningsFetchMetrics
from app.providers.earnings.kap_provider import (
    KapEarningsProvider,
    parse_kap_financial_calendar_html,
)


@pytest.mark.parametrize(("fragment", "expected"), [
    ("", "Empty disclosureBody"),
    ("<p>No calendar</p>", "No <table>"),
    ("<table><tr><td>Other</td></tr></table>", "Unrecognized table"),
])
def test_missing_fiscal_structure_fails_closed(fragment, expected):
    result = parse_kap_financial_calendar_html(fragment)
    assert result.parser_failed
    assert expected in result.warnings[0]


HEADER = "<tr><th>Period Beginning</th><th>Period Ending</th><th>Planned</th></tr>"


@pytest.mark.parametrize(("start", "end", "period"), [
    ("01/01/2026", "31/03/2026", "Q1"),
    ("01/04/2026", "30/06/2026", "Q2"),
    ("01/07/2026", "30/09/2026", "Q3"),
    ("01/01/2026", "31/12/2026", "FY"),
])
def test_semantic_header_infers_period_without_taxonomy(start, end, period):
    result = parse_kap_financial_calendar_html(
        f"<table>{HEADER}<tr><td>{start}</td><td>{end}</td><td>20/08/2026</td></tr></table>"
    )
    assert not result.parser_failed
    assert result.rows[0]["fiscal_period"] == period
    assert result.rows[0]["planned_date"] == "2026-08-20"


@pytest.mark.parametrize(("start", "end", "planned", "failed"), [
    ("", "", "", False),
    ("01/01/2026", "31/03/2026", "", False),
    ("", "31/03/2026", "20/08/2026", True),
    ("01/01/2026", "", "20/08/2026", True),
    ("31/02/2026", "31/03/2026", "20/08/2026", True),
])
def test_missing_or_invalid_period_fields_are_handled(start, end, planned, failed):
    result = parse_kap_financial_calendar_html(
        f'<table class="financial-calender">'
        f'<tr class="oda_FirstQuarter data-input-row"><td>oda_FirstQuarter</td>'
        f'<td>{start}</td><td>{end}</td><td>{planned}</td></tr></table>'
    )
    assert result.parser_failed is failed
    if failed:
        assert result.warnings
    elif planned:
        assert result.rows


@pytest.mark.asyncio
async def test_adaptive_partition_excludes_saturated_leaf_and_preserves_completed_oid():
    provider = KapEarningsProvider()
    responses = [list({"id": i} for i in range(2000)), [{"id": 1}], None]
    provider._http_request = AsyncMock(side_effect=responses)
    metrics = KapEarningsFetchMetrics()
    result = await provider._fetch_by_criteria_partitioned(
        None, ["oid"], "2026-08-17", "2026-08-18", metrics,
    )
    assert result.completed_oids == {"oid"}
    assert result.incomplete_oids == {"oid"}
    assert len(result.envelopes) == 1
    assert result.envelopes[0].query_from == "2026-08-17"


@pytest.mark.asyncio
async def test_single_day_multiple_oid_partition_isolated_by_member():
    provider = KapEarningsProvider()
    provider._http_request = AsyncMock(side_effect=[list(range(2000)), [], list(range(2000))])
    result = await provider._fetch_by_criteria_partitioned(
        None, ["first", "second"], "2026-08-17", "2026-08-17", KapEarningsFetchMetrics(),
    )
    assert result.completed_oids == {"first"}
    assert result.saturated_oids == {"second"}
    assert result.envelopes == []
