BEGIN;

ALTER TABLE bridge.report_exports
  ADD COLUMN IF NOT EXISTS storage_backend text NOT NULL DEFAULT 'database',
  ADD COLUMN IF NOT EXISTS object_store_id text NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS object_bucket text NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS object_key text NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS object_sha256 text NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS object_size_bytes bigint NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS object_sync_status text NOT NULL DEFAULT 'local',
  ADD COLUMN IF NOT EXISTS object_attempts integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS object_error text NOT NULL DEFAULT '';

CREATE INDEX IF NOT EXISTS report_exports_object_sync
  ON bridge.report_exports(object_sync_status, object_store_id)
  WHERE object_sync_status IN ('pending','retry') OR storage_backend = 'minio';

COMMIT;
