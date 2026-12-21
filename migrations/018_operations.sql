BEGIN;
CREATE TABLE IF NOT EXISTS bridge.worker_heartbeats (
 id text PRIMARY KEY,version text NOT NULL,seen_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS bridge.audit_archive_runs (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),started timestamptz NOT NULL DEFAULT now(),finished timestamptz,
 status text NOT NULL CHECK(status IN ('RUNNING','SUCCEEDED','FAILED')),
 first_seq bigint,last_seq bigint,item_count integer NOT NULL DEFAULT 0,digest text NOT NULL DEFAULT '',artifact text NOT NULL DEFAULT '',error text NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS audit_archive_status ON bridge.audit_archive_runs(status,started DESC);
GRANT SELECT,INSERT,UPDATE ON bridge.worker_heartbeats,bridge.audit_archive_runs TO mb_runtime;
COMMIT;
