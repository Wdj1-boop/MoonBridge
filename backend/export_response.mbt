///|
/// Returns true when the request explicitly asks for a raw `text/csv`
/// response. Wildcards (`*/*`, `text/*`) intentionally keep the default JSON
/// envelope for backward compatibility, and `q=0` is treated as an explicit
/// refusal. Media types are matched case-insensitively and parameters are
/// ignored apart from the quality value.
fn accepts_csv_export(accept : String) -> Bool {
  for raw in accept.split(",") {
    let parts = raw.split(";").to_array()
    if parts.length() == 0 {
      continue
    }
    if parts[0].trim().to_lower() != "text/csv" {
      continue
    }
    let mut valid = true
    let mut refused = false
    for i in 1..<parts.length() {
      let lower = parts[i].trim().to_lower().to_owned()
      if lower.has_prefix("q=") {
        let value = lower[2:].trim().to_owned()
        if !csv_quality_valid(value) {
          valid = false
        } else if csv_quality_zero(value) {
          refused = true
        }
      }
    }
    if valid && !refused {
      return true
    }
  }
  false
}

///|
/// Quality values are `0` to `1` with at most three decimal digits (RFC 9110).
fn csv_quality_valid(value : String) -> Bool {
  let chars = value.to_array()
  if chars.length() == 0 || chars.length() > 5 {
    return false
  }
  let first = chars[0]
  if first != '0' && first != '1' {
    return false
  }
  let mut dot = false
  let mut fraction = 0
  for i in 1..<chars.length() {
    let c = chars[i]
    if c == '.' {
      if dot {
        return false
      }
      dot = true
    } else if c >= '0' && c <= '9' {
      if !dot {
        return false
      }
      fraction += 1
      if fraction > 3 || (first == '1' && c != '0') {
        return false
      }
    } else {
      return false
    }
  }
  true
}

///|
fn csv_quality_zero(value : String) -> Bool {
  for c in value.to_array() {
    if c != '0' && c != '.' {
      return false
    }
  }
  true
}

///|
fn csv_export_filename(route : String) -> String {
  if route == "/api/v1/audit/events/export" {
    "attachment; filename=\"audit-events.csv\""
  } else {
    "attachment; filename=\"alert-delivery-history.csv\""
  }
}

///|
/// Continuation metadata that mirrors the JSON export envelope as response
/// headers, so raw `text/csv` clients can still page safely without JSON
/// wrapping.
fn csv_export_headers(route : String, out : Json) -> Array[(String, String)] {
  let headers : Array[(String, String)] = [
    ("Content-Disposition", csv_export_filename(route)),
    ("X-MB-Next-Cursor", s(out, "nextCursor")),
    ("X-MB-Has-More", if flag(out, "hasMore") { "true" } else { "false" }),
    ("X-MB-Row-Count", n(out, "rowCount").to_string()),
    ("X-MB-Max-Rows", n(out, "maxRows").to_string()),
    ("X-MB-Truncated", if flag(out, "truncated") { "true" } else { "false" }),
  ]
  if route == "/api/v1/alerts/deliveries/export" {
    headers.push(("X-MB-Retention-Days", n(out, "retentionDays").to_string()))
  }
  headers
}

///|
/// Split a CSV payload on line boundaries into bounded chunks without changing
/// a single code unit, so callers write and flush incrementally.
fn csv_response_chunks(csv : String) -> Array[String] {
  let chunks : Array[String] = []
  let mut chunk = StringBuilder()
  let mut chunk_len = 0
  let mut first = true
  for line in csv.split("\r\n") {
    if !first {
      chunk.write_string("\r\n")
      chunk_len += 2
    }
    first = false
    let owned = line.to_owned()
    chunk_len += owned.length()
    chunk.write_string(owned)
    if chunk_len >= 32768 {
      chunks.push(chunk.to_string())
      chunk = StringBuilder()
      chunk_len = 0
    }
  }
  if chunk_len > 0 {
    chunks.push(chunk.to_string())
  }
  chunks
}

///|
/// Write a CSV export incrementally in bounded chunks and flush between chunks
/// so large exports do not require one monolithic buffered response body.
async fn write_csv_response(conn : @http.ServerConnection, csv : String) -> Unit {
  for chunk in csv_response_chunks(csv) {
    conn.text.write(chunk)
    conn.flush_partial_data()
  }
}
