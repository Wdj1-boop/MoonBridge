BEGIN;
-- Registered interfaces use immutable capability versions. Editing retires the old version.
INSERT INTO bridge.definitions(code,version,spec,status,author,reviewer)
SELECT i.id,1,jsonb_build_object(
  'type','registered','name',i.name,'risk',CASE WHEN i.action='read' THEN 'R1' ELSE 'R2' END,
  'subject','interfaceId','metrics','[]'::jsonb,'period',false
),'PUBLISHED','system','system'
FROM bridge.interface_catalog i
ON CONFLICT(code,version) DO NOTHING;

INSERT INTO bridge.definitions(code,version,spec,status,author,reviewer)
VALUES(
  'orchestration.run',1,
  '{"type":"orchestration","name":"受控多步骤任务","risk":"R1","subject":"interfaceId","metrics":[],"period":false}'::jsonb,
  'PUBLISHED','system','system'
) ON CONFLICT(code,version) DO NOTHING;

ALTER TABLE bridge.orchestration_runs
  ADD COLUMN IF NOT EXISTS conversation_id uuid REFERENCES bridge.conversations(id),
  ADD COLUMN IF NOT EXISTS execution_id uuid REFERENCES bridge.resources(id);
ALTER TABLE bridge.orchestration_steps
  ADD COLUMN IF NOT EXISTS checkpoint jsonb NOT NULL DEFAULT '{}',
  ADD COLUMN IF NOT EXISTS updated timestamptz NOT NULL DEFAULT now();
CREATE INDEX IF NOT EXISTS orchestration_pending ON bridge.orchestration_steps(run_id,seq,state);
CREATE INDEX IF NOT EXISTS orchestration_conversation ON bridge.orchestration_runs(conversation_id) WHERE conversation_id IS NOT NULL;
COMMIT;
