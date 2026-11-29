"""TEFAS repository writes and stale-price checks with a fake cursor."""
from datetime import datetime, timezone
from decimal import Decimal
from unittest.mock import MagicMock, patch
from uuid import uuid4

import pytest

from app.models.tefas_prices import (
    TefasCatalogObservation,
    TefasCatalogReconciliationPlan,
    TefasPriceSyncItem,
)
from app.repositories.tefas_latest_prices_repository import (
    TefasLatestPricesRepository as Repo,
)


@pytest.fixture
def db():
    conn=MagicMock()
    cur=conn.cursor.return_value.__enter__.return_value
    return conn,cur

def test_catalog_normalization(db):
    conn,cur=db
    identifier=uuid4()
    cur.fetchall.return_value=[(identifier,' aak ','A fund',1)]
    result=Repo.get_all_tefas_instruments(conn)
    assert result['AAK'].id==identifier and result['AAK'].is_active

@pytest.mark.parametrize('previous,reason',[(None,None),('9','price_not_published')])
def test_existing_price_optional_fields(db,previous,reason):
    conn,cur=db
    identifier=uuid4()
    cur.fetchall.return_value=[(identifier,'10','TRY',previous,previous,previous,datetime(2026,8,24,tzinfo=timezone.utc),'TEFAS',bool(reason),reason)]
    row=Repo.get_stored_latest_prices(conn,[identifier])[identifier]
    assert row['previous_close']==(Decimal(previous) if previous else None)
    assert row['stale_reason']==reason
    Repo.get_stored_latest_prices(conn)
    assert cur.execute.call_args.args[1] is None

def test_reconciliation_active_inactive_and_state(db):
    conn,cur=db
    existing=uuid4()
    new=uuid4()
    cur.fetchone.side_effect=[(' aak ',new),None]
    plan=TefasCatalogReconciliationPlan(to_add_active=[TefasCatalogObservation(fund_code='AAK',fund_name='Active')],to_add_inactive=[TefasCatalogObservation(fund_code='BBB',fund_name='Inactive')],to_reactivate_ids=[existing],to_update_names=[(existing,'OLD','Renamed')],to_deactivate_ids=[existing])
    assert Repo.apply_catalog_reconciliation(conn,plan)=={'AAK':new}
    assert cur.execute.call_count==5
    cur.fetchone.side_effect=None
    cur.fetchone.return_value=('BBB',new)
    assert Repo.apply_catalog_reconciliation(conn,TefasCatalogReconciliationPlan(to_add_inactive=[TefasCatalogObservation(fund_code='BBB',fund_name='Inactive')]))=={'BBB':new}

def test_price_upsert_noop_and_stale(db):
    conn,cur=db
    item=TefasPriceSyncItem(instrument_id=uuid4(),symbol='AAK',price=Decimal('10'),price_at=datetime(2026,8,24,tzinfo=timezone.utc))
    with patch.object(Repo,'get_stored_latest_prices',return_value={}),patch('app.repositories.tefas_latest_prices_repository.plan_price_upserts',return_value=([item],0,0)):
        assert Repo.upsert_prices(conn,[item])==(1,0,0)
    assert cur.executemany.call_args.args[1][0][0]==item.instrument_id
    cur.executemany.reset_mock()
    with patch.object(Repo,'get_stored_latest_prices',return_value={}),patch('app.repositories.tefas_latest_prices_repository.plan_price_upserts',return_value=([],1,0)):
        assert Repo.upsert_prices(conn,[item])==(0,1,0)
    cur.executemany.assert_not_called()
    assert Repo.upsert_prices(conn,[])==(0,0,0)
    assert Repo.mark_stale_prices(conn,[],'price_not_published')==0
    with pytest.raises(ValueError,match='Invalid stale reason'):
        Repo.mark_stale_prices(conn,[item.instrument_id],'bad')
    cur.execute.side_effect=None
    cur.rowcount=2
    assert Repo.mark_stale_prices(conn,[item.instrument_id],'price_not_published')==2
    cur.rowcount=-1
    assert Repo.mark_stale_prices(conn,[item.instrument_id],'instrument_inactive')==0
