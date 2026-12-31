///|
fn assigned_agent_ids(a : Json) -> Array[String] raise {
  if system_admin(a) {
    return strings(db("select coalesce(jsonb_agg(a.id order by a.id),'[]') from bridge.agent_registry a where a.status='active' and a.lifecycle='published'"))
  }
  strings(db(
    (
      #|with recursive role_tree(id,parent_id) as (
      #|  select r.id,r.parent_id from bridge.org_assignments oa
      #|  join bridge.org_roles r on r.id=oa.role_id and r.status='active'
      #|  where oa.subject=$1::jsonb->>'subject' and oa.department=$1::jsonb->>'department'
      #|  union all
      #|  select p.id,p.parent_id from role_tree t join bridge.org_roles p on p.id=t.parent_id and p.status='active'
      #|), effective as (
      #|  select g.agent_id from bridge.role_agent_grants g
      #|  where g.role_id in (select id from role_tree)
      #|  group by g.agent_id having bool_and(g.allowed)
      #|)
      #|select coalesce(jsonb_agg(e.agent_id order by e.agent_id),'[]') from effective e
      #|join bridge.agent_registry a on a.id=e.agent_id and a.status='active' and a.lifecycle='published'
    ),
    args={ "subject": s(a, "subject"), "department": s(a, "department") },
  ))
}

///|
fn agent_definition_steps(agent : Json) -> Array[Json] {
  arr(get(get(agent, "definition"), "steps"))
}

///|
fn assistant_accessible_agents(a : Json) -> Array[Json] raise {
  let ids = assigned_agent_ids(a)
  if ids.is_empty() { return [] }
  let agents = arr(db("select coalesce(jsonb_agg(to_jsonb(a) order by a.category,a.subcategory,a.name),'[]') from bridge.agent_registry a where a.status='active' and a.lifecycle='published'"))
  agents.filter(agent => ids.contains(s(agent, "id")))
}

///|
fn assistant_catalog(a : Json, planner~ : Bool = false) -> Json raise {
  let rows = arr(catalog(a, planner~))
  if system_admin(a) { return Json::array(rows) }
  let scopes : Array[String] = []
  for agent in assistant_accessible_agents(a) {
    for scope in strings(get(agent, "scopes")) {
      if !scopes.contains(scope) { scopes.push(scope) }
    }
  }
  Json::array(rows.filter(row => scopes.contains(s(row, "code"))))
}

///|
fn assistant_agent_names(a : Json) -> Array[String] raise {
  assistant_accessible_agents(a).map(agent => s(agent, "name"))
}

///|
fn assistant_agent_supports_read(a : Json) -> Bool raise {
  if !arr(assistant_catalog(a)).is_empty() { return true }
  for agent in assistant_accessible_agents(a) {
    for step in agent_definition_steps(agent) {
      let interfaceId = s(step, "interfaceId")
      let row = db("select to_jsonb(i.action) from bridge.interface_catalog i join bridge.service_catalog s on s.id=i.service_id where i.id=$1::jsonb->>'id' and i.status='active' and s.status='active'", args={ "id": interfaceId })
      if s(row, "action") == "read" { return true }
    }
  }
  false
}

///|
fn agent_execution_allowed(a : Json, agentId : String, interfaceId : String) -> Bool raise {
  if system_admin(a) { return true }
  if !s(a, "agent").is_empty() && s(a, "agent") == agentId { return true }
  if !assigned_agent_ids(a).contains(agentId) { return false }
  let agent = db("select to_jsonb(a) from bridge.agent_registry a where id=$1::jsonb->>'id' and status='active' and lifecycle='published'", args={ "id": agentId })
  if agent == @json.null { return false }
  let interface = db("select to_jsonb(i) from bridge.interface_catalog i join bridge.service_catalog s on s.id=i.service_id where i.id=$1::jsonb->>'id' and i.status='active' and s.status='active'", args={ "id": interfaceId })
  if interface == @json.null || !strings(get(agent, "scopes")).contains(s(interface, "scope")) { return false }
  agent_definition_steps(agent).iter().any(step => s(step, "interfaceId") == interfaceId)
}

///|
fn replace_role_agent_grants(a : Json, roleId : String, input : Json) -> Unit raise {
  let allowedIds = role_scope_list({ "scopes": get(input, "agentIds") }, "scopes")
  let deniedIds = role_scope_list({ "scopes": get(input, "deniedAgentIds") }, "scopes")
  check(allowedIds.length() + deniedIds.length() <= 200, 422, "ROLE_SCOPE_LIMIT")
  for id in allowedIds { check(!deniedIds.contains(id), 422, "ROLE_AGENT_GRANT_CONFLICT") }
  if !system_admin(a) {
    let delegated = assigned_agent_ids(a)
    for id in allowedIds + deniedIds {
      check(delegated.contains(id), 403, "ROLE_GRANT_EXCEEDS_MANAGER")
    }
  }
  for id in allowedIds + deniedIds {
    check(db("select to_jsonb(exists(select 1 from bridge.agent_registry where id=$1::jsonb->>'id' and lifecycle='published' and (role='capability' or coalesce(jsonb_array_length(definition->'steps'),0)>0)))", args={ "id": id }) == Json::boolean(true), 422, "AGENT_NOT_PUBLISHED")
  }
  ignore(db("delete from bridge.role_agent_grants where role_id=$1::jsonb->>'role'", args={ "role": roleId }))
  for id in allowedIds {
    ignore(db("insert into bridge.role_agent_grants(role_id,agent_id,allowed,created_by) values($1::jsonb->>'role',$1::jsonb->>'agent',true,$1::jsonb->>'actor')", args={ "role": roleId, "agent": id, "actor": s(a, "subject") }))
  }
  for id in deniedIds {
    ignore(db("insert into bridge.role_agent_grants(role_id,agent_id,allowed,created_by) values($1::jsonb->>'role',$1::jsonb->>'agent',false,$1::jsonb->>'actor')", args={ "role": roleId, "agent": id, "actor": s(a, "subject") }))
  }
}

///|
fn reject_new_interface_role_scopes(id : String, scopes : Array[String]) -> Unit raise {
  if scopes.is_empty() { return }
  let existing = if id.is_empty() { @json.null } else { db("select to_jsonb(r) from bridge.org_roles r where id=$1::jsonb->>'id'", args={ "id": id }) }
  let previous = if existing == @json.null { [] } else { strings(get(existing, "scopes")) }
  for scope in scopes {
    if previous.contains(scope) { continue }
    check(db("select to_jsonb(not exists(select 1 from bridge.interface_catalog where scope=$1::jsonb->>'scope'))", args={ "scope": scope }) == Json::boolean(true), 422, "ROLE_INTERFACE_SCOPE_REQUIRES_AGENT")
  }
}

///|
fn agent_public_view(agent : Json) -> Json {
  join(select_fields(agent, ["id", "name", "role", "category", "subcategory", "lifecycle", "status", "version", "owner", "approved_by", "approved_at"]), {
    "description": s(get(agent, "definition"), "description"),
  })
}

///|
fn agent_application_view(agent : Json) -> Json {
  {
    "id": s(agent, "id"),
    "name": s(agent, "name"),
    "description": s(get(agent, "definition"), "description"),
    "steps": agent_definition_steps(agent),
    "permissionScopes": get(agent, "scopes"),
    "category": s(agent, "category"),
    "subcategory": s(agent, "subcategory"),
    "version": n(agent, "version"),
  }
}
