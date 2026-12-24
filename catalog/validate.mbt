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
fn validate_spec_inner(spec : Json) -> Unit raise DefinitionSpecError {
  validate_need(
    validate_s(spec, "type") == "query" &&
    validate_s(spec, "risk") == "R1" &&
    ["supplierId", "customerId"].contains(validate_s(spec, "subject")),
    "READ_ONLY_DEFINITION",
  )
  ignore(validate_required(spec, "name", 128))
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
