///|
// Report write endpoints parse request text fields strictly: a value of the wrong
// JSON type fails closed with 422 instead of collapsing to `""`. The collapse was
// observable: a non-string `id` made `/api/v1/reports/save` and
// `/api/v1/report-templates/save` fall into their create branch (duplicating a
// record instead of updating the addressed one), and a non-string
// `description`/`ownerType`/`fileType`/`note` was silently dropped or replaced by
// a default. `null` keeps meaning "absent" so partial updates still inherit the
// stored value.

///|
fn report_request_text(b : Json, key : String, code : String) -> String raise {
  match get(b, key) {
    Json::Null => ""
    String(value) => value
    _ => {
      check(false, 422, code)
      ""
    }
  }
}

///|
/// Identifier precedence (`id`, then its alias) with the same strict typing, so a
/// malformed identifier is rejected instead of silently selecting the create
/// branch or an empty identifier.
fn report_request_id(
  b : Json,
  primary : String,
  fallbackKey : String,
  code : String,
) -> String raise {
  let first = report_request_text(b, primary, code)
  if !first.is_empty() {
    first
  } else {
    report_request_text(b, fallbackKey, code)
  }
}

///|
/// String-array fields reject non-string elements instead of silently dropping
/// them (for example a template grant whose `actions` contained a number).
fn report_request_texts(
  b : Json,
  key : String,
  code : String,
) -> Array[String] raise {
  match get(b, key) {
    Json::Null => []
    Array(values) => {
      let result : Array[String] = []
      for item in values {
        match item {
          String(value) => result.push(value)
          _ => check(false, 422, code)
        }
      }
      result
    }
    _ => {
      check(false, 422, code)
      []
    }
  }
}

///|
/// Optional integer field: absent or `null` keeps the default; any other JSON
/// type, a fractional number or a value outside the Int32 range fails closed
/// with the caller's error code instead of collapsing to 0 via `n()`.
fn report_request_int(
  b : Json,
  key : String,
  fallback : Int32,
  code : String,
) -> Int32 raise {
  match get(b, key) {
    Json::Null => fallback
    Number(value, ..) => {
      check(value >= -2147483648.0 && value <= 2147483647.0, 422, code)
      let converted = value.to_int()
      check(converted.to_double() == value, 422, code)
      converted
    }
    _ => {
      check(false, 422, code)
      fallback
    }
  }
}

///|
/// Optional object field (drilldown `filters` placeholder): absent, `null` and
/// an object are accepted; scalar and array values fail closed.
fn report_request_object_or_null(
  b : Json,
  key : String,
  code : String,
) -> Unit raise {
  match get(b, key) {
    Json::Null => ()
    Object(_) => ()
    _ => check(false, 422, code)
  }
}

///|
/// Optional object field: absent or `null` returns `fallback`; an object is
/// returned as-is; any other JSON type fails closed instead of being silently
/// replaced by an empty object or another fallback definition.
fn report_request_object(
  b : Json,
  key : String,
  fallback : Json,
  code : String,
) -> Json raise {
  match get(b, key) {
    Json::Null => fallback
    Object(_) => get(b, key)
    _ => {
      check(false, 422, code)
      fallback
    }
  }
}

///|
/// Optional array field (legacy top-level report draft fields): absent, `null`
/// and an array are accepted; scalar and object values fail closed.
fn report_request_array_or_null(
  b : Json,
  key : String,
  code : String,
) -> Unit raise {
  match get(b, key) {
    Json::Null => ()
    Array(_) => ()
    _ => check(false, 422, code)
  }
}

///|
/// Required text field with the endpoint's own error code: wrong JSON types,
/// blank values, embedded NUL and over-length values all fail closed.
fn report_request_required_text(
  b : Json,
  key : String,
  limit : Int32,
  code : String,
) -> String raise {
  let value = report_request_text(b, key, code)
  check(
    !value.trim().is_empty() &&
    value.length() <= limit &&
    !value.contains("\u0000"),
    422,
    code,
  )
  value
}
