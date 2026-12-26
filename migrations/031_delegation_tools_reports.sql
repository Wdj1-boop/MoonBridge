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
CREATE TABLE IF NOT EXISTS bridge.report_templates (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), department text NOT NULL, binding uuid REFERENCES bridge.bindings(id),
 name text NOT NULL, description text NOT NULL DEFAULT '', mode text NOT NULL CHECK(mode IN ('FIXED','AI')),
 definition jsonb NOT NULL, status text NOT NULL DEFAULT 'active' CHECK(status IN ('active','disabled')), created_by text NOT NULL,
 created timestamptz NOT NULL DEFAULT now(), updated timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS report_templates_owner ON bridge.report_templates(department,status,updated DESC);
CREATE TABLE IF NOT EXISTS bridge.report_runs (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), template_id uuid NOT NULL REFERENCES bridge.report_templates(id),
 binding uuid NOT NULL REFERENCES bridge.bindings(id), department text NOT NULL,
 status text NOT NULL CHECK(status IN ('QUEUED','RUNNING','COMPLETED','FAILED')), input jsonb NOT NULL,
 query_plan jsonb NOT NULL DEFAULT '{}', result jsonb NOT NULL DEFAULT '{}', error text NOT NULL DEFAULT '',
 execution_id uuid REFERENCES bridge.resources(id), created timestamptz NOT NULL DEFAULT now(), finished timestamptz
);
CREATE INDEX IF NOT EXISTS report_runs_owner ON bridge.report_runs(binding,department,created DESC);
INSERT INTO bridge.definitions(code,version,spec,status,author,reviewer) VALUES
 ('dynamic.tool',1,'{"type":"dynamic-tool","name":"AI 自研工具沙箱","risk":"R1","subject":"toolId","metrics":[],"period":false}'::jsonb,'PUBLISHED','system','system'),
 ('report.run',1,'{"type":"report","name":"双模报表执行","risk":"R1","subject":"reportId","metrics":[],"period":false}'::jsonb,'PUBLISHED','system','system')
ON CONFLICT(code,version) DO NOTHING;
INSERT INTO bridge.report_templates(id,department,name,description,mode,definition,created_by) VALUES
 ('11111111-1111-4111-8111-111111111111','sales-east','客户月度经营报表','固定模板：订单、出货与已入账毛利','FIXED',
 '{"title":"客户月度经营报表","sections":[{"id":"sales","title":"订单与出货","kind":"metrics","capability":"sales.customer_month","metrics":["order_count","shipment_count"],"input":{"customerId":"$input.customerId","month":"$input.month"}},{"id":"profit","title":"财务毛利","kind":"metrics","capability":"sales.customer_month","metrics":["posted_gross_profit"],"input":{"customerId":"$input.customerId","month":"$input.month"}}]}'::jsonb,'system')
ON CONFLICT(id) DO NOTHING;
GRANT SELECT,INSERT,UPDATE,DELETE ON bridge.delegation_tokens,bridge.dynamic_tools,bridge.dynamic_tool_events,bridge.report_templates,bridge.report_runs TO mb_runtime;
GRANT USAGE,SELECT ON ALL SEQUENCES IN SCHEMA bridge TO mb_runtime;
COMMIT;
