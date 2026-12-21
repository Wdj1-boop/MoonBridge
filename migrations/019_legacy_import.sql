BEGIN;
CREATE TABLE IF NOT EXISTS bridge.legacy_migration_batches (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),source_sha256 text NOT NULL,tenant text NOT NULL,
 mode text NOT NULL CHECK(mode IN ('report','apply')),status text NOT NULL DEFAULT 'RUNNING' CHECK(status IN ('RUNNING','SUCCEEDED','PARTIAL','FAILED')),
 report jsonb NOT NULL DEFAULT '{}',created timestamptz NOT NULL DEFAULT now(),finished timestamptz
);
CREATE TABLE IF NOT EXISTS bridge.legacy_migration_map (
 tenant text NOT NULL,entity text NOT NULL,source_id text NOT NULL,target_id text,
 content_sha256 text NOT NULL,status text NOT NULL CHECK(status IN ('MIGRATED','ARCHIVED','QUARANTINED','EXCLUDED')),
 reason text NOT NULL DEFAULT '',batch uuid REFERENCES bridge.legacy_migration_batches(id),updated timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(tenant,entity,source_id)
);
CREATE TABLE IF NOT EXISTS bridge.legacy_migration_records (
 tenant text NOT NULL,entity text NOT NULL,source_id text NOT NULL,payload jsonb NOT NULL,
 batch uuid REFERENCES bridge.legacy_migration_batches(id),created timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(tenant,entity,source_id)
);
CREATE INDEX IF NOT EXISTS legacy_migration_batch ON bridge.legacy_migration_map(batch,status);
-- No runtime grants: migration evidence is available only to the migration administrator.
COMMIT;
