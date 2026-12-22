BEGIN;
UPDATE bridge.remote_scan_jobs SET service_key=substring(service_key from position(':' in service_key)+1) WHERE position(':' in service_key)>0;
UPDATE bridge.integration_imports SET service_key=substring(service_key from position(':' in service_key)+1) WHERE position(':' in service_key)>0;
WITH normalized AS (
  SELECT id,department,substring(service_key from position(':' in service_key)+1) AS new_key,
    row_number() OVER(PARTITION BY department,substring(service_key from position(':' in service_key)+1)
      ORDER BY (result_status='published') DESC,updated DESC,id DESC) rn
  FROM bridge.remote_service_results
)
DELETE FROM bridge.remote_service_results r USING normalized n WHERE r.id=n.id AND n.rn>1;
UPDATE bridge.remote_service_results SET service_key=substring(service_key from position(':' in service_key)+1) WHERE position(':' in service_key)>0;
COMMIT;
