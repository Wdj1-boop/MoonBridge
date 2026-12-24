///|
/// Regression tests for the offline connector SDK CLI file/argument handling.

///|
fn csd_document_text(base_url : String) -> String {
  let document : Json = {
    "schemaVersion": "moonbridge.service-import/v1",
    "service": {
      "name": "示例服务",
      "baseUrl": base_url,
      "authType": "none",
      "description": "connector sdk fixture",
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
          },
          "required": ["customerId", "month"],
        },
        "responseMapping": { "departmentField": "department" },
      },
    ],
    "accessPolicy": [
      { "interfaceId": "erp.customer.orders", "roles": ["employee"] },
    ],
    "orchestration": {
      "name": "客户经营汇总",
      "description": "",
      "steps": [
        {
          "interfaceId": "erp.customer.orders",
          "inputTemplate": { "customerId": "C-102", "month": "2026-11" },
        },
      ],
    },
  }
  document.stringify()
}

///|
async test "connector-sdk validate handles valid and invalid fixtures" {
  let dir = @fs.tmpdir(prefix="connector-sdk-test-")
  let valid = dir + "/valid.json"
  @fs.write_text(valid, csd_document_text("https://erp.example.com"))
  assert_eq(run_validate(["connector-sdk", "validate", valid]), 0)
  let fixture = dir + "/loopback.json"
  @fs.write_text(fixture, csd_document_text("http://127.0.0.1:8080"))
  assert_eq(run_validate(["connector-sdk", "validate", fixture]), 1)
  assert_eq(
    run_validate(["connector-sdk", "validate", fixture, "--mode", "test"]),
    0,
  )
  assert_eq(
    run_validate(["connector-sdk", "validate", fixture, "--mode", "staging"]),
    1,
  )
  assert_eq(
    run_validate(["connector-sdk", "validate", fixture, "--unknown"]),
    1,
  )
  assert_eq(run_validate(["connector-sdk", "validate"]), 1)
  assert_eq(
    run_validate(["connector-sdk", "validate", dir + "/missing.json"]),
    1,
  )
  assert_eq(run_validate(["connector-sdk", "validate", dir]), 1)
  let invalid = dir + "/invalid.json"
  @fs.write_text(invalid, "{not json")
  assert_eq(run_validate(["connector-sdk", "validate", invalid]), 1)
  let invalid_schema = dir + "/invalid-schema.json"
  @fs.write_text(invalid_schema, "{ \"schemaVersion\": \"x\" }")
  assert_eq(run_validate(["connector-sdk", "validate", invalid_schema]), 1)
  let failed = failure_report("usage", "USAGE_INVALID", "usage")
  assert_eq(report_verify(failed), false)
  let command_report = with_command(
    @connector.validate_service_import(
      @json.parse(@fs.read_text(valid), reject_duplicate_keys=true),
    ),
    "validate",
  )
  assert_eq(report_verify(command_report), true)
  assert_eq(@connector.connector_report_format(), "moonbridge-connector-sdk-report/1")
  @fs.remove(dir, recursive=true, allow_missing=true)
}

///|
fn csd_manifest_text() -> String {
  let manifest : Json = {
    "schemaVersion": "moonbridge.connector-manifest/v1",
    "service": {
      "name": "示例 ERP",
      "baseUrl": "https://erp.example.com",
      "authType": "bearer",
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
      },
    ],
  }
  manifest.stringify()
}

///|
async test "connector-sdk scaffold writes a validated document and fails closed" {
  let dir = @fs.tmpdir(prefix="connector-sdk-scaffold-")
  let manifest = dir + "/manifest.json"
  let output = dir + "/service-import.json"
  @fs.write_text(manifest, csd_manifest_text())
  assert_eq(run_scaffold(["connector-sdk", "scaffold", manifest, output]), 0)
  let written = @fs.read_text(output)
  let document = @json.parse(written, reject_duplicate_keys=true)
  let validated : Json = @connector.validate_service_import(document)
  assert_eq(
    match validated {
      Json::Object(map) =>
        match map.get("verify") {
          Some(Json::String(value)) => value
          _ => ""
        }
      _ => ""
    },
    "PASS",
  )
  let document_map = match document {
    Json::Object(map) => map
    _ => fail("expected document object")
  }
  assert_eq(
    match document_map.get("schemaVersion") {
      Some(Json::String(value)) => value
      _ => ""
    },
    "moonbridge.service-import/v1",
  )
  assert_eq(run_scaffold(["connector-sdk", "scaffold", manifest, output]), 1)
  assert_eq(@fs.read_text(output), written)

  let invalid_manifest = dir + "/invalid-manifest.json"
  @fs.write_text(invalid_manifest, "{\"schemaVersion\":\"bad\"}")
  let invalid_output = dir + "/invalid-output.json"
  assert_eq(
    run_scaffold([
      "connector-sdk",
      "scaffold",
      invalid_manifest,
      invalid_output,
    ]),
    1,
  )
  assert_false(@fs.exists(invalid_output))

  let bad_json = dir + "/bad.json"
  @fs.write_text(bad_json, "{not json")
  assert_eq(
    run_scaffold([
      "connector-sdk",
      "scaffold",
      bad_json,
      dir + "/bad-output.json",
    ]),
    1,
  )
  assert_false(@fs.exists(dir + "/bad-output.json"))
  assert_eq(run_scaffold(["connector-sdk", "scaffold", manifest]), 1)
  assert_eq(run_scaffold(["connector-sdk", "scaffold", manifest, manifest]), 1)
  assert_eq(
    run_scaffold([
      "connector-sdk",
      "scaffold",
      manifest,
      dir + "/mode.json",
      "--mode",
      "staging",
    ]),
    1,
  )
  assert_eq(
    run_scaffold([
      "connector-sdk",
      "scaffold",
      manifest,
      dir + "/opt.json",
      "--unknown",
      "value",
    ]),
    1,
  )
  assert_eq(
    run_scaffold([
      "connector-sdk",
      "scaffold",
      dir + "/missing.json",
      dir + "/missing-out.json",
    ]),
    1,
  )
  assert_false(@fs.exists(dir + "/missing-out.json"))
  assert_eq(
    run_scaffold([
      "connector-sdk",
      "scaffold",
      manifest,
      dir + "/test-mode.json",
      "--mode",
      "test",
    ]),
    0,
  )
  @fs.remove(dir, recursive=true, allow_missing=true)
}
