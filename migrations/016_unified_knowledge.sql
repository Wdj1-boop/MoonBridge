BEGIN;
ALTER TABLE bridge.rag_documents ADD COLUMN IF NOT EXISTS source_ref text;
CREATE UNIQUE INDEX IF NOT EXISTS rag_legacy_source ON bridge.rag_documents(department,source_ref) WHERE source_ref IS NOT NULL;

INSERT INTO bridge.rag_documents(department,scope,title,file_name,split_method,embedding_model,source_ref)
SELECT k.department,k.scope,k.title,'legacy-knowledge.txt','semantic','legacy-lexical-v1',k.id
FROM bridge.knowledge_documents k
ON CONFLICT DO NOTHING;

INSERT INTO bridge.rag_chunks(document_id,seq,content,embedding)
SELECT d.id,0,k.content,'[]'::jsonb
FROM bridge.knowledge_documents k
JOIN bridge.rag_documents d ON d.department=k.department AND d.source_ref=k.id
ON CONFLICT(document_id,seq) DO NOTHING;
COMMIT;
