///|
/// Regression tests for the shared contract compatibility and definition spec
/// validation rules used by both the backend API and offline migration tooling.

///|
fn catalog_int_value(value : Json) -> Int32 {
  match value {
    Json::Number(number, ..) => number.to_int()
    _ => -1
  }
}

///|
fn catalog_base_metric() -> Json {
  {
    "code": "order_count",
    "source": "orders",
    "key": "orderId",
    "date": "placedAt",
    "states": ["CONFIRMED", "SHIPPED"],
    "kind": "count",
  }
}

///|
fn catalog_base_spec() -> Json {
  {
    "type": "query",
    "subject": "customerId",
    "name": "客户月度经营核对",
    "risk": "R1",
    "period": true,
    "metrics": [catalog_base_metric()],
  }
}

///|
fn catalog_spec_with_metric_field(field : String, value : Json) -> Json {
  let metric = compat_obj(catalog_base_metric()).copy()
  metric[field] = value
  let spec = compat_obj(catalog_base_spec()).copy()
  spec["metrics"] = Json::array([Json::object(metric)])
  Json::object(spec)
}

///|
test "shared contract compatibility classifies rename as compatible and other fields as breaking" {
  let base = catalog_base_spec()
  let renamed = compat_obj(base).copy()
  renamed["name"] = Json::string("客户月度经营核对（新版）")
  let compatible = contract_compat(base, Json::object(renamed))
  assert_eq(compat_get(compatible, "compatible"), Json::boolean(true))
  assert_eq(compat_get(compatible, "initial"), Json::boolean(false))
  let changes = compat_arr(compat_get(compatible, "changes"))
  assert_eq(changes.length(), 1)
  assert_eq(compat_get(changes[0], "kind"), Json::string("compatible"))
  assert_eq(
    compat_get(changes[0], "reason"),
    Json::string("DISPLAY_FIELD_CHANGED"),
  )

  let cases : Array[(Json, String, String)] = [
    (
      catalog_spec_with_metric_field("date", Json::string("orderedAt")),
      "metrics[order_count].date",
      "TIME_FIELD_CHANGED",
    ),
    (
      catalog_spec_with_metric_field("key", Json::string("customerOrderId")),
      "metrics[order_count].key",
      "PRIMARY_KEY_CHANGED",
    ),
    (
      catalog_spec_with_metric_field("source", Json::string("purchases")),
      "metrics[order_count].source",
      "SOURCE_CHANGED",
    ),
    (
      catalog_spec_with_metric_field("kind", Json::string("difference")),
      "metrics[order_count].kind",
      "FORMULA_CHANGED",
    ),
  ]
  for (next, path, reason) in cases {
    let result = contract_compat(base, next)
    assert_eq(compat_get(result, "compatible"), Json::boolean(false))
    assert_eq(catalog_int_value(compat_get(result, "breakingCount")), 1)
    let changes = compat_arr(compat_get(result, "changes"))
    assert_eq(changes.length(), 1)
    assert_eq(compat_get(changes[0], "path"), Json::string(path))
    assert_eq(compat_get(changes[0], "kind"), Json::string("breaking"))
    assert_eq(compat_get(changes[0], "reason"), Json::string(reason))
  }
}

///|
test "shared contract compatibility ignores states order and classifies metric add/remove" {
  let base = catalog_base_spec()
  let reordered = catalog_spec_with_metric_field(
    "states",
    Json::array([Json::string("SHIPPED"), Json::string("CONFIRMED")]),
  )
  let same = contract_compat(base, reordered)
  assert_eq(compat_get(same, "compatible"), Json::boolean(true))
  assert_eq(compat_arr(compat_get(same, "changes")).length(), 0)

  let added_metric : Json = {
    "code": "shipment_count",
    "source": "shipments",
    "key": "shipmentId",
    "date": "shippedAt",
    "states": ["SHIPPED"],
    "kind": "count",
  }
  let metrics = compat_arr(compat_get(base, "metrics"))
  let added_spec = compat_obj(base).copy()
  added_spec["metrics"] = Json::array([metrics[0], added_metric])
  let added = contract_compat(base, Json::object(added_spec))
  assert_eq(compat_get(added, "compatible"), Json::boolean(false))
  let changes = compat_arr(compat_get(added, "changes"))
  assert_eq(changes.length(), 1)
  assert_eq(compat_get(changes[0], "reason"), Json::string("METRIC_ADDED"))

  let removed = contract_compat(Json::object(added_spec), base)
  assert_eq(compat_get(removed, "compatible"), Json::boolean(false))
  let removed_changes = compat_arr(compat_get(removed, "changes"))
  assert_eq(removed_changes.length(), 1)
  assert_eq(
    compat_get(removed_changes[0], "reason"),
    Json::string("METRIC_REMOVED"),
  )
  assert_eq(
    contract_compat(@json.null, base),
    {
      "initial": true,
      "compatible": true,
      "breakingCount": 0,
      "changes": Json::array([]),
    },
  )
}

///|
test "shared definition spec validation matches backend error codes" {
  assert_true(validate_definition_spec(catalog_base_spec()) is None)

  let write_spec = compat_obj(catalog_base_spec()).copy()
  write_spec["risk"] = Json::string("R2")
  assert_eq(
    validate_definition_spec(Json::object(write_spec)),
    Some("READ_ONLY_DEFINITION"),
  )

  let missing_metrics = compat_obj(catalog_base_spec()).copy()
  missing_metrics["metrics"] = Json::array([])
  assert_eq(
    validate_definition_spec(Json::object(missing_metrics)),
    Some("METRICS_REQUIRED"),
  )

  let bad_source = catalog_spec_with_metric_field("source", Json::string("crm"))
  assert_eq(validate_definition_spec(bad_source), Some("SOURCE_NOT_ALLOWED"))

  let bad_method = catalog_spec_with_metric_field("kind", Json::string("average"))
  assert_eq(validate_definition_spec(bad_method), Some("UNSUPPORTED_METHOD"))

  let bad_key = catalog_spec_with_metric_field("key", Json::string("bad id"))
  assert_eq(validate_definition_spec(bad_key), Some("INVALID_ID"))

  let duplicate_metrics = compat_obj(catalog_base_spec()).copy()
  let metric = catalog_base_metric()
  duplicate_metrics["metrics"] = Json::array([metric, metric])
  assert_eq(
    validate_definition_spec(Json::object(duplicate_metrics)),
    Some("INVALID_METRIC"),
  )
}

///|
test "shared contract compatibility allows planner metadata and validates it" {
  let base = catalog_base_spec()
  let metric = compat_obj(catalog_base_metric()).copy()
  metric["label"] = Json::string("订单数")
  metric["keywords"] = Json::array([Json::string("订单"), Json::string("下单")])
  let spec_obj = compat_obj(base).copy()
  spec_obj["keywords"] = Json::array([Json::string("客户"), Json::string("销售")])
  spec_obj["metrics"] = Json::array([Json::object(metric)])
  let promoted = Json::object(spec_obj)
  assert_true(validate_definition_spec(promoted) is None)

  let compat = contract_compat(base, promoted)
  assert_eq(compat_get(compat, "compatible"), Json::boolean(true))
  assert_eq(catalog_int_value(compat_get(compat, "breakingCount")), 0)
  let changes = compat_arr(compat_get(compat, "changes"))
  assert_eq(changes.length(), 3)
  let expected : Array[(String, String)] = [
    ("keywords", "PLANNING_METADATA_CHANGED"),
    ("metrics[order_count].label", "DISPLAY_FIELD_CHANGED"),
    ("metrics[order_count].keywords", "PLANNING_METADATA_CHANGED"),
  ]
  for i, (path, reason) in expected {
    assert_eq(compat_get(changes[i], "kind"), Json::string("compatible"))
    assert_eq(compat_get(changes[i], "path"), Json::string(path))
    assert_eq(compat_get(changes[i], "reason"), Json::string(reason))
  }

  let spec_keywords = Json::array([Json::string("客户"), Json::string("销售")])
  let spec_obj_invalid = compat_obj(base).copy()
  spec_obj_invalid["keywords"] = spec_keywords
  assert_true(validate_definition_spec(Json::object(spec_obj_invalid)) is None)
  spec_obj_invalid["keywords"] = Json::array([Json::string(" 客户")])
  assert_eq(
    validate_definition_spec(Json::object(spec_obj_invalid)),
    Some("INVALID_KEYWORDS"),
  )
  spec_obj_invalid["keywords"] = Json::string("客户")
  assert_eq(
    validate_definition_spec(Json::object(spec_obj_invalid)),
    Some("INVALID_KEYWORDS"),
  )

  let many : Array[Json] = []
  for i in 0..<17 {
    many.push(Json::string("k" + i.to_string()))
  }
  let metric_keywords = [
    (Json::array([]), Some("INVALID_KEYWORDS")),
    (Json::string("订单"), Some("INVALID_KEYWORDS")),
    (Json::array([Json::string("")]), Some("INVALID_KEYWORDS")),
    (Json::array([Json::string(" 订单")]), Some("INVALID_KEYWORDS")),
    (Json::array([Json::string("订单\n明细")]), Some("INVALID_KEYWORDS")),
    (
      Json::array([Json::string("订单"), Json::string("订单")]),
      Some("INVALID_KEYWORDS"),
    ),
    (
      Json::array([Json::string("012345678901234567890123456789012")]),
      Some("INVALID_KEYWORDS"),
    ),
    (Json::array(many), Some("INVALID_KEYWORDS")),
    (Json::array([Json::string("入库")]), None),
  ]
  for (value, code) in metric_keywords {
    let next = catalog_spec_with_metric_field("keywords", value)
    assert_eq(validate_definition_spec(next), code)
  }

  let labels = [
    (Json::string(""), Some("INVALID_LABEL")),
    (Json::string(" 入库单数"), Some("INVALID_LABEL")),
    (Json::string("入库\n单数"), Some("INVALID_LABEL")),
    (Json::string("字".repeat(65)), Some("INVALID_LABEL")),
    (Json::number(1.0), Some("INVALID_LABEL")),
    (Json::string("入库单数"), None),
  ]
  for (value, code) in labels {
    let next = catalog_spec_with_metric_field("label", value)
    assert_eq(validate_definition_spec(next), code)
  }
}