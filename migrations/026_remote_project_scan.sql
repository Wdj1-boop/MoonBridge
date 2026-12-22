BEGIN;
CREATE TABLE IF NOT EXISTS bridge.remote_source_configs (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 department text NOT NULL,
 name text NOT NULL,
 description text NOT NULL DEFAULT '',
 source_type text NOT NULL CHECK(source_type IN ('local','git_ssh','sftp')),
 host text NOT NULL DEFAULT '',
 port integer NOT NULL DEFAULT 22,
 username text NOT NULL DEFAULT '',
 repository text NOT NULL DEFAULT '',
 root_path text NOT NULL,
 repo_ref text NOT NULL DEFAULT '',
 base_url text NOT NULL,
 service_auth_type text NOT NULL DEFAULT 'none' CHECK(service_auth_type IN ('none','bearer')),
 known_hosts text NOT NULL DEFAULT '',
 secret_encrypted bytea,
 include_rules text[] NOT NULL DEFAULT '{}',
 exclude_rules text[] NOT NULL DEFAULT '{}',
 enabled boolean NOT NULL DEFAULT true,
 health text NOT NULL DEFAULT 'unknown',
 health_error text NOT NULL DEFAULT '',
 created timestamptz NOT NULL DEFAULT now(),
 updated timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS remote_sources_department ON bridge.remote_source_configs(department,enabled,updated DESC);
CREATE TABLE IF NOT EXISTS bridge.remote_scan_jobs (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 source_id uuid NOT NULL REFERENCES bridge.remote_source_configs(id),
 binding uuid NOT NULL REFERENCES bridge.bindings(id),
 department text NOT NULL,
 status text NOT NULL CHECK(status IN ('queued','fetching','analyzing','review','completed','failed','cancelled')),
 stage text NOT NULL,
 current_module text NOT NULL DEFAULT '',
 commit_sha text NOT NULL DEFAULT '',
 snapshot_hash text NOT NULL DEFAULT '',
 files_scanned integer NOT NULL DEFAULT 0,
 interfaces_found integer NOT NULL DEFAULT 0,
 draft_import_id uuid REFERENCES bridge.integration_imports(id),
 execution_id uuid REFERENCES bridge.resources(id),
 options jsonb NOT NULL DEFAULT '{}',
 evidence jsonb NOT NULL DEFAULT '[]',
 error text NOT NULL DEFAULT '',
 created timestamptz NOT NULL DEFAULT now(),
 started timestamptz,
 finished timestamptz
);
CREATE INDEX IF NOT EXISTS remote_scan_jobs_owner ON bridge.remote_scan_jobs(binding,department,created DESC);
ALTER TABLE bridge.integration_imports
 ADD COLUMN IF NOT EXISTS source_type text NOT NULL DEFAULT 'manual_document',
 ADD COLUMN IF NOT EXISTS source_job_id uuid REFERENCES bridge.remote_scan_jobs(id),
 ADD COLUMN IF NOT EXISTS source_revision text NOT NULL DEFAULT '',
 ADD COLUMN IF NOT EXISTS evidence jsonb NOT NULL DEFAULT '[]';
INSERT INTO bridge.definitions(code,version,spec,status,author,reviewer)
VALUES ('remote.scan',1,'{"type":"remote-scan","name":"远程项目扫描","risk":"R1","subject":"sourceId","metrics":[],"period":false}'::jsonb,'PUBLISHED','system','system')
ON CONFLICT(code,version) DO NOTHING;
GRANT SELECT,INSERT,UPDATE,DELETE ON bridge.remote_source_configs,bridge.remote_scan_jobs TO mb_runtime;
COMMIT;
