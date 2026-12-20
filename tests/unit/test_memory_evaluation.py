from contextlib import nullcontext
from datetime import UTC, date, datetime, timedelta
from decimal import Decimal as D
from unittest.mock import Mock
from uuid import uuid4

import pytest
import requests

from app.jobs.memory_evaluation_job import execute_tracked_job, outcome
from app.services.memory_evaluation.engine import evaluate, position, score, simulate
from app.services.memory_evaluation.market import (
    DAY,
    Bar,
    Problem,
    Series,
    Yahoo,
    parse,
    plan,
    sessions,
)
from app.services.memory_evaluation.run import process, retry_time

REF = date(2026, 1, 2)
NOW = datetime(2026, 2, 1, tzinfo=UTC)


def report(**extra):
    return (
        dict(
            analysis_id=uuid4(),
            user_id=uuid4(),
            ticker="BTC-USD",
            asset_type="crypto",
            analysis_horizon="short_1m",
            target_trading_days=21,
            currency="USD",
            analysis_date=REF,
            created_at=datetime(2026, 1, 2, tzinfo=UTC),
            reference_date=REF,
            reference_price=D(150),
            research_rating="Buy",
            status="PENDING",
            evaluation_attempts=0,
            next_evaluation_at=None,
            evaluation_due_date=None,
            benchmark=None,
        )
        | extra
    )


def trade(**extra):
    return (
        dict(
            action="Buy",
            execution_status="act_now",
            price_status="ready",
            entry_source="trader",
            entry_price=D(150),
            reference_price=D(150),
            reference_date=REF,
            stop_loss=D(140),
        )
        | extra
    )


def bar(i, o=150, h=None, low=None, c=None, adj=None):
    return Bar(
        REF + i * DAY,
        *map(D, [o, h or max(o, c or o), low or min(o, c or o), c or o, adj or c or o]),
    )


def series(*bars):
    return Series({b.day: b for b in [*(bar(i) for i in range(22)), *bars]}, {})


def test_sessions():
    p = plan(report())
    assert p.due == date(2026, 1, 23) and p.ready == datetime(2026, 1, 24, tzinfo=UTC)
    assert plan(report(created_at=NOW)).due == date(2026, 2, 22)
    us = sessions("NASDAQ", 2026)
    assert date(2026, 12, 25) not in us
    assert us[date(2026, 11, 27)].hour == 18
    assert us[REF].hour == 21 and us[date(2026, 7, 1)].hour == 20
    assert us[REF].minute == 10
    assert date(2026, 4, 23) not in sessions("XIST", 2026)
    long = plan(
        report(
            asset_type="stock",
            ticker="MSFT",
            analysis_horizon="long_12m",
            target_trading_days=252,
        )
    )
    assert len(long.days) == 252 and long.due > REF + 365 * DAY
    with pytest.raises(Problem, match="UNSUPPORTED_MARKET"):
        plan(report(asset_type="stock", ticker="A.T", currency=None))


@pytest.mark.parametrize("x", ["2", "-2", "2.000000000001", "-2.000000000001"])
def test_edges(x):
    v = D(x)
    assert score("Hold", v, 2) == ("SUCCESS" if abs(v) <= 2 else "FAILURE")
    for rating, sign in [("Buy", 1), ("Sell", -1)]:
        assert score(rating, v, 2) == (
            "NEUTRAL" if abs(v) <= 2 else "SUCCESS" if v * sign > 0 else "FAILURE"
        )


def test_k05():
    row = report(trader=trade(), benchmark="SPY")
    values, t = evaluate(
        row,
        plan(row),
        series(bar(1, 151), bar(4, 147, 170, 138), bar(21, 180), bar(22, 900)),
        series(bar(0, 600), bar(21, 630)),
    )
    assert (
        values["stock_return_pct"],
        values["benchmark_return_pct"],
        values["alpha_pct"],
    ) == (20, 5, 15)
    assert values["directional_result"] == values["relative_result"] == "SUCCESS"
    assert t["holding_trading_days"] == 4 and t["simulated_exit_price"] == 140
    assert round(t["simulated_return_pct"], 2) == D("-7.28")
    assert t["max_favorable_excursion_pct"] is None and t["risk_reward_realized"] == -1
    assert values["period_high"] == 180 and len(values["evaluation_summary"]) <= 350


def test_trigger():
    p = trade(
        execution_status="conditional",
        trigger_price=D(150),
        trigger_rule="close_above",
        trigger_condition="Close above 150",
    )
    bars = [bar(1, 150, 160), bar(2, 150, 151, 145, 149)]

    def run(**kw):
        return simulate(p | kw, bars, "Buy", 2, D(1))

    assert run()["trigger_result"] == "NOT_TRIGGERED"
    assert (
        run(trigger_condition="Close above 150 and RSI > 50")["trigger_result"]
        == "UNVERIFIABLE"
    )
    bars.append(bar(3, 151))
    assert run()["evaluation_result"] == "NOT_ENTERED"
    bars.append(bar(4, 160))
    assert run()["simulated_entry_price"] == 160 and run()["days_to_trigger"] == 3
    assert run(entry_price=D(155))["evaluation_result"] == "NOT_EVALUABLE"
    assert (
        run(trigger_rule="close_below", trigger_condition=None)["days_to_trigger"] == 2
    )


def test_gaps_and_short():
    assert position([bar(1, 100), bar(2, 80)], 1, D(90))["simulated_exit_price"] == 80
    assert position([bar(1, 80)], 1, D(90))["evaluation_result"] == "NOT_ENTERED"
    assert position([bar(1, 100, 110)], -1, D(110))["simulated_return_pct"] == -10
    assert (
        position([bar(1, 100), bar(2, 120)], -1, D(110))["simulated_exit_price"] == 120
    )
    assert position([bar(1, 100, c=90)], -1, D(110))["simulated_return_pct"] == 10
    assert position([bar(1, 100)], 1, D(90))["evaluation_result"] == "BREAKEVEN"


def test_no_trade():
    row = report()
    values, t = evaluate(row, plan(row), series())
    assert (
        values["relative_result"] is None and t["evaluation_result"] == "NOT_EVALUABLE"
    )
    bars = [bar(1, 150), bar(2, 120)]
    exit = simulate(
        trade(action="Sell", sell_intent="exit", stop_loss=None), bars, "Sell", 2, D(1)
    )
    assert (
        exit["exit_advantage_pct"] == 20
        and exit["timing_result"] == "SUCCESS"
        and "simulated_return_pct" not in exit
    )
    for rating, cost, expected in [
        ("Buy", -20, "SUCCESS"),
        ("Sell", 20, "FAILURE"),
        ("Hold", 20, "FAILURE"),
    ]:
        wait = simulate(
            dict(action="Hold", execution_status="wait", price_status="no_trade"),
            bars,
            rating,
            2,
            D(1),
        )
        assert (
            wait["opportunity_cost_pct"] == cost and wait["timing_result"] == expected
        )


def test_scale_dividend_missing():
    row = report(trader=trade())
    data = series(*(bar(i, 75, adj=70 if i == 0 else 75) for i in range(22)))
    data.splits[REF + DAY] = D(2)
    v, t = evaluate(row, plan(row), data)
    assert v["stock_return_pct"] > 7 and t["simulated_return_pct"] == 0
    assert data.scale(REF, D("150.15")) == 2
    with pytest.raises(Problem, match="REFERENCE_MISMATCH"):
        data.scale(REF, D("150.16"))
    del data.bars[REF + DAY]
    with pytest.raises(Problem, match="MISSING_SESSION"):
        evaluate(row, plan(row), data)


def test_yahoo_conflict():
    ts = int(NOW.timestamp())
    data = dict(
        meta=dict(symbol="BTC-USD", currency="USD", instrumentType="CRYPTOCURRENCY"),
        timestamp=[ts, ts],
        indicators=dict(
            quote=[{k: [100, 101] for k in ("open", "high", "low", "close")}],
            adjclose=[dict(adjclose=[100, 101])],
        ),
    )
    with pytest.raises(Problem, match="CONFLICTING_BAR"):
        parse(data, "BTC-USD", "crypto").get(NOW.date())


def test_cached_errors(monkeypatch):
    monkeypatch.setattr(requests, "get", Mock(side_effect=requests.Timeout))
    y = Yahoo(NOW, lambda: False)
    for _ in range(3):
        with pytest.raises(Problem):
            y.fetch(("BTC-USD", "crypto"), REF)
    assert y.requests == 1


def run(rows, now=NOW, dry=False, expired=False):
    repo = Mock()
    repo.batches.return_value = [rows]
    repo.trader.return_value = None
    repo.claim.side_effect = lambda row, *_: (uuid4(), row["evaluation_attempts"] + 1)
    provider = Yahoo(now, lambda: expired)
    provider._download = Mock(
        side_effect=lambda sym, *_: (
            series() if sym == "BTC-USD" else Problem("MISSING_SESSION")
        )
    )
    metrics = process(repo, provider, now, dry, None, False, lambda: expired)
    return repo, provider, metrics


def test_planning_and_dry():
    row = report()
    now = plan(row).ready - timedelta(seconds=1)
    repo, y, m = run([row], now)
    assert m["planned"] == 1 and not y._download.called and not repo.claim.called
    assert run([row], now)[2]["planned"] == 0
    repo, y, m = run([report(), report()], dry=True)
    assert m["completed"] == 2 and y._download.call_count == 1
    assert not repo.schedule.called and not repo.claim.called and not repo.finish.called
    assert outcome(run([])[2], False).sync_action == "no_op"
    assert outcome(run([report()], expired=True)[2], False).status == "partial"


def test_retry_and_failure():
    repo, _, m = run([report(), report(ticker="ETH-USD")])
    assert m["retry"] == m["completed"] == 1 and outcome(m, False).status == "partial"
    assert retry_time(NOW) == datetime(2026, 2, 1, 22, tzinfo=UTC)
    repo, _, m = run([report(ticker="ETH-USD", evaluation_attempts=1, status="RETRY")])
    assert (
        repo.finish.call_args.args[2]["status"] == "FAILED"
        and outcome(m, False).status == "failed"
    )


def test_tracking_dry(monkeypatch):
    repo = Mock()
    repo.batches.return_value = []
    monkeypatch.setattr("app.jobs.memory_evaluation_job.Repository", lambda _: repo)
    mail = Mock()
    result = execute_tracked_job(
        db_connection_factory=lambda: nullcontext(None), email_service=mail
    )
    assert result.status == "success" and not mail.mock_calls
    with pytest.raises(ValueError):
        execute_tracked_job(retry_failed=True)


def test_retry_skips_same_night_and_calendar_moves():
    row = report(
        status="RETRY",
        evaluation_due_date=plan(report()).due,
        next_evaluation_at=retry_time(NOW),
    )
    repo, y, m = run([row])
    assert m["due"] == 0 and not y._download.called and not repo.claim.called
    repo, y, m = run(
        [report(evaluation_due_date=REF, next_evaluation_at=NOW)], now=NOW - 14 * DAY
    )
    assert m["planned"] == 1 and not y._download.called


def test_trader_missing_data_does_not_erase_research():
    for p in (
        trade(price_status="insufficient_data"),
        trade(price_status="price_unavailable"),
        trade(action="Sell"),
        trade(entry_price=D(130)),
    ):
        row = report(trader=p)
        values, t = evaluate(row, plan(row), series(bar(21, 180)))
        assert values["directional_result"] == "SUCCESS"
        assert t["evaluation_result"] == "NOT_EVALUABLE"


def test_market_failure_isolated_and_hidden():
    repo, y, m = run(
        [report(asset_type="stock", ticker="XYZ.T", currency="JPY"), report()]
    )
    assert m["completed"] == 1 and m["error_UNSUPPORTED_MARKET"] == 1
    assert y._download.call_count == 1
    assert not any("user_id" in k for k in m)


def test_technical_failure_does_not_leak():
    def broken():
        raise RuntimeError("private-provider-data")

    result = execute_tracked_job(db_connection_factory=broken)
    assert (
        result.status == "failed"
        and "private-provider-data" not in result.model_dump_json()
    )


def test_extrema_and_benchmark_failure():
    r = report()
    s = series(bar(1, 180), bar(2, 135), bar(3, 160, 225, 120))
    v, _ = evaluate(r, plan(r), s)
    assert v["max_drawdown_pct"] == -25 and v["max_upside_pct"] == 50
    with pytest.raises(Problem, match="MISSING_SESSION"):
        evaluate(r, plan(r), s, Series({}, {}))
    assert (
        evaluate(r, plan(r), s, None, "BENCHMARK_SESSION_CLOSED")[0]["relative_result"]
        is None
    )


def test_exact_reference_tolerance():
    assert series(bar(0, D("100.10"))).scale(REF, D(100)) == 1
    with pytest.raises(Problem, match="REFERENCE_MISMATCH"):
        series(bar(0, D("100.11"))).scale(REF, D(100))


def test_post_horizon_split_changes_scale_only():
    row = report(trader=trade())
    data = series(*(bar(i, 75) for i in range(21)), bar(21, 90), bar(22, 15))
    data.splits[REF + 22 * DAY] = D(2)
    v, t = evaluate(row, plan(row), data)
    assert v["stock_return_pct"] == 20 and t["simulated_return_pct"] == 20
    assert t["simulated_exit_date"] == REF + 21 * DAY and not t["stop_hit"]


@pytest.fixture(autouse=True)
def retry_clock(monkeypatch):
    clock = [0.0]
    monkeypatch.setattr(
        "app.services.memory_evaluation.run.monotonic", lambda: clock[0]
    )
    monkeypatch.setattr(
        "app.services.memory_evaluation.run.sleep",
        lambda seconds: clock.__setitem__(0, clock[0] + seconds),
    )


def test_shared_provider_three_attempts_for_ten_reports():
    rows = [report(ticker="ETH-USD") for _ in range(10)]
    repo, provider, metrics = run(rows)
    assert provider._download.call_count == 3
    assert metrics["retry"] == 10
    assert repo.claim.call_count == 10


def test_expiry_during_wait_preserves_attempts(monkeypatch):
    clock = [0.0]
    monkeypatch.setattr(
        "app.services.memory_evaluation.run.monotonic", lambda: clock[0]
    )
    monkeypatch.setattr(
        "app.services.memory_evaluation.run.sleep",
        lambda n: clock.__setitem__(0, clock[0] + n),
    )
    repo = Mock()
    repo.batches.return_value = [[report()]]
    provider = Yahoo(NOW, lambda: clock[0] >= 1)
    provider._download = Mock(return_value=Problem("PROVIDER_UNAVAILABLE"))
    metrics = process(repo, provider, NOW, False, None, False, lambda: clock[0] >= 1)
    assert metrics["remaining"] == 1
    assert not repo.claim.called


@pytest.mark.parametrize(
    "error_type",
    [pytest.param("data", id="data"), pytest.param("integrity", id="integrity")],
)
def test_write_error_isolates_three_reports_and_keeps_retry(error_type):
    from uuid import UUID

    import psycopg

    rows = [report(analysis_id=UUID(int=i)) for i in range(1, 4)]
    pending = report(analysis_id=UUID(int=4), ticker="ETH-USD")
    repo = Mock()
    repo.batches.return_value = [[*rows, pending]]
    repo.trader.return_value = None
    repo.claim.side_effect = lambda row, *_: (row["analysis_id"], 1)
    completed = []
    failed = []
    error = psycopg.DataError if error_type == "data" else psycopg.IntegrityError

    def finish(row, token, values, trader=None):
        assert token == row["analysis_id"]
        if row is rows[1] and "outcome" in values:
            raise error("sensitive data")
        if "outcome" in values:
            completed.append(row["analysis_id"])
        else:
            failed.append((row["analysis_id"], values["status"]))

    repo.finish.side_effect = finish
    provider = Yahoo(NOW, lambda: False)
    provider._download = Mock(
        side_effect=lambda symbol, *_: (
            series() if symbol == "BTC-USD" else Problem("MISSING_SESSION")
        )
    )
    metrics = process(repo, provider, NOW, False, None, False, lambda: False)
    assert completed == [rows[0]["analysis_id"], rows[2]["analysis_id"]]
    assert failed == [
        (rows[1]["analysis_id"], "FAILED"),
        (pending["analysis_id"], "RETRY"),
    ]
    assert provider._download.call_count == 4
    assert outcome(metrics, False).status == "partial"
    assert metrics["completed"] == 2
    assert "sensitive data" not in str(metrics)


def test_status_write_error_leaves_lease_and_continues():
    from uuid import UUID

    import psycopg

    rows = [report(analysis_id=UUID(int=i)) for i in range(1, 4)]
    repo = Mock()
    repo.batches.return_value = [rows]
    repo.trader.return_value = None
    repo.claim.side_effect = lambda row, *_: (row["analysis_id"], 1)

    def finish(row, token, values, trader=None):
        if row is rows[1]:
            raise psycopg.DataError("private")

    repo.finish.side_effect = finish
    provider = Yahoo(NOW, lambda: False)
    provider._download = Mock(return_value=series())
    metrics = process(repo, provider, NOW, False, None, False, lambda: False)
    assert metrics["completed"] == 2 and metrics["status_save_failed"] == 1
    assert outcome(metrics, False).status == "partial"


def test_planning_and_trader_errors_are_isolated():
    from uuid import UUID

    import psycopg

    rows = [report(analysis_id=UUID(int=i)) for i in range(1, 4)]
    rows[1]["reference_price"] = "bad"
    repo = Mock()
    repo.batches.return_value = [rows]
    repo.claim.side_effect = lambda row, *_: (row["analysis_id"], 1)
    repo.trader.side_effect = [psycopg.DataError("bad trader"), None]
    provider = Yahoo(NOW, lambda: False)
    provider._download = Mock(return_value=series())
    metrics = process(repo, provider, NOW, False, None, False, lambda: False)
    assert metrics["completed"] == 1 and metrics["failed"] == 2
    assert outcome(metrics, False).status == "partial"


def test_transient_write_reuses_token_and_succeeds():
    import psycopg.errors

    rows = [report()]
    repo = Mock()
    repo.batches.return_value = [rows]
    repo.trader.return_value = None
    token = uuid4()
    repo.claim.return_value = token, 1
    repo.finish.side_effect = [psycopg.errors.SerializationFailure("retry"), None]
    provider = Yahoo(NOW, lambda: False)
    provider._download = Mock(return_value=series())
    metrics = process(repo, provider, NOW, False, None, False, lambda: False)
    assert metrics["completed"] == 1
    assert repo.claim.call_count == 1 and repo.finish.call_count == 2
    assert all(call.args[1] == token for call in repo.finish.call_args_list)
    assert provider._download.call_count == 1


def test_infrastructure_failure_preserves_completed_metrics(monkeypatch):
    import psycopg

    rows = [report(), report()]
    repo = Mock()
    repo.batches.return_value = [rows]
    repo.trader.side_effect = [None, psycopg.OperationalError("private connection")]
    repo.claim.side_effect = lambda row, *_: (uuid4(), 1)
    monkeypatch.setattr("app.jobs.memory_evaluation_job.Repository", lambda _: repo)
    monkeypatch.setattr(
        "app.services.memory_evaluation.market.Yahoo._download", lambda *_: series()
    )
    # Execute without tracking writes, while preserving the business metrics.
    result = execute_tracked_job(
        db_connection_factory=lambda: nullcontext(None), email_service=Mock()
    )
    assert result.status == "partial"
    assert result.metrics["completed"] == 1
    assert result.metrics["error_JOB_INFRASTRUCTURE"] == 1
    assert "private connection" not in result.model_dump_json()


@pytest.mark.parametrize(
    ("local_time", "expected_utc"),
    [
        (
            datetime(2026, 2, 1, 21, 30, tzinfo=UTC),
            datetime(2026, 2, 2, 22, tzinfo=UTC),
        ),
        (datetime(2026, 2, 1, 22, 0, tzinfo=UTC), datetime(2026, 2, 2, 22, tzinfo=UTC)),
        (
            datetime(2026, 2, 1, 20, 30, tzinfo=UTC),
            datetime(2026, 2, 1, 22, tzinfo=UTC),
        ),
    ],
)
def test_retry_time_uses_following_istanbul_calendar_day(local_time, expected_utc):
    assert retry_time(local_time) == expected_utc


def test_manual_0030_failure_skips_same_day_0100():
    manual = datetime(2026, 2, 1, 21, 30, tzinfo=UTC)
    row = report(ticker="ETH-USD")
    repo, _, metrics = run([row], now=manual)
    assert metrics["retry"] == 1
    state = repo.finish.call_args.args[2]
    assert state["next_evaluation_at"] == datetime(2026, 2, 2, 22, tzinfo=UTC)
    row.update(
        status="RETRY",
        evaluation_attempts=1,
        **{
            "evaluation_due_date": plan(row).due,
            "next_evaluation_at": state["next_evaluation_at"],
        },
    )
    repo, provider, metrics = run([row], now=datetime(2026, 2, 1, 22, tzinfo=UTC))
    assert metrics["due"] == 0
    assert not provider._download.called and not repo.claim.called
    repo, _, metrics = run([row], now=datetime(2026, 2, 2, 22, tzinfo=UTC))
    assert metrics["failed"] == 1
    assert repo.finish.call_args.args[2]["status"] == "FAILED"


def test_planning_temporary_lock_is_retried_without_consuming_future():
    import psycopg.errors

    row = report()
    repo = Mock()
    repo.batches.return_value = [[row]]
    repo.schedule.side_effect = [psycopg.errors.LockNotAvailable("lock"), None]
    provider = Yahoo(NOW, lambda: False)
    now = plan(row).ready - timedelta(seconds=1)
    metrics = process(repo, provider, now, False, None, False, lambda: False)
    assert repo.schedule.call_count == 2
    assert metrics["planning_errors"] == 1
    assert not repo.claim.called and row["status"] == "PENDING"


def test_planning_three_locks_preserves_evaluation_attempts():
    import psycopg.errors

    row = report()
    repo = Mock()
    repo.batches.return_value = [[row]]
    repo.schedule.side_effect = psycopg.errors.LockNotAvailable("lock")
    provider = Yahoo(NOW, lambda: False)
    metrics = process(repo, provider, NOW, False, None, False, lambda: False)
    assert repo.schedule.call_count == 3 and not repo.claim.called
    assert metrics["planning_deferred"] == 1 and row["evaluation_attempts"] == 0


def test_nullable_currency_metadata_and_missing():
    row = report(asset_type="stock", ticker="NVDA", currency=None)
    row["instrument_metadata"] = {
        "market": "NASDAQ100",
        "asset_type": "stock",
        "currency": "USD",
    }
    assert plan(row).market == "NASDAQ"
    row["instrument_metadata"] = None
    with pytest.raises(Problem, match="MARKET_METADATA_MISSING"):
        plan(row)
    assert (
        plan(report(asset_type="stock", ticker="THYAO.IS", currency=None)).market
        == "XIST"
    )


def test_benchmark_market_compatibility():
    from app.services.memory_evaluation.run import benchmark_key

    row = report(asset_type="stock", ticker="THYAO.IS", currency="TRY", benchmark="SPY")
    p = plan(row)
    assert benchmark_key(row, p) == (None, "BENCHMARK_MARKET_MISMATCH")
    row["benchmark"] = "XU100.IS"
    assert benchmark_key(row, p)[0] == ("XU100.IS", "XIST")


@pytest.mark.parametrize(
    "text,rule,price,valid",
    [
        ("Close above 150", "close_above", "150", True),
        ("Close below 150", "close_below", "150", True),
        ("NVDA closes above 150", "close_above", "150", True),
        ("Daily close above $150", "close_above", "150", True),
        ("150 üzerinde kapanış", "close_above", "150", True),
        ("150 altında kapanış", "close_below", "150", True),
        ("Günlük kapanış 150 USD üzerinde olmalı", "close_above", "150", True),
        ("150 doların üzerinde günlük kapanış", "close_above", "150", True),
        ("150,50 üzerinde kapanış", "close_above", "150.50", True),
        ("NVDA closes above 150 and RSI > 50", "close_above", "150", False),
        ("AAPL closes above 150", "close_above", "150", False),
        ("150 üzerinde kapanış", "close_above", "151", False),
    ],
)
def test_condition_formats(text, rule, price, valid):
    from app.services.memory_evaluation.engine import plain_condition

    assert plain_condition(text, rule, D(price), "NVDA") is valid


def test_cache_expands_for_earlier_batch():
    provider = Yahoo(NOW, lambda: False)
    provider._download = Mock(return_value=series())
    provider.fetch(("BTC-USD", "crypto"), REF + DAY)
    provider.fetch(("BTC-USD", "crypto"), REF)
    assert provider._download.call_count == 2
    assert provider._download.call_args.args[2] == REF


def test_due_batch_processed_before_next_batch_and_deadline():
    row = report()
    repo = Mock()
    calls = []

    def batches(*_):
        calls.append("first")
        yield [row]
        calls.append("second")
        yield [report()]

    repo.batches.side_effect = batches
    repo.trader.return_value = None
    repo.claim.return_value = uuid4(), 1
    provider = Yahoo(NOW, lambda: False)
    provider._download = Mock(return_value=series())

    def finished(*_):
        assert calls == ["first"]
        calls.append("completed")

    repo.finish.side_effect = finished
    metrics = process(
        repo, provider, NOW, False, None, False, lambda: "completed" in calls
    )
    assert metrics["completed"] == 1
    assert metrics["scan_incomplete"] == 1
    assert "second" not in calls


def test_planning_lock_retry_due_report_evaluated():
    import psycopg.errors

    row = report()
    repo = Mock()
    repo.batches.return_value = [[row]]
    repo.schedule.side_effect = [psycopg.errors.LockNotAvailable("lock"), None]
    repo.trader.return_value = None
    repo.claim.return_value = uuid4(), 1
    provider = Yahoo(NOW, lambda: False)
    provider._download = Mock(return_value=series())
    metrics = process(repo, provider, NOW, False, None, False, lambda: False)
    assert repo.schedule.call_count == 2 and metrics["completed"] == 1


def test_benchmark_mismatch_preserves_trader_and_research():
    from app.services.memory_evaluation.run import benchmark_key

    row = report(
        asset_type="stock",
        ticker="THYAO.IS",
        currency="TRY",
        benchmark="SPY",
        trader=trade(),
    )
    p = plan(row)
    prices = Series(
        {
            row["reference_date"]: bar(0),
            **{d: Bar(d, D(150), D(150), D(150), D(150), D(150)) for d in p.days},
        },
        {},
    )
    _, reason = benchmark_key(row, p)
    values, trader = evaluate(row, p, prices, reason=reason)
    assert values["alpha_pct"] is None and values["directional_result"] == "NEUTRAL"
    assert trader["evaluation_result"] == "BREAKEVEN"
    assert values["outcome"]["benchmark_reason"] == "BENCHMARK_MARKET_MISMATCH"


def test_bist_benchmark_calculates_alpha():
    from app.services.memory_evaluation.run import benchmark_key

    row = report(
        asset_type="stock", ticker="THYAO.IS", currency="TRY", benchmark="XU100.IS"
    )
    p = plan(row)
    assert benchmark_key(row, p)[0] == ("XU100.IS", "XIST")

    def make_price(day, value):
        return Bar(day, D(value), D(value), D(value), D(value), D(value))

    stock = Series(
        {
            row["reference_date"]: make_price(row["reference_date"], 150),
            **{d: make_price(d, 180) for d in p.days},
        },
        {},
    )
    benchmark = Series(
        {
            row["reference_date"]: make_price(row["reference_date"], 100),
            p.due: make_price(p.due, 110),
        },
        {},
    )
    values, _ = evaluate(row, p, stock, benchmark)
    assert values["stock_return_pct"] == 20 and values["alpha_pct"] == 10


def test_unresolved_metadata_does_not_consume_attempts():
    row = report(asset_type="stock", ticker="NVDA", currency=None)
    repo = Mock()
    repo.batches.return_value = [[row]]
    repo.instrument.return_value = None
    provider = Yahoo(NOW, lambda: False)
    metrics = process(repo, provider, NOW, False, None, False, lambda: False)
    assert metrics["planning_deferred"] == 1 and repo.instrument.call_count == 3
    assert not repo.claim.called and row["evaluation_attempts"] == 0


def test_shared_provider_failure_across_batches():
    repo = Mock()
    repo.batches.return_value = [
        [report(ticker="ETH-USD") for _ in range(5)],
        [report(ticker="ETH-USD") for _ in range(5)],
    ]
    repo.claim.side_effect = lambda row, *_: (uuid4(), 1)
    provider = Yahoo(NOW, lambda: False)
    provider._download = Mock(return_value=Problem("PROVIDER_UNAVAILABLE"))
    metrics = process(repo, provider, NOW, False, None, False, lambda: False)
    assert metrics["retry"] == 10
    assert provider._download.call_count == 3


def service_stock_rows(symbol, count, *, trader=None):
    from uuid import UUID

    return [
        report(
            analysis_id=UUID(int=index + 1),
            asset_type="stock",
            ticker=symbol,
            currency="USD",
            benchmark="SPY",
            trader=trader,
        )
        for index in range(count)
    ]


def service_prices(row):
    p = plan(row)

    def candle(day, price):
        return Bar(day, D(price), D(price), D(price), D(price), D(price))

    return Series(
        {
            row["reference_date"]: candle(row["reference_date"], 150),
            **{day: candle(day, 150 if day == p.days[0] else 160) for day in p.days},
        },
        {},
    )


def service_run(batches, responses, monkeypatch):
    from collections import Counter

    clock = [0.0]
    monkeypatch.setattr(
        "app.services.memory_evaluation.run.monotonic", lambda: clock[0]
    )
    monkeypatch.setattr(
        "app.services.memory_evaluation.run.sleep",
        lambda n: clock.__setitem__(0, clock[0] + n),
    )
    repo = Mock()
    repo.batches.return_value = batches
    repo.trader.side_effect = lambda row: row.get("trader")
    repo.claim.side_effect = lambda row, *_: (
        row["analysis_id"],
        min(2, row["evaluation_attempts"] + 1),
    )
    calls = Counter()
    provider = Yahoo(datetime(2026, 3, 1, tzinfo=UTC), lambda: False)

    def download(symbol, market, start):
        provider.requests += 1
        calls[symbol] += 1
        answer = responses[symbol]
        if isinstance(answer, list):
            answer = answer[min(calls[symbol] - 1, len(answer) - 1)]
        return answer

    provider._download = Mock(side_effect=download)
    metrics = process(
        repo,
        provider,
        datetime(2026, 3, 1, tzinfo=UTC),
        False,
        None,
        False,
        lambda: False,
    )
    return repo, provider, metrics, calls, clock[0]


def test_r07_failed_nvda_batches_leave_healthy_aapl_and_spy(monkeypatch):
    nvda = service_stock_rows("NVDA", 2)
    aapl = service_stock_rows("AAPL", 1)[0]
    repo, provider, m, calls, wait = service_run(
        [[nvda[0]], [nvda[1]], [aapl]],
        {
            "NVDA": Problem("PROVIDER_UNAVAILABLE"),
            "AAPL": service_prices(aapl),
            "SPY": service_prices(aapl),
        },
        monkeypatch,
    )
    assert calls == {"NVDA": 3, "AAPL": 1, "SPY": 1}
    assert wait == 20 and m["completed"] == 1 and m["retry"] == 2
    assert any(
        call.args[0] is aapl and "outcome" in call.args[2]
        for call in repo.finish.call_args_list
    )
    assert (
        m["provider_requests"] == 5
        and m["provider_retries"] == 2
        and provider.attempts.get(("SPY", "NASDAQ"), 0) == 0
    )


def test_r10_spy_failure_preserves_research_and_trader(monkeypatch):
    row = service_stock_rows("NVDA", 1, trader=trade())[0]
    repo, _, m, calls, wait = service_run(
        [[row]],
        {"NVDA": service_prices(row), "SPY": Problem("PROVIDER_UNAVAILABLE")},
        monkeypatch,
    )
    assert calls == {"NVDA": 1, "SPY": 3} and wait == 20
    values = repo.finish.call_args.args[2]
    trader = repo.finish.call_args.args[3]
    assert values["stock_return_pct"] > 0 and values["directional_result"] == "SUCCESS"
    assert all(
        values[key] is None
        for key in (
            "benchmark_start_price",
            "benchmark_end_price",
            "benchmark_return_pct",
            "alpha_pct",
            "relative_result",
        )
    )
    assert values["outcome"]["benchmark_reason"] == "BENCHMARK_PROVIDER_UNAVAILABLE"
    assert (
        trader["evaluation_result"] == "SUCCESS"
        and m["completed"] == 1
        and m["benchmark_unavailable"] == 1
    )


def test_r19_hundred_stocks_share_three_benchmark_failures(monkeypatch):
    rows = service_stock_rows("NVDA", 100)
    repo, _, m, calls, wait = service_run(
        [rows[:50], rows[50:]],
        {"NVDA": service_prices(rows[0]), "SPY": Problem("PROVIDER_UNAVAILABLE")},
        monkeypatch,
    )
    assert calls == {"NVDA": 1, "SPY": 3} and wait == 20
    assert m["completed"] == m["benchmark_unavailable"] == 100 and m["retry"] == 0
    assert repo.finish.call_count == 100


def test_wider_failed_fetch_preserves_narrow_success(monkeypatch):
    row = service_stock_rows("NVDA", 1)[0]
    data = service_prices(row)
    y = Yahoo(NOW, lambda: False)
    y._download = Mock(side_effect=[data, Problem("PROVIDER_UNAVAILABLE")])
    key = ("NVDA", "NASDAQ")
    assert y.fetch(key, REF) == data
    with pytest.raises(Problem):
        y.fetch(key, REF - DAY)
    assert y.fetch(key, REF) == data
    assert y.cache_start[key] == REF


def test_r08_stock_second_request_success_stops_third(monkeypatch):
    row = service_stock_rows("NVDA", 1)[0]
    _, _, m, calls, wait = service_run(
        [[row]],
        {
            "NVDA": [Problem("PROVIDER_UNAVAILABLE"), service_prices(row)],
            "SPY": service_prices(row),
        },
        monkeypatch,
    )
    assert calls == {"NVDA": 2, "SPY": 1} and wait == 5
    assert m["completed"] == 1 and m["provider_retries"] == 1


def test_r09_benchmark_third_request_succeeds(monkeypatch):
    row = service_stock_rows("NVDA", 1)[0]
    repo, _, m, calls, wait = service_run(
        [[row]],
        {
            "NVDA": service_prices(row),
            "SPY": [
                Problem("PROVIDER_UNAVAILABLE"),
                Problem("PROVIDER_UNAVAILABLE"),
                service_prices(row),
            ],
        },
        monkeypatch,
    )
    values = repo.finish.call_args.args[2]
    assert calls == {"NVDA": 1, "SPY": 3} and wait == 20
    assert values["alpha_pct"] is not None and m["benchmark_unavailable"] == 0


def test_r02_failed_other_symbol_keeps_cached_benchmark():
    row = service_stock_rows("NVDA", 1)[0]
    y = Yahoo(NOW, lambda: False)
    data = service_prices(row)
    y._download = Mock(
        side_effect=lambda symbol, *_: (
            data if symbol == "SPY" else Problem("PROVIDER_UNAVAILABLE")
        )
    )
    spy = ("SPY", "NASDAQ")
    assert y.fetch(spy, REF) == data
    with pytest.raises(Problem):
        y.fetch(("NVDA", "NASDAQ"), REF)
    assert y.fetch(spy, REF) == data
    assert y._download.call_count == 2 and y.cache[spy] is data


def test_r25_failures_share_round_waits(monkeypatch):
    from uuid import UUID

    nvda = service_stock_rows("NVDA", 1)[0]
    aapl = service_stock_rows("AAPL", 1)[0]
    aapl["analysis_id"] = UUID(int=2)
    _, _, m, calls, wait = service_run(
        [[nvda, aapl]],
        {
            "NVDA": Problem("PROVIDER_UNAVAILABLE"),
            "AAPL": Problem("PROVIDER_UNAVAILABLE"),
        },
        monkeypatch,
    )
    assert calls == {"NVDA": 3, "AAPL": 3} and wait == 20
    assert m["retry"] == 2 and m["provider_exhausted_symbols"] == 2


def test_r16_invalid_report_never_calls_provider(monkeypatch):
    row = service_stock_rows("NVDA", 1)[0]
    row["reference_price"] = D(0)
    _, _, m, calls, wait = service_run([[row]], {}, monkeypatch)
    assert m["failed"] == 1 and not calls and wait == 0


def test_r21_new_job_resets_provider_state():
    key = ("NVDA", "NASDAQ")
    y = Yahoo(NOW, lambda: False)
    y._download = Mock(return_value=Problem("PROVIDER_UNAVAILABLE"))
    for _ in range(3):
        with pytest.raises(Problem):
            y.fetch(key, REF)
        y.invalidate(key)
    assert not y.retryable(key)
    assert Yahoo(NOW, lambda: False).retryable(key)


def test_stock_third_success_then_benchmark_gets_full_retry_budget(monkeypatch):
    row = service_stock_rows("NVDA", 1)[0]
    good = service_prices(row)
    _, _, metrics, calls, wait = service_run(
        [[row]],
        {
            "NVDA": [
                Problem("PROVIDER_UNAVAILABLE"),
                Problem("PROVIDER_UNAVAILABLE"),
                good,
            ],
            "SPY": [
                Problem("PROVIDER_UNAVAILABLE"),
                Problem("PROVIDER_UNAVAILABLE"),
                good,
            ],
        },
        monkeypatch,
    )
    assert calls == {"NVDA": 3, "SPY": 3} and wait == 40
    assert metrics["completed"] == 1 and metrics["retry"] == 0


def test_independent_retry_deadlines_in_shared_round(monkeypatch):
    from uuid import UUID

    nvda = service_stock_rows("NVDA", 1)[0]
    aapl = service_stock_rows("AAPL", 1)[0]
    aapl["analysis_id"] = UUID(int=2)
    clock = [0.0]
    monkeypatch.setattr(
        "app.services.memory_evaluation.run.monotonic", lambda: clock[0]
    )
    monkeypatch.setattr(
        "app.services.memory_evaluation.run.sleep",
        lambda n: clock.__setitem__(0, clock[0] + n),
    )
    repo = Mock()
    repo.batches.return_value = [[nvda, aapl]]
    repo.trader.return_value = None
    repo.claim.side_effect = lambda row, *_: (row["analysis_id"], 1)
    y = Yahoo(datetime(2026, 3, 1, tzinfo=UTC), lambda: False)
    calls = []

    def download(symbol, market, start):
        calls.append((symbol, clock[0]))
        y.requests += 1
        count = sum(name == symbol for name, _ in calls)
        if symbol == "NVDA" or (symbol in ("AAPL", "SPY") and count == 1):
            return Problem("PROVIDER_UNAVAILABLE")
        return service_prices(aapl)

    y._download = Mock(side_effect=download)
    result = process(
        repo, y, datetime(2026, 3, 1, tzinfo=UTC), False, None, False, lambda: False
    )
    assert [time for symbol, time in calls if symbol == "NVDA"] == [0, 5, 20]
    assert [time for symbol, time in calls if symbol == "SPY"] == [5, 10]
    assert result["completed"] == 1 and result["retry"] == 1


def test_missing_stock_candle_does_not_consume_benchmark_budget(monkeypatch):
    row = service_stock_rows("NVDA", 1)[0]
    data = service_prices(row)
    del data.bars[plan(row).days[1]]
    _, provider, metrics, calls, wait = service_run(
        [[row]], {"NVDA": data, "SPY": service_prices(row)}, monkeypatch
    )
    assert calls == {"NVDA": 3} and wait == 20 and metrics["retry"] == 1
    assert provider.attempts.get(("SPY", "NASDAQ"), 0) == 0


def test_missing_benchmark_candle_preserves_stock_and_completes(monkeypatch):
    row = service_stock_rows("NVDA", 1)[0]
    stock = service_prices(row)
    benchmark = service_prices(row)
    del benchmark.bars[plan(row).due]
    repo, _, metrics, calls, wait = service_run(
        [[row]], {"NVDA": stock, "SPY": benchmark}, monkeypatch
    )
    assert calls == {"NVDA": 1, "SPY": 3} and wait == 20
    assert metrics["completed"] == 1 and metrics["benchmark_unavailable"] == 1
    assert (
        repo.finish.call_args.args[2]["outcome"]["benchmark_reason"]
        == "BENCHMARK_PROVIDER_UNAVAILABLE"
    )


def test_r05_r06_ten_batches_share_exhausted_budget_without_extra_wait(monkeypatch):
    rows = service_stock_rows("NVDA", 10)
    _, _, metrics, calls, wait = service_run(
        [[row] for row in rows], {"NVDA": Problem("PROVIDER_UNAVAILABLE")}, monkeypatch
    )
    assert calls == {"NVDA": 3}
    assert wait == 20 and metrics["retry"] == 10
    assert metrics["provider_exhausted_symbols"] == 1


def test_dirty_series_retains_valid_cache_for_other_report():
    row = service_stock_rows("NVDA", 1)[0]
    data = service_prices(row)
    y = Yahoo(NOW, lambda: False)
    y._download = Mock(return_value=data)
    key = ("NVDA", "NASDAQ")
    assert y.fetch(key, REF) == data
    y.invalidate(key)
    assert y.fetch(key, REF, lambda cached: cached.get(REF)) == data
    assert y._download.call_count == 1
