-- Tamper-evident hash chain for native bridge.events audit rows.
-- Events stay append-only in bridge.events. The Worker periodically seals
-- committed events into an ordered SHA-256 chain stored in
-- bridge.audit_chain_entries so later row edits or deletions can be detected
-- online. Like any local chain this does not prevent an administrator from
-- rewriting both the data and the chain; pair it with the offline archive
-- verification and write-once/offsite storage.
BEGIN;
CREATE TABLE IF NOT EXISTS bridge.audit_chain_state (
  id boolean PRIMARY KEY DEFAULT true CHECK (id),
  entries bigint NOT NULL DEFAULT 0 CHECK (entries >= 0),
  last_hash text NOT NULL DEFAULT ''
);
INSERT INTO bridge.audit_chain_state(id) VALUES (true) ON CONFLICT (id) DO NOTHING;
CREATE TABLE IF NOT EXISTS bridge.audit_chain_entries (
  chain_seq bigint PRIMARY KEY CHECK (chain_seq > 0),
  event_seq bigint NOT NULL UNIQUE,
  event_eid uuid NOT NULL UNIQUE REFERENCES bridge.events(eid),
  prev_hash text NOT NULL,
  entry_hash text NOT NULL CHECK (length(entry_hash) = 64),
  sealed_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX IF NOT EXISTS audit_chain_entries_event_seq
  ON bridge.audit_chain_entries(event_seq);
GRANT SELECT, INSERT, UPDATE, DELETE ON bridge.audit_chain_state, bridge.audit_chain_entries TO mb_runtime;
COMMIT;
