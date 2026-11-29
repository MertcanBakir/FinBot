"""Exercise database result handling without connecting to PostgreSQL."""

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
def database():
    conn = MagicMock()
    cur = conn.cursor.return_value.__enter__.return_value
    return conn, cur


def test_catalog_fetch_normalizes_symbols_and_keeps_active_flag(database):
    conn, cur = database
    identifier = uuid4()
    cur.fetchall.return_value = [(identifier, " aak ", "A fund", 1)]
    result = Repo.get_all_tefas_instruments(conn)
    assert result["AAK"].id == identifier
    assert result["AAK"].company_name == "A fund"
    assert result["AAK"].is_active


@pytest.mark.parametrize("previous_close,change_amount,change_percent,stale_reason", [
    (None, None, None, None),
    ("9", "1", "11", "price_not_published"),
])
def test_existing_prices_preserve_optional_fields(database, previous_close, change_amount, change_percent, stale_reason):
    conn, cur = database
    identifier = uuid4()
    cur.fetchall.return_value = [(identifier, "10", "TRY", previous_close, change_amount,
                                   change_percent, datetime(2026, 8, 24, tzinfo=timezone.utc),
                                   "TEFAS", bool(stale_reason), stale_reason)]
    row = Repo.get_stored_latest_prices(conn, [identifier])[identifier]
    assert row["previous_close"] == (Decimal(previous_close) if previous_close else None)
    assert row["stale_reason"] == stale_reason
    assert cur.execute.call_args.args[1] == [[identifier]]
    Repo.get_stored_latest_prices(conn)
    assert cur.execute.call_args.args[1] is None


def test_catalog_reconciliation_writes_each_kind_and_skips_unreturned_rows(database):
    conn, cur = database
    existing = uuid4()
    new = uuid4()
    cur.fetchone.side_effect = [(" aak ", new), None]
    plan = TefasCatalogReconciliationPlan(
        to_add_active=[TefasCatalogObservation(fund_code="AAK", fund_name="Active")],
        to_add_inactive=[TefasCatalogObservation(fund_code="BBB", fund_name="Inactive")],
        to_reactivate_ids=[existing],
        to_update_names=[(existing, "OLD", "Renamed")],
        to_deactivate_ids=[existing],
    )
    result = Repo.apply_catalog_reconciliation(conn, plan)
    assert result == {"AAK": new}
    assert cur.execute.call_count == 5
    assert "is_active = true" in str(cur.execute.call_args_list[2])
    assert "is_active = false" in str(cur.execute.call_args_list[-1])


def test_catalog_reconciliation_accepts_new_inactive_fund(database):
    conn, cur = database
    identifier = uuid4()
    cur.fetchone.return_value = ("BBB", identifier)
    result = Repo.apply_catalog_reconciliation(conn, TefasCatalogReconciliationPlan(
        to_add_inactive=[TefasCatalogObservation(fund_code="BBB", fund_name="Inactive")]
    ))
    assert result == {"BBB": identifier}


def test_price_upsert_persists_newer_rows_but_does_not_rewrite_unchanged(database):
    conn, cur = database
    item = TefasPriceSyncItem(instrument_id=uuid4(), symbol="AAK", price=Decimal("10"),
                              price_at=datetime(2026, 8, 24, tzinfo=timezone.utc))
    with patch.object(Repo, "get_stored_latest_prices", return_value={}), patch(
        "app.repositories.tefas_latest_prices_repository.plan_price_upserts",
        return_value=([item], 0, 0),
    ):
        assert Repo.upsert_prices(conn, [item]) == (1, 0, 0)
    assert cur.executemany.call_args.args[1][0][0] == item.instrument_id
    cur.executemany.reset_mock()
    with patch.object(Repo, "get_stored_latest_prices", return_value={}), patch(
        "app.repositories.tefas_latest_prices_repository.plan_price_upserts",
        return_value=([], 1, 0),
    ):
        assert Repo.upsert_prices(conn, [item]) == (0, 1, 0)
    cur.executemany.assert_not_called()
    assert Repo.upsert_prices(conn, []) == (0, 0, 0)


def test_stale_updates_reject_invalid_reason_and_unknown_rowcount(database):
    conn, cur = database
    identifier = uuid4()
    assert Repo.mark_stale_prices(conn, [], "price_not_published") == 0
    with pytest.raises(ValueError, match="Invalid stale reason"):
        Repo.mark_stale_prices(conn, [identifier], "bad")
    cur.execute.side_effect = None
    cur.rowcount = 2
    assert Repo.mark_stale_prices(conn, [identifier], "price_not_published") == 2
    assert cur.execute.call_args.args[1] == ("price_not_published", [identifier], "price_not_published")
    cur.rowcount = -1
    assert Repo.mark_stale_prices(conn, [identifier], "instrument_inactive") == 0
