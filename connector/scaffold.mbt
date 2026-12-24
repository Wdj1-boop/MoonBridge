///|
/// Offline connector manifest scaffolding. Turns a compact
/// `moonbridge.connector-manifest/v1` manifest into a complete, validated
/// `moonbridge.service-import/v1` document that can be reviewed and submitted
/// through the existing import flow. No database, network or model is used.

///|
const MANIFEST_SCHEMA : String = "moonbridge.connector-manifest/v1"

///|
pub fn connector_manifest_format() -> String {
  MANIFEST_SCHEMA
}

///|
fn scaffold_int(value : Int32) -> Json {
  Json::number(value.to_double(), repr=value.to_string())
}

///|
fn manifest_text(map : Map[String, Json], key : String) -> String {
  match map.get(key) {
    Some(Json::String(value)) => value
    _ => ""
  }
}

///|
fn manifest_raw(map : Map[String, Json], key : String, fallback : Json) -> Json {
  map.get(key).unwrap_or(fallback)
}

///|
fn default_request_schema() -> Json {
  {
    "type": "object",
    "properties": Json::empty_object(),
    "additionalProperties": false,
  }
}

///|
fn scaffold_digest(text : String) -> String {
  @kernel.sha256_hex(@utf8.encode(text)[:])
}

///|
fn scaffold_report_passed(report : Json) -> Bool {
  match report {
    Json::Object(map) =>
      match map.get("verify") {
        Some(Json::String(value)) => value == "PASS"
        _ => false
      }
    _ => false
  }
}

///|
fn scaffold_augment_report(
  report : Json,
  document : Json,
  document_digest : String,
) -> Json {
  match report {
    Json::Object(map) => {
      let copy = map.copy()
      copy["manifestFormat"] = @json.to_json(MANIFEST_SCHEMA)
      copy["documentDigest"] = @json.to_json(document_digest)
      copy["document"] = document
      Json::object(copy)
    }
    _ => report
  }
}

///|
/// Converts a compact connector manifest into a complete
/// `moonbridge.service-import/v1` document and validates it with the same
/// rules as `validate_service_import`. Defaults applied while scaffolding:
/// `service.authType` = `none`, `service.description` = empty, interface
/// `description` = empty, `scope` = `<id>.<action>`, `requestSchema` = an empty
/// closed object schema, `roles` = `["employee"]` (role template only), and a
/// single empty orchestration named `<service name>任务`. Read interfaces must
/// declare `departmentField`. On success the report includes the generated
/// `document` and its `documentDigest`.
pub fn scaffold_service_import(
  manifest : Json,
  mode~ : String = "production",
  source_digest~ : String = "",
) -> Json {
  let issues = Issues::new()
  if !["production", "test"].contains(mode) {
    issues.error("mode", "SDK_MODE_INVALID", "mode must be production or test")
  }
  let root = match manifest {
    Json::Object(map) => Some(map)
    _ => {
      issues.error(
        "manifest", "MANIFEST_DOCUMENT_INVALID", "manifest must be a JSON object",
      )
      None
    }
  }
  let service_map : Map[String, Json] = Map([])
  let interfaces_json : Array[Json] = []
  let policies_json : Array[Json] = []
  let mut orchestration_json : Json = @json.null
  let mut service_name = ""
  match root {
    None => ()
    Some(root_map) => {
      check_exact(
        issues,
        root_map,
        ["schemaVersion", "service", "interfaces", "orchestration"],
        "manifest",
      )
      match root_map.get("schemaVersion") {
        Some(Json::String(value)) =>
          if value != MANIFEST_SCHEMA {
            issues.error(
              "manifest.schemaVersion",
              "MANIFEST_SCHEMA_VERSION",
              "schemaVersion must be " + MANIFEST_SCHEMA,
            )
          }
        _ =>
          issues.error(
            "manifest.schemaVersion",
            "MANIFEST_SCHEMA_VERSION",
            "schemaVersion must be " + MANIFEST_SCHEMA,
          )
      }
      match root_map.get("service") {
        Some(Json::Object(smap)) => {
          check_exact(
            issues,
            smap,
            ["name", "baseUrl", "authType", "description"],
            "service",
          )
          service_name = manifest_text(smap, "name")
          service_map["name"] = manifest_raw(smap, "name", @json.to_json(""))
          service_map["baseUrl"] = manifest_raw(
            smap,
            "baseUrl",
            @json.to_json(""),
          )
          service_map["authType"] = manifest_raw(
            smap,
            "authType",
            @json.to_json("none"),
          )
          service_map["description"] = manifest_raw(
            smap,
            "description",
            @json.to_json(""),
          )
        }
        Some(_) =>
          issues.error(
            "service", "MANIFEST_SERVICE_INVALID", "service must be an object",
          )
        None =>
          issues.error(
            "service", "MANIFEST_SERVICE_INVALID", "service is required",
          )
      }
      let raw_interfaces : Array[Json] = match root_map.get("interfaces") {
        Some(Json::Array(items)) => {
          if items.is_empty() || items.length() > 100 {
            issues.error(
              "interfaces", "IMPORT_INTERFACE_LIMIT", "interfaces must contain between 1 and 100 entries",
            )
          }
          items
        }
        Some(_) => {
          issues.error(
            "interfaces", "IMPORT_INTERFACE_LIMIT", "interfaces must be a non-empty array of 1 to 100 entries",
          )
          []
        }
        None => {
          issues.error(
            "interfaces", "IMPORT_INTERFACE_LIMIT", "interfaces must be a non-empty array of 1 to 100 entries",
          )
          []
        }
      }
      for index in 0..<raw_interfaces.length() {
        let path = "interfaces[" + index.to_string() + "]"
        match raw_interfaces[index] {
          Json::Object(row) => {
            check_exact(
              issues,
              row,
              [
                "id", "module", "capability", "name", "description", "method", "path",
                "action", "scope", "requestSchema", "departmentField", "roles", "semantic",
              ],
              path,
            )
            let id_text = manifest_text(row, "id")
            let action_text = manifest_text(row, "action")
            let scope_json = match row.get("scope") {
              Some(value) => value
              None =>
                if !id_text.is_empty() && !action_text.is_empty() {
                  @json.to_json(id_text + "." + action_text)
                } else {
                  @json.to_json("")
                }
            }
            let schema_json = manifest_raw(
              row,
              "requestSchema",
              default_request_schema(),
            )
            let response_map : Map[String, Json] = Map([])
            match row.get("departmentField") {
              Some(value) => response_map["departmentField"] = value
              None =>
                if action_text == "read" {
                  issues.error(
                    path + ".departmentField",
                    "DEPARTMENT_FIELD_REQUIRED",
                    "read interfaces require departmentField",
                  )
                }
            }
            match row.get("semantic") {
              Some(value) => response_map["semantic"] = value
              None => ()
            }
            let roles_list : Array[String] = []
            match row.get("roles") {
              None => roles_list.push("employee")
              Some(Json::Array(items)) =>
                for role_item in items {
                  match role_item {
                    Json::String(role) =>
                      if ["employee", "manager"].contains(role) {
                        if !roles_list.contains(role) {
                          roles_list.push(role)
                        }
                      } else {
                        issues.error(
                          path + ".roles",
                          "IMPORT_ROLE_INVALID",
                          "roles may only contain employee or manager",
                        )
                      }
                    _ =>
                      issues.error(
                        path + ".roles",
                        "IMPORT_ROLE_INVALID",
                        "roles must contain only strings",
                      )
                  }
                }
              Some(_) =>
                issues.error(
                  path + ".roles",
                  "IMPORT_ROLE_INVALID",
                  "roles must be an array",
                )
            }
            if !id_text.is_empty() {
              policies_json.push({
                "interfaceId": @json.to_json(id_text),
                "roles": Json::array(
                  roles_list.map(role => @json.to_json(role)),
                ),
              })
            }
            interfaces_json.push({
              "id": manifest_raw(row, "id", @json.to_json("")),
              "module": manifest_raw(row, "module", @json.to_json("")),
              "capability": manifest_raw(row, "capability", @json.to_json("")),
              "name": manifest_raw(row, "name", @json.to_json("")),
              "description": manifest_raw(row, "description", @json.to_json("")),
              "method": manifest_raw(row, "method", @json.to_json("")),
              "path": manifest_raw(row, "path", @json.to_json("")),
              "action": manifest_raw(row, "action", @json.to_json("")),
              "scope": scope_json,
              "requestSchema": schema_json,
              "responseMapping": Json::object(response_map),
            })
          }
          _ =>
            issues.error(
              path, "MANIFEST_INTERFACE_INVALID", "interface must be an object",
            )
        }
      }
      match root_map.get("orchestration") {
        None =>
          orchestration_json = {
            "name": @json.to_json(service_name + "任务"),
            "description": @json.to_json(""),
            "steps": Json::array([]),
          }
        Some(Json::Object(omap)) => {
          check_exact(
            issues,
            omap,
            ["name", "description", "steps"],
            "orchestration",
          )
          let steps_out : Array[Json] = []
          match omap.get("steps") {
            None => ()
            Some(Json::Array(steps)) =>
              for si in 0..<steps.length() {
                let spath = "orchestration.steps[" + si.to_string() + "]"
                match steps[si] {
                  Json::Object(step) => {
                    check_exact(
                      issues,
                      step,
                      ["interfaceId", "inputTemplate"],
                      spath,
                    )
                    steps_out.push({
                      "interfaceId": manifest_raw(
                        step,
                        "interfaceId",
                        @json.to_json(""),
                      ),
                      "inputTemplate": manifest_raw(
                        step,
                        "inputTemplate",
                        Json::empty_object(),
                      ),
                    })
                  }
                  _ =>
                    issues.error(
                      spath, "IMPORT_STEP_INVALID", "orchestration step must be an object",
                    )
                }
              }
            Some(_) =>
              issues.error(
                "orchestration.steps", "IMPORT_STEP_INVALID", "steps must be an array",
              )
          }
          orchestration_json = {
            "name": manifest_raw(omap, "name", @json.to_json("")),
            "description": manifest_raw(omap, "description", @json.to_json("")),
            "steps": Json::array(steps_out),
          }
        }
        Some(_) => {
          issues.error(
            "orchestration", "IMPORT_ORCHESTRATION_INVALID", "orchestration must be an object",
          )
          orchestration_json = {
            "name": @json.to_json(service_name + "任务"),
            "description": @json.to_json(""),
            "steps": Json::array([]),
          }
        }
      }
    }
  }
  if !issues.errors.is_empty() {
    return {
      "format": REPORT_FORMAT,
      "verify": "FAIL",
      "mode": mode,
      "manifestFormat": MANIFEST_SCHEMA,
      "sourceDigest": source_digest,
      "summary": {
        "interfaces": scaffold_int(interfaces_json.length()),
        "errors": scaffold_int(issues.errors.length()),
        "warnings": scaffold_int(issues.warnings.length()),
      },
      "errors": Json::array(issues.errors),
      "warnings": Json::array(issues.warnings),
    }
  }
  let document : Json = {
    "schemaVersion": IMPORT_SCHEMA,
    "service": Json::object(service_map),
    "interfaces": Json::array(interfaces_json),
    "accessPolicy": Json::array(policies_json),
    "orchestration": orchestration_json,
  }
  let document_digest = scaffold_digest(document.stringify())
  let validation = validate_service_import(document, mode~, source_digest~)
  if scaffold_report_passed(validation) {
    scaffold_augment_report(validation, document, document_digest)
  } else {
    validation
  }
}
