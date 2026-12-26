BEGIN;
ALTER TABLE bridge.dynamic_tools
 ADD COLUMN IF NOT EXISTS contract_hash text NOT NULL DEFAULT 'legacy-unverified',
 ADD COLUMN IF NOT EXISTS previous_status text NOT NULL DEFAULT '',
 ADD COLUMN IF NOT EXISTS version integer NOT NULL DEFAULT 1;
UPDATE bridge.dynamic_tools SET contract_hash='legacy-unverified' WHERE contract_hash='';
COMMIT;
