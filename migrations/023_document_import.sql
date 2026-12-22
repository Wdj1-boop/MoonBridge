BEGIN;
CREATE TABLE IF NOT EXISTS bridge.integration_imports (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 binding uuid NOT NULL REFERENCES bridge.bindings(id),
 department text NOT NULL,
 file_name text NOT NULL,
 status text NOT NULL CHECK(status IN ('parsed','applied','failed')),
 document text NOT NULL,
 draft jsonb NOT NULL DEFAULT '{}',
 error text NOT NULL DEFAULT '',
 created timestamptz NOT NULL DEFAULT now(),
 updated timestamptz NOT NULL DEFAULT now(),
 applied timestamptz
);
CREATE INDEX IF NOT EXISTS integration_imports_owner ON bridge.integration_imports(binding,department,created DESC);
CREATE TABLE IF NOT EXISTS bridge.orchestration_apps (
 id text PRIMARY KEY,
 department text NOT NULL,
 service_id text NOT NULL REFERENCES bridge.service_catalog(id),
 coordinator_agent_id text NOT NULL REFERENCES bridge.agent_registry(id),
 name text NOT NULL,
 description text NOT NULL DEFAULT '',
 steps jsonb NOT NULL DEFAULT '[]',
 permission_scopes text[] NOT NULL DEFAULT '{}',
 status text NOT NULL CHECK(status IN ('draft','active','disabled')),
 source_import uuid REFERENCES bridge.integration_imports(id),
 created timestamptz NOT NULL DEFAULT now(),
 updated timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS orchestration_apps_department ON bridge.orchestration_apps(department,status);
GRANT SELECT,INSERT,UPDATE,DELETE ON bridge.integration_imports,bridge.orchestration_apps TO mb_runtime;
COMMIT;
