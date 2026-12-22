BEGIN;
REVOKE UPDATE(client_scopes,agent_scopes) ON bridge.bindings FROM mb_runtime;
CREATE OR REPLACE FUNCTION bridge.expand_application_scopes(scope_input jsonb, department_input text, binding_input uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=bridge,pg_catalog AS $$
BEGIN
  IF NOT pg_has_role(session_user,'mb_runtime','MEMBER') THEN
    RAISE EXCEPTION 'application scope administrator required';
  END IF;
  IF jsonb_typeof(scope_input) <> 'array' OR jsonb_array_length(scope_input) > 100 OR
     EXISTS(SELECT 1 FROM jsonb_array_elements_text(scope_input) item(scope) WHERE length(scope) < 1 OR length(scope) > 160) THEN
    RAISE EXCEPTION 'invalid application scopes';
  END IF;
  IF NOT EXISTS(SELECT 1 FROM bindings WHERE id=binding_input AND department=department_input AND client='console' AND agent='') THEN
    RAISE EXCEPTION 'invalid application binding';
  END IF;
  UPDATE bindings b
  SET client_scopes=(SELECT array_agg(DISTINCT expanded.scope) FROM unnest(b.client_scopes || ARRAY(SELECT jsonb_array_elements_text(scope_input))) expanded(scope)),
      agent_scopes=(SELECT array_agg(DISTINCT expanded.scope) FROM unnest(b.agent_scopes || ARRAY(SELECT jsonb_array_elements_text(scope_input))) expanded(scope))
  WHERE b.department=department_input AND b.client='console' AND b.agent='';
  UPDATE bindings b
  SET person_scopes=(SELECT array_agg(DISTINCT expanded.scope) FROM unnest(b.person_scopes || ARRAY(SELECT jsonb_array_elements_text(scope_input))) expanded(scope))
  WHERE b.id=binding_input;
END $$;
REVOKE ALL ON FUNCTION bridge.expand_application_scopes(jsonb,text,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION bridge.expand_application_scopes(jsonb,text,uuid) TO mb_runtime;
COMMIT;
