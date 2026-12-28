BEGIN;

CREATE TABLE IF NOT EXISTS bridge.personnel (
  subject text PRIMARY KEY CHECK (subject ~ '^[a-zA-Z0-9][a-zA-Z0-9._-]{1,39}$'),
  display_name text NOT NULL CHECK (length(display_name) BETWEEN 1 AND 80),
  department text NOT NULL CHECK (length(department) BETWEEN 1 AND 80),
  password_hash text NOT NULL DEFAULT '',
  token_hash bytea CHECK (token_hash IS NULL OR octet_length(token_hash)=32),
  token_encrypted bytea,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active','disabled')),
  created_by text NOT NULL DEFAULT 'system',
  last_login timestamptz,
  created timestamptz NOT NULL DEFAULT now(),
  updated timestamptz NOT NULL DEFAULT now()
);

INSERT INTO bridge.personnel (subject, display_name, department, created_by)
SELECT sub.subject,
       CASE sub.subject
         WHEN 'admin' THEN '系统管理员'
         WHEN 'sales' THEN '业务员'
         WHEN 'finance' THEN '审批员'
         ELSE sub.subject
       END,
       sub.primary_department,
       'backfill-062'
FROM (
  SELECT b.subject,
         (array_agg(b.department ORDER BY CASE WHEN b.department='sales-east' THEN 0 ELSE 1 END, b.department))[1] AS primary_department
  FROM bridge.bindings b
  WHERE b.client='console' AND b.agent=''
  GROUP BY b.subject
) sub
ON CONFLICT (subject) DO NOTHING;

CREATE INDEX IF NOT EXISTS personnel_department_status ON bridge.personnel(department, status);
CREATE INDEX IF NOT EXISTS personnel_display_name ON bridge.personnel(lower(display_name));

GRANT SELECT,INSERT,UPDATE,DELETE ON bridge.personnel TO mb_runtime;

-- Controlled least-privilege console binding provisioning for personnel accounts.
-- Runtime roles keep NO direct INSERT/UPDATE(token_hash,active) privilege on bridge.bindings;
-- this function derives scopes from DB role assignments and token_hash from bridge.personnel.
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

  INSERT INTO bridge.bindings(subject,department,client,agent,token_hash,person_scopes,client_scopes,agent_scopes,denied,active,valid_until)
  VALUES(subject_input,department_input,'console','',person.token_hash,computed_scopes,computed_scopes,computed_scopes,computed_denied,(person.status='active'),'infinity')
  ON CONFLICT(subject,department,client,agent) DO UPDATE
    SET token_hash=excluded.token_hash,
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

-- Non-escalating state convergence: only deactivates bindings (never grants or activates).
CREATE OR REPLACE FUNCTION bridge.personnel_sync_console_state(subject_input text)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path=bridge,pg_catalog AS $$
DECLARE
  person bridge.personnel%ROWTYPE;
  affected integer := 0;
  n integer := 0;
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
    AND b.department<>person.department
    AND NOT EXISTS(SELECT 1 FROM bridge.org_assignments oa WHERE oa.subject=b.subject AND oa.department=b.department);
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN affected + n;
END $$;
REVOKE ALL ON FUNCTION bridge.personnel_sync_console_state(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION bridge.personnel_sync_console_state(text) TO mb_runtime;

COMMIT;
