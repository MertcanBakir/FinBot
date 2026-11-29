"""Malformed and delayed Yahoo bars never become a valid portfolio price."""
from datetime import date, datetime, timezone

import pandas as pd
import pytest

from app.services.prices.bist_prices_service import BistPricesService
from app.services.prices.nasdaq_prices_service import NasdaqPricesService


@pytest.mark.parametrize('normalizer,ticker',[(BistPricesService.normalize_bist_prices,'THYAO.IS'),(NasdaqPricesService.normalize_nasdaq_prices,'AAPL')])
@pytest.mark.parametrize('bars,valid',[
 ([None],0),([0],0),(['bad'],0),([float('nan')],0),
 ([10],1),([10,11],1),
])
def test_intraday_rows_are_filtered_before_price_selection(normalizer,ticker,bars,valid):
    ref=datetime(2026,8,17,18,tzinfo=timezone.utc)
    idx=pd.date_range('2026-08-17 17:00',periods=len(bars),freq='min',tz='UTC')
    intraday=pd.DataFrame({'Close':bars},index=idx)
    prices,warnings,invalid,_,_,_,missing,_=normalizer(intraday,pd.DataFrame(),{ticker},date(2026,8,17),reference_time=ref)
    assert len(prices)==valid
    assert invalid==(0 if valid else 1)
    if valid:
        assert missing==1 and prices[0].price>0
    else:
        assert warnings

@pytest.mark.parametrize('normalizer,ticker',[(BistPricesService.normalize_bist_prices,'THYAO.IS'),(NasdaqPricesService.normalize_nasdaq_prices,'AAPL')])
@pytest.mark.parametrize('daily_values,matched',[
 ([9],1),([None],0),([0],0),(['bad'],0),([9,10],1),
])
def test_previous_close_is_taken_only_from_prior_valid_session(normalizer,ticker,daily_values,matched):
    intraday=pd.DataFrame({'Close':[11]},index=pd.DatetimeIndex(['2026-08-17 17:00:00+00:00']))
    daily=pd.DataFrame({'Close':daily_values},index=pd.date_range('2026-08-14',periods=len(daily_values),tz='UTC'))
    prices,_,invalid,_,_,prev_found,prev_missing,_=normalizer(intraday,daily,{ticker},date(2026,8,17),reference_time=datetime(2026,8,17,18,tzinfo=timezone.utc))
    assert invalid==0 and len(prices)==1
    assert prev_found==matched and prev_missing==1-matched
    assert (prices[0].previous_close is not None)==bool(matched)

@pytest.mark.parametrize('normalizer,ticker',[(BistPricesService.normalize_bist_prices,'THYAO.IS'),(NasdaqPricesService.normalize_nasdaq_prices,'AAPL')])
def test_duplicate_close_column_is_rejected(normalizer,ticker):
    intraday=pd.DataFrame([[10,11]],columns=['Close','Close'],index=pd.DatetimeIndex(['2026-08-17 17:00:00+00:00']))
    result=normalizer(intraday,pd.DataFrame(),{ticker},date(2026,8,17),reference_time=datetime(2026,8,17,18,tzinfo=timezone.utc))
    assert not result[0] and result[2]==1 and result[3]==1
