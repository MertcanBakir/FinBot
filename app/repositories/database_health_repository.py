"""Read-only database health queries."""

from psycopg import Connection


class DatabaseHealthRepository:
    @staticmethod
    def check_connectivity(conn: Connection) -> None:
        with conn.cursor() as cur:
            cur.execute("SELECT 1;")
            cur.fetchone()

    @staticmethod
    def list_expected_tables(conn: Connection) -> set[str]:
        with conn.cursor() as cur:
            cur.execute(
                """SELECT table_schema, table_name
                FROM information_schema.tables
                WHERE table_schema IN ('public', 'jobs')
                  AND table_type = 'BASE TABLE';"""
            )
            rows = cur.fetchall()
            return {f"{row[0]}.{row[1]}" for row in rows if row and len(row) > 1 and row[0] and row[1]}
