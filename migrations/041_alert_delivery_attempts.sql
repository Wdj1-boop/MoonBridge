-- Track when the last webhook delivery attempt happened so operators can
-- inspect stuck or exhausted alert deliveries before requeueing them.
BEGIN;
ALTER TABLE bridge.alert_deliveries
  ADD COLUMN IF NOT EXISTS last_attempt_at timestamptz;
COMMIT;
