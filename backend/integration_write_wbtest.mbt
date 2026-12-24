///|
fn iw_row(
  semantic : Json,
  required : Array[String],
) -> Json {
  let properties : Map[String, Json] = Map([])
  let requiredJson : Array[Json] = []
  for key in required {
    properties[key] = { "type": "string" }
    requiredJson.push(@json.to_json(key))
  }
  {
    "id": "erp.supplier.notePreview",
    "service_id": "erp-service",
    "base_url": "https://erp.example.test",
    "auth_type": "bearer",
    "request_schema": {
      "type": "object",
      "properties": Json::object(properties),
      "required": Json::array(requiredJson),
    },
    "response_mapping": { "semantic": semantic },
  }
}

///|
test "generic write target prefers semantic target field then schema fallback" {
  let row = iw_row(
    { "targetField": "supplierId" },
    ["supplierId", "note"],
  )
  assert_eq(
    interface_write_target(row, {
      "supplierId": "V-102",
      "note": "每周三对账",
    }),
    "V-102",
  )
  // Missing configured target falls back to the first string required field.
  assert_eq(
    interface_write_target(row, { "note": "每周三对账" }),
    "每周三对账",
  )
  // Non-string target fields are skipped, never stringified into a target.
  assert_eq(
    interface_write_target(
      row,
      { "supplierId": 102, "note": "每周三对账" },
    ),
    "每周三对账",
  )
  // Long targets are bounded, and a missing target uses a stable interface id.
  let long = "X".repeat(260)
  let bounded = interface_write_target(row, { "supplierId": long })
  assert_eq(bounded.length(), 200)
  let empty_row = iw_row({}, [])
  assert_eq(
    interface_write_target(empty_row, { "supplierId": "V-102" }),
    "interface:erp.supplier.notePreview",
  )
}

///|
test "generic write snapshot rejects interface or service drift" {
  let data : Json = {
    "interfaceId": "erp.supplier.notePreview",
    "serviceId": "erp-service",
    "baseUrl": "https://erp.example.test",
    "authType": "bearer",
  }
  let row = iw_row({}, ["supplierId"])
  assert_true(interface_write_snapshot_matches(data, row))
  assert_false(
    interface_write_snapshot_matches(
      join(data, { "serviceId": "other-service" }),
      row,
    ),
  )
  assert_false(
    interface_write_snapshot_matches(
      join(data, { "baseUrl": "https://evil.example.test" }),
      row,
    ),
  )
  assert_false(
    interface_write_snapshot_matches(
      join(data, { "authType": "none" }),
      row,
    ),
  )
}

///|
test "generic write response classification never claims ambiguous outcomes" {
  let ok = classify_interface_write_response("cmd-1", 200, "digest")
  assert_eq(s(ok, "outcome"), "SUCCEEDED")
  assert_eq(s(ok, "externalRef"), "cmd-1")
  assert_eq(s(ok, "responseDigest"), "digest")
  assert_eq(n(ok, "httpStatus"), 200)
  assert_false(flag(ok, "replayed"))

  let emptied = classify_interface_write_response("cmd-2", 204, "digest")
  assert_eq(s(emptied, "outcome"), "SUCCEEDED")

  for status in [400, 401, 403, 404, 405, 409, 422, 429] {
    let rejected = classify_interface_write_response("cmd-3", status, "")
    assert_eq(s(rejected, "outcome"), "NOT_EXECUTED")
    assert_eq(s(rejected, "externalRef"), "cmd-3")
    assert_false(flag(rejected, "replayed"))
  }

  // Timeouts, redirects and server failures may or may not have applied and
  // must stay UNKNOWN so no later observation can resend them.
  for status in [0, 302, 408, 425, 500, 502, 503, 504] {
    let unknown = classify_interface_write_response("cmd-4", status, "")
    assert_eq(s(unknown, "outcome"), "UNKNOWN")
    assert_eq(s(unknown, "externalRef"), "")
    assert_false(flag(unknown, "replayed"))
  }
}
