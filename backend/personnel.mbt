///| Personnel directory, credential lifecycle and scoped access rules.

///|
fn valid_personnel_subject(subject : String) -> Bool {
  let chars = subject.to_array()
  if chars.length() < 2 || chars.length() > 40 { return false }
  for i in 0..<chars.length() {
    let code = chars[i].to_int()
    let alnum = (code >= 48 && code <= 57) || (code >= 65 && code <= 90) || (code >= 97 && code <= 122)
    if !alnum {
      if i == 0 || !(chars[i] == '.' || chars[i] == '_' || chars[i] == '-') { return false }
    }
  }
  true
}

///|
fn valid_personnel_display_name(name : String) -> Bool {
  let trimmed = name.trim().to_owned()
  trimmed.length() >= 1 && trimmed.length() <= 60 && control_free(trimmed)
}

///|
fn valid_personnel_department(department : String) -> Bool {
  let trimmed = department.trim().to_owned()
  trimmed.length() >= 2 && trimmed.length() <= 60 && control_free(trimmed) && !trimmed.contains("/") && !trimmed.contains("\\")
}

///|
fn personnel_password_strong(password : String) -> Bool {
  if password.length() < 8 || password.length() > 128 || !control_free(password) { return false }
  let mut hasLetter = false
  let mut hasDigit = false
  for c in password.to_array() {
    let code = c.to_int()
    if (code >= 65 && code <= 90) || (code >= 97 && code <= 122) { hasLetter = true }
    if code >= 48 && code <= 57 { hasDigit = true }
  }
  hasLetter && hasDigit
}

///|
/// Pure authorization decision for touching an existing person or creating one.
/// Returns (allowed, errorCode). Department managers can never cross department
/// boundaries, never modify privileged/catalog accounts, and nobody can disable
/// the built-in root admin or disable their own active session account.
fn personnel_touch_decision(
  isFullAdmin : Bool,
  managerDept : String,
  targetDept : String,
  targetSubject : String,
  targetPrivileged : Bool,
  nextStatus : String,
  selfSubject : String,
) -> (Bool, String) {
  if nextStatus == "disabled" && targetSubject == "admin" {
    return (false, "PERSONNEL_PROTECTED_ACCOUNT")
  }
  if nextStatus == "disabled" && targetSubject == selfSubject {
    return (false, "PERSONNEL_SELF_DISABLE")
  }
  if isFullAdmin { return (true, "") }
  if targetDept != managerDept {
    return (false, "PERSONNEL_SCOPE_DENIED")
  }
  if targetPrivileged || targetSubject == "admin" {
    return (false, "PERSONNEL_ADMIN_PROTECTED")
  }
  (true, "")
}

///|
fn personnel_is_full_admin(a : Json) -> Bool {
  allowed(a, "catalog")
}

fn personnel_can_access_page(a : Json) -> Bool {
  s(a, "client") == "console" && (allowed(a, "catalog") || allowed(a, "org.manage"))
}

fn personnel_require_page(a : Json) -> Unit raise {
  console_only(a)
  check(personnel_can_access_page(a), 403, "ORG_SCOPE_DENIED")
}

///|
/// Pure helper: role closure scopes all delegable by an actor with `allow`.
fn personnel_role_delegable(
  closure : Json,
  isFullAdmin : Bool,
  allow : (String) -> Bool,
) -> Bool {
  if !role_within_delegation(closure, allow) { return false }
  if !isFullAdmin && strings(get(closure, "scopes")).contains("catalog") {
    return false
  }
  true
}

///|
fn personnel_assignable_roles(a : Json, allRoles : Array[Json]) -> Array[Json] {
  let isFull = personnel_is_full_admin(a)
  let out : Array[Json] = []
  for role in allRoles {
    let id = s(role, "id")
    if id.is_empty() || s(role, "status") != "active" { continue }
    let closure = try { role_closure(allRoles, id) } catch { _ => @json.null }
    if closure == @json.null { continue }
    if personnel_role_delegable(closure, isFull, scope => allowed(a, scope)) {
      out.push({ "id": id, "name": s(role, "name"), "level": n(role, "level") })
    }
  }
  out
}

fn personnel_all_roles() -> Array[Json] raise {
  arr(db("select coalesce(jsonb_agg(to_jsonb(r) order by level,name),'[]') from bridge.org_roles r"))
}

fn personnel_closure_for(roles : Array[Json], roleId : String) -> Json raise {
  ignore(assignable_role(roles, roleId))
  role_closure(roles, roleId)
}

///|
/// Pure privilege predicate: root admin or any assignment whose role closure
/// carries `catalog` (system configuration administration).
fn personnel_privileged_from_assignments(
  roles : Array[Json],
  assignments : Array[Json],
  subject : String,
) -> Bool {
  if subject == "admin" { return true }
  for row in assignments {
    if s(row, "subject") != subject { continue }
    let closure = try { role_closure(roles, s(row, "role_id")) } catch { _ => @json.null }
    if closure != @json.null && strings(get(closure, "scopes")).contains("catalog") {
      return true
    }
  }
  false
}

fn personnel_privileged_subjects() -> Array[String] raise {
  let roles = personnel_all_roles()
  let allAssignments = arr(db("select coalesce(jsonb_agg(to_jsonb(a)),'[]') from bridge.org_assignments a"))
  let subjects = arr(db("select coalesce(jsonb_agg(distinct s.subject),'[]'::jsonb) from bridge.org_assignments s"))
  let out : Array[String] = ["admin"]
  for row in subjects {
    let subject = str(row)
    if !out.contains(subject) && personnel_privileged_from_assignments(roles, allAssignments, subject) {
      out.push(subject)
    }
  }
  let bindingSubs = arr(db("select coalesce(jsonb_agg(s.subject),'[]'::jsonb) from (select distinct subject from bridge.bindings where client='console' and agent='' and ('catalog'=any(person_scopes) or 'catalog'=any(client_scopes))) s"))
  for row in bindingSubs {
    let subject = str(row)
    if !out.contains(subject) { out.push(subject) }
  }
  out
}

fn personnel_target_privileged(subject : String) -> Bool raise {
  personnel_privileged_subjects().contains(subject)
}

fn personnel_manageable_departments(a : Json) -> Json raise {
  if personnel_is_full_admin(a) {
    return db("select coalesce(jsonb_agg(d order by d),'[]'::jsonb) from (select distinct department as d from bridge.personnel union select distinct department from bridge.org_assignments union select distinct department from bridge.bindings where client='console') t")
  }
  let one : Array[Json] = [s(a, "department")]
  Json::array(one)
}

///|
/// Sync one department console binding from role closure for a personnel row,
/// using its stored encrypted login token (token plaintext never in SQL args).
fn personnel_sync_all_bindings(subject : String) -> Unit raise {
  let assignments = arr(db("select coalesce(jsonb_agg(to_jsonb(a)),'[]') from bridge.org_assignments a where a.subject=$1::jsonb->>'subject'", args={ "subject": subject }))
  for item in assignments {
    ignore(db("select to_jsonb(bridge.personnel_upsert_console_binding($1::jsonb->>'subject',$1::jsonb->>'department'))", args={ "subject": subject, "department": s(item, "department") }))
  }
  ignore(db("select to_jsonb(bridge.personnel_sync_console_state($1::jsonb->>'subject'))", args={ "subject": subject }))
}

fn personnel_query_int(params : Map[String, String], key : String, fallback : Int32) -> Int32 raise {
  match params.get(key) {
    None => fallback
    Some(text) => {
      let ok = !text.is_empty() && text.length() <= 8 && text.iter().all(c => c >= '0' && c <= '9')
      check(ok, 422, "PERSONNEL_QUERY_INVALID")
      @string.parse_int(text) catch { _ => fallback }
    }
  }
}

fn personnel_list(a : Json, query~ : String = "") -> Json raise {
  personnel_require_page(a)
  check(query.length() <= 1024, 422, "PERSONNEL_QUERY_INVALID")
  let params = report_query_map(query)
  for key, _ in params {
    check(["q", "department", "status", "roleId", "page", "pageSize"].contains(key), 422, "PERSONNEL_QUERY_INVALID")
  }
  let isFull = personnel_is_full_admin(a)
  let q = params.get("q").unwrap_or("").trim().to_owned()
  check(q.length() <= 80, 422, "PERSONNEL_QUERY_INVALID")
  let statusFilter = params.get("status").unwrap_or("")
  check(["", "active", "disabled"].contains(statusFilter), 422, "PERSONNEL_QUERY_INVALID")
  let deptFilter = if isFull { params.get("department").unwrap_or("") } else { "" }
  let roleFilter = params.get("roleId").unwrap_or("")
  let requestedSize = personnel_query_int(params, "pageSize", 10)
  let pageSize = if requestedSize <= 0 { 10 } else if requestedSize > 50 { 50 } else { requestedSize }
  let rawPage = personnel_query_int(params, "page", 1)

  let scopeOnly = "(($1::jsonb->>'allScope')::boolean or p.department=$1::jsonb->>'scopeDept')"
  let pred = scopeOnly +
    " and ($1::jsonb->>'q'='' or lower(p.display_name) like '%'||lower($1::jsonb->>'q')||'%' or lower(p.subject) like '%'||lower($1::jsonb->>'q')||'%')" +
    " and ($1::jsonb->>'department'='' or p.department=$1::jsonb->>'department')" +
    " and ($1::jsonb->>'status'='' or p.status=$1::jsonb->>'status')" +
    " and ($1::jsonb->>'roleId'='' or oa.role_id=$1::jsonb->>'roleId')"
  let fromJoin = " from bridge.personnel p left join bridge.org_assignments oa on oa.subject=p.subject and oa.department=p.department left join bridge.org_roles r on r.id=oa.role_id left join lateral (select bb.person_scopes from bridge.bindings bb where bb.subject=p.subject and bb.department=p.department and bb.client='console' and bb.agent='' and bb.active order by bb.valid_until desc limit 1) b2 on true where "
  let args : Json = {
    "allScope": isFull,
    "scopeDept": s(a, "department"),
    "q": q,
    "department": deptFilter,
    "status": statusFilter,
    "roleId": roleFilter,
    "pageSize": pageSize,
    "offset": 0,
  }
  let totalRow = db("select jsonb_build_object('n',count(*))" + fromJoin + pred, args=args)
  let total = n(totalRow, "n")
  let pageCount = if total <= 0 { 1 } else { (total + pageSize - 1) / pageSize }
  let page = if rawPage <= 0 { 1 } else if rawPage > pageCount { pageCount } else { rawPage }
  let offset = (page - 1) * pageSize
  let pageArgs = join(args, { "offset": offset })
  let rawItems = arr(db(
    "select coalesce(jsonb_agg((to_jsonb(t)-'sort_name') order by t.sort_name,t.subject),'[]'::jsonb) from (select p.subject,p.display_name as \"displayName\",p.department,p.status,coalesce(oa.role_id,'') as \"roleId\",coalesce(nullif(r.name,''),case when 'catalog'=any(coalesce(b2.person_scopes,'{}'::text[])) then '系统管理员' when 'approve'=any(coalesce(b2.person_scopes,'{}'::text[])) then '复核审批员' when coalesce(array_length(b2.person_scopes,1),0)>0 then '企业业务员' else '未分配角色' end) as \"roleName\",(select count(*)::int from bridge.org_assignments c where c.subject=p.subject) as \"assignmentCount\",coalesce(p.last_login::text,'') as \"lastLogin\",p.created::text as created,p.updated::text as updated,lower(p.display_name) as sort_name" +
    fromJoin + pred + " order by lower(p.display_name),p.subject limit ($1::jsonb->>'pageSize')::int offset ($1::jsonb->>'offset')::int) t",
    args=pageArgs,
  ))
  let privilegedSubs = personnel_privileged_subjects()
  let selfSubject = s(a, "subject")
  let managerDept = s(a, "department")
  let items : Array[Json] = []
  for row in rawItems {
    let subject = s(row, "subject")
    let dept = s(row, "department")
    let privileged = privilegedSubs.contains(subject)
    let canEdit = personnel_touch_decision(isFull, managerDept, dept, subject, privileged, s(row, "status"), selfSubject).0
    let canDisable = personnel_touch_decision(isFull, managerDept, dept, subject, privileged, "disabled", selfSubject).0
    items.push(join(row, {
      "privileged": privileged,
      "canEdit": canEdit,
      "canDisable": canDisable,
    }))
  }
  let summaryRow = db("select jsonb_build_object('total',count(*),'active',count(*) filter (where p.status='active'),'disabled',count(*) filter (where p.status='disabled'),'departments',count(distinct p.department)) from bridge.personnel p where " + scopeOnly, args={ "allScope": isFull, "scopeDept": managerDept })
  let roles = personnel_all_roles()
  {
    "items": Json::array(items),
    "total": total,
    "page": page,
    "pageSize": pageSize,
    "pageCount": pageCount,
    "summary": summaryRow,
    "departments": personnel_manageable_departments(a),
    "assignableRoles": personnel_assignable_roles(a, roles),
    "scope": if isFull { "all" } else { "department" },
    "selfSubject": selfSubject,
  }
}

fn personnel_login_candidate(username : String, password : String) -> Json raise {
  db(
    "select jsonb_build_object('subject',p.subject,'department',p.department,'status',p.status,'hasPassword',(p.password_hash is not null and length(p.password_hash)>10),'passwordOk',(case when p.password_hash is not null and length(p.password_hash)>10 then public.crypt($1::jsonb->>'password',p.password_hash)=p.password_hash else false end)) from bridge.personnel p where lower(p.subject)=lower($1::jsonb->>'subject') limit 1",
    args={ "subject": username, "password": password },
  )
}

///|
/// Return the stable login token for a personnel row, creating and persisting an
/// encrypted copy on first use. Conditional write avoids concurrent overwrite.
fn personnel_login_token(subject : String) -> String raise {
  let key = model_config_key()
  let existing = db("select to_jsonb(public.pgp_sym_decrypt(p.token_encrypted,$1::jsonb->>'key')) from bridge.personnel p where p.subject=$1::jsonb->>'subject' and p.token_encrypted is not null", args={ "subject": subject, "key": key })
  let current = str(existing)
  if current.length() >= 32 { return current }
  let candidate = "mbp_" + uuid() + uuid()
  ignore(db("update bridge.personnel set token_hash=sha256(convert_to($1::jsonb->>'tok','UTF8')),token_encrypted=public.pgp_sym_encrypt($1::jsonb->>'tok',$1::jsonb->>'key'),updated=now() where subject=$1::jsonb->>'subject' and token_encrypted is null", args={ "subject": subject, "tok": candidate, "key": key }))
  let finalToken = str(db("select to_jsonb(public.pgp_sym_decrypt(p.token_encrypted,$1::jsonb->>'key')) from bridge.personnel p where p.subject=$1::jsonb->>'subject' and p.token_encrypted is not null", args={ "subject": subject, "key": key }))
  check(finalToken.length() >= 32, 500, "PERSONNEL_TOKEN_INIT_FAILED")
  finalToken
}

///|
fn personnel_save(a : Json, b : Json) -> Json raise {
  personnel_require_page(a)
  exact(b, ["subject", "displayName", "department", "roleId", "password", "status"])
  let subject = s(b, "subject").trim().to_lower().to_owned()
  check(valid_personnel_subject(subject), 422, "PERSONNEL_SUBJECT_INVALID")
  let displayName = s(b, "displayName").trim().to_owned()
  check(valid_personnel_display_name(displayName), 422, "PERSONNEL_NAME_INVALID")
  let department = s(b, "department").trim().to_owned()
  check(valid_personnel_department(department), 422, "PERSONNEL_DEPT_INVALID")
  let roleId = s(b, "roleId").trim().to_owned()
  check(!roleId.is_empty(), 422, "ROLE_PARENT_INVALID")
  let rawStatus = s(b, "status")
  let nextStatus = if rawStatus.is_empty() { "active" } else { rawStatus }
  check(["active", "disabled"].contains(nextStatus), 422, "PERSONNEL_STATUS_INVALID")
  let password = s(b, "password")
  if !password.is_empty() {
    check(personnel_password_strong(password), 422, "PERSONNEL_PASSWORD_INVALID")
  }

  let isFull = personnel_is_full_admin(a)
  let selfSubject = s(a, "subject")
  let managerDept = s(a, "department")
  let existing = db("select jsonb_build_object('department',department,'status',status) from bridge.personnel where subject=$1::jsonb->>'subject'", args={ "subject": subject })
  let isCreate = existing == @json.null

  if isCreate {
    check(subject != "admin", 422, "PERSONNEL_PROTECTED_ACCOUNT")
    check(!local_demo() || !password.is_empty(), 422, "PERSONNEL_PASSWORD_INVALID")
    let hasBinding = db("select to_jsonb(exists(select 1 from bridge.bindings b where b.subject=$1::jsonb->>'subject'))", args={ "subject": subject })
    check(hasBinding != Json::boolean(true), 422, "PERSONNEL_SUBJECT_EXISTS")
  }
  let privileged = personnel_target_privileged(subject)
  if !isCreate {
    let oldDept = s(existing, "department")
    let oldDecision = personnel_touch_decision(isFull, managerDept, oldDept, subject, privileged, "active", selfSubject)
    check(oldDecision.0, 403, oldDecision.1)
  }
  let newDecision = personnel_touch_decision(isFull, managerDept, department, subject, privileged, nextStatus, selfSubject)
  check(newDecision.0, 403, newDecision.1)

  let roles = personnel_all_roles()
  let closure = personnel_closure_for(roles, roleId)
  check(
    personnel_role_delegable(closure, isFull, scope => allowed(a, scope)),
    403,
    "ROLE_GRANT_EXCEEDS_MANAGER",
  )
  if subject == "admin" {
    check(strings(get(closure, "scopes")).contains("catalog"), 422, "PERSONNEL_PROTECTED_ACCOUNT")
  }

  let token = "mbp_" + uuid() + uuid()
  let key = model_config_key()
  if isCreate {
    ignore(db(
      "insert into bridge.personnel(subject,display_name,department,password_hash,token_hash,token_encrypted,status,created_by) values($1::jsonb->>'subject',$1::jsonb->>'displayName',$1::jsonb->>'department',case when $1::jsonb->>'password'='' then '' else public.crypt($1::jsonb->>'password',public.gen_salt('bf')) end,sha256(convert_to($1::jsonb->>'tok','UTF8')),public.pgp_sym_encrypt($1::jsonb->>'tok',$1::jsonb->>'key'),$1::jsonb->>'status',$1::jsonb->>'actor')",
      args={
        "subject": subject, "displayName": displayName, "department": department,
        "password": password, "tok": token, "key": key, "status": nextStatus, "actor": selfSubject,
      },
    ))
  } else if password.is_empty() {
    ignore(db(
      "update bridge.personnel set display_name=$1::jsonb->>'displayName',department=$1::jsonb->>'department',status=$1::jsonb->>'status',updated=now() where subject=$1::jsonb->>'subject'",
      args={ "subject": subject, "displayName": displayName, "department": department, "status": nextStatus },
    ))
  } else {
    // Password change rotates login token so all previously issued sessions stop.
    ignore(db(
      "update bridge.personnel set display_name=$1::jsonb->>'displayName',department=$1::jsonb->>'department',status=$1::jsonb->>'status',password_hash=public.crypt($1::jsonb->>'password',public.gen_salt('bf')),token_hash=sha256(convert_to($1::jsonb->>'tok','UTF8')),token_encrypted=public.pgp_sym_encrypt($1::jsonb->>'tok',$1::jsonb->>'key'),updated=now() where subject=$1::jsonb->>'subject'",
      args={
        "subject": subject, "displayName": displayName, "department": department,
        "status": nextStatus, "password": password, "tok": token, "key": key,
      },
    ))
  }

  // Upsert primary department role assignment, then remove old primary assignment
  // when full admin moves a person to a different primary department.
  ignore(db(
    "insert into bridge.org_assignments(subject,department,role_id,updated_by) values($1::jsonb->>'subject',$1::jsonb->>'department',$1::jsonb->>'roleId',$1::jsonb->>'actor') on conflict(subject,department) do update set role_id=excluded.role_id,updated_by=excluded.updated_by,updated=now()",
    args={ "subject": subject, "department": department, "roleId": roleId, "actor": selfSubject },
  ))
  if !isCreate && s(existing, "department") != department {
    let oldDept = s(existing, "department")
    ignore(db("delete from bridge.org_assignments where subject=$1::jsonb->>'subject' and department=$1::jsonb->>'oldDept'", args={ "subject": subject, "oldDept": oldDept }))
  }
  personnel_sync_all_bindings(subject)
  let action = if isCreate { "org.personnel.create" } else { "org.personnel.update" }
  event(selfSubject, subject, action, details={
    "subject": subject,
    "displayName": displayName,
    "department": department,
    "roleId": roleId,
    "status": nextStatus,
    "passwordChanged": !password.is_empty(),
  })
  {
    "ok": true,
    "subject": subject,
    "displayName": displayName,
    "department": department,
    "status": nextStatus,
  }
}
