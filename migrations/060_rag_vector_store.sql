BEGIN;

ALTER TABLE bridge.rag_uploads
  ADD COLUMN IF NOT EXISTS embedding_config_id text NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS vector_store_id text NOT NULL DEFAULT 'postgres';

ALTER TABLE bridge.rag_documents
  ADD COLUMN IF NOT EXISTS embedding_config_id text NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS vector_store_id text NOT NULL DEFAULT 'postgres',
  ADD COLUMN IF NOT EXISTS vector_status text NOT NULL DEFAULT 'postgres',
  ADD COLUMN IF NOT EXISTS vector_error text NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS vector_info jsonb NOT NULL DEFAULT '{}'::jsonb;

CREATE INDEX IF NOT EXISTS rag_documents_cleanup_pending
  ON bridge.rag_documents(vector_status) WHERE vector_status = 'cleanup_pending';

COMMIT;
