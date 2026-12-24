///|
/// Shared validation rules for capability definitions. The same rules gate the
/// publication API and offline definition migration bundles; validation returns
/// the exact error code used by the backend so callers can surface a stable,
/// auditable reason.

///|
#derive(Debug)
suberror DefinitionSpecError {
  DefinitionSpecInvalid(String)
}

///|
fn validate_obj(j : Json) -> Map[String, Json] {
  match j {
    Json::Object(m) => m
    _ => {}
  }
}

///|
fn validate_arr(j : Json) -> Array[Json] {
  match j {
    Json::Array(a) => a
    _ => []
  }
}

///|
fn validate_get(j : Json, k : String) -> Json {
  validate_obj(j).get(k).unwrap_or(@json.null)
}

///|
fn validate_str(j : Json) -> String {
  match j {
    Json::String(s) => s
    _ => ""
  }
}

///|
fn validate_s(j : Json, k : String) -> String {
  validate_str(validate_get(j, k))
}

///|
fn validate_strings(j : Json) -> Array[String] {
  validate_arr(j).map(validate_str)
}

///|
fn validate_need(ok : Bool, code : String) -> Unit raise DefinitionSpecError {
  if !ok {
    raise DefinitionSpecInvalid(code)
  }
}

///|
fn validate_required(
  j : Json,
  key : String,
  limit : Int32,
) -> String raise DefinitionSpecError {
  let value = validate_s(j, key)
  validate_need(
    !value.trim().is_empty() &&
    value.length() <= limit &&
    !value.contains("\u0000"),
    "INVALID_" + key,
  )
  value
}

///|
fn validate_id_field(j : Json, key : String) -> String raise DefinitionSpecError {
  let value = validate_required(j, key, 128)
  for c in value {
    validate_need(
      (c >= '0' && c <= '9') ||
      (c >= 'A' && c <= 'Z') ||
      (c >= 'a' && c <= 'z') ||
      c == '_' ||
      c == '-' ||
      c == '.',
      "INVALID_ID",
    )
  }
  value
}

///|
/// Planner metadata is optional, non-executable UI/semantic text: whitespace
/// around the value is rejected, and control characters would let a keyword
/// smuggle line breaks or terminal escapes into prompts and logs.
fn validate_planner_text(value : String, limit : Int32) -> Bool {
  if value.trim().is_empty() || value.trim() != value || value.length() > limit {
    return false
  }
  for c in value {
    if c < ' ' || c.to_int() == 127 {
      return false
    }
  }
  true
}

///|
/// Validates an optional `keywords` array used by the deterministic planner
/// (`1..16` unique, trimmed strings of at most 32 UTF-16 code units).
fn validate_planner_keywords(
  j : Json,
  key : String,
) -> Unit raise DefinitionSpecError {
  if validate_get(j, key) == @json.null {
    return ()
  }
  let items = validate_arr(validate_get(j, key))
  validate_need(items.length() >= 1 && items.length() <= 16, "INVALID_KEYWORDS")
  let seen : Array[String] = []
  for item in items {
    match item {
      Json::String(_) => ()
      _ => validate_need(false, "INVALID_KEYWORDS")
    }
    let keyword = validate_str(item)
    validate_need(
      validate_planner_text(keyword, 32) && !seen.contains(keyword),
      "INVALID_KEYWORDS",
    )
    seen.push(keyword)
  }
}

///|
/// Validates an optional metric display label (trimmed, non-empty, at most 64
/// UTF-16 code units, no control characters).
fn validate_metric_label(m : Json) -> Unit raise DefinitionSpecError {
  if validate_get(m, "label") == @json.null {
    return ()
  }
  match validate_get(m, "label") {
    Json::String(_) => ()
    _ => validate_need(false, "INVALID_LABEL")
  }
  validate_need(
    validate_planner_text(validate_str(validate_get(m, "label")), 64),
    "INVALID_LABEL",
  )
}

///|
fn validate_spec_inner(spec : Json) -> Unit raise DefinitionSpecError {
  validate_need(
    validate_s(spec, "type") == "query" &&
    validate_s(spec, "risk") == "R1" &&
    ["supplierId", "customerId"].contains(validate_s(spec, "subject")),
    "READ_ONLY_DEFINITION",
  )
  ignore(validate_required(spec, "name", 128))
  validate_planner_keywords(spec, "keywords")
  let metrics = validate_arr(validate_get(spec, "metrics"))
  validate_need(metrics.length() > 0 && metrics.length() <= 12, "METRICS_REQUIRED")
  let keys : Array[String] = []
  for m in metrics {
    let code = validate_id_field(m, "code")
    validate_need(
      !keys.contains(code) && !validate_strings(validate_get(m, "states")).is_empty(),
      "INVALID_METRIC",
    )
    keys.push(code)
    validate_metric_label(m)
    validate_planner_keywords(m, "keywords")
    for k in ["key", "date", "source"] {
      ignore(validate_id_field(m, k))
    }
    validate_need(
      ["orders", "postings", "shipments", "purchases"].contains(validate_s(m, "source")),
      "SOURCE_NOT_ALLOWED",
    )
    if validate_s(m, "kind") == "difference" {
      ignore(validate_id_field(m, "left"))
      ignore(validate_id_field(m, "right"))
    } else {
      validate_need(validate_s(m, "kind") == "count", "UNSUPPORTED_METHOD")
    }
  }
}

///|
/// Validates a capability definition spec, returning the stable backend error
/// code when invalid or `None` when the spec is acceptable.
pub fn validate_definition_spec(spec : Json) -> String? {
  try {
    validate_spec_inner(spec)
    None
  } catch {
    DefinitionSpecInvalid(code) => Some(code)
  }
}
