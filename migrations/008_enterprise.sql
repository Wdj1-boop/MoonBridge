BEGIN;
CREATE TABLE IF NOT EXISTS bridge.org_roles (
 id text PRIMARY KEY, parent_id text REFERENCES bridge.org_roles(id), name text NOT NULL,
 level integer NOT NULL DEFAULT 10, scopes text[] NOT NULL DEFAULT '{}', denied text[] NOT NULL DEFAULT '{}',
 status text NOT NULL DEFAULT 'active' CHECK(status IN ('active','disabled')), updated timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS bridge.org_assignments (
 subject text NOT NULL, department text NOT NULL, role_id text NOT NULL REFERENCES bridge.org_roles(id),
 updated_by text NOT NULL, updated timestamptz NOT NULL DEFAULT now(), PRIMARY KEY(subject,department)
);
CREATE TABLE IF NOT EXISTS bridge.middleware_configs (
 id text PRIMARY KEY, kind text NOT NULL, provider text NOT NULL, url text NOT NULL DEFAULT '',
 model text NOT NULL DEFAULT '', username text NOT NULL DEFAULT '', secret_encrypted bytea,
 settings jsonb NOT NULL DEFAULT '{}', enabled boolean NOT NULL DEFAULT false,
 health text NOT NULL DEFAULT 'unknown', health_error text NOT NULL DEFAULT '', updated timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS bridge.rag_documents (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), department text NOT NULL, scope text NOT NULL,
 title text NOT NULL, file_name text NOT NULL, split_method text NOT NULL CHECK(split_method IN ('fixed','semantic')),
 embedding_model text NOT NULL, status text NOT NULL DEFAULT 'ready', created timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS bridge.rag_chunks (
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, document_id uuid NOT NULL REFERENCES bridge.rag_documents(id) ON DELETE CASCADE,
 seq integer NOT NULL, content text NOT NULL, embedding jsonb NOT NULL, UNIQUE(document_id,seq)
);
CREATE INDEX IF NOT EXISTS rag_chunks_document ON bridge.rag_chunks(document_id,seq);
CREATE TABLE IF NOT EXISTS bridge.agent_registry (
 id text PRIMARY KEY, name text NOT NULL, role text NOT NULL, provider_id text NOT NULL DEFAULT '',
 model text NOT NULL DEFAULT '', scopes text[] NOT NULL DEFAULT '{}',
 status text NOT NULL DEFAULT 'active' CHECK(status IN ('active','disabled')), updated timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS bridge.service_catalog (
 id text PRIMARY KEY, name text NOT NULL, base_url text NOT NULL,
 auth_type text NOT NULL DEFAULT 'none' CHECK(auth_type IN ('none','bearer')),
 credential_encrypted bytea, status text NOT NULL DEFAULT 'active' CHECK(status IN ('active','disabled')), updated timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS bridge.interface_catalog (
 id text PRIMARY KEY, service_id text NOT NULL REFERENCES bridge.service_catalog(id),
 module text NOT NULL, name text NOT NULL, description text NOT NULL DEFAULT '', method text NOT NULL CHECK(method IN ('GET','POST')),
 path text NOT NULL, action text NOT NULL DEFAULT 'read' CHECK(action IN ('read','write')), scope text NOT NULL,
 request_schema jsonb NOT NULL DEFAULT '{}', response_mapping jsonb NOT NULL DEFAULT '{}',
 status text NOT NULL DEFAULT 'active' CHECK(status IN ('active','disabled')), updated timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS bridge.orchestration_runs (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), binding uuid NOT NULL REFERENCES bridge.bindings(id), department text NOT NULL,
 goal text NOT NULL, state text NOT NULL, shared_state jsonb NOT NULL DEFAULT '{}', answer text NOT NULL DEFAULT '',
 created timestamptz NOT NULL DEFAULT now(), updated timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS bridge.orchestration_steps (
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, run_id uuid NOT NULL REFERENCES bridge.orchestration_runs(id) ON DELETE CASCADE,
 seq integer NOT NULL, agent_id text NOT NULL, interface_id text NOT NULL, input jsonb NOT NULL DEFAULT '{}',
 state text NOT NULL, output jsonb NOT NULL DEFAULT '{}', error text NOT NULL DEFAULT '', UNIQUE(run_id,seq)
);
GRANT SELECT,INSERT,UPDATE,DELETE ON bridge.org_roles,bridge.org_assignments,bridge.middleware_configs,bridge.rag_documents,bridge.rag_chunks,bridge.agent_registry,bridge.service_catalog,bridge.interface_catalog,bridge.orchestration_runs,bridge.orchestration_steps TO mb_runtime;
COMMIT;
