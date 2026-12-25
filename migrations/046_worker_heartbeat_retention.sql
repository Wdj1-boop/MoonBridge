-- Worker heartbeat retention. A Worker writes its heartbeat every 5 seconds and
-- any row older than 15 seconds counts as stale. Rows of instances that exited,
-- crashed, or were scaled down used to stay forever, so the STALE_WORKERS alert
-- kept firing permanently after a restart and the metrics payload kept growing.
-- The Worker now prunes rows older than MB_WORKER_HEARTBEAT_TTL_SECONDS
-- (default 600 seconds), which needs DELETE for the runtime role and an index
-- on seen_at.
BEGIN;
CREATE INDEX IF NOT EXISTS worker_heartbeats_seen_at_idx
  ON bridge.worker_heartbeats (seen_at);
GRANT DELETE ON bridge.worker_heartbeats TO mb_runtime;
COMMIT;
