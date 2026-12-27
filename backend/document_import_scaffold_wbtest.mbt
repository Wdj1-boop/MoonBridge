///|
/// Consistency regression between the offline connector manifest scaffold and
/// the backend service-import normalization rules.
test "scaffolded connector manifest normalizes into backend import draft" {
  let manifest : Json = {
    "schemaVersion": "moonbridge.connector-manifest/v1",
    "service": { "name": "示例 ERP", "baseUrl": "https://erp.example.com" },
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
        "requestSchema": {
          "type": "object",
          "properties": {
            "customerId": { "type": "string" },
            "month": { "type": "string" },
          },
          "required": ["customerId", "month"],
          "additionalProperties": false,
        },
      },
      {
        "id": "erp.customer.note",
        "module": "客户",
        "capability": "客户经营",
        "name": "客户备注更新",
        "method": "POST",
        "path": "/notes/update",
        "action": "write",
        "roles": ["manager"],
      },
    ],
  }
  let report = @connector.scaffold_service_import(manifest)
  assert_eq(s(report, "verify"), "PASS")
  let document = get(report, "document")
  let draft = normalize_import_draft("scaffold-1", document) catch {
    _ => fail("scaffolded document must pass backend normalization")
  }
  assert_eq(s(draft, "importId"), "scaffold-1")
  let service = get(draft, "service")
  assert_eq(s(service, "id"), "service-import-scaffold-1")
  assert_eq(s(service, "authType"), "none")
  let interfaces = arr(get(draft, "interfaces"))
  assert_eq(interfaces.length(), 2)
  assert_eq(s(interfaces[0], "id"), "service-import-scaffold-1.1")
  assert_eq(s(interfaces[0], "sourceId"), "erp.customer.orders")
  assert_eq(s(interfaces[0], "scope"), "erp.customer.orders.read")
  assert_eq(s(interfaces[1], "id"), "service-import-scaffold-1.2")
  assert_eq(s(interfaces[1], "sourceId"), "erp.customer.note")
  assert_eq(s(interfaces[1], "scope"), "erp.customer.note.write")
  assert_eq(arr(get(interfaces[0], "roles")).length(), 1)
  assert_eq(arr(get(interfaces[1], "roles")).length(), 1)
  assert_eq(arr(get(draft, "agents")).length(), 3)
  let roles = arr(get(draft, "roles"))
  assert_eq(roles.length(), 2)
  assert_eq(arr(get(roles[0], "scopes")).length(), 1)
  assert_eq(arr(get(roles[1], "scopes")).length(), 1)
  let application = get(draft, "application")
  assert_eq(s(application, "name"), "示例 ERP任务")
  assert_eq(arr(get(application, "steps")).length(), 0)
  assert_eq(arr(get(application, "permissionScopes")).length(), 2)
}

///|
test "remote scan semantics use stable scoped metadata without source snapshots" {
  let record : Json = {
    "service_key": "ssh://git.example/erp:root:default",
    "document": "raw source and credentials must not be indexed",
  }
  let service : Json = {
    "id": "service-import-revision-1",
    "name": "客户经营服务",
    "description": "订单查询能力",
    "baseUrl": "https://internal.example",
  }
  let row : Json = {
    "sourceId": "erp.customer.orders",
    "module": "客户",
    "capability": "客户经营",
    "name": "客户订单查询",
    "description": "按客户查询订单",
    "action": "read",
    "scope": "erp.customer.orders.read",
    "method": "POST",
    "path": "/orders/query",
    "requestSchema": { "type": "object" },
    "responseMapping": {
      "departmentField": "department",
      "semantic": { "entity": "order" },
    },
    "codeEvidence": "raw source and credentials must not be indexed",
  }
  let prefix = remote_scan_semantic_prefix(record, service)
  assert_eq(prefix, "remote-scan:ssh://git.example/erp:root:default:")
  let content = remote_scan_semantic_content(service, row)
  assert_true(content.contains("客户订单查询"))
  assert_true(content.contains("erp.customer.orders.read"))
  assert_true(content.contains("\"entity\":\"order\""))
  assert_false(content.contains("raw source"))
  assert_false(content.contains("internal.example"))
  assert_false(content.contains("codeEvidence"))
}
