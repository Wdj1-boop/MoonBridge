BEGIN;
CREATE TABLE IF NOT EXISTS bridge.setup_state (
 id boolean PRIMARY KEY DEFAULT true CHECK(id),completed boolean NOT NULL DEFAULT false,
 completed_by text NOT NULL DEFAULT '',completed_at timestamptz,revision integer NOT NULL DEFAULT 1
);
INSERT INTO bridge.setup_state DEFAULT VALUES ON CONFLICT DO NOTHING;
GRANT SELECT,UPDATE(completed,completed_by,completed_at,revision) ON bridge.setup_state TO mb_runtime;
ALTER TABLE bridge.interface_catalog
  ADD COLUMN IF NOT EXISTS author text NOT NULL DEFAULT 'system',
  ADD COLUMN IF NOT EXISTS reviewer text NOT NULL DEFAULT 'system';
ALTER TABLE bridge.interface_catalog DROP CONSTRAINT IF EXISTS interface_catalog_status_check;
ALTER TABLE bridge.interface_catalog ADD CONSTRAINT interface_catalog_status_check
  CHECK(status IN ('draft','validated','reviewed','active','disabled')) NOT VALID;
COMMIT;
