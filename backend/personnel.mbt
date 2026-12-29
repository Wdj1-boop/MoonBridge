///| Personnel directory, credential lifecycle and scoped access rules.

///|
fn valid_personnel_subject(subject : String) -> Bool {
  let trimmed = subject.trim().to_owned()
  let chars = trimmed.to_array()
  if trimmed != subject || chars.length() < 2 || chars.length() > 128 {
    return false
  }
  if !control_free(trimmed) || trimmed.contains(" ") {
    return false
  }
  let first = chars[0].to_int()
  (first >= 48 && first <= 57) ||
  (first >= 65 && first <= 90) ||
  (first >= 97 && first <= 122)
}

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
  isRootAdmin : Bool,
  canManageCrossDepartment : Bool,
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
  if isRootAdmin {
    return (true, "")
  }
  // `catalog` is a business configuration scope, not the built-in root identity.
  // Configuration administrators may manage ordinary people across departments,
  // but may never touch root or any account that is privileged through a current
  // role/binding. Department managers are additionally restricted to their dept.
  if targetSubject == "admin" || targetPrivileged {
    return (false, "PERSONNEL_ADMIN_PROTECTED")
  }
  if canManageCrossDepartment || targetDept == managerDept {
    return (true, "")
  }
  (false, "PERSONNEL_SCOPE_DENIED")
}

fn personnel_is_full_admin(a : Json) -> Bool {
  system_admin(a)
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
  isRootAdmin : Bool,
  allow : (String) -> Bool,
) -> Bool {
  if !role_within_delegation(closure, allow) { return false }
  if !isRootAdmin &&
    (strings(get(closure, "scopes")).contains("catalog") ||
    strings(get(closure, "denied")).contains("catalog")) {
    return false
  }
  true
}

fn personnel_assignable_roles(a : Json, allRoles : Array[Json]) -> Array[Json] {
  let isRootAdmin = personnel_is_full_admin(a)
  let roleById = role_index(allRoles)
  let out : Array[Json] = []
  for role in allRoles {
    let id = s(role, "id")
    if id.is_empty() || s(role, "status") != "active" { continue }
    let closure = try {
      role_closure_indexed(roleById, id)
    } catch {
      _ => @json.null
    }
    if closure == @json.null { continue }
    if personnel_role_delegable(closure, isRootAdmin, scope => allowed(a, scope)) {
      out.push({ "id": id, "name": s(role, "name"), "level": n(role, "level") })
    }
  }
  out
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
  let roleById = role_index(roles)
  let cache : Map[String, Bool] = Map([])
  for row in assignments {
    if s(row, "subject") != subject { continue }
    if personnel_role_privileged(roleById, s(row, "role_id"), cache) {
      return true
    }
  }
  false
}

fn personnel_role_privileged(
  roleById : Map[String, Json],
  roleId : String,
  cache : Map[String, Bool],
) -> Bool {
  match cache.get(roleId) {
    Some(value) => value
    None => {
      let privileged = try {
        let closure = role_closure_indexed(roleById, roleId)
        strings(get(closure, "scopes")).contains("catalog")
      } catch {
        _ => false
      }
      cache[roleId] = privileged
      privileged
    }
  }
}

fn personnel_privileged_from_rows(
  subject : String,
  roles : Array[Json],
  assignments : Array[Json],
  bindingPrivileged : Bool,
) -> Bool {
  if subject == "admin" || bindingPrivileged { return true }
  personnel_privileged_from_assignments(roles, assignments, subject)
}

fn personnel_privileged_subjects_from(
  roles : Array[Json],
  assignments : Array[Json],
  bindingSubjects : Array[String],
) -> Array[String] {
  let roleById = role_index(roles)
  let cache : Map[String, Bool] = Map([])
  let subjectRoles : Map[String, Array[String]] = Map([])
  let subjectOrder : Array[String] = []
  for row in assignments {
    let subject = s(row, "subject")
    match subjectRoles.get(subject) {
      Some(ids) => ids.push(s(row, "role_id"))
      None => {
        let ids : Array[String] = [s(row, "role_id")]
        subjectRoles[subject] = ids
        subjectOrder.push(subject)
      }
    }
  }
  let out : Array[String] = ["admin"]
  let seen : Map[String, Bool] = Map([])
  seen["admin"] = true
  for subject in subjectOrder {
    if seen.contains(subject) { continue }
    for roleId in subjectRoles.get(subject).unwrap_or([]) {
      if personnel_role_privileged(roleById, roleId, cache) {
        out.push(subject)
        seen[subject] = true
        break
      }
    }
  }
  for subject in bindingSubjects {
    if !seen.contains(subject) {
      out.push(subject)
      seen[subject] = true
    }
  }
  out
}

fn personnel_target_privileged_sql() -> String {
  "select jsonb_build_object('roles',coalesce((select jsonb_agg(to_jsonb(r)) from bridge.org_roles r),'[]'::jsonb),'assignments',coalesce((select jsonb_agg(to_jsonb(a)) from bridge.org_assignments a where a.subject=$1::jsonb->>'subject'),'[]'::jsonb),'binding',exists(select 1 from bridge.bindings b where b.subject=$1::jsonb->>'subject' and b.client='console' and b.agent='' and b.active and b.valid_until>clock_timestamp() and ('catalog'=any(b.person_scopes) or 'catalog'=any(b.client_scopes))))"
}

fn personnel_target_privileged(subject : String) -> Bool raise {
  if subject == "admin" { return true }
  let row = db(personnel_target_privileged_sql(), args={ "subject": subject })
  personnel_privileged_from_rows(
    subject,
    arr(get(row, "roles")),
    arr(get(row, "assignments")),
    flag(row, "binding"),
  )
}

priv struct PersonnelSavePrecheck {
  existing : Json
  isCreate : Bool
  hasBinding : Bool
  privileged : Bool
  roles : Array[Json]
}

///|
/// One read-only statement returns every save pre-check input: the existing
/// personnel row (or JSON null), all roles ordered by level/name, the target
/// subject's assignments, and one aggregate over the target's bindings for the
/// binding-existence and privileged-binding checks. The previous implementation
/// issued four round trips (create) or three (update) and scanned
/// `bridge.org_roles` twice.
fn personnel_save_precheck_sql() -> String {
  "select jsonb_build_object('existing',coalesce((select jsonb_build_object('department',department,'status',status) from bridge.personnel where subject=$1::jsonb->>'subject'),'null'::jsonb),'roles',coalesce((select jsonb_agg(to_jsonb(r) order by r.level,r.name) from bridge.org_roles r),'[]'::jsonb),'assignments',coalesce((select jsonb_agg(to_jsonb(a)) from bridge.org_assignments a where a.subject=$1::jsonb->>'subject'),'[]'::jsonb),'bindings',(select jsonb_build_object('any',count(*) filter (where b.client='console' and b.agent='')>0,'privileged',coalesce(bool_or(b.client='console' and b.agent='' and b.active and b.valid_until>clock_timestamp() and ('catalog'=any(b.person_scopes) or 'catalog'=any(b.client_scopes))),false)) from bridge.bindings b where b.subject=$1::jsonb->>'subject'))"
}

fn personnel_save_precheck(subject : String, row : Json) -> PersonnelSavePrecheck {
  let existing = get(row, "existing")
  let bindings = get(row, "bindings")
  let roles = arr(get(row, "roles"))
  {
    existing: existing,
    isCreate: existing == @json.null,
    hasBinding: flag(bindings, "any"),
    privileged: personnel_privileged_from_rows(
      subject,
      roles,
      arr(get(row, "assignments")),
      flag(bindings, "privileged"),
    ),
    roles: roles,
  }
}

///|
/// Sync one department console binding from role closure for a personnel row,
/// using its stored encrypted login token (token plaintext never in SQL args).
fn personnel_sync_all_bindings(subject : String) -> Unit raise {
  // Keep the per-department SECURITY DEFINER checks, but execute them in one
  // set-based statement instead of one database round trip per department.
  ignore(db(
    "select coalesce(jsonb_agg(bridge.personnel_upsert_console_binding($1::jsonb->>'subject',a.department)),'[]'::jsonb) from bridge.org_assignments a where a.subject=$1::jsonb->>'subject'",
    args={ "subject": subject },
  ))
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

///|
fn personnel_list_scope_predicate() -> String {
  "(($1::jsonb->>'allScope')::boolean or p.department=$1::jsonb->>'scopeDept')"
}

///|
fn personnel_list_filter_predicate() -> String {
  "($1::jsonb->>'q'='' or lower(p.display_name) like '%'||lower($1::jsonb->>'q')||'%' or lower(p.subject) like '%'||lower($1::jsonb->>'q')||'%')" +
  " and ($1::jsonb->>'department'='' or p.department=$1::jsonb->>'department')" +
  " and ($1::jsonb->>'status'='' or p.status=$1::jsonb->>'status')" +
  " and ($1::jsonb->>'roleId'='' or oa.role_id=$1::jsonb->>'roleId')"
}

///|
fn personnel_list_from_join() -> String {
  " from bridge.personnel p left join bridge.org_assignments oa on oa.subject=p.subject and oa.department=p.department left join bridge.org_roles r on r.id=oa.role_id left join lateral (select bb.person_scopes from bridge.bindings bb where bb.subject=p.subject and bb.department=p.department and bb.client='console' and bb.agent='' and bb.active order by bb.valid_until desc limit 1) b2 on true where "
}

///|
/// Page clamping shared by the SQL window and the response envelope: a total
/// of zero still reports page 1, and an out-of-range page stays on the last
/// page instead of returning an empty page.
fn personnel_list_page_window(
  total : Int32,
  rawPage : Int32,
  pageSize : Int32,
) -> (Int32, Int32) {
  let pageCount = if total <= 0 { 1 } else { (total + pageSize - 1) / pageSize }
  let page = if rawPage <= 0 { 1 } else if rawPage > pageCount { pageCount } else { rawPage }
  (page, pageCount)
}

///|
/// One statement returns the personnel page, the filtered total, the
/// department summary and the reference data (roles, assignments, privileged
/// bindings and manageable departments). The previous implementation issued up
/// to six round trips: the join/lateral/role scan ran twice for the count and
/// the page, plus separate queries for privileged subjects, the summary, all
/// roles and the department list. The page offset is derived from the same
/// `counts.total` the response reports, so the clamp semantics stay identical.
fn personnel_list_sql(
  fromJoin : String,
  pred : String,
  scopeOnly : String,
) -> String {
  let pageOffset = "((greatest(least(($1::jsonb->>'page')::int,greatest(1,((select total from counts)+($1::jsonb->>'pageSize')::int-1)/($1::jsonb->>'pageSize')::int)),1)-1)*($1::jsonb->>'pageSize')::int)"
  "with filtered as (select p.subject,p.display_name as \"displayName\",p.department,p.status,coalesce(oa.role_id,'') as \"roleId\",coalesce(nullif(r.name,''),case when 'catalog'=any(coalesce(b2.person_scopes,'{}'::text[])) then '系统管理员' when 'approve'=any(coalesce(b2.person_scopes,'{}'::text[])) then '复核审批员' when coalesce(array_length(b2.person_scopes,1),0)>0 then '企业业务员' else '未分配角色' end) as \"roleName\",coalesce(p.last_login::text,'') as \"lastLogin\",p.created::text as created,p.updated::text as updated,lower(p.display_name) as sort_name" +
  fromJoin +
  pred +
  "),counts as (select count(*) as total from filtered),paged as (select f.subject,f.\"displayName\",f.department,f.status,f.\"roleId\",f.\"roleName\",(select count(*)::int from bridge.org_assignments c where c.subject=f.subject) as \"assignmentCount\",f.\"lastLogin\",f.created,f.updated,f.sort_name from filtered f order by f.sort_name,f.subject limit ($1::jsonb->>'pageSize')::int offset " +
  pageOffset +
  "),summary as (select count(*) as total,count(*) filter (where p.status='active') as active,count(*) filter (where p.status='disabled') as disabled,count(distinct p.department) as departments from bridge.personnel p where " +
  scopeOnly +
  ") select jsonb_build_object('rows',coalesce((select jsonb_agg((to_jsonb(pg)-'sort_name') order by pg.sort_name,pg.subject) from paged pg),'[]'::jsonb),'total',(select total from counts),'summary',(select to_jsonb(sm) from summary sm),'roles',coalesce((select jsonb_agg(to_jsonb(r) order by r.level,r.name) from bridge.org_roles r),'[]'::jsonb),'assignments',coalesce((select jsonb_agg(jsonb_build_object('subject',a.subject,'department',a.department,'role_id',a.role_id)) from bridge.org_assignments a),'[]'::jsonb),'bindingSubjects',coalesce((select jsonb_agg(bs.subject order by bs.subject) from (select distinct subject from bridge.bindings where client='console' and agent='' and active and valid_until>clock_timestamp() and ('catalog'=any(person_scopes) or 'catalog'=any(client_scopes))) bs),'[]'::jsonb),'departments',coalesce((select jsonb_agg(d order by d) from (select distinct department as d from bridge.personnel union select distinct department from bridge.org_assignments union select distinct department from bridge.bindings where client='console') dp),'[]'::jsonb))"
}

///|
/// Attach the per-row privilege and editability flags without leaking role or
/// binding fields. Pure so the decision wiring can be regression tested
/// without a database.
fn personnel_list_items(
  rawItems : Array[Json],
  privilegedSubs : Array[String],
  isRootAdmin : Bool,
  canManageCrossDepartment : Bool,
  managerDept : String,
  selfSubject : String,
) -> Array[Json] {
  let items : Array[Json] = []
  for row in rawItems {
    let subject = s(row, "subject")
    let dept = s(row, "department")
    let privileged = privilegedSubs.contains(subject)
    let canEdit = personnel_touch_decision(isRootAdmin, canManageCrossDepartment, managerDept, dept, subject, privileged, s(row, "status"), selfSubject).0
    let canDisable = personnel_touch_decision(isRootAdmin, canManageCrossDepartment, managerDept, dept, subject, privileged, "disabled", selfSubject).0
    items.push(join(row, {
      "privileged": privileged,
      "canEdit": canEdit,
      "canDisable": canDisable,
    }))
  }
  items
}

fn personnel_list(a : Json, query~ : String = "") -> Json raise {
  personnel_require_page(a)
  check(query.length() <= 1024, 422, "PERSONNEL_QUERY_INVALID")
  let params = report_query_map(query)
  for key, _ in params {
    check(["q", "department", "status", "roleId", "page", "pageSize"].contains(key), 422, "PERSONNEL_QUERY_INVALID")
  }
  let isRootAdmin = personnel_is_full_admin(a)
  let canManageCrossDepartment = allowed(a, "catalog")
  let listAllDepartments = isRootAdmin || canManageCrossDepartment
  let q = params.get("q").unwrap_or("").trim().to_owned()
  check(q.length() <= 80, 422, "PERSONNEL_QUERY_INVALID")
  let statusFilter = params.get("status").unwrap_or("")
  check(["", "active", "disabled"].contains(statusFilter), 422, "PERSONNEL_QUERY_INVALID")
  let deptFilter = if listAllDepartments { params.get("department").unwrap_or("") } else { "" }
  let roleFilter = params.get("roleId").unwrap_or("")
  let requestedSize = personnel_query_int(params, "pageSize", 10)
  let pageSize = if requestedSize <= 0 { 10 } else if requestedSize > 50 { 50 } else { requestedSize }
  let rawPage = personnel_query_int(params, "page", 1)

  let scopeOnly = personnel_list_scope_predicate()
  let pred = scopeOnly + " and " + personnel_list_filter_predicate()
  let managerDept = s(a, "department")
  let selfSubject = s(a, "subject")
  let args : Json = {
    "allScope": listAllDepartments,
    "scopeDept": managerDept,
    "q": q,
    "department": deptFilter,
    "status": statusFilter,
    "roleId": roleFilter,
    "pageSize": pageSize,
    "page": rawPage,
  }
  let result = db(
    personnel_list_sql(personnel_list_from_join(), pred, scopeOnly),
    args=args,
  )
  let total = n(result, "total")
  let (page, pageCount) = personnel_list_page_window(total, rawPage, pageSize)
  let roles = arr(get(result, "roles"))
  let privilegedSubs = personnel_privileged_subjects_from(
    roles,
    arr(get(result, "assignments")),
    strings(get(result, "bindingSubjects")),
  )
  let items = personnel_list_items(
    arr(get(result, "rows")),
    privilegedSubs,
    isRootAdmin,
    canManageCrossDepartment,
    managerDept,
    selfSubject,
  )
  let departments = if listAllDepartments {
    get(result, "departments")
  } else {
    let one : Array[Json] = [s(a, "department")]
    Json::array(one)
  }
  {
    "items": Json::array(items),
    "total": total,
    "page": page,
    "pageSize": pageSize,
    "pageCount": pageCount,
    "summary": get(result, "summary"),
    "departments": departments,
    "assignableRoles": personnel_assignable_roles(a, roles),
    "scope": if listAllDepartments { "all" } else { "department" },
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
  let subject = s(b, "subject").trim().to_owned()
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
  check(password.is_empty() || local_demo(), 422, "PERSONNEL_PASSWORD_SSO_MANAGED")
  if !password.is_empty() {
    check(personnel_password_strong(password), 422, "PERSONNEL_PASSWORD_INVALID")
  }

  let isRootAdmin = personnel_is_full_admin(a)
  let canManageCrossDepartment = allowed(a, "catalog")
  let selfSubject = s(a, "subject")
  let managerDept = s(a, "department")
  let precheck = personnel_save_precheck(
    subject,
    db(personnel_save_precheck_sql(), args={ "subject": subject }),
  )
  let existing = precheck.existing
  let isCreate = precheck.isCreate
  if isCreate {
    check(subject != "admin", 422, "PERSONNEL_PROTECTED_ACCOUNT")
    check(!local_demo() || !password.is_empty(), 422, "PERSONNEL_PASSWORD_INVALID")
  }
  let privileged = precheck.privileged
  if !isCreate {
    let oldDept = s(existing, "department")
    let oldDecision = personnel_touch_decision(isRootAdmin, canManageCrossDepartment, managerDept, oldDept, subject, privileged, "active", selfSubject)
    check(oldDecision.0, 403, oldDecision.1)
  }
  let newDecision = personnel_touch_decision(isRootAdmin, canManageCrossDepartment, managerDept, department, subject, privileged, nextStatus, selfSubject)
  check(newDecision.0, 403, newDecision.1)

  let roles = precheck.roles
  let closure = personnel_closure_for(roles, roleId)
  check(
    personnel_role_delegable(closure, isRootAdmin, scope => allowed(a, scope)),
    403,
    "ROLE_GRANT_EXCEEDS_MANAGER",
  )
  if subject == "admin" {
    check(strings(get(closure, "scopes")).contains("catalog") && !strings(get(closure, "denied")).contains("catalog"), 422, "PERSONNEL_PROTECTED_ACCOUNT")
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
  if !isCreate && !password.is_empty() {
    // Bearer tokens are invalidated by token_hash rotation; opaque OIDC cookie
    // sessions must be revoked explicitly in the same request transaction.
    ignore(db("delete from bridge.oidc_sessions where subject=$1::jsonb->>'subject'", args={ "subject": subject }))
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
    "adoptedExistingConsoleBinding": isCreate && precheck.hasBinding,
  })
  {
    "ok": true,
    "subject": subject,
    "displayName": displayName,
    "department": department,
    "status": nextStatus,
  }
}
