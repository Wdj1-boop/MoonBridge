BEGIN;

-- OAuth2 password-grant credentials remain encrypted in credential_encrypted.
-- This migration only widens the authentication-type allowlist.
ALTER TABLE bridge.service_catalog DROP CONSTRAINT IF EXISTS service_catalog_auth_type_check;
ALTER TABLE bridge.service_catalog
  ADD CONSTRAINT service_catalog_auth_type_check
  CHECK (auth_type IN ('none','bearer','oauth2-password'));

COMMIT;
