-- Move operational job state out of Data API schemas without changing table OIDs.
-- Existing foreign keys, indexes, and table policies follow the moved relations.
BEGIN;

CREATE SCHEMA IF NOT EXISTS jobs;
REVOKE ALL ON SCHEMA jobs FROM PUBLIC, anon, authenticated;
GRANT USAGE ON SCHEMA jobs TO service_role;

ALTER TABLE public.refresh_runs SET SCHEMA jobs;
ALTER TABLE public.provider_run_results SET SCHEMA jobs;
ALTER TABLE public.data_providers SET SCHEMA jobs;
ALTER TABLE private.job_execution_keys SET SCHEMA jobs;
ALTER TABLE private.lambda_job_leases SET SCHEMA jobs;

ALTER TABLE jobs.refresh_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE jobs.provider_run_results ENABLE ROW LEVEL SECURITY;
ALTER TABLE jobs.data_providers ENABLE ROW LEVEL SECURITY;
ALTER TABLE jobs.job_execution_keys ENABLE ROW LEVEL SECURITY;
ALTER TABLE jobs.lambda_job_leases ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON
    jobs.refresh_runs, jobs.provider_run_results, jobs.data_providers,
    jobs.job_execution_keys, jobs.lambda_job_leases
FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON
    jobs.refresh_runs, jobs.provider_run_results, jobs.data_providers,
    jobs.job_execution_keys, jobs.lambda_job_leases
TO service_role;

-- PostgreSQL rewrites FK targets on SET SCHEMA (OID-based), but stored SQL/PLpgSQL
-- function bodies require an explicit refresh. Keep function signatures, grants,
-- SECURITY DEFINER/INVOKER and their original search_path settings unchanged.
DO $migration$
DECLARE
    signature text;
    function_oid regprocedure;
    definition text;
BEGIN
    FOREACH signature IN ARRAY ARRAY[
        'public.get_mobile_system_health()',
        'public.notification_worker_start_tracking(timestamptz,integer)',
        'public.notification_worker_finish_tracking(uuid,timestamptz,text,jsonb,text)',
        'notifications.earnings_source_fresh(date,timestamptz)'
    ] LOOP
        function_oid := pg_catalog.to_regprocedure(signature);
        IF function_oid IS NULL THEN
            RAISE EXCEPTION 'Missing job tracking function: %', signature;
        END IF;
        SELECT pg_catalog.pg_get_functiondef(function_oid) INTO definition;
        IF pg_catalog.strpos(definition, 'public.refresh_runs') = 0 THEN
            RAISE EXCEPTION 'Unexpected job tracking function body: %', signature;
        END IF;
        EXECUTE pg_catalog.replace(definition, 'public.refresh_runs', 'jobs.refresh_runs');
    END LOOP;
END;
$migration$;

-- Fail closed if another SQL function was added with an old, hard-coded schema.
DO $migration$
DECLARE
    stale_count integer;
BEGIN
    SELECT count(*) INTO stale_count
    FROM pg_catalog.pg_proc AS p
    JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
    WHERE n.nspname IN ('public', 'private', 'notifications')
      AND (p.prosrc LIKE '%public.refresh_runs%'
        OR p.prosrc LIKE '%public.provider_run_results%'
        OR p.prosrc LIKE '%public.data_providers%'
        OR p.prosrc LIKE '%private.job_execution_keys%'
        OR p.prosrc LIKE '%private.lambda_job_leases%');
    IF stale_count <> 0 THEN
        RAISE EXCEPTION 'Job tracking functions still reference the old schemas: %', stale_count;
    END IF;
END;
$migration$;

-- Fail the migration atomically if a known FK did not follow the moved table.
DO $migration$
DECLARE
    found_count integer;
BEGIN
    SELECT count(*) INTO found_count
    FROM pg_catalog.pg_constraint AS c
    JOIN pg_catalog.pg_class AS source ON source.oid = c.conrelid
    JOIN pg_catalog.pg_namespace AS ns ON ns.oid = source.relnamespace
    WHERE c.contype = 'f'
      AND ns.nspname = 'public'
      AND source.relname IN ('earnings_events', 'economic_events')
      AND c.confrelid IN ('jobs.refresh_runs'::regclass, 'jobs.data_providers'::regclass);
    IF found_count <> 4 THEN
        RAISE EXCEPTION 'Job tracking FK migration incomplete: % of 4', found_count;
    END IF;
END;
$migration$;

COMMIT;
