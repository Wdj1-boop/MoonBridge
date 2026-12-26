BEGIN;

-- Snapshot the template version and name a schedule was saved against so the
-- scheduled run metadata always matches its stored spec snapshot even after
-- the template is updated. Existing rows keep 0/'' and the scheduler falls back
-- to the current active template metadata until the schedule is saved again.
ALTER TABLE bridge.report_schedules
  ADD COLUMN IF NOT EXISTS template_version integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS template_name text NOT NULL DEFAULT '';

-- Record the exact column keys written into each export so downloads can be
-- re-authorized against the current field permissions without re-parsing the
-- file. Existing exports keep '[]' and fall back to checking the source dataset.
ALTER TABLE bridge.report_exports
  ADD COLUMN IF NOT EXISTS column_keys jsonb NOT NULL DEFAULT '[]'::jsonb;

COMMIT;
