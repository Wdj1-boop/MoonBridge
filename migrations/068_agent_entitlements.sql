BEGIN;

ALTER TABLE bridge.agent_registry
  ADD COLUMN IF NOT EXISTS category text NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS subcategory text NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS lifecycle text NOT NULL DEFAULT 'published',
  ADD COLUMN IF NOT EXISTS definition jsonb NOT NULL DEFAULT '{}',
  ADD COLUMN IF NOT EXISTS owner text NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS source_run uuid,
  ADD COLUMN IF NOT EXISTS approved_by text NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS approved_at timestamptz;

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'agent_registry_lifecycle_check') THEN
    ALTER TABLE bridge.agent_registry ADD CONSTRAINT agent_registry_lifecycle_check
      CHECK (lifecycle IN ('temporary','pending','published','disabled','retired'));
  END IF;
END $$;

CREATE TABLE IF NOT EXISTS bridge.role_agent_grants (
  role_id text NOT NULL REFERENCES bridge.org_roles(id) ON DELETE CASCADE,
  agent_id text NOT NULL REFERENCES bridge.agent_registry(id) ON DELETE CASCADE,
  allowed boolean NOT NULL DEFAULT true,
  created_by text NOT NULL DEFAULT '',
  created timestamptz NOT NULL DEFAULT now(),
  updated timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY(role_id,agent_id)
);
CREATE INDEX IF NOT EXISTS role_agent_grants_agent ON bridge.role_agent_grants(agent_id);

CREATE TABLE IF NOT EXISTS bridge.agent_approval_records (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  agent_id text NOT NULL REFERENCES bridge.agent_registry(id) ON DELETE CASCADE,
  version integer NOT NULL,
  source_run uuid,
  action text NOT NULL CHECK(action IN ('submitted','approved','rejected','retired')),
  actor text NOT NULL,
  evidence jsonb NOT NULL DEFAULT '{}',
  created timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS agent_approval_records_agent ON bridge.agent_approval_records(agent_id,version,created);

-- Preserve existing role permissions by packaging each role's current interface
-- scopes as one legacy capability Agent. This does not create an Agent per API.
INSERT INTO bridge.agent_registry(
  id,name,role,scopes,status,category,subcategory,lifecycle,definition,owner
)
SELECT
  'legacy.role.' || r.id,
  r.name || '（历史能力）',
  'capability',
  r.scopes,
  r.status,
  '历史兼容',
  '历史角色能力',
  'published',
  jsonb_build_object(
    'legacy',true,
    'description','由原有角色接口权限迁移，管理员可重新分类并整理为正式业务 Agent。',
    'steps',coalesce((
      SELECT jsonb_agg(jsonb_build_object(
        'interfaceId',i.id,
        'agentId','legacy.role.' || r.id,
        'input','{}'::jsonb,
        'dependsOn','[]'::jsonb,
        'bindings','{}'::jsonb
      ) ORDER BY i.id)
      FROM bridge.interface_catalog i
      JOIN bridge.service_catalog s ON s.id=i.service_id
      WHERE i.scope=ANY(r.scopes) AND i.status='active' AND s.status='active'
    ),'[]'::jsonb)
  ),
  'system-migration'
FROM bridge.org_roles r
WHERE EXISTS (
  SELECT 1 FROM bridge.interface_catalog i WHERE i.scope=ANY(r.scopes)
)
ON CONFLICT(id) DO NOTHING;

INSERT INTO bridge.role_agent_grants(role_id,agent_id,allowed,created_by)
SELECT r.id,'legacy.role.' || r.id,true,'system-migration'
FROM bridge.org_roles r
WHERE EXISTS (SELECT 1 FROM bridge.agent_registry a WHERE a.id='legacy.role.' || r.id)
ON CONFLICT(role_id,agent_id) DO NOTHING;

GRANT SELECT,INSERT,UPDATE,DELETE ON bridge.role_agent_grants,bridge.agent_approval_records TO mb_runtime;

COMMIT;
