-- Shared outbound concurrency bulkhead slots across API/Worker instances.
-- Each admitted call owns a short lease row keyed by the outbound guard target
-- key and a unique slot token; expired leases from crashed instances are
-- reclaimed on admit and by the Worker cleanup loop.
BEGIN;
CREATE TABLE IF NOT EXISTS bridge.outbound_bulkhead_slots (
  guard_key text NOT NULL,
  slot_token text NOT NULL,
  lease_until_ms bigint NOT NULL,
  PRIMARY KEY (guard_key, slot_token)
);
CREATE INDEX IF NOT EXISTS outbound_bulkhead_slots_lease ON bridge.outbound_bulkhead_slots(lease_until_ms);
GRANT SELECT, INSERT, UPDATE, DELETE ON bridge.outbound_bulkhead_slots TO mb_runtime;
COMMIT;
