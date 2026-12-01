"""Fetch finalized daily Yahoo closes for the three fixed comparison series."""

from datetime import date, datetime, timedelta, timezone
from decimal import Decimal, InvalidOperation
from typing import Optional

import pandas as pd
import yfinance as yf

from app.repositories.market_benchmark_repository import save_completed_closes

SERIES = {
    "BIST100": ("XU100.IS", "TRY", "XIST"),
    "NASDAQ100": ("^NDX", "USD", "NASDAQ"),
    "USDTRY": ("TRY=X", "TRY", None),
}


def completed_session_date(series_code: str, now: datetime) -> Optional[date]:
    """Choose the latest session whose close is safely behind the current time."""
    if now.tzinfo is None:
        now = now.replace(tzinfo=timezone.utc)
    now = now.astimezone(timezone.utc)
    calendar_name = SERIES[series_code][2]
    if calendar_name is None:
        # Yahoo FX daily candles use UTC dates; never save today's evolving candle.
        return now.date() - timedelta(days=1)
    import pandas_market_calendars as mcal

    sessions = mcal.get_calendar(calendar_name).schedule(
        start_date=(now - timedelta(days=10)).date(), end_date=now.date()
    )
    closed = sessions[sessions["market_close"] + pd.Timedelta(minutes=10) <= now]
    return closed.index[-1].date() if not closed.empty else None


def fetch_completed_closes(series_code: str, now: datetime, *, download=None) -> list[tuple[date, Decimal]]:
    ticker = SERIES[series_code][0]
    frame = (download or yf.download)(
        ticker, period="10d", interval="1d", auto_adjust=False,
        actions=False, progress=False, threads=False,
    )
    if not isinstance(frame, pd.DataFrame) or frame.empty:
        raise ValueError("Benchmark daily response is empty")
    columns = [col for col in frame.columns if (str(col).upper() == "CLOSE" or
               isinstance(col, tuple) and any(str(part).upper() == "CLOSE" for part in col))]
    if len(columns) != 1:
        raise ValueError("Benchmark daily close is ambiguous")
    cutoff = completed_session_date(series_code, now)
    if cutoff is None:
        return []
    closes = {}
    for stamp, raw in frame[columns[0]].items():
        day = pd.Timestamp(stamp).date()
        if day > cutoff:
            continue
        try:
            value = Decimal(str(raw))
        except (InvalidOperation, ValueError, TypeError):
            continue
        if value.is_finite() and value > 0:
            closes[day] = value
    if series_code != "USDTRY" and cutoff == now.astimezone(timezone.utc).date() and cutoff not in closes:
        raise ValueError("Current session benchmark close is not available yet")
    return sorted(closes.items())


def capture_benchmark(series_code: str, connection_factory, *, now: Optional[datetime] = None, download=None) -> int:
    now = now or datetime.now(timezone.utc)
    closes = fetch_completed_closes(series_code, now, download=download)
    with connection_factory() as conn:
        with conn.transaction():
            return save_completed_closes(conn, series_code, SERIES[series_code][1], closes)
