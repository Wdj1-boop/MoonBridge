-- Shared per-minute outbound rate-limit windows across API/Worker instances.
-- Keys are outbound guard target keys; counts are capped by the caller so
-- rejected calls cannot grow a window row unboundedly.
BEGIN;
CREATE TABLE IF NOT EXISTS bridge.outbound_rate_windows (
  guard_key text NOT NULL,
  window_start_ms bigint NOT NULL,
  calls integer NOT NULL DEFAULT 0 CHECK (calls >= 0),
  PRIMARY KEY (guard_key, window_start_ms)
);
CREATE INDEX IF NOT EXISTS outbound_rate_windows_start ON bridge.outbound_rate_windows(window_start_ms);
GRANT SELECT, INSERT, UPDATE, DELETE ON bridge.outbound_rate_windows TO mb_runtime;
COMMIT;
