BEGIN;

-- Scheduled runs freeze the schedule definition that produced them so late
-- completion/failure side effects (notifications, anomaly rule evaluation and
-- recipient baselines) cannot be redirected by concurrent schedule edits.
ALTER TABLE bridge.report_runs
  ADD COLUMN IF NOT EXISTS schedule_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb;

-- A saved report referenced by a schedule is frozen provenance: deleting it
-- must fail closed (409 REPORT_IN_USE in the API) instead of nulling report_id
-- through ON DELETE SET NULL.
ALTER TABLE bridge.report_schedules
  DROP CONSTRAINT IF EXISTS report_schedules_report_id_fkey;
ALTER TABLE bridge.report_schedules
  ADD CONSTRAINT report_schedules_report_id_fkey
  FOREIGN KEY (report_id) REFERENCES bridge.reports(id) ON DELETE RESTRICT;

CREATE INDEX IF NOT EXISTS report_schedules_report
  ON bridge.report_schedules(report_id) WHERE report_id IS NOT NULL;

COMMIT;
