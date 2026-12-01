from datetime import date, datetime, timezone
from decimal import Decimal
from unittest.mock import MagicMock

import pandas as pd
import pytest

from app.repositories.market_benchmark_repository import save_completed_closes
from app.services.prices.market_benchmarks import (
    capture_benchmark,
    completed_session_date,
    fetch_completed_closes,
)


def test_nasdaq_only_accepts_completed_session_and_rejects_evolving_bar():
    before = datetime(2026, 12, 1, 21, 5, tzinfo=timezone.utc)
    after = datetime(2026, 12, 1, 21, 15, tzinfo=timezone.utc)
    assert completed_session_date("NASDAQ100", before) == date(2026, 11, 30)
    assert completed_session_date("NASDAQ100", after) == date(2026, 12, 1)
    frame = pd.DataFrame({"Close": [101, 102, 103]}, index=pd.to_datetime(["2026-11-27", "2026-11-30", "2026-12-01"]))
    assert fetch_completed_closes("NASDAQ100", before, download=lambda *a, **k: frame) == [
        (date(2026, 11, 27), Decimal("101")), (date(2026, 11, 30), Decimal("102"))
    ]


def test_fx_excludes_current_utc_date_and_invalid_values():
    frame = pd.DataFrame({"Close": [40.2, float("nan"), 40.4]}, index=pd.to_datetime(["2026-11-27", "2026-11-30", "2026-12-01"]))
    assert fetch_completed_closes("USDTRY", datetime(2026, 12, 1, 14, tzinfo=timezone.utc), download=lambda *a, **k: frame) == [
        (date(2026, 11, 27), Decimal("40.2"))
    ]


def test_bist_holiday_does_not_create_a_synthetic_date():
    frame = pd.DataFrame({"Close": [10000, 10020]}, index=pd.to_datetime(["2026-11-27", "2026-11-30"]))
    assert fetch_completed_closes("BIST100", datetime(2026, 12, 1, 6, tzinfo=timezone.utc), download=lambda *a, **k: frame) == [
        (date(2026, 11, 27), Decimal("10000")), (date(2026, 11, 30), Decimal("10020"))
    ]


def test_missing_final_index_close_is_reported_after_session():
    frame = pd.DataFrame({"Close": [25000]}, index=pd.to_datetime(["2026-11-30"]))
    with pytest.raises(ValueError, match="not available"):
        fetch_completed_closes("NASDAQ100", datetime(2026, 12, 1, 21, 15, tzinfo=timezone.utc), download=lambda *a, **k: frame)


def test_daily_close_upsert_is_idempotent_and_scoped_to_benchmark_table():
    conn = MagicMock()
    cursor = conn.cursor.return_value.__enter__.return_value
    cursor.rowcount = 1
    assert save_completed_closes(conn, "NASDAQ100", "USD", [(date(2026, 11, 30), Decimal("25000"))]) == 1
    query, parameters = cursor.execute.call_args.args
    assert "public.market_benchmark_daily" in query
    assert "on conflict (series_code, price_date) do nothing" in query
    assert parameters[:2] == ("NASDAQ100", date(2026, 11, 30))
    assert parameters[-1] == "USD"


def test_capture_fetches_and_writes_inside_a_transaction():
    conn = MagicMock()
    conn.__enter__.return_value = conn
    conn.transaction.return_value.__enter__.return_value = conn
    cursor = conn.cursor.return_value.__enter__.return_value
    cursor.rowcount = 1
    frame = pd.DataFrame({"Close": [40.2, 40.4]}, index=pd.to_datetime(["2026-11-30", "2026-12-01"]))
    count = capture_benchmark(
        "USDTRY", lambda: conn, now=datetime(2026, 12, 1, 14, tzinfo=timezone.utc),
        download=lambda *a, **k: frame,
    )
    assert count == 1
    conn.transaction.assert_called_once()
    assert cursor.execute.call_args.args[1][1] == date(2026, 11, 30)


@pytest.mark.parametrize("bad", [0, -2, float("inf")])
def test_invalid_close_is_not_written(bad):
    frame = pd.DataFrame({"Close": [bad]}, index=pd.to_datetime(["2026-11-30"]))
    assert fetch_completed_closes("USDTRY", datetime(2026, 12, 1, tzinfo=timezone.utc), download=lambda *a, **k: frame) == []
