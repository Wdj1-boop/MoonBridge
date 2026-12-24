///|
/// Offline connector SDK contract validation for `moonbridge.service-import/v1`
/// documents. The rules mirror the backend import and interface registration
/// checks so connector authors can validate manifests in CI before uploading
/// them. Shared semantic planning rules come from `catalog/`.

///|
const REPORT_FORMAT : String = "moonbridge-connector-sdk-report/1"

///|
const IMPORT_SCHEMA : String = "moonbridge.service-import/v1"

///|
pub fn connector_report_format() -> String {
  REPORT_FORMAT
}

///|
priv struct Issues {
  errors : Array[Json]
  warnings : Array[Json]
}

///|
fn Issues::new() -> Issues {
  { errors: [], warnings: [] }
}

///|
fn Issues::error(
  self : Issues,
  path : String,
  code : String,
  message : String,
) -> Unit {
  let item : Json = { "path": path, "code": code, "message": message }
  self.errors.push(item)
}

///|
fn Issues::warning(
  self : Issues,
  path : String,
  code : String,
  message : String,
) -> Unit {
  let item : Json = { "path": path, "code": code, "message": message }
  self.warnings.push(item)
}

///|
priv struct ServiceInfo {
  name : String
  base_url : String
  auth_type : String
  description : String
}

///|
priv struct InterfaceInfo {
  id : String
  module_name : String
  capability : String
  name : String
  http_method : String
  path : String
  action : String
  scope : String
  department_field : String
  semantic : Bool
  schema : Json
}

///|
fn int_json(value : Int32) -> Json {
  Json::number(value.to_double(), repr=value.to_string())
}

///|
fn jget(map : Map[String, Json], key : String) -> Json {
  map.get(key).unwrap_or(@json.null)
}

///|
fn is_string(value : Json) -> Bool {
  match value {
    Json::String(_) => true
    _ => false
  }
}

///|
fn string_value(value : Json) -> String {
  match value {
    Json::String(text) => text
    _ => ""
  }
}

///|
fn is_object(value : Json) -> Bool {
  match value {
    Json::Object(_) => true
    _ => false
  }
}

///|
fn is_array(value : Json) -> Bool {
  match value {
    Json::Array(_) => true
    _ => false
  }
}

///|
fn sorted_keys(map : Map[String, Json]) -> Array[String] {
  let keys : Array[String] = []
  for key, _ in map {
    keys.push(key)
  }
  keys.sort_by((a, b) => a.compare(b))
  keys
}

///|
fn check_exact(
  issues : Issues,
  map : Map[String, Json],
  allowed : Array[String],
  path : String,
) -> Unit {
  for key in sorted_keys(map) {
    if !allowed.contains(key) {
      issues.error(
        path + "." + key,
        "UNEXPECTED_FIELDS",
        "field is not allowed in this contract",
      )
    }
  }
}

///|
fn check_required_string(
  issues : Issues,
  map : Map[String, Json],
  key : String,
  limit : Int32,
  path : String,
) -> String {
  let full = path + "." + key
  match map.get(key) {
    Some(Json::String(value)) =>
      if value.trim().is_empty() ||
        value.length() > limit ||
        value.contains("\u0000") {
        issues.error(
          full,
          "INVALID_" + key,
          "must be a non-empty string within the length limit",
        )
        ""
      } else {
        value
      }
    Some(_) => {
      issues.error(full, "INVALID_" + key, "must be a string")
      ""
    }
    None => {
      issues.error(full, "INVALID_" + key, "is required")
      ""
    }
  }
}

///|
fn check_optional_string(
  issues : Issues,
  map : Map[String, Json],
  key : String,
  limit : Int32,
  limit_code : String,
  path : String,
) -> String {
  let full = path + "." + key
  match map.get(key) {
    None => ""
    Some(Json::String(value)) =>
      if value.contains("\u0000") {
        issues.error(full, "INVALID_" + key, "must not contain NUL")
        ""
      } else if value.length() > limit {
        issues.error(full, limit_code, "value exceeds the length limit")
        ""
      } else {
        value
      }
    Some(_) => {
      issues.error(full, "INVALID_" + key, "must be a string")
      ""
    }
  }
}

///|
fn parse_port(text : String) -> Int32? {
  if text.is_empty() || text.length() > 5 {
    return None
  }
  let mut value : Int32 = 0
  for ch in text {
    if ch < '0' || ch > '9' {
      return None
    }
    value = value * 10 + (ch.to_int() - 48)
  }
  if value < 1 || value > 65535 {
    return None
  }
  Some(value)
}

///|
/// Parses the scheme, lowercased host and explicit port of a service base URL.
/// The SDK applies a strict static subset: production requires HTTPS without
/// embedded credentials/query/fragment and rejects loopback/link-local targets;
/// test mode additionally accepts explicit-port loopback HTTP fixtures.
fn parse_base_url(raw : String) -> (String, String, Int32)? {
  let lower = raw.to_lower()
  let (scheme, offset) = if lower.has_prefix("https://") {
    ("https", 8)
  } else if lower.has_prefix("http://") {
    ("http", 7)
  } else {
    return None
  }
  let chars = raw.to_array()
  if chars.length() <= offset {
    return None
  }
  let mut end = chars.length()
  let mut i = offset
  while i < chars.length() {
    let ch = chars[i]
    if ch == '/' || ch == '?' || ch == '#' {
      end = i
      break
    }
    i += 1
  }
  if end <= offset {
    return None
  }
  let authority = String::from_array(chars[offset:end])
  let auth_chars = authority.to_array()
  let mut host = ""
  let mut port = 0
  if auth_chars[0] == '[' {
    let mut close = -1
    for k in 1..<auth_chars.length() {
      if auth_chars[k] == ']' {
        close = k
        break
      }
    }
    if close < 1 {
      return None
    }
    host = String::from_array(auth_chars[1:close])
    if close + 1 < auth_chars.length() {
      if auth_chars[close + 1] != ':' {
        return None
      }
      match parse_port(String::from_array(auth_chars[close + 2:])) {
        Some(parsed) => port = parsed
        None => return None
      }
    }
  } else {
    let mut colon = -1
    for k in 0..<auth_chars.length() {
      if auth_chars[k] == ':' {
        if colon >= 0 {
          return None
        }
        colon = k
      }
    }
    if colon >= 0 {
      host = String::from_array(auth_chars[0:colon])
      match parse_port(String::from_array(auth_chars[colon + 1:])) {
        Some(parsed) => port = parsed
        None => return None
      }
    } else {
      host = authority
    }
  }
  if host.is_empty() || host.length() > 253 {
    return None
  }
  let host_lower = host.to_lower()
  if host_lower.contains(":") {
    for ch in host_lower {
      let ok = (ch >= '0' && ch <= '9') ||
        (ch >= 'a' && ch <= 'f') ||
        ch == ':' ||
        ch == '.'
      if !ok {
        return None
      }
    }
  } else {
    for ch in host_lower {
      let ok = (ch >= 'a' && ch <= 'z') ||
        (ch >= '0' && ch <= '9') ||
        ch == '.' ||
        ch == '-' ||
        ch == '_'
      if !ok {
        return None
      }
    }
    if host_lower.has_prefix(".") ||
      host_lower.has_suffix(".") ||
      host_lower.contains("..") {
      return None
    }
    for label in host_lower.split(".").to_array() {
      let segment = label.to_owned()
      if segment.is_empty() ||
        segment.length() > 63 ||
        segment.has_prefix("-") ||
        segment.has_suffix("-") {
        return None
      }
    }
  }
  Some((scheme, host_lower, port))
}

///|
fn base_url_valid(raw : String, mode : String) -> Bool {
  if raw.length() < 8 ||
    raw.length() > 1000 ||
    raw.contains("@") ||
    raw.contains("#") ||
    raw.contains("?") {
    return false
  }
  for ch in raw {
    let code = ch.to_int()
    if code <= 32 || code == 127 || ch == '\\' {
      return false
    }
  }
  match parse_base_url(raw) {
    Some((scheme, host, port)) =>
      if scheme == "https" {
        // Static production/private endpoint policy; final DNS resolution and
        // address pinning remain enforced by the backend.
        !(host == "localhost" ||
        host.has_suffix(".localhost") ||
        host == "127.0.0.1" ||
        host.has_prefix("127.") ||
        host == "0.0.0.0" ||
        host == "::1" ||
        host == "::" ||
        host == "0:0:0:0:0:0:0:1" ||
        host.contains("127.0.0.1") ||
        host == "169.254.169.254" ||
        host.has_prefix("169.254.") ||
        host == "metadata.google.internal")
      } else {
        mode == "test" &&
        port > 0 &&
        (host == "127.0.0.1" || host == "localhost" || host == "::1")
      }
    None => false
  }
}

///|
fn check_int_keyword(
  issues : Issues,
  map : Map[String, Json],
  key : String,
  path : String,
) -> Unit {
  match map.get(key) {
    None => ()
    Some(Json::Number(number, ..)) =>
      if number < 0.0 || number.to_int().to_double() != number {
        issues.error(
          path + "." + key,
          "CONTRACT_INVALID",
          "must be a non-negative integer",
        )
      }
    Some(_) =>
      issues.error(
        path + "." + key,
        "CONTRACT_INVALID",
        "must be a non-negative integer",
      )
  }
}

///|
fn check_number_keyword(
  issues : Issues,
  map : Map[String, Json],
  key : String,
  path : String,
) -> Unit {
  match map.get(key) {
    None => ()
    Some(Json::Number(_, ..)) => ()
    Some(_) =>
      issues.error(path + "." + key, "CONTRACT_INVALID", "must be a number")
  }
}

///|
fn validate_schema(
  issues : Issues,
  schema : Json,
  path : String,
  depth : Int32,
) -> Unit {
  if depth > 12 {
    issues.error(
      path,
      "SCHEMA_DEPTH_LIMIT",
      "requestSchema nesting exceeds the depth limit of 12",
    )
    return
  }
  match schema {
    Json::Object(map) => {
      let declared_type = match map.get("type") {
        Some(Json::String(name)) => name
        _ => ""
      }
      match map.get("type") {
        None => ()
        Some(Json::String(name)) =>
          if ![
            "object", "array", "string", "integer", "number", "boolean",
          ].contains(name) {
            issues.error(
              path + ".type",
              "CONTRACT_INVALID",
              "unsupported JSON Schema type",
            )
          }
        Some(_) =>
          issues.error(
            path + ".type",
            "CONTRACT_INVALID",
            "type must be a string",
          )
      }
      let properties = match map.get("properties") {
        None => {
          if declared_type == "object" {
            issues.error(
              path + ".properties",
              "CONTRACT_INVALID",
              "object schema must declare a properties object",
            )
          }
          None
        }
        Some(Json::Object(props)) => {
          for key in sorted_keys(props) {
            validate_schema(
              issues,
              props.get(key).unwrap_or(@json.null),
              path + ".properties." + key,
              depth + 1,
            )
          }
          Some(props)
        }
        Some(_) => {
          issues.error(
            path + ".properties",
            "CONTRACT_INVALID",
            "properties must be an object",
          )
          None
        }
      }
      match map.get("required") {
        None => ()
        Some(Json::Array(items)) => {
          let seen : Array[String] = []
          for i in 0..<items.length() {
            let item = items[i]
            let item_path = path + ".required[" + i.to_string() + "]"
            match item {
              Json::String(key) =>
                if key.trim().is_empty() || seen.contains(key) {
                  issues.error(
                    item_path,
                    "CONTRACT_INVALID",
                    "required entries must be unique non-empty strings",
                  )
                } else {
                  seen.push(key)
                  match properties {
                    Some(props) =>
                      if !props.contains(key) {
                        issues.error(
                          item_path,
                          "CONTRACT_REQUIRED_MAPPING",
                          "required field is not declared in properties",
                        )
                      }
                    None =>
                      issues.error(
                        item_path,
                        "CONTRACT_REQUIRED_MAPPING",
                        "required field has no properties mapping",
                      )
                  }
                }
              _ =>
                issues.error(
                  item_path,
                  "CONTRACT_INVALID",
                  "required entries must be strings",
                )
            }
          }
        }
        Some(_) =>
          issues.error(
            path + ".required",
            "CONTRACT_INVALID",
            "required must be an array",
          )
      }
      match map.get("items") {
        None => ()
        Some(item) => validate_schema(issues, item, path + ".items", depth + 1)
      }
      match map.get("enum") {
        None => ()
        Some(Json::Array(_)) => ()
        Some(_) =>
          issues.error(
            path + ".enum",
            "CONTRACT_INVALID",
            "enum must be an array",
          )
      }
      for key in ["minLength", "maxLength", "minItems", "maxItems"] {
        check_int_keyword(issues, map, key, path)
      }
      for key in ["minimum", "maximum"] {
        check_number_keyword(issues, map, key, path)
      }
      match map.get("additionalProperties") {
        None => ()
        Some(value) =>
          if value == Json::boolean(true) {
            issues.warning(
              path + ".additionalProperties",
              "ADDITIONAL_PROPERTIES_IGNORED",
              "MoonBridge always rejects undeclared object fields; declare every allowed field in properties",
            )
          } else if value != Json::boolean(false) {
            issues.error(
              path + ".additionalProperties",
              "CONTRACT_INVALID",
              "additionalProperties must be a boolean",
            )
          }
      }
    }
    _ =>
      issues.error(path, "CONTRACT_INVALID", "schema must be a JSON object")
  }
}

///|
fn validate_service(
  issues : Issues,
  value : Json,
  mode : String,
) -> ServiceInfo {
  let map = match value {
    Json::Object(m) => m
    _ => {
      issues.error("service", "INVALID_service", "service must be an object")
      Map([])
    }
  }
  check_exact(
    issues,
    map,
    ["name", "baseUrl", "authType", "description"],
    "service",
  )
  let name = check_required_string(issues, map, "name", 100, "service")
  let base_url = check_required_string(issues, map, "baseUrl", 1000, "service")
  let mut safe_base_url = ""
  if !base_url.is_empty() {
    if base_url_valid(base_url, mode) {
      safe_base_url = base_url
    } else {
      issues.error(
        "service.baseUrl",
        "SERVICE_URL_INVALID",
        "baseUrl must be an HTTPS URL without credentials/query/fragment; HTTP is allowed only for explicit-port loopback fixtures in test mode",
      )
    }
  }
  let base_url = safe_base_url
  let auth_type = match map.get("authType") {
    Some(Json::String(text)) =>
      if ["none", "bearer"].contains(text) {
        text
      } else {
        issues.error(
          "service.authType",
          "SERVICE_AUTH_INVALID",
          "authType must be none or bearer",
        )
        ""
      }
    _ => {
      issues.error(
        "service.authType",
        "SERVICE_AUTH_INVALID",
        "authType must be none or bearer",
      )
      ""
    }
  }
  let description = check_optional_string(
    issues,
    map,
    "description",
    1000,
    "IMPORT_DESCRIPTION_LIMIT",
    "service",
  )
  { name, base_url, auth_type, description }
}

///|
fn validate_interface(
  issues : Issues,
  value : Json,
  index : Int32,
) -> InterfaceInfo {
  let path = "interfaces[" + index.to_string() + "]"
  let map = match value {
    Json::Object(m) => m
    _ => {
      issues.error(path, "UNEXPECTED_FIELDS", "interface must be an object")
      Map([])
    }
  }
  check_exact(
    issues,
    map,
    [
      "id", "module", "capability", "name", "description", "method", "path",
      "action", "scope", "requestSchema", "responseMapping",
    ],
    path,
  )
  let id = check_required_string(issues, map, "id", 160, path)
  let module_name = check_required_string(issues, map, "module", 100, path)
  let capability = check_required_string(issues, map, "capability", 100, path)
  let name = check_required_string(issues, map, "name", 160, path)
  ignore(
    check_optional_string(
      issues,
      map,
      "description",
      2000,
      "IMPORT_DESCRIPTION_LIMIT",
      path,
    ),
  )
  let http_method = match map.get("method") {
    Some(Json::String(text)) =>
      if ["GET", "POST"].contains(text) {
        text
      } else {
        issues.error(
          path + ".method",
          "METHOD_INVALID",
          "method must be GET or POST",
        )
        ""
      }
    _ => {
      issues.error(
        path + ".method",
        "METHOD_INVALID",
        "method must be GET or POST",
      )
      ""
    }
  }
  let route = check_required_string(issues, map, "path", 1000, path)
  if !route.is_empty() &&
    (!route.has_prefix("/") ||
    route.contains("..") ||
    route.contains("#") ||
    route.contains("?")) {
    issues.error(
      path + ".path",
      "INTERFACE_PATH_INVALID",
      "path must start with / and must not contain .., ?, or #",
    )
  }
  let action = match map.get("action") {
    Some(Json::String(text)) =>
      if ["read", "write"].contains(text) {
        text
      } else {
        issues.error(
          path + ".action",
          "ACTION_INVALID",
          "action must be read or write",
        )
        ""
      }
    _ => {
      issues.error(
        path + ".action",
        "ACTION_INVALID",
        "action must be read or write",
      )
      ""
    }
  }
  let scope = check_required_string(issues, map, "scope", 160, path)
  if !scope.is_empty() && (scope.contains(" ") || scope.contains("\u0000")) {
    issues.error(
      path + ".scope",
      "IMPORT_SCOPE_INVALID",
      "scope must not contain spaces or NUL",
    )
  }
  let schema_value = map.get("requestSchema").unwrap_or(@json.null)
  let schema = match schema_value {
    Json::Object(sm) => {
      if !sm.contains("type") || string_value(jget(sm, "type")) != "object" {
        issues.error(
          path + ".requestSchema",
          "CONTRACT_INVALID",
          "requestSchema type must be object",
        )
      }
      validate_schema(issues, schema_value, path + ".requestSchema", 0)
      schema_value
    }
    _ => {
      issues.error(
        path + ".requestSchema",
        "CONTRACT_INVALID",
        "requestSchema must be an object",
      )
      @json.null
    }
  }
  let mut department_field = ""
  let mut semantic_present = false
  match map.get("responseMapping") {
    Some(Json::Object(m)) => {
      let semantic = jget(m, "semantic")
      match @catalog.validate_interface_semantic(semantic) {
        Some(code) =>
          issues.error(
            path + ".responseMapping.semantic",
            code,
            "planning metadata is invalid",
          )
        None => ()
      }
      match semantic {
        Json::Object(sm) => if !sm.is_empty() { semantic_present = true }
        _ => ()
      }
      if action == "read" {
        match m.get("departmentField") {
          Some(Json::String(field)) =>
            if field.trim().is_empty() ||
              field.length() > 128 ||
              field.contains("\u0000") {
              issues.error(
                path + ".responseMapping.departmentField",
                "INVALID_departmentField",
                "read interfaces require a non-empty departmentField",
              )
            } else {
              department_field = field
            }
          _ =>
            issues.error(
              path + ".responseMapping.departmentField",
              "INVALID_departmentField",
              "read interfaces require a non-empty departmentField",
            )
        }
      }
    }
    _ =>
      issues.error(
        path + ".responseMapping",
        "CONTRACT_INVALID",
        "responseMapping must be an object",
      )
  }
  {
    id,
    module_name,
    capability,
    name,
    http_method,
    path: route,
    action,
    scope,
    department_field,
    semantic: semantic_present,
    schema,
  }
}

///|
/// Validates an import document and produces a deterministic JSON report.
/// `mode` is `production` (strict HTTPS base URL) or `test` (also accepts
/// explicit-port loopback HTTP fixtures). `source_digest` is included in the
/// report as `sourceDigest` when supplied by the CLI.
pub fn validate_service_import(
  document : Json,
  mode~ : String = "production",
  source_digest~ : String = "",
) -> Json {
  let issues = Issues::new()
  if !["production", "test"].contains(mode) {
    issues.error(
      "mode",
      "SDK_MODE_INVALID",
      "mode must be production or test",
    )
  }
  let root = match document {
    Json::Object(m) => Some(m)
    _ => {
      issues.error(
        "document",
        "IMPORT_DOCUMENT_INVALID",
        "document must be a JSON object",
      )
      None
    }
  }
  let mut service_info : ServiceInfo = {
    name: "",
    base_url: "",
    auth_type: "",
    description: "",
  }
  let interfaces : Array[InterfaceInfo] = []
  let known_ids : Array[String] = []
  let schemas : Map[String, InterfaceInfo] = Map([])
  let role_policies : Map[String, Array[String]] = Map([])
  let mut orchestration_summary : Json = {
    "name": "",
    "description": "",
    "steps": Json::array([]),
  }
  match root {
    None => ()
    Some(root_map) => {
      check_exact(
        issues,
        root_map,
        [
          "schemaVersion", "service", "interfaces", "accessPolicy",
          "orchestration",
        ],
        "document",
      )
      match root_map.get("schemaVersion") {
        Some(Json::String(value)) =>
          if value != IMPORT_SCHEMA {
            issues.error(
              "schemaVersion",
              "IMPORT_SCHEMA_VERSION",
              "schemaVersion must be moonbridge.service-import/v1",
            )
          }
        _ =>
          issues.error(
            "schemaVersion",
            "IMPORT_SCHEMA_VERSION",
            "schemaVersion must be moonbridge.service-import/v1",
          )
      }
      match root_map.get("service") {
        Some(value) => {
          service_info = validate_service(issues, value, mode)
        }
        None =>
          issues.error("service", "INVALID_service", "service is required")
      }
      let raw_interfaces = match root_map.get("interfaces") {
        Some(Json::Array(items)) => {
          if items.is_empty() || items.length() > 100 {
            issues.error(
              "interfaces",
              "IMPORT_INTERFACE_LIMIT",
              "interfaces must contain between 1 and 100 entries",
            )
          }
          items
        }
        _ => {
          issues.error(
            "interfaces",
            "IMPORT_INTERFACE_LIMIT",
            "interfaces must be a non-empty array of 1 to 100 entries",
          )
          []
        }
      }
      for index in 0..<raw_interfaces.length() {
        let info = validate_interface(issues, raw_interfaces[index], index)
        if !info.id.is_empty() {
          if known_ids.contains(info.id) {
            issues.error(
              "interfaces[" + index.to_string() + "].id",
              "IMPORT_INTERFACE_DUPLICATE",
              "interface id is duplicated",
            )
          } else {
            known_ids.push(info.id)
            schemas[info.id] = info
          }
        }
        interfaces.push(info)
      }
      match root_map.get("accessPolicy") {
        None => ()
        Some(Json::Array(policies)) => {
          for index in 0..<policies.length() {
            let path = "accessPolicy[" + index.to_string() + "]"
            match policies[index] {
              Json::Object(pmap) => {
                check_exact(issues, pmap, ["interfaceId", "roles"], path)
                let interface_id = check_required_string(
                  issues,
                  pmap,
                  "interfaceId",
                  160,
                  path,
                )
                if !interface_id.is_empty() &&
                  !known_ids.contains(interface_id) {
                  issues.error(
                    path + ".interfaceId",
                    "IMPORT_POLICY_REFERENCE",
                    "accessPolicy references an unknown interface id",
                  )
                }
                let roles : Array[String] = []
                match pmap.get("roles") {
                  Some(Json::Array(items)) =>
                    for role in items {
                      match role {
                        Json::String(text) =>
                          if !["employee", "manager"].contains(text) {
                            issues.error(
                              path + ".roles",
                              "IMPORT_ROLE_INVALID",
                              "roles may only contain employee or manager",
                            )
                          } else if !roles.contains(text) {
                            roles.push(text)
                          }
                        _ =>
                          issues.error(
                            path + ".roles",
                            "IMPORT_ROLE_INVALID",
                            "roles must contain only strings",
                          )
                      }
                    }
                  _ =>
                    issues.error(
                      path + ".roles",
                      "IMPORT_ROLE_INVALID",
                      "roles must be an array",
                    )
                }
                if roles.is_empty() {
                  issues.warning(
                    path + ".roles",
                    "EMPTY_ROLE_POLICY",
                    "policy grants no role template for this interface",
                  )
                }
                if !interface_id.is_empty() &&
                  role_policies.contains(interface_id) {
                  issues.error(
                    path + ".interfaceId",
                    "IMPORT_POLICY_DUPLICATE",
                    "duplicate accessPolicy entry for the same interface",
                  )
                } else if !interface_id.is_empty() {
                  role_policies[interface_id] = roles
                }
              }
              _ =>
                issues.error(
                  path,
                  "IMPORT_POLICY_INVALID",
                  "accessPolicy entry must be an object",
                )
            }
          }
        }
        Some(_) =>
          issues.error(
            "accessPolicy",
            "IMPORT_POLICY_INVALID",
            "accessPolicy must be an array",
          )
      }
      match root_map.get("orchestration") {
        Some(value) => {
          orchestration_summary = validate_orchestration(
            issues,
            value,
            schemas,
            known_ids,
          )
        }
        None =>
          issues.error(
            "orchestration",
            "IMPORT_ORCHESTRATION_INVALID",
            "orchestration is required",
          )
      }
    }
  }
  let interface_reports : Array[Json] = []
  for info in interfaces {
    let roles = match role_policies.get(info.id) {
      Some(list) => list
      None => []
    }
    let roles_json : Json = Json::array(
      roles.map(role => @json.to_json(role)),
    )
    let entry : Json = {
      "id": info.id,
      "module": info.module_name,
      "capability": info.capability,
      "name": info.name,
      "method": info.http_method,
      "path": info.path,
      "action": info.action,
      "scope": info.scope,
      "departmentField": info.department_field,
      "semantic": info.semantic,
      "roles": roles_json,
    }
    interface_reports.push(entry)
  }
  let report : Json = {
    "format": REPORT_FORMAT,
    "verify": if issues.errors.is_empty() { "PASS" } else { "FAIL" },
    "mode": mode,
    "sourceDigest": source_digest,
    "service": {
      "name": service_info.name,
      "baseUrl": service_info.base_url,
      "authType": service_info.auth_type,
      "description": service_info.description,
    },
    "interfaces": Json::array(interface_reports),
    "orchestration": orchestration_summary,
    "summary": {
      "interfaces": int_json(interfaces.length()),
      "errors": int_json(issues.errors.length()),
      "warnings": int_json(issues.warnings.length()),
    },
    "errors": Json::array(issues.errors),
    "warnings": Json::array(issues.warnings),
  }
  report
}

///|
fn schema_type_of(schema : Json) -> String {
  match schema {
    Json::Object(map) =>
      match map.get("type") {
        Some(Json::String(name)) => name
        _ => ""
      }
    _ => ""
  }
}

///|
fn value_matches_type(type_name : String, value : Json) -> Bool {
  match type_name {
    "object" => is_object(value)
    "array" => is_array(value)
    "string" => is_string(value)
    "integer" =>
      match value {
        Json::Number(number, ..) => number.to_int().to_double() == number
        _ => false
      }
    "number" =>
      match value {
        Json::Number(_, ..) => true
        _ => false
      }
    "boolean" => value == Json::boolean(true) || value == Json::boolean(false)
    _ => true
  }
}

///|
fn schema_required(schema : Json) -> Array[String] {
  let result : Array[String] = []
  match schema {
    Json::Object(map) =>
      match map.get("required") {
        Some(Json::Array(items)) =>
          for item in items {
            match item {
              Json::String(key) => if !key.trim().is_empty() { result.push(key) }
              _ => ()
            }
          }
        _ => ()
      }
    _ => ()
  }
  result
}

///|
fn check_input_template(
  issues : Issues,
  schema : Json,
  value : Json,
  path : String,
  depth : Int32,
) -> Unit {
  if depth > 12 {
    return
  }
  let expected = schema_type_of(schema)
  if !expected.is_empty() && !value_matches_type(expected, value) {
    issues.warning(
      path,
      "INPUT_TEMPLATE_TYPE_MISMATCH",
      "inputTemplate value does not match requestSchema type " + expected,
    )
    return
  }
  match value {
    Json::Object(values) =>
      match schema {
        Json::Object(schema_map) => {
          let properties = match schema_map.get("properties") {
            Some(Json::Object(props)) => Some(props)
            _ => None
          }
          match properties {
            Some(props) => {
              for key in sorted_keys(values) {
                if props.contains(key) {
                  check_input_template(
                    issues,
                    props.get(key).unwrap_or(@json.null),
                    values.get(key).unwrap_or(@json.null),
                    path + "." + key,
                    depth + 1,
                  )
                } else {
                  issues.warning(
                    path + "." + key,
                    "INPUT_TEMPLATE_UNKNOWN_FIELD",
                    "inputTemplate field is not declared in requestSchema properties",
                  )
                }
              }
              for key in schema_required(schema) {
                if !values.contains(key) {
                  issues.warning(
                    path + "." + key,
                    "INPUT_TEMPLATE_MISSING_REQUIRED",
                    "required request field is missing from inputTemplate",
                  )
                }
              }
            }
            None => ()
          }
        }
        _ => ()
      }
    Json::Array(items) =>
      match schema {
        Json::Object(schema_map) =>
          match schema_map.get("items") {
            Some(item_schema) =>
              for i in 0..<items.length() {
                check_input_template(
                  issues,
                  item_schema,
                  items[i],
                  path + "." + i.to_string(),
                  depth + 1,
                )
              }
            _ => ()
          }
        _ => ()
      }
    _ => ()
  }
}

///|
fn validate_orchestration(
  issues : Issues,
  value : Json,
  schemas : Map[String, InterfaceInfo],
  known_ids : Array[String],
) -> Json {
  let map = match value {
    Json::Object(m) => m
    _ => {
      issues.error(
        "orchestration",
        "IMPORT_ORCHESTRATION_INVALID",
        "orchestration must be an object",
      )
      Map([])
    }
  }
  check_exact(
    issues,
    map,
    ["name", "description", "steps"],
    "orchestration",
  )
  let name = check_required_string(issues, map, "name", 160, "orchestration")
  let description = check_optional_string(
    issues,
    map,
    "description",
    2000,
    "IMPORT_DESCRIPTION_LIMIT",
    "orchestration",
  )
  let step_reports : Array[Json] = []
  let raw_steps = match map.get("steps") {
    None => []
    Some(Json::Array(items)) => {
      if items.length() > 8 {
        issues.error(
          "orchestration.steps",
          "IMPORT_STEP_LIMIT",
          "orchestration may contain at most 8 steps",
        )
      }
      items
    }
    Some(_) => {
      issues.error(
        "orchestration.steps",
        "IMPORT_STEP_INVALID",
        "steps must be an array",
      )
      []
    }
  }
  for index in 0..<raw_steps.length() {
    let path = "orchestration.steps[" + index.to_string() + "]"
    match raw_steps[index] {
      Json::Object(step) => {
        check_exact(issues, step, ["interfaceId", "inputTemplate"], path)
        let interface_id = check_required_string(
          issues,
          step,
          "interfaceId",
          128,
          path,
        )
        if !interface_id.is_empty() && !known_ids.contains(interface_id) {
          issues.error(
            path + ".interfaceId",
            "IMPORT_STEP_INVALID",
            "step references an interface id not declared in interfaces",
          )
        }
        let template = step.get("inputTemplate").unwrap_or(@json.null)
        match template {
          Json::Object(_) =>
            match schemas.get(interface_id) {
              Some(info) =>
                check_input_template(
                  issues,
                  info.schema,
                  template,
                  path + ".inputTemplate",
                  0,
                )
              None => ()
            }
          _ =>
            issues.error(
              path + ".inputTemplate",
              "IMPORT_STEP_INVALID",
              "inputTemplate must be an object",
            )
        }
        let entry : Json = { "interfaceId": interface_id }
        step_reports.push(entry)
      }
      _ =>
        issues.error(
          path,
          "IMPORT_STEP_INVALID",
          "orchestration step must be an object",
        )
    }
  }
  let summary : Json = {
    "name": name,
    "description": description,
    "steps": Json::array(step_reports),
  }
  summary
}
