SET LOCAL lock_timeout='5s';
DO $$
DECLARE
    tab text;
    required text[];
    target regclass;
BEGIN
    FOREACH tab IN ARRAY ARRAY['memory','trader_evaluations','analysis_stats'] LOOP
        target := ('analysis_backend.' || tab)::regclass;
        required := CASE tab
            WHEN 'memory' THEN string_to_array('analysis_id user_id ticker analysis_date created_at decision outcome resolved_at evaluation_token evaluation_until next_evaluation_at evaluation_attempts last_evaluation_code job_id sector asset_type analysis_horizon target_trading_days finbotagents_version source status report_quality research_rating reference_price reference_date currency benchmark excluded_reason evaluation_due_date evaluation_start_date evaluation_end_date evaluation_start_price evaluation_end_price stock_return_pct benchmark_return_pct alpha_pct max_drawdown_pct max_upside_pct period_high period_low directional_result relative_result evaluation_summary',' ')
            WHEN 'trader_evaluations' THEN string_to_array('analysis_id user_id action execution_status price_status reference_price reference_date entry_price stop_loss trigger_price trigger_rule trigger_condition sell_intent entry_source stop_source timing_reasoning created_at trigger_result triggered_at days_to_trigger entry_reached simulated_entry_price simulated_entry_date stop_hit stop_hit_date simulated_exit_price simulated_exit_date exit_reason simulated_return_pct max_favorable_excursion_pct max_adverse_excursion_pct evaluation_result evaluation_summary evaluated_at',' ')
            ELSE ARRAY['analysis_id','user_id','total_tokens'] END;
        IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid=target)
           OR NOT required <@ (SELECT array_agg(attname::text) FROM pg_attribute WHERE attrelid=target AND attnum>0 AND NOT attisdropped)
           OR has_table_privilege('authenticated',target,'INSERT,UPDATE,DELETE')
           OR has_table_privilege('anon',target,'INSERT,UPDATE,DELETE')
           OR NOT EXISTS (SELECT FROM pg_constraint WHERE conrelid=target AND contype='f'
             AND pg_get_constraintdef(oid) LIKE CASE WHEN tab='memory'
               THEN 'FOREIGN KEY (user_id, job_id) REFERENCES analysis_backend.jobs(user_id, id)%'
               ELSE 'FOREIGN KEY (user_id, analysis_id) REFERENCES analysis_backend.memory(user_id, analysis_id)%' END)
        THEN RAISE EXCEPTION 'Incompatible central schema: %',tab; END IF;
    END LOOP;
    IF to_regclass('analysis_backend.memory_due_status') IS NULL OR to_regclass('analysis_backend.trader_results') IS NULL THEN
        RAISE EXCEPTION 'Missing central indexes';
    END IF;
END $$;

ALTER TABLE analysis_backend.memory
    ADD COLUMN IF NOT EXISTS neutral_threshold_pct numeric,
    ADD COLUMN IF NOT EXISTS benchmark_start_price numeric,
    ADD COLUMN IF NOT EXISTS benchmark_end_price numeric;
ALTER TABLE analysis_backend.trader_evaluations
    ADD COLUMN IF NOT EXISTS holding_trading_days integer,
    ADD COLUMN IF NOT EXISTS risk_reward_realized numeric,
    ADD COLUMN IF NOT EXISTS exit_advantage_pct numeric,
    ADD COLUMN IF NOT EXISTS opportunity_cost_pct numeric,
    ADD COLUMN IF NOT EXISTS timing_result text;

DO $$
DECLARE
    old_check text;
    health text := pg_get_functiondef('public.get_mobile_system_health()'::regprocedure);
    marker text := '(''inflation_benchmark_job''::text';
BEGIN
    IF EXISTS (
        SELECT FROM (VALUES
            ('memory','neutral_threshold_pct','numeric'),
            ('memory','benchmark_start_price','numeric'),
            ('memory','benchmark_end_price','numeric'),
            ('trader_evaluations','holding_trading_days','integer'),
            ('trader_evaluations','risk_reward_realized','numeric'),
            ('trader_evaluations','exit_advantage_pct','numeric'),
            ('trader_evaluations','opportunity_cost_pct','numeric'),
            ('trader_evaluations','timing_result','text')
        ) AS expected(tab,col,kind)
        WHERE NOT EXISTS (
            SELECT FROM information_schema.columns c
            WHERE c.table_schema='analysis_backend' AND c.table_name=expected.tab
              AND c.column_name=expected.col AND c.data_type=expected.kind
              AND c.is_nullable='YES' AND c.column_default IS NULL
        )
    ) THEN RAISE EXCEPTION 'Incompatible evaluation columns'; END IF;
    SELECT pg_get_expr(conbin,conrelid) INTO STRICT old_check FROM pg_constraint
    WHERE conrelid='jobs.refresh_runs'::regclass AND conname='refresh_runs_operation_type_check';
    IF position('memory_evaluation' in old_check)=0 THEN
        ALTER TABLE jobs.refresh_runs DROP CONSTRAINT refresh_runs_operation_type_check;
        EXECUTE format('ALTER TABLE jobs.refresh_runs ADD CONSTRAINT refresh_runs_operation_type_check CHECK ((%s) OR operation_type=''memory_evaluation'')',old_check);
    END IF;
    IF position('MEMORY_EVALUATION' in health)=0 THEN
        IF position(marker in health)=0 THEN RAISE EXCEPTION 'Unknown health catalog'; END IF;
        EXECUTE replace(health,marker,
            $row$('memory_evaluation_job'::text, 'MEMORY_EVALUATION'::text, 'analysis'::text, 'Analiz Performans Değerlendirmesi'::text, 12, interval '36 hours', interval '48 hours'),
            $row$ || marker);
    END IF;
END $$;

-- Transactions use this role only for the two private evaluation tables.
DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname='finbot_memory_evaluator') THEN
        CREATE ROLE finbot_memory_evaluator NOLOGIN;
    ELSIF EXISTS (SELECT FROM pg_roles WHERE rolname='finbot_memory_evaluator'
                  AND (rolcanlogin OR rolbypassrls OR rolsuper)) THEN
        RAISE EXCEPTION 'Unsafe evaluator role';
    END IF;
    IF pg_has_role('anon','finbot_memory_evaluator','MEMBER')
       OR pg_has_role('authenticated','finbot_memory_evaluator','MEMBER') THEN
        RAISE EXCEPTION 'Unexpected mobile role membership';
    END IF;
END $$;
GRANT finbot_memory_evaluator TO postgres;
GRANT USAGE ON SCHEMA analysis_backend TO finbot_memory_evaluator;
GRANT SELECT (user_id,analysis_id,ticker,analysis_date,created_at,asset_type,currency,
    analysis_horizon,target_trading_days,reference_price,reference_date,research_rating,
    benchmark,status,evaluation_due_date,next_evaluation_at,evaluation_until,evaluation_token,evaluation_attempts,outcome),
    UPDATE (status,evaluation_due_date,next_evaluation_at,evaluation_until,evaluation_token,evaluation_attempts,
    last_evaluation_code,outcome,resolved_at,evaluation_start_date,evaluation_end_date,evaluation_start_price,
    evaluation_end_price,stock_return_pct,benchmark_start_price,benchmark_end_price,benchmark_return_pct,
    alpha_pct,directional_result,relative_result,neutral_threshold_pct,max_drawdown_pct,max_upside_pct,
    period_high,period_low,evaluation_summary)
ON analysis_backend.memory TO finbot_memory_evaluator;
GRANT SELECT (user_id,analysis_id,action,execution_status,price_status,reference_price,reference_date,
    entry_price,stop_loss,trigger_price,trigger_rule,trigger_condition,sell_intent,entry_source,evaluated_at),
    UPDATE (evaluated_at,evaluation_result,evaluation_summary,trigger_result,triggered_at,days_to_trigger,
    entry_reached,simulated_entry_price,simulated_entry_date,stop_hit,stop_hit_date,simulated_exit_price,
    simulated_exit_date,exit_reason,simulated_return_pct,max_favorable_excursion_pct,max_adverse_excursion_pct,
    holding_trading_days,risk_reward_realized,exit_advantage_pct,opportunity_cost_pct,timing_result)
ON analysis_backend.trader_evaluations TO finbot_memory_evaluator;
DROP POLICY IF EXISTS evaluator_memory ON analysis_backend.memory;
CREATE POLICY evaluator_memory ON analysis_backend.memory TO finbot_memory_evaluator
    USING (status IN ('PENDING','RETRY','FAILED','EVALUATING'))
    WITH CHECK (status IN ('PENDING','RETRY','FAILED','EVALUATING','EVALUATED'));
DROP POLICY IF EXISTS evaluator_trader ON analysis_backend.trader_evaluations;
CREATE POLICY evaluator_trader ON analysis_backend.trader_evaluations TO finbot_memory_evaluator
    USING (evaluated_at IS NULL) WITH CHECK (true);
