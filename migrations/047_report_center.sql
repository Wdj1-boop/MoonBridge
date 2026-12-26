BEGIN;

-- Report center: a permission-bound consumption layer above authorized Agents.
-- Templates describe analysis; they never carry Agent or data permissions.
ALTER TABLE bridge.agent_registry
  ADD COLUMN IF NOT EXISTS report_capability jsonb NOT NULL DEFAULT '{"enabled":false}'::jsonb,
  ADD COLUMN IF NOT EXISTS version integer NOT NULL DEFAULT 1;

CREATE TABLE IF NOT EXISTS bridge.report_templates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  description text NOT NULL DEFAULT '',
  owner_type text NOT NULL CHECK(owner_type IN ('PERSONAL','DEPARTMENT','SYSTEM')),
  owner_id text NOT NULL DEFAULT '',
  department text NOT NULL DEFAULT '',
  spec jsonb NOT NULL DEFAULT '{}'::jsonb,
  status text NOT NULL CHECK(status IN ('DRAFT','PENDING_REVIEW','ACTIVE','DISABLED','ARCHIVED')),
  version integer NOT NULL DEFAULT 1,
  rev integer NOT NULL DEFAULT 1,
  created_by text NOT NULL,
  reviewed_by text NOT NULL DEFAULT '',
  review_note text NOT NULL DEFAULT '',
  source_template_id uuid,
  source_version integer NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS report_templates_scope ON bridge.report_templates(owner_type,department,status,updated_at DESC);
CREATE INDEX IF NOT EXISTS report_templates_owner ON bridge.report_templates(created_by,updated_at DESC);

CREATE TABLE IF NOT EXISTS bridge.report_template_versions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  template_id uuid NOT NULL REFERENCES bridge.report_templates(id) ON DELETE CASCADE,
  version integer NOT NULL,
  name text NOT NULL,
  description text NOT NULL DEFAULT '',
  spec jsonb NOT NULL,
  status text NOT NULL,
  change_note text NOT NULL DEFAULT '',
  created_by text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(template_id,version)
);

CREATE TABLE IF NOT EXISTS bridge.report_template_grants (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  template_id uuid NOT NULL REFERENCES bridge.report_templates(id) ON DELETE CASCADE,
  subject_type text NOT NULL CHECK(subject_type IN ('USER','ROLE','DEPARTMENT')),
  subject_id text NOT NULL,
  department text NOT NULL DEFAULT '',
  actions text[] NOT NULL DEFAULT '{}',
  granted_by text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(template_id,subject_type,subject_id,department)
);

CREATE TABLE IF NOT EXISTS bridge.reports (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  description text NOT NULL DEFAULT '',
  business_type text NOT NULL DEFAULT '',
  owner text NOT NULL,
  binding uuid NOT NULL REFERENCES bridge.bindings(id),
  department text NOT NULL,
  template_id uuid REFERENCES bridge.report_templates(id) ON DELETE SET NULL,
  template_version integer NOT NULL DEFAULT 0,
  spec jsonb NOT NULL,
  filters jsonb NOT NULL DEFAULT '{}'::jsonb,
  status text NOT NULL DEFAULT 'ACTIVE' CHECK(status IN ('ACTIVE','DISABLED','ARCHIVED')),
  rev integer NOT NULL DEFAULT 1,
  last_run_id uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS reports_owner ON bridge.reports(owner,department,status,updated_at DESC);

CREATE TABLE IF NOT EXISTS bridge.report_schedules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  kind text NOT NULL DEFAULT 'SCHEDULE' CHECK(kind IN ('SCHEDULE','ANOMALY')),
  template_id uuid REFERENCES bridge.report_templates(id) ON DELETE SET NULL,
  report_id uuid REFERENCES bridge.reports(id) ON DELETE SET NULL,
  spec jsonb NOT NULL DEFAULT '{}'::jsonb,
  owner text NOT NULL,
  department text NOT NULL,
  recipients jsonb NOT NULL DEFAULT '[]'::jsonb,
  cadence text NOT NULL DEFAULT 'DAILY' CHECK(cadence IN ('DAILY','WEEKLY','MONTHLY')),
  hour integer NOT NULL DEFAULT 8 CHECK(hour BETWEEN 0 AND 23),
  day_of_week integer NOT NULL DEFAULT 1 CHECK(day_of_week BETWEEN 0 AND 6),
  day_of_month integer NOT NULL DEFAULT 1 CHECK(day_of_month BETWEEN 1 AND 28),
  enabled boolean NOT NULL DEFAULT true,
  next_run_at timestamptz NOT NULL DEFAULT now(),
  last_run_at timestamptz,
  anomaly jsonb NOT NULL DEFAULT '{}'::jsonb,
  last_state text NOT NULL DEFAULT '',
  rev integer NOT NULL DEFAULT 1,
  created_by text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS report_schedules_due ON bridge.report_schedules(enabled,next_run_at);
CREATE INDEX IF NOT EXISTS report_schedules_department ON bridge.report_schedules(department,updated_at DESC);

CREATE TABLE IF NOT EXISTS bridge.report_runs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  template_id uuid REFERENCES bridge.report_templates(id) ON DELETE SET NULL,
  template_version integer NOT NULL DEFAULT 0,
  template_name text NOT NULL DEFAULT '',
  report_id uuid REFERENCES bridge.reports(id) ON DELETE SET NULL,
  schedule_id uuid REFERENCES bridge.report_schedules(id) ON DELETE SET NULL,
  trigger text NOT NULL DEFAULT 'USER',
  requested_by text NOT NULL,
  binding uuid NOT NULL REFERENCES bridge.bindings(id),
  department text NOT NULL,
  question text NOT NULL DEFAULT '',
  resolved_spec jsonb NOT NULL DEFAULT '{}'::jsonb,
  data_scope_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
  policy_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
  agent_execution_ids jsonb NOT NULL DEFAULT '[]'::jsonb,
  dataset_id uuid,
  state text NOT NULL CHECK(state IN ('DRAFT','VALIDATING','QUEUED','RUNNING','COMPLETED','NEEDS_INPUT','PARTIAL','PERMISSION_DENIED','FAILED','EXPIRED','CANCELLED')),
  error_code text NOT NULL DEFAULT '',
  error_message text NOT NULL DEFAULT '',
  message text NOT NULL DEFAULT '',
  cache_key text NOT NULL DEFAULT '',
  job_id uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  completed_at timestamptz,
  updated_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz
);
CREATE INDEX IF NOT EXISTS report_runs_owner ON bridge.report_runs(requested_by,department,created_at DESC);
CREATE INDEX IF NOT EXISTS report_runs_department ON bridge.report_runs(department,created_at DESC);
CREATE INDEX IF NOT EXISTS report_runs_state ON bridge.report_runs(state,updated_at DESC);

CREATE TABLE IF NOT EXISTS bridge.report_datasets (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  run_id uuid NOT NULL REFERENCES bridge.report_runs(id) ON DELETE CASCADE,
  schema jsonb NOT NULL DEFAULT '{}'::jsonb,
  rows jsonb NOT NULL DEFAULT '[]'::jsonb,
  total_rows integer NOT NULL DEFAULT 0,
  unit_metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
  source_executions jsonb NOT NULL DEFAULT '[]'::jsonb,
  data_as_of timestamptz,
  sensitivity text NOT NULL DEFAULT 'internal',
  cache_key text NOT NULL DEFAULT '',
  expires_at timestamptz NOT NULL DEFAULT now() + interval '1 hour',
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS report_datasets_run ON bridge.report_datasets(run_id,created_at DESC);

CREATE TABLE IF NOT EXISTS bridge.report_exports (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  run_id uuid NOT NULL REFERENCES bridge.report_runs(id) ON DELETE CASCADE,
  requested_by text NOT NULL,
  binding uuid NOT NULL REFERENCES bridge.bindings(id),
  department text NOT NULL,
  policy_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
  file_type text NOT NULL DEFAULT 'CSV' CHECK(file_type IN ('CSV','XLSX','PDF')),
  file_status text NOT NULL DEFAULT 'READY' CHECK(file_status IN ('PENDING','READY','FAILED','EXPIRED')),
  file_ref text NOT NULL DEFAULT '',
  filename text NOT NULL DEFAULT '',
  content text NOT NULL DEFAULT '',
  row_count integer NOT NULL DEFAULT 0,
  error_code text NOT NULL DEFAULT '',
  expires_at timestamptz NOT NULL DEFAULT now() + interval '24 hours',
  created_at timestamptz NOT NULL DEFAULT now(),
  completed_at timestamptz
);
CREATE INDEX IF NOT EXISTS report_exports_owner ON bridge.report_exports(requested_by,department,created_at DESC);
CREATE INDEX IF NOT EXISTS report_exports_run ON bridge.report_exports(run_id,created_at DESC);

INSERT INTO bridge.definitions(code,version,spec,status,author,reviewer)
VALUES(
  'report.generate',1,
  '{"type":"report","name":"报表生成","risk":"R1","subject":"reportRunId","metrics":[],"period":false}'::jsonb,
  'PUBLISHED','system','system'
) ON CONFLICT(code,version) DO NOTHING;

GRANT SELECT,INSERT,UPDATE,DELETE ON
  bridge.report_templates,
  bridge.report_template_versions,
  bridge.report_template_grants,
  bridge.reports,
  bridge.report_schedules,
  bridge.report_runs,
  bridge.report_datasets,
  bridge.report_exports
TO mb_runtime;

COMMIT;
