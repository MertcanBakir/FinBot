-- Supports ordered keyset scans over unplanned and due evaluation candidates.
CREATE INDEX IF NOT EXISTS memory_evaluation_due_order
ON analysis_backend.memory (coalesce(evaluation_due_date, '9999-12-31'::date), analysis_id)
WHERE outcome IS NULL AND status IN ('PENDING', 'RETRY', 'EVALUATING');
