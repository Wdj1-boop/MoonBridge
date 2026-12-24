-- Department-scoped canary (grey release) versions of capability definitions.
-- A code keeps its PUBLISHED stable version as the default fallback and may
-- expose one CANARY version to the departments listed in canary.departments.
BEGIN;
ALTER TABLE bridge.definitions DROP CONSTRAINT IF EXISTS definitions_status_check;
ALTER TABLE bridge.definitions
  ADD CONSTRAINT definitions_status_check
  CHECK(status IN ('DRAFT','VALIDATED','REVIEWED','PUBLISHED','SUSPENDED','RETIRED','CANARY'));
ALTER TABLE bridge.definitions
  ADD COLUMN IF NOT EXISTS canary jsonb NOT NULL DEFAULT '{}'::jsonb;
CREATE UNIQUE INDEX IF NOT EXISTS canary_version ON bridge.definitions(code) WHERE status='CANARY';
GRANT UPDATE(canary) ON bridge.definitions TO mb_runtime;
COMMIT;
