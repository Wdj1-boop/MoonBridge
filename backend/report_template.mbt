///|
/// Report template lifecycle: personal, department and system templates,
/// version snapshots, publish/review and template-level grants. Grants only
/// control template actions; Agent/data permissions are always re-checked.

const REPORT_QUERY_MAX_LENGTH : Int32 = 1024

///|
fn report_query_map(query : String) -> Map[String, String] {
  let map : Map[String, String] = Map([])
  if query.is_empty() || query.length() > REPORT_QUERY_MAX_LENGTH {
    return map
  }
  for pair in query.split("&") {
    let parts = pair.split("=").to_array()
    let rawKey = if parts.length() > 0 { parts[0].to_owned() } else { "" }
    let rawValue = if parts.length() > 1 {
      parts[1:].map(part => part.to_owned()).join("=")
    } else {
      ""
    }
    let key = @percent.decode(rawKey.replace_all(old="+", new=" ")) catch { _ => "" }
    let value = @percent.decode(rawValue.replace_all(old="+", new=" ")) catch { _ => "" }
    if !key.is_empty() {
      map[key] = value
    }
  }
  map
}

///|
/// Reject oversized query strings instead of silently discarding pagination
/// and filter parameters.
fn report_query_checked(query : String) -> Map[String, String] raise {
  check(query.length() <= REPORT_QUERY_MAX_LENGTH, 414, "QUERY_TOO_LONG")
  report_query_map(query)
}

///|
/// Escape LIKE wildcards so a user keyword matches literally. A trailing
/// backslash would otherwise make PostgreSQL reject the pattern.
fn report_keyword_pattern(raw : String) -> String {
  let text = raw.trim().to_lower()
  if text.is_empty() {
    return "%%"
  }
  let escaped = text
    .replace_all(old="\\", new="\\\\")
    .replace_all(old="%", new="\\%")
    .replace_all(old="_", new="\\_")
  "%" + escaped.to_owned() + "%"
}

///|
fn report_query_int(
  query : Map[String, String],
  key : String,
  fallback : Int32,
) -> Int32 raise {
  match query.get(key) {
    None => fallback
    Some(text) => {
      let digitsOk = !text.is_empty() && text.length() <= 10 &&
        text.iter().all(c => c >= '0' && c <= '9')
      check(digitsOk, 422, "REPORT_SPEC_INVALID")
      let value = @string.parse_int(text) catch {
        _ => {
          check(false, 422, "REPORT_SPEC_INVALID")
          fallback
        }
      }
      check(value >= 1, 422, "REPORT_SPEC_INVALID")
      value
    }
  }
}

///|
/// Safe page offset: clamps before multiplying so extreme `page` values can
/// never overflow Int32 into a negative SQL OFFSET or wrap back into page 1.
fn report_page_offset(page : Int32, pageSize : Int32) -> Int32 {
  if page <= 1 || pageSize <= 0 {
    return 0
  }
  let previous = page - 1
  if previous > 2147483647 / pageSize {
    return 2147483647
  }
  previous * pageSize
}

///|
fn report_page_count(total : Int32, pageSize : Int32) -> Int32 {
  if total <= 0 || pageSize <= 0 {
    1
  } else {
    (total - 1) / pageSize + 1
  }
}

///|
/// Production drilldown now pages directly inside
/// `report_dataset_rows_visible_page`; this slice helper stays as the reference
/// contract for whitebox tests.
#warnings("-unused_value")
fn report_page_items(items : Array[Json], page : Int32, pageSize : Int32) -> Array[Json] {
  let output : Array[Json] = []
  let start = report_page_offset(page, pageSize)
  if start >= items.length() || pageSize <= 0 {
    return output
  }
  let remaining = items.length() - start
  let count = if pageSize > remaining { remaining } else { pageSize }
  for index in start..<(start + count) {
    output.push(items[index])
  }
  output
}

///|
fn report_page_envelope(
  items : Array[Json],
  total : Int32,
  page : Int32,
  pageSize : Int32,
  listKey : String,
) -> Json {
  let pageCount = report_page_count(total, pageSize)
  let envelope : Json = {
    "items": Json::array(items),
    "total": total,
    "page": page,
    "pageSize": pageSize,
    "pageCount": pageCount,
  }
  match listKey {
    "" => envelope
    _ => Json::object({
      let map = obj(envelope).copy()
      map[listKey] = Json::array(items)
      map
    })
  }
}

///|
fn report_template_row(id : String) -> Json raise {
  check(valid_uuid(id), 404, "REPORT_TEMPLATE_NOT_FOUND")
  let row_ = db(
    "select to_jsonb(t) from bridge.report_templates t where t.id=($1::jsonb->>'id')::uuid for update",
    args={ "id": id },
  )
  check(row_ != @json.null, 404, "REPORT_TEMPLATE_NOT_FOUND")
  row_
}

///|
fn report_template_view_row(id : String) -> Json raise {
  check(valid_uuid(id), 404, "REPORT_TEMPLATE_NOT_FOUND")
  let row_ = db(
    "select to_jsonb(t) from bridge.report_templates t where t.id=($1::jsonb->>'id')::uuid",
    args={ "id": id },
  )
  check(row_ != @json.null, 404, "REPORT_TEMPLATE_NOT_FOUND")
  row_
}

///|
/// Role ids that may confer explicit template grants for the current identity.
/// Mirrors organization role evaluation: a disabled assigned root role grants
/// nothing, disabled roles in the chain keep their own grants inert while
/// active ancestors still count, cycles are deduplicated, and the walk is
/// bounded by the same maximum depth as `role_closure`.
fn report_template_role_closure_sql() -> String {
  let sql =
    $|with recursive my_roles as (
    $|  select oa.role_id, (r.status='active') as root_active, 0 as depth
    $|  from bridge.org_assignments oa
    $|  join bridge.org_roles r on r.id=oa.role_id
    $|  where oa.subject=$1::jsonb->>'subject' and oa.department=$1::jsonb->>'department'
    $|  union
    $|  select r.parent_id, mr.root_active, mr.depth+1
    $|  from bridge.org_roles r join my_roles mr on r.id=mr.role_id
    $|  where r.parent_id is not null and mr.depth < \{ROLE_HIERARCHY_MAX_ROLES - 1}
    $|), active_roles as (
    $|  select mr.role_id from my_roles mr
    $|  join bridge.org_roles r on r.id=mr.role_id
    $|  where mr.root_active and r.status='active'
    $|)
  sql
}

///|
fn report_template_grants_actions(templateId : String, a : Json) -> Array[String] raise {
  strings(
    db(
      report_template_role_closure_sql() +
      " select coalesce(jsonb_agg(distinct x.action),'[]') from bridge.report_template_grants g" +
      " cross join lateral unnest(g.actions) x(action)" +
      " where g.template_id=($1::jsonb->>'templateId')::uuid" +
      " and g.department in ('',$1::jsonb->>'department') and (" +
      " (g.subject_type='USER' and g.subject_id=$1::jsonb->>'subject') or" +
      " (g.subject_type='DEPARTMENT' and g.subject_id=$1::jsonb->>'department') or" +
      " (g.subject_type='ROLE' and g.subject_id in (select role_id from active_roles))" +
      ")",
      args={
        "templateId": templateId,
        "subject": s(a, "subject"),
        "department": s(a, "department"),
      },
    ),
  )
}

///|
fn report_template_actions_from_grants(
  row_ : Json,
  a : Json,
  grants : Array[String],
) -> Array[String] {
  let actions : Array[String] = []
  for action in ["VIEW", "USE", "COPY", "EDIT", "PUBLISH"] {
    if action == "EDIT" && report_template_content_locked(s(row_, "status")) {
      continue
    }
    if report_template_decision(row_, a, action, grants) {
      actions.push(action)
    }
  }
  actions
}

///|
/// Load explicit grants once for the whole action list. Calling
/// `report_template_can` for each action would repeat the same recursive role
/// and grant query up to five times for every template row.
fn report_template_actions(row_ : Json, a : Json) -> Array[String] raise {
  let grants = report_template_grants_actions(s(row_, "id"), a)
  report_template_actions_from_grants(row_, a, grants)
}

///|
/// Batch the same grant predicate used by the single-template path. Only ids
/// returned by the current page/catalog query are passed to this lookup.
fn report_template_grants_action_map_sql() -> String {
  report_template_role_closure_sql() +
  " select coalesce(jsonb_object_agg(g.template_id,g.actions),'{}') from (select g.template_id::text as template_id,jsonb_agg(distinct x.action) as actions from bridge.report_template_grants g" +
  " cross join lateral unnest(g.actions) x(action)" +
  " where g.template_id::text in (select jsonb_array_elements_text($1::jsonb->'templateIds'))" +
  " and g.department in ('',$1::jsonb->>'department') and (" +
  " (g.subject_type='USER' and g.subject_id=$1::jsonb->>'subject') or" +
  " (g.subject_type='DEPARTMENT' and g.subject_id=$1::jsonb->>'department') or" +
  " (g.subject_type='ROLE' and g.subject_id in (select role_id from active_roles))" +
  ") group by g.template_id) g"
}

///|
/// Decode the batched grant JSON (`{templateId: [action]}`) shared by the
/// standalone grant lookup and the single-statement template list.
fn report_template_grant_action_map_from_json(
  granted : Json,
) -> Map[String, Array[String]] {
  let output : Map[String, Array[String]] = Map([])
  for templateId, actions in obj(granted) {
    output[templateId] = strings(actions)
  }
  output
}

///|
fn report_template_grants_action_map(
  rows : Array[Json],
  a : Json,
) -> Map[String, Array[String]] raise {
  if rows.is_empty() {
    let empty : Map[String, Array[String]] = Map([])
    return empty
  }
  let ids = rows.map(row_ => Json::string(s(row_, "id")))
  let granted = db(
    report_template_grants_action_map_sql(),
    args={
      "templateIds": Json::array(ids),
      "subject": s(a, "subject"),
      "department": s(a, "department"),
    },
  )
  report_template_grant_action_map_from_json(granted)
}

///|
fn report_template_summaries_from_grant_map(
  rows : Array[Json],
  a : Json,
  grants : Map[String, Array[String]],
  accessibleOnly : Bool,
  currentOnly : Bool,
) -> Array[Json] {
  let output : Array[Json] = []
  for row_ in rows {
    let actions = report_template_actions_from_grants(
      row_,
      a,
      grants.get(s(row_, "id")).unwrap_or([]),
    )
    if accessibleOnly && actions.is_empty() {
      continue
    }
    if currentOnly &&
      !(["ACTIVE", "PENDING_REVIEW"].contains(s(row_, "status"))) {
      continue
    }
    output.push(report_template_summary_actions(row_, actions))
  }
  output
}

///|
/// Build all summaries from one grant query. `accessibleOnly` is used by the
/// assistant catalog; the management list deliberately keeps visible rows even
/// when their current action list is empty.
fn report_template_summaries_with_grants(
  rows : Array[Json],
  a : Json,
  accessibleOnly : Bool,
  currentOnly : Bool,
) -> Array[Json] raise {
  let grants = report_template_grants_action_map(rows, a)
  report_template_summaries_from_grant_map(
    rows,
    a,
    grants,
    accessibleOnly,
    currentOnly,
  )
}

///|
fn report_template_decision(
  row_ : Json,
  a : Json,
  action : String,
  grants : Array[String],
) -> Bool {
  let ownerType = s(row_, "owner_type")
  let status = s(row_, "status")
  let sameDept = s(row_, "department") == s(a, "department")
  let isAdmin = system_admin(a) || allowed(a, "catalog")
  let isManager = allowed(a, "org.manage") || isAdmin
  let isOwner = s(row_, "created_by") == s(a, "subject") ||
    (ownerType == "PERSONAL" && s(row_, "owner_id") == s(a, "subject"))
  let active = status == "ACTIVE"
  // Only an ACTIVE template may be used or copied. Explicit grants and admin
  // status never revive a pending, disabled or archived template.
  if (action == "USE" || action == "COPY") && !active {
    return false
  }
  // Copying transfers the full template definition to a new personal template,
  // so COPY without VIEW must fail closed instead of disclosing the spec that
  // summaries already withhold from callers without VIEW.
  if action == "COPY" && !report_template_decision(row_, a, "VIEW", grants) {
    return false
  }
  // System templates are managed only by administrators; explicit EDIT or
  // PUBLISH grants cannot let a non-admin rewrite or republish them.
  if ownerType == "SYSTEM" && !isAdmin &&
    (action == "EDIT" || action == "PUBLISH") {
    return false
  }
  if grants.contains(action) {
    return true
  }
  if isAdmin && (ownerType == "SYSTEM" || sameDept) {
    return true
  }
  if action == "EDIT" || action == "PUBLISH" {
    if ownerType == "SYSTEM" {
      return false
    }
    // A personal template is managed by its owner. Once a submitted personal
    // template is approved it becomes a DEPARTMENT-owned template: its
    // historical submitter (created_by) must not retain EDIT/PUBLISH/DELETE or
    // grant-management rights; only department managers, administrators or
    // explicit grantees may manage it.
    if ownerType == "PERSONAL" {
      return isOwner
    }
    if ownerType == "DEPARTMENT" {
      return sameDept && isManager
    }
    return false
  }
  // VIEW / USE / COPY
  if ownerType == "SYSTEM" {
    // System templates are visible only through an explicit grant unless the
    // caller is a system administrator. Agent/data permissions are checked
    // independently when the template is executed.
    if isAdmin {
      return true
    }
    return status == "PENDING_REVIEW" && isManager && sameDept
  }
  if ownerType == "DEPARTMENT" {
    return sameDept &&
      (active || isOwner || isAdmin ||
        (status == "PENDING_REVIEW" && isManager) ||
        ((status == "DISABLED" || status == "ARCHIVED") &&
          action == "VIEW" && (isOwner || isManager)))
  }
  if ownerType == "PERSONAL" {
    if isOwner {
      return true
    }
    return status == "PENDING_REVIEW" && sameDept && isManager
  }
  false
}

///|
/// Explicit template lifecycle state machine. `ARCHIVED` is terminal: it can
/// never be re-enabled, published, disabled or archived again, and a
/// `PENDING_REVIEW` template cannot be enabled directly without review.
fn report_template_transition_allowed(status : String, action : String) -> Bool {
  match action {
    "submit" => status == "ACTIVE" || status == "DRAFT"
    "publish" =>
      status == "DRAFT" || status == "DISABLED" || status == "PENDING_REVIEW"
    "disable" => status == "ACTIVE"
    "enable" => status == "DISABLED"
    "archive" => status == "ACTIVE" || status == "DISABLED"
    _ => false
  }
}

///|
fn report_template_can(row_ : Json, a : Json, action : String) -> Bool raise {
  report_template_decision(
    row_,
    a,
    action,
    report_template_grants_actions(s(row_, "id"), a),
  )
}

///|
/// Template grants to a role follow the same delegation ceiling as organization
/// assignments. A template publisher must not use a direct API call to grant
/// management rights through a role they could not assign themselves.
fn report_template_role_grant_ceiling(
  roles : Array[Json],
  roleId : String,
  allow : (String) -> Bool,
) -> Unit raise {
  ignore(assignable_role(roles, roleId))
  check(
    role_within_delegation(role_closure(roles, roleId), allow),
    403,
    "ROLE_GRANT_EXCEEDS_MANAGER",
  )
}

///|
fn report_template_require_usable(row_ : Json, a : Json) -> Unit raise {
  if s(row_, "status") != "ACTIVE" && report_template_can(row_, a, "VIEW") {
    raise Reject(409, "REPORT_TEMPLATE_INACTIVE")
  }
  if !report_template_can(row_, a, "USE") {
    raise Reject(403, "REPORT_TEMPLATE_FORBIDDEN")
  }
  check(s(row_, "status") == "ACTIVE", 409, "REPORT_TEMPLATE_INACTIVE")
}

///|
fn report_template_public(row_ : Json, a : Json) -> Json raise {
  let actions = report_template_actions(row_, a)
  join(
    select_fields(row_, [
      "id", "name", "description", "owner_type", "owner_id", "department",
      "spec", "status", "version", "rev", "created_by", "reviewed_by",
      "review_note", "source_template_id", "source_version", "created_at",
      "updated_at",
    ]),
    {
      "templateId": s(row_, "id"),
      "ownerType": s(row_, "owner_type"),
      "ownerId": s(row_, "owner_id"),
      "createdBy": s(row_, "created_by"),
      "reviewedBy": s(row_, "reviewed_by"),
      "reviewNote": s(row_, "review_note"),
      "sourceTemplateId": s(row_, "source_template_id"),
      "sourceVersion": n(row_, "source_version"),
      "createdAt": s(row_, "created_at"),
      "updatedAt": s(row_, "updated_at"),
      "actions": Json::array(actions.map(x => Json::string(x))),
      "canEdit": actions.contains("EDIT"),
      "canUse": actions.contains("USE"),
      "canCopy": actions.contains("COPY"),
      "canPublish": actions.contains("PUBLISH"),
    },
  )
}

///|
/// Template summaries only expose the full spec to callers allowed to VIEW the
/// template, matching the detail endpoint's VIEW gate; USE-only grantees still
/// see the summary and `canUse` but receive a null spec.
fn report_template_summary_exposes_spec(actions : Array[String]) -> Bool {
  actions.contains("VIEW")
}

///|
fn report_template_summary_actions(
  row_ : Json,
  actions : Array[String],
) -> Json {
  {
    "id": s(row_, "id"),
    "templateId": s(row_, "id"),
    "name": s(row_, "name"),
    "description": s(row_, "description"),
    "ownerType": s(row_, "owner_type"),
    "ownerId": s(row_, "owner_id"),
    "department": s(row_, "department"),
    "status": s(row_, "status"),
    "version": n(row_, "version"),
    "rev": n(row_, "rev"),
    "createdBy": s(row_, "created_by"),
    "reviewedBy": s(row_, "reviewed_by"),
    "reviewNote": s(row_, "review_note"),
    "updatedAt": s(row_, "updated_at"),
    "usageCount": n(row_, "usage_count"),
    "actions": Json::array(actions.map(x => Json::string(x))),
    "spec": if report_template_summary_exposes_spec(actions) {
      get(row_, "spec")
    } else {
      @json.null
    },
  }
}

///|
/// A user's personal templates follow that user across bindings, but a
/// department or system template is visible only through department/system
/// scope or an explicit grant. Historical `created_by` rows must not leak
/// another department's template metadata after the template was approved into
/// a department template.
fn report_template_owner_visible_predicate() -> String {
  "((t.owner_type='PERSONAL' and (t.created_by=$1::jsonb->>'subject' or t.owner_id=$1::jsonb->>'subject')))"
}

///|
/// Explicit template grants that confer any template action on the current
/// subject, department or active role. Shared by the template list and the AI
/// catalog so their visibility clauses cannot drift apart; the OR groups stay
/// balanced inside the single `exists(...)` predicate.
fn report_template_grant_exists_predicate() -> String {
  "exists(select 1 from bridge.report_template_grants g where g.template_id=t.id and g.actions && array['VIEW','USE','COPY','EDIT','PUBLISH'] and ((g.subject_type='USER' and g.subject_id=$1::jsonb->>'subject' and g.department in ('',$1::jsonb->>'department')) or (g.subject_type='DEPARTMENT' and g.subject_id=$1::jsonb->>'department' and g.department in ('',$1::jsonb->>'department')) or (g.subject_type='ROLE' and g.subject_id in (select role_id from active_roles) and g.department in ('',$1::jsonb->>'department'))))"
}

///|
/// Visibility branches for the template list. The whole OR chain is wrapped in
/// parentheses so the ownerType/status/keyword filters that follow apply to
/// every branch, not just the trailing explicit-grant branch (AND binds tighter
/// than OR in SQL).
fn report_template_list_visibility_predicate() -> String {
  "(" +
  report_template_owner_visible_predicate() +
  " or (($1::jsonb->>'admin')::boolean and (t.owner_type='SYSTEM' or t.department=$1::jsonb->>'department'))" +
  " or (t.owner_type='DEPARTMENT' and t.department=$1::jsonb->>'department' and (t.status='ACTIVE' or (($1::jsonb->>'manager')::boolean and t.status in ('PENDING_REVIEW','DISABLED','ARCHIVED'))))" +
  " or (t.owner_type='PERSONAL' and t.department=$1::jsonb->>'department' and ($1::jsonb->>'manager')::boolean and t.status='PENDING_REVIEW')" +
  " or (t.owner_type='SYSTEM' and t.department=$1::jsonb->>'department' and ($1::jsonb->>'manager')::boolean and t.status='PENDING_REVIEW')" +
  " or " + report_template_grant_exists_predicate() + ")"
}

///|
/// Query filters for the template list, applied after the visibility group so
/// a filtered list and its total count share the same scoped predicate.
fn report_template_list_filter_predicate() -> String {
  "($1::jsonb->>'ownerType'='' or t.owner_type=$1::jsonb->>'ownerType') and ($1::jsonb->>'status'='' or t.status=$1::jsonb->>'status') and ($1::jsonb->>'keyword'='%%' or lower(t.name) like $1::jsonb->>'keyword' or lower(t.description) like $1::jsonb->>'keyword')"
}

///|
/// Full `visible` CTE for the template list. Built by one helper so the role
/// closure, visibility group, filters and closing parenthesis stay balanced and
/// callers cannot assemble a malformed statement.
fn report_template_list_visible_sql() -> String {
  report_template_role_closure_sql() +
  ", visible as (select t.* from bridge.report_templates t where " +
  report_template_list_visibility_predicate() +
  " and " +
  report_template_list_filter_predicate() +
  ")"
}

///|
/// Single-statement template list query: page rows, total count and explicit
/// grant actions for the page all come back from one round trip. The recursive
/// role closure and the visibility/filter scan are evaluated once, and the
/// per-template `usage_count` correlated subquery only runs for page rows
/// instead of every visible template.
fn report_template_list_sql() -> String {
  report_template_list_visible_sql() +
  ", paged as (select v.*,(select count(*) from bridge.report_runs r where r.template_id=v.id) as usage_count from (select * from visible order by updated_at desc limit ($1::jsonb->>'pageSize')::int offset ($1::jsonb->>'offset')::int)v)" +
  ", grants as (select coalesce(jsonb_object_agg(g.template_id,g.actions),'{}') as actions from (select g.template_id::text as template_id,jsonb_agg(distinct x.action) as actions from bridge.report_template_grants g cross join lateral unnest(g.actions) x(action) where g.template_id in (select id from paged) and g.department in ('',$1::jsonb->>'department') and ((g.subject_type='USER' and g.subject_id=$1::jsonb->>'subject') or (g.subject_type='DEPARTMENT' and g.subject_id=$1::jsonb->>'department') or (g.subject_type='ROLE' and g.subject_id in (select role_id from active_roles))) group by g.template_id) g)" +
  " select jsonb_build_object('rows',coalesce((select jsonb_agg(to_jsonb(p) order by p.updated_at desc) from paged p),'[]'::jsonb),'total',(select count(*) from visible),'grants',(select actions from grants))"
}

///|
/// Maps the combined template list result to the existing response envelope
/// using the grant actions aggregated in the same statement.
fn report_template_list_payload(
  result : Json,
  a : Json,
  page : Int32,
  pageSize : Int32,
) -> Json {
  let rows = arr(get(result, "rows"))
  let total = n(result, "total")
  let grants = report_template_grant_action_map_from_json(get(result, "grants"))
  let items = report_template_summaries_from_grant_map(
    rows,
    a,
    grants,
    false,
    false,
  )
  report_page_envelope(items, total, page, pageSize, "templates")
}

///|
fn report_template_all_rows(a : Json) -> Array[Json] raise {
  let sql = report_template_role_closure_sql() +
    " select coalesce(jsonb_agg(to_jsonb(t)||jsonb_build_object('usage_count',(select count(*) from bridge.report_runs r where r.template_id=t.id)) order by t.updated_at desc),'[]') from bridge.report_templates t where t.department=$1::jsonb->>'department' or t.owner_type='SYSTEM' or " +
    report_template_owner_visible_predicate() +
    " or " + report_template_grant_exists_predicate()
  arr(
    db(
      sql,
      args={ "department": s(a, "department"), "subject": s(a, "subject") },
    ),
  )
}

///|
fn report_template_summary_list(a : Json) -> Json raise {
  Json::array(
    report_template_summaries_with_grants(
      report_template_all_rows(a),
      a,
      true,
      true,
    ),
  )
}

///|
fn report_template_list(a : Json, query : String) -> Json raise {
  console_only(a)
  let params = report_query_checked(query)
  let page = report_query_int(params, "page", 1)
  let requestedSize = report_query_int(params, "pageSize", 20)
  let pageSize = if requestedSize > 50 { 50 } else { requestedSize }
  let ownerType = params.get("ownerType").unwrap_or("")
  let status = params.get("status").unwrap_or("")
  let keyword = report_keyword_pattern(params.get("q").unwrap_or(""))
  let isAdmin = system_admin(a) || allowed(a, "catalog")
  let isManager = allowed(a, "org.manage") || isAdmin
  let args : Json = {
    "department": s(a, "department"), "subject": s(a, "subject"),
    "admin": isAdmin, "manager": isManager, "ownerType": ownerType,
    "status": status, "keyword": keyword, "pageSize": pageSize,
    "offset": report_page_offset(page, pageSize),
  }
  let result = db(report_template_list_sql(), args=args)
  report_template_list_payload(result, a, page, pageSize)
}

///|
fn report_template_versions_view(a : Json, id : String) -> Json raise {
  console_only(a)
  let row_ = report_template_view_row(id)
  if !report_template_can(row_, a, "VIEW") {
    raise Reject(403, "REPORT_TEMPLATE_FORBIDDEN")
  }
  let versions = db(
    "select coalesce(jsonb_agg(jsonb_build_object('id',id,'version',version,'name',name,'description',description,'spec',spec,'status',status,'changeNote',change_note,'createdBy',created_by,'createdAt',created_at) order by version desc),'[]') from bridge.report_template_versions where template_id=($1::jsonb->>'id')::uuid",
    args={ "id": s(row_, "id") },
  )
  let grants = if report_template_can(row_, a, "PUBLISH") {
    db(
      "select coalesce(jsonb_agg(jsonb_build_object('id',id,'subjectType',subject_type,'subjectId',subject_id,'department',department,'actions',actions,'grantedBy',granted_by,'createdAt',created_at) order by created_at desc),'[]') from bridge.report_template_grants where template_id=($1::jsonb->>'id')::uuid",
      args={ "id": s(row_, "id") },
    )
  } else {
    Json::array([])
  }
  join(report_template_public(row_, a), {
    "versions": versions,
    "grants": grants,
  })
}

///|
fn report_template_view(a : Json, id : String) -> Json raise {
  console_only(a)
  let row_ = report_template_view_row(id)
  if !report_template_can(row_, a, "VIEW") {
    raise Reject(403, "REPORT_TEMPLATE_FORBIDDEN")
  }
  let versions = db(
    "select coalesce(jsonb_agg(jsonb_build_object('id',id,'version',version,'name',name,'description',description,'spec',spec,'status',status,'changeNote',change_note,'createdBy',created_by,'createdAt',created_at) order by version desc),'[]') from bridge.report_template_versions where template_id=($1::jsonb->>'id')::uuid",
    args={ "id": id },
  )
  let grants = if report_template_can(row_, a, "PUBLISH") {
    db(
      "select coalesce(jsonb_agg(jsonb_build_object('id',id,'subjectType',subject_type,'subjectId',subject_id,'department',department,'actions',actions,'grantedBy',granted_by,'createdAt',created_at) order by created_at desc),'[]') from bridge.report_template_grants where template_id=($1::jsonb->>'id')::uuid",
      args={ "id": id },
    )
  } else {
    Json::array([])
  }
  join(report_template_public(row_, a), {
    "versions": versions,
    "grants": grants,
  })
}

///|
fn report_template_usage_note(b : Json) -> String raise {
  let note = report_request_text(b, "changeNote", "REPORT_TEMPLATE_INVALID")
  check(note.length() <= 500, 422, "REPORT_SPEC_INVALID")
  if !note.is_empty() {
    report_validate_text(note, 500)
  }
  note
}

///|
fn report_template_save(a : Json, b : Json, etag : String) -> Json raise {
  console_only(a)
  exact(b, [
    "id", "templateId", "name", "description", "ownerType", "spec",
    "changeNote",
  ])
  let rawId = report_request_id(b, "id", "templateId", "REPORT_TEMPLATE_INVALID")
  let name = report_request_required_text(
    b,
    "name",
    120,
    "REPORT_TEMPLATE_INVALID",
  )
  report_validate_text(name, 120)
  let description = report_request_text(
    b,
    "description",
    "REPORT_TEMPLATE_INVALID",
  )
  report_validate_text(description, 1000)
  let changeNote = report_template_usage_note(b)
  let spec = get(b, "spec")
  report_validate_spec_shape(spec)
  // Validate Agent/metric/data permission against the current actor without
  // storing the resolved variable values.
  ignore(report_resolve_spec(a, spec))
  let inputOwner = report_request_text(b, "ownerType", "REPORT_TEMPLATE_INVALID")
  if rawId.is_empty() {
    let ownerType = if inputOwner.is_empty() { "PERSONAL" } else { inputOwner }
    check(
      ["PERSONAL", "DEPARTMENT", "SYSTEM"].contains(ownerType),
      422,
      "REPORT_TEMPLATE_INVALID",
    )
    if ownerType == "DEPARTMENT" {
      check(
        system_admin(a) || allowed(a, "org.manage") || allowed(a, "catalog"),
        403,
        "REPORT_TEMPLATE_FORBIDDEN",
      )
    }
    if ownerType == "SYSTEM" {
      check(system_admin(a) || allowed(a, "catalog"), 403, "REPORT_TEMPLATE_FORBIDDEN")
    }
    let ownerId = match ownerType {
      "PERSONAL" => s(a, "subject")
      "DEPARTMENT" => s(a, "department")
      _ => "system"
    }
    let conflictId = report_template_name_conflict(a, ownerType, name)
    if !conflictId.is_empty() { raise Reject(409, "REPORT_TEMPLATE_NAME_EXISTS") }
    let department = if ownerType == "SYSTEM" { "" } else { s(a, "department") }
    let created = db(
      "insert into bridge.report_templates(name,description,owner_type,owner_id,department,spec,status,version,created_by) select $1::jsonb->>'name',$1::jsonb->>'description',$1::jsonb->>'ownerType',$1::jsonb->>'ownerId',$1::jsonb->>'department',$1::jsonb->'spec','ACTIVE',1,$1::jsonb->>'createdBy' returning to_jsonb(report_templates)",
      args={
        "name": name,
        "description": description,
        "ownerType": ownerType,
        "ownerId": ownerId,
        "department": department,
        "spec": spec,
        "createdBy": s(a, "subject"),
      },
    )
    ignore(db(
      "insert into bridge.report_template_versions(template_id,version,name,description,spec,status,change_note,created_by) select ($1::jsonb->>'id')::uuid,1,$1::jsonb->>'name',$1::jsonb->>'description',$1::jsonb->'spec','ACTIVE',$1::jsonb->>'changeNote',$1::jsonb->>'createdBy'",
      args=join(created, { "changeNote": changeNote, "createdBy": s(a, "subject") }),
    ))
    event(s(a, "subject"), s(created, "id"), "report.template.create", details={
      "ownerType": ownerType,
      "version": 1,
    })
    return report_template_view(a, s(created, "id"))
  }
  check(valid_uuid(rawId), 404, "REPORT_TEMPLATE_NOT_FOUND")
  let existing = report_template_row(rawId)
  if !report_template_can(existing, a, "EDIT") {
    raise Reject(403, "REPORT_TEMPLATE_FORBIDDEN")
  }
  check(
    !report_template_content_locked(s(existing, "status")),
    409,
    "REPORT_TEMPLATE_STATE_CONFLICT",
  )
  let expectedRev = report_template_save_expected_rev(etag, n(existing, "rev"))
  let version = n(existing, "version") + 1
  let updated = db(
    "update bridge.report_templates set name=$1::jsonb->>'name',description=$1::jsonb->>'description',spec=$1::jsonb->'spec',version=($1::jsonb->>'version')::int,rev=rev+1,updated_at=now() where id=($1::jsonb->>'id')::uuid and " +
    report_template_content_write_predicate() +
    " returning to_jsonb(report_templates)",
    args={
      "id": rawId,
      "expectedRev": expectedRev,
      "name": name,
      "description": description,
      "spec": spec,
      "version": version,
    },
  )
  if updated == @json.null {
    let latest = report_template_view_row(rawId) catch { _ => existing }
    let code = report_template_write_conflict_code(s(latest, "status"), true)
    if code == "REVISION_CHANGED" {
      raise Reject(412, code)
    }
    raise Reject(409, code)
  }
  ignore(db(
    "insert into bridge.report_template_versions(template_id,version,name,description,spec,status,change_note,created_by) select ($1::jsonb->>'id')::uuid,($1::jsonb->>'version')::int,$1::jsonb->>'name',$1::jsonb->>'description',$1::jsonb->'spec',$1::jsonb->>'status',$1::jsonb->>'changeNote',$1::jsonb->>'createdBy'",
    args=join(updated, { "changeNote": changeNote, "createdBy": s(a, "subject") }),
  ))
  event(s(a, "subject"), rawId, "report.template.update", details={ "version": version })
  report_template_view(a, rawId)
}

///|
fn report_template_copy(a : Json, b : Json) -> Json raise {
  console_only(a)
  exact(b, ["id", "templateId", "name", "description"])
  let id = report_request_id(b, "id", "templateId", "REPORT_TEMPLATE_INVALID")
  check(!id.is_empty(), 422, "REPORT_TEMPLATE_INVALID")
  // Lock the source row so sourceVersion and the copied spec come from the
  // same template revision, and require VIEW in addition to COPY so a
  // COPY-only grant cannot disclose the spec that VIEW withholds.
  let source = report_template_row(id)
  if !report_template_can(source, a, "COPY") ||
    !report_template_can(source, a, "VIEW") {
    raise Reject(403, "REPORT_TEMPLATE_FORBIDDEN")
  }
  check(s(source, "status") == "ACTIVE", 409, "REPORT_TEMPLATE_INACTIVE")
  let requestedName = report_request_text(
    b,
    "name",
    "REPORT_TEMPLATE_INVALID",
  ).trim()
  let name = if requestedName.is_empty() {
    report_template_copy_name(a, s(source, "name"))
  } else {
    requestedName.to_owned()
  }
  let nameConflict = report_template_name_conflict(a, "PERSONAL", name)
  if !nameConflict.is_empty() { raise Reject(409, "REPORT_TEMPLATE_NAME_EXISTS") }
  report_validate_text(name, 120)
  let requestedDescription = report_request_text(
    b,
    "description",
    "REPORT_TEMPLATE_INVALID",
  )
  let description = if !requestedDescription.is_empty() {
    requestedDescription
  } else {
    s(source, "description")
  }
  report_validate_text(description, 1000)
  let created = db(
    "insert into bridge.report_templates(name,description,owner_type,owner_id,department,spec,status,version,created_by,source_template_id,source_version) select $1::jsonb->>'name',$1::jsonb->>'description','PERSONAL',$1::jsonb->>'owner',$1::jsonb->>'department',$1::jsonb->'spec','ACTIVE',1,$1::jsonb->>'owner',($1::jsonb->>'source')::uuid,($1::jsonb->>'sourceVersion')::int returning to_jsonb(report_templates)",
    args={
      "name": name,
      "description": description,
      "owner": s(a, "subject"),
      "department": s(a, "department"),
      "spec": get(source, "spec"),
      "source": s(source, "id"),
      "sourceVersion": n(source, "version"),
    },
  )
  ignore(db(
    "insert into bridge.report_template_versions(template_id,version,name,description,spec,status,change_note,created_by) select ($1::jsonb->>'id')::uuid,1,$1::jsonb->>'name',$1::jsonb->>'description',$1::jsonb->'spec','ACTIVE',$1::jsonb->>'changeNote',$1::jsonb->>'createdBy'",
    args=join(created, {
      "changeNote": "复制自模板 " + s(source, "name") + " v" + n(source, "version").to_string(),
      "createdBy": s(a, "subject"),
    }),
  ))
  event(s(a, "subject"), s(created, "id"), "report.template.copy", details={
    "sourceTemplateId": s(source, "id"),
    "sourceVersion": n(source, "version"),
  })
  report_template_view(a, s(created, "id"))
}

///|
/// Template deletion requires the caller's `If-Match` revision header and runs
/// under a row lock so a concurrent edit, grant change or new reference cannot
/// slip between the permission/reference checks and the delete.
fn report_template_delete(a : Json, b : Json, etag : String) -> Json raise {
  console_only(a)
  exact(b, ["id", "templateId"])
  let id = report_request_id(b, "id", "templateId", "REPORT_TEMPLATE_INVALID")
  check(!id.is_empty(), 422, "REPORT_TEMPLATE_INVALID")
  let existing = report_template_row(id)
  if !report_template_can(existing, a, "EDIT") {
    raise Reject(403, "REPORT_TEMPLATE_FORBIDDEN")
  }
  if s(existing, "owner_type") == "SYSTEM" {
    check(system_admin(a) || allowed(a, "catalog"), 403, "REPORT_TEMPLATE_FORBIDDEN")
  }
  let expectedRev = report_write_expected_rev(etag, n(existing, "rev"))
  // A template referenced by saved reports or schedules must not be deleted:
  // their template binding would be nulled out and the template gate bypassed.
  let refs = db(
    "select jsonb_build_object('schedules',(select count(*) from bridge.report_schedules where template_id=($1::jsonb->>'id')::uuid),'reports',(select count(*) from bridge.reports where template_id=($1::jsonb->>'id')::uuid))",
    args={ "id": id },
  )
  report_template_delete_guard(n(refs, "schedules"), n(refs, "reports"))
  let deleted = db(
    "delete from bridge.report_templates where id=($1::jsonb->>'id')::uuid and " +
    report_revision_guard_predicate() +
    " returning to_jsonb(id)",
    args={ "id": id, "expectedRev": expectedRev },
  )
  if deleted == @json.null {
    raise Reject(412, "REVISION_CHANGED")
  }
  event(s(a, "subject"), id, "report.template.delete", details={
    "name": s(existing, "name"),
    "ownerType": s(existing, "owner_type"),
  })
  { "deleted": true, "id": id, "templateId": id }
}

///|
fn report_template_publish(a : Json, b : Json) -> Json raise {
  console_only(a)
  exact(b, ["id", "templateId", "action", "note"])
  let id = report_request_id(b, "id", "templateId", "REPORT_TEMPLATE_INVALID")
  check(!id.is_empty(), 422, "REPORT_TEMPLATE_INVALID")
  let action = report_request_text(b, "action", "REPORT_TEMPLATE_INVALID")
  check(
    ["submit", "publish", "disable", "archive", "enable"].contains(action),
    422,
    "REPORT_TEMPLATE_INVALID",
  )
  let note = report_request_text(b, "note", "REPORT_TEMPLATE_INVALID")
  if !note.is_empty() {
    report_validate_text(note, 500)
  }
  let existing = report_template_row(id)
  let ownerType = s(existing, "owner_type")
  let status = s(existing, "status")
  let who = s(a, "subject")
  let isOwner = s(existing, "created_by") == who
  let isAdmin = system_admin(a) || allowed(a, "catalog")
  let isManager = allowed(a, "org.manage") || isAdmin
  if action == "submit" {
    check(isOwner || report_template_can(existing, a, "EDIT"), 403, "REPORT_TEMPLATE_FORBIDDEN")
    check(report_template_transition_allowed(status, action), 409, "REPORT_TEMPLATE_STATE_CONFLICT")
    check(ownerType == "PERSONAL", 409, "REPORT_TEMPLATE_STATE_CONFLICT")
    let submitted = db(
      "update bridge.report_templates set status='PENDING_REVIEW',review_note=$1::jsonb->>'note',rev=rev+1,updated_at=now() where " +
      report_template_transition_predicate() + " returning to_jsonb(id)",
      args={ "id": id, "note": note, "expectedStatus": status },
    )
    if submitted == @json.null {
      raise Reject(409, "REPORT_TEMPLATE_STATE_CONFLICT")
    }
    event(who, id, "report.template.submit", details={ "note": note })
    return report_template_view(a, id)
  }
  if action == "enable" || action == "disable" || action == "archive" {
    check(report_template_can(existing, a, "PUBLISH"), 403, "REPORT_TEMPLATE_FORBIDDEN")
    check(report_template_transition_allowed(status, action), 409, "REPORT_TEMPLATE_STATE_CONFLICT")
    let next = match action {
      "enable" => "ACTIVE"
      "disable" => "DISABLED"
      _ => "ARCHIVED"
    }
    let transitioned = db(
      "update bridge.report_templates set status=$1::jsonb->>'status',review_note=$1::jsonb->>'note',rev=rev+1,updated_at=now() where " +
      report_template_transition_predicate() + " returning to_jsonb(id)",
      args={ "id": id, "status": next, "note": note, "expectedStatus": status },
    )
    if transitioned == @json.null {
      raise Reject(409, "REPORT_TEMPLATE_STATE_CONFLICT")
    }
    event(who, id, "report.template." + action, details={ "status": next })
    return report_template_view(a, id)
  }
  // publish: department manager/admin directly publishes department/system template.
  check(report_template_can(existing, a, "PUBLISH"), 403, "REPORT_TEMPLATE_FORBIDDEN")
  check(report_template_transition_allowed(status, action), 409, "REPORT_TEMPLATE_STATE_CONFLICT")
  if ownerType == "PERSONAL" {
    raise Reject(409, "REPORT_TEMPLATE_REVIEW_REQUIRED")
  }
  if ownerType == "DEPARTMENT" {
    check(s(existing, "department") == s(a, "department") && isManager, 403, "REPORT_TEMPLATE_FORBIDDEN")
  } else if ownerType == "SYSTEM" {
    check(isAdmin, 403, "REPORT_TEMPLATE_FORBIDDEN")
  }
  let published = db(
    "update bridge.report_templates set status='ACTIVE',reviewed_by=$1::jsonb->>'who',review_note=$1::jsonb->>'note',rev=rev+1,updated_at=now() where " +
    report_template_transition_predicate() + " returning to_jsonb(id)",
    args={ "id": id, "who": who, "note": note, "expectedStatus": status },
  )
  if published == @json.null {
    raise Reject(409, "REPORT_TEMPLATE_STATE_CONFLICT")
  }
  event(who, id, "report.template.publish", details={ "status": "ACTIVE" })
  report_template_view(a, id)
}

///|
fn report_template_review(a : Json, b : Json) -> Json raise {
  console_only(a)
  exact(b, ["id", "templateId", "decision", "note"])
  let id = report_request_id(b, "id", "templateId", "REPORT_TEMPLATE_INVALID")
  check(!id.is_empty(), 422, "REPORT_TEMPLATE_INVALID")
  let decision = report_request_text(b, "decision", "REPORT_TEMPLATE_INVALID")
  check(["approve", "reject"].contains(decision), 422, "REPORT_TEMPLATE_INVALID")
  let note = report_request_text(b, "note", "REPORT_TEMPLATE_INVALID")
  if !note.is_empty() {
    report_validate_text(note, 500)
  }
  let existing = report_template_row(id)
  check(s(existing, "status") == "PENDING_REVIEW", 409, "REPORT_TEMPLATE_STATE_CONFLICT")
  check(
    (allowed(a, "org.manage") || allowed(a, "catalog") || system_admin(a)) &&
    s(existing, "department") == s(a, "department"),
    403,
    "REPORT_TEMPLATE_FORBIDDEN",
  )
  let who = s(a, "subject")
  check(s(existing, "created_by") != who, 403, "REPORT_TEMPLATE_SELF_REVIEW")
  let nextOwnerType = if decision == "approve" { "DEPARTMENT" } else { s(existing, "owner_type") }
  let nextOwnerId = if decision == "approve" {
    s(existing, "department")
  } else {
    s(existing, "owner_id")
  }
  let nextStatus = if decision == "approve" { "ACTIVE" } else { "ACTIVE" }
  let version = n(existing, "version") + 1
  let updated = db(
    "update bridge.report_templates set owner_type=$1::jsonb->>'ownerType',owner_id=$1::jsonb->>'ownerId',status=$1::jsonb->>'status',reviewed_by=$1::jsonb->>'who',review_note=$1::jsonb->>'note',version=($1::jsonb->>'version')::int,rev=rev+1,updated_at=now() where " +
    report_template_review_predicate() +
    " returning to_jsonb(report_templates)",
    args={
      "id": id,
      "ownerType": nextOwnerType,
      "ownerId": nextOwnerId,
      "status": nextStatus,
      "who": who,
      "note": note,
      "version": version,
    },
  )
  if updated == @json.null {
    raise Reject(409, "REPORT_TEMPLATE_STATE_CONFLICT")
  }
  ignore(db(
    "insert into bridge.report_template_versions(template_id,version,name,description,spec,status,change_note,created_by) select ($1::jsonb->>'id')::uuid,($1::jsonb->>'version')::int,$1::jsonb->>'name',$1::jsonb->>'description',$1::jsonb->'spec',$1::jsonb->>'status',$1::jsonb->>'changeNote',$1::jsonb->>'who'",
    args=join(updated, {
      "changeNote": if decision == "approve" { "审核通过并发布为部门模板" } else { "审核退回" },
      "who": who,
    }),
  ))
  event(who, id, "report.template.review", details={
    "decision": decision,
    "ownerType": nextOwnerType,
    "version": version,
  })
  report_template_view(a, id)
}

///|
/// Grant changes participate in the template's optimistic concurrency: the
/// caller must present the template's current `If-Match` revision, the grant
/// write and revision bump commit atomically under the template row lock, and
/// a stale revision fails closed instead of silently replacing another
/// administrator's grant decision.
fn report_template_grant_save(a : Json, b : Json, etag : String) -> Json raise {
  console_only(a)
  exact(b, ["templateId", "subjectType", "subjectId", "department", "actions"])
  let templateId = report_request_required_text(
    b,
    "templateId",
    128,
    "REPORT_SPEC_INVALID",
  )
  let subjectType = report_request_text(b, "subjectType", "REPORT_SPEC_INVALID")
  check(["USER", "ROLE", "DEPARTMENT"].contains(subjectType), 422, "REPORT_SPEC_INVALID")
  let subjectId = report_request_required_text(
    b,
    "subjectId",
    120,
    "REPORT_SPEC_INVALID",
  )
  let actions = report_template_grant_actions(
    report_request_texts(b, "actions", "REPORT_SPEC_INVALID"),
  )
  let row_ = report_template_row(templateId)
  if !report_template_can(row_, a, "PUBLISH") {
    raise Reject(403, "REPORT_TEMPLATE_FORBIDDEN")
  }
  let requestedDepartment = report_request_text(
    b,
    "department",
    "REPORT_SPEC_INVALID",
  )
  let department = if requestedDepartment.is_empty() {
    s(row_, "department")
  } else {
    report_request_required_text(b, "department", 120, "REPORT_SPEC_INVALID")
  }
  if !system_admin(a) {
    check(department == s(a, "department"), 403, "REPORT_TEMPLATE_FORBIDDEN")
    if subjectType == "DEPARTMENT" {
      check(subjectId == s(a, "department"), 403, "REPORT_TEMPLATE_FORBIDDEN")
    } else if subjectType == "USER" {
      check(db("select to_jsonb(exists(select 1 from bridge.bindings where department=$1::jsonb->>'department' and subject=$1::jsonb->>'subject' and active))", args={ "department": department, "subject": subjectId }) == Json::boolean(true), 403, "REPORT_TEMPLATE_FORBIDDEN")
    }
  }
  if subjectType == "ROLE" {
    if !system_admin(a) {
      check(db("select to_jsonb(exists(select 1 from bridge.org_assignments where department=$1::jsonb->>'department' and role_id=$1::jsonb->>'role'))", args={ "department": department, "role": subjectId }) == Json::boolean(true), 403, "REPORT_TEMPLATE_FORBIDDEN")
    }
    let roles = arr(db("select coalesce(jsonb_agg(to_jsonb(r)),'[]') from bridge.org_roles r"))
    ignore(assignable_role(roles, subjectId))
    if !system_admin(a) && !allowed(a, "catalog") {
      report_template_role_grant_ceiling(roles, subjectId, scope => allowed(a, scope))
    }
  }
  let expectedRev = report_write_expected_rev(etag, n(row_, "rev"))
  ignore(db(
    "insert into bridge.report_template_grants(template_id,subject_type,subject_id,department,actions,granted_by) values(($1::jsonb->>'templateId')::uuid,$1::jsonb->>'subjectType',$1::jsonb->>'subjectId',$1::jsonb->>'department',array(select jsonb_array_elements_text($1::jsonb->'actions')),$1::jsonb->>'grantedBy') on conflict(template_id,subject_type,subject_id,department) do update set actions=excluded.actions,granted_by=excluded.granted_by",
    args={
      "templateId": templateId,
      "subjectType": subjectType,
      "subjectId": subjectId,
      "department": department,
      "actions": Json::array(actions.map(x => Json::string(x))),
      "grantedBy": s(a, "subject"),
    },
  ))
  let bumped = db(
    "update bridge.report_templates set rev=rev+1,updated_at=now() where id=($1::jsonb->>'id')::uuid and " +
    report_revision_guard_predicate() +
    " returning to_jsonb(id)",
    args={ "id": templateId, "expectedRev": expectedRev },
  )
  if bumped == @json.null {
    raise Reject(412, "REVISION_CHANGED")
  }
  event(s(a, "subject"), templateId, "report.template.grant", details={
    "subjectType": subjectType,
    "subjectId": subjectId,
    "actions": Json::array(actions.map(x => Json::string(x))),
  })
  report_template_view(a, templateId)
}

///|
/// Canonical action order keeps repeated writes idempotent and prevents
/// duplicate grant arrays from growing across API submissions.
fn report_template_grant_actions(requested : Array[String]) -> Array[String] raise {
  check(!requested.is_empty() && requested.length() <= 5, 422, "REPORT_SPEC_INVALID")
  for action in requested {
    check(["VIEW", "USE", "COPY", "EDIT", "PUBLISH"].contains(action), 422, "REPORT_SPEC_INVALID")
  }
  let output : Array[String] = []
  for action in ["VIEW", "USE", "COPY", "EDIT", "PUBLISH"] {
    if requested.contains(action) {
      output.push(action)
    }
  }
  output
}

///|
fn report_template_grant_delete(a : Json, b : Json, etag : String) -> Json raise {
  console_only(a)
  exact(b, ["templateId", "grantId"])
  let templateId = report_request_required_text(
    b,
    "templateId",
    128,
    "REPORT_SPEC_INVALID",
  )
  let grantId = report_request_required_text(
    b,
    "grantId",
    128,
    "REPORT_SPEC_INVALID",
  )
  let row_ = report_template_row(templateId)
  if !report_template_can(row_, a, "PUBLISH") {
    raise Reject(403, "REPORT_TEMPLATE_FORBIDDEN")
  }
  check(valid_uuid(grantId), 404, "REPORT_TEMPLATE_NOT_FOUND")
  let grant = db(
    "select to_jsonb(g) from bridge.report_template_grants g where g.id=($1::jsonb->>'id')::uuid and g.template_id=($1::jsonb->>'templateId')::uuid for update",
    args={ "id": grantId, "templateId": templateId },
  )
  check(grant != @json.null, 404, "REPORT_TEMPLATE_NOT_FOUND")
  check(
    report_template_grant_delete_allowed(a, s(grant, "department")),
    403,
    "REPORT_TEMPLATE_FORBIDDEN",
  )
  let expectedRev = report_write_expected_rev(etag, n(row_, "rev"))
  let removed = db(
    "delete from bridge.report_template_grants where id=($1::jsonb->>'id')::uuid and template_id=($1::jsonb->>'templateId')::uuid returning to_jsonb(id)",
    args={ "id": grantId, "templateId": templateId },
  )
  if removed == @json.null {
    raise Reject(404, "REPORT_TEMPLATE_NOT_FOUND")
  }
  let bumped = db(
    "update bridge.report_templates set rev=rev+1,updated_at=now() where id=($1::jsonb->>'id')::uuid and " +
    report_revision_guard_predicate() +
    " returning to_jsonb(id)",
    args={ "id": templateId, "expectedRev": expectedRev },
  )
  if bumped == @json.null {
    raise Reject(412, "REVISION_CHANGED")
  }
  event(s(a, "subject"), templateId, "report.template.grant.delete", details={
    "grantId": grantId,
  })
  report_template_view(a, templateId)
}

///|
/// Content of a template under review or in the terminal archived state is
/// frozen so a reviewer always approves exactly the submitted version and an
/// archived template can never be rewritten.
fn report_template_content_locked(status : String) -> Bool {
  status == "PENDING_REVIEW" || status == "ARCHIVED"
}

///|
/// Deleting a template that is still referenced by a saved report or schedule
/// would null their template binding and silently bypass the template gate,
/// so deletion fails closed with a conflict instead.
fn report_template_delete_guard(
  scheduleRefs : Int32,
  reportRefs : Int32,
) -> Unit raise {
  check(scheduleRefs == 0 && reportRefs == 0, 409, "REPORT_TEMPLATE_IN_USE")
}

///|
/// Template content updates require the caller's `If-Match` revision header and
/// must match the stored revision. Absent headers fail closed (428) instead of
/// skipping the optimistic lock check.
fn report_template_save_expected_rev(
  etag : String,
  existingRev : Int32,
) -> Int32 raise {
  check(etag != "", 428, "IF_MATCH_REQUIRED")
  check(etag == "\"" + existingRev.to_string() + "\"", 412, "REVISION_CHANGED")
  existingRev
}

///|
/// Conditional content-write predicate: the update only applies while the row
/// still carries the caller's observed revision and its content is not frozen
/// by a concurrent submit/archive. A missed match fails closed instead of
/// silently overwriting newer content or reviving a locked template.
fn report_template_content_write_predicate() -> String {
  "rev=($1::jsonb->>'expectedRev')::int and status not in ('PENDING_REVIEW','ARCHIVED')"
}

///|
/// Conditional lifecycle-write predicate: a transition (submit/publish/
/// enable/disable/archive) only applies while the stored status is still the
/// one the transition was validated against. This keeps `ARCHIVED` terminal
/// even when concurrent managers race a disable or publish against an archive.
fn report_template_transition_predicate() -> String {
  "id=($1::jsonb->>'id')::uuid and status=($1::jsonb->>'expectedStatus')"
}

///|
/// A review decision only applies while the template is still PENDING_REVIEW,
/// so a concurrent approve/reject cannot overwrite the other reviewer's
/// decision or write a duplicate version entry.
fn report_template_review_predicate() -> String {
  "id=($1::jsonb->>'id')::uuid and status='PENDING_REVIEW'"
}

///|
fn report_template_write_conflict_code(
  latestStatus : String,
  expectRev : Bool,
) -> String {
  if report_template_content_locked(latestStatus) {
    "REPORT_TEMPLATE_STATE_CONFLICT"
  } else if expectRev {
    "REVISION_CHANGED"
  } else {
    "REPORT_TEMPLATE_STATE_CONFLICT"
  }
}
///|
/// Shared optimistic-concurrency guard for destructive report-center
/// mutations. Missing headers fail closed with 428 and stale revisions with
/// 412, matching the update endpoints.
fn report_write_expected_rev(etag : String, existingRev : Int32) -> Int32 raise {
  check(etag != "", 428, "IF_MATCH_REQUIRED")
  check(etag == "\"" + existingRev.to_string() + "\"", 412, "REVISION_CHANGED")
  existingRev
}

///|
/// SQL predicate used by delete and grant-revision writes so the database row
/// must still carry the caller's observed revision at write time.
fn report_revision_guard_predicate() -> String {
  "rev=($1::jsonb->>'expectedRev')::int"
}

///|
/// Grant deletion mirrors grant creation authority: only a system administrator
/// may remove a grant outside their own department (including global grants),
/// while department managers may only remove grants scoped to their department.
fn report_template_grant_delete_allowed(
  a : Json,
  grantDepartment : String,
) -> Bool {
  system_admin(a) || grantDepartment == s(a, "department")
}
