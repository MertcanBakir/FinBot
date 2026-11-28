"""Read-only database health queries."""

from psycopg import Connection


class DatabaseHealthRepository:
    @staticmethod
    def check_connectivity(conn: Connection) -> None:
        with conn.cursor() as cur:
            cur.execute("SELECT 1;")
            cur.fetchone()

    @staticmethod
    def list_public_tables(conn: Connection) -> set[str]:
        with conn.cursor() as cur:
            cur.execute(
                """SELECT table_name
                FROM information_schema.tables
                WHERE table_schema = 'public'
                  AND table_type = 'BASE TABLE';"""
            )
            rows = cur.fetchall()
            return {row[0] for row in rows if row and row[0]}
