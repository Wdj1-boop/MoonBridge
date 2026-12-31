BEGIN;

ALTER TABLE bridge.delegation_tokens
  ADD COLUMN IF NOT EXISTS capability_agent_id text NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS capability_interface_id text NOT NULL DEFAULT '';

COMMIT;
