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
