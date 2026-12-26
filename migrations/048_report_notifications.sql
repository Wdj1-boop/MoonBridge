BEGIN;

CREATE TABLE IF NOT EXISTS bridge.report_notifications (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  schedule_id uuid REFERENCES bridge.report_schedules(id) ON DELETE CASCADE,
  run_id uuid NOT NULL REFERENCES bridge.report_runs(id) ON DELETE CASCADE,
  recipient text NOT NULL,
  binding uuid NOT NULL REFERENCES bridge.bindings(id),
  department text NOT NULL,
  kind text NOT NULL CHECK(kind IN ('SCHEDULE','ANOMALY')),
  title text NOT NULL,
  content text NOT NULL,
  payload jsonb NOT NULL DEFAULT '{}'::jsonb,
  status text NOT NULL DEFAULT 'UNREAD' CHECK(status IN ('UNREAD','READ')),
  created_at timestamptz NOT NULL DEFAULT now(),
  read_at timestamptz,
  UNIQUE(run_id,recipient,kind)
);
CREATE INDEX IF NOT EXISTS report_notifications_owner ON bridge.report_notifications(binding,department,status,created_at DESC);
CREATE INDEX IF NOT EXISTS report_notifications_schedule ON bridge.report_notifications(schedule_id,created_at DESC);

CREATE TABLE IF NOT EXISTS bridge.report_subscription_overrides (
  schedule_id uuid NOT NULL REFERENCES bridge.report_schedules(id) ON DELETE CASCADE,
  binding uuid NOT NULL REFERENCES bridge.bindings(id) ON DELETE CASCADE,
  enabled boolean NOT NULL,
  updated_by text NOT NULL,
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY(schedule_id,binding)
);
CREATE INDEX IF NOT EXISTS report_subscription_overrides_schedule ON bridge.report_subscription_overrides(schedule_id,enabled);

CREATE INDEX IF NOT EXISTS report_datasets_expiry ON bridge.report_datasets(expires_at);
CREATE INDEX IF NOT EXISTS report_exports_expiry ON bridge.report_exports(file_status,expires_at);

GRANT SELECT,INSERT,UPDATE,DELETE ON bridge.report_notifications,bridge.report_subscription_overrides TO mb_runtime;
COMMIT;
