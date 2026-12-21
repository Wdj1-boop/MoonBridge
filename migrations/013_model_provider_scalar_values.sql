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
