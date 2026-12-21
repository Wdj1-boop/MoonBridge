BEGIN;
-- Keep historical values for audit, but never execute protocols without a verified adapter.
UPDATE bridge.model_providers
SET status='disabled',health_status='unsupported',
    health_error='该供应商协议尚未通过执行验收',updated=now()
WHERE provider_type NOT IN ('openai-compatible','ollama');
COMMIT;
