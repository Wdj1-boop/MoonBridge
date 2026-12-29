BEGIN;

-- Keep OIDC subject identifiers case-sensitive and compatible with common IdP
-- formats (UUID, auth0|..., email-like preferred_username when explicitly used).
ALTER TABLE bridge.personnel
  DROP CONSTRAINT IF EXISTS personnel_subject_check;
ALTER TABLE bridge.personnel
  ADD CONSTRAINT personnel_subject_check
  CHECK (subject = btrim(subject) AND length(subject) BETWEEN 2 AND 128 AND position(' ' in subject)=0);

-- Preserve the IdP spelling for authorization while preventing ambiguous
-- case-insensitive local login aliases.
CREATE UNIQUE INDEX IF NOT EXISTS personnel_subject_lower_unique
  ON bridge.personnel(lower(subject));

-- The enrollment profile and the currently assigned role are different sources
-- of authority. Keeping the original profile separately lets role upgrades,
-- downgrades and role edits recompute every scope array without losing the
-- enrollment baseline or accidentally retaining a previous role.
ALTER TABLE bridge.bindings
  ADD COLUMN IF NOT EXISTS base_scopes text[] NOT NULL DEFAULT '{}';
ALTER TABLE bridge.bindings
  ADD COLUMN IF NOT EXISTS base_scopes_initialized boolean NOT NULL DEFAULT false;

UPDATE bridge.bindings b
SET base_scopes = CASE
  WHEN b.client='console' AND b.agent=''
    AND EXISTS(
      SELECT 1 FROM bridge.personnel p
      WHERE p.subject=b.subject AND p.token_encrypted is not null
    )
  THEN '{}'::text[]
  ELSE b.client_scopes
END,
base_scopes_initialized = true;

-- Enrollment metadata may be initialized without changing the currently
-- effective authority. Do not invalidate sessions/plans for that metadata-only
-- write; every identity or effective-authorization change still bumps epoch.
CREATE OR REPLACE FUNCTION bridge.bump_binding() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF pg_has_role(current_user,'mb_runtime','MEMBER') AND
    NOT pg_has_role(current_user,(SELECT relowner FROM pg_class WHERE oid=TG_RELID),'USAGE') AND
    (NEW.id IS DISTINCT FROM OLD.id OR NEW.subject IS DISTINCT FROM OLD.subject OR
     NEW.department IS DISTINCT FROM OLD.department OR NEW.client IS DISTINCT FROM OLD.client OR
     NEW.agent IS DISTINCT FROM OLD.agent OR NEW.token_hash IS DISTINCT FROM OLD.token_hash OR
     NEW.base_scopes IS DISTINCT FROM OLD.base_scopes OR NEW.base_scopes_initialized IS DISTINCT FROM OLD.base_scopes_initialized OR
     NEW.client_scopes IS DISTINCT FROM OLD.client_scopes OR NEW.agent_scopes IS DISTINCT FROM OLD.agent_scopes OR
     NEW.valid_until IS DISTINCT FROM OLD.valid_until OR NEW.active IS DISTINCT FROM OLD.active)
  THEN RAISE EXCEPTION 'binding must be changed by identity administrator'; END IF;
  IF NEW.id IS DISTINCT FROM OLD.id OR NEW.subject IS DISTINCT FROM OLD.subject OR
    NEW.department IS DISTINCT FROM OLD.department OR NEW.client IS DISTINCT FROM OLD.client OR
    NEW.agent IS DISTINCT FROM OLD.agent OR NEW.token_hash IS DISTINCT FROM OLD.token_hash OR
    NEW.person_scopes IS DISTINCT FROM OLD.person_scopes OR
    NEW.client_scopes IS DISTINCT FROM OLD.client_scopes OR NEW.agent_scopes IS DISTINCT FROM OLD.agent_scopes OR
    NEW.denied IS DISTINCT FROM OLD.denied OR NEW.valid_until IS DISTINCT FROM OLD.valid_until OR
    NEW.active IS DISTINCT FROM OLD.active
  THEN NEW.epoch := OLD.epoch+1;
  ELSE NEW.epoch := OLD.epoch;
  END IF;
  RETURN NEW;
END $$;

-- Controlled least-privilege console binding provisioning for personnel accounts.
-- Runtime roles keep NO direct INSERT/UPDATE(token_hash,active) privilege on bridge.bindings.
CREATE OR REPLACE FUNCTION bridge.personnel_upsert_console_binding(subject_input text, department_input text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=bridge,pg_catalog AS $$
DECLARE
  person bridge.personnel%ROWTYPE;
  computed_scopes text[] := '{}';
  computed_denied text[] := '{}';
  root_disabled boolean := false;
  result_id uuid;
BEGIN
  IF NOT pg_has_role(session_user,'mb_runtime','MEMBER') THEN
    RAISE EXCEPTION 'personnel binding provisioning denied';
  END IF;
  SELECT * INTO person FROM bridge.personnel WHERE subject=subject_input;
  IF NOT FOUND OR person.token_hash IS NULL THEN
    RAISE EXCEPTION 'personnel account or token missing';
  END IF;
  IF NOT EXISTS(SELECT 1 FROM bridge.org_assignments oa WHERE oa.subject=subject_input AND oa.department=department_input) THEN
    RAISE EXCEPTION 'personnel department assignment missing';
  END IF;

  WITH RECURSIVE chain AS (
    SELECT r.id, r.parent_id, r.status, r.scopes, r.denied, 1 AS depth, ARRAY[r.id]::text[] AS path
    FROM bridge.org_assignments oa
    JOIN bridge.org_roles r ON r.id=oa.role_id
    WHERE oa.subject=subject_input AND oa.department=department_input
    UNION ALL
    SELECT p.id, p.parent_id, p.status, p.scopes, p.denied, c.depth+1, c.path || p.id
    FROM chain c
    JOIN bridge.org_roles p ON p.id=c.parent_id
    WHERE c.depth < 12 AND NOT (p.id = ANY(c.path))
  )
  SELECT
    coalesce((SELECT array_agg(DISTINCT sc) FROM chain c CROSS JOIN LATERAL unnest(CASE WHEN c.status='active' THEN c.scopes ELSE '{}'::text[] END) AS sc), '{}'),
    coalesce((SELECT array_agg(DISTINCT dn) FROM chain c CROSS JOIN LATERAL unnest(CASE WHEN c.status='active' THEN c.denied ELSE '{}'::text[] END) AS dn), '{}'),
    coalesce((SELECT bool_or(ch.depth=1 AND ch.status<>'active') FROM chain ch), false)
  INTO computed_scopes, computed_denied, root_disabled;

  IF root_disabled THEN computed_scopes := '{}'; END IF;

  INSERT INTO bridge.bindings(subject,department,client,agent,base_scopes,base_scopes_initialized,token_hash,person_scopes,client_scopes,agent_scopes,denied,active,valid_until)
  VALUES(subject_input,department_input,'console','','{}',true,person.token_hash,computed_scopes,computed_scopes,computed_scopes,computed_denied,(person.status='active'),'infinity')
  ON CONFLICT(subject,department,client,agent) DO UPDATE
    SET base_scopes='{}',base_scopes_initialized=true,
        token_hash=excluded.token_hash,
        person_scopes=excluded.person_scopes,
        client_scopes=excluded.client_scopes,
        agent_scopes=excluded.agent_scopes,
        denied=excluded.denied,
        active=excluded.active,
        valid_until='infinity'
  RETURNING id INTO result_id;
  RETURN result_id;
END $$;
REVOKE ALL ON FUNCTION bridge.personnel_upsert_console_binding(text,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION bridge.personnel_upsert_console_binding(text,text) TO mb_runtime;

-- State convergence is non-escalating: only deactivates bindings. A binding in
-- the primary department is revoked too when its last assignment is removed.
CREATE OR REPLACE FUNCTION bridge.personnel_sync_console_state(subject_input text)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path=bridge,pg_catalog AS $$
DECLARE
  person bridge.personnel%ROWTYPE;
  affected integer := 0;
BEGIN
  IF NOT pg_has_role(session_user,'mb_runtime','MEMBER') THEN
    RAISE EXCEPTION 'personnel state sync denied';
  END IF;
  SELECT * INTO person FROM bridge.personnel WHERE subject=subject_input;
  IF NOT FOUND THEN RETURN 0; END IF;
  IF person.status='disabled' THEN
    UPDATE bridge.bindings SET active=false WHERE subject=subject_input AND client='console' AND agent='' AND active;
    GET DIAGNOSTICS affected = ROW_COUNT;
    RETURN affected;
  END IF;
  UPDATE bridge.bindings b SET active=false
  WHERE b.subject=subject_input AND b.client='console' AND b.agent='' AND b.active
    AND NOT EXISTS(
      SELECT 1 FROM bridge.org_assignments oa
      WHERE oa.subject=b.subject AND oa.department=b.department
    );
  GET DIAGNOSTICS affected = ROW_COUNT;
  RETURN affected;
END $$;
REVOKE ALL ON FUNCTION bridge.personnel_sync_console_state(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION bridge.personnel_sync_console_state(text) TO mb_runtime;


-- Recompute all three console scope arrays from the enrollment baseline and
-- the CURRENT org_assignments role closure. No caller-provided scope list is
-- accepted, so the runtime role cannot grant itself arbitrary permissions.
CREATE OR REPLACE FUNCTION bridge.apply_console_role_binding(subject_input text, department_input text)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path=bridge,pg_catalog AS $$
DECLARE
  computed_scopes text[] := '{}';
  computed_denied text[] := '{}';
  root_disabled boolean := false;
  affected integer := 0;
BEGIN
  IF NOT pg_has_role(session_user,'mb_runtime','MEMBER') THEN
    RAISE EXCEPTION 'console role binding update denied';
  END IF;
  IF NOT EXISTS(SELECT 1 FROM bridge.org_assignments oa WHERE oa.subject=subject_input AND oa.department=department_input) THEN
    RAISE EXCEPTION 'console department assignment missing';
  END IF;

  WITH RECURSIVE chain AS (
    SELECT r.id, r.parent_id, r.status, r.scopes, r.denied, 1 AS depth, ARRAY[r.id]::text[] AS path
    FROM bridge.org_assignments oa
    JOIN bridge.org_roles r ON r.id=oa.role_id
    WHERE oa.subject=subject_input AND oa.department=department_input
    UNION ALL
    SELECT p.id, p.parent_id, p.status, p.scopes, p.denied, c.depth+1, c.path || p.id
    FROM chain c
    JOIN bridge.org_roles p ON p.id=c.parent_id
    WHERE c.depth < 12 AND NOT (p.id = ANY(c.path))
  )
  SELECT
    coalesce((SELECT array_agg(DISTINCT sc) FROM chain c CROSS JOIN LATERAL unnest(CASE WHEN c.status='active' THEN c.scopes ELSE '{}'::text[] END) AS sc), '{}'),
    coalesce((SELECT array_agg(DISTINCT dn) FROM chain c CROSS JOIN LATERAL unnest(CASE WHEN c.status='active' THEN c.denied ELSE '{}'::text[] END) AS dn), '{}'),
    coalesce((SELECT bool_or(ch.depth=1 AND ch.status<>'active') FROM chain ch), false)
  INTO computed_scopes, computed_denied, root_disabled;
  IF root_disabled THEN computed_scopes := '{}'; END IF;

  WITH seeded AS (
    SELECT b.id,b.client_scopes,b.base_scopes,b.base_scopes_initialized,
      CASE
        WHEN NOT b.base_scopes_initialized
          AND NOT EXISTS(
            SELECT 1 FROM bridge.personnel p
            WHERE p.subject=b.subject AND p.token_encrypted is not null
          )
        THEN b.client_scopes
        ELSE b.base_scopes
      END AS enrolled_scopes
    FROM bridge.bindings b
    WHERE b.subject=subject_input AND b.department=department_input
      AND b.client='console' AND b.agent=''
  ), target AS (
    SELECT id,enrolled_scopes,
      array(
        SELECT DISTINCT scope FROM (
          SELECT scope FROM unnest(enrolled_scopes) AS scope
          UNION SELECT scope FROM unnest(computed_scopes) AS scope
        ) x
      ) AS scopes
    FROM seeded
  )
  UPDATE bridge.bindings b
  SET base_scopes=t.enrolled_scopes,base_scopes_initialized=true,
      person_scopes=t.scopes,
      client_scopes=t.scopes,
      agent_scopes=t.scopes,
      denied=computed_denied
  FROM target t
  WHERE b.id=t.id
    AND (
      NOT b.base_scopes_initialized OR
      b.base_scopes IS DISTINCT FROM t.enrolled_scopes OR NOT (
        b.person_scopes @> t.scopes AND t.scopes @> b.person_scopes AND
        b.client_scopes @> t.scopes AND t.scopes @> b.client_scopes AND
        b.agent_scopes @> t.scopes AND t.scopes @> b.agent_scopes AND
        coalesce(b.denied,'{}'::text[]) @> computed_denied AND
        computed_denied @> coalesce(b.denied,'{}'::text[])
      )
    );
  GET DIAGNOSTICS affected = ROW_COUNT;
  RETURN affected;
END $$;
REVOKE ALL ON FUNCTION bridge.apply_console_role_binding(text,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION bridge.apply_console_role_binding(text,text) TO mb_runtime;

-- Explicit administrator role assignment may reactivate an external console
-- binding, but can never reactivate a disabled personnel account.
CREATE OR REPLACE FUNCTION bridge.activate_console_binding(subject_input text, department_input text)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path=bridge,pg_catalog AS $$
DECLARE
  affected integer := 0;
BEGIN
  IF NOT pg_has_role(session_user,'mb_runtime','MEMBER') THEN
    RAISE EXCEPTION 'console binding activation denied';
  END IF;
  IF EXISTS(SELECT 1 FROM bridge.personnel p WHERE p.subject=subject_input AND p.status='disabled') THEN
    RAISE EXCEPTION 'personnel account disabled';
  END IF;
  UPDATE bridge.bindings b
  SET active=true,valid_until='infinity'
  WHERE b.subject=subject_input AND b.department=department_input
    AND b.client='console' AND b.agent=''
    AND (NOT b.active OR b.valid_until<>'infinity');
  GET DIAGNOSTICS affected = ROW_COUNT;
  RETURN affected;
END $$;
REVOKE ALL ON FUNCTION bridge.activate_console_binding(text,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION bridge.activate_console_binding(text,text) TO mb_runtime;

-- Revocation only removes access; it never enlarges a scope or clears denied.
CREATE OR REPLACE FUNCTION bridge.revoke_console_binding(subject_input text, department_input text)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path=bridge,pg_catalog AS $$
DECLARE
  affected integer := 0;
BEGIN
  IF NOT pg_has_role(session_user,'mb_runtime','MEMBER') THEN
    RAISE EXCEPTION 'console binding revocation denied';
  END IF;
  UPDATE bridge.bindings b SET active=false
  WHERE b.subject=subject_input AND b.department=department_input
    AND b.client='console' AND b.agent='' AND b.active;
  GET DIAGNOSTICS affected = ROW_COUNT;
  RETURN affected;
END $$;
REVOKE ALL ON FUNCTION bridge.revoke_console_binding(text,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION bridge.revoke_console_binding(text,text) TO mb_runtime;

COMMIT;
