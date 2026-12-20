-- SELECT policies must permit the new row during UPDATE as well as the old row.
-- UPDATE policies continue to exclude completed rows.
DROP POLICY IF EXISTS evaluator_memory ON analysis_backend.memory;
DROP POLICY IF EXISTS evaluator_trader ON analysis_backend.trader_evaluations;
DROP POLICY IF EXISTS evaluator_memory_select ON analysis_backend.memory;
DROP POLICY IF EXISTS evaluator_memory_update ON analysis_backend.memory;
DROP POLICY IF EXISTS evaluator_trader_select ON analysis_backend.trader_evaluations;
DROP POLICY IF EXISTS evaluator_trader_update ON analysis_backend.trader_evaluations;

CREATE POLICY evaluator_memory_select ON analysis_backend.memory
    FOR SELECT TO finbot_memory_evaluator USING (true);
CREATE POLICY evaluator_memory_update ON analysis_backend.memory
    FOR UPDATE TO finbot_memory_evaluator
    USING (status IN ('PENDING', 'RETRY', 'FAILED', 'EVALUATING'))
    WITH CHECK (status IN ('PENDING', 'RETRY', 'FAILED', 'EVALUATING', 'EVALUATED'));

CREATE POLICY evaluator_trader_select ON analysis_backend.trader_evaluations
    FOR SELECT TO finbot_memory_evaluator USING (true);
CREATE POLICY evaluator_trader_update ON analysis_backend.trader_evaluations
    FOR UPDATE TO finbot_memory_evaluator
    USING (evaluated_at IS NULL) WITH CHECK (true);
