"""Portfolio snapshot database operations. Callers own commit or rollback."""

from datetime import date
from uuid import UUID

from psycopg import Connection


class PortfolioSnapshotRepository:
    @staticmethod
    def find_missing_price_symbols(conn: Connection, portfolio_id: UUID, snapshot_date: date) -> list[str]:
        with conn.cursor() as cur:
            cur.execute(
                """
                    SELECT i.symbol
                    FROM public.portfolio_instruments pi
                    JOIN public.instruments i ON i.id = pi.instrument_id
                    CROSS JOIN LATERAL private.get_portfolio_position_summary_at(
                        %s,
                        i.id,
                        (((%s::date + 1)::timestamp AT TIME ZONE 'Europe/Istanbul')
                            - interval '1 microsecond')
                    ) s
                    LEFT JOIN public.instrument_latest_prices lp
                      ON lp.instrument_id = i.id
                    WHERE pi.portfolio_id = %s
                      AND s.current_quantity > 0
                      AND (lp.price IS NULL OR lp.price <= 0)
                    ORDER BY i.symbol
                """,
                (portfolio_id, snapshot_date, portfolio_id),
            )
            return [row[0] for row in cur.fetchall()]

    @staticmethod
    def list_active_portfolio_ids(conn: Connection) -> list[UUID]:
        with conn.cursor() as cur:
            cur.execute("SELECT id FROM public.portfolios WHERE archived_at IS NULL ORDER BY id")
            return [row[0] for row in cur.fetchall()]

    @staticmethod
    def resolve_daily_snapshot(conn: Connection, portfolio_id: UUID, snapshot_date: date):
        with conn.cursor() as cur:
            cur.execute("SELECT private.resolve_daily_portfolio_snapshot(%s, %s)", (portfolio_id, snapshot_date))
            return cur.fetchone()[0]
