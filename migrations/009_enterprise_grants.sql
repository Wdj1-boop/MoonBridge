BEGIN;
GRANT UPDATE(person_scopes,denied) ON bridge.bindings TO mb_runtime;
CREATE OR REPLACE FUNCTION bridge.bump_binding() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 IF pg_has_role(current_user,'mb_runtime','MEMBER') AND
    NOT pg_has_role(current_user,(SELECT relowner FROM pg_class WHERE oid=TG_RELID),'USAGE') AND
    (NEW.id IS DISTINCT FROM OLD.id OR NEW.subject IS DISTINCT FROM OLD.subject OR
     NEW.department IS DISTINCT FROM OLD.department OR NEW.client IS DISTINCT FROM OLD.client OR
     NEW.agent IS DISTINCT FROM OLD.agent OR NEW.token_hash IS DISTINCT FROM OLD.token_hash OR
     NEW.client_scopes IS DISTINCT FROM OLD.client_scopes OR NEW.agent_scopes IS DISTINCT FROM OLD.agent_scopes OR
     NEW.valid_until IS DISTINCT FROM OLD.valid_until OR NEW.active IS DISTINCT FROM OLD.active)
 THEN RAISE EXCEPTION 'binding must be changed by identity administrator'; END IF;
 NEW.epoch := OLD.epoch+1;
 RETURN NEW;
END $$;
COMMIT;
