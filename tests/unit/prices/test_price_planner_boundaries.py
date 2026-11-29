"""Equal-timestamp field changes and catalog validation boundaries."""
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


@pytest.mark.parametrize('planner,cls,ticker', [(plan_bist_price_upserts,BistPriceSyncItem,'THYAO.IS'),(plan_nasdaq_price_upserts,NasdaqPriceSyncItem,'AAPL')])
@pytest.mark.parametrize('field', ['price','previous_close','change_amount','change_percent','currency','provider_code','is_stale','stale_reason'])
def test_equal_timestamp_field_change(planner,cls,ticker,field):
    at=datetime(2026,8,24,tzinfo=timezone.utc)
    item=cls(instrument_id=uuid4(),symbol='THYAO' if ticker.endswith('.IS') else 'AAPL',yahoo_ticker=ticker,price=Decimal('10'),previous_close=Decimal('9'),change_amount=Decimal('1'),change_percent=Decimal('11'),price_at=at)
    stored={k:getattr(item,k) for k in ('price','previous_close','change_amount','change_percent','currency','provider_code')}
    stored.update(price_at=at,is_stale=False,stale_reason=None)
    changed={**stored,field:{'price':Decimal('11'),'previous_close':Decimal('8'),'change_amount':Decimal('2'),'change_percent':Decimal('12'),'currency':'USD' if ticker.endswith('.IS') else 'TRY','provider_code':'OTHER','is_stale':True,'stale_reason':'price_not_published'}[field]}
    assert planner({item.instrument_id:changed},[item])==([item],0,0)
    assert planner({item.instrument_id:stored},[item])==([],1,0)
    assert planner({item.instrument_id:{**stored,'price_at':at-timedelta(days=1)}},[item])==([item],0,0)
    assert planner({item.instrument_id:{**stored,'price_at':at+timedelta(days=1)}},[item])==([],0,1)

@pytest.mark.parametrize('validator,ticker,symbol,currency,active,expected', [
 (validate_bist_catalog,'THYAO.IS','THYAO','TRY',True,None),
 (validate_bist_catalog,'','THYAO','TRY',True,'Empty yahoo_ticker'),
 (validate_bist_catalog,'THYAO','THYAO','TRY',True,'does not end'),
 (validate_bist_catalog,'OTHER.IS','THYAO','TRY',True,'does not match'),
 (validate_bist_catalog,'THYAO.IS','THYAO','USD',True,'Invalid currency'),
 (validate_bist_catalog,'THYAO.IS','THYAO','TRY',False,'No active'),
 (validate_nasdaq_catalog,'AAPL','AAPL','USD',True,None),
 (validate_nasdaq_catalog,'','AAPL','USD',True,'Empty yahoo_ticker'),
 (validate_nasdaq_catalog,'AAPL!','AAPL','USD',True,'Invalid yahoo_ticker'),
 (validate_nasdaq_catalog,'AAPL','AAPL','TRY',True,'Invalid currency'),
 (validate_nasdaq_catalog,'AAPL','AAPL','USD',False,'No active'),
])
def test_catalog_validation(validator,ticker,symbol,currency,active,expected):
    valid,errors=validator([SimpleNamespace(id=uuid4(),symbol=symbol,yahoo_ticker=ticker,currency=currency,is_active=active)])
    assert valid is (expected is None)
    assert any(expected in e for e in errors) if expected else not errors
