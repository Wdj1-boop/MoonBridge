///|
/// Single read query backing `/api/v1/me`. It collapses the independent
/// round trips for the display name, console departments, settings, provider
/// existence probe, active/fallback provider lookup and setup state into one
/// statement; the capability catalog stays a separate query because its rows
/// are filtered in-process by the caller's authorization scopes.
fn me_bundle_sql() -> String {
  "select jsonb_build_object(" +
  "'displayName',coalesce((select p.display_name from bridge.personnel p where p.subject=$1::jsonb->>'subject'),$1::jsonb->>'subject')," +
  "'departments',(select coalesce(jsonb_agg(jsonb_build_object('id',department,'name',department,'role',role_name) order by department),'[]'::jsonb) from (" +
  "select b.department,coalesce(r.name,case when 'catalog'=any(b.person_scopes) then '系统管理员' when 'approve'=any(b.person_scopes) then '复核审批员' else '企业业务员' end) role_name " +
  "from bridge.bindings b left join bridge.org_assignments oa on oa.subject=b.subject and oa.department=b.department " +
  "left join bridge.org_roles r on r.id=oa.role_id and r.status='active' " +
  "where b.subject=$1::jsonb->>'subject' and b.client='console' and b.agent='' and b.active and b.valid_until>now()" +
  ") identities)," +
  "'settings',(select to_jsonb(x) from bridge.settings x for share)," +
  "'setupCompleted',coalesce((select s.completed from bridge.setup_state s where s.id=true),false)," +
  "'modelProvider',(select to_jsonb(p) from bridge.model_providers p order by (p.status='active') desc,p.is_default desc,p.created,p.id limit 1)" +
  ")"
}

///|
/// Maps the merged `/api/v1/me` read bundle plus the capability catalog to the
/// existing response contract. Response fields, permission filtering, control
/// switches and `setupRequired` keep their previous semantics.
fn me_view(a : Json, bundle : Json, capabilities : Json) -> Json raise {
  let rights = [
    "audit", "approve", "catalog", "publish", "resolve", "operate", "org.manage",
  ]
  let cfg = get(bundle, "settings")
  let model = model_config_from_row(a, get(bundle, "modelProvider"), false)
  {
    "name": s(a, "subject"),
    "displayName": str(get(bundle, "displayName")),
    "client": s(a, "client"),
    "department": s(a, "department"),
    "departments": get(bundle, "departments"),
    "rights": rights.filter(x => allowed(a, x)),
    "capabilities": capabilities,
    "model": model,
    "writes": flag(cfg, "writes") && write_contract_verified(),
    "controls": control_view(cfg),
    "setupRequired": allowed(a, "catalog") && !flag(bundle, "setupCompleted"),
  }
}
