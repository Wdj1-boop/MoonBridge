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
