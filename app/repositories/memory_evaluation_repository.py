"""Short transactions. Every mutation is scoped to the report and its owner."""

import json
from contextlib import contextmanager
from datetime import date
from uuid import uuid4

from psycopg import sql
from psycopg.rows import dict_row
from psycopg.types.json import Jsonb


class LeaseLost(Exception):
    pass


OWNER = "user_id=%(user_id)s AND analysis_id=%(analysis_id)s"
UNCHANGED = (
    OWNER
    + """ AND status=%(status)s AND outcome IS NULL
 AND evaluation_attempts=%(evaluation_attempts)s
 AND evaluation_token IS NOT DISTINCT FROM %(evaluation_token)s
 AND evaluation_until IS NOT DISTINCT FROM %(evaluation_until)s
 AND evaluation_due_date IS NOT DISTINCT FROM %(evaluation_due_date)s
 AND next_evaluation_at IS NOT DISTINCT FROM %(next_evaluation_at)s"""
)
OWNED = (
    OWNER
    + """ AND status='EVALUATING' AND evaluation_token=%(token)s
 AND evaluation_until>clock_timestamp() AND outcome IS NULL"""
)


def update(cur, table, fields, params, where):
    assignments = sql.SQL(",").join(
        sql.SQL("{}={}").format(sql.Identifier(k), sql.Placeholder("v_" + k))
        for k in fields
    )
    query = sql.SQL("UPDATE analysis_backend.{} SET {} WHERE ").format(
        sql.Identifier(table), assignments
    ) + sql.SQL(where)
    cur.execute(query, params | {"v_" + k: v for k, v in fields.items()})
    if cur.rowcount != 1:
        raise LeaseLost


class Repository:
    def __init__(self, conn):
        self.conn = conn

    @contextmanager
    def cursor(self, row_factory=None):
        with self.conn.transaction(), self.conn.cursor(row_factory=row_factory) as cur:
            cur.execute("SET LOCAL ROLE finbot_memory_evaluator")
            cur.execute("SET LOCAL lock_timeout='3s'")
            cur.execute("SET LOCAL statement_timeout='10s'")
            yield cur

    def batches(self, cutoff, analysis_id, retry):
        after = None
        after_due = None
        while True:
            with self.cursor(dict_row) as cur:
                cur.execute(
                    """SELECT user_id,analysis_id,ticker,analysis_date,created_at,asset_type,currency,
                    analysis_horizon,target_trading_days,reference_price,reference_date,research_rating,
                    benchmark,status,evaluation_due_date,next_evaluation_at,evaluation_until,evaluation_token,evaluation_attempts
                    FROM analysis_backend.memory WHERE outcome IS NULL AND created_at<=%(now)s
                    AND (%(id)s::uuid IS NULL OR analysis_id=%(id)s)
                    AND (%(after)s::uuid IS NULL OR
                        (coalesce(evaluation_due_date,'9999-12-31'::date), analysis_id) > (%(after_due)s::date, %(after)s::uuid))
                    AND (%(retry)s OR evaluation_due_date IS NULL OR
                        (evaluation_due_date<=%(today)s AND (next_evaluation_at IS NULL OR next_evaluation_at<=%(now)s)))
                    AND CASE WHEN %(retry)s THEN status='FAILED' ELSE
                       status IN ('PENDING','RETRY') OR (status='EVALUATING' AND evaluation_until<=%(now)s) END
                    ORDER BY coalesce(evaluation_due_date,'9999-12-31'::date), analysis_id LIMIT 100""",
                    dict(
                        id=analysis_id,
                        now=cutoff,
                        today=cutoff.date(),
                        retry=retry,
                        after=after,
                        after_due=after_due,
                    ),
                )
                rows = cur.fetchall()
            if not rows:
                break
            after = rows[-1]["analysis_id"]
            after_due = rows[-1]["evaluation_due_date"] or date.max
            yield rows

    def schedule(self, row, due, ready):
        with self.cursor() as cur:
            update(
                cur,
                "memory",
                dict(
                    evaluation_due_date=due,
                    next_evaluation_at=ready,
                    status="RETRY" if row["status"] == "EVALUATING" else row["status"],
                    evaluation_token=None,
                    evaluation_until=None,
                ),
                row,
                UNCHANGED,
            )

    def claim(self, row, cutoff, retry, invalid=False):
        token = uuid4()
        with self.cursor() as cur:
            cur.execute(
                """UPDATE analysis_backend.memory SET status='EVALUATING',
                evaluation_token=%(token)s,evaluation_until=clock_timestamp()+interval '90 seconds',
                evaluation_attempts=CASE WHEN status='EVALUATING' THEN least(2,greatest(1,evaluation_attempts))
                ELSE least(2,evaluation_attempts+1) END WHERE """
                + UNCHANGED
                + """
                AND ((status IN ('PENDING','RETRY') AND NOT %(retry)s)
                 OR (status='FAILED' AND %(retry)s)
                 OR (status='EVALUATING' AND evaluation_until<=%(now)s AND NOT %(retry)s))
                AND (%(invalid)s OR evaluation_due_date<=%(today)s)
                AND (next_evaluation_at IS NULL OR next_evaluation_at<=%(now)s)
                RETURNING evaluation_attempts""",
                row
                | dict(
                    token=token,
                    now=cutoff,
                    today=cutoff.date(),
                    retry=retry,
                    invalid=invalid,
                ),
            )
            result = cur.fetchone()
            if not result:
                raise LeaseLost
            return token, result[0]

    def instrument(self, ticker):
        with self.conn.transaction(), self.conn.cursor(row_factory=dict_row) as cur:
            cur.execute("SET LOCAL ROLE lucrari_analysis_backend")
            cur.execute(
                "SELECT market,asset_type,currency FROM public.instruments WHERE symbol=%s AND market='NASDAQ100' AND asset_type='stock'",
                (ticker,),
            )
            return cur.fetchone()

    def trader(self, row):
        with self.cursor(dict_row) as cur:
            cur.execute(
                """SELECT action,execution_status,price_status,reference_price,reference_date,
                entry_price,stop_loss,trigger_price,trigger_rule,trigger_condition,sell_intent,entry_source
                FROM analysis_backend.trader_evaluations WHERE """
                + OWNER,
                row,
            )
            return cur.fetchone()

    def finish(self, row, token, values, trader=None):
        params = row | dict(token=token)
        with self.cursor() as cur:
            cur.execute("SELECT clock_timestamp()")
            now = cur.fetchone()[0]
            if trader is not None:
                update(
                    cur,
                    "trader_evaluations",
                    trader | dict(evaluated_at=now),
                    params,
                    OWNER + " AND evaluated_at IS NULL",
                )
            fields = (
                dict(
                    evaluation_token=None,
                    evaluation_until=None,
                    next_evaluation_at=None,
                    last_evaluation_code=None,
                )
                | values
            )
            if "outcome" in fields:
                fields.update(
                    status="EVALUATED",
                    resolved_at=now,
                    outcome=Jsonb(
                        fields["outcome"],
                        dumps=lambda obj: json.dumps(obj, default=str, allow_nan=False),
                    ),
                )
            update(cur, "memory", fields, params, OWNED)
