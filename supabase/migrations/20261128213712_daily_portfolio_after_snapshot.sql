-- Admit daily P&L only after the prior-day snapshot job has finished.
-- The five-minute worker continues to handle all other notification types.
BEGIN;

DO $migration$
DECLARE
    v_function regprocedure := 'public.notification_worker_prepare(timestamptz,uuid,text)'::regprocedure;
    v_definition text;
    v_old text := 'and s.snapshot_date = v_snapshot_day;';
    v_new text := $gate$and s.snapshot_date = v_snapshot_day
           and exists (
               select 1
                 from jobs.refresh_runs r
                where r.job_name = 'portfolio_snapshots_job'
                  and r.operation_type = 'portfolio_snapshot'
                  and r.execution_platform = 'aws_lambda'
                  and r.status in ('success', 'partial')
                  and r.finished_at is not null
                  and r.finished_at <= p_now
                  and r.finished_at >= ((v_snapshot_day + 1)::timestamp at time zone 'Europe/Istanbul')
                  and r.metrics ->> 'snapshot_date' = v_snapshot_day::text
                  and r.metrics ->> 'dry_run' = 'false'
           );$gate$;
BEGIN
    SELECT pg_catalog.pg_get_functiondef(v_function) INTO v_definition;
    IF v_definition IS NULL
       OR pg_catalog.strpos(v_definition, v_old) = 0
       OR pg_catalog.strpos(
           pg_catalog.substr(v_definition, pg_catalog.strpos(v_definition, v_old) + pg_catalog.length(v_old)),
           v_old
       ) <> 0
    THEN
        RAISE EXCEPTION 'Unexpected notification_worker_prepare body';
    END IF;
    EXECUTE pg_catalog.replace(v_definition, v_old, v_new);
END;
$migration$;

COMMIT;
