BEGIN;
ALTER TABLE bridge.remote_source_configs DROP CONSTRAINT IF EXISTS remote_source_configs_source_type_check;
ALTER TABLE bridge.remote_source_configs ADD CONSTRAINT remote_source_configs_source_type_check
 CHECK(source_type IN ('local','git_ssh','sftp','t100_adapter','t100_metadata','t100_webservice')) NOT VALID;
COMMIT;
