-- Bounded event history for the external alert webhook so operators can see a
-- 24 hour delivery trend (notified / failed / exhausted / resolved / requeued)
-- instead of only the current state of each alert episode. Only delivery
-- metadata is stored: no webhook URL, token or payload body.
BEGIN;
CREATE TABLE IF NOT EXISTS bridge.alert_delivery_history (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  code text NOT NULL,
  episode uuid NOT NULL,
  event text NOT NULL CHECK (event IN ('notified','failed','exhausted','resolved','requeued')),
  attempt integer NOT NULL DEFAULT 0 CHECK (attempt >= 0),
  error text,
  at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS alert_delivery_history_at_idx
  ON bridge.alert_delivery_history (at DESC);
CREATE INDEX IF NOT EXISTS alert_delivery_history_code_at_idx
  ON bridge.alert_delivery_history (code, at DESC);
GRANT SELECT,INSERT,DELETE ON bridge.alert_delivery_history TO mb_runtime;
COMMIT;
