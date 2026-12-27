BEGIN;

-- Historical report runs keep the template id they were generated from as an
-- immutable evidence snapshot. Dropping this foreign key prevents
-- ON DELETE SET NULL from clearing the reference when a template is deleted
-- while saved reports and schedules remain protected by ON DELETE RESTRICT
-- (migration 052). Execution-time template gates still fail closed when a
-- referenced template no longer exists.
ALTER TABLE bridge.report_runs
  DROP CONSTRAINT IF EXISTS report_runs_template_id_fkey;

COMMIT;
