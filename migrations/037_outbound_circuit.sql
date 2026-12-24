-- Shared outbound circuit-breaker state and half-open probe leases across
-- API/Worker instances. Rows are keyed by the outbound guard target key and
-- stale rows are cleaned by the Worker after 24 hours without state changes.
BEGIN;
CREATE TABLE IF NOT EXISTS bridge.outbound_circuits (
  guard_key text PRIMARY KEY,
  state text NOT NULL DEFAULT 'closed' CHECK (state IN ('closed','open','probing')),
  failures integer NOT NULL DEFAULT 0 CHECK (failures >= 0),
  open_until_ms bigint NOT NULL DEFAULT 0,
  probe_until_ms bigint NOT NULL DEFAULT 0,
  updated_at_ms bigint NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS outbound_circuits_updated ON bridge.outbound_circuits(updated_at_ms);
GRANT SELECT, INSERT, UPDATE, DELETE ON bridge.outbound_circuits TO mb_runtime;
COMMIT;
