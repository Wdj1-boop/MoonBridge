BEGIN;
-- Imported applications may expand platform capability boundaries, never person grants by itself.
GRANT UPDATE(client_scopes,agent_scopes) ON bridge.bindings TO mb_runtime;
COMMIT;
