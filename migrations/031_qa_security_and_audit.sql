BEGIN;
ALTER TABLE bridge.audit_archive_runs ADD COLUMN IF NOT EXISTS pending_seq jsonb NOT NULL DEFAULT '[]'::jsonb;
UPDATE bridge.remote_source_configs
SET health_error='T100_METADATA_CONNECTION_FAILED',updated=now()
WHERE source_type='t100_metadata'
  AND coalesce(health_error,'')<>''
  AND (health_error ILIKE '%connect %' OR health_error ILIKE '%password%' OR health_error ILIKE '%ORA-%' OR health_error ILIKE '%SP2-%');
UPDATE bridge.rag_documents d
SET status='archived'
FROM bridge.knowledge_documents k
WHERE d.department=k.department AND d.source_ref=k.id AND NOT k.active AND d.status<>'archived';
COMMIT;
