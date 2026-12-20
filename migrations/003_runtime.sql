-- Apply as a DB administrator. Grant membership in mb_runtime to your login separately.
BEGIN;
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='mb_runtime') THEN
   CREATE ROLE mb_runtime NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE;
 END IF;
END $$;
REVOKE ALL ON SCHEMA bridge FROM PUBLIC;
GRANT USAGE ON SCHEMA bridge TO mb_runtime;
GRANT SELECT ON ALL TABLES IN SCHEMA bridge TO mb_runtime;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA bridge TO mb_runtime;
GRANT INSERT ON bridge.resources,bridge.approvals,bridge.requests,bridge.events,bridge.outbox,bridge.limits,bridge.definitions TO mb_runtime;
GRANT UPDATE ON bridge.resources,bridge.outbox,bridge.limits TO mb_runtime;
GRANT UPDATE(status,reviewer) ON bridge.definitions TO mb_runtime;
GRANT UPDATE(writes,revision) ON bridge.settings TO mb_runtime;
-- FOR SHARE requires an UPDATE privilege. The trigger rejects changes by the runtime role.
GRANT UPDATE(epoch) ON bridge.bindings TO mb_runtime;
CREATE OR REPLACE FUNCTION bridge.bump_binding() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 IF pg_has_role(current_user,'mb_runtime','MEMBER') AND
    NOT pg_has_role(current_user,(SELECT relowner FROM pg_class WHERE oid=TG_RELID),'USAGE')
 THEN RAISE EXCEPTION 'binding must be changed by identity administrator'; END IF;
 NEW.epoch := OLD.epoch+1;
 RETURN NEW;
END $$;
CREATE INDEX IF NOT EXISTS event_dispatch ON bridge.outbox(due) WHERE NOT dead AND delivered IS NULL;
CREATE INDEX IF NOT EXISTS read_resource_id ON bridge.resources((id::text));
CREATE INDEX IF NOT EXISTS reconcile_wait ON bridge.resources(updated) WHERE state IN ('UNKNOWN','MANUAL_REQUIRED');
COMMIT;
