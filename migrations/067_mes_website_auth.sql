BEGIN;

ALTER TABLE bridge.service_catalog DROP CONSTRAINT IF EXISTS service_catalog_auth_type_check;
ALTER TABLE bridge.service_catalog
  ADD CONSTRAINT service_catalog_auth_type_check
  CHECK (auth_type IN ('none','bearer','oauth2-password','mes-website'));

COMMIT;
