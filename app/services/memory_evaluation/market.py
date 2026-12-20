"""Final session boundaries and Yahoo daily bars. No database state."""

import re
from dataclasses import dataclass
from datetime import UTC, date, datetime, time, timedelta
from decimal import Decimal as D
from functools import lru_cache
from zoneinfo import ZoneInfo

import pandas_market_calendars as calendars
import requests

HORIZONS = {"short_1m": (21, 2), "medium_3m": (63, 5), "long_12m": (252, 10)}
ZONES = {
    "NASDAQ": ZoneInfo("America/New_York"),
    "XIST": ZoneInfo("Europe/Istanbul"),
    "crypto": UTC,
}
DAY = timedelta(days=1)


class Problem(Exception):
    def __init__(self, code, permanent=False):
        self.code = code
        self.permanent = permanent
        super().__init__(code)


class SeriesProblem(Problem):
    def __init__(self, key, problem, retryable):
        super().__init__(problem.code, problem.permanent)
        self.key = key
        self.retryable = retryable


@dataclass(frozen=True)
class Bar:
    day: date
    open: D
    high: D
    low: D
    close: D
    adjusted: D
    dividend: D = D(0)

    def validate(self):
        if (
            not all(
                x.is_finite() and x > 0
                for x in (self.open, self.high, self.low, self.close, self.adjusted)
            )
            or not self.low
            <= min(self.open, self.close)
            <= max(self.open, self.close)
            <= self.high
            or not self.dividend.is_finite()
            or self.dividend < 0
        ):
            raise Problem("INVALID_BAR")


@dataclass(frozen=True)
class Plan:
    market: str
    days: tuple[date, ...]
    ready: datetime
    threshold: int

    @property
    def due(self):
        return self.days[-1]


def market_for(symbol, asset="stock", currency=None, metadata=None):
    if metadata:
        mapping = {"NASDAQ100": "NASDAQ", "BIST100": "XIST", "CRYPTO": "crypto"}
        market = mapping.get(metadata["market"])
        if not market or metadata["asset_type"] != asset:
            raise Problem("UNSUPPORTED_MARKET", True)
        if currency and currency != metadata["currency"]:
            raise Problem("MARKET_CURRENCY_MISMATCH", True)
        currency = currency or metadata["currency"]
        if (
            market == "NASDAQ"
            and re.fullmatch(r"[A-Z]{1,6}(-[AB])?", symbol)
            and currency == "USD"
        ):
            return market
    if (
        asset == "crypto"
        and re.fullmatch(r"[A-Z0-9]+-USD", symbol)
        and currency in (None, "USD")
    ):
        return "crypto"
    if asset == "stock":
        if re.fullmatch(r"[A-Z0-9]+\.IS", symbol) and currency in (None, "TRY"):
            return "XIST"
        if re.fullmatch(r"[A-Z]{1,6}(-[AB])?", symbol) and currency == "USD":
            return "NASDAQ"
    if (
        asset == "stock"
        and currency is None
        and re.fullmatch(r"[A-Z]{1,6}(-[AB])?", symbol)
    ):
        raise Problem("MARKET_METADATA_MISSING")
    raise Problem("UNSUPPORTED_MARKET", True)


@lru_cache(maxsize=64)
def sessions(market, year):
    start = date(year, 1, 1)
    end = date(year, 12, 31)
    if market == "crypto":
        return {
            start + i * DAY: datetime.combine(start + (i + 1) * DAY, time(), UTC)
            for i in range((end - start).days + 1)
        }
    try:
        frame = calendars.get_calendar(market).schedule(start, end)
    except (ValueError, KeyError, OverflowError) as exc:
        raise Problem("CALENDAR") from exc
    return {
        d.date(): c.to_pydatetime().astimezone(UTC) + timedelta(minutes=10)
        for d, c in frame.market_close.items()
    }


def plan(row):
    market = market_for(
        row["ticker"],
        row["asset_type"],
        row["currency"],
        row.get("instrument_metadata"),
    )
    n, t = HORIZONS.get(row["analysis_horizon"], (None, None))
    start = max(
        row["analysis_date"], row["created_at"].astimezone(ZONES[market]).date()
    )
    ref = row["reference_date"]
    price = row["reference_price"]
    if (
        not n
        or n != row["target_trading_days"]
        or row["research_rating"] not in ("Buy", "Hold", "Sell")
        or not ref
        or ref > start
        or not price
        or not price.is_finite()
        or price <= 0
    ):
        raise Problem("INVALID_REPORT", True)
    if ref not in sessions(market, ref.year):
        raise Problem("REFERENCE_SESSION")
    days = []
    for year in range(start.year, start.year + 3):
        for day, ready in sessions(market, year).items():
            if day > start:
                days.append(day)
                if len(days) == n:
                    return Plan(market, tuple(days), ready, t)
    raise Problem("CALENDAR")


@dataclass
class Series:
    bars: dict
    splits: dict

    def get(self, day):
        bar = self.bars.get(day)
        if isinstance(bar, Problem):
            raise bar
        if bar is None:
            raise Problem("MISSING_SESSION")
        bar.validate()
        return bar

    def scale(self, day, price):
        factor = D(1)
        for when, ratio in self.splits.items():
            if when > day:
                factor *= ratio
        if abs(self.get(day).close * factor - price) > price * D("0.001"):
            raise Problem("REFERENCE_MISMATCH")
        return factor


def parse(data, symbol, market):
    meta = data["meta"]
    zone = ZONES[market]
    if (
        meta["symbol"].upper() != symbol
        or meta["currency"] != ("TRY" if market == "XIST" else "USD")
        or (market != "crypto" and meta["exchangeTimezoneName"] != str(zone))
        or (market == "crypto" and meta["instrumentType"] != "CRYPTOCURRENCY")
    ):
        raise Problem("SYMBOL_MISMATCH", True)

    def day(ts):
        return datetime.fromtimestamp(ts, zone).date()

    events = data.get("events", {})
    splits = {}
    dividends = {}
    for e in events.get("splits", {}).values():
        ratio = D(str(e["numerator"])) / D(str(e["denominator"]))
        if not ratio.is_finite() or ratio <= 0 or day(e["date"]) in splits:
            raise Problem("INVALID_SPLIT")
        splits[day(e["date"])] = ratio
    for e in events.get("dividends", {}).values():
        d = day(e["date"])
        dividends[d] = dividends.get(d, D(0)) + D(str(e["amount"]))
    indicators = data["indicators"]
    q = indicators["quote"][0]
    adj = indicators["adjclose"][0]["adjclose"]
    bars = {}
    for i, ts in enumerate(data["timestamp"]):
        d = day(ts)
        try:
            bar = Bar(
                d,
                *(D(str(q[k][i])) for k in ("open", "high", "low", "close")),
                D(str(adj[i])),
                dividends.get(d, D(0)),
            )
            bar.validate()
            if d in bars and bars[d] != bar:
                raise Problem("CONFLICTING_BAR")
            bars[d] = bar
        except (IndexError, KeyError, ArithmeticError, TypeError, Problem) as exc:
            bars[d] = exc if isinstance(exc, Problem) else Problem("INVALID_BAR")
    return Series(bars, splits)


class Yahoo:
    def __init__(self, cutoff, expired):
        self.cutoff = cutoff
        self.expired = expired
        self.requests = 0
        self.cache = {}
        self.cache_start = {}
        self.attempts = {}
        self.errors = {}
        self.dirty = set()
        self.generation = {}
        self.failed_generation = {}
        self.retries = 0
        self.cache_hits = 0

    def invalidate(self, key):
        # An invalidation only requests a new download; it is not an HTTP call.
        if self.retryable(key):
            self.dirty.add(key)

    def retryable(self, key):
        error = self.errors.get(key)
        return self.attempts.get(key, 0) < 3 and not (error and error.permanent)

    def _failure(self, key, problem):
        generation = self.generation.get(key, 0)
        if self.failed_generation.get(key) != generation:
            self.attempts[key] = self.attempts.get(key, 0) + 1
            self.failed_generation[key] = generation
        self.errors[key] = problem
        return SeriesProblem(key, problem, self.retryable(key))

    def fetch(self, key, start, validate=None):
        cached = self.cache.get(key)
        covered = cached is not None and start >= self.cache_start[key]
        if covered:
            try:
                if validate:
                    validate(cached)
            except Problem as problem:
                if key not in self.dirty:
                    raise self._failure(key, problem) from problem
            else:
                self.cache_hits += 1
                return cached
        if key not in self.dirty and key in self.errors and not covered:
            raise SeriesProblem(key, self.errors[key], self.retryable(key))
        if not self.retryable(key):
            raise SeriesProblem(
                key, self.errors.get(key, Problem("PROVIDER_UNAVAILABLE")), False
            )
        if self.expired():
            raise TimeoutError
        before = self.requests
        result = self._download(*key, start)
        if self.requests > before and self.attempts.get(key, 0):
            self.retries += 1
        self.generation[key] = self.generation.get(key, 0) + 1
        self.dirty.discard(key)
        if isinstance(result, Problem):
            raise self._failure(key, result)
        try:
            if validate:
                validate(result)
        except Problem as problem:
            raise self._failure(key, problem) from problem
        self.cache[key] = result
        self.cache_start[key] = start
        self.errors.pop(key, None)
        return result

    @property
    def exhausted(self):
        return sum(not self.retryable(key) for key in self.errors)

    def _download(self, symbol, market, start):
        # Later splits affect Yahoo's historical OHLC scale even for overdue reports.
        params = {
            "period1": int(datetime.combine(start - DAY, time(), UTC).timestamp()),
            "period2": int(self.cutoff.timestamp()),
            "interval": "1d",
            "events": "div,splits",
            "includeAdjustedClose": "true",
        }
        for _attempt in range(1):
            if self.expired():
                raise TimeoutError
            self.requests += 1
            try:
                response = requests.get(
                    f"https://query1.finance.yahoo.com/v8/finance/chart/{symbol}",
                    params=params,
                    headers={"User-Agent": "Mozilla/5.0"},
                    timeout=(3, 6),
                    allow_redirects=False,
                )
                response.raise_for_status()
                return parse(
                    response.json(parse_float=D)["chart"]["result"][0], symbol, market
                )
            except Problem as exc:
                return exc
            except (
                requests.RequestException,
                ValueError,
                KeyError,
                IndexError,
                TypeError,
                ArithmeticError,
                OverflowError,
                OSError,
                AttributeError,
            ):
                pass
        return Problem("PROVIDER_UNAVAILABLE")
