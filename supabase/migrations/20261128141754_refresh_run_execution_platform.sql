-- Distinguish the runtime platform from the scheduled/manual trigger type.
-- Historical rows remain NULL because a missing GitHub ID does not prove a platform.
BEGIN;

ALTER TABLE public.refresh_runs
    DROP COLUMN target_year,
    ADD COLUMN execution_platform text;

ALTER TABLE public.refresh_runs
    ADD CONSTRAINT refresh_runs_execution_platform_check
    CHECK (execution_platform IS NULL OR execution_platform IN (
        'github_actions', 'aws_lambda', 'supabase_edge', 'local'
    ));

-- This Edge RPC writes refresh_runs directly, outside the Python repository.
-- Preserve its existing SECURITY DEFINER, search_path, and EXECUTE grants.
CREATE OR REPLACE FUNCTION public.notification_worker_start_tracking(
    p_started_at timestamptz,
    p_prepared_count integer
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_run_id uuid;
BEGIN
    IF p_started_at IS NULL OR p_prepared_count IS NULL OR p_prepared_count < 0 THEN
        RAISE EXCEPTION USING errcode = '22023', message = 'notification_worker_invalid_request';
    END IF;

    INSERT INTO public.refresh_runs (
        job_name, trigger_type, execution_platform, started_at, status, sync_action,
        fresh_event_count, final_event_count, warnings, metrics,
        operation_type, provider_id, scope, notification_status
    )
    VALUES (
        'push_notifications_batch', 'scheduled', 'supabase_edge', p_started_at, 'running', NULL,
        0, 0, '[]'::jsonb,
        pg_catalog.jsonb_build_object(
            'runtime', 'supabase_edge_cron',
            'prepared_count', p_prepared_count,
            'cron_interval_minutes', 5
        ),
        'notification_dispatch', NULL, 'PUSH', 'not_required'
    )
    RETURNING id INTO v_run_id;
    RETURN v_run_id;
END;
$function$;

COMMIT;
