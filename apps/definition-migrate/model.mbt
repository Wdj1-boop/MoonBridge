///|
/// Offline definition migration model. Parsers and planners fail closed:
/// malformed bundles, invalid specs, duplicate active definitions, or
/// unapproved breaking contract changes reject the whole plan.

///|
const BUNDLE_FORMAT : String = "moonbridge.definition-bundle/v1"

///|
const REPORT_FORMAT : String = "moonbridge-definition-migrate-report/1"

///|
#derive(Debug)
suberror MigrateError {
  MigrateRejected(String)
}

///|
struct BundleDefinition {
  code : String
  version : Int32
  spec : Json
}

///|
struct DefinitionBundle {
  definitions : Array[BundleDefinition]
}

///|
struct TargetSnapshot {
  published : Map[String, BundleDefinition]
  max_versions : Map[String, Int32]
}

///|
fn int_json(value : Int32) -> Json {
  Json::number(value.to_double(), repr=value.to_string())
}

///|
fn parse_json_document(text : String, path : String) -> Json raise MigrateError {
  try {
    @json.parse(text, reject_duplicate_keys=true)
  } catch {
    _ => raise MigrateRejected(path + " is not valid JSON")
  }
}

///|
fn as_object(value : Json, path : String) -> Map[String, Json] raise MigrateError {
  match value {
    Json::Object(map) => map
    _ => raise MigrateRejected(path + " must be a JSON object")
  }
}

///|
fn as_array(value : Json, path : String) -> Array[Json] raise MigrateError {
  match value {
    Json::Array(items) => items
    _ => raise MigrateRejected(path + " must be a JSON array")
  }
}

///|
fn as_string(value : Json, path : String) -> String raise MigrateError {
  match value {
    Json::String(text) => text
    _ => raise MigrateRejected(path + " must be a string")
  }
}

///|
fn as_int64(value : Json, path : String) -> Int64 raise MigrateError {
  match value {
    Json::Number(number, ..) => {
      let converted = number.to_int64()
      if converted.to_double() != number ||
        converted > 9007199254740991L ||
        converted < -9007199254740991L {
        raise MigrateRejected(path + " must be an exact integer")
      }
      converted
    }
    _ => raise MigrateRejected(path + " must be an integer")
  }
}

fn field(
  map : Map[String, Json],
  key : String,
  path : String,
) -> Json raise MigrateError {
  match map.get(key) {
    Some(value) => value
    None => raise MigrateRejected(path + "." + key + " is required")
  }
}

///|
fn reject_unknown(
  map : Map[String, Json],
  allowed : Array[String],
  path : String,
) -> Unit raise MigrateError {
  for key, _ in map {
    if !allowed.contains(key) {
      raise MigrateRejected(path + " has unknown field " + key)
    }
  }
}

///|
fn valid_definition_code(code : String) -> Bool {
  if code.length() == 0 || code.length() > 128 {
    return false
  }
  for character in code {
    let allowed = (character >= '0' && character <= '9') ||
      (character >= 'A' && character <= 'Z') ||
      (character >= 'a' && character <= 'z') ||
      character == '_' ||
      character == '-' ||
      character == '.'
    if !allowed {
      return false
    }
  }
  code != "." && code != ".."
}

///|
fn require_code(code : String, path : String) -> Unit raise MigrateError {
  if !valid_definition_code(code) {
    raise MigrateRejected(path + ".code is not a valid definition code")
  }
}

///|
fn parse_version(value : Json, path : String) -> Int32 raise MigrateError {
  let version = as_int64(value, path)
  if version < 1L || version > 1000000L {
    raise MigrateRejected(path + " version must be between 1 and 1000000")
  }
  version.to_int()
}

///|
fn verify_spec(spec : Json, path : String) -> Unit raise MigrateError {
  match @catalog.validate_definition_spec(spec) {
    Some(code) => raise MigrateRejected(
      path + ".spec is invalid: " + code,
    )
    None => ()
  }
}

///|
fn parse_bundle(text : String, path : String) -> DefinitionBundle raise MigrateError {
  let root = parse_json_document(text, path)
  let map = as_object(root, path)
  reject_unknown(map, ["format", "definitions"], path)
  let format = as_string(field(map, "format", path), path + ".format")
  if format != BUNDLE_FORMAT {
    raise MigrateRejected(path + ".format must be " + BUNDLE_FORMAT)
  }
  let rows = as_array(field(map, "definitions", path), path + ".definitions")
  if rows.is_empty() || rows.length() > 500 {
    raise MigrateRejected(path + ".definitions must contain 1 to 500 definitions")
  }
  let definitions : Array[BundleDefinition] = []
  let seen : Array[String] = []
  for index in 0..<rows.length() {
    let item_path = path + ".definitions[" + index.to_string() + "]"
    let row = as_object(rows[index], item_path)
    reject_unknown(row, ["code", "version", "spec"], item_path)
    let code = as_string(field(row, "code", item_path), item_path + ".code")
    require_code(code, item_path)
    if seen.contains(code) {
      raise MigrateRejected("duplicate definition code in bundle: " + code)
    }
    seen.push(code)
    let version = parse_version(
      field(row, "version", item_path),
      item_path,
    )
    let spec = field(row, "spec", item_path)
    verify_spec(spec, item_path)
    definitions.push({ code, version, spec })
  }
  definitions.sort_by((a, b) => a.code.compare(b.code))
  { definitions: definitions }
}

///|
fn parse_published_export(
  text : String,
  path : String,
) -> TargetSnapshot raise MigrateError {
  let root = parse_json_document(text, path)
  let rows = as_array(root, path)
  if rows.length() > 2000 {
    raise MigrateRejected(path + " contains too many definition rows")
  }
  let published : Map[String, BundleDefinition] = Map([])
  let max_versions : Map[String, Int32] = Map([])
  for index in 0..<rows.length() {
    let item_path = path + "[" + index.to_string() + "]"
    let row = as_object(rows[index], item_path)
    let code = as_string(field(row, "code", item_path), item_path + ".code")
    require_code(code, item_path)
    let status = as_string(field(row, "status", item_path), item_path + ".status")
    if !["DRAFT", "VALIDATED", "REVIEWED", "PUBLISHED", "SUSPENDED", "RETIRED"].contains(
      status,
    ) {
      raise MigrateRejected(item_path + ".status is not a known definition status")
    }
    let version = parse_version(field(row, "version", item_path), item_path)
    let spec = field(row, "spec", item_path)
    let current_max = max_versions.get(code).unwrap_or(0)
    if version > current_max {
      max_versions[code] = version
    }
    if status == "PUBLISHED" {
      if published.contains(code) {
        raise MigrateRejected(
          "definition export contains multiple PUBLISHED versions for " + code,
        )
      }
      verify_spec(spec, item_path)
      published[code] = { code, version, spec }
    }
  }
  { published, max_versions }
}

///|
fn bundle_from_snapshot(snapshot : TargetSnapshot) -> DefinitionBundle {
  let codes : Array[String] = []
  for code, _ in snapshot.published {
    codes.push(code)
  }
  codes.sort_by((a, b) => a.compare(b))
  let definitions : Array[BundleDefinition] = []
  for code in codes {
    match snapshot.published.get(code) {
      Some(definition) => definitions.push(definition)
      None => ()
    }
  }
  { definitions: definitions }
}

///|
fn bundle_definition_json(definition : BundleDefinition) -> Json {
  let item : Json = {
    "code": definition.code,
    "version": int_json(definition.version),
    "spec": definition.spec,
  }
  item
}

///|
fn bundle_json(bundle : DefinitionBundle) -> Json {
  let root : Json = {
    "format": BUNDLE_FORMAT,
    "definitions": Json::array(bundle.definitions.map(bundle_definition_json)),
  }
  root
}

///|
fn json_text_field(value : Json, key : String) -> String {
  match value {
    Json::Object(map) =>
      match map.get(key) {
        Some(Json::String(text)) => text
        _ => ""
      }
    _ => ""
  }
}

///|
fn json_bool_field(value : Json, key : String) -> Bool {
  match value {
    Json::Object(map) =>
      match map.get(key) {
        Some(Json::True) => true
        _ => false
      }
    _ => false
  }
}

///|
fn join_text(items : Array[String], separator : String) -> String {
  let mut output = ""
  for index, item in items {
    if index > 0 {
      output = output + separator
    }
    output = output + item
  }
  output
}

///|
fn breaking_reasons(compat : Json) -> Array[String] {
  let reasons : Array[String] = []
  match compat {
    Json::Object(map) =>
      match map.get("changes") {
        Some(Json::Array(changes)) =>
          for change in changes {
            if json_text_field(change, "kind") == "breaking" {
              let reason = json_text_field(change, "reason")
              if !reason.is_empty() && !reasons.contains(reason) {
                reasons.push(reason)
              }
            }
          }
        _ => ()
      }
    _ => ()
  }
  reasons.sort_by((a, b) => a.compare(b))
  reasons
}

///|
fn draft_request(definition : BundleDefinition) -> Json {
  let request : Json = {
    "code": definition.code,
    "action": "draft",
    "spec": definition.spec,
  }
  request
}

///|
fn build_plan(
  bundle : DefinitionBundle,
  target : TargetSnapshot,
  allow_breaking : Bool,
  bundle_digest : String,
  target_digest : String,
) -> Json {
  let items : Array[Json] = []
  let errors : Array[String] = []
  let target_only : Array[String] = []
  let source_codes : Array[String] = []
  let mut create_count = 0
  let mut upgrade_count = 0
  let mut skip_count = 0
  let mut blocked_count = 0
  for definition in bundle.definitions {
    source_codes.push(definition.code)
    let max_version = target.max_versions.get(definition.code).unwrap_or(0)
    let next_version = max_version + 1
    match target.published.get(definition.code) {
      None => {
        let compat = @catalog.contract_compat(@json.null, definition.spec)
        let item : Json = {
          "code": definition.code,
          "action": "create",
          "sourceVersion": int_json(definition.version),
          "targetVersion": int_json(0),
          "nextVersion": int_json(next_version),
          "breaking": false,
          "compatibility": compat,
          "draftRequest": draft_request(definition),
        }
        items.push(item)
        create_count += 1
      }
      Some(current) =>
        if current.spec == definition.spec {
          let item : Json = {
            "code": definition.code,
            "action": "skip",
            "sourceVersion": int_json(definition.version),
            "targetVersion": int_json(current.version),
            "nextVersion": int_json(max_version),
            "breaking": false,
            "compatibility": @json.null,
            "draftRequest": @json.null,
          }
          items.push(item)
          skip_count += 1
        } else {
          let compat = @catalog.contract_compat(current.spec, definition.spec)
          let compatible = json_bool_field(compat, "compatible")
          if compatible || allow_breaking {
            let item : Json = {
              "code": definition.code,
              "action": "upgrade",
              "sourceVersion": int_json(definition.version),
              "targetVersion": int_json(current.version),
              "nextVersion": int_json(next_version),
              "breaking": !compatible,
              "compatibility": compat,
              "draftRequest": draft_request(definition),
            }
            items.push(item)
            upgrade_count += 1
          } else {
            let reasons = join_text(breaking_reasons(compat), ",")
            let detail = if reasons.is_empty() { "UNKNOWN" } else { reasons }
            errors.push(
              definition.code +
              ": BREAKING_CHANGE_REQUIRES_APPROVAL (" +
              detail +
              ")",
            )
            let item : Json = {
              "code": definition.code,
              "action": "blocked",
              "sourceVersion": int_json(definition.version),
              "targetVersion": int_json(current.version),
              "nextVersion": int_json(next_version),
              "breaking": true,
              "compatibility": compat,
              "draftRequest": @json.null,
            }
            items.push(item)
            blocked_count += 1
          }
        }
    }
  }
  for code, _ in target.published {
    if !source_codes.contains(code) {
      target_only.push(code)
    }
  }
  target_only.sort_by((a, b) => a.compare(b))
  let summary : Json = {
    "create": int_json(create_count),
    "upgrade": int_json(upgrade_count),
    "skip": int_json(skip_count),
    "blocked": int_json(blocked_count),
    "targetOnly": int_json(target_only.length()),
  }
  let report : Json = {
    "format": REPORT_FORMAT,
    "command": "plan",
    "verify": if errors.is_empty() { "PASS" } else { "FAIL" },
    "bundleDigest": bundle_digest,
    "targetDigest": target_digest,
    "allowBreaking": allow_breaking,
    "sourceDefinitions": int_json(bundle.definitions.length()),
    "targetPublished": int_json(target.published.length()),
    "summary": summary,
    "items": Json::array(items),
    "targetOnly": Json(target_only),
    "errors": Json(errors),
  }
  report
}

///|
fn failure_report(command : String, message : String) -> Json {
  let report : Json = {
    "format": REPORT_FORMAT,
    "command": command,
    "verify": "FAIL",
    "errors": Json([message]),
  }
  report
}

///|
fn digest_hex(text : String) -> String {
  @kernel.sha256_hex(@utf8.encode(text)[:])
}

///|
fn report_passed(report : Json) -> Bool {
  json_text_field(report, "verify") == "PASS"
}

///|
fn parse_plan_args(args : Array[String]) -> Bool raise MigrateError {
  if args.length() != 4 && args.length() != 5 {
    raise MigrateRejected(
      "usage: definition-migrate plan <bundle.json> <target-export.json> [--allow-breaking]",
    )
  }
  if args.length() == 5 && args[4] != "--allow-breaking" {
    raise MigrateRejected("unknown option: " + args[4])
  }
  args.length() == 5
}
