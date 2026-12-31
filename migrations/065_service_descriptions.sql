BEGIN;

ALTER TABLE bridge.service_catalog
  ADD COLUMN IF NOT EXISTS description text NOT NULL DEFAULT '';

COMMIT;
