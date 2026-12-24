-- Durable model token usage and estimated cost ledger for cost governance.
-- Only economics metadata is persisted; prompts, responses and credentials
-- are never stored here.
BEGIN;
CREATE TABLE IF NOT EXISTS bridge.model_usage (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  created timestamptz NOT NULL DEFAULT now(),
  subject text NOT NULL DEFAULT '',
  department text NOT NULL DEFAULT '',
  provider_id text NOT NULL DEFAULT '',
  model text NOT NULL DEFAULT '',
  kind text NOT NULL DEFAULT '',
  prompt_tokens bigint NOT NULL DEFAULT 0,
  completion_tokens bigint NOT NULL DEFAULT 0,
  total_tokens bigint NOT NULL DEFAULT 0,
  cost_micros bigint NOT NULL DEFAULT 0,
  usage_source text NOT NULL DEFAULT 'none' CHECK (usage_source IN ('provider','estimated','none'))
);
CREATE INDEX IF NOT EXISTS model_usage_created ON bridge.model_usage(created);
CREATE INDEX IF NOT EXISTS model_usage_department_created ON bridge.model_usage(department,created);
GRANT SELECT,INSERT ON bridge.model_usage TO mb_runtime;
COMMIT;
