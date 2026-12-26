BEGIN;

-- Saved reports and schedules must keep their template binding: deleting a
-- referenced template must fail closed instead of silently nulling the
-- binding and bypassing the ACTIVE/USE template gate.
ALTER TABLE bridge.reports
  DROP CONSTRAINT IF EXISTS reports_template_id_fkey;
ALTER TABLE bridge.reports
  ADD CONSTRAINT reports_template_id_fkey
  FOREIGN KEY (template_id) REFERENCES bridge.report_templates(id) ON DELETE RESTRICT;

ALTER TABLE bridge.report_schedules
  DROP CONSTRAINT IF EXISTS report_schedules_template_id_fkey;
ALTER TABLE bridge.report_schedules
  ADD CONSTRAINT report_schedules_template_id_fkey
  FOREIGN KEY (template_id) REFERENCES bridge.report_templates(id) ON DELETE RESTRICT;

COMMIT;
