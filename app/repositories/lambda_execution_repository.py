"""Atomic Lambda lease and execution-key persistence."""

from psycopg import Connection


class LambdaExecutionRepository:
    @staticmethod
    def begin(conn: Connection, job_name, key, owner, lease_seconds):
        with conn.cursor() as cur:
            cur.execute(
                """INSERT INTO private.lambda_job_leases (job_name, owner_id, expires_at)
                   VALUES (%s, %s, clock_timestamp() + %s * interval '1 second')
                   ON CONFLICT (job_name) DO UPDATE
                   SET owner_id = EXCLUDED.owner_id, expires_at = EXCLUDED.expires_at
                   WHERE private.lambda_job_leases.expires_at <= clock_timestamp()
                   RETURNING owner_id""", (job_name, owner, lease_seconds),
            )
            if cur.fetchone() is None:
                return False
            # Any remaining running record belongs to a previous owner that
            # timed out before recording its outcome.
            cur.execute(
                "UPDATE private.job_execution_keys SET status = 'failed', finished_at = clock_timestamp() "
                "WHERE job_name = %s AND status = 'running'", (job_name,),
            )
            if key:
                cur.execute(
                    """INSERT INTO private.job_execution_keys (job_name, execution_key, status)
                       VALUES (%s, %s, 'running')
                       ON CONFLICT (job_name, execution_key) DO UPDATE
                       SET status = 'running', attempt_count = private.job_execution_keys.attempt_count + 1,
                           started_at = clock_timestamp(), finished_at = NULL
                       WHERE private.job_execution_keys.status = 'failed'
                       RETURNING status""", (job_name, key),
                )
                if cur.fetchone() is None:
                    cur.execute("DELETE FROM private.lambda_job_leases WHERE job_name = %s AND owner_id = %s", (job_name, owner))
                    return None

            return True

    @staticmethod
    def finish(conn: Connection, job_name, key, owner, status):
        with conn.cursor() as cur:
            # Lock and verify the owner before changing either record.
            cur.execute(
                "SELECT owner_id FROM private.lambda_job_leases WHERE job_name = %s AND owner_id = %s FOR UPDATE",
                (job_name, owner),
            )
            if cur.fetchone() is None:
                raise RuntimeError("Lambda job lease ownership was lost")
            if key:
                cur.execute(
                    "UPDATE private.job_execution_keys SET status = %s, finished_at = clock_timestamp() "
                    "WHERE job_name = %s AND execution_key = %s AND status = 'running'",
                    (status, job_name, key),
                )
            cur.execute("DELETE FROM private.lambda_job_leases WHERE job_name = %s AND owner_id = %s", (job_name, owner))
