BEGIN;
ALTER TABLE bridge.model_providers DROP CONSTRAINT IF EXISTS model_providers_provider_type_check;
ALTER TABLE bridge.model_providers DROP CONSTRAINT IF EXISTS model_providers_status_check;
COMMIT;
