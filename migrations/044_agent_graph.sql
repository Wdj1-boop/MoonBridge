BEGIN;
-- Immutable Agent invocation/callback topology for each orchestration run.
-- Runtime state remains in orchestration_steps and is projected at query time.
ALTER TABLE bridge.orchestration_runs
  ADD COLUMN IF NOT EXISTS agent_graph jsonb NOT NULL DEFAULT '{}'::jsonb;
ALTER TABLE bridge.orchestration_steps
  ADD COLUMN IF NOT EXISTS started_at timestamptz,
  ADD COLUMN IF NOT EXISTS finished_at timestamptz;
CREATE INDEX IF NOT EXISTS orchestration_steps_run_state ON bridge.orchestration_steps(run_id,state);
GRANT UPDATE(agent_graph) ON bridge.orchestration_runs TO mb_runtime;
GRANT UPDATE(started_at,finished_at) ON bridge.orchestration_steps TO mb_runtime;
COMMIT;
