///|
/// Offline manifest, retention policy, and purge receipt parsing for the audit
/// archive verifier. Every parser fails closed: unknown fields, missing fields,
/// unsafe identifiers, or malformed timestamps reject the whole document.

///|
#derive(Debug, Eq)
suberror AuditError {
  ArchiveRejected(String)
}

///|
struct RunInfo {
  run_id : String
  status : String
  started_ms : Int64
  finished_ms : Int64?
  first_seq : Int64?
  last_seq : Int64?
  item_count : Int64
  digest : String
  artifact : String
  pending : Array[Int64]
}

///|
struct ArchiveManifest {
  database : String
  exported_at_ms : Int64
  runs : Array[RunInfo]
}

///|
struct HoldInfo {
  id : String
  reason : String
  all : Bool
  run_ids : Array[String]
  from_ms : Int64?
  to_ms : Int64?
}

///|
struct RetentionPolicy {
  retention_days : Int64
  approved_by : String
  approved_at_ms : Int64
  holds : Array[HoldInfo]
  digest : String
}

///|
struct PurgeReceipt {
  run_id : String
  artifact : String
  digest : String
  item_count : Int64
  seqs : Array[Int64]
  bytes : Int64
  deleted_at_ms : Int64
  policy_digest : String
  approved_by : String
  approved_at_ms : Int64
}

///|
fn parse_json_document(text : String, path : String) -> Json raise AuditError {
  try {
    @json.parse(text, reject_duplicate_keys=true)
  } catch {
    _ => raise ArchiveRejected(path + " is not valid JSON")
  }
}

///|
fn as_object(value : Json, path : String) -> Map[String, Json] raise AuditError {
  match value {
    Json::Object(map) => map
    _ => raise ArchiveRejected(path + " must be a JSON object")
  }
}

///|
fn as_array(value : Json, path : String) -> Array[Json] raise AuditError {
  match value {
    Json::Array(items) => items
    _ => raise ArchiveRejected(path + " must be a JSON array")
  }
}

///|
fn as_string(value : Json, path : String) -> String raise AuditError {
  match value {
    Json::String(text) => text
    _ => raise ArchiveRejected(path + " must be a string")
  }
}

///|
fn as_bool(value : Json, path : String) -> Bool raise AuditError {
  match value {
    Json::True => true
    Json::False => false
    _ => raise ArchiveRejected(path + " must be a boolean")
  }
}

///|
fn as_int(value : Json, path : String) -> Int64 raise AuditError {
  match value {
    Json::Number(number, ..) => {
      let converted = number.to_int64()
      if converted.to_double() != number ||
        converted > 9007199254740991L ||
        converted < -9007199254740991L {
        raise ArchiveRejected(path + " must be an exact integer")
      }
      converted
    }
    _ => raise ArchiveRejected(path + " must be an integer")
  }
}

///|
fn is_json_null(value : Json) -> Bool {
  value == @json.null
}

///|
fn field(
  map : Map[String, Json],
  key : String,
  path : String,
) -> Json raise AuditError {
  match map.get(key) {
    Some(value) => value
    None => raise ArchiveRejected(path + "." + key + " is required")
  }
}

///|
fn reject_unknown(
  map : Map[String, Json],
  allowed : Array[String],
  path : String,
) -> Unit raise AuditError {
  for key, _ in map {
    if !allowed.contains(key) {
      raise ArchiveRejected(path + " has unknown field " + key)
    }
  }
}

///|
fn is_safe_id(value : String) -> Bool {
  if value.length() == 0 || value.length() > 128 {
    return false
  }
  for character in value.to_array() {
    let code = character.to_int()
    let allowed = (code >= 48 && code <= 57) ||
      (code >= 65 && code <= 90) ||
      (code >= 97 && code <= 122) ||
      code == 45 ||
      code == 95 ||
      code == 46
    if !allowed {
      return false
    }
  }
  value != "." && value != ".."
}

///|
fn require_safe_id(value : String, path : String) -> Unit raise AuditError {
  if !is_safe_id(value) {
    raise ArchiveRejected(path + " is not a safe identifier")
  }
}

///|
fn is_lower_hex64(value : String) -> Bool {
  if value.length() != 64 {
    return false
  }
  for character in value.to_array() {
    let code = character.to_int()
    if !((code >= 48 && code <= 57) || (code >= 97 && code <= 102)) {
      return false
    }
  }
  true
}

///|
fn parse_time(value : String, path : String) -> Int64 raise AuditError {
  match @kernel.parse_rfc3339_ms(value) {
    Ok(milliseconds) => milliseconds
    Err(_) => raise ArchiveRejected(path + " is not a valid RFC 3339 timestamp")
  }
}

///|
fn parse_nullable_time(value : Json, path : String) -> Int64? raise AuditError {
  if is_json_null(value) {
    None
  } else {
    Some(parse_time(as_string(value, path), path))
  }
}

///|
fn parse_nullable_int(value : Json, path : String) -> Int64? raise AuditError {
  if is_json_null(value) {
    None
  } else {
    Some(as_int(value, path))
  }
}

///|
fn parse_sorted_seqs(value : Json, path : String) -> Array[Int64] raise AuditError {
  let items = as_array(value, path)
  let seqs : Array[Int64] = []
  let mut previous = 0L
  for item in items {
    let seq = as_int(item, path)
    if seq < 1L {
      raise ArchiveRejected(path + " must contain positive sequence numbers")
    }
    if seq <= previous {
      raise ArchiveRejected(path + " must be strictly increasing")
    }
    previous = seq
    seqs.push(seq)
  }
  seqs
}

///|
fn pad2(value : Int64) -> String {
  if value < 10L {
    "0" + value.to_string()
  } else {
    value.to_string()
  }
}

///|
fn pad4(value : Int64) -> String {
  let text = value.to_string()
  if value >= 1000L {
    text
  } else if value >= 100L {
    "0" + text
  } else if value >= 10L {
    "00" + text
  } else {
    "000" + text
  }
}

///|
/// Format epoch milliseconds as a UTC RFC 3339 timestamp for receipts and reports.
fn format_utc(milliseconds : Int64) -> String {
  let days = milliseconds / 86400000L
  let remainder = milliseconds % 86400000L
  let shifted = days + 719468L
  let era = (if shifted >= 0L { shifted } else { shifted - 146096L }) / 146097L
  let doe = shifted - era * 146097L
  let yoe = (doe - doe / 1460L + doe / 36524L - doe / 146096L) / 365L
  let year_base = yoe + era * 400L
  let doy = doe - (365L * yoe + yoe / 4L - yoe / 100L)
  let mp = (5L * doy + 2L) / 153L
  let day = doy - (153L * mp + 2L) / 5L + 1L
  let month = if mp < 10L { mp + 3L } else { mp - 9L }
  let year = if month <= 2L { year_base + 1L } else { year_base }
  let hour = remainder / 3600000L
  let minute = remainder % 3600000L / 60000L
  let second = remainder % 60000L / 1000L
  pad4(year) +
  "-" +
  pad2(month) +
  "-" +
  pad2(day) +
  "T" +
  pad2(hour) +
  ":" +
  pad2(minute) +
  ":" +
  pad2(second) +
  "Z"
}

///|
fn parse_run(item : Json, path : String) -> RunInfo raise AuditError {
  let map = as_object(item, path)
  reject_unknown(
    map,
    [
      "runId", "status", "started", "finished", "firstSeq", "lastSeq",
      "itemCount", "digest", "artifact", "pendingSeq",
    ],
    path,
  )
  let run_id = as_string(field(map, "runId", path), path + ".runId")
  require_safe_id(run_id, path + ".runId")
  let status = as_string(field(map, "status", path), path + ".status")
  if status != "SUCCEEDED" && status != "FAILED" && status != "RUNNING" {
    raise ArchiveRejected(path + ".status is not a known archive run status")
  }
  let started_ms = parse_time(
    as_string(field(map, "started", path), path + ".started"),
    path + ".started",
  )
  let finished_ms = parse_nullable_time(
    field(map, "finished", path),
    path + ".finished",
  )
  let first_seq = parse_nullable_int(
    field(map, "firstSeq", path),
    path + ".firstSeq",
  )
  let last_seq = parse_nullable_int(
    field(map, "lastSeq", path),
    path + ".lastSeq",
  )
  let item_count = as_int(
    field(map, "itemCount", path),
    path + ".itemCount",
  )
  if item_count < 0L || item_count > 1000000L {
    raise ArchiveRejected(path + ".itemCount is out of range")
  }
  let digest = as_string(field(map, "digest", path), path + ".digest")
  let artifact = as_string(field(map, "artifact", path), path + ".artifact")
  let pending = parse_sorted_seqs(
    field(map, "pendingSeq", path),
    path + ".pendingSeq",
  )
  if first_seq is Some(value) && value < 1L {
    raise ArchiveRejected(path + ".firstSeq must be positive")
  }
  if last_seq is Some(value) && value < 0L {
    raise ArchiveRejected(path + ".lastSeq must not be negative")
  }
  if status == "SUCCEEDED" {
    match finished_ms {
      None => raise ArchiveRejected(path + ".finished is required for SUCCEEDED runs")
      Some(finished) =>
        if finished < started_ms {
          raise ArchiveRejected(path + ".finished precedes .started")
        }
    }
    match last_seq {
      None => raise ArchiveRejected(path + ".lastSeq is required for SUCCEEDED runs")
      Some(bound) => {
        if pending.length() > 0 && pending[pending.length() - 1] > bound {
          raise ArchiveRejected(path + ".pendingSeq exceeds .lastSeq")
        }
        if item_count == 0L {
          if first_seq is Some(_) {
            raise ArchiveRejected(path + ".firstSeq must be null for empty runs")
          }
          if digest != sha256_empty() {
            raise ArchiveRejected(path + ".digest must be the empty digest")
          }
          if artifact != "" {
            raise ArchiveRejected(path + ".artifact must be empty for empty runs")
          }
        } else {
          match first_seq {
            None => raise ArchiveRejected(path + ".firstSeq is required when events were archived")
            Some(first) =>
              if first > bound {
                raise ArchiveRejected(path + ".firstSeq exceeds .lastSeq")
              }
          }
          if !is_lower_hex64(digest) {
            raise ArchiveRejected(path + ".digest must be a lowercase SHA-256 hex digest")
          }
          if artifact != run_id + ".jsonl" {
            raise ArchiveRejected(path + ".artifact must equal <runId>.jsonl")
          }
        }
      }
    }
  } else {
    let running = status == "RUNNING"
    if running && finished_ms is Some(_) {
      raise ArchiveRejected(path + ".finished must be null for RUNNING runs")
    }
    if !running && finished_ms is None {
      raise ArchiveRejected(path + ".finished is required for finished runs")
    }
    if first_seq is Some(_) || last_seq is Some(_) {
      raise ArchiveRejected(path + " must not carry sequence bounds when incomplete")
    }
    if item_count != 0L || digest != "" || artifact != "" || pending.length() > 0 {
      raise ArchiveRejected(path + " must not carry archived data when incomplete")
    }
  }
  {
    run_id,
    status,
    started_ms,
    finished_ms,
    first_seq,
    last_seq,
    item_count,
    digest,
    artifact,
    pending,
  }
}

///|
fn parse_manifest(text : String) -> ArchiveManifest raise AuditError {
  let root = as_object(parse_json_document(text, "manifest"), "manifest")
  reject_unknown(root, ["format", "database", "exportedAt", "runs"], "manifest")
  let format = as_string(field(root, "format", "manifest"), "manifest.format")
  if format != "moonbridge-audit-archive-manifest/1" {
    raise ArchiveRejected("manifest.format is not moonbridge-audit-archive-manifest/1")
  }
  let database = as_string(field(root, "database", "manifest"), "manifest.database")
  require_safe_id(database, "manifest.database")
  let exported_at_ms = parse_time(
    as_string(field(root, "exportedAt", "manifest"), "manifest.exportedAt"),
    "manifest.exportedAt",
  )
  let items = as_array(field(root, "runs", "manifest"), "manifest.runs")
  let runs : Array[RunInfo] = []
  let seen : Map[String, Bool] = Map([])
  for index, item in items {
    let path = "manifest.runs[" + index.to_string() + "]"
    let run = parse_run(item, path)
    if seen.get(run.run_id) is Some(_) {
      raise ArchiveRejected(path + ".runId is duplicated")
    }
    seen[run.run_id] = true
    runs.push(run)
  }
  { database, exported_at_ms, runs }
}

///|
fn parse_policy(bytes : Bytes) -> RetentionPolicy raise AuditError {
  let text = try {
    @utf8.decode(bytes[:], ignore_bom=false)
  } catch {
    _ => raise ArchiveRejected("policy is not valid UTF-8")
  }
  let digest = sha256_hex(bytes[:])
  let root = as_object(parse_json_document(text, "policy"), "policy")
  reject_unknown(
    root,
    ["format", "retentionDays", "approvedBy", "approvedAt", "legalHolds"],
    "policy",
  )
  let format = as_string(field(root, "format", "policy"), "policy.format")
  if format != "moonbridge-audit-retention-policy/1" {
    raise ArchiveRejected("policy.format is not moonbridge-audit-retention-policy/1")
  }
  let retention_days = as_int(
    field(root, "retentionDays", "policy"),
    "policy.retentionDays",
  )
  if retention_days < 1L || retention_days > 3650L {
    raise ArchiveRejected("policy.retentionDays must be between 1 and 3650")
  }
  let approved_by = as_string(field(root, "approvedBy", "policy"), "policy.approvedBy")
  if approved_by.trim().length() == 0 || approved_by.length() > 200 {
    raise ArchiveRejected("policy.approvedBy must be a non-empty approval identity")
  }
  let approved_at_ms = parse_time(
    as_string(field(root, "approvedAt", "policy"), "policy.approvedAt"),
    "policy.approvedAt",
  )
  let holds : Array[HoldInfo] = []
  let seen_ids : Map[String, Bool] = Map([])
  match root.get("legalHolds") {
    Some(value) => {
      let items = as_array(value, "policy.legalHolds")
      for index, item in items {
        let path = "policy.legalHolds[" + index.to_string() + "]"
        let map = as_object(item, path)
        reject_unknown(map, ["id", "reason", "all", "runIds", "from", "to"], path)
        let id = as_string(field(map, "id", path), path + ".id")
        require_safe_id(id, path + ".id")
        if seen_ids.get(id) is Some(_) {
          raise ArchiveRejected(path + ".id is duplicated")
        }
        seen_ids[id] = true
        let reason = as_string(field(map, "reason", path), path + ".reason")
        if reason.trim().length() == 0 || reason.length() > 200 {
          raise ArchiveRejected(path + ".reason must be a non-empty explanation")
        }
        let mut all = false
        match map.get("all") {
          Some(flag) => all = as_bool(flag, path + ".all")
          None => ()
        }
        let run_ids : Array[String] = []
        match map.get("runIds") {
          Some(list) => {
            let entries = as_array(list, path + ".runIds")
            for entry in entries {
              let run_id = as_string(entry, path + ".runIds")
              require_safe_id(run_id, path + ".runIds")
              if run_ids.contains(run_id) {
                raise ArchiveRejected(path + ".runIds contains a duplicate")
              }
              run_ids.push(run_id)
            }
          }
          None => ()
        }
        let from_ms = match map.get("from") {
          Some(value) => parse_nullable_time(value, path + ".from")
          None => None
        }
        let to_ms = match map.get("to") {
          Some(value) => parse_nullable_time(value, path + ".to")
          None => None
        }
        if all {
          if run_ids.length() > 0 || from_ms is Some(_) || to_ms is Some(_) {
            raise ArchiveRejected(path + " cannot combine all with runIds or a time window")
          }
        } else if run_ids.length() == 0 && from_ms is None && to_ms is None {
          raise ArchiveRejected(path + " must constrain at least one run or time window")
        }
        match (from_ms, to_ms) {
          (Some(from), Some(to)) =>
            if from > to {
              raise ArchiveRejected(path + ".from is after .to")
            }
          _ => ()
        }
        holds.push({ id, reason, all, run_ids, from_ms, to_ms })
      }
    }
    None => ()
  }
  { retention_days, approved_by, approved_at_ms, holds, digest }
}

///|
fn receipt_file_name(run_id : String) -> String {
  "purge-" + run_id + ".json"
}

///|
fn is_receipt_file_name(name : String) -> Bool {
  name.has_prefix("purge-") && name.has_suffix(".json")
}

///|
fn parse_receipt(text : String) -> PurgeReceipt raise AuditError {
  let root = as_object(parse_json_document(text, "receipt"), "receipt")
  reject_unknown(
    root,
    [
      "format", "runId", "artifact", "digest", "itemCount", "seqs", "bytes",
      "deletedAt", "policyDigest", "approvedBy", "approvedAt",
    ],
    "receipt",
  )
  let format = as_string(field(root, "format", "receipt"), "receipt.format")
  if format != "moonbridge-audit-purge-receipt/1" {
    raise ArchiveRejected("receipt.format is not moonbridge-audit-purge-receipt/1")
  }
  let run_id = as_string(field(root, "runId", "receipt"), "receipt.runId")
  require_safe_id(run_id, "receipt.runId")
  let artifact = as_string(field(root, "artifact", "receipt"), "receipt.artifact")
  if artifact != run_id + ".jsonl" {
    raise ArchiveRejected("receipt.artifact must equal <runId>.jsonl")
  }
  let digest = as_string(field(root, "digest", "receipt"), "receipt.digest")
  if !is_lower_hex64(digest) {
    raise ArchiveRejected("receipt.digest must be a lowercase SHA-256 hex digest")
  }
  let item_count = as_int(
    field(root, "itemCount", "receipt"),
    "receipt.itemCount",
  )
  let seqs = parse_sorted_seqs(field(root, "seqs", "receipt"), "receipt.seqs")
  if item_count != seqs.length().to_int64() || item_count <= 0L {
    raise ArchiveRejected("receipt.itemCount must match the archived sequence list")
  }
  let bytes = as_int(field(root, "bytes", "receipt"), "receipt.bytes")
  if bytes < 1L {
    raise ArchiveRejected("receipt.bytes must be positive")
  }
  let deleted_at_ms = parse_time(
    as_string(field(root, "deletedAt", "receipt"), "receipt.deletedAt"),
    "receipt.deletedAt",
  )
  let policy_digest = as_string(
    field(root, "policyDigest", "receipt"),
    "receipt.policyDigest",
  )
  if !is_lower_hex64(policy_digest) {
    raise ArchiveRejected(
      "receipt.policyDigest must be a lowercase SHA-256 hex digest",
    )
  }
  let approved_by = as_string(
    field(root, "approvedBy", "receipt"),
    "receipt.approvedBy",
  )
  if approved_by.trim().length() == 0 || approved_by.length() > 200 {
    raise ArchiveRejected("receipt.approvedBy must be a non-empty identity")
  }
  let approved_at_ms = parse_time(
    as_string(field(root, "approvedAt", "receipt"), "receipt.approvedAt"),
    "receipt.approvedAt",
  )
  {
    run_id,
    artifact,
    digest,
    item_count,
    seqs,
    bytes,
    deleted_at_ms,
    policy_digest,
    approved_by,
    approved_at_ms,
  }
}
