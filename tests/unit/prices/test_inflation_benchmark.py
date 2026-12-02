import sys
from datetime import date
from decimal import Decimal, InvalidOperation
from unittest.mock import MagicMock

import httpx
import pytest

from app.jobs.inflation_benchmark_job import main, run_job
from app.providers.inflation import TUIK_GENERAL_CPI_KEY, fetch_tr_cpi, fetch_us_cpi
from app.repositories.inflation_benchmark_repository import save_monthly_indices
from app.services.job_tracking.adapters.inflation_adapter import InflationResultAdapter
from app.services.job_tracking.notification.policy import JobNotificationRule
from app.services.job_tracking.notification.renderer import (
    InflationBenchmarkEmailRenderer,
)


def test_bls_monthly_only_and_series_validation():
    def handler(request):
        assert request.url.path.endswith("/v1/timeseries/data/")
        return httpx.Response(200, json={"status": "REQUEST_SUCCEEDED", "Results": {"series": [
            {"seriesID": "CUUR0000SA0", "data": [
                {"year": "2026", "period": "M02", "value": "320.5"},
                {"year": "2025", "period": "M10", "value": "-", "footnotes": [{"code": "X", "text": "Unavailable"}]},
                {"year": "2026", "period": "M13", "value": "321"},
            ]}
        ]}})

    with httpx.Client(transport=httpx.MockTransport(handler)) as client:
        assert fetch_us_cpi(client, 2025, 2026) == [(date(2026, 2, 1), Decimal("320.5"))]


def test_bls_rejects_unexplained_non_numeric_month():
    payload = {"status": "REQUEST_SUCCEEDED", "Results": {"series": [
        {"seriesID": "CUUR0000SA0", "data": [{"year": "2026", "period": "M02", "value": "bad"}]}
    ]}}
    with httpx.Client(transport=httpx.MockTransport(lambda _: httpx.Response(200, json=payload))) as client:
        with pytest.raises(InvalidOperation):
            fetch_us_cpi(client, 2025, 2026)


def test_tuik_token_and_single_monthly_series():
    xml = f'''<message:GenericData xmlns:message="http://www.sdmx.org/resources/sdmxml/schemas/v2_1/message" xmlns:generic="http://www.sdmx.org/resources/sdmxml/schemas/v2_1/data/generic"><message:DataSet><generic:Series><generic:SeriesKey>{''.join(f'<generic:Value id="D{i}" value="{value}"/>' for i, value in enumerate(TUIK_GENERAL_CPI_KEY.split('.')))}</generic:SeriesKey><generic:Obs><generic:ObsDimension value="2026-01"/><generic:ObsValue value="110.25"/></generic:Obs></generic:Series></message:DataSet></message:GenericData>'''

    def handler(request):
        if request.url.path.endswith("/token"):
            assert b"api_key=example" in request.content
            return httpx.Response(200, json={"access_token": "token"})
        assert request.headers["Authorization"] == "Bearer token"
        assert request.url.path.endswith("/" + TUIK_GENERAL_CPI_KEY)
        return httpx.Response(200, text=xml)

    with httpx.Client(transport=httpx.MockTransport(handler)) as client:
        assert fetch_tr_cpi(client, "example", TUIK_GENERAL_CPI_KEY, "2025-01") == [
            (date(2026, 1, 1), Decimal("110.25"))
        ]


def test_tuik_rejects_multiple_series_or_missing_key():
    with httpx.Client(trust_env=False) as client:
        with pytest.raises(ValueError, match="missing"):
            fetch_tr_cpi(client, "", "", "2025-01")

    def handler(request):
        if request.url.path.endswith("/token"):
            return httpx.Response(200, json={"access_token": "token"})
        return httpx.Response(200, text='<message:GenericData xmlns:message="http://www.sdmx.org/resources/sdmxml/schemas/v2_1/message"/>')

    with httpx.Client(transport=httpx.MockTransport(handler)) as client:
        with pytest.raises(ValueError, match="ambiguous"):
            fetch_tr_cpi(client, "key", TUIK_GENERAL_CPI_KEY, "2025-01")


def test_repository_uses_upsert_preserving_first_observed_at():
    conn = MagicMock()
    cursor = conn.cursor.return_value.__enter__.return_value
    cursor.rowcount = 1
    assert save_monthly_indices(conn, "US_CPI", "BLS", "1982-84=100", [(date(2026, 1, 1), Decimal("320"))]) == 1
    sql = cursor.executemany.call_args.args[0]
    assert "on conflict" in sql and "first_observed_at" not in sql
    assert cursor.executemany.call_args.args[1] == [("US_CPI", date(2026, 1, 1), Decimal("320"), "1982-84=100", "BLS")]


def test_job_reports_independent_source_failures(monkeypatch):
    monkeypatch.setattr("app.jobs.inflation_benchmark_job.fetch_us_cpi", lambda *_: [(date(2026, 1, 1), Decimal("320"))])
    monkeypatch.setattr("app.jobs.inflation_benchmark_job.fetch_tr_cpi", lambda *_: (_ for _ in ()).throw(ValueError("secret")))
    with httpx.Client(trust_env=False) as client:
        result = run_job(client=client, today=date(2026, 12, 1))
    assert result["US_CPI"]["status"] == "success"
    assert result["TR_CPI"]["status"] == "failed"
    assert result["TR_CPI"]["error_type"] == "ValueError"


def test_inflation_tracking_reports_partial_and_both_providers():
    result = InflationResultAdapter().to_outcome({
        "US_CPI": {"status": "success", "observations": 3, "writes": 1},
        "TR_CPI": {"status": "failed", "observations": 0, "writes": 0},
    })
    assert result.status == "partial"
    assert {item.provider_code for item in result.provider_outcomes} == {"BLS", "TUIK"}


@pytest.mark.parametrize("args,dry_run,no_email", [([], True, False), (["--apply-db"], False, False), (["--apply-db", "--no-email"], False, True)])
def test_main_uses_tracked_runner_for_both_modes(monkeypatch, args, dry_run, no_email):
    runner = MagicMock()
    runner.run.return_value = {
        code: {"status": "success", "observations": 1, "writes": 0}
        for code in ("US_CPI", "TR_CPI")
    }
    factory = MagicMock(return_value=runner)
    monkeypatch.setattr("app.jobs.inflation_benchmark_job.TrackedJobRunner", factory)
    monkeypatch.setattr(sys, "argv", ["inflation_benchmark_job", *args])
    with pytest.raises(SystemExit) as exit_info:
        main()
    assert exit_info.value.code == 0
    assert runner.run.call_args.kwargs == {"dry_run": dry_run, "no_email": no_email}
    assert isinstance(factory.call_args.kwargs["renderer"], InflationBenchmarkEmailRenderer)
    assert factory.call_args.kwargs["notification_rule"] == JobNotificationRule.ALERT_ON_PARTIAL_OR_FAILED


def test_inflation_alert_renderer_uses_only_safe_outcomes():
    subject, body, html = InflationBenchmarkEmailRenderer().render({
        "US_CPI": {"status": "success", "observations": 2, "writes": 1},
        "TR_CPI": {"status": "failed", "observations": 0, "writes": 0},
    })
    assert "Kısmi güncelleme" in subject
    assert "Türkiye TÜFE (TÜİK): FAILED" in body
    assert html is not None and 'width="600"' in html
    assert "Kaynak Sonuçları" in html and "Türkiye TÜFE" in html


def test_inflation_email_escapes_error_details():
    _, body, rendered = InflationBenchmarkEmailRenderer().render({
        "US_CPI": {"status": "failed", "observations": 0, "writes": 0, "error_type": "<unsafe>"},
        "TR_CPI": {"status": "success", "observations": 82, "writes": 0},
    })
    assert "<unsafe>" in body
    assert "&lt;unsafe&gt;" in rendered
    assert "<unsafe>" not in rendered
