"""Timestamp parsing and exchange-session boundaries for both stock markets."""
from datetime import date, datetime, timedelta, timezone

import pandas as pd
import pytest

from app.models.bist_prices import XistSessionInfo
from app.models.nasdaq_prices import NasdaqSessionInfo
from app.services.prices.bist_prices_service import (
    _detect_multiindex_levels as bist_levels,
)
from app.services.prices.bist_prices_service import _to_utc_datetime as bist_utc
from app.services.prices.bist_prices_service import (
    extract_ticker_dataframe as bist_extract,
)
from app.services.prices.bist_prices_service import is_price_bar_fresh as bist_fresh
from app.services.prices.nasdaq_prices_service import (
    _detect_multiindex_levels as nasdaq_levels,
)
from app.services.prices.nasdaq_prices_service import _to_utc_datetime as nasdaq_utc
from app.services.prices.nasdaq_prices_service import (
    extract_ticker_dataframe as nasdaq_extract,
)
from app.services.prices.nasdaq_prices_service import is_price_bar_fresh as nasdaq_fresh


@pytest.mark.parametrize('levels,extract,ticker',[(bist_levels,bist_extract,'THYAO.IS'),(nasdaq_levels,nasdaq_extract,'AAPL')])
def test_column_orientation(levels,extract,ticker):
    idx=pd.date_range('2026-08-17',periods=1)
    assert levels(pd.Index(['Close']),{ticker})==(None,None)
    assert extract(pd.DataFrame({'Close':[10]},index=idx),ticker,2)==(None,False)
    assert extract(pd.DataFrame(),ticker,1)==(None,False)
    for columns in [[(ticker,'Close'),(ticker,'Open')],[('Close',ticker),('Open',ticker)]]:
        frame=pd.DataFrame([[10,9]],columns=pd.MultiIndex.from_tuples(columns),index=idx)
        part,duplicate=extract(frame,ticker,2)
        assert list(part.columns)==['Close','Open'] and not duplicate
    frame=pd.DataFrame([[10,11]],columns=pd.MultiIndex.from_tuples([('OTHER','Close'),('OTHER','Open')]))
    assert extract(frame,ticker,2)==(None,False)
    duplicate=pd.DataFrame([[10,11]],columns=['Close','Close'])
    assert extract(duplicate,ticker,1)[1]

@pytest.mark.parametrize('convert,tz',[(bist_utc,'Europe/Istanbul'),(nasdaq_utc,'America/New_York')])
def test_timestamp_forms(convert,tz):
    assert convert(pd.Timestamp('2026-08-17 12:00',tz='UTC'),tz).hour==12
    assert convert(datetime(2026,8,17,12,tzinfo=timezone.utc),tz).hour==12
    for raw in (pd.Timestamp('2026-08-17 12:00'),datetime(2026,8,17,12),date(2026,8,17),'2026-08-17 12:00'):
        assert convert(raw,tz).tzinfo==timezone.utc

@pytest.mark.parametrize('fresh,session_type,market',[(bist_fresh,XistSessionInfo,'BIST'),(nasdaq_fresh,NasdaqSessionInfo,'NASDAQ')])
def test_market_session_boundaries(fresh,session_type,market):
    opening=datetime(2026,8,17,13,tzinfo=timezone.utc)
    closing=opening+timedelta(hours=6)
    session=session_type(trading_date=date(2026,8,17),is_trading_day=True,market_open=opening,market_close=closing)
    ref=opening+timedelta(hours=2)
    for bar,which in [(opening-timedelta(days=1),session),(opening-timedelta(days=1),None),(ref+timedelta(hours=1),session),(opening-timedelta(hours=2),session),(opening+timedelta(minutes=1),session)]:
        assert not fresh(bar,which,ref)[0]
    assert fresh(ref-timedelta(minutes=1),session,ref)[0]
    assert fresh(ref,None,ref)[0]
    if market=='NASDAQ':
        assert not fresh(closing+timedelta(minutes=1),session,closing+timedelta(hours=2))[0]
        assert not fresh(opening+timedelta(minutes=1),session,closing+timedelta(hours=2))[0]
    else:
        assert not fresh(opening,session,closing+timedelta(hours=1))[0]
        assert not fresh(closing+timedelta(hours=3),session,closing+timedelta(hours=3))[0]
        assert fresh(closing,session,closing+timedelta(hours=1))[0]
