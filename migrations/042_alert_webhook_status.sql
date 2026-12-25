-- Persist the worker-side alert webhook configuration status (never the URL
-- or token) so the API metrics endpoint reports it accurately even when the
-- API and Worker run with separate environments.
BEGIN;
ALTER TABLE bridge.settings
  ADD COLUMN IF NOT EXISTS alert_webhook jsonb NOT NULL DEFAULT '{}'::jsonb;
GRANT UPDATE(alert_webhook) ON bridge.settings TO mb_runtime;
COMMIT;
