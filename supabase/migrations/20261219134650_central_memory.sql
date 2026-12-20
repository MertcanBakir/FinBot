-- Reconcile remote revision with the portable FinBotAgents v2 transition.
-- Production's one-off legacy row count assertion is not a schema invariant.
SET LOCAL lock_timeout='5s';
DO $central$
BEGIN
IF to_regclass('analysis_backend.trader_evaluations') IS NOT NULL OR
   to_regclass('analysis_backend.analysis_stats') IS NOT NULL OR
   EXISTS (SELECT FROM information_schema.columns WHERE table_schema='analysis_backend' AND table_name='memory' AND column_name='status') THEN
    IF to_regclass('analysis_backend.trader_evaluations') IS NULL OR to_regclass('analysis_backend.analysis_stats') IS NULL THEN
        RAISE EXCEPTION 'Incomplete central memory';
    END IF;
    PERFORM m.status,t.action,s.total_tokens FROM analysis_backend.memory m, analysis_backend.trader_evaluations t, analysis_backend.analysis_stats s LIMIT 0;
    RETURN;
END IF;
LOCK TABLE analysis_backend.jobs, analysis_backend.memory IN ACCESS EXCLUSIVE MODE;
BEGIN
    IF NOT EXISTS (SELECT FROM analysis_backend.schema_revision WHERE revision=2)
       OR EXISTS (SELECT FROM analysis_backend.jobs WHERE status IN ('reserved','running')) THEN
        RAISE EXCEPTION 'central memory requires idle schema v2';
    END IF;
END;

ALTER TABLE analysis_backend.memory
    ADD COLUMN job_id uuid,
    ADD COLUMN sector text,
    ADD COLUMN asset_type text,
    ADD COLUMN analysis_horizon text,
    ADD COLUMN target_trading_days smallint,
    ADD COLUMN finbotagents_version text,
    ADD COLUMN source text,
    ADD COLUMN status text NOT NULL DEFAULT 'LEGACY',
    ADD COLUMN report_quality text,
    ADD COLUMN research_rating text,
    ADD COLUMN reference_price numeric,
    ADD COLUMN reference_date date,
    ADD COLUMN currency text,
    ADD COLUMN benchmark text,
    ADD COLUMN excluded_reason text,
    ADD COLUMN evaluation_due_date date,
    ADD COLUMN evaluation_start_date date,
    ADD COLUMN evaluation_end_date date,
    ADD COLUMN evaluation_start_price numeric,
    ADD COLUMN evaluation_end_price numeric,
    ADD COLUMN stock_return_pct numeric,
    ADD COLUMN benchmark_return_pct numeric,
    ADD COLUMN alpha_pct numeric,
    ADD COLUMN max_drawdown_pct numeric,
    ADD COLUMN max_upside_pct numeric,
    ADD COLUMN period_high numeric,
    ADD COLUMN period_low numeric,
    ADD COLUMN directional_result text,
    ADD COLUMN relative_result text,
    ADD COLUMN evaluation_summary text;

UPDATE analysis_backend.memory m SET job_id=m.analysis_id,source='mobile',
    analysis_horizon=j.request->>'analysis_horizon'
FROM analysis_backend.jobs j WHERE j.id=m.analysis_id AND j.user_id=m.user_id;

ALTER TABLE analysis_backend.memory
    ALTER COLUMN next_evaluation_at DROP NOT NULL,
    ALTER COLUMN next_evaluation_at DROP DEFAULT,
    DROP CONSTRAINT memory_user_id_analysis_id_fkey,
    ADD UNIQUE(user_id,analysis_id),
    ADD UNIQUE(job_id),
    ADD FOREIGN KEY(user_id,job_id) REFERENCES analysis_backend.jobs(user_id,id) ON DELETE CASCADE,
    ADD FOREIGN KEY(user_id) REFERENCES auth.users(id) ON DELETE CASCADE,
    ADD CHECK (status IN ('PENDING','EVALUATING','EVALUATED','RETRY','FAILED','EXCLUDED','LEGACY')),
    ADD CHECK (status='LEGACY' OR (
        source IS NOT NULL AND ((source='mobile' AND job_id IS NOT NULL AND job_id=analysis_id)
        OR (source='cli' AND job_id IS NULL))
        AND finbotagents_version IS NOT NULL AND target_trading_days IS NOT NULL
        AND analysis_horizon IS NOT NULL AND (analysis_horizon,target_trading_days) IN
        (('short_1m',21),('medium_3m',63),('long_12m',252))
        AND (status='EVALUATED')=(resolved_at IS NOT NULL)
    ));

CREATE INDEX memory_lookup ON analysis_backend.memory(user_id,ticker,analysis_horizon,resolved_at DESC)
    WHERE status='EVALUATED';
CREATE INDEX memory_sector ON analysis_backend.memory(user_id,sector,analysis_horizon,resolved_at DESC)
    WHERE status='EVALUATED';
CREATE INDEX memory_by_date ON analysis_backend.memory(user_id,analysis_date DESC);
CREATE INDEX memory_due_status ON analysis_backend.memory(status,next_evaluation_at)
    WHERE status IN ('PENDING','RETRY');

CREATE TABLE analysis_backend.trader_evaluations (
    analysis_id uuid PRIMARY KEY, user_id uuid NOT NULL,
    action text NOT NULL, execution_status text NOT NULL, price_status text NOT NULL,
    reference_price numeric, reference_date date, entry_price numeric, stop_loss numeric,
    trigger_price numeric, trigger_rule text, trigger_condition text, sell_intent text,
    entry_source text, stop_source text, timing_reasoning text, created_at timestamptz NOT NULL,
    trigger_result text, triggered_at date, days_to_trigger smallint, entry_reached boolean,
    simulated_entry_price numeric, simulated_entry_date date, stop_hit boolean, stop_hit_date date,
    simulated_exit_price numeric, simulated_exit_date date, exit_reason text,
    simulated_return_pct numeric, max_favorable_excursion_pct numeric, max_adverse_excursion_pct numeric,
    evaluation_result text, evaluation_summary text, evaluated_at timestamptz,
    FOREIGN KEY(user_id,analysis_id) REFERENCES analysis_backend.memory(user_id,analysis_id) ON DELETE CASCADE
);
CREATE INDEX trader_results ON analysis_backend.trader_evaluations(user_id,action,evaluation_result);
CREATE TABLE analysis_backend.analysis_stats (
    analysis_id uuid PRIMARY KEY, user_id uuid NOT NULL, created_at timestamptz NOT NULL,
    quick_provider text, quick_model text, deep_provider text, deep_model text,
    research_depth smallint, selected_analysts text[], language text,
    duration_seconds double precision, pre_analysis_seconds double precision, graph_seconds double precision,
    llm_calls integer NOT NULL, input_tokens bigint NOT NULL, output_tokens bigint NOT NULL,
    total_tokens bigint GENERATED ALWAYS AS (input_tokens+output_tokens) STORED,
    usage_missing integer NOT NULL, usage_complete boolean NOT NULL CHECK (NOT usage_complete OR (usage_missing=0 AND llm_calls>0)),
    data_access_count integer, error_count integer, memory_records_used integer, memory_context_chars integer,
    agent_stats jsonb, provider_stats jsonb,
    FOREIGN KEY(user_id,analysis_id) REFERENCES analysis_backend.memory(user_id,analysis_id) ON DELETE CASCADE
);
CREATE INDEX stats_by_date ON analysis_backend.analysis_stats(user_id,created_at DESC);
ALTER TABLE analysis_backend.trader_evaluations ENABLE ROW LEVEL SECURITY;
ALTER TABLE analysis_backend.analysis_stats ENABLE ROW LEVEL SECURITY;
CREATE POLICY backend_trader ON analysis_backend.trader_evaluations TO lucrari_analysis_backend USING (true) WITH CHECK (true);
CREATE POLICY backend_stats ON analysis_backend.analysis_stats TO lucrari_analysis_backend USING (true) WITH CHECK (true);
REVOKE ALL ON analysis_backend.trader_evaluations,analysis_backend.analysis_stats FROM PUBLIC,anon,authenticated;
GRANT SELECT,INSERT,UPDATE ON analysis_backend.trader_evaluations,analysis_backend.analysis_stats TO lucrari_analysis_backend;
END $central$;
