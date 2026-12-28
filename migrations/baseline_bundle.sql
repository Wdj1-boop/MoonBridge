-- moonbridge:bundle version=1 count=59 first=1 last=59
-- moonbridge:migration version=1 name=001_bridge.sql sha256=5babe2c78c5dc064f1bf621d35bf78b9de686db4a5e5d864c4e053d80b7184a2 lfsha256=c87a8b5122a44ab6fe9afd3e1e80030c175147e52cd126b865b79878f7f9dd8e
BEGIN;
CREATE SCHEMA IF NOT EXISTS bridge;
SET LOCAL search_path=bridge,pg_catalog;
CREATE TABLE IF NOT EXISTS settings (
 id boolean PRIMARY KEY DEFAULT true CHECK(id),
 installation uuid NOT NULL DEFAULT gen_random_uuid(),
 writes boolean NOT NULL DEFAULT false,
 revision integer NOT NULL DEFAULT 1
);
INSERT INTO settings DEFAULT VALUES ON CONFLICT DO NOTHING;

-- A binding is an explicit delegation to one client/agent, not a user-supplied role.
CREATE TABLE IF NOT EXISTS bindings (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), subject text NOT NULL, department text NOT NULL,
 client text NOT NULL, agent text NOT NULL DEFAULT '', token_hash bytea UNIQUE,
 person_scopes text[] NOT NULL, client_scopes text[] NOT NULL, agent_scopes text[] NOT NULL,
 denied text[] NOT NULL DEFAULT '{}', active boolean NOT NULL DEFAULT true,
 valid_until timestamptz NOT NULL, epoch integer NOT NULL DEFAULT 1,
 UNIQUE(subject,client,agent), CHECK(client='console' OR agent<>''),
 CHECK(token_hash IS NULL OR octet_length(token_hash)=32)
);
CREATE OR REPLACE FUNCTION bump_binding() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN NEW.epoch := OLD.epoch+1; RETURN NEW; END $$;
DROP TRIGGER IF EXISTS binding_update ON bindings;
CREATE TRIGGER binding_update BEFORE UPDATE ON bindings FOR EACH ROW EXECUTE FUNCTION bump_binding();

CREATE TABLE IF NOT EXISTS definitions (
 code text NOT NULL, version int NOT NULL, spec jsonb NOT NULL,
 status text NOT NULL CHECK(status IN ('DRAFT','VALIDATED','REVIEWED','PUBLISHED','SUSPENDED','RETIRED')),
 author text NOT NULL, reviewer text, created timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(code,version)
);
CREATE UNIQUE INDEX IF NOT EXISTS active_version ON definitions(code) WHERE status='PUBLISHED';

-- The common envelope also serves as the persistent job queue. Private payloads never leave the policy layer.
CREATE TABLE IF NOT EXISTS resources (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), kind text NOT NULL CHECK(kind IN ('plans','runs','jobs','operations','tickets')),
 binding uuid NOT NULL REFERENCES bindings(id), department text NOT NULL, owner_name text NOT NULL,
 capability text NOT NULL, version int NOT NULL, scope text NOT NULL, epoch int NOT NULL,
 target text NOT NULL, state text NOT NULL, rev int NOT NULL DEFAULT 1,
 data jsonb NOT NULL, result jsonb NOT NULL DEFAULT '{}', digest text, parent uuid REFERENCES resources(id),
 command uuid UNIQUE, due timestamptz NOT NULL DEFAULT now(), lease timestamptz, fence bigint NOT NULL DEFAULT 0,
 attempts int NOT NULL DEFAULT 0, expires timestamptz, updated timestamptz NOT NULL DEFAULT now(),
 created timestamptz NOT NULL DEFAULT now(), FOREIGN KEY(capability,version) REFERENCES definitions(code,version)
);
CREATE INDEX IF NOT EXISTS queue_due ON resources(state,due,lease);
CREATE INDEX IF NOT EXISTS actor_history ON resources(owner_name,department,created DESC);
CREATE UNIQUE INDEX IF NOT EXISTS target_lock ON resources(target) WHERE kind='operations' AND state IN ('QUEUED','COMMITTING','UNKNOWN','MANUAL_REQUIRED');
CREATE UNIQUE INDEX IF NOT EXISTS active_restore ON resources(parent) WHERE kind='operations' AND parent IS NOT NULL AND state NOT IN ('INVALIDATED','EXPIRED','CANCELLED','REJECTED','NOT_EXECUTED');
CREATE TABLE IF NOT EXISTS approvals (
 resource uuid NOT NULL REFERENCES resources(id), reviewer text NOT NULL, binding uuid NOT NULL REFERENCES bindings(id),
 epoch int NOT NULL, digest text NOT NULL, decision text NOT NULL, reason text NOT NULL, created timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(resource,reviewer)
);
CREATE TABLE IF NOT EXISTS requests (
 binding uuid NOT NULL REFERENCES bindings(id), route text NOT NULL, key text NOT NULL, digest text NOT NULL,
 response jsonb NOT NULL, created timestamptz DEFAULT now(), PRIMARY KEY(binding,route,key)
);
CREATE TABLE IF NOT EXISTS events (
 seq bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, eid uuid UNIQUE DEFAULT gen_random_uuid(),
 at timestamptz NOT NULL DEFAULT clock_timestamp(), actor text NOT NULL, ref text NOT NULL, action text NOT NULL,
 details jsonb NOT NULL DEFAULT '{}'
);
CREATE INDEX IF NOT EXISTS timeline ON events(ref,seq);
CREATE TABLE IF NOT EXISTS outbox (
 eid uuid PRIMARY KEY REFERENCES events(eid), due timestamptz DEFAULT now(), attempts integer DEFAULT 0,
 delivered timestamptz, lease timestamptz, dead boolean NOT NULL DEFAULT false
);
CREATE OR REPLACE FUNCTION emit_event() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN INSERT INTO bridge.outbox(eid) VALUES(NEW.eid); RETURN NEW; END $$;
DROP TRIGGER IF EXISTS emit ON events;
CREATE TRIGGER emit AFTER INSERT ON events FOR EACH ROW EXECUTE FUNCTION emit_event();
CREATE TABLE IF NOT EXISTS limits (binding uuid PRIMARY KEY, window_start timestamptz, calls integer);
COMMIT;
-- moonbridge:end version=1

-- moonbridge:migration version=2 name=002_catalog.sql sha256=3f14e05f728a0de57b6289d3cf8b0bed527a600c4bf321b80f9372074c4db6d7 lfsha256=5b097f652b0d219e843353b6e92396438ef1922e7314251a7c483c8ad2f7dbba
-- Initial built-in contracts require a compatible, explicitly configured ERP adapter.
BEGIN;
INSERT INTO bridge.definitions(code,version,spec,status,author) VALUES
('sales.customer_month',1,'{"type":"query","subject":"customerId","name":"客户月度经营核对","risk":"R1","period":true,"metrics":[
{"code":"order_count","source":"orders","key":"orderId","date":"placedAt","states":["CONFIRMED","SHIPPED"],"kind":"count"},
{"code":"shipment_count","source":"shipments","key":"shipmentId","date":"shippedAt","states":["SHIPPED"],"kind":"count"},
{"code":"posted_gross_profit","source":"postings","key":"entryId","date":"postedAt","states":["POSTED"],"kind":"difference","left":"netRevenue","right":"cost"}]}','PUBLISHED','bootstrap'),
('procurement.supplier_month',1,'{"type":"query","subject":"supplierId","name":"供应商采购月报","risk":"R1","period":true,"metrics":[
{"code":"purchase_count","source":"purchases","key":"purchaseId","date":"orderedAt","states":["CONFIRMED"],"kind":"count"}]}','PUBLISHED','bootstrap'),
('crm.customer_note_update',1,'{"type":"write","subject":"customerId","name":"客户备注变更","risk":"R2"}','PUBLISHED','bootstrap')
ON CONFLICT(code,version) DO NOTHING;
COMMIT;
-- moonbridge:end version=2

-- moonbridge:migration version=3 name=003_runtime.sql sha256=642d0413ed6b4fb399ce92efada1a2cd2396d85b1681e691691a21cbbe7ce89d lfsha256=7eda82aec7d640d1afcd88778603eb0d0dfaee2e46070752db8349a8bcd83608
-- Apply as a DB administrator. Grant membership in mb_runtime to your login separately.
BEGIN;
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='mb_runtime') THEN
   CREATE ROLE mb_runtime NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE;
 END IF;
END $$;
REVOKE ALL ON SCHEMA bridge FROM PUBLIC;
GRANT USAGE ON SCHEMA bridge TO mb_runtime;
GRANT SELECT ON ALL TABLES IN SCHEMA bridge TO mb_runtime;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA bridge TO mb_runtime;
GRANT INSERT ON bridge.resources,bridge.approvals,bridge.requests,bridge.events,bridge.outbox,bridge.limits,bridge.definitions TO mb_runtime;
GRANT UPDATE ON bridge.resources,bridge.outbox,bridge.limits TO mb_runtime;
GRANT UPDATE(status,reviewer) ON bridge.definitions TO mb_runtime;
GRANT UPDATE(writes,revision) ON bridge.settings TO mb_runtime;
-- FOR SHARE requires an UPDATE privilege. The trigger rejects changes by the runtime role.
GRANT UPDATE(epoch) ON bridge.bindings TO mb_runtime;
CREATE OR REPLACE FUNCTION bridge.bump_binding() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 IF pg_has_role(current_user,'mb_runtime','MEMBER') AND
    NOT pg_has_role(current_user,(SELECT relowner FROM pg_class WHERE oid=TG_RELID),'USAGE')
 THEN RAISE EXCEPTION 'binding must be changed by identity administrator'; END IF;
 NEW.epoch := OLD.epoch+1;
 RETURN NEW;
END $$;
CREATE INDEX IF NOT EXISTS event_dispatch ON bridge.outbox(due) WHERE NOT dead AND delivered IS NULL;
CREATE INDEX IF NOT EXISTS read_resource_id ON bridge.resources((id::text));
CREATE INDEX IF NOT EXISTS reconcile_wait ON bridge.resources(updated) WHERE state IN ('UNKNOWN','MANUAL_REQUIRED');
COMMIT;
-- moonbridge:end version=3

-- moonbridge:migration version=4 name=004_steps.sql sha256=fa5875c0f5436d65bb55e4287fb1515704cd0991f2b462db74f3270ea90d99ad lfsha256=0cb69ee0e5aab2b59a70919759022c2e9cdb216fdb44f84330146c01a9474b3f
BEGIN;
CREATE TABLE IF NOT EXISTS bridge.steps (
 run_id uuid NOT NULL REFERENCES bridge.resources(id),
 metric text NOT NULL, snapshot text NOT NULL, fence bigint NOT NULL,
 result jsonb NOT NULL, created timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(run_id,metric,snapshot)
);
GRANT SELECT,INSERT ON bridge.steps TO mb_runtime;
CREATE TABLE IF NOT EXISTS bridge.notifications (
 resource uuid NOT NULL REFERENCES bridge.resources(id), level text NOT NULL,
 notified_at timestamptz NOT NULL DEFAULT now(), PRIMARY KEY(resource,level)
);
GRANT SELECT,INSERT ON bridge.notifications TO mb_runtime;
CREATE INDEX IF NOT EXISTS request_age ON bridge.requests(created);
CREATE INDEX IF NOT EXISTS events_by_date ON bridge.events(at);
COMMIT;
-- moonbridge:end version=4

-- moonbridge:migration version=5 name=005_assistant.sql sha256=d2d679070b326d41c18272d5707089fac57f85edc5afa51e724df625d948e8b8 lfsha256=37051c80a7714d2cd076635f0e36760869b4402f91230f1dddf8cb958ecaddad
BEGIN;
CREATE TABLE IF NOT EXISTS bridge.conversations (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), binding uuid NOT NULL REFERENCES bridge.bindings(id),
 department text NOT NULL, title text NOT NULL, deleted boolean NOT NULL DEFAULT false,
 created timestamptz NOT NULL DEFAULT now(), updated timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS conversations_owner ON bridge.conversations(binding,department,deleted,updated DESC);
CREATE TABLE IF NOT EXISTS bridge.assistant_messages (
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, conversation uuid NOT NULL REFERENCES bridge.conversations(id) ON DELETE CASCADE,
 role text NOT NULL CHECK(role IN ('user','assistant','system')), content text NOT NULL,
 payload jsonb NOT NULL DEFAULT '{}', created timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS assistant_messages_conversation ON bridge.assistant_messages(conversation,id);
CREATE TABLE IF NOT EXISTS bridge.knowledge_documents (
 id text PRIMARY KEY, department text NOT NULL, scope text NOT NULL,
 title text NOT NULL, content text NOT NULL, active boolean NOT NULL DEFAULT true,
 updated timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS knowledge_scope ON bridge.knowledge_documents(department,scope,active);
GRANT SELECT,INSERT,UPDATE ON bridge.conversations,bridge.assistant_messages TO mb_runtime;
GRANT SELECT ON bridge.knowledge_documents TO mb_runtime;
COMMIT;
-- moonbridge:end version=5

-- moonbridge:migration version=6 name=006_model_config.sql sha256=312d90f66fc966ff41a9d48ac6a345c37364184ea5f5bb99377a98af135a7428 lfsha256=07275a3442b9debfe7daa9b6e589a4f20ccf2d733f4bb86ee2ce21d60803d689
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgcrypto SCHEMA public;
CREATE TABLE IF NOT EXISTS bridge.model_configs (
 id boolean PRIMARY KEY DEFAULT true CHECK(id),
 enabled boolean NOT NULL DEFAULT false,
 provider_type text NOT NULL CHECK(provider_type IN ('openai-compatible','ollama')),
 base_url text NOT NULL,
 default_model text NOT NULL,
 api_key_encrypted bytea,
 updated_by text NOT NULL,
 updated timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT,INSERT,UPDATE ON bridge.model_configs TO mb_runtime;
COMMIT;
-- moonbridge:end version=6

-- moonbridge:migration version=7 name=007_model_providers.sql sha256=13c5be9d15ae84f288d37d0146e684b45eec2296fdb55ccfef6c1172d8062caa lfsha256=f524b724540f89bb19cb3debcc140ebfd7ca296ca6d559f29a2b99305ecaf84a
BEGIN;
CREATE TABLE IF NOT EXISTS bridge.model_providers (
 id text PRIMARY KEY,
 name text NOT NULL,
 provider_type text NOT NULL CHECK(provider_type IN ('openai-compatible','ollama')),
 base_url text NOT NULL,
 default_model text NOT NULL,
 allowed_models text[] NOT NULL DEFAULT '{}',
 available_models text[] NOT NULL DEFAULT '{}',
 api_key_encrypted bytea,
 status text NOT NULL DEFAULT 'active' CHECK(status IN ('active','disabled')),
 is_default boolean NOT NULL DEFAULT false,
 health_status text NOT NULL DEFAULT 'unknown',
 health_error text,
 health_at timestamptz,
 created timestamptz NOT NULL DEFAULT now(),
 updated timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS model_provider_default ON bridge.model_providers(is_default) WHERE is_default;
INSERT INTO bridge.model_providers(id,name,provider_type,base_url,default_model,api_key_encrypted,status,is_default,updated)
SELECT 'provider-default','默认模型供应商',provider_type,base_url,default_model,api_key_encrypted,case when enabled then 'active' else 'disabled' end,true,updated FROM bridge.model_configs WHERE id=true AND NOT EXISTS(SELECT 1 FROM bridge.model_providers)
ON CONFLICT(id) DO NOTHING;
GRANT SELECT,INSERT,UPDATE,DELETE ON bridge.model_providers TO mb_runtime;
COMMIT;
-- moonbridge:end version=7

-- moonbridge:migration version=8 name=008_enterprise.sql sha256=193b88ddc67850856be65deb4ff06c57cdeff88070a79abf2a00b0bcccef4e61 lfsha256=8e857ec6447d17e41af817d3662889c72a29d37c235591084284e8bceb1592e2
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
-- moonbridge:end version=8

-- moonbridge:migration version=9 name=009_enterprise_grants.sql sha256=af80ac949022a0e2fff4d01b53977ba79b2263ef4b28abb67f3586dbd7c640ce lfsha256=f7dc1cc1b9d72676caf62f05bb7685600616abe825391bcc7f725b8cee103f9a
BEGIN;
GRANT UPDATE(person_scopes,denied) ON bridge.bindings TO mb_runtime;
CREATE OR REPLACE FUNCTION bridge.bump_binding() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 IF pg_has_role(current_user,'mb_runtime','MEMBER') AND
    NOT pg_has_role(current_user,(SELECT relowner FROM pg_class WHERE oid=TG_RELID),'USAGE') AND
    (NEW.id IS DISTINCT FROM OLD.id OR NEW.subject IS DISTINCT FROM OLD.subject OR
     NEW.department IS DISTINCT FROM OLD.department OR NEW.client IS DISTINCT FROM OLD.client OR
     NEW.agent IS DISTINCT FROM OLD.agent OR NEW.token_hash IS DISTINCT FROM OLD.token_hash OR
     NEW.client_scopes IS DISTINCT FROM OLD.client_scopes OR NEW.agent_scopes IS DISTINCT FROM OLD.agent_scopes OR
     NEW.valid_until IS DISTINCT FROM OLD.valid_until OR NEW.active IS DISTINCT FROM OLD.active)
 THEN RAISE EXCEPTION 'binding must be changed by identity administrator'; END IF;
 NEW.epoch := OLD.epoch+1;
 RETURN NEW;
END $$;
COMMIT;
-- moonbridge:end version=9

-- moonbridge:migration version=10 name=010_hybrid_chunks.sql sha256=67563b8e1d239240f0b46dfda57438bcfdc0141efadd1d103812c7e7440c7da0 lfsha256=2dce076f76db3daa08ecd12b7da1991643e826f5f2cbe0d3509761ebf17a5b49
BEGIN;
ALTER TABLE bridge.rag_documents DROP CONSTRAINT IF EXISTS rag_documents_split_method_check;
ALTER TABLE bridge.rag_documents ADD CONSTRAINT rag_documents_split_method_check CHECK(split_method IN ('fixed','semantic','hybrid'));
COMMIT;
-- moonbridge:end version=10

-- moonbridge:migration version=11 name=011_model_provider_types.sql sha256=e500af18c469d67c372a88254d98764109b71d09a79db215d51c6ca137b4e674 lfsha256=2e6c868b88ae51674b5d86245d4f9daaa98e8b95164aa5d928cc3ad10203a290
BEGIN;
ALTER TABLE bridge.model_providers DROP CONSTRAINT IF EXISTS model_providers_provider_type_check;
ALTER TABLE bridge.model_providers ADD CONSTRAINT model_providers_provider_type_check CHECK(provider_type IN ('openai-compatible','ollama','deepseek','qwen','doubao','azure-openai','custom')) NOT VALID;
COMMIT;
-- moonbridge:end version=11

-- moonbridge:migration version=12 name=012_model_provider_check_cleanup.sql sha256=eb303fda5d064078d7f8261864b28326716f11261b2d53b80953272686efa64f lfsha256=90b6e756a6de867f392c3b14ecf3ce0242cdc9e47af671da377173fe18e3c0aa
BEGIN;
ALTER TABLE bridge.model_providers DROP CONSTRAINT IF EXISTS model_providers_provider_type_check;
ALTER TABLE bridge.model_providers DROP CONSTRAINT IF EXISTS model_providers_status_check;
COMMIT;
-- moonbridge:end version=12

-- moonbridge:migration version=13 name=013_model_provider_scalar_values.sql sha256=40ffbe5e3b2f5aeb59916d5480ac8bf0cbab432808b4fdf7945af72dd3f607b0 lfsha256=47ef1f1ee21863ea202fc68bd565c95a8e52f01acfc89d178a0d4c2d5fcd761c
BEGIN;
ALTER TABLE bridge.model_providers DROP CONSTRAINT IF EXISTS model_providers_provider_type_check;
ALTER TABLE bridge.model_providers DROP CONSTRAINT IF EXISTS model_providers_status_check;
UPDATE bridge.model_providers SET
 id=replace(id,chr(34),''),
 name=replace(name,chr(34),''),
 provider_type=replace(provider_type,chr(34),''),
 base_url=replace(base_url,chr(34),''),
 default_model=replace(default_model,chr(34),''),
 status=replace(status,chr(34),'');
ALTER TABLE bridge.model_providers ADD CONSTRAINT model_providers_provider_type_check CHECK(provider_type IN ('openai-compatible','ollama','deepseek','qwen','doubao','azure-openai','custom')) NOT VALID;
ALTER TABLE bridge.model_providers ADD CONSTRAINT model_providers_status_check CHECK(status IN ('active','disabled')) NOT VALID;
COMMIT;
-- moonbridge:end version=13

-- moonbridge:migration version=14 name=014_worker_orchestration.sql sha256=5311f4df68cd72d705adfa678ed9abed99efd6307f5abce169bc2ce7e7b3be3b lfsha256=f015107f1044ab220a30346bd41a3d058cee8619ee123ab7984477a5637e5563
BEGIN;
-- Registered interfaces use immutable capability versions. Editing retires the old version.
INSERT INTO bridge.definitions(code,version,spec,status,author,reviewer)
SELECT i.id,1,jsonb_build_object(
  'type','registered','name',i.name,'risk',CASE WHEN i.action='read' THEN 'R1' ELSE 'R2' END,
  'subject','interfaceId','metrics','[]'::jsonb,'period',false
),'PUBLISHED','system','system'
FROM bridge.interface_catalog i
ON CONFLICT(code,version) DO NOTHING;

INSERT INTO bridge.definitions(code,version,spec,status,author,reviewer)
VALUES(
  'orchestration.run',1,
  '{"type":"orchestration","name":"受控多步骤任务","risk":"R1","subject":"interfaceId","metrics":[],"period":false}'::jsonb,
  'PUBLISHED','system','system'
) ON CONFLICT(code,version) DO NOTHING;

ALTER TABLE bridge.orchestration_runs
  ADD COLUMN IF NOT EXISTS conversation_id uuid REFERENCES bridge.conversations(id),
  ADD COLUMN IF NOT EXISTS execution_id uuid REFERENCES bridge.resources(id);
ALTER TABLE bridge.orchestration_steps
  ADD COLUMN IF NOT EXISTS checkpoint jsonb NOT NULL DEFAULT '{}',
  ADD COLUMN IF NOT EXISTS updated timestamptz NOT NULL DEFAULT now();
CREATE INDEX IF NOT EXISTS orchestration_pending ON bridge.orchestration_steps(run_id,seq,state);
CREATE INDEX IF NOT EXISTS orchestration_conversation ON bridge.orchestration_runs(conversation_id) WHERE conversation_id IS NOT NULL;
COMMIT;
-- moonbridge:end version=14

-- moonbridge:migration version=15 name=015_model_provider_supported.sql sha256=2e4a0ce01a528dff285503704708db317b1a37cb8b547250e41aee698e3d46fc lfsha256=913531c199da7499cef475dbce1d89f2d0f0119e14b3217ea47a5f15b813a080
BEGIN;
-- Keep historical values for audit, but never execute protocols without a verified adapter.
UPDATE bridge.model_providers
SET status='disabled',health_status='unsupported',
    health_error='该供应商协议尚未通过执行验收',updated=now()
WHERE provider_type NOT IN ('openai-compatible','ollama');
COMMIT;
-- moonbridge:end version=15

-- moonbridge:migration version=16 name=016_unified_knowledge.sql sha256=ac6f1e70d0bd84743741f102c9e01ff8cd89872c377969576d558d7b9732ad0d lfsha256=c92e007855a716d5bcc060379004ca5559d11c9cbccad5ea9ffa8f27b3ac792b
BEGIN;
ALTER TABLE bridge.rag_documents ADD COLUMN IF NOT EXISTS source_ref text;
CREATE UNIQUE INDEX IF NOT EXISTS rag_legacy_source ON bridge.rag_documents(department,source_ref) WHERE source_ref IS NOT NULL;

INSERT INTO bridge.rag_documents(department,scope,title,file_name,split_method,embedding_model,source_ref)
SELECT k.department,k.scope,k.title,'legacy-knowledge.txt','semantic','legacy-lexical-v1',k.id
FROM bridge.knowledge_documents k
ON CONFLICT DO NOTHING;

INSERT INTO bridge.rag_chunks(document_id,seq,content,embedding)
SELECT d.id,0,k.content,'[]'::jsonb
FROM bridge.knowledge_documents k
JOIN bridge.rag_documents d ON d.department=k.department AND d.source_ref=k.id
ON CONFLICT(document_id,seq) DO NOTHING;
COMMIT;
-- moonbridge:end version=16

-- moonbridge:migration version=17 name=017_knowledge_uploads.sql sha256=11fb1e4caa813e2731c1c6612cddf43601d381683e73448ee3b87003a728aea9 lfsha256=16bab53993a8293c67b3fe3a8231e1dc639eb25451a3658f31f3f2b2c423aebd
BEGIN;
ALTER TABLE bridge.rag_documents
  ADD COLUMN IF NOT EXISTS revision integer NOT NULL DEFAULT 1,
  ADD COLUMN IF NOT EXISTS index_version uuid NOT NULL DEFAULT gen_random_uuid(),
  ADD COLUMN IF NOT EXISTS error text NOT NULL DEFAULT '';
CREATE TABLE IF NOT EXISTS bridge.rag_uploads (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 binding uuid NOT NULL REFERENCES bridge.bindings(id),
 department text NOT NULL,scope text NOT NULL,title text NOT NULL,file_name text NOT NULL,
 split_method text NOT NULL CHECK(split_method IN ('fixed','semantic','hybrid')),
 total_chunks integer NOT NULL CHECK(total_chunks BETWEEN 1 AND 256),
 total_bytes integer NOT NULL CHECK(total_bytes BETWEEN 1 AND 1048576),
 state text NOT NULL DEFAULT 'OPEN' CHECK(state IN ('OPEN','QUEUED','COMPLETED','FAILED','EXPIRED')),
 document_id uuid REFERENCES bridge.rag_documents(id),execution_id uuid REFERENCES bridge.resources(id),
 created timestamptz NOT NULL DEFAULT now(),expires timestamptz NOT NULL DEFAULT now()+interval '1 hour'
);
CREATE TABLE IF NOT EXISTS bridge.rag_upload_chunks (
 upload_id uuid NOT NULL REFERENCES bridge.rag_uploads(id) ON DELETE CASCADE,
 seq integer NOT NULL CHECK(seq>=0),content text NOT NULL,sha256 text NOT NULL,
 created timestamptz NOT NULL DEFAULT now(),PRIMARY KEY(upload_id,seq)
);
CREATE INDEX IF NOT EXISTS rag_upload_owner ON bridge.rag_uploads(binding,created DESC);
GRANT SELECT,INSERT,UPDATE,DELETE ON bridge.rag_uploads,bridge.rag_upload_chunks TO mb_runtime;
INSERT INTO bridge.definitions(code,version,spec,status,author,reviewer)
VALUES('knowledge.index',1,'{"type":"knowledge","name":"知识文档后台索引","risk":"R1","subject":"documentId","metrics":[],"period":false}'::jsonb,'PUBLISHED','system','system')
ON CONFLICT(code,version) DO NOTHING;
COMMIT;
-- moonbridge:end version=17

-- moonbridge:migration version=18 name=018_operations.sql sha256=4d3f6abd5b3f345040b7adec5010448ceae38e68cf9799bea910aaa5867fdcf6 lfsha256=2c51c36fe6323a2c2ec30a7e4ed406c7ebe411b5e82dc9f8b57a508d63c70304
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
-- moonbridge:end version=18

-- moonbridge:migration version=19 name=019_legacy_import.sql sha256=282aac21d800856ef6f6092df737f64cd49dc978ea84ef136f1e8f428e21314f lfsha256=c50456bdb0dac78962194176b53f28e1f1fbb889d0eeb7441542fed0a4b8e6ef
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
-- moonbridge:end version=19

-- moonbridge:migration version=20 name=020_setup_and_interface_review.sql sha256=0dc64275a61429ee0c7f288fe3dfc2e3c6a7471de7c204f3b9e2c8ee7723f808 lfsha256=ef849d82c4c69ed47c9b555967fcec6eed3f028301e745fc743295ab1c85e816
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
-- moonbridge:end version=20

-- moonbridge:migration version=21 name=021_hardening.sql sha256=fc6449f0fb936caafa558931e41ec5af09a59ef28b436ae8b841cb73c212d4ed lfsha256=a5d3a5001acbfc08ee8d769309f28f4a67ec233e3f72a455f7f0d0f7a08af968
BEGIN;
ALTER TABLE bridge.interface_catalog
  ADD COLUMN IF NOT EXISTS pending jsonb NOT NULL DEFAULT '{}',
  ADD COLUMN IF NOT EXISTS pending_status text NOT NULL DEFAULT '';
ALTER TABLE bridge.bindings DROP CONSTRAINT IF EXISTS bindings_subject_client_agent_key;
ALTER TABLE bridge.bindings ADD CONSTRAINT bindings_subject_department_client_agent_key
  UNIQUE(subject,department,client,agent);
INSERT INTO bridge.definitions(code,version,spec,status,author,reviewer)
VALUES
  ('assistant.plan',1,'{"type":"assistant-plan","name":"异步助手规划","risk":"R1","subject":"conversationId","metrics":[],"period":false}'::jsonb,'PUBLISHED','system','system'),
  ('orchestration.plan',1,'{"type":"orchestration-plan","name":"异步编排规划","risk":"R1","subject":"orchestrationId","metrics":[],"period":false}'::jsonb,'PUBLISHED','system','system')
ON CONFLICT(code,version) DO NOTHING;
CREATE INDEX IF NOT EXISTS bindings_subject_departments ON bridge.bindings(subject,client,department) WHERE active;
COMMIT;
-- moonbridge:end version=21

-- moonbridge:migration version=22 name=022_identity_switching.sql sha256=7e9313c0815e03f5a3fa74f3916852451b13fb25152b7ae32382124b7a3a928f lfsha256=e79f82e1a5755b602ceb145b7324e0615cb4fbfb8bc6e2abd39c1a51efaa75f9
BEGIN;
-- One login credential may identify the same person in several explicitly
-- authorized departments. The selected department is still verified on every request.
ALTER TABLE bridge.bindings DROP CONSTRAINT IF EXISTS bindings_token_hash_key;
CREATE INDEX IF NOT EXISTS bindings_token_hash_lookup
  ON bridge.bindings(token_hash) WHERE active;
COMMIT;
-- moonbridge:end version=22

-- moonbridge:migration version=23 name=023_document_import.sql sha256=f0cdd88d8dbc165a0ec21a01a72551edd398e879a50afdd91aa35f00bc86c0e4 lfsha256=7d1253e91e80e867f862d7423dd0ca098878a9447b740b2c00f82d135be03a0d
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
-- moonbridge:end version=23

-- moonbridge:migration version=24 name=024_document_import_grants.sql sha256=f26a717767829804c09973adf1224714d434ed8159f8a9264053cf78cc1be51d lfsha256=dec22bf2b2f52783dd0409af8ab97577767af1b5f050fff865360f7f11be7000
BEGIN;
-- Imported applications may expand platform capability boundaries, never person grants by itself.
GRANT UPDATE(client_scopes,agent_scopes) ON bridge.bindings TO mb_runtime;
COMMIT;
-- moonbridge:end version=24

-- moonbridge:migration version=25 name=025_application_scope_function.sql sha256=2084359add4c01e325e160a64df4df968ecd483f7f306dac65272d425909d970 lfsha256=ecadea6498eab9b0d8ec68a9e71839b3672f35e54db0f350d7908b032ae53912
BEGIN;
REVOKE UPDATE(client_scopes,agent_scopes) ON bridge.bindings FROM mb_runtime;
CREATE OR REPLACE FUNCTION bridge.expand_application_scopes(scope_input jsonb, department_input text, binding_input uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=bridge,pg_catalog AS $$
BEGIN
  IF NOT pg_has_role(session_user,'mb_runtime','MEMBER') THEN
    RAISE EXCEPTION 'application scope administrator required';
  END IF;
  IF jsonb_typeof(scope_input) <> 'array' OR jsonb_array_length(scope_input) > 100 OR
     EXISTS(SELECT 1 FROM jsonb_array_elements_text(scope_input) item(scope) WHERE length(scope) < 1 OR length(scope) > 160) THEN
    RAISE EXCEPTION 'invalid application scopes';
  END IF;
  IF NOT EXISTS(SELECT 1 FROM bindings WHERE id=binding_input AND department=department_input AND client='console' AND agent='') THEN
    RAISE EXCEPTION 'invalid application binding';
  END IF;
  UPDATE bindings b
  SET client_scopes=(SELECT array_agg(DISTINCT expanded.scope) FROM unnest(b.client_scopes || ARRAY(SELECT jsonb_array_elements_text(scope_input))) expanded(scope)),
      agent_scopes=(SELECT array_agg(DISTINCT expanded.scope) FROM unnest(b.agent_scopes || ARRAY(SELECT jsonb_array_elements_text(scope_input))) expanded(scope))
  WHERE b.department=department_input AND b.client='console' AND b.agent='';
  UPDATE bindings b
  SET person_scopes=(SELECT array_agg(DISTINCT expanded.scope) FROM unnest(b.person_scopes || ARRAY(SELECT jsonb_array_elements_text(scope_input))) expanded(scope))
  WHERE b.id=binding_input;
END $$;
REVOKE ALL ON FUNCTION bridge.expand_application_scopes(jsonb,text,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION bridge.expand_application_scopes(jsonb,text,uuid) TO mb_runtime;
COMMIT;
-- moonbridge:end version=25

-- moonbridge:migration version=26 name=026_remote_project_scan.sql sha256=a2eba8bbf088d02e620af01941739ba221de44c165b9e5f250dc8ef155e38b82 lfsha256=f2208737b31e1ed84e6452f4a1dc9964cfa15d8516c0b9416f001fccf6e6cba7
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
-- moonbridge:end version=26

-- moonbridge:migration version=27 name=027_scan_results_and_erp.sql sha256=7bbd8339a0cbc14674bb75fd75ccc839b9fc9be79bb5a2fa5b1bac54c1b72a3b lfsha256=a7e64715ae1a55c79ff2b8e0843775c1eb02c13ca24a4d67e5836dc290b44545
BEGIN;
ALTER TABLE bridge.remote_source_configs ADD COLUMN IF NOT EXISTS config_key text NOT NULL DEFAULT '';
ALTER TABLE bridge.remote_scan_jobs ADD COLUMN IF NOT EXISTS service_key text NOT NULL DEFAULT '';
ALTER TABLE bridge.integration_imports ADD COLUMN IF NOT EXISTS service_key text NOT NULL DEFAULT '';
UPDATE bridge.remote_source_configs
SET config_key=source_type||':'||lower(coalesce(nullif(repository,''),host))||':'||root_path||':'||repo_ref;
WITH ranked AS (
  SELECT id,department,config_key,row_number() OVER(PARTITION BY department,config_key ORDER BY updated DESC,created DESC,id DESC) rn
  FROM bridge.remote_source_configs
), winners AS (SELECT department,config_key,id AS winner_id FROM ranked WHERE rn=1)
UPDATE bridge.remote_scan_jobs j SET source_id=w.winner_id
FROM ranked r JOIN winners w ON w.department=r.department AND w.config_key=r.config_key
WHERE j.source_id=r.id AND r.rn>1;
WITH ranked AS (
  SELECT id,department,config_key,row_number() OVER(PARTITION BY department,config_key ORDER BY updated DESC,created DESC,id DESC) rn
  FROM bridge.remote_source_configs
) DELETE FROM bridge.remote_source_configs s USING ranked r WHERE s.id=r.id AND r.rn>1;
CREATE UNIQUE INDEX IF NOT EXISTS remote_sources_config_unique ON bridge.remote_source_configs(department,config_key);
UPDATE bridge.remote_scan_jobs j
SET service_key=s.source_type||':'||lower(coalesce(nullif(s.repository,''),s.host))||':'||s.root_path||':default'
FROM bridge.remote_source_configs s WHERE s.id=j.source_id AND j.service_key='';
UPDATE bridge.integration_imports i SET service_key=j.service_key
FROM bridge.remote_scan_jobs j WHERE i.source_job_id=j.id AND i.service_key='';
CREATE TABLE IF NOT EXISTS bridge.remote_service_results (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 department text NOT NULL,
 service_key text NOT NULL,
 service_name text NOT NULL,
 source_id uuid REFERENCES bridge.remote_source_configs(id),
 latest_job_id uuid REFERENCES bridge.remote_scan_jobs(id),
 current_import_id uuid REFERENCES bridge.integration_imports(id),
 published_import_id uuid REFERENCES bridge.integration_imports(id),
 result_status text NOT NULL CHECK(result_status IN ('empty','review','published','updated','disabled')),
 latest_version text NOT NULL DEFAULT '',
 created timestamptz NOT NULL DEFAULT now(),
 updated timestamptz NOT NULL DEFAULT now(),
 UNIQUE(department,service_key)
);
CREATE INDEX IF NOT EXISTS remote_results_updated ON bridge.remote_service_results(department,result_status,updated DESC);
WITH ranked AS (
  SELECT i.*,row_number() OVER(PARTITION BY i.department,i.service_key ORDER BY i.created DESC,i.id DESC) rn
  FROM bridge.integration_imports i WHERE i.source_type='ssh_scan' AND i.service_key<>''
), latest AS (SELECT * FROM ranked WHERE rn=1), published AS (
  SELECT DISTINCT ON(department,service_key) id,department,service_key FROM bridge.integration_imports
  WHERE source_type='ssh_scan' AND service_key<>'' AND status='applied'
  ORDER BY department,service_key,created DESC,id DESC
)
INSERT INTO bridge.remote_service_results(department,service_key,service_name,source_id,latest_job_id,current_import_id,published_import_id,result_status,latest_version)
SELECT l.department,l.service_key,l.draft->'service'->>'name',j.source_id,j.id,l.id,p.id,
  CASE WHEN p.id IS NOT NULL AND p.id<>l.id THEN 'updated' WHEN p.id IS NOT NULL THEN 'published' ELSE 'review' END,
  l.source_revision
FROM latest l JOIN bridge.remote_scan_jobs j ON j.draft_import_id=l.id
LEFT JOIN published p ON p.department=l.department AND p.service_key=l.service_key
ON CONFLICT(department,service_key) DO NOTHING;
CREATE INDEX IF NOT EXISTS integration_imports_service ON bridge.integration_imports(department,service_key,created DESC);
CREATE INDEX IF NOT EXISTS remote_jobs_service ON bridge.remote_scan_jobs(department,service_key,created DESC);
GRANT SELECT,INSERT,UPDATE,DELETE ON bridge.remote_service_results TO mb_runtime;
COMMIT;
-- moonbridge:end version=27

-- moonbridge:migration version=28 name=028_t100_source_types.sql sha256=084b983210786694ba2c6273497d7be7a2e01cbf15b1812db1b0036471002ccf lfsha256=5a597e8470aa49764674e04c6a12ee23d1c1751a85f753a2af9eec749392e63c
BEGIN;
ALTER TABLE bridge.remote_source_configs DROP CONSTRAINT IF EXISTS remote_source_configs_source_type_check;
ALTER TABLE bridge.remote_source_configs ADD CONSTRAINT remote_source_configs_source_type_check
 CHECK(source_type IN ('local','git_ssh','sftp','t100_adapter','t100_metadata','t100_webservice')) NOT VALID;
COMMIT;
-- moonbridge:end version=28

-- moonbridge:migration version=29 name=029_service_identity_unification.sql sha256=cceb315b3a4f439af1e35825d3f649e50a06c554bbe298bd1e24be7c4cfbd717 lfsha256=c018bff00f9c487592de2060cd48e05e2fc50d150f4c33cff9b068a832b0f166
BEGIN;
UPDATE bridge.remote_scan_jobs SET service_key=substring(service_key from position(':' in service_key)+1) WHERE position(':' in service_key)>0;
UPDATE bridge.integration_imports SET service_key=substring(service_key from position(':' in service_key)+1) WHERE position(':' in service_key)>0;
WITH normalized AS (
  SELECT id,department,substring(service_key from position(':' in service_key)+1) AS new_key,
    row_number() OVER(PARTITION BY department,substring(service_key from position(':' in service_key)+1)
      ORDER BY (result_status='published') DESC,updated DESC,id DESC) rn
  FROM bridge.remote_service_results
)
DELETE FROM bridge.remote_service_results r USING normalized n WHERE r.id=n.id AND n.rn>1;
UPDATE bridge.remote_service_results SET service_key=substring(service_key from position(':' in service_key)+1) WHERE position(':' in service_key)>0;
COMMIT;
-- moonbridge:end version=29

-- moonbridge:migration version=30 name=030_genero_soap_transport.sql sha256=f30ff0d1c4b76f11d3d6c66ae459f4b7afea0dcb698cd5560aa13687d007a1eb lfsha256=385745633d15d62c4df7ac3ebd2d5a003272ddb53029d07605a035db460fb540
BEGIN;
UPDATE bridge.interface_catalog
SET response_mapping=response_mapping||jsonb_build_object('transport','genero-soap','endpointVerified',false),updated=now()
WHERE (path='/HrmService' OR path='/WorkflowServiceXml')
  AND coalesce(response_mapping->>'transport','')<>'genero-soap';
COMMIT;
-- moonbridge:end version=30

-- moonbridge:migration version=31 name=031_qa_security_and_audit.sql sha256=dc1eb50bb543497784196b6313825dbacbcdb162b0abd08a550752fc816c95b7 lfsha256=3812f39e72041c0bd771dc595f724e46a0a6de9758efed04c8f5280a31e0ecb1
BEGIN;
ALTER TABLE bridge.audit_archive_runs ADD COLUMN IF NOT EXISTS pending_seq jsonb NOT NULL DEFAULT '[]'::jsonb;
UPDATE bridge.remote_source_configs
SET health_error='T100_METADATA_CONNECTION_FAILED',updated=now()
WHERE source_type='t100_metadata'
  AND coalesce(health_error,'')<>''
  AND (health_error ILIKE '%connect %' OR health_error ILIKE '%password%' OR health_error ILIKE '%ORA-%' OR health_error ILIKE '%SP2-%');
UPDATE bridge.rag_documents d
SET status='archived'
FROM bridge.knowledge_documents k
WHERE d.department=k.department AND d.source_ref=k.id AND NOT k.active AND d.status<>'archived';
COMMIT;
-- moonbridge:end version=31

-- moonbridge:migration version=32 name=032_kill_switches.sql sha256=83b66316343373ab55d05736d4a6903a7a679c1a1e62b2faa7e49d12eea0387c lfsha256=83b66316343373ab55d05736d4a6903a7a679c1a1e62b2faa7e49d12eea0387c
BEGIN;
ALTER TABLE bridge.settings ADD COLUMN IF NOT EXISTS stop_new_tasks boolean NOT NULL DEFAULT false;
ALTER TABLE bridge.settings ADD COLUMN IF NOT EXISTS stop_new_dryrun boolean NOT NULL DEFAULT false;
ALTER TABLE bridge.settings ADD COLUMN IF NOT EXISTS capability_write_kills jsonb NOT NULL DEFAULT '[]'::jsonb;
GRANT UPDATE(stop_new_tasks,stop_new_dryrun,capability_write_kills) ON bridge.settings TO mb_runtime;
COMMIT;
-- moonbridge:end version=32

-- moonbridge:migration version=33 name=033_alert_deliveries.sql sha256=946c160db228aa89c746a98dd6f7616df5b82680a1a5626c274ab29a9bb17645 lfsha256=946c160db228aa89c746a98dd6f7616df5b82680a1a5626c274ab29a9bb17645
-- Durable state for the external alert webhook so each firing episode is
-- delivered once, retries use bounded backoff and all workers share dedup.
BEGIN;
CREATE TABLE IF NOT EXISTS bridge.alert_deliveries (
  code text PRIMARY KEY,
  episode uuid NOT NULL DEFAULT gen_random_uuid(),
  severity text NOT NULL,
  active boolean NOT NULL DEFAULT true,
  payload jsonb NOT NULL DEFAULT '{}',
  first_seen timestamptz NOT NULL DEFAULT now(),
  last_seen timestamptz NOT NULL DEFAULT now(),
  attempts integer NOT NULL DEFAULT 0,
  due timestamptz NOT NULL DEFAULT now(),
  lease timestamptz,
  notified_at timestamptz,
  last_error text
);
GRANT SELECT,INSERT,UPDATE ON bridge.alert_deliveries TO mb_runtime;
COMMIT;
-- moonbridge:end version=33

-- moonbridge:migration version=34 name=034_oidc_login.sql sha256=5f8ab1b28cc105c8f79f07ed65218a1aa8228f73ad4d8618423aef56c461e4af lfsha256=5f8ab1b28cc105c8f79f07ed65218a1aa8228f73ad4d8618423aef56c461e4af
-- Native OIDC Authorization Code + PKCE login state and opaque session store.
-- Only hashes of the browser state and session token are persisted; login
-- transactions are single use and time bounded.
BEGIN;
CREATE TABLE IF NOT EXISTS bridge.oidc_login_states (
  state_hash bytea PRIMARY KEY,
  nonce text NOT NULL,
  code_verifier text NOT NULL,
  redirect_path text NOT NULL,
  created timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL,
  consumed_at timestamptz
);
CREATE INDEX IF NOT EXISTS oidc_login_states_expiry ON bridge.oidc_login_states(expires_at);
CREATE TABLE IF NOT EXISTS bridge.oidc_sessions (
  token_hash bytea PRIMARY KEY,
  subject text NOT NULL,
  created timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL
);
CREATE INDEX IF NOT EXISTS oidc_sessions_expiry ON bridge.oidc_sessions(expires_at);
GRANT SELECT,INSERT,UPDATE,DELETE ON bridge.oidc_login_states TO mb_runtime;
GRANT SELECT,INSERT,UPDATE,DELETE ON bridge.oidc_sessions TO mb_runtime;
COMMIT;
-- moonbridge:end version=34

-- moonbridge:migration version=35 name=035_model_usage.sql sha256=69393ef3d33f7054e1f0c4c882f18a19e406a2f331ee96fa733ec83ef354d359 lfsha256=69393ef3d33f7054e1f0c4c882f18a19e406a2f331ee96fa733ec83ef354d359
-- Durable model token usage and estimated cost ledger for cost governance.
-- Only economics metadata is persisted; prompts, responses and credentials
-- are never stored here.
BEGIN;
CREATE TABLE IF NOT EXISTS bridge.model_usage (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  created timestamptz NOT NULL DEFAULT now(),
  subject text NOT NULL DEFAULT '',
  department text NOT NULL DEFAULT '',
  provider_id text NOT NULL DEFAULT '',
  model text NOT NULL DEFAULT '',
  kind text NOT NULL DEFAULT '',
  prompt_tokens bigint NOT NULL DEFAULT 0,
  completion_tokens bigint NOT NULL DEFAULT 0,
  total_tokens bigint NOT NULL DEFAULT 0,
  cost_micros bigint NOT NULL DEFAULT 0,
  usage_source text NOT NULL DEFAULT 'none' CHECK (usage_source IN ('provider','estimated','none'))
);
CREATE INDEX IF NOT EXISTS model_usage_created ON bridge.model_usage(created);
CREATE INDEX IF NOT EXISTS model_usage_department_created ON bridge.model_usage(department,created);
GRANT SELECT,INSERT ON bridge.model_usage TO mb_runtime;
COMMIT;
-- moonbridge:end version=35

-- moonbridge:migration version=36 name=036_outbound_guard.sql sha256=77fdaf253c0646f3b37d2672ce7cf845a270b1b66f200274007dbc8325241512 lfsha256=77fdaf253c0646f3b37d2672ce7cf845a270b1b66f200274007dbc8325241512
-- Shared per-minute outbound rate-limit windows across API/Worker instances.
-- Keys are outbound guard target keys; counts are capped by the caller so
-- rejected calls cannot grow a window row unboundedly.
BEGIN;
CREATE TABLE IF NOT EXISTS bridge.outbound_rate_windows (
  guard_key text NOT NULL,
  window_start_ms bigint NOT NULL,
  calls integer NOT NULL DEFAULT 0 CHECK (calls >= 0),
  PRIMARY KEY (guard_key, window_start_ms)
);
CREATE INDEX IF NOT EXISTS outbound_rate_windows_start ON bridge.outbound_rate_windows(window_start_ms);
GRANT SELECT, INSERT, UPDATE, DELETE ON bridge.outbound_rate_windows TO mb_runtime;
COMMIT;
-- moonbridge:end version=36

-- moonbridge:migration version=37 name=037_outbound_circuit.sql sha256=a88104bd72d10d75ac1dbf6b11e1cb4bb6659960207f15a351db4c17dc34e0a0 lfsha256=a88104bd72d10d75ac1dbf6b11e1cb4bb6659960207f15a351db4c17dc34e0a0
-- Shared outbound circuit-breaker state and half-open probe leases across
-- API/Worker instances. Rows are keyed by the outbound guard target key and
-- stale rows are cleaned by the Worker after 24 hours without state changes.
BEGIN;
CREATE TABLE IF NOT EXISTS bridge.outbound_circuits (
  guard_key text PRIMARY KEY,
  state text NOT NULL DEFAULT 'closed' CHECK (state IN ('closed','open','probing')),
  failures integer NOT NULL DEFAULT 0 CHECK (failures >= 0),
  open_until_ms bigint NOT NULL DEFAULT 0,
  probe_until_ms bigint NOT NULL DEFAULT 0,
  updated_at_ms bigint NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS outbound_circuits_updated ON bridge.outbound_circuits(updated_at_ms);
GRANT SELECT, INSERT, UPDATE, DELETE ON bridge.outbound_circuits TO mb_runtime;
COMMIT;
-- moonbridge:end version=37

-- moonbridge:migration version=38 name=038_outbound_bulkhead.sql sha256=9c505b1d4f4a1fcce8b6540ce670930cf4fd9c3efdf6180540cd5aacf00987b5 lfsha256=9c505b1d4f4a1fcce8b6540ce670930cf4fd9c3efdf6180540cd5aacf00987b5
-- Shared outbound concurrency bulkhead slots across API/Worker instances.
-- Each admitted call owns a short lease row keyed by the outbound guard target
-- key and a unique slot token; expired leases from crashed instances are
-- reclaimed on admit and by the Worker cleanup loop.
BEGIN;
CREATE TABLE IF NOT EXISTS bridge.outbound_bulkhead_slots (
  guard_key text NOT NULL,
  slot_token text NOT NULL,
  lease_until_ms bigint NOT NULL,
  PRIMARY KEY (guard_key, slot_token)
);
CREATE INDEX IF NOT EXISTS outbound_bulkhead_slots_lease ON bridge.outbound_bulkhead_slots(lease_until_ms);
GRANT SELECT, INSERT, UPDATE, DELETE ON bridge.outbound_bulkhead_slots TO mb_runtime;
COMMIT;
-- moonbridge:end version=38

-- moonbridge:migration version=39 name=039_audit_chain.sql sha256=5a667e6ef85cad4eb2eef00568e9ffb41418649053f4c4129a68328c8281f20d lfsha256=5a667e6ef85cad4eb2eef00568e9ffb41418649053f4c4129a68328c8281f20d
-- Tamper-evident hash chain for native bridge.events audit rows.
-- Events stay append-only in bridge.events. The Worker periodically seals
-- committed events into an ordered SHA-256 chain stored in
-- bridge.audit_chain_entries so later row edits or deletions can be detected
-- online. Like any local chain this does not prevent an administrator from
-- rewriting both the data and the chain; pair it with the offline archive
-- verification and write-once/offsite storage.
BEGIN;
CREATE TABLE IF NOT EXISTS bridge.audit_chain_state (
  id boolean PRIMARY KEY DEFAULT true CHECK (id),
  entries bigint NOT NULL DEFAULT 0 CHECK (entries >= 0),
  last_hash text NOT NULL DEFAULT ''
);
INSERT INTO bridge.audit_chain_state(id) VALUES (true) ON CONFLICT (id) DO NOTHING;
CREATE TABLE IF NOT EXISTS bridge.audit_chain_entries (
  chain_seq bigint PRIMARY KEY CHECK (chain_seq > 0),
  event_seq bigint NOT NULL UNIQUE,
  event_eid uuid NOT NULL UNIQUE REFERENCES bridge.events(eid),
  prev_hash text NOT NULL,
  entry_hash text NOT NULL CHECK (length(entry_hash) = 64),
  sealed_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX IF NOT EXISTS audit_chain_entries_event_seq
  ON bridge.audit_chain_entries(event_seq);
GRANT SELECT, INSERT, UPDATE, DELETE ON bridge.audit_chain_state, bridge.audit_chain_entries TO mb_runtime;
COMMIT;
-- moonbridge:end version=39

-- moonbridge:migration version=40 name=040_definition_canary.sql sha256=5c5311c7ed142ec0ff1954b9a72da04a1755da70deb671a0fd24dbf6116fa23c lfsha256=5c5311c7ed142ec0ff1954b9a72da04a1755da70deb671a0fd24dbf6116fa23c
-- Department-scoped canary (grey release) versions of capability definitions.
-- A code keeps its PUBLISHED stable version as the default fallback and may
-- expose one CANARY version to the departments listed in canary.departments.
BEGIN;
ALTER TABLE bridge.definitions DROP CONSTRAINT IF EXISTS definitions_status_check;
ALTER TABLE bridge.definitions
  ADD CONSTRAINT definitions_status_check
  CHECK(status IN ('DRAFT','VALIDATED','REVIEWED','PUBLISHED','SUSPENDED','RETIRED','CANARY'));
ALTER TABLE bridge.definitions
  ADD COLUMN IF NOT EXISTS canary jsonb NOT NULL DEFAULT '{}'::jsonb;
CREATE UNIQUE INDEX IF NOT EXISTS canary_version ON bridge.definitions(code) WHERE status='CANARY';
GRANT UPDATE(canary) ON bridge.definitions TO mb_runtime;
COMMIT;
-- moonbridge:end version=40

-- moonbridge:migration version=41 name=041_alert_delivery_attempts.sql sha256=59e2ebe72877dabb8d38ddc46dd408d36dd9e725c559268a364124e49e7f64fa lfsha256=59e2ebe72877dabb8d38ddc46dd408d36dd9e725c559268a364124e49e7f64fa
-- Track when the last webhook delivery attempt happened so operators can
-- inspect stuck or exhausted alert deliveries before requeueing them.
BEGIN;
ALTER TABLE bridge.alert_deliveries
  ADD COLUMN IF NOT EXISTS last_attempt_at timestamptz;
COMMIT;
-- moonbridge:end version=41

-- moonbridge:migration version=42 name=042_alert_webhook_status.sql sha256=2e4c1a99f9c1505967752d665de40c750e3a191bb2b8f52b6f4325001c910616 lfsha256=5fb1e938aeee41d0bc9641a3e72f3f2d930f1e78b31465e088660f3345e6e931
-- Persist the worker-side alert webhook configuration status (never the URL
-- or token) so the API metrics endpoint reports it accurately even when the
-- API and Worker run with separate environments.
BEGIN;
ALTER TABLE bridge.settings
  ADD COLUMN IF NOT EXISTS alert_webhook jsonb NOT NULL DEFAULT '{}'::jsonb;
GRANT UPDATE(alert_webhook) ON bridge.settings TO mb_runtime;
COMMIT;
-- moonbridge:end version=42

-- moonbridge:migration version=43 name=043_alert_delivery_history.sql sha256=a1624adf9623954070ab87465996c308cc04a332cd4154a8d3353617eaee1634 lfsha256=76a3eeb78bfd588057547f4ab7b55cd639b442cabc421775d61c674ea34b3875
-- Bounded event history for the external alert webhook so operators can see a
-- 24 hour delivery trend (notified / failed / exhausted / resolved / requeued)
-- instead of only the current state of each alert episode. Only delivery
-- metadata is stored: no webhook URL, token or payload body.
BEGIN;
CREATE TABLE IF NOT EXISTS bridge.alert_delivery_history (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  code text NOT NULL,
  episode uuid NOT NULL,
  event text NOT NULL CHECK (event IN ('notified','failed','exhausted','resolved','requeued')),
  attempt integer NOT NULL DEFAULT 0 CHECK (attempt >= 0),
  error text,
  at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS alert_delivery_history_at_idx
  ON bridge.alert_delivery_history (at DESC);
CREATE INDEX IF NOT EXISTS alert_delivery_history_code_at_idx
  ON bridge.alert_delivery_history (code, at DESC);
GRANT SELECT,INSERT,DELETE ON bridge.alert_delivery_history TO mb_runtime;
COMMIT;
-- moonbridge:end version=43

-- moonbridge:migration version=44 name=044_agent_graph.sql sha256=8ed85d82a7d67cc573ff81ff9940047d19c37bdc4bcbe5f495a8328a737003a9 lfsha256=87b5630e2d5b55f1840679c293bc117650522f84d3739789b74e3a5bae1e3166
BEGIN;
-- Immutable Agent invocation/callback topology for each orchestration run.
-- Runtime state remains in orchestration_steps and is projected at query time.
ALTER TABLE bridge.orchestration_runs
  ADD COLUMN IF NOT EXISTS agent_graph jsonb NOT NULL DEFAULT '{}'::jsonb;
ALTER TABLE bridge.orchestration_steps
  ADD COLUMN IF NOT EXISTS started_at timestamptz,
  ADD COLUMN IF NOT EXISTS finished_at timestamptz;
CREATE INDEX IF NOT EXISTS orchestration_steps_run_state ON bridge.orchestration_steps(run_id,state);
GRANT UPDATE(agent_graph) ON bridge.orchestration_runs TO mb_runtime;
GRANT UPDATE(started_at,finished_at) ON bridge.orchestration_steps TO mb_runtime;
COMMIT;
-- moonbridge:end version=44

-- moonbridge:migration version=45 name=045_assistant_intent.sql sha256=2f672bdcc61473cfe16957f5c25e55e58d58f903c6a30c26ff6d2c409c357687 lfsha256=37827fbb82a9d74b481e4786ae8cc18a4e823d373fe8384cf6b04b6a36cb6700
BEGIN;

CREATE TABLE IF NOT EXISTS bridge.assistant_intent_policies (
 department text PRIMARY KEY,
 auto_execute_threshold integer NOT NULL DEFAULT 80 CHECK(auto_execute_threshold BETWEEN 0 AND 100),
 retrieve_threshold integer NOT NULL DEFAULT 60 CHECK(retrieve_threshold BETWEEN 0 AND 100),
 clarify_threshold integer NOT NULL DEFAULT 40 CHECK(clarify_threshold BETWEEN 0 AND 100),
 max_subtasks integer NOT NULL DEFAULT 3 CHECK(max_subtasks BETWEEN 1 AND 3),
 enabled boolean NOT NULL DEFAULT true,
 updated_by text NOT NULL DEFAULT 'system',
 created timestamptz NOT NULL DEFAULT now(),
 updated timestamptz NOT NULL DEFAULT now(),
 CHECK(auto_execute_threshold >= retrieve_threshold AND retrieve_threshold >= clarify_threshold)
);
INSERT INTO bridge.assistant_intent_policies(department) VALUES('') ON CONFLICT(department) DO NOTHING;

CREATE TABLE IF NOT EXISTS bridge.assistant_turns (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 conversation uuid NOT NULL REFERENCES bridge.conversations(id) ON DELETE CASCADE,
 binding uuid NOT NULL REFERENCES bridge.bindings(id),
 department text NOT NULL,
 question text NOT NULL,
 intent_frame jsonb NOT NULL,
 route text NOT NULL,
 confidence numeric(5,4) NOT NULL,
 status text NOT NULL,
 answerability jsonb NOT NULL DEFAULT '{}',
 planner_mode text NOT NULL,
 decision_summary jsonb NOT NULL DEFAULT '{}',
 error_code text NOT NULL DEFAULT '',
 created timestamptz NOT NULL DEFAULT now(),
 updated timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS assistant_turns_conversation ON bridge.assistant_turns(conversation,created DESC);
CREATE INDEX IF NOT EXISTS assistant_turns_owner ON bridge.assistant_turns(binding,department,created DESC);

CREATE TABLE IF NOT EXISTS bridge.assistant_subtasks (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 turn_id uuid NOT NULL REFERENCES bridge.assistant_turns(id) ON DELETE CASCADE,
 seq integer NOT NULL CHECK(seq BETWEEN 0 AND 2),
 intent_type text NOT NULL,
 content text NOT NULL,
 capability text NOT NULL DEFAULT '',
 confidence numeric(5,4) NOT NULL,
 status text NOT NULL,
 evidence jsonb NOT NULL DEFAULT '{}',
 result_ref text NOT NULL DEFAULT '',
 error_code text NOT NULL DEFAULT '',
 created timestamptz NOT NULL DEFAULT now(),
 updated timestamptz NOT NULL DEFAULT now(),
 UNIQUE(turn_id,seq)
);
CREATE INDEX IF NOT EXISTS assistant_subtasks_turn ON bridge.assistant_subtasks(turn_id,seq);

CREATE TABLE IF NOT EXISTS bridge.assistant_retrievals (
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 turn_id uuid NOT NULL REFERENCES bridge.assistant_turns(id) ON DELETE CASCADE,
 subtask_id uuid REFERENCES bridge.assistant_subtasks(id) ON DELETE SET NULL,
 query_text text NOT NULL,
 strategy text NOT NULL,
 embedding_model text NOT NULL DEFAULT '',
 candidates integer NOT NULL DEFAULT 0,
 selected integer NOT NULL DEFAULT 0,
 evidence jsonb NOT NULL DEFAULT '[]',
 created timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS assistant_retrievals_turn ON bridge.assistant_retrievals(turn_id,id);

CREATE TABLE IF NOT EXISTS bridge.assistant_feedback (
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 turn_id uuid NOT NULL REFERENCES bridge.assistant_turns(id) ON DELETE CASCADE,
 binding uuid NOT NULL REFERENCES bridge.bindings(id),
 rating integer NOT NULL CHECK(rating IN (-1,1)),
 category text NOT NULL DEFAULT '',
 comment text NOT NULL DEFAULT '',
 created timestamptz NOT NULL DEFAULT now(),
 UNIQUE(turn_id,binding)
);

CREATE TABLE IF NOT EXISTS bridge.assistant_evaluations (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 department text NOT NULL,
 created_by text NOT NULL,
 mode text NOT NULL,
 total integer NOT NULL,
 passed integer NOT NULL,
 metrics jsonb NOT NULL,
 cases jsonb NOT NULL,
 created timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS assistant_evaluations_department ON bridge.assistant_evaluations(department,created DESC);

GRANT SELECT,INSERT,UPDATE ON bridge.assistant_intent_policies TO mb_runtime;
GRANT SELECT,INSERT,UPDATE ON bridge.assistant_turns,bridge.assistant_subtasks,bridge.assistant_retrievals,bridge.assistant_feedback TO mb_runtime;
GRANT SELECT,INSERT ON bridge.assistant_evaluations TO mb_runtime;
GRANT USAGE,SELECT ON SEQUENCE bridge.assistant_retrievals_id_seq TO mb_runtime;
GRANT USAGE,SELECT ON SEQUENCE bridge.assistant_feedback_id_seq TO mb_runtime;
COMMIT;
-- moonbridge:end version=45

-- moonbridge:migration version=46 name=046_worker_heartbeat_retention.sql sha256=e212de5c28e745af1f7dc335d8edfe4f8a770bca468883761a7f5d6601f2b4f4 lfsha256=e212de5c28e745af1f7dc335d8edfe4f8a770bca468883761a7f5d6601f2b4f4
-- Worker heartbeat retention. A Worker writes its heartbeat every 5 seconds and
-- any row older than 15 seconds counts as stale. Rows of instances that exited,
-- crashed, or were scaled down used to stay forever, so the STALE_WORKERS alert
-- kept firing permanently after a restart and the metrics payload kept growing.
-- The Worker now prunes rows older than MB_WORKER_HEARTBEAT_TTL_SECONDS
-- (default 600 seconds), which needs DELETE for the runtime role and an index
-- on seen_at.
BEGIN;
CREATE INDEX IF NOT EXISTS worker_heartbeats_seen_at_idx
  ON bridge.worker_heartbeats (seen_at);
GRANT DELETE ON bridge.worker_heartbeats TO mb_runtime;
COMMIT;
-- moonbridge:end version=46

-- moonbridge:migration version=47 name=047_report_center.sql sha256=497ea425a0371390cf18f77c493d902c9cc44530176c10174857cf959defc737 lfsha256=497ea425a0371390cf18f77c493d902c9cc44530176c10174857cf959defc737
BEGIN;

-- Report center: a permission-bound consumption layer above authorized Agents.
-- Templates describe analysis; they never carry Agent or data permissions.
ALTER TABLE bridge.agent_registry
  ADD COLUMN IF NOT EXISTS report_capability jsonb NOT NULL DEFAULT '{"enabled":false}'::jsonb,
  ADD COLUMN IF NOT EXISTS version integer NOT NULL DEFAULT 1;

CREATE TABLE IF NOT EXISTS bridge.report_templates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  description text NOT NULL DEFAULT '',
  owner_type text NOT NULL CHECK(owner_type IN ('PERSONAL','DEPARTMENT','SYSTEM')),
  owner_id text NOT NULL DEFAULT '',
  department text NOT NULL DEFAULT '',
  spec jsonb NOT NULL DEFAULT '{}'::jsonb,
  status text NOT NULL CHECK(status IN ('DRAFT','PENDING_REVIEW','ACTIVE','DISABLED','ARCHIVED')),
  version integer NOT NULL DEFAULT 1,
  rev integer NOT NULL DEFAULT 1,
  created_by text NOT NULL,
  reviewed_by text NOT NULL DEFAULT '',
  review_note text NOT NULL DEFAULT '',
  source_template_id uuid,
  source_version integer NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS report_templates_scope ON bridge.report_templates(owner_type,department,status,updated_at DESC);
CREATE INDEX IF NOT EXISTS report_templates_owner ON bridge.report_templates(created_by,updated_at DESC);

CREATE TABLE IF NOT EXISTS bridge.report_template_versions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  template_id uuid NOT NULL REFERENCES bridge.report_templates(id) ON DELETE CASCADE,
  version integer NOT NULL,
  name text NOT NULL,
  description text NOT NULL DEFAULT '',
  spec jsonb NOT NULL,
  status text NOT NULL,
  change_note text NOT NULL DEFAULT '',
  created_by text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(template_id,version)
);

CREATE TABLE IF NOT EXISTS bridge.report_template_grants (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  template_id uuid NOT NULL REFERENCES bridge.report_templates(id) ON DELETE CASCADE,
  subject_type text NOT NULL CHECK(subject_type IN ('USER','ROLE','DEPARTMENT')),
  subject_id text NOT NULL,
  department text NOT NULL DEFAULT '',
  actions text[] NOT NULL DEFAULT '{}',
  granted_by text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(template_id,subject_type,subject_id,department)
);

CREATE TABLE IF NOT EXISTS bridge.reports (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  description text NOT NULL DEFAULT '',
  business_type text NOT NULL DEFAULT '',
  owner text NOT NULL,
  binding uuid NOT NULL REFERENCES bridge.bindings(id),
  department text NOT NULL,
  template_id uuid REFERENCES bridge.report_templates(id) ON DELETE SET NULL,
  template_version integer NOT NULL DEFAULT 0,
  spec jsonb NOT NULL,
  filters jsonb NOT NULL DEFAULT '{}'::jsonb,
  status text NOT NULL DEFAULT 'ACTIVE' CHECK(status IN ('ACTIVE','DISABLED','ARCHIVED')),
  rev integer NOT NULL DEFAULT 1,
  last_run_id uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS reports_owner ON bridge.reports(owner,department,status,updated_at DESC);

CREATE TABLE IF NOT EXISTS bridge.report_schedules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  kind text NOT NULL DEFAULT 'SCHEDULE' CHECK(kind IN ('SCHEDULE','ANOMALY')),
  template_id uuid REFERENCES bridge.report_templates(id) ON DELETE SET NULL,
  report_id uuid REFERENCES bridge.reports(id) ON DELETE SET NULL,
  spec jsonb NOT NULL DEFAULT '{}'::jsonb,
  owner text NOT NULL,
  department text NOT NULL,
  recipients jsonb NOT NULL DEFAULT '[]'::jsonb,
  cadence text NOT NULL DEFAULT 'DAILY' CHECK(cadence IN ('DAILY','WEEKLY','MONTHLY')),
  hour integer NOT NULL DEFAULT 8 CHECK(hour BETWEEN 0 AND 23),
  day_of_week integer NOT NULL DEFAULT 1 CHECK(day_of_week BETWEEN 0 AND 6),
  day_of_month integer NOT NULL DEFAULT 1 CHECK(day_of_month BETWEEN 1 AND 28),
  enabled boolean NOT NULL DEFAULT true,
  next_run_at timestamptz NOT NULL DEFAULT now(),
  last_run_at timestamptz,
  anomaly jsonb NOT NULL DEFAULT '{}'::jsonb,
  last_state text NOT NULL DEFAULT '',
  rev integer NOT NULL DEFAULT 1,
  created_by text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS report_schedules_due ON bridge.report_schedules(enabled,next_run_at);
CREATE INDEX IF NOT EXISTS report_schedules_department ON bridge.report_schedules(department,updated_at DESC);

CREATE TABLE IF NOT EXISTS bridge.report_runs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  template_id uuid REFERENCES bridge.report_templates(id) ON DELETE SET NULL,
  template_version integer NOT NULL DEFAULT 0,
  template_name text NOT NULL DEFAULT '',
  report_id uuid REFERENCES bridge.reports(id) ON DELETE SET NULL,
  schedule_id uuid REFERENCES bridge.report_schedules(id) ON DELETE SET NULL,
  trigger text NOT NULL DEFAULT 'USER',
  requested_by text NOT NULL,
  binding uuid NOT NULL REFERENCES bridge.bindings(id),
  department text NOT NULL,
  question text NOT NULL DEFAULT '',
  resolved_spec jsonb NOT NULL DEFAULT '{}'::jsonb,
  data_scope_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
  policy_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
  agent_execution_ids jsonb NOT NULL DEFAULT '[]'::jsonb,
  dataset_id uuid,
  state text NOT NULL CHECK(state IN ('DRAFT','VALIDATING','QUEUED','RUNNING','COMPLETED','NEEDS_INPUT','PARTIAL','PERMISSION_DENIED','FAILED','EXPIRED','CANCELLED')),
  error_code text NOT NULL DEFAULT '',
  error_message text NOT NULL DEFAULT '',
  message text NOT NULL DEFAULT '',
  cache_key text NOT NULL DEFAULT '',
  job_id uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  completed_at timestamptz,
  updated_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz
);
CREATE INDEX IF NOT EXISTS report_runs_owner ON bridge.report_runs(requested_by,department,created_at DESC);
CREATE INDEX IF NOT EXISTS report_runs_department ON bridge.report_runs(department,created_at DESC);
CREATE INDEX IF NOT EXISTS report_runs_state ON bridge.report_runs(state,updated_at DESC);

CREATE TABLE IF NOT EXISTS bridge.report_datasets (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  run_id uuid NOT NULL REFERENCES bridge.report_runs(id) ON DELETE CASCADE,
  schema jsonb NOT NULL DEFAULT '{}'::jsonb,
  rows jsonb NOT NULL DEFAULT '[]'::jsonb,
  total_rows integer NOT NULL DEFAULT 0,
  unit_metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
  source_executions jsonb NOT NULL DEFAULT '[]'::jsonb,
  data_as_of timestamptz,
  sensitivity text NOT NULL DEFAULT 'internal',
  cache_key text NOT NULL DEFAULT '',
  expires_at timestamptz NOT NULL DEFAULT now() + interval '1 hour',
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS report_datasets_run ON bridge.report_datasets(run_id,created_at DESC);

CREATE TABLE IF NOT EXISTS bridge.report_exports (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  run_id uuid NOT NULL REFERENCES bridge.report_runs(id) ON DELETE CASCADE,
  requested_by text NOT NULL,
  binding uuid NOT NULL REFERENCES bridge.bindings(id),
  department text NOT NULL,
  policy_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
  file_type text NOT NULL DEFAULT 'CSV' CHECK(file_type IN ('CSV','XLSX','PDF')),
  file_status text NOT NULL DEFAULT 'READY' CHECK(file_status IN ('PENDING','READY','FAILED','EXPIRED')),
  file_ref text NOT NULL DEFAULT '',
  filename text NOT NULL DEFAULT '',
  content text NOT NULL DEFAULT '',
  row_count integer NOT NULL DEFAULT 0,
  error_code text NOT NULL DEFAULT '',
  expires_at timestamptz NOT NULL DEFAULT now() + interval '24 hours',
  created_at timestamptz NOT NULL DEFAULT now(),
  completed_at timestamptz
);
CREATE INDEX IF NOT EXISTS report_exports_owner ON bridge.report_exports(requested_by,department,created_at DESC);
CREATE INDEX IF NOT EXISTS report_exports_run ON bridge.report_exports(run_id,created_at DESC);

INSERT INTO bridge.definitions(code,version,spec,status,author,reviewer)
VALUES(
  'report.generate',1,
  '{"type":"report","name":"报表生成","risk":"R1","subject":"reportRunId","metrics":[],"period":false}'::jsonb,
  'PUBLISHED','system','system'
) ON CONFLICT(code,version) DO NOTHING;

GRANT SELECT,INSERT,UPDATE,DELETE ON
  bridge.report_templates,
  bridge.report_template_versions,
  bridge.report_template_grants,
  bridge.reports,
  bridge.report_schedules,
  bridge.report_runs,
  bridge.report_datasets,
  bridge.report_exports
TO mb_runtime;

COMMIT;
-- moonbridge:end version=47

-- moonbridge:migration version=48 name=048_report_notifications.sql sha256=b9f169bcefd3d9f04f6fe8b65a43b3a451efef4aed2f65f88dd2ecdfb5c66a4b lfsha256=21af061ad5249b86ec9f196e8935c222bc23004f10f88b66336442a655968b30
BEGIN;

CREATE TABLE IF NOT EXISTS bridge.report_notifications (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  schedule_id uuid REFERENCES bridge.report_schedules(id) ON DELETE CASCADE,
  run_id uuid NOT NULL REFERENCES bridge.report_runs(id) ON DELETE CASCADE,
  recipient text NOT NULL,
  binding uuid NOT NULL REFERENCES bridge.bindings(id),
  department text NOT NULL,
  kind text NOT NULL CHECK(kind IN ('SCHEDULE','ANOMALY')),
  title text NOT NULL,
  content text NOT NULL,
  payload jsonb NOT NULL DEFAULT '{}'::jsonb,
  status text NOT NULL DEFAULT 'UNREAD' CHECK(status IN ('UNREAD','READ')),
  created_at timestamptz NOT NULL DEFAULT now(),
  read_at timestamptz,
  UNIQUE(run_id,recipient,kind)
);
CREATE INDEX IF NOT EXISTS report_notifications_owner ON bridge.report_notifications(binding,department,status,created_at DESC);
CREATE INDEX IF NOT EXISTS report_notifications_schedule ON bridge.report_notifications(schedule_id,created_at DESC);

CREATE TABLE IF NOT EXISTS bridge.report_subscription_overrides (
  schedule_id uuid NOT NULL REFERENCES bridge.report_schedules(id) ON DELETE CASCADE,
  binding uuid NOT NULL REFERENCES bridge.bindings(id) ON DELETE CASCADE,
  enabled boolean NOT NULL,
  updated_by text NOT NULL,
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY(schedule_id,binding)
);
CREATE INDEX IF NOT EXISTS report_subscription_overrides_schedule ON bridge.report_subscription_overrides(schedule_id,enabled);

CREATE INDEX IF NOT EXISTS report_datasets_expiry ON bridge.report_datasets(expires_at);
CREATE INDEX IF NOT EXISTS report_exports_expiry ON bridge.report_exports(file_status,expires_at);

GRANT SELECT,INSERT,UPDATE,DELETE ON bridge.report_notifications,bridge.report_subscription_overrides TO mb_runtime;
COMMIT;
-- moonbridge:end version=48

-- moonbridge:migration version=49 name=049_report_schedule_states.sql sha256=bf0e98048c0e1fbcc72dca38d0cfeea138736425360ba94f9fca5f00f3854c0c lfsha256=bf0e98048c0e1fbcc72dca38d0cfeea138736425360ba94f9fca5f00f3854c0c
BEGIN;

-- Per-recipient anomaly baselines. Scheduled work runs under each recipient's
-- own binding and data scope, so its previous metric value must also be
-- isolated per binding instead of sharing one schedule-level value.
CREATE TABLE IF NOT EXISTS bridge.report_schedule_states (
  schedule_id uuid NOT NULL REFERENCES bridge.report_schedules(id) ON DELETE CASCADE,
  binding uuid NOT NULL REFERENCES bridge.bindings(id) ON DELETE CASCADE,
  recipient text NOT NULL DEFAULT '',
  department text NOT NULL DEFAULT '',
  last_state text NOT NULL DEFAULT '',
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY(schedule_id,binding)
);
CREATE INDEX IF NOT EXISTS report_schedule_states_schedule ON bridge.report_schedule_states(schedule_id,updated_at DESC);

ALTER TABLE bridge.report_schedules DROP COLUMN IF EXISTS last_state;

GRANT SELECT,INSERT,UPDATE,DELETE ON bridge.report_schedule_states TO mb_runtime;

COMMIT;
-- moonbridge:end version=49

-- moonbridge:migration version=50 name=050_report_schedule_template_snapshot.sql sha256=d449477cc907e56febba41fae545b499ee12f58d97d7ef63d9037a9b048f708a lfsha256=d449477cc907e56febba41fae545b499ee12f58d97d7ef63d9037a9b048f708a
BEGIN;

-- Snapshot the template version and name a schedule was saved against so the
-- scheduled run metadata always matches its stored spec snapshot even after
-- the template is updated. Existing rows keep 0/'' and the scheduler falls back
-- to the current active template metadata until the schedule is saved again.
ALTER TABLE bridge.report_schedules
  ADD COLUMN IF NOT EXISTS template_version integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS template_name text NOT NULL DEFAULT '';

-- Record the exact column keys written into each export so downloads can be
-- re-authorized against the current field permissions without re-parsing the
-- file. Existing exports keep '[]' and fall back to checking the source dataset.
ALTER TABLE bridge.report_exports
  ADD COLUMN IF NOT EXISTS column_keys jsonb NOT NULL DEFAULT '[]'::jsonb;

COMMIT;
-- moonbridge:end version=50

-- moonbridge:migration version=51 name=051_report_template_name_snapshot.sql sha256=92c6842a1cf640b417cff59ec0c76e474118fb6b61401079854998991d4bdf9d lfsha256=92c6842a1cf640b417cff59ec0c76e474118fb6b61401079854998991d4bdf9d
BEGIN;

-- Snapshot the template name a saved report was created against together with
-- its stored template_version and spec snapshot so refreshes never pair an old
-- spec/version with a newer template name. Existing rows keep '' and fall back
-- to the current ACTIVE template name until the saved report is saved again.
ALTER TABLE bridge.reports
  ADD COLUMN IF NOT EXISTS template_name text NOT NULL DEFAULT '';

COMMIT;
-- moonbridge:end version=51

-- moonbridge:migration version=52 name=052_report_template_delete_guard.sql sha256=7318abfbbe43533f83493082c22fea71c72c36e2727c6e07f091769832684387 lfsha256=7318abfbbe43533f83493082c22fea71c72c36e2727c6e07f091769832684387
BEGIN;

-- Saved reports and schedules must keep their template binding: deleting a
-- referenced template must fail closed instead of silently nulling the
-- binding and bypassing the ACTIVE/USE template gate.
ALTER TABLE bridge.reports
  DROP CONSTRAINT IF EXISTS reports_template_id_fkey;
ALTER TABLE bridge.reports
  ADD CONSTRAINT reports_template_id_fkey
  FOREIGN KEY (template_id) REFERENCES bridge.report_templates(id) ON DELETE RESTRICT;

ALTER TABLE bridge.report_schedules
  DROP CONSTRAINT IF EXISTS report_schedules_template_id_fkey;
ALTER TABLE bridge.report_schedules
  ADD CONSTRAINT report_schedules_template_id_fkey
  FOREIGN KEY (template_id) REFERENCES bridge.report_templates(id) ON DELETE RESTRICT;

COMMIT;
-- moonbridge:end version=52

-- moonbridge:migration version=53 name=053_delegation_tools.sql sha256=d038a5e0f8e6bc2b6dbcd42ff1fc6c7aff805e87dd3eb6732d8953f3fdbd64b4 lfsha256=0422302ab33138fc9052d04a8e67d61e1ac30ddeba12da40beb099c4d6776ce3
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
-- moonbridge:end version=53

-- moonbridge:migration version=54 name=054_tool_contract_revalidation.sql sha256=d9f780c889725247af5e1dc5c8408ed7c5400aa6064929b1b2022037b93773ef lfsha256=dbd60fb68fb14c3855de44c937e3db29c70a30ee0eece0084d5ed23bc2de379f
BEGIN;
ALTER TABLE bridge.dynamic_tools
 ADD COLUMN IF NOT EXISTS contract_hash text NOT NULL DEFAULT 'legacy-unverified',
 ADD COLUMN IF NOT EXISTS previous_status text NOT NULL DEFAULT '',
 ADD COLUMN IF NOT EXISTS version integer NOT NULL DEFAULT 1;
UPDATE bridge.dynamic_tools SET contract_hash='legacy-unverified' WHERE contract_hash='';
COMMIT;
-- moonbridge:end version=54

-- moonbridge:migration version=55 name=055_async_idempotency.sql sha256=32d17418606c982154149eb01c361cb187be505f99771b5137ee80a43a61e73e lfsha256=865d29d3eb0115dc72027ebe2a4bbd5bea5655bda83faf227b3d7b4b98f4d908
BEGIN;
-- Async model commands reserve, complete and release idempotency records.
GRANT UPDATE(response) ON bridge.requests TO mb_runtime;
GRANT DELETE ON bridge.requests TO mb_runtime;
COMMIT;
-- moonbridge:end version=55

-- moonbridge:migration version=56 name=056_report_run_template_snapshot.sql sha256=0fc7ac6fe01638040b49f5a2e577100aa12475421a0ab1584deaae70d8451191 lfsha256=45ca34ac7c9e64ae22507c59851e284e6636907b2aa86176a3f8ce11bb994871
BEGIN;

-- Historical report runs keep the template id they were generated from as an
-- immutable evidence snapshot. Dropping this foreign key prevents
-- ON DELETE SET NULL from clearing the reference when a template is deleted
-- while saved reports and schedules remain protected by ON DELETE RESTRICT
-- (migration 052). Execution-time template gates still fail closed when a
-- referenced template no longer exists.
ALTER TABLE bridge.report_runs
  DROP CONSTRAINT IF EXISTS report_runs_template_id_fkey;

COMMIT;
-- moonbridge:end version=56

-- moonbridge:migration version=57 name=057_report_run_lookup_indexes.sql sha256=7943d183f3b91b3607482178d3988da382ead0ea44bec75a1b66d4324386ff34 lfsha256=386e4be62da60d5da50c562a502fc6ffea37d508eca48e2b63d5ca09ea6b1998
BEGIN;

-- Template usage counts correlate report runs by template. Nullable runs are
-- excluded so ad-hoc execution history does not inflate this lookup index.
CREATE INDEX IF NOT EXISTS report_runs_template_usage
  ON bridge.report_runs(template_id) WHERE template_id IS NOT NULL;

-- Retention cleanup resolves expired datasets back to their owning runs.
CREATE INDEX IF NOT EXISTS report_runs_dataset_retention
  ON bridge.report_runs(dataset_id) WHERE dataset_id IS NOT NULL;

COMMIT;
-- moonbridge:end version=57

-- moonbridge:migration version=58 name=058_report_run_schedule_snapshot.sql sha256=532525bd1a747a5597c79b1afae72030c91e6b7ba0497fd4278b7ab64b71711e lfsha256=532525bd1a747a5597c79b1afae72030c91e6b7ba0497fd4278b7ab64b71711e
BEGIN;

-- Scheduled runs freeze the schedule definition that produced them so late
-- completion/failure side effects (notifications, anomaly rule evaluation and
-- recipient baselines) cannot be redirected by concurrent schedule edits.
ALTER TABLE bridge.report_runs
  ADD COLUMN IF NOT EXISTS schedule_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb;

-- A saved report referenced by a schedule is frozen provenance: deleting it
-- must fail closed (409 REPORT_IN_USE in the API) instead of nulling report_id
-- through ON DELETE SET NULL.
ALTER TABLE bridge.report_schedules
  DROP CONSTRAINT IF EXISTS report_schedules_report_id_fkey;
ALTER TABLE bridge.report_schedules
  ADD CONSTRAINT report_schedules_report_id_fkey
  FOREIGN KEY (report_id) REFERENCES bridge.reports(id) ON DELETE RESTRICT;

CREATE INDEX IF NOT EXISTS report_schedules_report
  ON bridge.report_schedules(report_id) WHERE report_id IS NOT NULL;

COMMIT;
-- moonbridge:end version=58

-- moonbridge:migration version=59 name=059_report_template_drafts.sql sha256=fc1b72001c15e80101ccc82910a1045864a7cd1e60422d60718262530eec7433 lfsha256=fc1b72001c15e80101ccc82910a1045864a7cd1e60422d60718262530eec7433
BEGIN;

CREATE TABLE IF NOT EXISTS bridge.report_template_drafts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  parent_draft_id uuid,
  requested_by text NOT NULL,
  binding uuid NOT NULL,
  department text NOT NULL,
  revision integer NOT NULL DEFAULT 1,
  status text NOT NULL DEFAULT 'PLANNING' CHECK(status IN ('PLANNING','RUNNING','READY','PARTIAL','NEEDS_INPUT','PERMISSION_DENIED','FAILED','CANCELLED','APPLIED')),
  source_prompt text NOT NULL,
  instruction text NOT NULL DEFAULT '',
  base_spec jsonb NOT NULL DEFAULT '{}'::jsonb,
  resolved_spec jsonb NOT NULL DEFAULT '{}'::jsonb,
  operations jsonb NOT NULL DEFAULT '[]'::jsonb,
  planner_mode text NOT NULL DEFAULT '',
  force_rules boolean NOT NULL DEFAULT false,
  preview_run_id uuid,
  template_id uuid,
  error_code text NOT NULL DEFAULT '',
  error_message text NOT NULL DEFAULT '',
  notice text NOT NULL DEFAULT '',
  job_id uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  completed_at timestamptz,
  expires_at timestamptz NOT NULL DEFAULT now() + interval '24 hours'
);

CREATE INDEX IF NOT EXISTS report_template_drafts_owner ON bridge.report_template_drafts(requested_by,department,created_at DESC);
CREATE INDEX IF NOT EXISTS report_template_drafts_status ON bridge.report_template_drafts(status,updated_at);
CREATE INDEX IF NOT EXISTS report_template_drafts_preview ON bridge.report_template_drafts(preview_run_id);

ALTER TABLE bridge.report_runs
  ADD COLUMN IF NOT EXISTS draft_id uuid,
  ADD COLUMN IF NOT EXISTS planner_mode text NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS failure_details jsonb NOT NULL DEFAULT '[]'::jsonb;
ALTER TABLE bridge.report_templates
  ADD COLUMN IF NOT EXISTS draft_id uuid;

CREATE INDEX IF NOT EXISTS report_runs_draft ON bridge.report_runs(draft_id,created_at DESC);
CREATE INDEX IF NOT EXISTS report_templates_draft ON bridge.report_templates(draft_id);

GRANT SELECT,INSERT,UPDATE,DELETE ON bridge.report_template_drafts TO mb_runtime;
COMMIT;
-- moonbridge:end version=59

-- moonbridge:bundle-end
