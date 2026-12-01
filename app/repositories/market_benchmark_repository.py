"""Persistence for the fixed daily comparison series."""

from datetime import date
from decimal import Decimal


def save_completed_closes(conn, series_code: str, currency: str, closes: list[tuple[date, Decimal]]) -> int:
    """Insert absent dates only; a historical close is not replaced by a later quote."""
    if not closes:
        return 0
    with conn.cursor() as cursor:
        count = 0
        for day, value in closes:
            cursor.execute(
                """insert into public.market_benchmark_daily
                   (series_code, price_date, close_value, currency, provider_code)
                   values (%s, %s, %s, %s, 'YAHOO_FINANCE')
                   on conflict (series_code, price_date) do nothing""",
                (series_code, day, value, currency),
            )
            count += max(cursor.rowcount, 0)
    return count
