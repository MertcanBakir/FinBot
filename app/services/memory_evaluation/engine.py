"""Deterministic scoring on validated, split-normalized daily candles."""

import re
from decimal import Decimal as D
from decimal import localcontext

from .market import ZONES


def pct(start, end):
    return 100 * (end - start) / start


def score(rating, value, t):
    if rating == "Hold":
        return "SUCCESS" if abs(value) <= t else "FAILURE"
    signed = value if rating == "Buy" else -value
    return "SUCCESS" if signed > t else "FAILURE" if signed < -t else "NEUTRAL"


def plain_condition(text, rule, level, ticker=None):
    if not text:
        return True
    text = " ".join(text.casefold().split()).rstrip(".")
    number = r"(?P<price>\d+(?:[.,]\d+)?)"
    above = rule == "close_above"
    english = "above|>" if above else "below|<"
    turkish = "üzerinde" if above else "altında"
    patterns = [
        rf"(?:daily )?close (?:{english}) \$?{number}",
        rf"(?:(?P<ticker>[a-z][a-z0-9.-]*) )?(?:daily )?closes? (?:{english}) \$?{number}",
        rf"{number} (?:doların )?(?:{turkish}) (?:günlük )?kapanış",
        rf"(?:günlük )?kapanış {number}(?: usd)? (?:{turkish})(?: olmalı)?",
    ]
    for pattern in patterns:
        match = re.fullmatch(pattern, text)
        if match:
            mentioned = match.groupdict().get("ticker")
            return (
                not mentioned or (ticker is not None and mentioned == ticker.casefold())
            ) and D(match["price"].replace(",", ".")) == level
    return False


def position(bars, d, stop):
    entry = bars[0].open
    if d * (entry - stop) <= 0:
        return dict(
            evaluation_result="NOT_ENTERED",
            entry_reached=False,
            evaluation_summary="GAP_INVALIDATED_STOP",
        )
    best = worst = D(0)
    hit = False
    for count, b in enumerate(bars, 1):  # noqa: B007 - includes exit day
        favorable, adverse = (b.high, b.low) if d == 1 else (b.low, b.high)
        if d * (adverse - stop) <= 0:
            hit = True
            gap = d * (b.open - stop) <= 0
            exit_price = b.open if gap else stop
            best = max(best, d * pct(entry, b.open))
            if not gap and d * pct(entry, favorable) > best:
                best = None
            worst = min(worst, d * pct(entry, exit_price))
            break
        best = max(best, d * pct(entry, favorable))
        worst = min(worst, d * pct(entry, adverse))
        exit_price = b.close
    ret = d * pct(entry, exit_price)
    result = "SUCCESS" if ret > 0 else "FAILURE" if ret < 0 else "BREAKEVEN"
    return dict(
        evaluation_result=result,
        entry_reached=True,
        simulated_entry_price=entry,
        simulated_entry_date=bars[0].day,
        simulated_exit_price=exit_price,
        simulated_exit_date=b.day,
        stop_hit=hit,
        stop_hit_date=b.day if hit else None,
        exit_reason="STOP_LOSS" if hit else "HORIZON_END",
        holding_trading_days=count,
        simulated_return_pct=ret,
        risk_reward_realized=d * (exit_price - entry) / abs(entry - stop),
        max_favorable_excursion_pct=best,
        max_adverse_excursion_pct=worst,
        evaluation_summary=result + (" MFE_UNKNOWN_STOP_ORDER" if best is None else ""),
    )


def simulate(p, bars, rating, t, factor, ticker=None):
    def invalid(reason, **fields):
        return dict(
            evaluation_result="NOT_EVALUABLE", evaluation_summary=reason, **fields
        )

    if not p:
        return invalid("MISSING_TRADER")
    action = p["action"]
    mode = p["execution_status"]
    status = p["price_status"]
    final = bars[-1].close
    if (
        (action, mode, status) == ("Hold", "wait", "no_trade")
        and p.get("entry_price") is None
        and p.get("stop_loss") is None
    ):
        move = pct(bars[0].open, final)
        cost = {"Buy": move, "Sell": -move, "Hold": abs(move)}[rating]
        return dict(
            evaluation_result="NO_TRADE",
            evaluation_summary="WAIT_" + rating.upper(),
            opportunity_cost_pct=cost,
            timing_result=score("Hold" if rating == "Hold" else "Sell", cost, t),
        )
    intent = p.get("sell_intent")
    if (
        status != "ready"
        or action not in ("Buy", "Sell")
        or (action == "Sell" and intent not in ("exit", "short"))
        or (action == "Buy" and intent)
    ):
        return invalid("INVALID_PLAN")
    fields = {}
    i = 0
    if mode == "conditional":
        rule = p.get("trigger_rule")
        level = p.get("trigger_price")
        if (
            rule not in ("close_above", "close_below")
            or not level
            or level <= 0
            or not plain_condition(p.get("trigger_condition"), rule, level, ticker)
        ):
            return invalid("TRIGGER_UNVERIFIABLE", trigger_result="UNVERIFIABLE")
        for i, b in enumerate(bars, 1):
            if (
                b.close > level / factor
                if rule == "close_above"
                else b.close < level / factor
            ):
                fields.update(
                    trigger_result="TRIGGERED", triggered_at=b.day, days_to_trigger=i
                )
                break
        else:
            return dict(
                trigger_result="NOT_TRIGGERED",
                entry_reached=False,
                evaluation_result="NOT_TRIGGERED",
                evaluation_summary="NOT_TRIGGERED",
            )
        source = "trigger"
    elif mode == "act_now":
        level = p["reference_price"]
        source = "reference_close"
    else:
        return invalid("INVALID_MODE")
    if p.get("entry_source") not in (source, "trader") or p.get("entry_price") != level:
        return invalid("UNKNOWN_ORDER", **fields)
    if i == len(bars):
        return dict(
            **fields,
            evaluation_result="NOT_ENTERED",
            entry_reached=False,
            evaluation_summary="NO_NEXT_SESSION",
        )
    if intent == "exit":
        x = bars[i].open
        advantage = -pct(x, final)
        return dict(
            **fields,
            evaluation_result="NO_TRADE",
            evaluation_summary="SIGNAL_EXIT",
            simulated_exit_price=x,
            simulated_exit_date=bars[i].day,
            exit_reason="SIGNAL_EXIT",
            exit_advantage_pct=advantage,
            timing_result=score("Buy", advantage, t),
        )
    d = 1 if action == "Buy" else -1
    stop = p.get("stop_loss")
    if not stop or stop <= 0 or d * (level - stop) <= 0:
        return invalid("INVALID_STOP", **fields)
    return fields | position(bars[i:], d, stop / factor)


def evaluate(row, plan, series, benchmark=None, reason=None):
    with localcontext() as ctx:
        ctx.prec = 48
        return _evaluate(row, plan, series, benchmark, reason)


def _evaluate(row, plan, series, benchmark, reason):
    ref = row["reference_date"]
    factor = series.scale(ref, row["reference_price"])
    start = series.get(ref)
    bars = [series.get(d) for d in plan.days]
    end = bars[-1]
    rating = row["research_rating"]
    t = plan.threshold
    r = pct(start.adjusted, end.adjusted)
    first = last = br = alpha = relative = None
    if benchmark:
        first = benchmark.get(ref).adjusted
        last = benchmark.get(end.day).adjusted
        br = pct(first, last)
        alpha = r - br
        relative = score(rating, alpha, t)
    peak = start.adjusted
    drawdown = D(0)
    for bar in bars:
        peak = max(peak, bar.adjusted)
        drawdown = min(drawdown, pct(peak, bar.adjusted))
    high = max(b.high for b in bars)
    low = min(b.low for b in bars)
    p = row.get("trader")
    try:
        if p and (
            p.get("reference_price") != row["reference_price"]
            or p.get("reference_date") != ref
        ):
            trader = dict(
                evaluation_result="NOT_EVALUABLE",
                evaluation_summary="PLAN_REFERENCE_MISMATCH",
            )
        else:
            trader = simulate(p, bars, rating, t, factor, row["ticker"])
    except (KeyError, TypeError, ValueError, ArithmeticError):
        trader = dict(
            evaluation_result="NOT_EVALUABLE", evaluation_summary="INVALID_PLAN"
        )
    direction = score(rating, r, t)
    summary = f"{rating} {direction} | Getiri %{r:.2f}"
    if alpha is not None:
        summary += f" | Alpha {alpha:+.2f} puan"
    summary += f" | Trader {trader['evaluation_result']}"
    if "stop_hit" in trader:
        summary += " | Stop " + ("tetiklendi" if trader["stop_hit"] else "tetiklenmedi")
    values = dict(
        evaluation_start_date=ref,
        evaluation_end_date=end.day,
        evaluation_start_price=start.adjusted,
        evaluation_end_price=end.adjusted,
        stock_return_pct=r,
        benchmark_start_price=first,
        benchmark_end_price=last,
        benchmark_return_pct=br,
        alpha_pct=alpha,
        directional_result=direction,
        relative_result=relative,
        neutral_threshold_pct=t,
        max_drawdown_pct=drawdown,
        max_upside_pct=max(D(0), pct(start.close, high)),
        period_high=high,
        period_low=low,
        evaluation_summary=summary[:350],
    )
    values["outcome"] = dict(
        research=values.copy(),
        rating=rating,
        horizon=row["analysis_horizon"],
        day_zero=max(
            row["analysis_date"],
            row["created_at"].astimezone(ZONES[plan.market]).date(),
        ),
        ready_at=plan.ready,
        benchmark=row["benchmark"],
        benchmark_reason=reason,
        market=plan.market,
        first_session=bars[0].day,
        sessions=len(bars),
        reference_price=row["reference_price"],
        reference_close=start.close,
        final_close=end.close,
        split_factor=factor,
        reference_tolerance_pct="0.1",
        research_basis="Yahoo adjusted close",
        trader_basis="split-only OHLC, next open, zero costs",
        trader_inputs={
            k: p.get(k)
            for k in (
                "action",
                "execution_status",
                "price_status",
                "entry_price",
                "entry_source",
                "trigger_rule",
                "trigger_price",
                "stop_loss",
                "sell_intent",
            )
        }
        if p
        else None,
        trader=trader,
        comparison=trader["evaluation_summary"]
        if trader["evaluation_result"] == "NO_TRADE"
        else None,
    )
    return values, trader
