-- psql -X -v ON_ERROR_STOP=1 -v subject=... -v department=... -v profile=sales -v days=30 -f deploy/enroll.sql
-- OIDC identities or OAuth MCP clients only. No permanent production passwords.
\set ON_ERROR_STOP on
\if :{?client}
\else
\set client console
\endif
\if :{?agent}
\else
\set agent ''
\endif
BEGIN;
WITH policy(profile,grants) AS (VALUES
 ('sales',ARRAY['sales.customer_month','crm.customer_note_update']),
 ('procurement',ARRAY['procurement.supplier_month']),
 ('reviewer',ARRAY['approve']),
 ('operator',ARRAY['operate','resolve']),
 ('auditor',ARRAY['audit']),
 ('designer',ARRAY['catalog','sales.customer_month','model']),
 ('publisher',ARRAY['catalog','publish'])
), enrolled AS (
 INSERT INTO bridge.bindings(subject,department,client,agent,base_scopes,base_scopes_initialized,person_scopes,client_scopes,agent_scopes,valid_until)
 SELECT :'subject', :'department', :'client', :'agent',grants,true,grants,grants,grants,now()+make_interval(days=>:'days'::int)
 FROM policy WHERE profile=:'profile' AND :'days'::int BETWEEN 1 AND 365 AND length(:'subject')>0 AND length(:'department')>0
  AND ((:'client'='console' AND :'agent'='') OR (:'client'<>'console' AND :'agent'<>'' AND :'profile' IN ('sales','procurement')))
 ON CONFLICT(subject,department,client,agent) DO UPDATE SET base_scopes=excluded.base_scopes,base_scopes_initialized=true,person_scopes=excluded.person_scopes,
 client_scopes=excluded.client_scopes,agent_scopes=excluded.agent_scopes,active=true,valid_until=excluded.valid_until,token_hash=null
 RETURNING id,epoch
)
INSERT INTO bridge.events(actor,ref,action,details)
 SELECT current_user,id::text,'identity.enroll',jsonb_build_object('epoch',epoch,'profile',:'profile') FROM enrolled RETURNING ref;
\if :ROW_COUNT
COMMIT;
\else
ROLLBACK;
\quit 1
\endif
