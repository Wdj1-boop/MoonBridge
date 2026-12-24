-- Durable state for the external alert webhook so each firing episode is
-- delivered once, retries use bounded backoff and all workers share dedup.
BEGIN;
CREATE TABLE IF NOT EXISTS bridge.alert_deliveries (
  code text PRIMARY KEY,
  episode uuid NOT NULL DEFAULT gen_random_uuid(),
  severity text NOT NULL,
  active boolean NOT NULL DEFAULT true,
  payload jsonb NOT NULL DEFAULT '{}',
  first_seen timestamptz NOT NULL DEFAULT now(),
  last_seen timestamptz NOT NULL DEFAULT now(),
  attempts integer NOT NULL DEFAULT 0,
  due timestamptz NOT NULL DEFAULT now(),
  lease timestamptz,
  notified_at timestamptz,
  last_error text
);
GRANT SELECT,INSERT,UPDATE ON bridge.alert_deliveries TO mb_runtime;
COMMIT;
