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
