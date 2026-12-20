BEGIN;
CREATE TABLE IF NOT EXISTS bridge.steps (
 run_id uuid NOT NULL REFERENCES bridge.resources(id),
 metric text NOT NULL, snapshot text NOT NULL, fence bigint NOT NULL,
 result jsonb NOT NULL, created timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(run_id,metric,snapshot)
);
GRANT SELECT,INSERT ON bridge.steps TO mb_runtime;
CREATE TABLE IF NOT EXISTS bridge.notifications (
 resource uuid NOT NULL REFERENCES bridge.resources(id), level text NOT NULL,
 notified_at timestamptz NOT NULL DEFAULT now(), PRIMARY KEY(resource,level)
);
GRANT SELECT,INSERT ON bridge.notifications TO mb_runtime;
CREATE INDEX IF NOT EXISTS request_age ON bridge.requests(created);
CREATE INDEX IF NOT EXISTS events_by_date ON bridge.events(at);
COMMIT;
