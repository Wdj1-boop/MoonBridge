BEGIN;
ALTER TABLE bridge.model_providers DROP CONSTRAINT IF EXISTS model_providers_provider_type_check;
ALTER TABLE bridge.model_providers ADD CONSTRAINT model_providers_provider_type_check CHECK(provider_type IN ('openai-compatible','ollama','deepseek','qwen','doubao','azure-openai','custom')) NOT VALID;
COMMIT;
