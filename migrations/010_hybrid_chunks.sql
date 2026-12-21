BEGIN;
ALTER TABLE bridge.rag_documents DROP CONSTRAINT IF EXISTS rag_documents_split_method_check;
ALTER TABLE bridge.rag_documents ADD CONSTRAINT rag_documents_split_method_check CHECK(split_method IN ('fixed','semantic','hybrid'));
COMMIT;
