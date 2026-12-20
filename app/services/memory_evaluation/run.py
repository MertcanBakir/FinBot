from collections import Counter
from datetime import UTC, datetime, time
from time import monotonic, sleep

import psycopg

from app.repositories.memory_evaluation_repository import LeaseLost

from .engine import evaluate
from .market import DAY, ZONES, Problem, SeriesProblem, plan, sessions


def classify_error(exc):
    """Classify known row failures without hiding connection or schema failures."""
    if isinstance(exc, Problem):
        return exc
    if isinstance(exc, (psycopg.DataError, psycopg.IntegrityError)):
        return Problem("RECORD_DATA_ERROR", True)
    if isinstance(exc, psycopg.Error):
        state = exc.sqlstate or ""
        if state.startswith(("40", "55")) or state == "57014":
            return Problem("RECORD_DB_TRANSIENT")
        return None
    if isinstance(
        exc, (ArithmeticError, ValueError, TypeError, KeyError, AttributeError)
    ):
        return Problem("INVALID_REPORT", True)
    return None


def retry_time(now):
    zone = ZONES["XIST"]
    next_day = now.astimezone(zone).date() + DAY
    return datetime.combine(next_day, time(1), zone).astimezone(UTC)


def benchmark_key(row, p):
    symbol = row["benchmark"]
    if not symbol:
        return None, "BENCHMARK_UNDEFINED"
    markets = {"SPY": "NASDAQ", "XU100.IS": "XIST"}
    market = markets.get(symbol)
    if market is None:
        return None, "UNSUPPORTED_BENCHMARK"
    if market != p.market:
        return None, "BENCHMARK_MARKET_MISMATCH"
    for d in (row["reference_date"], p.due):
        if d not in sessions(market, d.year):
            return None, "BENCHMARK_SESSION_CLOSED"
    return (symbol, market), None


def prepare(row, repo, now, dry, metrics):
    try:
        if (
            row.get("currency") is None
            and row.get("asset_type") == "stock"
            and not row.get("ticker", "").endswith(".IS")
        ):
            row["instrument_metadata"] = repo.instrument(row["ticker"])
        p = plan(row)
    except Problem as exc:
        if row["next_evaluation_at"] and row["next_evaluation_at"] > now:
            return None
        return exc
    ready = p.ready
    if row["status"] != "PENDING" and row["next_evaluation_at"]:
        ready = max(ready, row["next_evaluation_at"])
    if row["evaluation_due_date"] != p.due or ready != row["next_evaluation_at"]:
        if not dry:
            repo.schedule(row, p.due, ready)
        row.update(
            evaluation_due_date=p.due,
            next_evaluation_at=ready,
            evaluation_token=None,
            evaluation_until=None,
        )
        if row["status"] == "EVALUATING":
            row["status"] = "RETRY"
        metrics["planned"] += 1
    return p if now >= ready else None


def process(repo, provider, now, dry, analysis_id, retry, expired, metrics=None):
    m = (
        metrics
        if metrics is not None
        else Counter(
            dict.fromkeys(
                "pending planned due completed retry failed remaining simulated not_triggered not_evaluable lost".split(),
                0,
            )
        )
    )
    batches = iter(repo.batches(now, analysis_id, retry))
    while not expired():
        try:
            batch = next(batches)
        except StopIteration:
            break
        process_batch(repo, provider, now, dry, retry, expired, m, batch)
    if expired():
        m["scan_incomplete"] += 1
    m["unique_symbols"] = len(m.pop("_symbols", set()))
    m["provider_requests"] = provider.requests
    m["provider_retries"] = provider.retries
    m["provider_cache_hits"] = provider.cache_hits
    m["provider_exhausted_symbols"] = provider.exhausted
    return m


def process_batch(repo, provider, now, dry, retry, expired, m, batch):
    queue = []
    starts = {}
    planning = batch
    for attempt, delay in enumerate((0, 5, 15)):
        if attempt and planning:
            deadline = monotonic() + delay
            while monotonic() < deadline:
                if expired():
                    m["remaining"] += sum(
                        1
                        for row in planning
                        if row["evaluation_due_date"]
                        and row["evaluation_due_date"] <= now.date()
                    )
                    return
                sleep(min(0.25, deadline - monotonic()))
        deferred_planning = []
        for row in planning:
            if attempt == 0:
                m["pending"] += 1
            if expired():
                if (
                    row["evaluation_due_date"]
                    and row["evaluation_due_date"] <= now.date()
                ):
                    m["remaining"] += 1
                continue
            try:
                p = prepare(row, repo, now, dry, m)
                if isinstance(p, Problem) and not p.permanent:
                    raise p
            except LeaseLost:
                m["lost"] += 1
                continue
            except Exception as exc:
                problem = classify_error(exc)
                if problem is None:
                    raise
                m["planning_errors"] += 1
                if not problem.permanent:
                    if attempt < 2:
                        deferred_planning.append(row)
                    else:
                        m["planning_deferred"] += 1
                        m["error_" + problem.code] += 1
                    continue
                p = problem
            if p is None:
                continue
            keys = []
            reason = None
            if not isinstance(p, Problem):
                keys.append((row["ticker"], p.market))
                try:
                    benchmark, reason = benchmark_key(row, p)
                except Problem as exc:
                    queue.append((row, exc, [], None))
                    continue
                if benchmark:
                    keys.append(benchmark)
                for key in keys:
                    start = row["reference_date"]
                    starts[key] = min(start, starts.get(key, start))
            queue.append((row, p, keys, reason))
        planning = deferred_planning
        if not planning:
            break
    m["due"] += len(queue)
    m.setdefault("_symbols", set()).update(key[0] for key in starts)
    queue.sort(
        key=lambda item: (
            item[0]["evaluation_due_date"] or now.date(),
            item[0]["analysis_id"],
        )
    )
    pending = queue
    retry_keys = {}
    report_failures = Counter()
    while pending:
        delay = max(
            0.0,
            min((item[6] for item in pending if len(item) > 6), default=monotonic())
            - monotonic(),
        )
        if delay:
            deadline = monotonic() + delay
            while monotonic() < deadline:
                if expired():
                    m["remaining"] += len(pending)
                    pending = []
                    break
                sleep(min(0.25, deadline - monotonic()))
        if not pending:
            break
        # Failed series are retried once per round, shared by all reports.
        for key, ready_at in list(retry_keys.items()):
            if ready_at <= monotonic():
                provider.invalidate(key)
                del retry_keys[key]
        deferred = []
        for index, item in enumerate(pending):
            row, p, keys, reason = item[:4]
            token, attempts = item[4:6] if len(item) > 4 else (None, None)
            if len(item) > 6 and item[6] > monotonic():
                deferred.append(item)
                continue
            if expired():
                m["remaining"] += len(pending) - index + len(deferred)
                deferred = []
                break
            try:
                try:
                    if isinstance(p, Problem):
                        raise p
                    stock_key = keys[0]

                    def validate_stock(
                        series, reference=row["reference_date"], days=p.days
                    ):
                        series.get(reference)
                        for day in days:
                            series.get(day)

                    stock = provider.fetch(stock_key, starts[stock_key], validate_stock)
                    benchmark = None
                    benchmark_missing = False
                    if len(keys) > 1:
                        key = keys[1]

                        def validate_benchmark(
                            series, reference=row["reference_date"], due=p.due
                        ):
                            series.get(reference)
                            series.get(due)

                        try:
                            benchmark = provider.fetch(
                                key, starts[key], validate_benchmark
                            )
                        except SeriesProblem as exc:
                            if exc.retryable:
                                raise
                            reason = "BENCHMARK_PROVIDER_UNAVAILABLE"
                            benchmark_missing = True
                    row["trader"] = repo.trader(row)
                    values, trader = evaluate(row, p, stock, benchmark, reason=reason)
                    if expired():
                        raise TimeoutError
                    if not dry:
                        if token is None:
                            token, attempts = repo.claim(row, now, retry, False)
                        repo.finish(
                            row, token, values, trader if row["trader"] else None
                        )
                    m["completed"] += 1
                    m["benchmark_unavailable"] += int(benchmark_missing)
                    m["simulated"] += int("simulated_entry_date" in trader)
                    m["not_triggered"] += int(
                        trader.get("trigger_result") == "NOT_TRIGGERED"
                    )
                    m["not_evaluable"] += int(
                        trader["evaluation_result"] == "NOT_EVALUABLE"
                    )
                except TimeoutError:
                    m["remaining"] += len(pending) - index + len(deferred)
                    deferred = []
                    break
                except LeaseLost:
                    raise
                except Exception as exc:
                    problem = classify_error(exc)
                    if problem is None:
                        raise
                    if isinstance(exc, SeriesProblem):
                        can_retry = exc.retryable
                        failure_count = provider.attempts.get(exc.key, 0)
                    else:
                        report_failures[row["analysis_id"]] += 1
                        failure_count = report_failures[row["analysis_id"]]
                        can_retry = not problem.permanent and failure_count < 3
                    if can_retry:
                        ready_at = monotonic() + (5 if failure_count == 1 else 15)
                        if isinstance(exc, SeriesProblem):
                            retry_keys.setdefault(exc.key, ready_at)
                        deferred.append(
                            (row, p, keys, reason, token, attempts, ready_at)
                        )
                        continue
                    if expired():
                        m["remaining"] += len(pending) - index + len(deferred)
                        deferred = []
                        break
                    if attempts is None:
                        attempts = min(
                            2,
                            row["evaluation_attempts"]
                            + int(row["status"] != "EVALUATING"),
                        )
                    if not dry and token is None:
                        token, attempts = repo.claim(
                            row, now, retry, isinstance(p, Problem)
                        )
                    status = "FAILED" if problem.permanent or attempts >= 2 else "RETRY"
                    if not dry:
                        try:
                            repo.finish(
                                row,
                                token,
                                dict(
                                    status=status,
                                    last_evaluation_code=problem.code,
                                    next_evaluation_at=retry_time(now)
                                    if status == "RETRY"
                                    else None,
                                ),
                            )
                        except LeaseLost:
                            raise
                        except Exception as save_exc:
                            if classify_error(save_exc) is None:
                                raise
                            # The owned lease remains in place for the existing recovery path.
                            m["status_save_failed"] += 1
                            m["error_STATUS_SAVE_FAILED"] += 1
                            continue
                    m[status.lower()] += 1
                    m["error_" + problem.code] += 1
            except LeaseLost:
                m["lost"] += 1
            except Exception as exc:
                problem = classify_error(exc)
                if problem is None:
                    raise
                # Claim failures have no ownership token and can be retried safely.
                report_failures[row["analysis_id"]] += 1
                failure_count = report_failures[row["analysis_id"]]
                if not problem.permanent and failure_count < 3:
                    ready_at = monotonic() + (5 if failure_count == 1 else 15)
                    deferred.append((row, p, keys, reason, token, attempts, ready_at))
                    continue
                m["status_save_failed"] += 1
                m["error_" + problem.code] += 1
        pending = deferred
    m["provider_requests"] = provider.requests
    return m
