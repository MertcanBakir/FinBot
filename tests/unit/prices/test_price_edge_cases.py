"""Boundary behavior shared by BIST and Nasdaq catalog and price planners."""

from datetime import datetime, timedelta, timezone
from decimal import Decimal
from types import SimpleNamespace
from uuid import uuid4

import pytest

from app.models.bist_prices import BistPriceSyncItem
from app.models.nasdaq_prices import NasdaqPriceSyncItem
from app.services.prices.bist_prices_service import (
    plan_bist_price_upserts,
    validate_bist_catalog,
)
from app.services.prices.nasdaq_prices_service import (
    plan_nasdaq_price_upserts,
    validate_nasdaq_catalog,
)


@pytest.mark.parametrize(("planner", "item_type", "ticker"), [
    (plan_bist_price_upserts, BistPriceSyncItem, "THYAO.IS"),
    (plan_nasdaq_price_upserts, NasdaqPriceSyncItem, "AAPL"),
])
@pytest.mark.parametrize("changed_field", [
    "price", "previous_close", "change_amount", "change_percent", "currency",
    "provider_code", "is_stale", "stale_reason",
])
def test_equal_timestamp_rewrites_each_materially_different_field(planner, item_type, ticker, changed_field):
    instant = datetime(2026, 8, 24, tzinfo=timezone.utc)
    item = item_type(instrument_id=uuid4(), symbol="THYAO" if ticker.endswith(".IS") else "AAPL",
                     yahoo_ticker=ticker, price=Decimal("10"), previous_close=Decimal("9"),
                     change_amount=Decimal("1"), change_percent=Decimal("11"), price_at=instant)
    stored = {field: getattr(item, field) for field in (
        "price", "previous_close", "change_amount", "change_percent", "currency", "provider_code"
    )}
    stored.update(price_at=instant, is_stale=False, stale_reason=None)
    altered = dict(stored)
    altered[changed_field] = {
        "price": Decimal("11"), "previous_close": Decimal("8"),
        "change_amount": Decimal("2"), "change_percent": Decimal("12"),
        "currency": "USD" if ticker.endswith(".IS") else "TRY", "provider_code": "OTHER", "is_stale": True,
        "stale_reason": "price_not_published",
    }[changed_field]
    assert planner({item.instrument_id: altered}, [item]) == ([item], 0, 0)
    assert planner({item.instrument_id: stored}, [item]) == ([], 1, 0)
    assert planner({item.instrument_id: {**stored, "price_at": instant - timedelta(days=1)}}, [item]) == ([item], 0, 0)
    assert planner({item.instrument_id: {**stored, "price_at": instant + timedelta(days=1)}}, [item]) == ([], 0, 1)


@pytest.mark.parametrize(("validator", "ticker", "symbol", "currency", "active", "message"), [
    (validate_bist_catalog, "THYAO.IS", "THYAO", "TRY", True, None),
    (validate_bist_catalog, "", "THYAO", "TRY", True, "Empty yahoo_ticker"),
    (validate_bist_catalog, "THYAO", "THYAO", "TRY", True, "does not end"),
    (validate_bist_catalog, "OTHER.IS", "THYAO", "TRY", True, "does not match"),
    (validate_bist_catalog, "THYAO.IS", "THYAO", "USD", True, "Invalid currency"),
    (validate_bist_catalog, "THYAO.IS", "THYAO", "TRY", False, "No active"),
    (validate_nasdaq_catalog, "AAPL", "AAPL", "USD", True, None),
    (validate_nasdaq_catalog, "", "AAPL", "USD", True, "Empty yahoo_ticker"),
    (validate_nasdaq_catalog, "AAPL!", "AAPL", "USD", True, "Invalid yahoo_ticker"),
    (validate_nasdaq_catalog, "AAPL", "AAPL", "TRY", True, "Invalid currency"),
    (validate_nasdaq_catalog, "AAPL", "AAPL", "USD", False, "No active"),
])
def test_catalog_rejects_invalid_or_inactive_entries(validator, ticker, symbol, currency, active, message):
    instrument = SimpleNamespace(id=uuid4(), symbol=symbol, yahoo_ticker=ticker, currency=currency, is_active=active)
    valid, errors = validator([instrument])
    assert valid is (message is None)
    assert any(message in error for error in errors) if message else not errors
