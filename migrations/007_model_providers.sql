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
