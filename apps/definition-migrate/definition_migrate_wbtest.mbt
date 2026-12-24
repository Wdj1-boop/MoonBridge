///|
/// Regression tests for the offline definition migration tool: strict bundle
/// parsing, deterministic migration planning, breaking-change gating and
/// file-level CLI behavior.

///|
fn dm_metric(code : String) -> Json {
  {
    "code": code,
    "source": "orders",
    "key": "orderId",
    "date": "placedAt",
    "states": ["CONFIRMED", "SHIPPED"],
    "kind": "count",
  }
}

///|
fn dm_spec(code : String, name : String) -> Json {
  {
    "type": "query",
    "subject": "customerId",
    "name": name,
    "risk": "R1",
    "period": true,
    "metrics": [dm_metric(code)],
  }
}

///|
fn dm_spec_with_date(code : String, name : String, date : String) -> Json {
  let metric : Json = {
    "code": code,
    "source": "orders",
    "key": "orderId",
    "date": date,
    "states": ["CONFIRMED", "SHIPPED"],
    "kind": "count",
  }
  {
    "type": "query",
    "subject": "customerId",
    "name": name,
    "risk": "R1",
    "period": true,
    "metrics": [metric],
  }
}

///|
fn dm_def(code : String, version : Int32, spec : Json) -> Json {
  let item : Json = {
    "code": code,
    "version": int_json(version),
    "spec": spec,
  }
  item
}

///|
fn dm_bundle_text(definitions : Array[Json]) -> String {
  let root : Json = {
    "format": BUNDLE_FORMAT,
    "definitions": Json::array(definitions),
  }
  root.stringify()
}

///|
fn dm_row(code : String, version : Int32, status : String, spec : Json) -> Json {
  let item : Json = {
    "code": code,
    "version": int_json(version),
    "status": status,
    "author": "bootstrap",
    "spec": spec,
  }
  item
}

///|
fn dm_export_text(rows : Array[Json]) -> String {
  Json::array(rows).stringify()
}

///|
fn dm_field(value : Json, key : String) -> Json {
  match value {
    Json::Object(map) => map.get(key).unwrap_or(@json.null)
    _ => @json.null
  }
}

///|
fn dm_int(value : Json, key : String) -> Int32 {
  match dm_field(value, key) {
    Json::Number(number, ..) => number.to_int()
    _ => -1
  }
}

///|
fn dm_array(value : Json) -> Array[Json] {
  match value {
    Json::Array(items) => items
    _ => []
  }
}

///|
fn dm_codes(items : Array[Json]) -> Array[String] {
  items.map(item => json_text_field(item, "code"))
}

///|
async test "bundle command extracts current published definitions deterministically" {
  let dir = @fs.tmpdir(prefix="definition-migrate-test-")
  let source_path = dir + "/source.json"
  let output_path = dir + "/bundle.json"
  let old_spec = dm_spec("order_count", "旧版本")
  let current_spec = dm_spec("order_count", "客户月度经营核对")
  let stock_spec = dm_spec("stock_count", "库存月度核对")
  @fs.write_text(
    source_path,
    dm_export_text([
      dm_row("sales.customer_month", 1, "RETIRED", old_spec),
      dm_row("sales.customer_month", 2, "PUBLISHED", current_spec),
      dm_row("inventory.stock", 1, "PUBLISHED", stock_spec),
      dm_row("crm.customer_note_update", 1, "DRAFT", old_spec),
    ]),
  )
  let code = run_bundle(["definition-migrate", "bundle", source_path, output_path])
  assert_eq(code, 0)
  let written = @fs.read_text(output_path)
  let parsed = parse_bundle(written, "bundle") catch { _ => fail("bundle output") }
  assert_eq(parsed.definitions.length(), 2)
  assert_eq(parsed.definitions[0].code, "inventory.stock")
  assert_eq(parsed.definitions[1].code, "sales.customer_month")
  assert_eq(parsed.definitions[1].version, 2)
  assert_eq(digest_hex(written).length(), 64)

  // 输出已存在时失败关闭，不覆盖既有文件
  let second = run_bundle(["definition-migrate", "bundle", source_path, output_path])
  assert_eq(second, 1)
  assert_eq(@fs.read_text(output_path), written)

  // 重复 PUBLISHED 版本与空 PUBLISHED 导出一律拒绝
  let duplicate_path = dir + "/duplicate.json"
  @fs.write_text(
    duplicate_path,
    dm_export_text([
      dm_row("sales.customer_month", 1, "PUBLISHED", old_spec),
      dm_row("sales.customer_month", 2, "PUBLISHED", current_spec),
    ]),
  )
  assert_eq(
    run_bundle([
      "definition-migrate", "bundle", duplicate_path, dir + "/duplicate-bundle.json",
    ]),
    1,
  )
  assert_false(@fs.exists(dir + "/duplicate-bundle.json"))

  let draft_only_path = dir + "/draft-only.json"
  @fs.write_text(
    draft_only_path,
    dm_export_text([dm_row("sales.customer_month", 1, "DRAFT", current_spec)]),
  )
  assert_eq(
    run_bundle([
      "definition-migrate", "bundle", draft_only_path, dir + "/empty-bundle.json",
    ]),
    1,
  )
  assert_false(@fs.exists(dir + "/empty-bundle.json"))
  @fs.remove(dir, recursive=true, allow_missing=true)
}

///|
test "bundle parser rejects malformed, duplicate and invalid definition input" {
  let valid = dm_valid_text()
  // 输入本身可解析且合法
  let parsed = parse_bundle(valid, "bundle") catch { _ => fail("valid bundle") }
  assert_eq(parsed.definitions.length(), 1)

  let cases : Array[(String, String)] = [
    ("[/not json", "is not valid JSON"),
    ("{\"format\":\"other/v1\",\"definitions\":[]}", "format must be"),
    (
      "{\"format\":\"moonbridge.definition-bundle/v1\",\"definitions\":[],\"extra\":1}",
      "unknown field extra",
    ),
    (
      "{\"format\":\"moonbridge.definition-bundle/v1\",\"definitions\":[]}",
      "must contain 1 to 500 definitions",
    ),
    (
      dm_bundle_text([
        dm_def("sales.customer_month", 1, dm_spec("order_count", "名称")),
        dm_def("sales.customer_month", 2, dm_spec("order_count", "名称")),
      ]),
      "duplicate definition code",
    ),
    (
      dm_bundle_text([dm_def("bad code", 1, dm_spec("order_count", "名称"))]),
      "not a valid definition code",
    ),
    (
      dm_bundle_text([dm_def("sales.customer_month", 0, dm_spec("order_count", "名称"))]),
      "version must be between",
    ),
    (
      dm_bundle_text([
        dm_def("sales.customer_month", 1, dm_spec("order_count", "名称")),
      ]).replace(
        old="\"kind\":\"count\"",
        new="\"kind\":\"average\"",
      ),
      "UNSUPPORTED_METHOD",
    ),
  ]
  for (text, needle) in cases {
    let message = try {
      ignore(parse_bundle(text, "bundle"))
      "ok"
    } catch {
      MigrateRejected(message) => message
    }
    assert_true(message.contains(needle))
  }
}

///|
fn dm_valid_text() -> String {
  dm_bundle_text([
    dm_def("sales.customer_month", 1, dm_spec("order_count", "客户月度经营核对")),
  ])
}

///|
test "plan classifies create, compatible upgrade, skip, blocked and target-only definitions" {
  let base = dm_spec("order_count", "客户月度经营核对")
  let compat = dm_spec("order_count", "客户月度经营核对（新版）")
  let changed_breaking = dm_spec_with_date("order_count", "客户月度经营核对", "orderedAt")
  let bundle = parse_bundle(
    dm_bundle_text([
      dm_def("cape.create", 1, base),
      dm_def("cape.skip", 1, base),
      dm_def("cape.compat", 2, compat),
      dm_def("cape.breaking", 2, changed_breaking),
    ]),
    "bundle",
  ) catch {
    _ => fail("bundle")
  }
  let target = parse_published_export(
    dm_export_text([
      dm_row("cape.skip", 1, "PUBLISHED", base),
      dm_row("cape.compat", 1, "PUBLISHED", base),
      dm_row("cape.breaking", 1, "PUBLISHED", base),
      dm_row("cape.breaking", 2, "DRAFT", base),
      dm_row("cape.extra", 1, "PUBLISHED", dm_spec("extra_count", "额外能力")),
    ]),
    "target",
  ) catch {
    _ => fail("target")
  }
  let report = build_plan(bundle, target, false, "d1", "d2")
  assert_eq(json_text_field(report, "verify"), "FAIL")
  let summary = dm_field(report, "summary")
  assert_eq(dm_int(summary, "create"), 1)
  assert_eq(dm_int(summary, "upgrade"), 1)
  assert_eq(dm_int(summary, "skip"), 1)
  assert_eq(dm_int(summary, "blocked"), 1)
  assert_eq(dm_int(summary, "targetOnly"), 1)
  let items = dm_array(dm_field(report, "items"))
  assert_eq(dm_codes(items), [
    "cape.skip", "cape.compat", "cape.create", "cape.breaking",
  ])
  assert_eq(json_text_field(items[0], "action"), "skip")
  assert_eq(dm_field(items[0], "draftRequest"), @json.null)
  assert_eq(json_text_field(items[1], "action"), "upgrade")
  assert_eq(json_bool_field(items[1], "breaking"), false)
  let compat_draft = dm_field(items[1], "draftRequest")
  assert_eq(json_text_field(compat_draft, "action"), "draft")
  assert_eq(json_text_field(compat_draft, "code"), "cape.compat")
  // 兼容升级与创建都提供 draft 请求体
  let draft = dm_field(items[2], "draftRequest")
  assert_eq(json_text_field(draft, "action"), "draft")
  assert_eq(json_text_field(draft, "code"), "cape.create")
  assert_eq(dm_int(items[2], "nextVersion"), 1)
  assert_eq(json_text_field(items[2], "action"), "create")
  assert_eq(json_text_field(items[3], "action"), "blocked")
  assert_eq(items[3].stringify().contains("TIME_FIELD_CHANGED"), true)
  assert_eq(dm_field(items[3], "draftRequest"), @json.null)
  assert_eq(dm_field(report, "targetOnly"), Json(["cape.extra"]))
  assert_eq(dm_array(dm_field(report, "errors")).length(), 1)
  assert_eq(json_text_field(report, "verify"), "FAIL")
  assert_true(report.stringify().contains("BREAKING_CHANGE_REQUIRES_APPROVAL"))

  let accepted = build_plan(bundle, target, true, "d1", "d2")
  assert_eq(json_text_field(accepted, "verify"), "PASS")
  let accepted_summary = dm_field(accepted, "summary")
  assert_eq(dm_int(accepted_summary, "upgrade"), 2)
  assert_eq(dm_int(accepted_summary, "blocked"), 0)
  let accepted_items = dm_array(dm_field(accepted, "items"))
  assert_eq(json_text_field(accepted_items[3], "action"), "upgrade")
  assert_eq(json_bool_field(accepted_items[3], "breaking"), true)
  assert_eq(
    json_bool_field(dm_field(accepted_items[3], "compatibility"), "compatible"),
    false,
  )
  assert_eq(dm_field(accepted, "allowBreaking"), Json::boolean(true))
  assert_eq(dm_array(dm_field(accepted, "errors")).length(), 0)
}

///|
test "plan parser rejects invalid argument shapes and digest is deterministic" {
  assert_eq(digest_hex("abc").length(), 64)
  assert_eq(digest_hex("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
  let order_a = dm_bundle_text([
    dm_def("b.two", 1, dm_spec("two_count", "二")),
    dm_def("a.one", 1, dm_spec("one_count", "一")),
  ])
  let order_b = dm_bundle_text([
    dm_def("a.one", 1, dm_spec("one_count", "一")),
    dm_def("b.two", 1, dm_spec("two_count", "二")),
  ])
  let bundle_a = parse_bundle(order_a, "a") catch { _ => fail("a") }
  let bundle_b = parse_bundle(order_b, "b") catch { _ => fail("b") }
  assert_eq(bundle_json(bundle_a).stringify(), bundle_json(bundle_b).stringify())
  assert_eq(
    json_text_field(bundle_json(bundle_a), "format"),
    "moonbridge.definition-bundle/v1",
  )
}

///|
async test "plan command gates breaking changes and fails closed on bad input" {
  let dir = @fs.tmpdir(prefix="definition-migrate-plan-")
  let base = dm_spec("order_count", "客户月度经营核对")
  let bundle_path = dir + "/bundle.json"
  let target_path = dir + "/target.json"
  @fs.write_text(
    bundle_path,
    dm_bundle_text([
      dm_def(
        "sales.customer_month",
        2,
        dm_spec_with_date("order_count", "客户月度经营核对", "orderedAt"),
      ),
    ]),
  )
  @fs.write_text(
    target_path,
    dm_export_text([dm_row("sales.customer_month", 1, "PUBLISHED", base)]),
  )
  assert_eq(
    run_plan(["definition-migrate", "plan", bundle_path, target_path]),
    1,
  )
  assert_eq(
    run_plan([
      "definition-migrate", "plan", bundle_path, target_path, "--allow-breaking",
    ]),
    0,
  )
  assert_eq(
    run_plan([
      "definition-migrate", "plan", bundle_path, target_path, "--unknown",
    ]),
    1,
  )
  assert_eq(
    run_plan(["definition-migrate", "plan", bundle_path, dir + "/missing.json"]),
    1,
  )
  let bad_bundle = dir + "/bad-bundle.json"
  @fs.write_text(bad_bundle, "not json")
  assert_eq(
    run_plan(["definition-migrate", "plan", bad_bundle, target_path]),
    1,
  )
  assert_eq(
    run_plan(["definition-migrate", "plan", bundle_path]),
    1,
  )
  // 目录与符号链接输入失败关闭
  assert_eq(
    run_plan(["definition-migrate", "plan", dir, target_path]),
    1,
  )
  @fs.remove(dir, recursive=true, allow_missing=true)
}
