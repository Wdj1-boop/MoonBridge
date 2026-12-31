///|
fn enterprise_admin(a : Json) -> Unit raise {
  console_only(a)
  need(a, "catalog")
}

///|
/// Maximum number of roles in one inheritance chain (the role itself plus
/// ancestors). Closure evaluation and save-time validation share this bound so
/// a stored hierarchy can never exceed what evaluation accepts.
const ROLE_HIERARCHY_MAX_ROLES : Int32 = 12

///|
/// Build a role-id lookup once for repeated closure evaluation. Duplicate ids
/// keep the first definition, matching the former linear filter scan.
fn role_index(roles : Array[Json]) -> Map[String, Json] {
  let index : Map[String, Json] = Map([])
  for role in roles {
    let id = s(role, "id")
    if !index.contains(id) {
      index[id] = role
    }
  }
  index
}

///|
fn role_closure_indexed(index : Map[String, Json], id : String) -> Json raise {
  let scopes : Array[String] = []
  let denied : Array[String] = []
  let seen : Array[String] = []
  let mut current = id
  let mut rootDisabled = false
  while !current.is_empty() {
    check(!seen.contains(current), 422, "ROLE_HIERARCHY_CYCLE")
    seen.push(current)
    check(seen.length() <= ROLE_HIERARCHY_MAX_ROLES, 422, "ROLE_HIERARCHY_DEPTH")
    let role = match index.get(current) {
      Some(found) => found
      None => raise Reject(422, "ROLE_HIERARCHY_BROKEN")
    }
    if seen.length() == 1 && s(role, "status") != "active" { rootDisabled = true }
    if s(role, "status") == "active" {
      for scope in strings(get(role, "scopes")) {
        if !scopes.contains(scope) { scopes.push(scope) }
      }
      for scope in strings(get(role, "denied")) {
        if !denied.contains(scope) { denied.push(scope) }
      }
    }
    current = s(role, "parent_id")
  }
  if rootDisabled { { "scopes": [], "denied": denied } } else { { "scopes": scopes, "denied": denied } }
}

///|
fn role_closure(roles : Array[Json], id : String) -> Json raise {
  role_closure_indexed(role_index(roles), id)
}

///|
/// Role definitions are privileged objects too: a configuration administrator
/// may only create/edit roles whose complete allow/deny closure is within their
/// own delegation ceiling, and may never delegate `catalog` itself.
fn role_definition_delegable(a : Json, closure : Json) -> Bool {
  if system_admin(a) { return true }
  let scopes = strings(get(closure, "scopes"))
  let denied = strings(get(closure, "denied"))
  if scopes.contains("catalog") || denied.contains("catalog") { return false }
  scopes.iter().all(scope => allowed(a, scope)) &&
  denied.iter().all(scope => allowed(a, scope))
}

///|
/// The built-in root account must always keep catalog and must never be denied
/// it through a role or an inherited role chain.
fn admin_role_bindings_safe(
  roles : Array[Json],
  adminAssignments : Array[Json],
) -> Bool {
  let index = role_index(roles)
  for assignment in adminAssignments {
    let closure = try {
      role_closure_indexed(index, s(assignment, "role_id"))
    } catch {
      _ => return false
    }
    if !strings(get(closure, "scopes")).contains("catalog") ||
      strings(get(closure, "denied")).contains("catalog") {
      return false
    }
  }
  true
}

///|
/// Depth of the candidate role chain after applying `parent_id` to
/// `role_id`, including the role itself. Rejects missing parents, cycles and
/// chains longer than the evaluation bound before anything is stored.
fn role_chain_depth(
  roles : Array[Json],
  role_id : String,
  parent_id : String,
) -> Int32 raise {
  let seen : Array[String] = [role_id]
  let mut depth = 1
  let mut current = parent_id
  while !current.is_empty() {
    check(!seen.contains(current), 422, "ROLE_HIERARCHY_CYCLE")
    seen.push(current)
    depth += 1
    check(depth <= ROLE_HIERARCHY_MAX_ROLES, 422, "ROLE_HIERARCHY_DEPTH")
    let found = roles.filter(role => s(role, "id") == current)
    check(!found.is_empty(), 422, "ROLE_PARENT_INVALID")
    current = s(found[0], "parent_id")
  }
  depth
}

///|
/// Role identifiers are technical keys (generated `role-<uuid>` or imported
/// test ids). Reject blank, control or oversized values before storage.
fn valid_role_id(id : String) -> Bool {
  if id.is_empty() || id.length() > 128 { return false }
  id.iter().all(c =>
    (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
    (c >= '0' && c <= '9') || c == '.' || c == '_' || c == '-' || c == ':'
  )
}

///|
/// Role scopes are technical permission codes (system scopes, capability
/// codes or interface scopes). Reject blank, wildcard, whitespace/control and
/// over-long entries so a stored role always round-trips through the console
/// and cannot silently gain a wildcard by typo.
fn valid_role_scope(scope : String) -> Bool {
  let chars = scope.to_array()
  if chars.is_empty() || chars.length() > 160 { return false }
  let mut has_name = false
  for c in chars {
    let code = c.to_int()
    if code <= 32 || code >= 127 { return false }
    if c == ',' || c == '*' || c == '"' || c == '\'' || c == '\\' {
      return false
    }
    if c != '.' { has_name = true }
  }
  has_name
}

///|
fn role_scope_list(value : Json, field : String) -> Array[String] raise {
  let raw = get(value, field)
  if raw == @json.null {
    check(!obj(value).contains(field), 422, "INVALID_ROLE_SCOPE")
    return []
  }
  let items = match raw {
    Array(items) => items
    _ => raise Reject(422, "INVALID_ROLE_SCOPE")
  }
  let output : Array[String] = []
  for item in items {
    match item {
      String(text) => {
        check(valid_role_scope(text), 422, "INVALID_ROLE_SCOPE")
        check(!output.contains(text), 422, "DUPLICATE_ROLE_SCOPE")
        output.push(text)
      }
      _ => raise Reject(422, "INVALID_ROLE_SCOPE")
    }
  }
  output
}

///|
/// Whether every scope granted or explicitly denied by a role closure stays
/// within a manager's delegation ceiling. Department managers may only assign
/// roles they could exercise themselves; denying a scope they do not hold is
/// an out-of-scope permission change as well.
fn role_within_delegation(
  closure : Json,
  allow : (String) -> Bool,
) -> Bool {
  for scope in strings(get(closure, "scopes")) {
    if !allow(scope) { return false }
  }
  for scope in strings(get(closure, "denied")) {
    if !allow(scope) { return false }
  }
  true
}

///|
/// Resolve the root role being assigned. Missing roles and disabled roles are
/// rejected before computing a closure so a disabled role can never silently
/// strip a member's grants through a new assignment.
fn assignable_role(roles : Array[Json], role_id : String) -> Json raise {
  let found = roles.filter(role => s(role, "id") == role_id)
  check(!found.is_empty(), 422, "ROLE_HIERARCHY_BROKEN")
  check(s(found[0], "status") == "active", 422, "ROLE_DISABLED")
  found[0]
}

///|
/// Role definitions visible to a department manager: active roles inside
/// their delegation ceiling, plus roles already assigned in the department
/// and their ancestor chain so stored assignment labels keep resolving.
fn manager_visible_roles(
  roles : Array[Json],
  assignments : Array[Json],
  allow : (String) -> Bool,
) -> Array[Json] {
  let roleById = role_index(roles)
  let visible : Array[String] = []
  for role in roles {
    let id = s(role, "id")
    if s(role, "status") == "active" && !visible.contains(id) {
      let allowed_role = try {
        role_within_delegation(role_closure_indexed(roleById, id), allow)
      } catch {
        _ => false
      }
      if allowed_role { visible.push(id) }
    }
  }
  for assignment in assignments {
    let id = s(assignment, "role_id")
    if !id.is_empty() && !visible.contains(id) { visible.push(id) }
  }
  let mut index = 0
  while index < visible.length() {
    let id = visible[index]
    match roleById.get(id) {
      Some(role) => {
        let parent = s(role, "parent_id")
        if !parent.is_empty() && !visible.contains(parent) { visible.push(parent) }
      }
      None => ()
    }
    index += 1
  }
  roles.filter(role => visible.contains(s(role, "id")))
}

///|
/// Apply a role closure to the bindings of one assignment and return how
/// many bindings actually changed. Unchanged bindings are left untouched so
/// the epoch trigger does not invalidate unrelated sessions, plans or pending
/// approvals when a role edit has no effect on them.
fn apply_role_closure_to_bindings(
  closure : Json,
  subject : String,
  department : String,
) -> Int32 raise {
  ignore(closure)
  n(db(
    "select jsonb_build_object('affected',bridge.apply_console_role_binding($1::jsonb->>'subject',$1::jsonb->>'department'))",
    args={ "subject": subject, "department": department },
  ), "affected")
}

fn refresh_assigned_bindings() -> Int32 raise {
  let roles = arr(db("select coalesce(jsonb_agg(to_jsonb(r)),'[]') from bridge.org_roles r"))
  let roleById = role_index(roles)
  let assignments = arr(db("select coalesce(jsonb_agg(to_jsonb(a)),'[]') from bridge.org_assignments a"))
  let mut affected = 0
  for assignment in assignments {
    let closure = role_closure_indexed(roleById, s(assignment, "role_id"))
    affected += apply_role_closure_to_bindings(
      closure,
      s(assignment, "subject"),
      s(assignment, "department"),
    )
  }
  affected
}

///|
///|
/// Single read query for the organization role page: roles, every assignment
/// (the scoped view and protected-subject computation both derive from it),
/// visible members, manageable departments and catalog-bound subjects. The
/// previous implementation issued five queries for administrators and four
/// for department managers, re-reading roles and assignments.
fn org_roles_directory_sql() -> String {
  "select jsonb_build_object(" +
  "'roles',coalesce((select jsonb_agg(to_jsonb(r) order by r.level,r.name) from bridge.org_roles r),'[]'::jsonb)," +
  "'assignments',coalesce((select jsonb_agg(to_jsonb(a) order by a.subject,a.department) from bridge.org_assignments a where ($1::jsonb->>'allScope')::boolean or a.department=$1::jsonb->>'department'),'[]'::jsonb)," +
  "'privilegedAssignments',coalesce((select jsonb_agg(jsonb_build_object('subject',a.subject,'department',a.department,'role_id',a.role_id) order by a.subject,a.department) from bridge.org_assignments a),'[]'::jsonb)," +
  "'members',coalesce((select jsonb_agg(jsonb_build_object('subject',subject,'department',department,'displayName',display_name) order by department,subject) from (select p.subject,p.department,p.display_name as display_name from bridge.personnel p where p.status='active' and (($1::jsonb->>'allScope')::boolean or p.department=$1::jsonb->>'department') union select b.subject,b.department,coalesce(p2.display_name,b.subject) from bridge.bindings b left join bridge.personnel p2 on p2.subject=b.subject where b.client='console' and b.agent='' and b.active and b.valid_until>clock_timestamp() and (($1::jsonb->>'allScope')::boolean or b.department=$1::jsonb->>'department')) m limit 500),'[]'::jsonb)," +
  "'departments',case when ($1::jsonb->>'allScope')::boolean then coalesce((select jsonb_agg(d order by d) from (select distinct department as d from bridge.personnel union select distinct department from bridge.org_assignments union select distinct department from bridge.bindings where client='console') t),'[]'::jsonb) else jsonb_build_array($1::jsonb->>'department') end," +
  "'agentGrants',coalesce((select jsonb_agg(to_jsonb(g) order by g.role_id,g.agent_id) from bridge.role_agent_grants g),'[]'::jsonb)," +
  "'agentCatalog',coalesce((select jsonb_agg(to_jsonb(a) order by a.category,a.subcategory,a.name) from bridge.agent_registry a where a.status='active' and a.lifecycle='published' and (a.role='capability' or coalesce(jsonb_array_length(a.definition->'steps'),0)>0)),'[]'::jsonb)," +
  "'bindingSubjects',coalesce((select jsonb_agg(s.subject order by s.subject) from (select distinct subject from bridge.bindings where client='console' and agent='' and active and valid_until>clock_timestamp() and ('catalog'=any(person_scopes) or 'catalog'=any(client_scopes))) s),'[]'::jsonb)" +
  ")"
}

///|
/// Map one merged directory row to the existing `/org/roles` response. The
/// scoped assignment view filters the pre-sorted full list so order matches
/// the former department-filtered query, while protected subjects still see
/// every assignment (including other departments) to keep admin protection
/// fail-closed.
fn org_roles_payload(a : Json, row : Json) -> Json {
  let isCatalog = allowed(a, "catalog")
  let department = s(a, "department")
  let allRoles = arr(get(row, "roles"))
  let agentGrants = arr(get(row, "agentGrants"))
  let allAssignments = arr(get(row, "assignments"))
  let assignments = if isCatalog {
    allAssignments
  } else {
    allAssignments.filter(item => s(item, "department") == department)
  }
  let privilegedAssignments = arr(get(row, "privilegedAssignments"))
  let members = arr(get(row, "members"))
  let scopedRoles = if isCatalog {
    allRoles
  } else {
    manager_visible_roles(allRoles, assignments, scope => allowed(a, scope))
  }
  let roles = scopedRoles.map(role => join(role, {
    "agentIds": Json::array(agentGrants.filter(grant => s(grant, "role_id") == s(role, "id") && flag(grant, "allowed")).map(grant => @json.to_json(s(grant, "agent_id")))),
    "deniedAgentIds": Json::array(agentGrants.filter(grant => s(grant, "role_id") == s(role, "id") && !flag(grant, "allowed")).map(grant => @json.to_json(s(grant, "agent_id")))),
  }))
  let agentCatalog = arr(get(row, "agentCatalog"))
  let assignableIds : Array[Json] = []
  for item in personnel_assignable_roles(a, allRoles) {
    let rid : Json = Json::string(s(item, "id"))
    assignableIds.push(rid)
  }
  let protectedIds : Array[Json] = []
  for subject in personnel_privileged_subjects_from(
    allRoles,
    privilegedAssignments,
    strings(get(row, "bindingSubjects")),
  ) {
    let item : Json = Json::string(subject)
    protectedIds.push(item)
  }
  {
    "roles": roles,
    "assignments": assignments,
    "members": members,
    "departments": get(row, "departments"),
    "assignableRoleIds": Json::array(assignableIds),
    "protectedSubjects": Json::array(protectedIds),
    "agentCatalog": Json::array(agentCatalog.map(agent => agent_public_view(agent))),
  }
}

///|
fn org_roles(a : Json) -> Json raise {
  console_only(a)
  check(allowed(a, "catalog") || allowed(a, "org.manage"), 403, "ORG_SCOPE_DENIED")
  let row = db(
    org_roles_directory_sql(),
    args={ "department": s(a, "department"), "allScope": allowed(a, "catalog") },
  )
  let enriched = if system_admin(a) { row } else { join(row, { "agentCatalog": assistant_accessible_agents(a) }) }
  org_roles_payload(a, enriched)
}

///|
/// Resolve the console binding of the target subject inside the exact
/// department being managed. A multi-department identity must not be resolved
/// through its default department, or assignments in every other department
/// would be rejected as missing.
fn org_target_binding(subject : String, department : String) -> Json raise {
  let binding = db(
    "select to_jsonb(b)-'token_hash' from bridge.bindings b where b.subject=$1::jsonb->>'subject' and b.department=$1::jsonb->>'department' and b.client='console' and b.agent='' limit 1 for share",
    args={ "subject": subject, "department": department },
  )
  check(binding != @json.null, 404, "NOT_FOUND")
  binding
}

///|
fn save_org_role(a : Json, b : Json) -> Json raise {
  enterprise_admin(a)
  // Serialize hierarchy writes so two concurrent parent changes cannot both
  // pass cycle validation and commit a cycle.
  ignore(db("select jsonb_build_object('locked',true) from (select pg_advisory_xact_lock(20261223)) l"))
  exact(b, ["id", "parentId", "name", "level", "scopes", "denied", "status", "agentIds", "deniedAgentIds"])
  ignore(required(b, "name", limit=100))
  let level = n(b, "level")
  check(level >= 1 && level <= 100, 422, "INVALID_ROLE_LEVEL")
  check(["active", "disabled"].contains(s(b, "status")), 422, "INVALID_ROLE_STATUS")
  let scopes = role_scope_list(b, "scopes")
  let denied = role_scope_list(b, "denied")
  check(scopes.length() <= 200 && denied.length() <= 200, 422, "ROLE_SCOPE_LIMIT")
  let rawId = s(b, "id")
  reject_new_interface_role_scopes(rawId, scopes)
  let id = if rawId.is_empty() { "role-" + uuid() } else { rawId }
  check(valid_role_id(id), 422, "INVALID_ROLE_ID")
  let parentId = s(b, "parentId")
  if !parentId.is_empty() {
    check(valid_role_id(parentId) && parentId != id, 422, "ROLE_PARENT_INVALID")
    let roles = arr(db("select coalesce(jsonb_agg(to_jsonb(r)),'[]') from bridge.org_roles r"))
    ignore(role_chain_depth(roles, id, parentId))
  }
  let input = join(b, { "id": id })
  let existingRoles = arr(db("select coalesce(jsonb_agg(to_jsonb(r)),'[]') from bridge.org_roles r"))
  let candidateRoles : Array[Json] = []
  let mut replaced = false
  for role in existingRoles {
    if s(role, "id") == id {
      candidateRoles.push(input)
      replaced = true
    } else {
      candidateRoles.push(role)
    }
  }
  if !replaced { candidateRoles.push(input) }
  let candidateClosure = role_closure(candidateRoles, id)
  check(role_definition_delegable(a, candidateClosure), 403, "ROLE_GRANT_EXCEEDS_MANAGER")
  let adminAssignments = arr(db("select coalesce(jsonb_agg(to_jsonb(a)),'[]') from bridge.org_assignments a where a.subject='admin'"))
  check(admin_role_bindings_safe(candidateRoles, adminAssignments), 422, "PERSONNEL_PROTECTED_ACCOUNT")
  ignore(db(
    "insert into bridge.org_roles(id,parent_id,name,level,scopes,denied,status) select $1::jsonb->>'id',nullif($1::jsonb->>'parentId',''),$1::jsonb->>'name',($1::jsonb->>'level')::int,array(select jsonb_array_elements_text(coalesce($1::jsonb->'scopes','[]'::jsonb))),array(select jsonb_array_elements_text(coalesce($1::jsonb->'denied','[]'::jsonb))),$1::jsonb->>'status' on conflict(id) do update set parent_id=excluded.parent_id,name=excluded.name,level=excluded.level,scopes=excluded.scopes,denied=excluded.denied,status=excluded.status,updated=now()",
    args=input,
  ))
  if obj(b).contains("agentIds") || obj(b).contains("deniedAgentIds") {
    replace_role_agent_grants(a, id, b)
  }
  let affected = refresh_assigned_bindings()
  event(s(a, "subject"), id, "org.role.save", details={ "name": s(b, "name"), "level": level, "scopeCount": scopes.length(), "deniedCount": denied.length(), "affectedBindings": affected })
  org_roles(a)
}

///|
fn delete_org_role(a : Json, b : Json) -> Json raise {
  enterprise_admin(a)
  ignore(db("select jsonb_build_object('locked',true) from (select pg_advisory_xact_lock(20261223)) l"))
  exact(b, ["id"])
  let id = required(b, "id")
  let allRoles = arr(db("select coalesce(jsonb_agg(to_jsonb(r)),'[]') from bridge.org_roles r"))
  let existing = allRoles.filter(role => s(role, "id") == id)
  check(existing.length() == 1, 404, "NOT_FOUND")
  let closure = role_closure(allRoles, id)
  check(role_definition_delegable(a, closure), 403, "ROLE_GRANT_EXCEEDS_MANAGER")
  check(db("select to_jsonb(not exists(select 1 from bridge.org_assignments where role_id=$1::jsonb->>'id') and not exists(select 1 from bridge.org_roles where parent_id=$1::jsonb->>'id'))", args={ "id": id }) == Json::boolean(true), 409, "ROLE_IN_USE")
  ignore(db("delete from bridge.org_roles where id=$1::jsonb->>'id'", args={ "id": id }))
  event(s(a, "subject"), id, "org.role.delete")
  org_roles(a)
}

///|
fn assign_org_role(a : Json, b : Json) -> Json raise {
  console_only(a)
  exact(b, ["subject", "department", "roleId"])
  let subject = required(b, "subject")
  let department = required(b, "department")
  let roleId = required(b, "roleId")
  let isRootAdmin = system_admin(a)
  let manager = isRootAdmin || allowed(a, "catalog") || (allowed(a, "org.manage") && s(a, "department") == department)
  check(manager, 403, "ORG_SCOPE_DENIED")
  if !isRootAdmin {
    check(!personnel_target_privileged(subject) && subject != "admin", 403, "PERSONNEL_ADMIN_PROTECTED")
  }
  let existingBinding = db("select to_jsonb(b)-'token_hash' from bridge.bindings b where b.subject=$1::jsonb->>'subject' and b.department=$1::jsonb->>'department' and b.client='console' and b.agent='' limit 1", args={ "subject": subject, "department": department })
  if existingBinding == @json.null {
    let activePerson = db("select to_jsonb(exists(select 1 from bridge.personnel p where p.subject=$1::jsonb->>'subject' and p.status='active' and p.token_encrypted is not null))", args={ "subject": subject })
    check(activePerson == Json::boolean(true), 404, "NOT_FOUND")
  }
  let roles = arr(db("select coalesce(jsonb_agg(to_jsonb(r)),'[]') from bridge.org_roles r"))
  ignore(assignable_role(roles, roleId))
  let closure = role_closure(roles, roleId)
  check(role_definition_delegable(a, closure), 403, "ROLE_GRANT_EXCEEDS_MANAGER")
  if subject == "admin" {
    check(strings(get(closure, "scopes")).contains("catalog") && !strings(get(closure, "denied")).contains("catalog"), 422, "PERSONNEL_PROTECTED_ACCOUNT")
  }
  let targetDisabled = db("select to_jsonb(coalesce((select p.status='disabled' from bridge.personnel p where p.subject=$1::jsonb->>'subject'),false))", args={ "subject": subject })
  check(targetDisabled != Json::boolean(true), 403, "ACCOUNT_DISABLED")
  ignore(db(
    "insert into bridge.org_assignments(subject,department,role_id,updated_by) values($1::jsonb->>'subject',$1::jsonb->>'department',$1::jsonb->>'roleId',$1::jsonb->>'actor') on conflict(subject,department) do update set role_id=excluded.role_id,updated_by=excluded.updated_by,updated=now()",
    args=join(b, { "actor": s(a, "subject") }),
  ))
  let personnelManaged = db("select to_jsonb(exists(select 1 from bridge.personnel p where p.subject=$1::jsonb->>'subject' and p.token_encrypted is not null))", args={ "subject": subject }) == Json::boolean(true)
  let affected = if personnelManaged || existingBinding == @json.null {
    personnel_sync_all_bindings(subject)
    1
  } else {
    ignore(apply_role_closure_to_bindings(closure, subject, department))
    // Explicit role assignment reactivates an external console identity; a
    // disabled personnel account was rejected above and never reaches this path.
    ignore(db("select to_jsonb(bridge.activate_console_binding($1::jsonb->>'subject',$1::jsonb->>'department'))", args={ "subject": subject, "department": department }))
    1
  }
  let refId = if existingBinding != @json.null { s(existingBinding, "id") } else { subject }
  event(s(a, "subject"), refId, "org.assignment.save", details={ "roleId": roleId, "subject": subject, "department": department, "affectedBindings": affected })
  org_roles(a)
}

///|
fn delete_org_assignment(a : Json, b : Json) -> Json raise {
  console_only(a)
  exact(b, ["subject", "department"])
  let subject = required(b, "subject")
  let department = required(b, "department")
  let isRootAdmin = system_admin(a)
  check(isRootAdmin || allowed(a, "catalog") || (allowed(a, "org.manage") && s(a, "department") == department), 403, "ORG_SCOPE_DENIED")
  if !isRootAdmin {
    check(!personnel_target_privileged(subject) && subject != "admin", 403, "PERSONNEL_ADMIN_PROTECTED")
  }
  if subject == "admin" {
    // The built-in root account must not lock itself out through the generic
    // assignment-revocation endpoint, including legacy state with no rows.
    let allRoles = arr(db("select coalesce(jsonb_agg(to_jsonb(r)),'[]') from bridge.org_roles r"))
    let remaining = arr(db("select coalesce(jsonb_agg(to_jsonb(a)),'[]') from bridge.org_assignments a where a.subject='admin' and a.department<>$1::jsonb->>'department'", args={ "department": department }))
    check(isRootAdmin && remaining.length() > 0 && admin_role_bindings_safe(allRoles, remaining), 403, "PERSONNEL_PROTECTED_ACCOUNT")
  }
  let target = org_target_binding(subject, department)
  ignore(db("delete from bridge.org_assignments where subject=$1::jsonb->>'subject' and department=$1::jsonb->>'department'", args=b))
  ignore(db("select to_jsonb(bridge.revoke_console_binding($1::jsonb->>'subject',$1::jsonb->>'department'))", args=b))
  let personnelManaged = db("select to_jsonb(exists(select 1 from bridge.personnel p where p.subject=$1::jsonb->>'subject' and p.token_encrypted is not null))", args={ "subject": subject }) == Json::boolean(true)
  if personnelManaged { personnel_sync_all_bindings(subject) }
  event(s(a, "subject"), s(target, "id"), "org.assignment.delete", details={ "subject": subject, "department": department })
  org_roles(a)
}

///|
fn public_middleware(row : Json) -> Json {
  {
    "id": s(row, "id"), "kind": s(row, "kind"), "provider": s(row, "provider"),
    "url": s(row, "url"), "model": s(row, "model"), "username": s(row, "username"),
    "settings": get(row, "settings"), "enabled": flag(row, "enabled"),
    "secretConfigured": get(row, "secret_encrypted") != @json.null,
    "health": s(row, "health"), "healthError": s(row, "health_error"), "updated": s(row, "updated"),
  }
}

///|
fn middleware_list(a : Json) -> Json raise {
  enterprise_admin(a)
  let rows = arr(db("select coalesce(jsonb_agg(to_jsonb(m) order by kind,id),'[]') from bridge.middleware_configs m"))
  Json::array(rows.map(public_middleware))
}

///|
fn save_middleware(a : Json, b : Json) -> Json raise {
  enterprise_admin(a)
  exact(b, ["id", "kind", "provider", "url", "model", "username", "secret", "settings", "enabled"])
  let kind = required(b, "kind", limit=40)
  check(kind.length() >= 2 && kind.length() <= 40 && !kind.contains(" ") && !kind.contains("/") && !kind.contains("\\") && !kind.contains("\u0000"), 422, "MIDDLEWARE_KIND_INVALID")
  ignore(required(b, "provider", limit=60))
  let url = required(b, "url", limit=1000)
  check(!url.contains("@") && !url.contains("#") && !url.contains("\u0000"), 422, "MIDDLEWARE_URL_INVALID")
  if kind == "embedding" {
    check(valid_model_url(url, "openai-compatible"), 422, "MIDDLEWARE_URL_INVALID")
  } else {
    let schemes = match kind {
      "postgresql" => ["postgresql://", "postgres://"]
      "mysql" => ["mysql://"]
      "mongodb" => ["mongodb://"]
      "redis" => ["redis://", "rediss://"]
      "rabbitmq" => ["amqp://", "amqps://"]
      "kafka" => ["kafka://"]
      "zookeeper" => ["zookeeper://"]
      "etcd" => ["etcd://", "http://", "https://"]
      _ => ["http://", "https://"]
    }
    check(schemes.iter().any(scheme => url.has_prefix(scheme)), 422, "MIDDLEWARE_URL_INVALID")
    if env("MB_MODE") == "production" {
      let secure = match kind {
        "redis" => url.has_prefix("rediss://")
        "rabbitmq" => url.has_prefix("amqps://")
        "etcd" => url.has_prefix("https://") || url.has_prefix("etcd://")
        _ => url.has_prefix("https://") || !url.has_prefix("http://")
      }
      check(secure, 422, "MIDDLEWARE_TLS_REQUIRED")
    }
  }
  if kind == "embedding" { ignore(required(b, "model", limit=190)) }
  check(get(b, "settings") is Object(_), 422, "MIDDLEWARE_SETTINGS_INVALID")
  check(get(b, "enabled") is True || get(b, "enabled") is False, 422, "INVALID_CONTROL")
  let id = if s(b, "id").is_empty() { kind + "-" + uuid() } else { s(b, "id") }
  let old = if s(b, "id").is_empty() { @json.null } else { db("select to_jsonb(m) from bridge.middleware_configs m where id=$1::jsonb->>'id'", args={ "id": id }) }
  let secret = s(b, "secret")
  check(secret.length() <= 4096, 422, "MIDDLEWARE_SECRET_LIMIT")
  let configKey = model_config_key()
  if !secret.is_empty() { check(configKey.length() >= 32, 503, "MODEL_CONFIG_KEY_REQUIRED") }
  let args = join(b, { "id": id, "key": configKey })
  if old != @json.null {
    let encrypted = if !secret.is_empty() { "public.pgp_sym_encrypt($1::jsonb->>'secret',$1::jsonb->>'key')" } else { "secret_encrypted" }
    ignore(db(
      "update bridge.middleware_configs set kind=$1::jsonb->>'kind',provider=$1::jsonb->>'provider',url=$1::jsonb->>'url',model=$1::jsonb->>'model',username=$1::jsonb->>'username',secret_encrypted=" + encrypted + ",settings=$1::jsonb->'settings',enabled=($1::jsonb->>'enabled')::boolean,health='configured',health_error='',updated=now() where id=$1::jsonb->>'id'",
      args~,
    ))
  } else {
    let encrypted = if secret.is_empty() { "null" } else { "public.pgp_sym_encrypt($1::jsonb->>'secret',$1::jsonb->>'key')" }
    ignore(db(
      "insert into bridge.middleware_configs(id,kind,provider,url,model,username,secret_encrypted,settings,enabled,health) select $1::jsonb->>'id',$1::jsonb->>'kind',$1::jsonb->>'provider',$1::jsonb->>'url',$1::jsonb->>'model',$1::jsonb->>'username'," + encrypted + ",$1::jsonb->'settings',($1::jsonb->>'enabled')::boolean,'configured'",
      args~,
    ))
  }
  event(s(a, "subject"), id, "middleware.save", details={ "kind": kind, "provider": s(b, "provider"), "enabled": flag(b, "enabled") })
  middleware_list(a)
}

///|
fn delete_middleware(a : Json, b : Json) -> Json raise {
  enterprise_admin(a)
  exact(b, ["id"])
  let id = required(b, "id")
  ignore(db("delete from bridge.middleware_configs where id=$1::jsonb->>'id'", args={ "id": id }))
  event(s(a, "subject"), id, "middleware.delete")
  middleware_list(a)
}

///|
fn embedding_config(configId~ : String = "") -> Json raise {
  if configId == "local" { return @json.null }
  if configId.is_empty() {
    return db(
      "select jsonb_build_object('id',id,'provider',provider,'url',url,'model',model,'token',case when secret_encrypted is null then '' else public.pgp_sym_decrypt(secret_encrypted,$1::jsonb->>'key') end) from bridge.middleware_configs where kind='embedding' and enabled order by updated desc limit 1",
      args={ "key": model_config_key() },
    )
  }
  db(
    "select jsonb_build_object('id',id,'provider',provider,'url',url,'model',model,'token',case when secret_encrypted is null then '' else public.pgp_sym_decrypt(secret_encrypted,$1::jsonb->>'key') end) from bridge.middleware_configs where kind='embedding' and enabled and id=$1::jsonb->>'id' limit 1",
    args={ "id": configId, "key": model_config_key() },
  )
}

///|
fn tcp_endpoint(url : String, defaultPort : Int32) -> (String, String, Int32) raise {
  let scheme = url.split("://").to_array()
  check(scheme.length() == 2, 422, "MIDDLEWARE_URL_INVALID")
  let path = scheme[1].split("/").to_array()
  let hostPort = path[0].split(":").to_array()
  check(!hostPort[0].is_empty(), 422, "MIDDLEWARE_URL_INVALID")
  let port = if hostPort.length() > 1 { @string.parse_int(hostPort[1]) } else { defaultPort }
  (scheme[0].to_owned(), hostPort[0].to_owned(), port)
}

///|
async fn middleware_test(req : @http.RequestHeader, input : Json) -> Json {
  exact(input, ["id"])
  let id = required(input, "id")
  ignore(transaction(() => {
    let a = authenticate(req)
    enterprise_admin(a)
    a
  }))
  let config = db(
    "select jsonb_build_object('kind',kind,'url',url,'model',model,'username',username,'settings',settings,'token',case when secret_encrypted is null then '' else public.pgp_sym_decrypt(secret_encrypted,$1::jsonb->>'key') end) from bridge.middleware_configs where id=$1::jsonb->>'id'",
    args={ "id": id, "key": model_config_key() },
  )
  check(config != @json.null, 404, "MIDDLEWARE_NOT_FOUND")
  let kind = s(config, "kind")
  let healthy = try {
    @async.with_timeout(6000, () => {
      if ["redis", "rabbitmq", "postgresql", "mysql", "mongodb", "kafka", "zookeeper", "etcd"].contains(kind) {
        let defaultPort = match kind {
          "redis" => 6379
          "rabbitmq" => 5672
          "postgresql" => 5432
          "mysql" => 3306
          "mongodb" => 27017
          "kafka" => 9092
          "zookeeper" => 2181
          "etcd" => 2379
          _ => 0
        }
        let (scheme, host, port) = tcp_endpoint(s(config, "url"), defaultPort)
        let candidates = resolve_outbound_candidates(OutboundService, secured_scheme(scheme), host, port.to_uint16())
        let mut connected = false
        for addr in candidates {
          let conn = @socket.Tcp::connect(addr) catch { _ => continue }
          conn.close()
          connected = true
          break
        }
        check(connected, 502, "OUTBOUND_CONNECT_FAILED")
        true
      } else if kind == "embedding" {
        let url = embedding_endpoint(s(config, "url"))
        let proxy = outbound_proxy(OutboundModel, url)
        let conn = @http.post_stream(url, headers={
          "Content-Type": "application/json",
          "Authorization": "Bearer " + s(config, "token"),
        }, proxy~)
        defer conn.close()
        conn.write(@utf8.encode(({ "model": s(config, "model"), "input": ["health"] } : Json).stringify()))
        let response = conn.end_request()
        check(response.code == 200, 502, "MIDDLEWARE_UNHEALTHY")
        let body = conn.read_all()
        let payload = @json.parse(@utf8.decode(body), reject_duplicate_keys=true)
        !arr(get(payload, "data")).is_empty()
      } else if kind == "minio" {
        // Authenticated, side-effect-free bucket HEAD: 200 means bucket and
        // credentials are both valid; 404 means credentials are valid and the
        // bucket will be auto-created on first export; 403 means bad key/denied.
        let region = minio_config_region(config)
        let bucket = minio_config_bucket(config)
        let (code, _) = minio_s3_request(config, region, "HEAD", bucket, "", Default::default(), "")
        code == 200 || code == 404
      } else {
        let suffix = if kind == "qdrant" { "/collections" } else if kind == "nacos" { "/nacos/v1/console/health/readiness" } else { "/" }
        let url = s(config, "url") + suffix
        let proxy = outbound_proxy(OutboundService, url)
        let (response, body) = if kind == "qdrant" && !s(config, "token").is_empty() {
          @http.get(url, headers={ "api-key": s(config, "token") }, proxy~)
        } else {
          @http.get(url, proxy~)
        }
        ignore(body)
        response.code == 200
      }
    })
  } catch {
    _ => false
  }
  transaction(() => {
    let a = authenticate(req)
    enterprise_admin(a)
    let errMsg = if kind == "minio" { "MinIO 连接失败，或 Access Key / Secret Key 无效、存储桶访问被拒绝" } else { "连接或响应校验失败" }
    ignore(db("update bridge.middleware_configs set health=$1::jsonb->>'health',health_error=$1::jsonb->>'error',updated=now() where id=$1::jsonb->>'id'", args={ "id": id, "health": if healthy { "ready" } else { "error" }, "error": if healthy { "" } else { errMsg } }))
    event(s(a, "subject"), id, "middleware.test", details={ "healthy": healthy })
    { "healthy": healthy, "items": middleware_list(a) }
  })
}

///|
fn org_changes(a : Json) -> Json raise {
  console_only(a)
  check(allowed(a, "catalog") || allowed(a, "org.manage"), 403, "ORG_SCOPE_DENIED")
  if allowed(a, "catalog") {
    db("select coalesce(jsonb_agg(to_jsonb(x)),'[]') from (select seq,at,actor,ref,action,details from bridge.events where action like 'org.%' order by seq desc limit 50)x")
  } else {
    db("select coalesce(jsonb_agg(to_jsonb(x)),'[]') from (select seq,at,actor,ref,action,details from bridge.events where action like 'org.%' and (details->>'department')=($1::jsonb->>'department') order by seq desc limit 50)x", args={ "department": s(a, "department") })
  }
}
