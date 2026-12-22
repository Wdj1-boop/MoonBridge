BEGIN;
ALTER TABLE bridge.remote_source_configs ADD COLUMN IF NOT EXISTS config_key text NOT NULL DEFAULT '';
ALTER TABLE bridge.remote_scan_jobs ADD COLUMN IF NOT EXISTS service_key text NOT NULL DEFAULT '';
ALTER TABLE bridge.integration_imports ADD COLUMN IF NOT EXISTS service_key text NOT NULL DEFAULT '';
UPDATE bridge.remote_source_configs
SET config_key=source_type||':'||lower(coalesce(nullif(repository,''),host))||':'||root_path||':'||repo_ref;
WITH ranked AS (
  SELECT id,department,config_key,row_number() OVER(PARTITION BY department,config_key ORDER BY updated DESC,created DESC,id DESC) rn
  FROM bridge.remote_source_configs
), winners AS (SELECT department,config_key,id AS winner_id FROM ranked WHERE rn=1)
UPDATE bridge.remote_scan_jobs j SET source_id=w.winner_id
FROM ranked r JOIN winners w ON w.department=r.department AND w.config_key=r.config_key
WHERE j.source_id=r.id AND r.rn>1;
WITH ranked AS (
  SELECT id,department,config_key,row_number() OVER(PARTITION BY department,config_key ORDER BY updated DESC,created DESC,id DESC) rn
  FROM bridge.remote_source_configs
) DELETE FROM bridge.remote_source_configs s USING ranked r WHERE s.id=r.id AND r.rn>1;
CREATE UNIQUE INDEX IF NOT EXISTS remote_sources_config_unique ON bridge.remote_source_configs(department,config_key);
UPDATE bridge.remote_scan_jobs j
SET service_key=s.source_type||':'||lower(coalesce(nullif(s.repository,''),s.host))||':'||s.root_path||':default'
FROM bridge.remote_source_configs s WHERE s.id=j.source_id AND j.service_key='';
UPDATE bridge.integration_imports i SET service_key=j.service_key
FROM bridge.remote_scan_jobs j WHERE i.source_job_id=j.id AND i.service_key='';
CREATE TABLE IF NOT EXISTS bridge.remote_service_results (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 department text NOT NULL,
 service_key text NOT NULL,
 service_name text NOT NULL,
 source_id uuid REFERENCES bridge.remote_source_configs(id),
 latest_job_id uuid REFERENCES bridge.remote_scan_jobs(id),
 current_import_id uuid REFERENCES bridge.integration_imports(id),
 published_import_id uuid REFERENCES bridge.integration_imports(id),
 result_status text NOT NULL CHECK(result_status IN ('empty','review','published','updated','disabled')),
 latest_version text NOT NULL DEFAULT '',
 created timestamptz NOT NULL DEFAULT now(),
 updated timestamptz NOT NULL DEFAULT now(),
 UNIQUE(department,service_key)
);
CREATE INDEX IF NOT EXISTS remote_results_updated ON bridge.remote_service_results(department,result_status,updated DESC);
WITH ranked AS (
  SELECT i.*,row_number() OVER(PARTITION BY i.department,i.service_key ORDER BY i.created DESC,i.id DESC) rn
  FROM bridge.integration_imports i WHERE i.source_type='ssh_scan' AND i.service_key<>''
), latest AS (SELECT * FROM ranked WHERE rn=1), published AS (
  SELECT DISTINCT ON(department,service_key) id,department,service_key FROM bridge.integration_imports
  WHERE source_type='ssh_scan' AND service_key<>'' AND status='applied'
  ORDER BY department,service_key,created DESC,id DESC
)
INSERT INTO bridge.remote_service_results(department,service_key,service_name,source_id,latest_job_id,current_import_id,published_import_id,result_status,latest_version)
SELECT l.department,l.service_key,l.draft->'service'->>'name',j.source_id,j.id,l.id,p.id,
  CASE WHEN p.id IS NOT NULL AND p.id<>l.id THEN 'updated' WHEN p.id IS NOT NULL THEN 'published' ELSE 'review' END,
  l.source_revision
FROM latest l JOIN bridge.remote_scan_jobs j ON j.draft_import_id=l.id
LEFT JOIN published p ON p.department=l.department AND p.service_key=l.service_key
ON CONFLICT(department,service_key) DO NOTHING;
CREATE INDEX IF NOT EXISTS integration_imports_service ON bridge.integration_imports(department,service_key,created DESC);
CREATE INDEX IF NOT EXISTS remote_jobs_service ON bridge.remote_scan_jobs(department,service_key,created DESC);
GRANT SELECT,INSERT,UPDATE,DELETE ON bridge.remote_service_results TO mb_runtime;
COMMIT;
