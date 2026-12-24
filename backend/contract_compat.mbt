///|
/// Contract compatibility and change impact for capability definitions.
///
/// Design (docs/design/01-architecture.md): a publication creates an immutable
/// version; adding display-only fields is compatible, while changes to the
/// formula, time field, filters, precision, primary key or side effects must
/// ship as a new version, and a contract change lists referencing identities,
/// in-flight tasks and pending approvals. Classification is conservative: only
/// display names, metric labels and deterministic planner keywords are
/// compatible, every other difference (including a field this build does not
/// know) is reported as breaking so reviewers see it before publication.

///|
/// Reuses the shared pure contract comparison also used by the offline
/// definition migration tool so both paths classify changes identically.
fn contract_compat(previous : Json, next : Json) -> Json {
  @catalog.contract_compat(previous, next)
}

///|
/// Rolling back switches the active version to a version that was previously
/// published and retired when a newer version took over. Draft, reviewed or
/// suspended versions cannot be reactivated without the normal review path,
/// and an already active version is not a rollback target.
fn definition_rollback_allowed(
  currentVersion : Int32,
  targetVersion : Int32,
  targetStatus : String,
) -> Bool {
  targetStatus == "RETIRED" && targetVersion > 0 && targetVersion != currentVersion
}

///|
/// Validates the department allow-list used by a canary definition version.
/// A canary targets 1..20 explicitly named departments; entries must be
/// non-empty, trimmed, control-free identifiers of at most 64 characters and
/// unique. Returns the normalized JSON array.
fn definition_canary_departments(input : Json) -> Json raise {
  check(get(input, "departments") is Json::Array(_), 422, "INVALID_DEPARTMENTS")
  let items = arr(get(input, "departments"))
  check(items.length() > 0 && items.length() <= 20, 422, "INVALID_DEPARTMENTS")
  let seen : Array[String] = []
  let out : Array[Json] = []
  for item in items {
    check(item is Json::String(_), 422, "INVALID_DEPARTMENTS")
    let department = str(item)
    check(
      !department.is_empty() &&
      department.trim() == department &&
      department.length() <= 64 &&
      control_free(department),
      422,
      "INVALID_DEPARTMENTS",
    )
    check(!seen.contains(department), 422, "INVALID_DEPARTMENTS")
    seen.push(department)
    out.push(Json::string(department))
  }
  Json::array(out)
}

///|
/// Compatibility of a candidate spec with the currently published definition
/// of `code`, including the version it would replace.
fn definition_compat(code : String, spec : Json) -> Json raise {
  let previous = db(
    "select to_jsonb(d) from bridge.definitions d where code=$1::jsonb->>'code' and status='PUBLISHED'",
    args={ "code": code },
  )
  let previous_spec = if previous == @json.null {
    @json.null
  } else {
    get(previous, "spec")
  }
  let previous_version = if previous == @json.null {
    0
  } else {
    n(previous, "version")
  }
  join(contract_compat(previous_spec, spec), { "previousVersion": previous_version })
}

///|
/// Lists referencing identities, in-flight tasks and pending approvals that
/// still reference the capability and would hit `VERSION_CHANGED` once a new
/// version is published. `items` are capped at 20 rows each while `total`,
/// `byKind` and `byState` stay complete.
fn contract_impact(code : String) -> Json raise {
  let sql =
    #|with inflight_refs as (
    #|  select id, kind, state, version, department, created from bridge.resources
    #|  where capability=$1::jsonb->>'code'
    #|    and state not in (
    #|      'SUCCEEDED','FAILED','CANCELLED','REJECTED','EXPIRED',
    #|      'INVALIDATED','CONSUMED','NOT_EXECUTED','MANUALLY_COMPLETED','COMPLETED'
    #|    )
    #|), pending_refs as (
    #|  select * from inflight_refs where state='PENDING_APPROVAL'
    #|)
    #|select jsonb_build_object(
    #|  'capability', $1::jsonb->>'code',
    #|  'publishedVersion', coalesce((select version from bridge.definitions where code=$1::jsonb->>'code' and status='PUBLISHED'), 0),
    #|  'references', jsonb_build_object(
    #|    'bindings', (select count(*) from bridge.bindings b where b.active and (
    #|      ($1::jsonb->>'code')=any(b.person_scopes) or ($1::jsonb->>'code')=any(b.client_scopes) or ($1::jsonb->>'code')=any(b.agent_scopes)
    #|    )),
    #|    'agents', (select count(*) from bridge.agent_registry a where a.status='active' and ($1::jsonb->>'code')=any(a.scopes))
    #|  ),
    #|  'inFlight', jsonb_build_object(
    #|    'total', (select count(*) from inflight_refs),
    #|    'byKind', coalesce((select jsonb_object_agg(kind, c) from (select kind, count(*) c from inflight_refs group by kind) k), '{}'::jsonb),
    #|    'byState', coalesce((select jsonb_object_agg(state, c) from (select state, count(*) c from inflight_refs group by state) k), '{}'::jsonb),
    #|    'items', coalesce((select jsonb_agg(to_jsonb(i) order by i.created desc) from (select id, kind, state, version, department, created from inflight_refs order by created desc limit 20) i), '[]'::jsonb)
    #|  ),
    #|  'pendingApprovals', jsonb_build_object(
    #|    'total', (select count(*) from pending_refs),
    #|    'items', coalesce((select jsonb_agg(to_jsonb(i) order by i.created desc) from (select id, kind, state, version, department, created from pending_refs order by created desc limit 20) i), '[]'::jsonb)
    #|  )
    #|)
  db(sql, args={ "code": code })
}

///|
/// Audit details for a definition lifecycle action that carries compatibility
/// and impact; actions without a change analysis keep the plain version detail.
fn definition_change_details(out : Json, compat : Json, impact : Json) -> Json {
  if compat == @json.null {
    { "version": n(out, "version") }
  } else {
    {
      "version": n(out, "version"),
      "compatible": flag(compat, "compatible"),
      "breakingCount": n(compat, "breakingCount"),
      "inFlight": n(get(impact, "inFlight"), "total"),
      "pendingApprovals": n(get(impact, "pendingApprovals"), "total"),
    }
  }
}
