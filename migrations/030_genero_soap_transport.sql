BEGIN;
UPDATE bridge.interface_catalog
SET response_mapping=response_mapping||jsonb_build_object('transport','genero-soap','endpointVerified',false),updated=now()
WHERE (path='/HrmService' OR path='/WorkflowServiceXml')
  AND coalesce(response_mapping->>'transport','')<>'genero-soap';
COMMIT;
