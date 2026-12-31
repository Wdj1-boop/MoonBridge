BEGIN;

-- Preserve the actual HTTP verb for external service contracts. Write actions
-- still require MoonBridge preview/approval before any network mutation.
ALTER TABLE bridge.interface_catalog DROP CONSTRAINT IF EXISTS interface_catalog_method_check;
ALTER TABLE bridge.interface_catalog
  ADD CONSTRAINT interface_catalog_method_check
  CHECK (method IN ('GET','POST','PUT','DELETE'));

COMMIT;
