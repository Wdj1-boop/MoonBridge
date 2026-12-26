BEGIN;

-- Per-recipient anomaly baselines. Scheduled work runs under each recipient's
-- own binding and data scope, so its previous metric value must also be
-- isolated per binding instead of sharing one schedule-level value.
CREATE TABLE IF NOT EXISTS bridge.report_schedule_states (
  schedule_id uuid NOT NULL REFERENCES bridge.report_schedules(id) ON DELETE CASCADE,
  binding uuid NOT NULL REFERENCES bridge.bindings(id) ON DELETE CASCADE,
  recipient text NOT NULL DEFAULT '',
  department text NOT NULL DEFAULT '',
  last_state text NOT NULL DEFAULT '',
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY(schedule_id,binding)
);
CREATE INDEX IF NOT EXISTS report_schedule_states_schedule ON bridge.report_schedule_states(schedule_id,updated_at DESC);

ALTER TABLE bridge.report_schedules DROP COLUMN IF EXISTS last_state;

GRANT SELECT,INSERT,UPDATE,DELETE ON bridge.report_schedule_states TO mb_runtime;

COMMIT;
