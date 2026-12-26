BEGIN;
CREATE TABLE IF NOT EXISTS bridge.delegation_tokens (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), jti text NOT NULL UNIQUE,
 token_hash bytea NOT NULL UNIQUE CHECK(octet_length(token_hash)=32),
 binding uuid NOT NULL REFERENCES bridge.bindings(id), department text NOT NULL,
 subject text NOT NULL, client text NOT NULL, agent text NOT NULL DEFAULT '',
 audience text NOT NULL, scopes text[] NOT NULL, epoch integer NOT NULL,
 expires timestamptz NOT NULL, revoked boolean NOT NULL DEFAULT false,
 created timestamptz NOT NULL DEFAULT now(), last_used timestamptz
);
CREATE INDEX IF NOT EXISTS delegation_tokens_binding ON bridge.delegation_tokens(binding,expires);
CREATE TABLE IF NOT EXISTS bridge.dynamic_tools (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), binding uuid NOT NULL REFERENCES bridge.bindings(id),
 department text NOT NULL, owner_name text NOT NULL, name text NOT NULL, description text NOT NULL DEFAULT '',
 language text NOT NULL CHECK(language='moonbridge-tool/v1'), code jsonb NOT NULL, input jsonb NOT NULL DEFAULT '{}',
 code_hash text NOT NULL,
 status text NOT NULL CHECK(status IN ('SANDBOX_QUEUED','SANDBOX_FAILED','TEMPORARY_ACTIVE','PENDING_APPROVAL','PROJECT_ACTIVE','REJECTED','SUSPENDED')),
 sandbox_report jsonb NOT NULL DEFAULT '{}', reviewer text NOT NULL DEFAULT '', review_comment text NOT NULL DEFAULT '',
 reviewed_at timestamptz, created timestamptz NOT NULL DEFAULT now(), updated timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS dynamic_tools_owner ON bridge.dynamic_tools(binding,department,created DESC);
CREATE INDEX IF NOT EXISTS dynamic_tools_pool ON bridge.dynamic_tools(department,status,updated DESC);
CREATE TABLE IF NOT EXISTS bridge.dynamic_tool_events (
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, tool_id uuid NOT NULL REFERENCES bridge.dynamic_tools(id) ON DELETE CASCADE,
 binding uuid NOT NULL REFERENCES bridge.bindings(id), session_id text NOT NULL DEFAULT '',
 status text NOT NULL CHECK(status IN ('succeeded','denied','failed')), latency_ms integer NOT NULL,
 error text NOT NULL DEFAULT '', created timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS dynamic_tool_events_usage ON bridge.dynamic_tool_events(tool_id,status,created);
INSERT INTO bridge.definitions(code,version,spec,status,author,reviewer) VALUES
 ('dynamic.tool',1,'{"type":"dynamic-tool","name":"AI 自研工具沙箱","risk":"R1","subject":"toolId","metrics":[],"period":false}'::jsonb,'PUBLISHED','system','system')
ON CONFLICT(code,version) DO NOTHING;
GRANT SELECT,INSERT,UPDATE,DELETE ON bridge.delegation_tokens,bridge.dynamic_tools,bridge.dynamic_tool_events TO mb_runtime;
GRANT USAGE,SELECT ON ALL SEQUENCES IN SCHEMA bridge TO mb_runtime;
COMMIT;
