BEGIN;
ALTER TABLE bridge.rag_documents
  ADD COLUMN IF NOT EXISTS revision integer NOT NULL DEFAULT 1,
  ADD COLUMN IF NOT EXISTS index_version uuid NOT NULL DEFAULT gen_random_uuid(),
  ADD COLUMN IF NOT EXISTS error text NOT NULL DEFAULT '';
CREATE TABLE IF NOT EXISTS bridge.rag_uploads (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 binding uuid NOT NULL REFERENCES bridge.bindings(id),
 department text NOT NULL,scope text NOT NULL,title text NOT NULL,file_name text NOT NULL,
 split_method text NOT NULL CHECK(split_method IN ('fixed','semantic','hybrid')),
 total_chunks integer NOT NULL CHECK(total_chunks BETWEEN 1 AND 256),
 total_bytes integer NOT NULL CHECK(total_bytes BETWEEN 1 AND 1048576),
 state text NOT NULL DEFAULT 'OPEN' CHECK(state IN ('OPEN','QUEUED','COMPLETED','FAILED','EXPIRED')),
 document_id uuid REFERENCES bridge.rag_documents(id),execution_id uuid REFERENCES bridge.resources(id),
 created timestamptz NOT NULL DEFAULT now(),expires timestamptz NOT NULL DEFAULT now()+interval '1 hour'
);
CREATE TABLE IF NOT EXISTS bridge.rag_upload_chunks (
 upload_id uuid NOT NULL REFERENCES bridge.rag_uploads(id) ON DELETE CASCADE,
 seq integer NOT NULL CHECK(seq>=0),content text NOT NULL,sha256 text NOT NULL,
 created timestamptz NOT NULL DEFAULT now(),PRIMARY KEY(upload_id,seq)
);
CREATE INDEX IF NOT EXISTS rag_upload_owner ON bridge.rag_uploads(binding,created DESC);
GRANT SELECT,INSERT,UPDATE,DELETE ON bridge.rag_uploads,bridge.rag_upload_chunks TO mb_runtime;
INSERT INTO bridge.definitions(code,version,spec,status,author,reviewer)
VALUES('knowledge.index',1,'{"type":"knowledge","name":"知识文档后台索引","risk":"R1","subject":"documentId","metrics":[],"period":false}'::jsonb,'PUBLISHED','system','system')
ON CONFLICT(code,version) DO NOTHING;
COMMIT;
