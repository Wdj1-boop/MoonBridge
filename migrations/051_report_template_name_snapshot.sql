BEGIN;

-- Snapshot the template name a saved report was created against together with
-- its stored template_version and spec snapshot so refreshes never pair an old
-- spec/version with a newer template name. Existing rows keep '' and fall back
-- to the current ACTIVE template name until the saved report is saved again.
ALTER TABLE bridge.reports
  ADD COLUMN IF NOT EXISTS template_name text NOT NULL DEFAULT '';

COMMIT;
