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
