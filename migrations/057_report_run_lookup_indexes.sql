BEGIN;

-- Template usage counts correlate report runs by template. Nullable runs are
-- excluded so ad-hoc execution history does not inflate this lookup index.
CREATE INDEX IF NOT EXISTS report_runs_template_usage
  ON bridge.report_runs(template_id) WHERE template_id IS NOT NULL;

-- Retention cleanup resolves expired datasets back to their owning runs.
CREATE INDEX IF NOT EXISTS report_runs_dataset_retention
  ON bridge.report_runs(dataset_id) WHERE dataset_id IS NOT NULL;

COMMIT;
