BEGIN;
-- Async model commands reserve, complete and release idempotency records.
GRANT UPDATE(response) ON bridge.requests TO mb_runtime;
GRANT DELETE ON bridge.requests TO mb_runtime;
COMMIT;
