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
