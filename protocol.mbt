///| Strict protocol parsing and bounded JSON validation (design section 4.1/4.2).

///|
pub const MAX_REQUEST_BYTES : Int = 65536
pub const MAX_NESTING_DEPTH : Int = 16
pub const MAX_STRING_CODE_UNITS : Int = 8192
pub const MAX_ARRAY_ITEMS : Int = 256
pub const MAX_OBJECT_PROPERTIES : Int = 64

///|
fn json_limits_inner(value : Json, depth : Int) -> Result[Unit, ErrorCode] {
  if depth > MAX_NESTING_DEPTH {
    return Err(SCHEMA_INVALID)
  }
  match value {
    Json::Null | Json::True | Json::False => Ok(())
    Json::Number(number, ..) => if number.is_finite() { Ok(()) } else { Err(SCHEMA_INVALID) }
    Json::String(text) => {
      if text.code_units().length() > MAX_STRING_CODE_UNITS ||
        !is_valid_utf16_string(text) {
        return Err(SCHEMA_INVALID)
      }
      Ok(())
    }
    Json::Array(items) => {
      if items.length() > MAX_ARRAY_ITEMS {
        return Err(SCHEMA_INVALID)
      }
      for item in items {
        match json_limits_inner(item, depth + 1) {
          Ok(_) => ()
          Err(err) => return Err(err)
        }
      }
      Ok(())
    }
    Json::Object(map) => {
      if map.length() > MAX_OBJECT_PROPERTIES {
        return Err(SCHEMA_INVALID)
      }
      for key, child in map {
        if key.code_units().length() > MAX_STRING_CODE_UNITS ||
          !is_valid_utf16_string(key) {
          return Err(SCHEMA_INVALID)
        }
        match json_limits_inner(child, depth + 1) {
          Ok(_) => ()
          Err(err) => return Err(err)
        }
      }
      Ok(())
    }
  }
}

///|
pub fn validate_json_limits(value : Json) -> Result[Unit, ErrorCode] {
  json_limits_inner(value, 0)
}

///|
pub fn parse_json_text_strict(text : String) -> Result[Json, ErrorCode] {
  let encoded = @utf8.encode(text)
  if encoded.length() > MAX_REQUEST_BYTES {
    return Err(SCHEMA_INVALID)
  }
  let parsed = try {
    @json.parse(
      text,
      reject_duplicate_keys=true,
      preserve_number_repr=true,
    )
  } catch {
    _ => return Err(SCHEMA_INVALID)
  }
  match validate_json_limits(parsed) {
    Ok(_) => Ok(parsed)
    Err(err) => Err(err)
  }
}

///|
pub fn parse_json_bytes_strict(input : BytesView) -> Result[Json, ErrorCode] {
  if input.length() > MAX_REQUEST_BYTES {
    return Err(SCHEMA_INVALID)
  }
  let text = try {
    @utf8.decode(input, ignore_bom=false)
  } catch {
    _ => return Err(SCHEMA_INVALID)
  }
  parse_json_text_strict(text)
}

///|
#derive(Eq)
pub(all) enum EnvelopeMode {
  Query
  DryRun
  Commit
}

///|
pub fn EnvelopeMode::wire_name(self : EnvelopeMode) -> String {
  match self {
    Query => "query"
    DryRun => "dryrun"
    Commit => "commit"
  }
}



///|
pub(all) struct ParsedEnvelope {
  request_id : String
  capability : String
  contract_version : String
  mode : EnvelopeMode
  idempotency_key : String
  deadline_ms : Int64
  params : Json
  trace_parent : String
  dry_run_id : String?
  expected_version : Int64?
  params_hash : String?
  approval_id : String?
}

///|
fn is_ascii_alnum(code : Int) -> Bool {
  (code >= 48 && code <= 57) || (code >= 65 && code <= 90) || (code >= 97 && code <= 122)
}

///|
fn is_safe_id(value : String, min_len : Int, max_len : Int) -> Bool {
  let chars = value.to_array()
  let len = chars.length()
  if len < min_len || len > max_len {
    return false
  }
  for ch in chars {
    let code = ch.to_int()
    if !is_ascii_alnum(code) && code != 46 && code != 95 && code != 45 && code != 58 {
      return false
    }
  }
  true
}

///|
fn is_hex_code(code : Int) -> Bool {
  (code >= 48 && code <= 57) || (code >= 65 && code <= 70) || (code >= 97 && code <= 102)
}

///|
fn is_hex_run(chars : Array[Char], start : Int, count : Int) -> Bool {
  for i in 0..<(count) {
    if !is_hex_code(chars[start + i].to_int()) {
      return false
    }
  }
  true
}

///|
fn is_capability_name(value : String) -> Bool {
  let chars = value.to_array()
  let len = chars.length()
  if len < 3 || len > 128 {
    return false
  }
  let first = chars[0].to_int()
  if first < 97 || first > 122 {
    return false
  }
  let mut i = 1
  while i < len && chars[i].to_int() != 46 {
    let code = chars[i].to_int()
    if !((code >= 97 && code <= 122) || (code >= 48 && code <= 57)) {
      return false
    }
    i = i + 1
  }
  let mut segments = 0
  while i < len {
    if chars[i].to_int() != 46 || i + 1 >= len {
      return false
    }
    i = i + 1
    let first_after_dot = chars[i].to_int()
    if first_after_dot < 97 || first_after_dot > 122 {
      return false
    }
    i = i + 1
    while i < len && chars[i].to_int() != 46 {
      let code = chars[i].to_int()
      if !((code >= 97 && code <= 122) || (code >= 48 && code <= 57) || code == 95) {
        return false
      }
      i = i + 1
    }
    segments = segments + 1
  }
  segments > 0
}

///|
fn is_contract_version(value : String) -> Bool {
  let chars = value.to_array()
  let len = chars.length()
  if len < 5 || len > 32 {
    return false
  }
  let mut dots = 0
  let mut digits_in_part = 0
  for i in 0..<len {
    let code = chars[i].to_int()
    if code >= 48 && code <= 57 {
      digits_in_part = digits_in_part + 1
    } else if code == 46 {
      if digits_in_part == 0 || i + 1 >= len {
        return false
      }
      dots = dots + 1
      digits_in_part = 0
    } else {
      return false
    }
  }
  dots == 2 && digits_in_part > 0
}

///|
fn hex_run_all_zero(chars : Array[Char], start : Int, count : Int) -> Bool {
  for i in 0..<count {
    if chars[start + i].to_int() != 48 {
      return false
    }
  }
  true
}

///|
fn is_traceparent(value : String) -> Bool {
  let chars = value.to_array()
  if chars.length() != 55 {
    return false
  }
  if chars[2].to_int() != 45 || chars[35].to_int() != 45 || chars[52].to_int() != 45 {
    return false
  }
  if !is_hex_run(chars, 0, 2) || !is_hex_run(chars, 3, 32) ||
    !is_hex_run(chars, 36, 16) || !is_hex_run(chars, 53, 2) {
    return false
  }
  let version_ff = chars[0].to_int() == 102 && chars[1].to_int() == 102
  !version_ff && !hex_run_all_zero(chars, 3, 32) &&
    !hex_run_all_zero(chars, 36, 16)
}

///|
fn is_envelope_key(key : String) -> Bool {
  match key {
    "protocolVersion" | "requestId" | "capability" | "contractVersion" |
    "mode" | "idempotencyKey" | "deadline" | "params" | "traceparent" |
    "dryRunId" | "expectedVersion" | "paramsHash" | "approvalId" => true
    _ => false
  }
}

///|
fn envelope_string(map : Map[String, Json], key : String) -> Result[String, ErrorCode] {
  match map.get(key) {
    Some(Json::String(value)) => Ok(value)
    _ => Err(SCHEMA_INVALID)
  }
}

///|
fn envelope_expected_version(map : Map[String, Json]) -> Result[Int64, ErrorCode] {
  match map.get("expectedVersion") {
    Some(Json::Number(number, ..)) => {
      if !number.is_finite() || number < 0.0 || number > 9007199254740991.0 {
        return Err(SCHEMA_INVALID)
      }
      let value = number.to_int64()
      if value.to_double() != number {
        return Err(SCHEMA_INVALID)
      }
      Ok(value)
    }
    _ => Err(SCHEMA_INVALID)
  }
}

///|
pub fn parse_envelope(json : Json) -> Result[ParsedEnvelope, ErrorCode] {
  let map = match json {
    Json::Object(value) => value
    _ => return Err(SCHEMA_INVALID)
  }
  if map.length() > 13 {
    return Err(SCHEMA_INVALID)
  }
  for key, _ in map {
    if !is_envelope_key(key) {
      return Err(SCHEMA_INVALID)
    }
  }
  let protocol_version = match envelope_string(map, "protocolVersion") {
    Ok(value) => value
    Err(err) => return Err(err)
  }
  if protocol_version != "1.0" {
    return Err(SCHEMA_INVALID)
  }
  let request_id = match envelope_string(map, "requestId") {
    Ok(value) => value
    Err(err) => return Err(err)
  }
  if !is_safe_id(request_id, 1, 128) {
    return Err(SCHEMA_INVALID)
  }
  let capability = match envelope_string(map, "capability") {
    Ok(value) => value
    Err(err) => return Err(err)
  }
  if !is_capability_name(capability) {
    return Err(SCHEMA_INVALID)
  }
  let contract_version = match envelope_string(map, "contractVersion") {
    Ok(value) => value
    Err(err) => return Err(err)
  }
  if !is_contract_version(contract_version) {
    return Err(SCHEMA_INVALID)
  }
  let mode_name = match envelope_string(map, "mode") {
    Ok(value) => value
    Err(err) => return Err(err)
  }
  let mode = match mode_name {
    "query" => Query
    "dryrun" => DryRun
    "commit" => Commit
    _ => return Err(SCHEMA_INVALID)
  }
  let idempotency_key = match envelope_string(map, "idempotencyKey") {
    Ok(value) => value
    Err(err) => return Err(err)
  }
  if !is_safe_id(idempotency_key, 8, 128) {
    return Err(SCHEMA_INVALID)
  }
  let deadline_text = match envelope_string(map, "deadline") {
    Ok(value) => value
    Err(err) => return Err(err)
  }
  let deadline_ms = match parse_rfc3339_ms(deadline_text) {
    Ok(value) => value
    Err(err) => return Err(err)
  }
  let params = match map.get("params") {
    Some(Json::Object(payload)) => Json::object(payload)
    _ => return Err(SCHEMA_INVALID)
  }
  match validate_json_limits(params) {
    Ok(_) => ()
    Err(err) => return Err(err)
  }
  let trace_parent = match envelope_string(map, "traceparent") {
    Ok(value) => value
    Err(err) => return Err(err)
  }
  if !is_traceparent(trace_parent) {
    return Err(SCHEMA_INVALID)
  }
  let has_commit_only_field = map.contains("dryRunId") || map.contains("expectedVersion") ||
    map.contains("paramsHash") || map.contains("approvalId")
  if mode != Commit && has_commit_only_field {
    return Err(SCHEMA_INVALID)
  }
  let mut dry_run_id : String? = None
  let mut expected_version : Int64? = None
  let mut params_hash : String? = None
  let mut approval_id : String? = None
  if mode == Commit {
    let dry_run_text = match envelope_string(map, "dryRunId") {
      Ok(value) => value
      Err(err) => return Err(err)
    }
    if !is_safe_id(dry_run_text, 1, 128) {
      return Err(SCHEMA_INVALID)
    }
    dry_run_id = Some(dry_run_text)
    let version = match envelope_expected_version(map) {
      Ok(value) => value
      Err(err) => return Err(err)
    }
    expected_version = Some(version)
    let hash_text = match envelope_string(map, "paramsHash") {
      Ok(value) => value
      Err(err) => return Err(err)
    }
    if !is_safe_id(hash_text, 8, 256) {
      return Err(SCHEMA_INVALID)
    }
    params_hash = Some(hash_text)
    match map.get("approvalId") {
      Some(Json::String(value)) => {
        if !is_safe_id(value, 1, 128) {
          return Err(SCHEMA_INVALID)
        }
        approval_id = Some(value)
      }
      Some(_) => return Err(SCHEMA_INVALID)
      None => ()
    }
  }
  Ok({
    request_id,
    capability,
    contract_version,
    mode,
    idempotency_key,
    deadline_ms,
    params,
    trace_parent,
    dry_run_id,
    expected_version,
    params_hash,
    approval_id,
  })
}

///|
pub fn parse_request_bytes_strict(input : BytesView) -> Result[ParsedEnvelope, ErrorCode] {
  let json = match parse_json_bytes_strict(input) {
    Ok(value) => value
    Err(err) => return Err(err)
  }
  parse_envelope(json)
}

