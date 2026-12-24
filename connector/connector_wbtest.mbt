///|
/// Regression tests for offline connector import contract validation.

///|
fn cw_get(value : Json, key : String) -> Json {
  match value {
    Json::Object(map) => map.get(key).unwrap_or(@json.null)
    _ => @json.null
  }
}

///|
fn cw_text(value : Json, key : String) -> String {
  match cw_get(value, key) {
    Json::String(text) => text
    _ => ""
  }
}

///|
fn cw_array(value : Json) -> Array[Json] {
  match value {
    Json::Array(items) => items
    _ => []
  }
}

///|
fn cw_bool(value : Json, key : String) -> Bool {
  cw_get(value, key) == Json::boolean(true)
}

///|
fn cw_int(value : Json, key : String) -> Int32 {
  match cw_get(value, key) {
    Json::Number(number, ..) => number.to_int()
    _ => -1
  }
}

///|
fn cw_codes(value : Json, key : String) -> Array[String] {
  cw_array(cw_get(value, key)).map(item => cw_text(item, "code"))
}

///|
fn cw_has_code(value : Json, key : String, code : String) -> Bool {
  cw_codes(value, key).contains(code)
}

///|
fn cw_object(value : Json) -> Map[String, Json] {
  match value {
    Json::Object(map) => map.copy()
    _ => Map([])
  }
}

///|
fn cw_patch_object(value : Json, patches : Array[(String, Json)]) -> Json {
  let map = cw_object(value)
  for patch in patches {
    map[patch.0] = patch.1
  }
  Json::object(map)
}

///|
fn cw_patch_service(
  document : Json,
  patches : Array[(String, Json)],
) -> Json {
  let root = cw_object(document)
  root["service"] = cw_patch_object(root["service"], patches)
  Json::object(root)
}

///|
fn cw_patch_interface(
  document : Json,
  index : Int32,
  patches : Array[(String, Json)],
) -> Json {
  let root = cw_object(document)
  match root.get("interfaces") {
    Some(Json::Array(items)) => {
      let next : Array[Json] = []
      for i in 0..<items.length() {
        if i == index {
          next.push(cw_patch_object(items[i], patches))
        } else {
          next.push(items[i])
        }
      }
      root["interfaces"] = Json::array(next)
    }
    _ => ()
  }
  Json::object(root)
}

///|
fn cw_base_document() -> Json {
  {
    "schemaVersion": "moonbridge.service-import/v1",
    "service": {
      "name": "示例 ERP",
      "baseUrl": "https://erp.example.com",
      "authType": "none",
      "description": "客户经营服务",
    },
    "interfaces": [
      {
        "id": "erp.customer.orders",
        "module": "客户",
        "capability": "客户经营",
        "name": "客户订单查询",
        "description": "按客户和月份查询订单",
        "method": "POST",
        "path": "/orders/query",
        "action": "read",
        "scope": "erp.customer.orders.read",
        "requestSchema": {
          "type": "object",
          "properties": {
            "customerId": { "type": "string" },
            "month": { "type": "string" },
            "tags": { "type": "array", "items": { "type": "string" } },
          },
          "required": ["customerId", "month"],
          "additionalProperties": false,
        },
        "responseMapping": {
          "departmentField": "department",
          "semantic": {
            "entity": "customer",
            "operation": "query",
            "keywords": ["客户"],
            "metrics": [
              {
                "code": "order_count",
                "label": "订单数",
                "keywords": ["订单"],
                "unit": "笔",
                "kind": "count",
              },
            ],
          },
        },
      },
    ],
    "accessPolicy": [
      { "interfaceId": "erp.customer.orders", "roles": ["employee", "manager"] },
    ],
    "orchestration": {
      "name": "客户经营汇总",
      "description": "汇总客户订单信息",
      "steps": [
        {
          "interfaceId": "erp.customer.orders",
          "inputTemplate": { "customerId": "C-102", "month": "2026-11" },
        },
      ],
    },
  }
}

///|
fn cw_deep_schema(depth : Int32) -> Json {
  let mut schema : Json = { "type": "string" }
  for _ in 0..<depth {
    schema = { "type": "object", "properties": { "next": schema } }
  }
  schema
}

///|
test "valid connector import document passes with summaries and digest" {
  let report = validate_service_import(
    cw_base_document(),
    mode="production",
    source_digest="abc123",
  )
  assert_eq(cw_text(report, "verify"), "PASS")
  assert_eq(cw_text(report, "format"), "moonbridge-connector-sdk-report/1")
  assert_eq(cw_text(report, "sourceDigest"), "abc123")
  assert_eq(cw_codes(report, "errors").length(), 0)
  assert_eq(cw_codes(report, "warnings").length(), 0)
  assert_eq(cw_text(cw_get(report, "service"), "name"), "示例 ERP")
  assert_eq(cw_text(cw_get(report, "service"), "authType"), "none")
  let interfaces = cw_array(cw_get(report, "interfaces"))
  assert_eq(interfaces.length(), 1)
  let item = interfaces[0]
  assert_eq(cw_text(item, "id"), "erp.customer.orders")
  assert_eq(cw_text(item, "method"), "POST")
  assert_eq(cw_text(item, "departmentField"), "department")
  assert_true(cw_bool(item, "semantic"))
  assert_eq(cw_array(cw_get(item, "roles")).length(), 2)
  let summary = cw_get(report, "summary")
  assert_eq(cw_int(summary, "errors"), 0)
  assert_eq(cw_int(summary, "interfaces"), 1)
  let orchestration = cw_get(report, "orchestration")
  assert_eq(cw_text(orchestration, "name"), "客户经营汇总")
  assert_eq(cw_array(cw_get(orchestration, "steps")).length(), 1)
}

///|
test "connector contract rejects invalid service and URL policies" {
  let bad_schema = cw_patch_object(cw_base_document(), [
    ("schemaVersion", Json::string("moonbridge.service-import/v2")),
  ])
  let report = validate_service_import(bad_schema)
  assert_eq(cw_text(report, "verify"), "FAIL")
  assert_true(cw_has_code(report, "errors", "IMPORT_SCHEMA_VERSION"))

  let http = cw_patch_service(cw_base_document(), [
    ("baseUrl", Json::string("http://127.0.0.1:8080/api")),
  ])
  assert_true(
    cw_has_code(validate_service_import(http), "errors", "SERVICE_URL_INVALID"),
  )
  let test_report = validate_service_import(http, mode="test")
  assert_eq(cw_text(test_report, "verify"), "PASS")

  let loopback = cw_patch_service(cw_base_document(), [
    ("baseUrl", Json::string("https://localhost/api")),
  ])
  assert_true(
    cw_has_code(
      validate_service_import(loopback),
      "errors",
      "SERVICE_URL_INVALID",
    ),
  )
  let query = cw_patch_service(cw_base_document(), [
    ("baseUrl", Json::string("https://erp.example.com/api?x=1")),
  ])
  assert_true(
    cw_has_code(validate_service_import(query), "errors", "SERVICE_URL_INVALID"),
  )
  let credentialed = cw_patch_service(cw_base_document(), [
    ("baseUrl", Json::string("https://user:secret-token@erp.example.com/api")),
  ])
  let credentialed_report = validate_service_import(credentialed)
  assert_true(
    cw_has_code(credentialed_report, "errors", "SERVICE_URL_INVALID"),
  )
  assert_eq(credentialed_report.stringify().contains("secret-token"), false)
  let auth = cw_patch_service(cw_base_document(), [
    ("authType", Json::string("basic")),
  ])
  assert_true(
    cw_has_code(validate_service_import(auth), "errors", "SERVICE_AUTH_INVALID"),
  )
  let extra = cw_patch_service(cw_base_document(), [
    ("secret", Json::string("must-not-be-here")),
  ])
  assert_true(
    cw_has_code(validate_service_import(extra), "errors", "UNEXPECTED_FIELDS"),
  )
  assert_eq(
    cw_codes(validate_service_import(extra), "errors").contains("UNEXPECTED_FIELDS"),
    true,
  )
}

///|
test "connector contract validates interface schema and semantic metadata" {
  let bad_path = cw_patch_interface(cw_base_document(), 0, [
    ("path", Json::string("orders/query")),
  ])
  assert_true(
    cw_has_code(
      validate_service_import(bad_path),
      "errors",
      "INTERFACE_PATH_INVALID",
    ),
  )
  let bad_method = cw_patch_interface(cw_base_document(), 0, [
    ("method", Json::string("PUT")),
  ])
  assert_true(
    cw_has_code(validate_service_import(bad_method), "errors", "METHOD_INVALID"),
  )
  let bad_action = cw_patch_interface(cw_base_document(), 0, [
    ("action", Json::string("delete")),
  ])
  assert_true(
    cw_has_code(validate_service_import(bad_action), "errors", "ACTION_INVALID"),
  )
  let bad_scope = cw_patch_interface(cw_base_document(), 0, [
    ("scope", Json::string("bad scope")),
  ])
  assert_true(
    cw_has_code(
      validate_service_import(bad_scope),
      "errors",
      "IMPORT_SCOPE_INVALID",
    ),
  )
  let missing_required = cw_patch_interface(cw_base_document(), 0, [
    (
      "requestSchema",
      {
        "type": "object",
        "properties": { "customerId": { "type": "string" } },
        "required": ["month"],
      },
    ),
  ])
  assert_true(
    cw_has_code(
      validate_service_import(missing_required),
      "errors",
      "CONTRACT_REQUIRED_MAPPING",
    ),
  )
  let bad_type = cw_patch_interface(cw_base_document(), 0, [
    (
      "requestSchema",
      {
        "type": "object",
        "properties": { "customerId": { "type": "uuid" } },
        "required": [],
      },
    ),
  ])
  assert_true(
    cw_has_code(
      validate_service_import(bad_type),
      "errors",
      "CONTRACT_INVALID",
    ),
  )
  let additional = cw_patch_interface(cw_base_document(), 0, [
    (
      "requestSchema",
      {
        "type": "object",
        "properties": { "customerId": { "type": "string" } },
        "required": [],
        "additionalProperties": true,
      },
    ),
  ])
  assert_true(
    cw_has_code(
      validate_service_import(additional),
      "warnings",
      "ADDITIONAL_PROPERTIES_IGNORED",
    ),
  )
  let missing_department = cw_patch_interface(cw_base_document(), 0, [
    ("responseMapping", { "fields": ["orderId"] }),
  ])
  assert_true(
    cw_has_code(
      validate_service_import(missing_department),
      "errors",
      "INVALID_departmentField",
    ),
  )
  let bad_semantic = cw_patch_interface(cw_base_document(), 0, [
    (
      "responseMapping",
      {
        "departmentField": "department",
        "semantic": { "entity": "", "metrics": [] },
      },
    ),
  ])
  assert_true(
    cw_has_code(
      validate_service_import(bad_semantic),
      "errors",
      "SEMANTIC_INVALID_ENTITY",
    ),
  )
  let deep = cw_patch_interface(cw_base_document(), 0, [
    ("requestSchema", cw_deep_schema(14)),
  ])
  assert_true(
    cw_has_code(
      validate_service_import(deep),
      "errors",
      "SCHEMA_DEPTH_LIMIT",
    ),
  )
  let bad_enum = cw_patch_interface(cw_base_document(), 0, [
    (
      "requestSchema",
      {
        "type": "object",
        "properties": { "customerId": { "type": "string", "enum": "x" } },
        "required": [],
      },
    ),
  ])
  assert_true(
    cw_has_code(
      validate_service_import(bad_enum),
      "errors",
      "CONTRACT_INVALID",
    ),
  )
}

///|
test "connector contract rejects duplicate interfaces and invalid policies" {
  let base = cw_base_document()
  let root = cw_object(base)
  let original = cw_array(root["interfaces"])[0]
  root["interfaces"] = Json::array([original, original])
  let duplicate = validate_service_import(Json::object(root))
  assert_true(
    cw_has_code(duplicate, "errors", "IMPORT_INTERFACE_DUPLICATE"),
  )
  let root = cw_object(base)
  root["accessPolicy"] = Json::array([
    { "interfaceId": "missing.interface", "roles": ["employee"] },
  ])
  let unknown = validate_service_import(Json::object(root))
  assert_true(cw_has_code(unknown, "errors", "IMPORT_POLICY_REFERENCE"))
  let root = cw_object(base)
  root["accessPolicy"] = Json::array([
    { "interfaceId": "erp.customer.orders", "roles": ["admin"] },
  ])
  let bad_role = validate_service_import(Json::object(root))
  assert_true(cw_has_code(bad_role, "errors", "IMPORT_ROLE_INVALID"))
  let root = cw_object(base)
  root["accessPolicy"] = Json::array([
    { "interfaceId": "erp.customer.orders", "roles": [] },
  ])
  let empty_role = validate_service_import(Json::object(root))
  assert_eq(cw_text(empty_role, "verify"), "PASS")
  assert_true(cw_has_code(empty_role, "warnings", "EMPTY_ROLE_POLICY"))
  let root = cw_object(base)
  root["accessPolicy"] = Json::array([
    { "interfaceId": "erp.customer.orders", "roles": ["employee"] },
    { "interfaceId": "erp.customer.orders", "roles": ["manager"] },
  ])
  let duplicate_policy = validate_service_import(Json::object(root))
  assert_true(
    cw_has_code(duplicate_policy, "errors", "IMPORT_POLICY_DUPLICATE"),
  )
  let root = cw_object(base)
  root["interfaces"] = Json::array([])
  let empty = validate_service_import(Json::object(root))
  assert_true(cw_has_code(empty, "errors", "IMPORT_INTERFACE_LIMIT"))
}

///|
test "connector contract validates orchestration steps and template warnings" {
  let base = cw_base_document()
  let root = cw_object(base)
  root["orchestration"] = {
    "name": "汇总",
    "description": "",
    "steps": [
      {
        "interfaceId": "missing.interface",
        "inputTemplate": { "customerId": 123, "tenantId": "extra" },
      },
    ],
  }
  let report = validate_service_import(Json::object(root))
  assert_true(cw_has_code(report, "errors", "IMPORT_STEP_INVALID"))
  let root = cw_object(base)
  root["orchestration"] = {
    "name": "汇总",
    "description": "",
    "steps": [
      {
        "interfaceId": "erp.customer.orders",
        "inputTemplate": { "customerId": 123, "tenantId": "extra" },
      },
    ],
  }
  let warnings = validate_service_import(Json::object(root))
  assert_eq(cw_text(warnings, "verify"), "PASS")
  assert_true(
    cw_has_code(warnings, "warnings", "INPUT_TEMPLATE_TYPE_MISMATCH"),
  )
  assert_true(
    cw_has_code(warnings, "warnings", "INPUT_TEMPLATE_UNKNOWN_FIELD"),
  )
  assert_true(
    cw_has_code(warnings, "warnings", "INPUT_TEMPLATE_MISSING_REQUIRED"),
  )
  let root = cw_object(base)
  let steps : Array[Json] = []
  for _ in 0..<9 {
    steps.push({
      "interfaceId": "erp.customer.orders",
      "inputTemplate": { "customerId": "C-102", "month": "2026-11" },
    })
  }
  root["orchestration"] = {
    "name": "过多步骤",
    "description": "",
    "steps": Json::array(steps),
  }
  let too_many = validate_service_import(Json::object(root))
  assert_true(cw_has_code(too_many, "errors", "IMPORT_STEP_LIMIT"))
  let root = cw_object(base)
  root["orchestration"] = "invalid"
  let bad_orchestration = validate_service_import(Json::object(root))
  assert_true(
    cw_has_code(bad_orchestration, "errors", "IMPORT_ORCHESTRATION_INVALID"),
  )
}

///|
test "connector report is deterministic and fails closed on malformed input" {
  let non_object = validate_service_import(Json::array([]))
  assert_eq(cw_text(non_object, "verify"), "FAIL")
  assert_true(cw_has_code(non_object, "errors", "IMPORT_DOCUMENT_INVALID"))
  let bad_mode = validate_service_import(cw_base_document(), mode="staging")
  assert_true(cw_has_code(bad_mode, "errors", "SDK_MODE_INVALID"))
  let extra = cw_patch_object(cw_base_document(), [
    ("zeta", Json::string("z")),
    ("alpha", Json::string("a")),
  ])
  let first = validate_service_import(extra).stringify()
  let second = validate_service_import(extra).stringify()
  assert_eq(first, second)
  let codes = cw_codes(validate_service_import(extra), "errors")
  assert_eq(codes.length(), 2)
  assert_eq(codes[0], "UNEXPECTED_FIELDS")
  assert_true(first.contains("document.alpha") && first.contains("document.zeta"))
}

///|
fn cw_manifest() -> Json {
  {
    "schemaVersion": "moonbridge.connector-manifest/v1",
    "service": {
      "name": "示例 ERP",
      "baseUrl": "https://erp.example.com",
    },
    "interfaces": [
      {
        "id": "erp.customer.orders",
        "module": "客户",
        "capability": "客户经营",
        "name": "客户订单查询",
        "method": "POST",
        "path": "/orders/query",
        "action": "read",
        "departmentField": "department",
        "semantic": {
          "entity": "customer",
          "operation": "query",
          "keywords": ["客户"],
          "metrics": [
            {
              "code": "order_count",
              "label": "订单数",
              "keywords": ["订单"],
              "unit": "笔",
              "kind": "count",
            },
          ],
        },
      },
      {
        "id": "erp.customer.note",
        "module": "客户",
        "capability": "客户经营",
        "name": "客户备注更新",
        "description": "更新客户备注",
        "method": "POST",
        "path": "/notes/update",
        "action": "write",
        "scope": "erp.customer.note.write",
        "roles": ["manager"],
      },
    ],
  }
}

///|
test "connector manifest scaffold fills defaults and validates the document" {
  assert_eq(connector_manifest_format(), "moonbridge.connector-manifest/v1")
  let report = scaffold_service_import(
    cw_manifest(),
    source_digest="manifest-digest",
  )
  assert_eq(cw_text(report, "verify"), "PASS")
  assert_eq(cw_text(report, "format"), "moonbridge-connector-sdk-report/1")
  assert_eq(cw_text(report, "manifestFormat"), "moonbridge.connector-manifest/v1")
  assert_eq(cw_text(report, "sourceDigest"), "manifest-digest")
  assert_eq(cw_text(report, "documentDigest").length(), 64)
  let document = cw_get(report, "document")
  assert_eq(cw_text(document, "schemaVersion"), "moonbridge.service-import/v1")
  assert_eq(cw_text(cw_get(document, "service"), "authType"), "none")
  assert_eq(cw_text(cw_get(document, "service"), "description"), "")
  let interfaces = cw_array(cw_get(document, "interfaces"))
  assert_eq(interfaces.length(), 2)
  let read = interfaces[0]
  assert_eq(cw_text(read, "scope"), "erp.customer.orders.read")
  assert_eq(cw_text(read, "description"), "")
  let read_schema = cw_get(read, "requestSchema")
  assert_eq(cw_text(read_schema, "type"), "object")
  assert_true(
    cw_get(read_schema, "properties") is Json::Object(props) &&
    props.is_empty(),
  )
  assert_eq(cw_get(read_schema, "additionalProperties"), Json::boolean(false))
  assert_eq(
    cw_text(cw_get(read, "responseMapping"), "departmentField"),
    "department",
  )
  assert_eq(
    cw_text(cw_get(cw_get(read, "responseMapping"), "semantic"), "entity"),
    "customer",
  )
  let write = interfaces[1]
  assert_eq(cw_text(write, "scope"), "erp.customer.note.write")
  assert_eq(cw_text(cw_get(write, "responseMapping"), "departmentField"), "")
  let policies = cw_array(cw_get(document, "accessPolicy"))
  assert_eq(policies.length(), 2)
  assert_eq(cw_text(policies[0], "interfaceId"), "erp.customer.orders")
  let first_roles = cw_array(cw_get(policies[0], "roles"))
  assert_eq(first_roles.length(), 1)
  assert_eq(first_roles[0], Json::string("employee"))
  assert_eq(cw_text(policies[1], "interfaceId"), "erp.customer.note")
  let orchestration = cw_get(document, "orchestration")
  assert_eq(cw_text(orchestration, "name"), "示例 ERP任务")
  assert_eq(cw_array(cw_get(orchestration, "steps")).length(), 0)
  assert_eq(cw_text(validate_service_import(document), "verify"), "PASS")
  assert_eq(
    scaffold_service_import(cw_manifest()).stringify(),
    scaffold_service_import(cw_manifest()).stringify(),
  )
}

///|
test "connector manifest scaffold rejects invalid input without leaking secrets" {
  let bad_root = scaffold_service_import(Json::array([]))
  assert_true(cw_has_code(bad_root, "errors", "MANIFEST_DOCUMENT_INVALID"))
  assert_eq(bad_root.stringify().contains("\"document\""), false)
  let bad_schema = cw_patch_object(cw_manifest(), [
    ("schemaVersion", Json::string("moonbridge.connector-manifest/v2")),
  ])
  assert_true(
    cw_has_code(
      scaffold_service_import(bad_schema),
      "errors",
      "MANIFEST_SCHEMA_VERSION",
    ),
  )
  let unknown_root = cw_patch_object(cw_manifest(), [
    ("extra", Json::string("not-allowed")),
  ])
  let unknown_root_report = scaffold_service_import(unknown_root)
  assert_true(cw_has_code(unknown_root_report, "errors", "UNEXPECTED_FIELDS"))
  assert_true(unknown_root_report.stringify().contains("manifest.extra"))

  let missing_department_root = cw_object(cw_manifest())
  match missing_department_root.get("interfaces") {
    Some(Json::Array(items)) => {
      let rows : Array[Json] = []
      for i in 0..<items.length() {
        if i == 0 {
          let row = cw_object(items[i])
          let next : Map[String, Json] = Map([])
          for key, value in row {
            if key != "departmentField" {
              next[key] = value
            }
          }
          rows.push(Json::object(next))
        } else {
          rows.push(items[i])
        }
      }
      missing_department_root["interfaces"] = Json::array(rows)
    }
    _ => ()
  }
  let missing = scaffold_service_import(Json::object(missing_department_root))
  assert_true(cw_has_code(missing, "errors", "DEPARTMENT_FIELD_REQUIRED"))

  let bad_roles = cw_patch_interface(cw_manifest(), 1, [
    ("roles", Json::array([Json::string("admin")])),
  ])
  assert_true(
    cw_has_code(
      scaffold_service_import(bad_roles),
      "errors",
      "IMPORT_ROLE_INVALID",
    ),
  )
  let empty_roles = cw_patch_interface(cw_manifest(), 0, [
    ("roles", Json::array([])),
  ])
  let empty_roles_report = scaffold_service_import(empty_roles)
  assert_eq(cw_text(empty_roles_report, "verify"), "PASS")
  assert_true(cw_has_code(empty_roles_report, "warnings", "EMPTY_ROLE_POLICY"))

  let bad_orchestration = cw_patch_object(cw_manifest(), [
    ("orchestration", Json::string("invalid")),
  ])
  assert_true(
    cw_has_code(
      scaffold_service_import(bad_orchestration),
      "errors",
      "IMPORT_ORCHESTRATION_INVALID",
    ),
  )
  let custom_orchestration = cw_patch_object(cw_manifest(), [
    (
      "orchestration",
      {
        "name": "批量处理",
        "steps": [{ "interfaceId": "erp.customer.orders" }],
      },
    ),
  ])
  let custom_report = scaffold_service_import(custom_orchestration)
  assert_eq(cw_text(custom_report, "verify"), "PASS")
  let custom_doc = cw_get(custom_report, "document")
  let custom_orth = cw_get(custom_doc, "orchestration")
  assert_eq(cw_text(custom_orth, "description"), "")
  let custom_steps = cw_array(cw_get(custom_orth, "steps"))
  assert_eq(custom_steps.length(), 1)
  assert_eq(cw_text(custom_steps[0], "inputTemplate"), "")
  assert_true(
    cw_get(custom_steps[0], "inputTemplate") is Json::Object(step_input) &&
    step_input.is_empty(),
  )

  let loopback = cw_patch_service(cw_manifest(), [
    ("baseUrl", Json::string("http://127.0.0.1:8080")),
  ])
  let loopback_report = scaffold_service_import(loopback)
  assert_true(cw_has_code(loopback_report, "errors", "SERVICE_URL_INVALID"))
  assert_eq(loopback_report.stringify().contains("\"document\""), false)
  assert_eq(
    cw_text(scaffold_service_import(loopback, mode="test"), "verify"),
    "PASS",
  )
  let credentialed = cw_patch_service(cw_manifest(), [
    ("baseUrl", Json::string("https://user:secret-token@erp.example.com")),
  ])
  let credentialed_report = scaffold_service_import(credentialed)
  assert_true(
    cw_has_code(credentialed_report, "errors", "SERVICE_URL_INVALID"),
  )
  assert_eq(credentialed_report.stringify().contains("secret-token"), false)
  assert_true(
    cw_has_code(
      scaffold_service_import(cw_manifest(), mode="staging"),
      "errors",
      "SDK_MODE_INVALID",
    ),
  )
}
