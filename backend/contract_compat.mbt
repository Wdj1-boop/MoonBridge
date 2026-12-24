///|
/// Contract compatibility and change impact for capability definitions.
///
/// Design (docs/design/01-architecture.md): a publication creates an immutable
/// version; adding display-only fields is compatible, while changes to the
/// formula, time field, filters, precision, primary key or side effects must
/// ship as a new version, and a contract change lists referencing identities,
/// in-flight tasks and pending approvals. Classification is conservative: only
/// a renamed display field is compatible, every other difference (including a
/// field this build does not know) is reported as breaking so reviewers see it
/// before publication.

///|
fn compat_reason(field : String, metric : Bool) -> String {
  if metric {
    match field {
      "key" => "PRIMARY_KEY_CHANGED"
      "date" => "TIME_FIELD_CHANGED"
      "states" => "FILTER_CHANGED"
      "source" => "SOURCE_CHANGED"
      "kind" | "left" | "right" => "FORMULA_CHANGED"
      _ => "UNKNOWN_FIELD_CHANGED"
    }
  } else {
    match field {
      "name" => "DISPLAY_FIELD_CHANGED"
      "period" => "FILTER_CHANGED"
      "type" | "risk" => "SIDE_EFFECT_CHANGED"
      "subject" => "SUBJECT_CHANGED"
      _ => "UNKNOWN_FIELD_CHANGED"
    }
  }
}

///|
fn compat_change(
  path : String,
  field : String,
  metric : Bool,
  before : Json,
  after : Json,
) -> Json {
  let compatible = !metric && field == "name"
  {
    "path": path,
    "kind": if compatible { "compatible" } else { "breaking" },
    "reason": compat_reason(field, metric),
    "before": before,
    "after": after,
  }
}

///|
fn compat_same(field : String, before : Json, after : Json) -> Bool {
  if field == "states" && before != @json.null && after != @json.null {
    let a = strings(before)..sort()
    let b = strings(after)..sort()
    return a == b
  }
  before == after
}

///|
fn compat_keys(a : Map[String, Json], b : Map[String, Json]) -> Array[String] {
  let keys : Array[String] = []
  for key, _ in a {
    keys.push(key)
  }
  for key, _ in b {
    if !a.contains(key) {
      keys.push(key)
    }
  }
  keys.sort_by((x, y) => x.compare(y))
  keys
}

///|
fn compat_metrics(spec : Json) -> Map[String, Json] {
  let metrics : Map[String, Json] = Map([])
  for item in arr(get(spec, "metrics")) {
    let code = s(item, "code")
    if !code.is_empty() {
      metrics[code] = item
    }
  }
  metrics
}

///|
/// Compares a candidate spec with the currently published spec (`@json.null`
/// when the capability has no published version yet). The result lists every
/// difference and whether any of them is breaking.
fn contract_compat(previous : Json, next : Json) -> Json {
  if previous == @json.null {
    return {
      "initial": true,
      "compatible": true,
      "breakingCount": 0,
      "changes": Json::array([]),
    }
  }
  let changes : Array[Json] = []
  let prev_map = obj(previous)
  let next_map = obj(next)
  for key in compat_keys(prev_map, next_map) {
    if key == "metrics" {
      continue
    }
    let before = get(previous, key)
    let after = get(next, key)
    if !compat_same(key, before, after) {
      changes.push(compat_change(key, key, false, before, after))
    }
  }
  let prev_metrics = compat_metrics(previous)
  let next_metrics = compat_metrics(next)
  for code in compat_keys(prev_metrics, next_metrics) {
    match (prev_metrics.get(code), next_metrics.get(code)) {
      (Some(before), Some(after)) => {
        for field in compat_keys(obj(before), obj(after)) {
          if field == "code" {
            continue
          }
          let old = get(before, field)
          let value = get(after, field)
          if !compat_same(field, old, value) {
            changes.push(
              compat_change(
                "metrics[" + code + "]." + field,
                field,
                true,
                old,
                value,
              ),
            )
          }
        }
      }
      (Some(before), None) => {
        let change : Json = {
          "path": "metrics[" + code + "]",
          "kind": "breaking",
          "reason": "METRIC_REMOVED",
          "before": before,
          "after": @json.null,
        }
        changes.push(change)
      }
      (None, Some(after)) => {
        let change : Json = {
          "path": "metrics[" + code + "]",
          "kind": "breaking",
          "reason": "METRIC_ADDED",
          "before": @json.null,
          "after": after,
        }
        changes.push(change)
      }
      (None, None) => ()
    }
  }
  let breaking = changes.filter(change => s(change, "kind") == "breaking")
  {
    "initial": false,
    "compatible": breaking.is_empty(),
    "breakingCount": breaking.length(),
    "changes": Json::array(changes),
  }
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
