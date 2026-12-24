///|
/// Shared pure capability contract rules used by the backend publication
/// workflow and offline definition migration tooling. Keeping the comparison
/// and validation rules here guarantees both paths classify contract changes
/// identically.

///|
fn compat_obj(j : Json) -> Map[String, Json] {
  match j {
    Json::Object(m) => m
    _ => {}
  }
}

///|
fn compat_arr(j : Json) -> Array[Json] {
  match j {
    Json::Array(a) => a
    _ => []
  }
}

///|
fn compat_get(j : Json, k : String) -> Json {
  compat_obj(j).get(k).unwrap_or(@json.null)
}

///|
fn compat_str(j : Json) -> String {
  match j {
    Json::String(s) => s
    _ => ""
  }
}

///|
fn compat_strings(j : Json) -> Array[String] {
  compat_arr(j).map(compat_str)
}

///|
fn compat_reason(field : String, metric : Bool) -> String {
  if metric {
    match field {
      "label" => "DISPLAY_FIELD_CHANGED"
      "keywords" => "PLANNING_METADATA_CHANGED"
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
      "keywords" => "PLANNING_METADATA_CHANGED"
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
  // Display labels, display names and deterministic planner keywords are
  // non-executable metadata: changing them does not alter results. Every
  // other field (including anything unknown to this build) stays breaking.
  let compatible = field == "keywords" ||
    (!metric && field == "name") ||
    (metric && field == "label")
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
    let a = compat_strings(before)..sort()
    let b = compat_strings(after)..sort()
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
  for item in compat_arr(compat_get(spec, "metrics")) {
    let code = compat_str(compat_get(item, "code"))
    if !code.is_empty() {
      metrics[code] = item
    }
  }
  metrics
}

///|
/// Compares a candidate spec with the currently published spec (`@json.null`
/// when the capability has no published version yet). The result lists every
/// difference and whether any of them is breaking. Classification is
/// conservative: only display names, metric labels and planner keywords are
/// compatible; every other difference (including an unknown field) is
/// reported as breaking.
pub fn contract_compat(previous : Json, next : Json) -> Json {
  if previous == @json.null {
    return {
      "initial": true,
      "compatible": true,
      "breakingCount": 0,
      "changes": Json::array([]),
    }
  }
  let changes : Array[Json] = []
  let prev_map = compat_obj(previous)
  let next_map = compat_obj(next)
  for key in compat_keys(prev_map, next_map) {
    if key == "metrics" {
      continue
    }
    let before = compat_get(previous, key)
    let after = compat_get(next, key)
    if !compat_same(key, before, after) {
      changes.push(compat_change(key, key, false, before, after))
    }
  }
  let prev_metrics = compat_metrics(previous)
  let next_metrics = compat_metrics(next)
  for code in compat_keys(prev_metrics, next_metrics) {
    match (prev_metrics.get(code), next_metrics.get(code)) {
      (Some(before), Some(after)) => {
        for field in compat_keys(compat_obj(before), compat_obj(after)) {
          if field == "code" {
            continue
          }
          let old = compat_get(before, field)
          let value = compat_get(after, field)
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
  let breaking = changes.filter(change => compat_str(compat_get(change, "kind")) == "breaking")
  {
    "initial": false,
    "compatible": breaking.is_empty(),
    "breakingCount": breaking.length(),
    "changes": Json::array(changes),
  }
}
