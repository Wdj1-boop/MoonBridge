BEGIN;
ALTER TABLE bridge.interface_catalog
  ADD COLUMN IF NOT EXISTS pending jsonb NOT NULL DEFAULT '{}',
  ADD COLUMN IF NOT EXISTS pending_status text NOT NULL DEFAULT '';
ALTER TABLE bridge.bindings DROP CONSTRAINT IF EXISTS bindings_subject_client_agent_key;
ALTER TABLE bridge.bindings ADD CONSTRAINT bindings_subject_department_client_agent_key
  UNIQUE(subject,department,client,agent);
INSERT INTO bridge.definitions(code,version,spec,status,author,reviewer)
VALUES
  ('assistant.plan',1,'{"type":"assistant-plan","name":"异步助手规划","risk":"R1","subject":"conversationId","metrics":[],"period":false}'::jsonb,'PUBLISHED','system','system'),
  ('orchestration.plan',1,'{"type":"orchestration-plan","name":"异步编排规划","risk":"R1","subject":"orchestrationId","metrics":[],"period":false}'::jsonb,'PUBLISHED','system','system')
ON CONFLICT(code,version) DO NOTHING;
CREATE INDEX IF NOT EXISTS bindings_subject_departments ON bridge.bindings(subject,client,department) WHERE active;
COMMIT;
