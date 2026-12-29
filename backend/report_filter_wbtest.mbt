///|
/// Regression tests for the prepared report filter/comparison hot path:
/// code-point text order without per-comparison allocations, allocation-free
/// date-like detection, and prepared filter operands matching row values.
test "prepared report filters and text comparison preserve ordering" {
  // Code-point lexicographic order must not use shortlex and must decode
  // surrogate pairs without allocating arrays per comparison.
  assert_eq(report_compare_text("b", "aa"), 1)
  assert_eq(report_compare_text("aa", "b"), -1)
  assert_eq(report_compare_text("同一", "同一"), 0)
  assert_eq(report_compare_text("😀", "！"), 1)
  assert_eq(report_compare_text("\u{10000}", "\u{E000}"), 1)
  assert_eq(report_compare_text("", "a"), -1)
  assert_eq(report_compare_text("a", ""), 1)
  assert_eq(report_compare_text("abc", "abd"), -1)
  // Date-like detection reads indices directly and trims the view first.
  assert_true(report_is_date_like(@json.to_json("2026-11-01")))
  assert_true(report_is_date_like(@json.to_json(" 2026-11-01 ")))
  assert_false(report_is_date_like(@json.to_json("2026_11_01")))
  assert_false(report_is_date_like(@json.to_json("2026/11/01")))
  assert_false(report_is_date_like(@json.to_json("2026-")))
  assert_false(report_is_date_like(@json.to_json(2026)))
  // Prepared BETWEEN date upper bound is exclusive; non-date upper inclusive.
  let datePlan = report_prepare_filter(
    {
      "field": "orderedAt",
      "operator": "BETWEEN",
      "value": ["2026-11-01", "2026-12-01"],
    },
    "orderedAt",
  )
  assert_true(
    report_prepared_filter_matches(
      { "orderedAt": "2026-11-30T23:59:59+08:00" },
      datePlan,
    ),
  )
  assert_false(
    report_prepared_filter_matches(
      { "orderedAt": "2026-12-01T00:00:00+08:00" },
      datePlan,
    ),
  )
  assert_false(
    report_prepared_filter_matches(
      { "orderedAt": "2026-10-31T23:59:59+08:00" },
      datePlan,
    ),
  )
  let numberPlan = report_prepare_filter(
    {
      "field": "amount",
      "operator": "BETWEEN",
      "value": ["100", "1000"],
    },
    "amount",
  )
  assert_true(
    report_prepared_filter_matches({ "amount": "1000.00" }, numberPlan),
  )
  assert_false(
    report_prepared_filter_matches({ "amount": "1000.01" }, numberPlan),
  )
  // IN, CONTAINS and invalid shapes keep failing closed.
  let inPlan = report_prepare_filter(
    {
      "field": "state",
      "operator": "IN",
      "value": ["CONFIRMED", "SHIPPED"],
    },
    "state",
  )
  assert_true(report_prepared_filter_matches({ "state": "SHIPPED" }, inPlan))
  assert_false(
    report_prepared_filter_matches({ "state": "CANCELLED" }, inPlan),
  )
  let containsPlan = report_prepare_filter(
    {
      "field": "customer",
      "operator": "CONTAINS",
      "value": "中兴",
    },
    "customer",
  )
  assert_true(
    report_prepared_filter_matches({ "customer": "中兴公司" }, containsPlan),
  )
  assert_false(
    report_prepared_filter_matches({ "customer": "东方公司" }, containsPlan),
  )
  let invalidPlan = report_prepare_filter(
    {
      "field": "state",
      "operator": "BETWEEN",
      "value": "SHIPPED",
    },
    "state",
  )
  assert_false(
    report_prepared_filter_matches({ "state": "SHIPPED" }, invalidPlan),
  )
  // Prepared comparison operands parse dates, numbers and text once.
  assert_eq(
    report_compare_values_prepared(
      @json.to_json("客户-0042"),
      report_prepare_compare_value(@json.to_json("客户-0042")),
    ),
    0,
  )
  assert_eq(
    report_compare_values_prepared(
      @json.to_json(1000),
      report_prepare_compare_value(@json.to_json("1000.00")),
    ),
    0,
  )
  assert_eq(
    report_compare_values_prepared(
      @json.to_json("2026-11-01T00:00:00+08:00"),
      report_prepare_compare_value(@json.to_json("2026-10-31T16:00:00Z")),
    ),
    0,
  )
}

///|
fn report_filter_test_timestamp(text : String, expected : Int64) -> Unit raise {
  match report_parse_timestamp_millis(text) {
    Some(value) => assert_eq(value, expected)
    None => fail("expected timestamp for " + text)
  }
}

///|
fn report_filter_test_number(text : String, expected : Double) -> Unit raise {
  match report_try_parse_number(text) {
    Some(value) => assert_eq(value, expected)
    None => fail("expected number for " + text)
  }
}

///|
test "report date and number parsers keep semantics with view indexing" {
  // Date-only defaults to day 1 and the +08:00 business timezone, matching
  // the same instant expressed with Z or an explicit offset.
  let nov1 = 1793462400000L
  report_filter_test_timestamp("2026-11-01", nov1)
  report_filter_test_timestamp(" 2026-11-01 ", nov1)
  report_filter_test_timestamp("2026-11", nov1)
  report_filter_test_timestamp("2026-10-31T16:00:00Z", nov1)
  report_filter_test_timestamp("2026-11-01T00:00:00+08:00", nov1)
  report_filter_test_timestamp("2026-11-01 00:00:00", nov1)
  report_filter_test_timestamp("2026-11-01T12:30:15.25+08:00", 1793507415250L)
  report_filter_test_timestamp("2026-11-01T00:00:00-05:30", 1793511000000L)
  assert_true(report_parse_timestamp_millis("2026-11-01T24:00:00") is None)
  assert_true(report_parse_timestamp_millis("2026-11-01T12:00:00+15:00") is None)
  assert_true(report_parse_timestamp_millis("2026-11-01T12:00:00.") is None)
  assert_true(report_parse_timestamp_millis("2026-11-01T12:00:00x") is None)
  assert_true(report_parse_timestamp_millis("2026-13-01") is None)
  assert_true(report_parse_timestamp_millis("2026-02-30") is None)
  assert_true(report_parse_timestamp_millis("2026_11_01") is None)
  assert_true(report_parse_timestamp_millis("") is None)
  // Numeric parsing keeps sign, decimal, exponent and strict rejection.
  report_filter_test_number(" 42 ", 42.0)
  report_filter_test_number("+3.5", 3.5)
  report_filter_test_number("-1.25e2", -125.0)
  report_filter_test_number("1000.00", 1000.0)
  report_filter_test_number("0.005", 0.005)
  assert_true(report_try_parse_number("2026-11-01") is None)
  assert_true(report_try_parse_number("1.2.3") is None)
  assert_true(report_try_parse_number(".") is None)
  assert_true(report_try_parse_number("e5") is None)
  assert_true(report_try_parse_number("1e") is None)
  assert_true(report_try_parse_number("客户-1") is None)
  assert_true(report_try_parse_number("   ") is None)
  // Multi-operand filters only parse the required domain, once per row.
  let datePlan = report_prepare_filter(
    {
      "field": "orderedAt",
      "operator": "BETWEEN",
      "value": ["2026-03-01", "2026-09-01"],
    },
    "orderedAt",
  )
  assert_true(datePlan.needsDate)
  assert_false(datePlan.needsNumber)
  assert_true(
    report_prepared_filter_matches({ "orderedAt": "2026-03-01" }, datePlan),
  )
  assert_true(
    report_prepared_filter_matches(
      { "orderedAt": " 2026-08-31T23:59:59+08:00 " },
      datePlan,
    ),
  )
  assert_false(
    report_prepared_filter_matches({ "orderedAt": "2026-09-01" }, datePlan),
  )
  assert_false(
    report_prepared_filter_matches({ "orderedAt": "2026-02-28" }, datePlan),
  )
  let numberBetween = report_prepare_filter(
    { "field": "amount", "operator": "BETWEEN", "value": ["100", "200"] },
    "amount",
  )
  assert_true(numberBetween.needsNumber)
  assert_false(numberBetween.needsDate)
  assert_true(report_prepared_filter_matches({ "amount": "100" }, numberBetween))
  assert_true(
    report_prepared_filter_matches({ "amount": "200.00" }, numberBetween),
  )
  assert_true(
    report_prepared_filter_matches({ "amount": 150 }, numberBetween),
  )
  assert_false(
    report_prepared_filter_matches({ "amount": "200.5" }, numberBetween),
  )
  let numberIn = report_prepare_filter(
    { "field": "amount", "operator": "IN", "value": ["100", "200"] },
    "amount",
  )
  assert_true(numberIn.needsNumber)
  assert_true(
    report_prepared_filter_matches({ "amount": " 200.0 " }, numberIn),
  )
  assert_true(report_prepared_filter_matches({ "amount": 100 }, numberIn))
  assert_false(report_prepared_filter_matches({ "amount": "201" }, numberIn))
  assert_false(report_prepared_filter_matches({ "amount": "abc" }, numberIn))
  // Text-only filters skip date/numeric parsing and keep text semantics.
  let textIn = report_prepare_filter(
    { "field": "state", "operator": "IN", "value": ["CONFIRMED", "SHIPPED"] },
    "state",
  )
  assert_false(textIn.needsDate)
  assert_false(textIn.needsNumber)
  assert_true(report_prepared_filter_matches({ "state": "SHIPPED" }, textIn))
  assert_false(report_prepared_filter_matches({ "state": "DRAFT" }, textIn))
  let textBetween = report_prepare_filter(
    { "field": "customer", "operator": "BETWEEN", "value": ["A", "C"] },
    "customer",
  )
  assert_false(textBetween.needsDate)
  assert_false(textBetween.needsNumber)
  assert_true(
    report_prepared_filter_matches({ "customer": "B-company" }, textBetween),
  )
  assert_true(report_prepared_filter_matches({ "customer": "C" }, textBetween))
  assert_false(
    report_prepared_filter_matches({ "customer": "D-company" }, textBetween),
  )
}
///|
test "report multi-metric aggregation shares row dimensions without changing results" {
  let rows : Array[Json] = [
    {
      "orderId": "O1",
      "customerName": "C-1",
      "placedAt": "2026-11-03T10:00:00+08:00",
      "amount": 120,
      "state": "CONFIRMED",
    },
    {
      "orderId": "O2",
      "customerName": "C-1",
      "placedAt": "2026-11-04T10:00:00+08:00",
      "amount": 80,
      "state": "SHIPPED",
    },
    {
      "orderId": "O3",
      "customerName": "C-2",
      "placedAt": "2026-12-05T10:00:00+08:00",
      "amount": 50,
      "state": "CANCELLED",
    },
    {
      "orderId": "O4",
      "customerName": "C-2",
      "placedAt": "2026-12-06T10:00:00+08:00",
      "state": "CONFIRMED",
    },
  ]
  let context : Json = {
    "dimensions": [
      {
        "code": "order_month",
        "dimension": {
          "code": "order_month",
          "label": "月份",
          "sourceField": "placedAt",
          "transform": "MONTH",
          "agentId": "agent-orders",
          "entityCode": "order",
        },
      },
      {
        "code": "customer",
        "dimension": {
          "code": "customer",
          "label": "客户",
          "sourceField": "customerName",
          "agentId": "agent-orders",
          "entityCode": "order",
        },
      },
    ],
  }
  let entity : Json = { "code": "order", "interfaceId": "demo.orders" }
  let metricContext = fn(
    code : String,
    aggregation : String,
    field : String,
    rowFilter : Json,
  ) -> Json {
    let metric : Json = {
      "code": code,
      "label": code,
      "aggregation": aggregation,
      "field": field,
    }
    let metric = if rowFilter == @json.null {
      metric
    } else {
      join(metric, { "rowFilter": rowFilter })
    }
    {
      "code": code,
      "aggregation": aggregation,
      "agentId": "agent-orders",
      "interfaceId": "demo.orders",
      "entity": entity,
      "metric": metric,
    }
  }
  let activeFilter : Json = {
    "field": "state",
    "operator": "IN",
    "value": ["CONFIRMED", "SHIPPED"],
  }
  let metrics : Array[Json] = [
    metricContext("order_count", "COUNT", "orderId", activeFilter),
    metricContext("amount_sum", "SUM", "amount", @json.null),
    metricContext("amount_avg", "AVG", "amount", @json.null),
    metricContext("customer_distinct", "DISTINCT_COUNT", "customerName", @json.null),
    metricContext("missing_count", "COUNT", "missingField", @json.null),
  ]
  let results = report_aggregate_metrics(rows, metrics, context)
  assert_eq(results.length(), 5)
  // Every metric's grouped values, dimensions and KPI scalar must be identical
  // to aggregating that metric alone, even though shared dimensions are built
  // only once per row.
  for i in 0..<metrics.length() {
    let single = report_aggregate_metrics(rows, [metrics[i]], context)
    assert_eq(results[i].aggregation.stringify(), single[0].aggregation.stringify())
    assert_eq(results[i].value, single[0].value)
  }
  assert_eq(results[0].value, 3.0)
  assert_eq(results[1].value, 250.0)
  assert_eq(results[2].value, 250.0 / 3.0)
  assert_eq(results[3].value, 2.0)
  assert_eq(results[4].value, 0.0)
  let novKey = "[\"2026-11\",\"C-1\"]"
  let decKey = "[\"2026-12\",\"C-2\"]"
  let countValues = obj(get(results[0].aggregation, "values"))
  assert_eq(report_json_double(countValues[novKey]), 2.0)
  assert_eq(report_json_double(countValues[decKey]), 1.0)
  let sumValues = obj(get(results[1].aggregation, "values"))
  assert_eq(report_json_double(sumValues[novKey]), 200.0)
  assert_eq(report_json_double(sumValues[decKey]), 50.0)
  // A row whose metric field is missing still registers its dimension group
  // with 0, matching the previous grouped-aggregation contract.
  let missingValues = obj(get(results[4].aggregation, "values"))
  assert_eq(missingValues.length(), 2)
  assert_eq(report_json_double(missingValues[novKey]), 0.0)
  assert_eq(report_json_double(missingValues[decKey]), 0.0)
}
///|
test "report prepared metric metadata, detail projection and schema match semantics" {
  // 1. Sensitive-field detection: the ASCII fast path must agree with the
  // Unicode-lowercase reference for ASCII, mixed case and non-ASCII names.
  let names = [
    "password", "PASSWORD", "PaSsWoRd", "userPassword", "passwd",
    "secretToken", "SECRET", "token", "credential", "apiKey", "APIKEY",
    "api_key", "API-KEY", "private_key", "connection_string", "amount",
    "customerName", "orderedAt", "", "pässword", "PASSWORD密钥", "İtoken",
  ]
  for name in names {
    let lower = name.to_lower()
    let expected = report_sensitive_keywords.iter().any(item => lower.contains(item))
    assert_eq(report_sensitive_field(name), expected)
  }
  // 2. Prepared metric accumulation keeps the original field/expression
  // presence and sensitive-field value semantics for every aggregation.
  let rows : Array[Json] = [
    {
      "amount": 10,
      "netRevenue": 100,
      "cost": 30,
      "secretToken": "x",
      "customer": "A",
    },
    {
      "amount": 20,
      "netRevenue": 80,
      "cost": "20",
      "secretToken": "y",
      "customer": "B",
    },
    {
      "amount": "30",
      "netRevenue": "50",
      "cost": 50,
      "customer": "A",
    },
    {
      "amount": @json.null,
      "netRevenue": 10,
      "cost": 5,
      "secretToken": "z",
      "customer": "C",
    },
  ]
  let mk = fn(code : String, aggregation : String, metric : Json) -> Json {
    {
      "code": code,
      "aggregation": aggregation,
      "agentId": "agent-orders",
      "interfaceId": "demo.orders",
      "entity": { "code": "order" },
      "metric": metric,
    }
  }
  let metrics : Array[Json] = [
    mk("sum_amount", "SUM", { "aggregation": "SUM", "field": "amount" }),
    mk("count_amount", "COUNT", { "aggregation": "COUNT", "field": "amount" }),
    mk("avg_amount", "AVG", { "aggregation": "AVG", "field": "amount" }),
    mk("max_amount", "MAX", { "aggregation": "MAX", "field": "amount" }),
    mk("min_amount", "MIN", { "aggregation": "MIN", "field": "amount" }),
    mk("distinct_customer", "DISTINCT_COUNT", {
      "aggregation": "DISTINCT_COUNT",
      "field": "customer",
    }),
    mk("profit", "SUM", {
      "aggregation": "SUM",
      "expression": { "op": "SUBTRACT", "left": "netRevenue", "right": "cost" },
    }),
    mk("add_profit", "SUM", {
      "aggregation": "SUM",
      "expression": { "op": "ADD", "left": "netRevenue", "right": "cost" },
    }),
    mk("blocked_expr", "SUM", {
      "aggregation": "SUM",
      "expression": { "op": "SUBTRACT", "left": "netRevenue", "right": "secretToken" },
    }),
    mk("sensitive_field", "SUM", { "aggregation": "SUM", "field": "secretToken" }),
    mk("count_empty", "COUNT", { "aggregation": "COUNT", "field": "" }),
  ]
  let results = report_aggregate_metrics(rows, metrics, Json::empty_object())
  let values = results.map(item => item.value)
  assert_eq(values[0], 60.0)
  assert_eq(values[1], 3.0)
  assert_eq(values[2], 20.0)
  assert_eq(values[3], 30.0)
  assert_eq(values[4], 10.0)
  assert_eq(values[5], 3.0)
  assert_eq(values[6], 135.0)
  assert_eq(values[7], 345.0)
  assert_eq(values[8], 0.0)
  assert_eq(values[9], 0.0)
  assert_eq(values[10], 4.0)
  for index in 0..<metrics.length() {
    let grouped = obj(get(results[index].aggregation, "values"))
    assert_eq(report_json_double(grouped["[]"]), values[index])
  }
  // 3. Detail projection resolves columns once and keeps dimension/field
  // filtering, missing-field omission and secret-dimension redaction intact.
  let capability : Json = {
    "fields": ["customerName", "amount", "orderedAt", "secretToken", "note"],
  }
  let primaryMetric : Json = {
    "agentId": "agent-orders",
    "interfaceId": "demo.orders",
    "entity": { "code": "order", "label": "订单" },
    "metric": { "aggregation": "SUM", "field": "amount" },
    "aggregation": "SUM",
    "reportCapability": capability,
    "sourceAllowedFields": Json::array([
      "customerName", "amount", "orderedAt", "secretToken", "note",
    ]),
  }
  let detailRows : Array[Json] = [
    {
      "orderedAt": "2026-11-15",
      "customerName": "甲",
      "amount": 10,
      "secretToken": "s1",
    },
    {
      "orderedAt": "2026-12-01",
      "customerName": "乙",
      "amount": 20,
    },
    {
      "orderedAt": "2026-01-05",
      "customerName": "丙",
    },
  ]
  let detailContext : Json = {
    "dimensions": [
      {
        "code": "month",
        "dimension": {
          "field": "orderedAt",
          "transform": "MONTH",
          "agentId": "agent-orders",
          "entityCode": "order",
        },
      },
      {
        "code": "secretDim",
        "dimension": {
          "field": "secretToken",
          "agentId": "agent-orders",
          "entityCode": "order",
        },
      },
    ],
    "metrics": [primaryMetric],
    "allowedFields": Json::array([
      "customerName", "amount", "orderedAt", "secretToken", "note",
    ]),
  }
  let spec : Json = {
    "visualizations": [
      { "type": "TABLE", "columns": ["month", "secretDim", "customerName", "amount"] },
    ],
    "dimensions": [],
  }
  let projected = report_project_detail_rows(
    detailRows,
    spec,
    detailContext,
    primaryMetric,
    ["customerName", "amount", "orderedAt", "secretToken", "note"],
  )
  assert_eq(projected.length(), 3)
  assert_eq(str(get(projected[0], "month")), "2026-11")
  assert_eq(str(get(projected[0], "secretDim")), "")
  assert_eq(str(get(projected[0], "customerName")), "甲")
  assert_eq(get(projected[0], "amount"), @json.to_json(10))
  assert_eq(get(projected[0], "secretToken"), @json.null)
  assert_eq(str(get(projected[2], "month")), "2026-01")
  assert_eq(str(get(projected[2], "secretDim")), "")
  assert_eq(get(projected[2], "amount"), @json.null)
  let schema = report_dataset_schema(projected, detailContext)
  let schemaKeys = arr(schema).map(item => s(item, "key"))
  assert_eq(schemaKeys, [
    "month", "secretDim", "customerName", "amount", "orderedAt",
  ])
  assert_eq(str(get(projected[0], "orderedAt")), "2026-11-15")
  // 4. Schema deduplication preserves first-seen key order across rows.
  let varied : Array[Json] = [
    { "b": 1, "a": 2 },
    { "c": 3, "a": 4 },
  ]
  let variedKeys = arr(report_dataset_schema(varied, @json.null)).map(item =>
    s(item, "key")
  )
  assert_eq(variedKeys, ["b", "a", "c"])
}

///|
test "report per-kind accumulators keep grouped and KPI aggregates" {
  let rows : Array[Json] = [
    { "month": "2026-11", "amount": 10, "quantity": 2, "score": -5 },
    { "month": "2026-11", "quantity": 4, "score": -2 },
    { "month": "2026-12", "amount": 20, "quantity": 6, "score": -9 },
    { "month": "2026-12", "amount": 30, "quantity": 8, "score": -1 },
  ]
  let mk = fn(code : String, aggregation : String, metric : Json) -> Json {
    {
      "code": code,
      "aggregation": aggregation,
      "agentId": "agent-orders",
      "interfaceId": "demo.orders",
      "entity": { "code": "order" },
      "metric": metric,
    }
  }
  let metrics : Array[Json] = [
    mk("sum_amount", "SUM", { "aggregation": "SUM", "field": "amount" }),
    mk("avg_amount", "AVG", { "aggregation": "AVG", "field": "amount" }),
    mk("max_score", "MAX", { "aggregation": "MAX", "field": "score" }),
    mk("min_score", "MIN", { "aggregation": "MIN", "field": "score" }),
    mk("count_amount", "COUNT", { "aggregation": "COUNT", "field": "amount" }),
    mk("distinct_quantity", "DISTINCT_COUNT", {
      "aggregation": "DISTINCT_COUNT",
      "field": "quantity",
    }),
    mk("unknown", "UNKNOWN", { "aggregation": "UNKNOWN", "field": "amount" }),
  ]
  let context : Json = {
    "dimensions": [
      {
        "code": "month",
        "dimension": {
          "field": "month",
          "agentId": "agent-orders",
          "entityCode": "order",
        },
      },
    ],
  }
  let results = report_aggregate_metrics(rows, metrics, context)
  assert_eq(results.length(), metrics.length())
  let nov = report_group_key({ "month": @json.to_json("2026-11") })
  let dec = report_group_key({ "month": @json.to_json("2026-12") })
  let at = fn(index : Int32, key : String) -> Double {
    report_json_double(obj(get(results[index].aggregation, "values"))[key])
  }
  // SUM and AVG only read sums/counts, MAX/MIN only their extreme map.
  assert_eq(at(0, nov), 10.0)
  assert_eq(at(0, dec), 50.0)
  assert_eq(results[0].value, 60.0)
  assert_eq(at(1, nov), 10.0)
  assert_eq(at(1, dec), 25.0)
  assert_eq(results[1].value, 20.0)
  // All-negative extremes verify the first-value initialization branch.
  assert_eq(at(2, nov), -2.0)
  assert_eq(at(2, dec), -1.0)
  assert_eq(results[2].value, -1.0)
  assert_eq(at(3, nov), -5.0)
  assert_eq(at(3, dec), -9.0)
  assert_eq(results[3].value, -9.0)
  assert_eq(at(4, nov), 1.0)
  assert_eq(at(4, dec), 2.0)
  assert_eq(results[4].value, 3.0)
  assert_eq(at(5, nov), 2.0)
  assert_eq(at(5, dec), 2.0)
  assert_eq(results[5].value, 4.0)
  // Unknown aggregations keep dimension groups with zero values.
  assert_eq(at(6, nov), 0.0)
  assert_eq(at(6, dec), 0.0)
  assert_eq(results[6].value, 0.0)
  let novDims = obj(get(results[0].aggregation, "dimensions"))[nov]
  assert_eq(str(get(novDims, "month")), "2026-11")
}
///|
test "report detail projection builds schema in same pass" {
  let capability : Json = {
    "fields": ["customerName", "amount", "orderedAt", "note"],
  }
  let primaryMetric : Json = {
    "agentId": "agent-orders",
    "interfaceId": "demo.orders",
    "entity": { "code": "order", "label": "订单" },
    "metric": { "aggregation": "SUM", "field": "amount" },
    "aggregation": "SUM",
    "reportCapability": capability,
    "sourceAllowedFields": Json::array([
      "customerName", "amount", "orderedAt", "note", "secretToken",
    ]),
  }
  let detailContext : Json = {
    "dimensions": [
      {
        "code": "month",
        "dimension": {
          "field": "orderedAt",
          "transform": "MONTH",
          "agentId": "agent-orders",
          "entityCode": "order",
        },
      },
      {
        "code": "secretDim",
        "dimension": {
          "field": "secretToken",
          "agentId": "agent-orders",
          "entityCode": "order",
        },
      },
    ],
    "metrics": [primaryMetric],
    "allowedFields": Json::array([
      "customerName", "amount", "orderedAt", "note", "secretToken",
    ]),
  }
  let spec : Json = {
    "visualizations": [
      { "type": "TABLE", "columns": ["month", "secretDim", "customerName", "amount"] },
    ],
    "dimensions": [],
  }
  let allowed : Array[String] = [
    "customerName", "amount", "orderedAt", "note", "secretToken",
  ]
  let rows : Array[Json] = [
    {
      "orderedAt": "2026-11-15",
      "customerName": "甲",
      "amount": 10,
      "secretToken": "s1",
    },
    { "orderedAt": "2026-12-01", "customerName": "乙", "amount": 20 },
    {
      "orderedAt": "2026-01-05",
      "customerName": "丙",
      "note": "末行备注",
    },
  ]
  let full = report_project_detail_rows_with_schema(
    rows,
    spec,
    detailContext,
    primaryMetric,
    allowed,
    10,
  )
  let projected = full.0
  let schema = full.1
  let keys = arr(schema).map(item => s(item, "key"))
  assert_eq(keys, [
    "month", "secretDim", "customerName", "amount", "orderedAt", "note",
  ])
  assert_eq(projected.length(), 3)
  assert_eq(str(get(projected[2], "note")), "末行备注")
  assert_eq(get(projected[2], "amount"), @json.null)
  // The single-pass schema matches the legacy row-scan schema exactly.
  assert_eq(schema.stringify(), report_dataset_schema(projected, detailContext).stringify())
  // The limit applies before schema collection: a key that only appears after
  // the limit must stay out of the limited schema, matching the previous
  // project-then-slice-then-scan behavior.
  let limited = report_project_detail_rows_with_schema(
    rows,
    spec,
    detailContext,
    primaryMetric,
    allowed,
    2,
  )
  assert_eq(limited.0.length(), 2)
  let limitedKeys = arr(limited.1).map(item => s(item, "key"))
  assert_eq(limitedKeys, [
    "month", "secretDim", "customerName", "amount", "orderedAt",
  ])
  let none = report_project_detail_rows_with_schema(
    rows,
    spec,
    detailContext,
    primaryMetric,
    allowed,
    0,
  )
  assert_eq(none.0.length(), 0)
  assert_eq(arr(none.1).length(), 0)
  // Existing wrapper still projects every row for callers and tests.
  let all = report_project_detail_rows(
    rows,
    spec,
    detailContext,
    primaryMetric,
    allowed,
  )
  assert_eq(all.length(), 3)
}
///|
test "report shared metric row filters are evaluated once per row without changing results" {
  let rows : Array[Json] = [
    {
      "orderId": "O1",
      "customerName": "C-1",
      "placedAt": "2026-11-03T10:00:00+08:00",
      "amount": 120,
      "state": "CONFIRMED",
    },
    {
      "orderId": "O2",
      "customerName": "C-1",
      "placedAt": "2026-11-04T10:00:00+08:00",
      "amount": 80,
      "state": "SHIPPED",
    },
    {
      "orderId": "O3",
      "customerName": "C-2",
      "placedAt": "2026-12-05T10:00:00+08:00",
      "amount": 50,
      "state": "CANCELLED",
    },
    {
      "orderId": "O4",
      "customerName": "C-2",
      "placedAt": "2026-12-06T10:00:00+08:00",
      "amount": 30,
      "state": "CONFIRMED",
    },
    {
      "orderId": "O5",
      "customerName": "C-1",
      "placedAt": "2026-10-15T10:00:00+08:00",
      "amount": 10,
      "state": "CONFIRMED",
    },
    {
      "orderId": "O6",
      "customerName": "C-3",
      "placedAt": "2026-10-16T10:00:00+08:00",
      "amount": 5,
      "state": "DRAFT",
    },
  ]
  let context : Json = {
    "dimensions": [
      {
        "code": "customer",
        "dimension": {
          "code": "customer",
          "label": "客户",
          "sourceField": "customerName",
          "agentId": "agent-orders",
          "entityCode": "order",
        },
      },
    ],
  }
  let entity : Json = { "code": "order", "interfaceId": "demo.orders" }
  let metricContext = fn(
    code : String,
    aggregation : String,
    field : String,
    rowFilter : Json,
  ) -> Json {
    let metric : Json = {
      "code": code,
      "label": code,
      "aggregation": aggregation,
      "field": field,
    }
    let metric = if rowFilter == @json.null {
      metric
    } else {
      join(metric, { "rowFilter": rowFilter })
    }
    {
      "code": code,
      "aggregation": aggregation,
      "agentId": "agent-orders",
      "interfaceId": "demo.orders",
      "entity": entity,
      "metric": metric,
    }
  }
  // Two metrics use identical filter shapes (separate JSON values), one uses a
  // different active filter, and one has no filter at all.
  let stateFilter : Json = {
    "field": "state",
    "operator": "IN",
    "value": ["CONFIRMED", "SHIPPED"],
  }
  let dateFilter : Json = {
    "field": "placedAt",
    "operator": "BETWEEN",
    "value": ["2026-11-01", "2026-12-01"],
  }
  let metrics : Array[Json] = [
    metricContext("order_count", "COUNT", "orderId", stateFilter),
    metricContext("amount_sum", "SUM", "amount", stateFilter),
    metricContext("amount_avg", "AVG", "amount", dateFilter),
    metricContext("amount_max", "MAX", "amount", @json.null),
  ]
  let results = report_aggregate_metrics(rows, metrics, context)
  assert_eq(results.length(), 4)
  // Shared/deduplicated filters must match aggregating each metric alone.
  for i in 0..<metrics.length() {
    let single = report_aggregate_metrics(rows, [metrics[i]], context)
    assert_eq(results[i].aggregation.stringify(), single[0].aggregation.stringify())
    assert_eq(results[i].value, single[0].value)
  }
  assert_eq(results[0].value, 4.0)
  assert_eq(results[1].value, 240.0)
  assert_eq(results[2].value, 100.0)
  assert_eq(results[3].value, 120.0)
  let countValues = obj(get(results[0].aggregation, "values"))
  assert_eq(countValues.length(), 2)
  assert_eq(report_json_double(countValues["[\"C-1\"]"]), 3.0)
  assert_eq(report_json_double(countValues["[\"C-2\"]"]), 1.0)
  let maxValues = obj(get(results[3].aggregation, "values"))
  assert_eq(maxValues.length(), 3)
  assert_eq(report_json_double(maxValues["[\"C-3\"]"]), 5.0)
  // A row rejected by every active filter must not register a dimension group
  // when no unfiltered metric touches it.
  let filteredOnly : Array[Json] = [
    metricContext("order_count", "COUNT", "orderId", stateFilter),
    metricContext("amount_avg", "AVG", "amount", dateFilter),
  ]
  let filteredResults = report_aggregate_metrics(rows, filteredOnly, context)
  assert_eq(filteredResults[0].value, 4.0)
  assert_eq(filteredResults[1].value, 100.0)
  let filteredCounts = obj(get(filteredResults[0].aggregation, "values"))
  assert_eq(filteredCounts.length(), 2)
  assert_true(filteredCounts.get("[\"C-3\"]") is None)
  let filteredAvg = obj(get(filteredResults[1].aggregation, "values"))
  assert_eq(filteredAvg.length(), 1)
  assert_eq(report_json_double(filteredAvg["[\"C-1\"]"]), 100.0)
  assert_true(filteredAvg.get("[\"C-2\"]") is None)
}
///|
test "report dimension group keys match JSON encoding and cache semantics" {
  // The direct JSON string token must stay byte-for-byte identical to the
  // canonical encoder for special, control and non-ASCII code units.
  let samples : Array[String] = [
    "",
    "plain",
    "a\"b",
    "a\\b",
    "a/b",
    "\n\r\t\u{08}\u{0c}",
    "\u{0000}",
    "\u{001f}",
    "\u{007f}",
    "中文",
    "😀",
    "\u{2028}",
    "a'b",
  ]
  for sample in samples {
    let builder = StringBuilder()
    report_append_json_string(builder, sample)
    assert_eq(builder.to_string(), @json.to_json(sample).stringify())
  }
  let rows : Array[Json] = [
    { "code": "A\"1", "when": "2026-11-03T10:00:00+08:00", "amount": 10 },
    { "code": "A\\1", "when": "2026-11-04T10:00:00+08:00", "amount": 20 },
    { "code": "A\"1", "when": "2026-12-03T10:00:00+08:00", "amount": 5 },
    { "code": "中😀\n", "when": "2026-12-04T10:00:00+08:00", "amount": 7 },
  ]
  let context : Json = {
    "dimensions": [
      {
        "code": "order_month",
        "dimension": {
          "code": "order_month",
          "label": "月份",
          "sourceField": "when",
          "transform": "MONTH",
          "agentId": "agent-orders",
          "entityCode": "order",
        },
      },
      {
        "code": "customer",
        "dimension": {
          "code": "customer",
          "label": "客户",
          "sourceField": "code",
          "agentId": "agent-orders",
          "entityCode": "order",
        },
      },
    ],
  }
  let entity : Json = { "code": "order", "interfaceId": "demo.orders" }
  let metric : Json = {
    "code": "amount_sum",
    "label": "amount_sum",
    "aggregation": "SUM",
    "field": "amount",
  }
  let metricCtx : Json = {
    "code": "amount_sum",
    "aggregation": "SUM",
    "agentId": "agent-orders",
    "interfaceId": "demo.orders",
    "entity": entity,
    "metric": metric,
  }
  let results = report_aggregate_metrics(rows, [metricCtx], context)
  let values = obj(get(results[0].aggregation, "values"))
  let dims = obj(get(results[0].aggregation, "dimensions"))
  let keyA = Json::array([
    @json.to_json("2026-11"),
    @json.to_json("A\"1"),
  ]).stringify()
  let keyB = Json::array([
    @json.to_json("2026-12"),
    @json.to_json("中😀\n"),
  ]).stringify()
  let keyC = Json::array([
    @json.to_json("2026-11"),
    @json.to_json("A\\1"),
  ]).stringify()
  let keyD = Json::array([
    @json.to_json("2026-12"),
    @json.to_json("A\"1"),
  ]).stringify()
  assert_eq(values.length(), 4)
  assert_eq(report_json_double(values[keyA]), 10.0)
  assert_eq(report_json_double(values[keyB]), 7.0)
  assert_eq(report_json_double(values[keyC]), 20.0)
  assert_eq(report_json_double(values[keyD]), 5.0)
  assert_eq(s(dims[keyA], "customer"), "A\"1")
  assert_eq(s(dims[keyB], "customer"), "中😀\n")
  // Duplicate dimension codes keep the last value at the first position,
  // matching the previous Json object overwrite contract.
  let duplicateContext : Json = {
    "dimensions": [
      {
        "code": "customer",
        "dimension": {
          "code": "customer",
          "sourceField": "first",
          "agentId": "agent-orders",
          "entityCode": "order",
        },
      },
      {
        "code": "customer",
        "dimension": {
          "code": "customer",
          "sourceField": "code",
          "agentId": "agent-orders",
          "entityCode": "order",
        },
      },
    ],
  }
  let prepared = report_prepare_dimensions(duplicateContext, metricCtx)
  assert_eq(prepared.length(), 1)
  assert_eq(prepared[0].code, "customer")
  assert_eq(prepared[0].field, "code")
}
