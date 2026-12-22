BEGIN;
-- One login credential may identify the same person in several explicitly
-- authorized departments. The selected department is still verified on every request.
ALTER TABLE bridge.bindings DROP CONSTRAINT IF EXISTS bindings_token_hash_key;
CREATE INDEX IF NOT EXISTS bindings_token_hash_lookup
  ON bridge.bindings(token_hash) WHERE active;
COMMIT;
