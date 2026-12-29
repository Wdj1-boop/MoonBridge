///|
fn report_test_valid_spec() -> Json {
  {
    "schemaVersion": "moonbridge.report/v1",
    "name": "我的月度开单分析",
    "description": "按客户查看月度订单量",
    "agentBindings": [
      { "agentId": "agent-executor", "capability": "agent.report", "version": 1 },
    ],
    "dataScope": { "type": "CURRENT_USER" },
    "filters": [
      {
        "field": "orderedAt",
        "operator": "BETWEEN",
        "value": ["{{currentYearStart}}", "{{currentYearEnd}}"],
      },
    ],
    "metrics": [{ "code": "order_count", "aggregation": "COUNT" }],
    "dimensions": ["order_month", "customer"],
    "visualizations": [
      { "type": "KPI", "metrics": ["order_count"] },
      { "type": "LINE", "x": "order_month", "y": ["order_count"] },
      { "type": "BAR", "x": "customer", "y": ["order_count"], "limit": 10 },
      { "type": "TABLE", "columns": ["orderId", "customer", "orderedAt", "order_count"] },
    ],
  }
}

///|
fn report_test_capability() -> Json {
  {
    "enabled": true,
    "entities": [
      {
        "code": "order",
        "label": "订单",
        "interfaceId": "demo.sales.orders",
        "ownerField": "ownerId",
        "departmentField": "department",
        "fields": ["orderId", "customerId", "ownerId", "placedAt", "state", "amount"],
      },
    ],
    "metrics": [
      {
        "code": "order_count",
        "label": "订单量",
        "description": "有效订单数量",
        "unit": "笔",
        "timeField": "placedAt",
        "formulaVersion": "v1",
        "aggregation": "COUNT",
        "sourceAgentCapability": "order",
        "entityCode": "order",
        "permissionScope": "sales.customer_month",
        "exportable": true,
        "field": "orderId",
        "rowFilter": { "field": "state", "operator": "IN", "value": ["CONFIRMED", "SHIPPED"] },
      },
    ],
    "dimensions": [
      {
        "code": "order_month",
        "label": "月份",
        "dataType": "string",
        "sourceField": "placedAt",
        "transform": "MONTH",
        "permissionScope": "sales.customer_month",
        "defaultSort": "asc",
        "groupable": true,
        "drilldownAllowed": true,
      },
    ],
    "filters": [
      {
        "field": "orderedAt",
        "label": "业务时间",
        "dataType": "date",
        "operators": ["BETWEEN", "GTE", "LTE"],
        "permissionScope": "sales.customer_month",
        "sourceFields": { "order": "placedAt" },
      },
    ],
    "defaultDataScope": "CURRENT_USER",
    "allowedDataScopes": ["CURRENT_USER", "CURRENT_DEPARTMENT"],
    "exportAllowed": true,
    "scheduleAllowed": false,
    "sourceExecution": {
      "kind": "AGENT_INTERFACE",
      "ownerField": "ownerId",
      "departmentField": "department",
      "defaultInput": { "customerId": "C-102", "month": "2026-11" },
    },
    "ownerField": "ownerId",
    "departmentField": "department",
    "fields": ["orderId", "customerId", "ownerId", "placedAt", "state", "amount"],
    "defaultInput": {},
  }
}

///|
test "report spec whitelist accepts documented schema and variables" {
  report_validate_spec_shape(report_test_valid_spec())
}

///|
test "report spec rejects unknown fields, client permission fields and forbidden content" {
  let unknown = try {
    report_validate_spec_shape(join(report_test_valid_spec(), { "permissions": ["*"] }))
    false
  } catch {
    Reject(_, code) => code == "REPORT_SPEC_INVALID"
    _ => false
  }
  assert_true(unknown)
  let clientScope = try {
    report_validate_spec_shape(join(report_test_valid_spec(), {
      "dataScope": { "type": "CURRENT_USER", "subjectId": "other-user", "rowPolicy": "ALL" },
    }))
    false
  } catch {
    Reject(_, code) => code == "REPORT_SPEC_INVALID"
    _ => false
  }
  assert_true(clientScope)
  let sql = try {
    report_validate_spec_shape(join(report_test_valid_spec(), {
      "filters": [{ "field": "customerId", "operator": "EQ", "value": "'; DROP TABLE users; --" }],
    }))
    false
  } catch {
    Reject(_, code) => code == "REPORT_SPEC_FORBIDDEN"
    _ => false
  }
  assert_true(sql)
  let html = try {
    report_validate_spec_shape(join(report_test_valid_spec(), {
      "description": "<script>alert(1)</script>",
    }))
    false
  } catch {
    Reject(_, code) => code == "REPORT_SPEC_FORBIDDEN"
    _ => false
  }
  assert_true(html)
  let url = try {
    report_validate_spec_shape(join(report_test_valid_spec(), {
      "description": "https://evil.example.com/collect",
    }))
    false
  } catch {
    Reject(_, code) => code == "REPORT_SPEC_FORBIDDEN"
    _ => false
  }
  assert_true(url)
  let unknownVariable = try {
    report_validate_spec_shape(join(report_test_valid_spec(), {
      "filters": [{ "field": "orderedAt", "operator": "EQ", "value": "{{secretToken}}" }],
    }))
    false
  } catch {
    Reject(_, code) => code == "REPORT_SPEC_INVALID"
    _ => false
  }
  assert_true(unknownVariable)
  let unknownChart = try {
    report_validate_spec_shape(join(report_test_valid_spec(), {
      "visualizations": [{ "type": "HTML", "x": "order_month", "y": ["order_count"] }],
    }))
    false
  } catch {
    Reject(_, code) => code == "REPORT_SPEC_INVALID"
    _ => false
  }
  assert_true(unknownChart)
}

///|
test "report agent capability validates metrics, dimensions and row filters" {
  let capability = report_validate_agent_capability(report_test_capability())
  assert_true(flag(capability, "enabled"))
  assert_eq(s(capability, "defaultDataScope"), "CURRENT_USER")
  let badAggregation = try {
    ignore(report_validate_agent_capability(join(report_test_capability(), {
      "metrics": [{
        "code": "order_count",
        "label": "订单量",
        "aggregation": "ARBITRARY_FORMULA",
        "sourceAgentCapability": "order",
        "permissionScope": "sales.customer_month",
      }],
    })))
    false
  } catch {
    _ => true
  }
  assert_true(badAggregation)
  let unknownField = try {
    ignore(report_validate_agent_capability(join(report_test_capability(), {
      "metrics": [{
        "code": "order_count",
        "label": "订单量",
        "aggregation": "COUNT",
        "sourceAgentCapability": "order",
        "permissionScope": "sales.customer_month",
        "rawSql": "select * from orders",
      }],
    })))
    false
  } catch {
    _ => true
  }
  assert_true(unknownField)
}

///|
test "report intent routes to report center without hijacking normal business queries" {
  assert_eq(report_intent_kind("统计我今年每月开了多少单，按客户排名，展示趋势图和明细表"), "REPORT_GENERATE")
  assert_eq(report_intent_kind("生成上月已入账毛利报表，按客户展示"), "REPORT_GENERATE")
  assert_eq(report_intent_kind("导出我的报表"), "REPORT_EXPORT")
  assert_eq(report_intent_kind("查询 C-102 在 2026-11 的订单和利润"), "")
  let frame = decide_intent(
    heuristic_intent_frame("统计我今年每月开了多少单，按客户排名，展示趋势图和明细表", [], []),
    default_intent_policy(),
  )
  assert_eq(s(frame, "primaryIntent"), "REPORT_GENERATE")
  assert_eq(intent_route(frame), "REPORT")
  let business = decide_intent(
    heuristic_intent_frame("查询 C-102 在 2026-11 的订单和利润", [], []),
    default_intent_policy(),
  )
  assert_eq(intent_route(business), "BUSINESS")
}

///|
test "report numeric helpers format currency and parse persisted strings" {
  assert_eq(report_format_number(650.0, 2), "650.00")
  assert_eq(report_format_number(1234.5, 2), "1234.50")
  assert_eq(report_format_number(-0.004, 2), "0.00")
  assert_eq(report_parse_double("1000.00"), 1000.0)
  assert_eq(report_parse_double("450.50"), 450.5)
  assert_true(report_safe_id("order_count"))
  assert_false(report_safe_id("order count; drop"))
}

///|
test "report row filters isolate valid orders and posted gross profit" {
  let orders : Array[Json] = [
    { "orderId": "O1", "state": "CONFIRMED", "ownerId": "sales", "department": "sales-east", "placedAt": "2026-11-01T00:00:00+08:00" },
    { "orderId": "O2", "state": "SHIPPED", "ownerId": "sales", "department": "sales-east", "placedAt": "2026-11-14T18:30:00+08:00" },
    { "orderId": "O3", "state": "CANCELLED", "ownerId": "sales", "department": "sales-east", "placedAt": "2026-11-15T01:00:00+08:00" },
  ]
  let countMetric : Json = {
    "code": "order_count",
    "aggregation": "COUNT",
    "field": "orderId",
    "rowFilter": { "field": "state", "operator": "IN", "value": ["CONFIRMED", "SHIPPED"] },
  }
  let countCtx : Json = {
    "code": "order_count",
    "aggregation": "COUNT",
    "metric": countMetric,
    "entity": { "code": "order" },
    "interfaceId": "demo.sales.orders",
  }
  assert_eq(
    report_aggregate_metrics(orders, [countCtx], Json::empty_object())[0].value,
    2.0,
  )
  let postings : Array[Json] = [
    { "entryId": "F1", "state": "POSTED", "currency": "CNY", "netRevenue": "1000.00", "cost": "600.00" },
    { "entryId": "F2", "state": "POSTED", "currency": "CNY", "netRevenue": "700.00", "cost": "450.00" },
    { "entryId": "F3", "state": "DRAFT", "currency": "CNY", "netRevenue": "990.00", "cost": "120.00" },
  ]
  let profitMetric : Json = {
    "code": "posted_gross_profit",
    "aggregation": "SUM",
    "expression": { "op": "SUBTRACT", "left": "netRevenue", "right": "cost" },
    "rowFilter": { "field": "state", "operator": "IN", "value": ["POSTED"] },
  }
  let profitCtx : Json = {
    "code": "posted_gross_profit",
    "aggregation": "SUM",
    "metric": profitMetric,
    "entity": { "code": "posting" },
    "interfaceId": "demo.finance.postings",
  }
  assert_eq(
    report_aggregate_metrics(postings, [profitCtx], Json::empty_object())[0].value,
    650.0,
  )
}

///|
test "report filter operators, date ranges and month wrapping are deterministic" {
  let row : Json = {
    "state": "CONFIRMED",
    "placedAt": "2026-11-14T18:30:00+08:00",
    "amount": "1200.00",
  }
  let descriptor : Json = { "field": "state" }
  assert_true(report_filter_matches(row, { "field": "state", "operator": "IN", "value": ["CONFIRMED", "SHIPPED"] }, descriptor, {}, ""))
  assert_false(report_filter_matches(row, { "field": "state", "operator": "EQ", "value": "CANCELLED" }, descriptor, {}, ""))
  let timeFilter : Json = {
    "field": "orderedAt",
    "operator": "BETWEEN",
    "value": ["2026-01-01T00:00:00+08:00", "2027-01-01T00:00:00+08:00"],
  }
  let timeDescriptor : Json = { "field": "orderedAt", "sourceFields": { "order": "placedAt" } }
  assert_true(report_filter_matches(row, timeFilter, timeDescriptor, { "code": "order" }, "demo.sales.orders"))
  assert_true(report_filter_matches(row, { "field": "amount", "operator": "GT", "value": 1000 }, { "field": "amount" }, {}, ""))
  let december = report_month_range("2026-12")
  assert_eq(s(december, "start"), "2026-12-01T00:00:00+08:00")
  assert_eq(s(december, "end"), "2027-01-01T00:00:00+08:00")
}

///|
test "report CSV cells neutralize spreadsheet formulas and quote safely" {
  assert_eq(report_csv_cell("=SUM(A1:A2)"), "'=SUM(A1:A2)")
  assert_eq(report_csv_cell("+cmd"), "'+cmd")
  assert_eq(report_csv_cell("-1+1"), "'-1+1")
  assert_eq(report_csv_cell("@SUM"), "'@SUM")
  assert_eq(report_csv_cell("a\"b"), "\"a\"\"b\"")
  assert_eq(report_csv_cell("a,b"), "\"a,b\"")
}

///|
test "report XLSX and PDF formats emit valid binary signatures and Unicode text" {
  let rows : Array[Array[Json]] = [
    [Json::string("报表名称"), Json::string("我的订单报表")],
    [Json::string("订单量"), Json::number(3.0)],
  ]
  let crc = report_zip_crc32(@utf8.encode("123456789"))
  assert_eq(crc, 0xcbf43926U)
  let xlsx = report_xlsx(rows)
  assert_eq(xlsx[0], 0x50L.to_byte())
  assert_eq(xlsx[1], 0x4bL.to_byte())
  assert_eq(xlsx[2], 3L.to_byte())
  assert_eq(xlsx[3], 4L.to_byte())
  // Every central-directory local-header offset must point at its own PK\x03\x04
  // record, not offset 0. Off-by-zero offsets corrupt multi-entry XLSX archives.
  let zipU32 = (offset : Int) => xlsx[offset].to_int() + xlsx[offset + 1].to_int() * 256 + xlsx[offset + 2].to_int() * 65536 + xlsx[offset + 3].to_int() * 16777216
  let eocd = xlsx.length() - 22
  assert_eq(zipU32(eocd), 0x06054b50)
  let centralOffset = zipU32(eocd + 16)
  assert_eq(zipU32(centralOffset), 0x02014b50)
  assert_eq(zipU32(centralOffset + 42), 0)
  let secondCentral = centralOffset + 46 + xlsx[centralOffset + 28].to_int()
  let secondLocal = zipU32(secondCentral + 42)
  assert_true(secondLocal > 0)
  assert_eq(zipU32(secondLocal), 0x04034b50)
  assert_true(report_utf16be_hex("订单").length() > 4)
  let pdf = report_pdf(rows, "我的订单报表")
  assert_eq(@utf8.decode(pdf[:5].to_owned()), "%PDF-")
  assert_true(pdf.length() > 500)
}

///|
test "report context capability flags fail closed for export, schedule and drilldown" {
  let capability : Json = { "enabled": true, "exportAllowed": true, "scheduleAllowed": true }
  let context : Json = {
    "agents": [{ "agentId": "agent-executor", "reportCapability": capability }],
    "metrics": [{ "code": "order_count", "metric": { "exportable": true } }],
    "dimensions": [{ "code": "order_month", "dimension": { "code": "order_month", "drilldownAllowed": true } }],
  }
  assert_true(report_context_export_allowed(context))
  assert_true(report_context_schedule_allowed(context))
  assert_true(report_context_has_drilldown(context))
  assert_false(report_context_export_allowed({
    "agents": [{ "reportCapability": { "enabled": true, "exportAllowed": false } }],
    "metrics": [],
  }))
  assert_false(report_context_export_allowed({
    "agents": [{ "reportCapability": capability }],
    "metrics": [{ "code": "order_count", "metric": { "exportable": false } }],
  }))
  assert_false(report_context_schedule_allowed({
    "agents": [{ "reportCapability": { "enabled": true } }],
  }))
  assert_false(report_context_schedule_allowed({ "agents": [] }))
  assert_false(report_context_export_allowed({ "agents": [], "metrics": [] }))
  assert_false(report_context_has_drilldown({
    "dimensions": [{ "code": "order_month", "dimension": { "drilldownAllowed": false } }],
  }))
}

///|
test "report template lifecycle gates explicit grants and admin use" {
  let operator : Json = {
    "client": "console",
    "subject": "operator",
    "department": "sales-east",
    "denied": [],
    "person_scopes": ["sales.customer_month"],
    "agent_scopes": ["sales.customer_month"],
    "client_scopes": ["sales.customer_month"],
  }
  let admin : Json = {
    "client": "console",
    "subject": "admin",
    "department": "sales-east",
    "denied": [],
    "person_scopes": ["sales.customer_month"],
    "agent_scopes": ["sales.customer_month"],
    "client_scopes": ["sales.customer_month"],
  }
  let personal = fn(status : String) -> Json {
    {
      "owner_type": "PERSONAL",
      "owner_id": "sales",
      "created_by": "sales",
      "department": "sales-east",
      "status": status,
    }
  }
  assert_true(report_template_decision(personal("ACTIVE"), operator, "USE", ["USE"]))
  assert_false(report_template_decision(personal("ACTIVE"), operator, "COPY", ["COPY"]))
  assert_true(
    report_template_decision(personal("ACTIVE"), operator, "COPY", ["VIEW", "COPY"]),
  )
  assert_false(report_template_decision(personal("ACTIVE"), operator, "USE", []))
  for status in ["PENDING_REVIEW", "DISABLED", "ARCHIVED"] {
    assert_false(report_template_decision(personal(status), operator, "USE", ["USE"]))
    assert_false(report_template_decision(personal(status), operator, "COPY", ["COPY"]))
    assert_false(report_template_decision(personal(status), admin, "USE", []))
  }
  assert_true(report_template_decision(personal("DISABLED"), operator, "VIEW", ["VIEW"]))
  let system : Json = {
    "owner_type": "SYSTEM",
    "owner_id": "system",
    "created_by": "admin",
    "department": "",
    "status": "ACTIVE",
  }
  assert_false(report_template_decision(system, operator, "USE", []))
  assert_true(report_template_decision(system, admin, "USE", []))
  let systemDisabled : Json = {
    "owner_type": "SYSTEM",
    "owner_id": "system",
    "created_by": "admin",
    "department": "",
    "status": "DISABLED",
  }
  assert_false(report_template_decision(systemDisabled, admin, "USE", []))
}

///|
test "report template action lists reuse one grant snapshot across decisions" {
  let template : Json = {
    "id": "template-actions",
    "owner_type": "PERSONAL",
    "owner_id": "owner",
    "created_by": "owner",
    "department": "sales-east",
    "status": "ACTIVE",
  }
  let viewer : Json = {
    "subject": "viewer",
    "department": "sales-east",
    "person_scopes": [],
    "client_scopes": [],
    "agent_scopes": [],
    "denied": [],
  }
  assert_eq(
    report_template_actions_from_grants(template, viewer, ["VIEW", "USE"]),
    ["VIEW", "USE"],
  )
  assert_eq(
    report_template_actions_from_grants(
      join(template, { "status": "DISABLED" }),
      viewer,
      ["VIEW", "USE", "COPY"],
    ),
    ["VIEW"],
  )
}

///|
test "report template summaries reuse action snapshots without changing exposure" {
  let template : Json = {
    "id": "template-summary",
    "owner_type": "PERSONAL",
    "owner_id": "owner",
    "department": "sales-east",
    "status": "ACTIVE",
    "spec": { "metrics": [{ "code": "order_count" }] },
  }
  let useOnly = report_template_summary_actions(template, ["USE"])
  assert_eq(get(useOnly, "spec"), @json.null)
  assert_eq(arr(get(useOnly, "actions")).length(), 1)
  let withView = report_template_summary_actions(template, ["VIEW", "USE"])
  assert_eq(get(withView, "spec"), get(template, "spec"))
  assert_eq(arr(get(withView, "actions")).length(), 2)
}

///|
test "report template grant batch SQL scopes ids and reuses active role closure" {
  let sql = report_template_grants_action_map_sql()
  assert_true(sql.contains("jsonb_object_agg"))
  assert_true(sql.contains("g.template_id::text in (select jsonb_array_elements_text($1::jsonb->'templateIds'))"))
  assert_true(sql.contains("g.subject_id in (select role_id from active_roles)"))
  assert_false(sql.contains("$1::jsonb->>'templateId'"))
}

///|
test "report template grant visibility keeps the outer predicate open" {
  let sql = report_template_grant_exists_predicate()
  assert_true(sql.has_prefix("exists("))
  assert_true(sql.has_suffix("))))"))
  assert_false(sql.has_suffix(")))))"))
}

///|
test "report template grant actions are canonical and deduplicated" {
  assert_eq(
    report_template_grant_actions(["USE", "VIEW", "USE", "COPY", "VIEW"]),
    ["VIEW", "USE", "COPY"],
  )
  assert_eq(
    report_test_error_code(() => ignore(report_template_grant_actions(["UNKNOWN"]))),
    "REPORT_SPEC_INVALID",
  )
}

///|
test "report field whitelist fails closed when no fields are declared" {
  assert_true(report_field_allowed(["amount", "orderId"], "amount"))
  assert_false(report_field_allowed([], "amount"))
  assert_false(report_field_allowed(["amount"], "secretToken"))
  assert_false(report_field_allowed(["customerId"], "salary"))
}

///|
test "report error state maps forbidden codes to permission denied" {
  assert_eq(report_safe_error_state(403, "REPORT_TEMPLATE_FORBIDDEN"), "PERMISSION_DENIED")
  assert_eq(report_safe_error_state(422, "REPORT_SCHEDULE_DENIED"), "PERMISSION_DENIED")
  assert_eq(report_safe_error_state(422, "REPORT_SPEC_INVALID"), "FAILED")
  assert_eq(report_safe_error_state(422, "REPORT_INPUT_MISSING"), "NEEDS_INPUT")
}
///|
fn report_test_error_code(f : () -> Unit raise) -> String {
  try {
    f()
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
}

///|
test "report dataset ttl defaults, accepts bounds, and fails closed" {
  let key = "MB_REPORT_DATASET_TTL_SECONDS"
  let saved = @env.get_env_var(key)
  defer {
    match saved {
      Some(value) => @env.set_env_var(key, value)
      None => @env.unset_env_var(key)
    }
  }
  @env.unset_env_var(key)
  assert_eq(REPORT_DATASET_TTL_DEFAULT_SECONDS, 3600)
  assert_eq(report_dataset_ttl_seconds(), REPORT_DATASET_TTL_DEFAULT_SECONDS)
  @env.set_env_var(key, "60")
  assert_eq(report_dataset_ttl_seconds(), 60)
  @env.set_env_var(key, " 900 ")
  assert_eq(report_dataset_ttl_seconds(), 900)
  @env.set_env_var(key, "86400")
  assert_eq(report_dataset_ttl_seconds(), 86400)
  for invalid in [
    "", "   ", "abc", "59", "0", "-1", "86401", "1.5", "3600s", "999999999999",
  ] {
    @env.set_env_var(key, invalid)
    assert_eq(
      report_test_error_code(() => {
        ignore(report_dataset_ttl_seconds())
      }),
      "REPORT_DATASET_TTL_INVALID",
    )
  }
  assert_eq(
    report_test_error_code(() => {
      ignore(report_dataset_ttl_checked(59))
    }),
    "REPORT_DATASET_TTL_INVALID",
  )
  assert_eq(report_dataset_ttl_checked(60), 60)
  assert_eq(report_dataset_ttl_checked(86400), 86400)
}

///|
test "report anomaly comparisons use only the recipient's own baseline" {
  assert_true(report_anomaly_triggered("ABOVE", 6.0, 5.0, 0.0))
  assert_false(report_anomaly_triggered("BELOW", 6.0, 5.0, 0.0))
  assert_true(report_anomaly_triggered("CHANGE_PCT_ABOVE", 150.0, 10.0, 100.0))
  assert_false(report_anomaly_triggered("CHANGE_PCT_ABOVE", 150.0, 10.0, 150.0))
  assert_true(report_anomaly_triggered("CHANGE_PCT_ABOVE", -50.0, 10.0, -100.0))
  assert_true(report_anomaly_triggered("CHANGE_PCT_BELOW", 50.0, -10.0, 100.0))
  assert_false(report_anomaly_triggered("CHANGE_PCT_ABOVE", 150.0, 10.0, 0.0))
  assert_false(report_anomaly_triggered("CHANGE_PCT_BELOW", 50.0, -10.0, 0.0))
  assert_false(report_anomaly_triggered("UNKNOWN", 6.0, 5.0, 1.0))
}

///|
test "report schedule template gate stops inactive and missing templates" {
  assert_eq(report_schedule_template_skip_reason({ "status": "ACTIVE" }), "")
  assert_eq(report_schedule_template_skip_reason({ "status": "DISABLED" }), "TEMPLATE_INACTIVE")
  assert_eq(report_schedule_template_skip_reason({ "status": "ARCHIVED" }), "TEMPLATE_INACTIVE")
  assert_eq(report_schedule_template_skip_reason({ "status": "PENDING_REVIEW" }), "TEMPLATE_INACTIVE")
  assert_eq(report_schedule_template_skip_reason(@json.null), "TEMPLATE_MISSING")
  assert_eq(
    report_error_message_for("REPORT_TEMPLATE_INACTIVE"),
    "该报表模板已停用或归档，无法继续生成。",
  )
}
///|
test "report schedule snapshots template metadata and fails closed on inactive templates" {
  let template : Json = {
    "status": "ACTIVE",
    "name": "monthly-analysis-v2",
    "version": 2,
    "spec": {
      "name": "v2-spec",
      "metrics": [{ "code": "order_amount", "aggregation": "SUM" }],
    },
  }
  assert_eq(report_schedule_template_skip_reason(template), "")
  assert_eq(
    report_schedule_template_skip_reason({ "status": "DISABLED" }),
    "TEMPLATE_INACTIVE",
  )
  assert_eq(report_schedule_template_skip_reason(@json.null), "TEMPLATE_MISSING")
  // A saved snapshot keeps its own version/name even after the template moves on.
  let (version, name) = report_schedule_run_template_meta(
    1,
    "monthly-analysis-v1",
    template,
  )
  assert_eq(version, 1)
  assert_eq(name, "monthly-analysis-v1")
  // Schedules created before snapshot columns fall back to current metadata.
  let (legacyVersion, legacyName) = report_schedule_run_template_meta(
    0,
    "",
    template,
  )
  assert_eq(legacyVersion, 2)
  assert_eq(legacyName, "monthly-analysis-v2")
  // Partial legacy rows fall back only for the missing snapshot field.
  let (partialVersion, partialName) = report_schedule_run_template_meta(
    1,
    "",
    template,
  )
  assert_eq(partialVersion, 1)
  assert_eq(partialName, "monthly-analysis-v2")
  let (legacyNamedVersion, legacyNamedName) = report_schedule_run_template_meta(
    0,
    "monthly-analysis-legacy",
    template,
  )
  assert_eq(legacyNamedVersion, 2)
  assert_eq(legacyNamedName, "monthly-analysis-legacy")
  // No template binding normalizes stale legacy metadata instead of keeping it.
  let (noneVersion, noneName) = report_schedule_run_template_meta(0, "", @json.null)
  assert_eq(noneVersion, 0)
  assert_eq(noneName, "")
  let (storedVersion0, storedName0) = report_schedule_run_template_meta(
    3,
    "kept-name",
    @json.null,
  )
  assert_eq(storedVersion0, 0)
  assert_eq(storedName0, "")
  assert_eq(n(template, "version"), 2)
}

///|
test "report dataset rows and schema drop fields removed from current permissions" {
  let context : Json = {
    "allowedFields": ["orderId", "amount"],
    "metrics": [{ "code": "order_count" }],
    "dimensions": [{ "code": "order_month" }],
  }
  let rows : Array[Json] = [
    {
      "orderId": "O1",
      "amount": 10,
      "order_count": 1,
      "order_month": "2026-11",
      "removedField": "confidential",
      "ownerId": "sales",
    },
  ]
  let visible = report_dataset_rows_visible(rows, context)
  assert_eq(visible.length(), 1)
  assert_eq(s(visible[0], "orderId"), "O1")
  assert_eq(n(visible[0], "amount"), 10)
  assert_eq(s(visible[0], "order_month"), "2026-11")
  assert_true(get(visible[0], "removedField") == @json.null)
  assert_true(get(visible[0], "ownerId") == @json.null)
  assert_false(report_dataset_rows_within_context(rows, context))
  assert_true(report_dataset_rows_within_context(visible, context))
  let schema : Json = [
    { "key": "orderId", "label": "订单" },
    { "key": "removedField", "label": "已撤权字段" },
  ]
  let visibleSchema = report_dataset_schema_visible(schema, context)
  assert_eq(arr(visibleSchema).length(), 1)
  assert_eq(s(arr(visibleSchema)[0], "key"), "orderId")
  assert_false(report_dataset_schema_within_context(schema, context))
  assert_true(report_dataset_schema_within_context(visibleSchema, context))
  let meta : Json = {
    "allowedFields": ["orderId", "removedField"],
    "kpi": { "order_count": { "value": 1 } },
  }
  let visibleMeta = report_dataset_visible_unit_metadata(meta, context)
  let allowedMeta = strings(get(visibleMeta, "allowedFields"))
  assert_true(allowedMeta.contains("orderId"))
  assert_true(allowedMeta.contains("amount"))
  assert_false(allowedMeta.contains("removedField"))
  // A missing context fails closed: rows expose no keys and are rejected by
  // the download/export consistency guard.
  let empty = report_dataset_rows_visible(rows, @json.null)
  assert_eq(empty.length(), 1)
  assert_true(obj(empty[0]).is_empty())
  assert_false(report_dataset_rows_within_context(rows, @json.null))
  assert_false(report_dataset_schema_within_context(schema, @json.null))
  assert_true(report_columns_within_context(["orderId", "order_count"], context))
  assert_false(report_columns_within_context(["orderId", "removedField"], context))
  assert_false(report_columns_within_context(["orderId"], @json.null))
}
///|
test "report allowed fields drop sensitive names from capability references" {
  let allowed : Array[String] = []
  report_add_allowed_field(allowed, "orderId")
  report_add_allowed_field(allowed, "orderId")
  report_add_allowed_field(allowed, "password")
  report_add_allowed_field(allowed, "api_key")
  report_add_allowed_field(allowed, "secretToken")
  report_add_allowed_field(allowed, "bad field")
  report_add_allowed_field(allowed, "")
  assert_eq(allowed, ["orderId"])
  let context : Json = {
    "allowedFields": ["orderId", "password", "api_key", "amount"],
    "metrics": [{ "code": "order_count" }],
    "dimensions": [],
  }
  let keys = report_visible_dataset_keys(context)
  assert_true(keys.contains("orderId"))
  assert_true(keys.contains("amount"))
  assert_true(keys.contains("order_count"))
  assert_false(keys.contains("password"))
  assert_false(keys.contains("api_key"))
  let rows : Array[Json] = [
    { "orderId": "O1", "password": "leaked", "amount": 3 },
  ]
  let visible = report_dataset_rows_visible(rows, context)
  assert_eq(visible.length(), 1)
  assert_eq(s(visible[0], "orderId"), "O1")
  assert_true(get(visible[0], "password") == @json.null)
  assert_false(report_columns_within_context(["orderId", "password"], context))
  assert_true(report_columns_within_context(["orderId", "order_count"], context))
  let schema : Json = [
    { "key": "orderId", "label": "订单" },
    { "key": "password", "label": "口令" },
  ]
  let visibleSchema = report_dataset_schema_visible(schema, context)
  assert_eq(arr(visibleSchema).length(), 1)
  assert_eq(s(arr(visibleSchema)[0], "key"), "orderId")
  assert_eq(arr(report_dataset_schema_visible(schema, @json.null)).length(), 0)
}

///|
test "report template lifecycle transitions reject archived revival and review bypass" {
  assert_true(report_template_transition_allowed("ACTIVE", "disable"))
  assert_true(report_template_transition_allowed("ACTIVE", "archive"))
  assert_true(report_template_transition_allowed("ACTIVE", "submit"))
  assert_true(report_template_transition_allowed("DRAFT", "submit"))
  assert_true(report_template_transition_allowed("DRAFT", "publish"))
  assert_true(report_template_transition_allowed("DISABLED", "publish"))
  assert_true(report_template_transition_allowed("DISABLED", "enable"))
  assert_true(report_template_transition_allowed("DISABLED", "archive"))
  assert_true(report_template_transition_allowed("PENDING_REVIEW", "publish"))
  assert_false(report_template_transition_allowed("PENDING_REVIEW", "submit"))
  assert_false(report_template_transition_allowed("PENDING_REVIEW", "enable"))
  assert_false(report_template_transition_allowed("ARCHIVED", "enable"))
  assert_false(report_template_transition_allowed("ARCHIVED", "publish"))
  assert_false(report_template_transition_allowed("ARCHIVED", "archive"))
  assert_false(report_template_transition_allowed("ARCHIVED", "disable"))
  assert_false(report_template_transition_allowed("ARCHIVED", "submit"))
  assert_false(report_template_transition_allowed("ACTIVE", "enable"))
  assert_false(report_template_transition_allowed("ACTIVE", "publish"))
  assert_false(report_template_transition_allowed("DRAFT", "enable"))
  assert_false(report_template_transition_allowed("UNKNOWN", "archive"))
  assert_false(report_template_transition_allowed("ACTIVE", "unknown"))
}

///|
test "report saved report refresh keeps template metadata snapshot" {
  let template : Json = {
    "status": "ACTIVE",
    "name": "monthly-analysis-v2",
    "version": 2,
  }
  let (version, name) = report_saved_report_template_meta(
    1,
    "monthly-analysis-v1",
    template,
  )
  assert_eq(version, 1)
  assert_eq(name, "monthly-analysis-v1")
  // Rows saved before the name snapshot fall back to current metadata.
  let (legacyVersion, legacyName) = report_saved_report_template_meta(0, "", template)
  assert_eq(legacyVersion, 2)
  assert_eq(legacyName, "monthly-analysis-v2")
  // A partial legacy row only falls back for the missing field.
  let (partialVersion, partialName) = report_saved_report_template_meta(
    1,
    "",
    template,
  )
  assert_eq(partialVersion, 1)
  assert_eq(partialName, "monthly-analysis-v2")
  // An unbound saved report has no template metadata: stale legacy columns normalize.
  let (noTemplateVersion, noTemplateName) = report_saved_report_template_meta(
    3,
    "frozen",
    @json.null,
  )
  assert_eq(noTemplateVersion, 0)
  assert_eq(noTemplateName, "")
}
///|
test "report schedule recipient template gate enforces USE and ACTIVE" {
  let operator : Json = {
    "client": "console",
    "subject": "operator",
    "department": "sales-east",
    "denied": [],
    "person_scopes": ["sales.customer_month"],
    "agent_scopes": ["sales.customer_month"],
    "client_scopes": ["sales.customer_month"],
  }
  let admin : Json = {
    "client": "console",
    "subject": "admin",
    "department": "sales-east",
    "denied": [],
    "person_scopes": ["sales.customer_month"],
    "agent_scopes": ["sales.customer_month"],
    "client_scopes": ["sales.customer_month"],
  }
  let system : Json = {
    "owner_type": "SYSTEM",
    "owner_id": "system",
    "created_by": "admin",
    "department": "",
    "status": "ACTIVE",
  }
  let adminPersonal : Json = {
    "owner_type": "PERSONAL",
    "owner_id": "admin",
    "created_by": "admin",
    "department": "sales-east",
    "status": "ACTIVE",
  }
  let departmentTemplate : Json = {
    "owner_type": "DEPARTMENT",
    "owner_id": "sales-east",
    "created_by": "admin",
    "department": "sales-east",
    "status": "ACTIVE",
  }
  assert_eq(
    report_schedule_template_recipient_skip_reason_with_grants(
      system,
      operator,
      [],
    ),
    "TEMPLATE_FORBIDDEN",
  )
  assert_eq(
    report_schedule_template_recipient_skip_reason_with_grants(
      system,
      operator,
      ["USE"],
    ),
    "",
  )
  assert_eq(
    report_schedule_template_recipient_skip_reason_with_grants(system, admin, []),
    "",
  )
  assert_eq(
    report_schedule_template_recipient_skip_reason_with_grants(
      adminPersonal,
      operator,
      [],
    ),
    "TEMPLATE_FORBIDDEN",
  )
  assert_eq(
    report_schedule_template_recipient_skip_reason_with_grants(
      adminPersonal,
      admin,
      [],
    ),
    "",
  )
  assert_eq(
    report_schedule_template_recipient_skip_reason_with_grants(
      departmentTemplate,
      operator,
      [],
    ),
    "",
  )
  assert_eq(
    report_schedule_template_recipient_skip_reason_with_grants(
      {
        "owner_type": "SYSTEM",
        "owner_id": "system",
        "created_by": "admin",
        "department": "",
        "status": "DISABLED",
      },
      operator,
      ["USE"],
    ),
    "TEMPLATE_INACTIVE",
  )
  assert_eq(
    report_schedule_template_recipient_skip_reason_with_grants(
      @json.null,
      operator,
      ["USE"],
    ),
    "TEMPLATE_MISSING",
  )
  assert_eq(
    report_error_message_for("REPORT_TEMPLATE_FORBIDDEN"),
    "当前账号无权使用该报表模板，请联系部门负责人确认授权。",
  )
}
///|
test "report saved template binding inherits or rejects mismatched templates" {
  assert_eq(report_saved_template_binding("", ""), "")
  assert_eq(report_saved_template_binding("tpl-a", ""), "tpl-a")
  assert_eq(report_saved_template_binding("", "tpl-a"), "tpl-a")
  assert_eq(report_saved_template_binding("tpl-a", "tpl-a"), "tpl-a")
  assert_eq(
    report_test_error_code(() => ignore(report_saved_template_binding("tpl-b", "tpl-a"))),
    "REPORT_TEMPLATE_MISMATCH",
  )
  assert_eq(
    report_error_message_for("REPORT_TEMPLATE_MISMATCH"),
    "保存报表与所选模板不一致，请重新选择对应模板或保存后再试。",
  )
  assert_eq(report_safe_error_state(422, "REPORT_TEMPLATE_MISMATCH"), "FAILED")
}

///|
test "report saved report save snapshots template metadata from the bound template" {
  let template : Json = {
    "status": "ACTIVE",
    "name": "monthly-analysis-v3",
    "version": 3,
  }
  let (version, name) = report_saved_save_template_meta(template)
  assert_eq(version, 3)
  assert_eq(name, "monthly-analysis-v3")
  // An unbound saved report never carries a template version or name snapshot,
  // even when the client sends templateVersion in the request body.
  let (unboundVersion, unboundName) = report_saved_save_template_meta(@json.null)
  assert_eq(unboundVersion, 0)
  assert_eq(unboundName, "")
}

///|
test "report department template management stays restricted to managers after approval" {
  let creator : Json = {
    "client": "console",
    "subject": "sales",
    "department": "sales-east",
    "denied": [],
    "person_scopes": ["sales.customer_month"],
    "agent_scopes": ["sales.customer_month"],
    "client_scopes": ["sales.customer_month"],
  }
  let manager : Json = {
    "client": "console",
    "subject": "manager",
    "department": "sales-east",
    "denied": [],
    "person_scopes": ["org.manage", "sales.customer_month"],
    "agent_scopes": ["org.manage", "sales.customer_month"],
    "client_scopes": ["org.manage", "sales.customer_month"],
  }
  let admin : Json = {
    "client": "console",
    "subject": "admin",
    "department": "sales-east",
    "denied": [],
    "person_scopes": [],
    "agent_scopes": [],
    "client_scopes": [],
  }
  let departmentTemplate : Json = {
    "owner_type": "DEPARTMENT",
    "owner_id": "sales-east",
    "created_by": "sales",
    "department": "sales-east",
    "status": "ACTIVE",
  }
  // After a personal template is approved into a department template, its
  // original submitter keeps USE (same department, ACTIVE) but loses all
  // management actions unless explicitly granted or promoted.
  assert_true(report_template_decision(departmentTemplate, creator, "USE", []))
  assert_false(report_template_decision(departmentTemplate, creator, "EDIT", []))
  assert_false(report_template_decision(departmentTemplate, creator, "PUBLISH", []))
  assert_true(report_template_decision(departmentTemplate, creator, "EDIT", ["EDIT"]))
  assert_true(report_template_decision(departmentTemplate, creator, "PUBLISH", ["PUBLISH"]))
  // Department managers and administrators retain management rights.
  assert_true(report_template_decision(departmentTemplate, manager, "EDIT", []))
  assert_true(report_template_decision(departmentTemplate, manager, "PUBLISH", []))
  assert_true(report_template_decision(departmentTemplate, admin, "EDIT", []))
  assert_true(report_template_decision(departmentTemplate, admin, "PUBLISH", []))
  // A manager from another department cannot manage the template.
  let otherManager : Json = {
    "client": "console",
    "subject": "finance-manager",
    "department": "finance-only",
    "denied": [],
    "person_scopes": ["org.manage"],
    "agent_scopes": ["org.manage"],
    "client_scopes": ["org.manage"],
  }
  assert_false(report_template_decision(departmentTemplate, otherManager, "EDIT", []))
  assert_false(report_template_decision(departmentTemplate, otherManager, "PUBLISH", []))
  // Personal template owners keep full management of their own template.
  let personal : Json = {
    "owner_type": "PERSONAL",
    "owner_id": "sales",
    "created_by": "sales",
    "department": "sales-east",
    "status": "ACTIVE",
  }
  assert_true(report_template_decision(personal, creator, "EDIT", []))
  assert_true(report_template_decision(personal, creator, "PUBLISH", []))
  assert_false(report_template_decision(personal, manager, "EDIT", []))
}///|
test "report data scope narrowing fails closed for historical datasets" {
  let currentUser : Json = {
    "type": "CURRENT_USER",
    "department": "sales-east",
    "subjectId": "sales",
    "rowPolicy": "CURRENT_USER_ONLY",
    "permittedSubjects": ["sales"],
  }
  assert_true(report_data_scope_covers(currentUser, currentUser))
  let department : Json = {
    "type": "CURRENT_DEPARTMENT",
    "department": "sales-east",
    "subjectId": "sales-east",
    "rowPolicy": "CURRENT_DEPARTMENT",
    "permittedSubjects": [],
  }
  // A wider current scope still covers the narrower stored snapshot.
  assert_true(report_data_scope_covers(currentUser, department))
  assert_true(report_data_scope_covers(department, department))
  // A department-wide snapshot is not covered by a narrower subject scope.
  assert_false(report_data_scope_covers(department, currentUser))
  let team : Json = {
    "type": "AUTHORIZED_SUBORDINATES",
    "department": "sales-east",
    "subjectId": "sales-east",
    "rowPolicy": "AUTHORIZED_SUBORDINATES",
    "permittedSubjects": ["sales", "sales-2"],
  }
  assert_true(report_data_scope_covers(team, department))
  let shrunk : Json = {
    "type": "AUTHORIZED_SUBORDINATES",
    "department": "sales-east",
    "subjectId": "sales-east",
    "rowPolicy": "AUTHORIZED_SUBORDINATES",
    "permittedSubjects": ["sales"],
  }
  // Losing one authorized subordinate hides the historical rows until the
  // report is regenerated under the new permissions.
  assert_false(report_data_scope_covers(team, shrunk))
  let grown : Json = {
    "type": "AUTHORIZED_SUBORDINATES",
    "department": "sales-east",
    "subjectId": "sales-east",
    "rowPolicy": "AUTHORIZED_SUBORDINATES",
    "permittedSubjects": ["sales-2", "sales", "sales-3"],
  }
  assert_true(report_data_scope_covers(team, grown))
  // A subject-level snapshot is covered only by the same identity.
  assert_true(report_data_scope_covers(shrunk, currentUser))
  let otherUser : Json = {
    "type": "CURRENT_USER",
    "department": "sales-east",
    "subjectId": "sales-2",
    "rowPolicy": "CURRENT_USER_ONLY",
    "permittedSubjects": ["sales-2"],
  }
  assert_false(report_data_scope_covers(shrunk, otherUser))
  // Department changes, unknown policies and missing snapshots fail closed.
  let otherDepartment : Json = {
    "type": "CURRENT_USER",
    "department": "finance-only",
    "subjectId": "sales",
    "rowPolicy": "CURRENT_USER_ONLY",
    "permittedSubjects": ["sales"],
  }
  assert_false(report_data_scope_covers(currentUser, otherDepartment))
  let unknown : Json = { "department": "sales-east", "rowPolicy": "ALL" }
  assert_false(report_data_scope_covers(unknown, currentUser))
  assert_false(report_data_scope_covers(currentUser, unknown))
  assert_false(report_data_scope_covers(@json.null, currentUser))
  assert_false(report_data_scope_covers(currentUser, @json.null))
  assert_eq(report_safe_error_state(403, "REPORT_SCOPE_CHANGED"), "PERMISSION_DENIED")
  assert_eq(
    report_error_message_for("REPORT_SCOPE_CHANGED"),
    "数据范围权限已变化，原报表数据不可继续查看，请重新生成报表。",
  )
}///|
test "report pending review and archived templates freeze content edits" {
  assert_true(report_template_content_locked("PENDING_REVIEW"))
  assert_true(report_template_content_locked("ARCHIVED"))
  assert_false(report_template_content_locked("ACTIVE"))
  assert_false(report_template_content_locked("DISABLED"))
  assert_false(report_template_content_locked("DRAFT"))
  assert_eq(
    report_test_error_code(() => report_template_delete_guard(1, 0)),
    "REPORT_TEMPLATE_IN_USE",
  )
  assert_eq(
    report_test_error_code(() => report_template_delete_guard(0, 1)),
    "REPORT_TEMPLATE_IN_USE",
  )
  report_template_delete_guard(0, 0)
  assert_eq(
    report_error_message_for("REPORT_TEMPLATE_IN_USE"),
    "该模板仍被保存报表或定时任务引用，请先解除引用或改为归档。",
  )
}

///|
test "report system template management requires admin even with explicit grants" {
  let operator : Json = {
    "client": "console",
    "subject": "operator",
    "department": "sales-east",
    "denied": [],
    "person_scopes": ["sales.customer_month"],
    "agent_scopes": ["sales.customer_month"],
    "client_scopes": ["sales.customer_month"],
  }
  let admin : Json = {
    "client": "console",
    "subject": "admin",
    "department": "sales-east",
    "denied": [],
    "person_scopes": [],
    "agent_scopes": [],
    "client_scopes": [],
  }
  let system : Json = {
    "owner_type": "SYSTEM",
    "owner_id": "system",
    "created_by": "admin",
    "department": "",
    "status": "ACTIVE",
  }
  // Explicit EDIT/PUBLISH grants cannot grant non-admin management of a
  // system-wide template, while VIEW/USE grants still work.
  assert_false(report_template_decision(system, operator, "EDIT", ["EDIT", "PUBLISH"]))
  assert_false(report_template_decision(system, operator, "PUBLISH", ["EDIT", "PUBLISH"]))
  assert_true(report_template_decision(system, operator, "VIEW", ["VIEW"]))
  assert_true(report_template_decision(system, operator, "USE", ["USE"]))
  // Administrators retain management without grants.
  assert_true(report_template_decision(system, admin, "EDIT", []))
  assert_true(report_template_decision(system, admin, "PUBLISH", []))
}

///|
test "report template role closure SQL excludes disabled roles" {
  let sql = report_template_role_closure_sql()
  assert_true(sql.contains("with recursive my_roles as"))
  assert_true(sql.contains("(r.status='active') as root_active"))
  assert_true(sql.contains("mr.depth < \{ROLE_HIERARCHY_MAX_ROLES - 1}"))
  assert_true(sql.contains("active_roles as"))
  assert_true(sql.contains("mr.root_active and r.status='active'"))
  assert_true(sql.contains("oa.department=$1::jsonb->>'department'"))
}

///|
test "report template role grants respect manager delegation ceiling" {
  let roles : Array[Json] = [
    { "id": "role-employee", "parent_id": "", "status": "active", "scopes": ["sales.customer_month"], "denied": [] },
    { "id": "role-manager", "parent_id": "role-employee", "status": "active", "scopes": ["org.manage"], "denied": [] },
    { "id": "role-disabled", "parent_id": "", "status": "disabled", "scopes": [], "denied": [] },
  ]
  let allow : (String) -> Bool = scope => scope == "sales.customer_month"
  report_template_role_grant_ceiling(roles, "role-employee", allow)
  assert_eq(
    report_test_error_code(() => report_template_role_grant_ceiling(roles, "role-manager", allow)),
    "ROLE_GRANT_EXCEEDS_MANAGER",
  )
  assert_eq(
    report_test_error_code(() => report_template_role_grant_ceiling(roles, "role-disabled", allow)),
    "ROLE_DISABLED",
  )
}

///|
test "report read endpoints require an interactive console client" {
  let agent : Json = {
    "client": "mcp",
    "subject": "sales",
    "department": "sales-east",
  }
  assert_eq(
    report_test_error_code(() => ignore(report_catalog(agent))),
    "INTERACTIVE_ONLY",
  )
  assert_eq(
    report_test_error_code(() => ignore(report_run_view(agent, "not-a-uuid"))),
    "INTERACTIVE_ONLY",
  )
  assert_eq(
    report_test_error_code(() => {
      ignore(report_run_dataset_page(agent, "not-a-uuid", ""))
    }),
    "INTERACTIVE_ONLY",
  )
  assert_eq(
    report_test_error_code(() => {
      ignore(report_run_compare(agent, "not-a-uuid", ""))
    }),
    "INTERACTIVE_ONLY",
  )
  assert_eq(
    report_test_error_code(() => {
      ignore(report_template_versions_view(agent, "not-a-uuid"))
    }),
    "INTERACTIVE_ONLY",
  )
}

///|
test "report schedule next run aligns to business calendar and configured time" {
  assert_eq(report_schedule_days_from_civil(1970L, 1, 1), 0L)
  assert_eq(report_schedule_civil_from_days(0L), (1970L, 1, 1))
  let (leapYear, leapMonth, leapDay) = report_schedule_civil_from_days(
    report_schedule_days_from_civil(2024L, 2, 29),
  )
  assert_eq((leapYear, leapMonth, leapDay), (2024L, 2, 29))
  // 2026-12-23T00:00:00Z is Wednesday 08:00 in Asia/Shanghai.
  let wednesdayEight = 1797984000L
  let wednesdayEightLocal = 1797991200L
  assert_eq(
    report_schedule_next_epoch(wednesdayEight, "DAILY", 8, 1, 1),
    wednesdayEight + 86400L,
  )
  // Crossing UTC midnight in the window before 08:00 Shanghai still resolves
  // to the same local calendar day.
  assert_eq(
    report_schedule_next_epoch(wednesdayEight - 60L, "DAILY", 8, 1, 1),
    wednesdayEight,
  )
  assert_eq(
    report_schedule_next_epoch(wednesdayEight - 1L, "DAILY", 8, 1, 1),
    wednesdayEight,
  )
  // At 10:00 Shanghai, daily 08:00 moves to the next local day.
  assert_eq(
    report_schedule_next_epoch(wednesdayEightLocal, "DAILY", 8, 1, 1),
    wednesdayEight + 86400L,
  )
  // Weekly Friday (5) 09:00 Shanghai from Wednesday 10:00 = 47 hours later.
  assert_eq(
    report_schedule_next_epoch(wednesdayEightLocal, "WEEKLY", 9, 5, 1),
    wednesdayEightLocal + 47L * 3600L,
  )
  // Weekly same weekday later today stays on today; at exact target advances 7 days.
  assert_eq(
    report_schedule_next_epoch(
      wednesdayEightLocal - 3600L,
      "WEEKLY",
      10,
      3,
      1,
    ),
    wednesdayEightLocal,
  )
  assert_eq(
    report_schedule_next_epoch(wednesdayEightLocal, "WEEKLY", 10, 3, 1),
    wednesdayEightLocal + 7L * 86400L,
  )
  // Monthly day 1 08:00 Shanghai from Dec 23 = Jan 1 2027 00:00 UTC.
  assert_eq(
    report_schedule_next_epoch(wednesdayEightLocal, "MONTHLY", 8, 1, 1),
    1798761600L,
  )
  // Monthly same day at 12:00 Shanghai stays today; after that moves a month.
  assert_eq(
    report_schedule_next_epoch(wednesdayEightLocal, "MONTHLY", 12, 1, 23),
    wednesdayEightLocal + 2L * 3600L,
  )
  assert_eq(
    report_schedule_next_epoch(wednesdayEightLocal + 3L * 3600L, "MONTHLY", 12, 1, 23),
    wednesdayEightLocal + 2L * 3600L + 31L * 86400L,
  )
}

///|
test "report row scope fails closed on missing department for department scope" {
  let actor : Json = { "subject": "sales", "department": "sales-east" }
  let capability : Json = {
    "ownerField": "ownerId",
    "allowedDataScopes": ["CURRENT_USER", "CURRENT_DEPARTMENT"],
  }
  let entity : Json = { "code": "order" }
  let departmentScope : Json = {
    "type": "CURRENT_DEPARTMENT",
    "department": "sales-east",
    "subjectId": "sales-east",
    "rowPolicy": "CURRENT_DEPARTMENT",
    "permittedSubjects": [],
  }
  // The implicit default `department` field must be present and match the
  // current department; missing, null or empty values are rejected instead of
  // being treated as in-scope rows.
  assert_false(
    report_row_in_scope(
      { "ownerId": "sales", "amount": 100 },
      actor,
      departmentScope,
      capability,
      entity,
    ),
  )
  assert_false(
    report_row_in_scope(
      { "ownerId": "sales", "department": "" },
      actor,
      departmentScope,
      capability,
      entity,
    ),
  )
  assert_false(
    report_row_in_scope(
      { "ownerId": "sales", "department": @json.null },
      actor,
      departmentScope,
      capability,
      entity,
    ),
  )
  assert_true(
    report_row_in_scope(
      { "ownerId": "sales", "department": "sales-east" },
      actor,
      departmentScope,
      capability,
      entity,
    ),
  )
  assert_false(
    report_row_in_scope(
      { "ownerId": "sales", "department": "finance-only" },
      actor,
      departmentScope,
      capability,
      entity,
    ),
  )
  // An explicitly configured department field also fails closed when absent.
  let explicitCapability = join(capability, { "departmentField": "deptCode" })
  assert_false(
    report_row_in_scope(
      { "ownerId": "sales", "department": "sales-east" },
      actor,
      departmentScope,
      explicitCapability,
      entity,
    ),
  )
  assert_true(
    report_row_in_scope(
      { "ownerId": "sales", "deptCode": "sales-east" },
      actor,
      departmentScope,
      explicitCapability,
      entity,
    ),
  )
  // Owner-scoped policies still require a matching owner and never fall open.
  let userScope : Json = {
    "type": "CURRENT_USER",
    "department": "sales-east",
    "subjectId": "sales",
    "rowPolicy": "CURRENT_USER_ONLY",
    "permittedSubjects": ["sales"],
  }
  assert_true(
    report_row_in_scope(
      { "ownerId": "sales" },
      actor,
      userScope,
      capability,
      entity,
    ),
  )
  assert_false(
    report_row_in_scope(
      { "ownerId": "other" },
      actor,
      userScope,
      capability,
      entity,
    ),
  )
  assert_false(
    report_row_in_scope(
      { "department": "sales-east" },
      actor,
      userScope,
      capability,
      entity,
    ),
  )
}

///|
test "report export list filters effective status before pagination" {
  // Effective status must mirror the public view: only READY exports past
  // their expiry become EXPIRED; other statuses are unaffected.
  assert_eq(report_export_effective_status("READY", false), "READY")
  assert_eq(report_export_effective_status("READY", true), "EXPIRED")
  assert_eq(report_export_effective_status("EXPIRED", true), "EXPIRED")
  assert_eq(report_export_effective_status("FAILED", true), "FAILED")
  assert_true(report_export_status_filter_matches("READY", false, "READY"))
  assert_false(report_export_status_filter_matches("READY", true, "READY"))
  assert_true(report_export_status_filter_matches("READY", true, "EXPIRED"))
  assert_true(report_export_status_filter_matches("FAILED", true, "FAILED"))
  assert_false(report_export_status_filter_matches("FAILED", true, "EXPIRED"))
  assert_true(report_export_status_filter_matches("FAILED", true, ""))
  // List filtering and total counting share one SQL predicate over the same
  // computed effective status, so expired READY rows are excluded from READY
  // pages and totals instead of being post-filtered after pagination.
  let predicate = report_export_list_status_predicate()
  assert_true(
    predicate.contains(
      "case when file_status='READY' and (expires_at is null or expires_at<=now()) then 'EXPIRED' else file_status end",
    ),
  )
  assert_true(predicate.contains("($1::jsonb->>'status'='' or ("))
  assert_true(predicate.contains(")=$1::jsonb->>'status')"))
}

///|
test "report run completion cannot overwrite cancelled or terminal states" {
  assert_true(report_run_active_state("QUEUED"))
  assert_true(report_run_active_state("RUNNING"))
  for state in [
    "COMPLETED", "PARTIAL", "CANCELLED", "FAILED", "PERMISSION_DENIED",
    "EXPIRED", "NEEDS_INPUT",
  ] {
    assert_false(report_run_active_state(state))
  }
  let predicate = report_run_active_sql_predicate()
  assert_true(predicate.contains("state in"))
  assert_true(predicate.contains("'QUEUED'"))
  assert_true(predicate.contains("'RUNNING'"))
  assert_false(predicate.contains("CANCELLED"))
  assert_false(predicate.contains("COMPLETED"))
}

///|
test "saved report update requires matching If-Match revision" {
  assert_eq(
    report_test_error_code(() => {
      ignore(report_my_save_expected_rev("", 3))
    }),
    "IF_MATCH_REQUIRED",
  )
  assert_eq(
    report_test_error_code(() => {
      ignore(report_my_save_expected_rev("\"2\"", 3))
    }),
    "REVISION_CHANGED",
  )
  assert_eq(
    report_test_error_code(() => {
      ignore(report_my_save_expected_rev("3", 3))
    }),
    "REVISION_CHANGED",
  )
  assert_eq(
    report_test_error_code(() => {
      ignore(report_my_save_expected_rev("\"3\"", 3))
    }),
    "OK",
  )
}
///|
test "scheduled report update requires matching If-Match revision" {
  assert_eq(
    report_test_error_code(() => {
      ignore(report_schedule_save_expected_rev("", 2))
    }),
    "IF_MATCH_REQUIRED",
  )
  assert_eq(
    report_test_error_code(() => {
      ignore(report_schedule_save_expected_rev("\"1\"", 2))
    }),
    "REVISION_CHANGED",
  )
  assert_eq(
    report_test_error_code(() => {
      ignore(report_schedule_save_expected_rev("2", 2))
    }),
    "REVISION_CHANGED",
  )
  assert_eq(
    report_test_error_code(() => {
      ignore(report_schedule_save_expected_rev("\"2\"", 2))
    }),
    "OK",
  )
}

///|
test "report export scope-changed error contract preserves scope code" {
  assert_eq(
    report_export_source_error_code("REPORT_SCOPE_CHANGED"),
    "REPORT_SCOPE_CHANGED",
  )
  assert_eq(
    report_export_source_error_code("REPORT_RUN_FORBIDDEN"),
    "REPORT_EXPORT_DENIED",
  )
}
///|
test "report count and distinct count aggregations preserve row cardinality" {
  let rows : Array[Json] = [
    { "orderId": "O1", "customerId": "C-102", "state": "CONFIRMED" },
    { "orderId": "O2", "customerId": "C-102", "state": "SHIPPED" },
    { "orderId": "O3", "customerId": "C-102", "state": "CANCELLED" },
    { "orderId": "O4", "customerId": "C-202", "state": "CONFIRMED" },
  ]
  let rowFilter : Json = {
    "field": "state",
    "operator": "IN",
    "value": ["CONFIRMED", "SHIPPED"],
  }
  let countMetric : Json = {
    "code": "order_count",
    "aggregation": "COUNT",
    "field": "customerId",
    "rowFilter": rowFilter,
  }
  let distinctMetric : Json = {
    "code": "customer_count",
    "aggregation": "DISTINCT_COUNT",
    "field": "customerId",
    "rowFilter": rowFilter,
  }
  let countCtx : Json = {
    "code": "order_count",
    "aggregation": "COUNT",
    "metric": countMetric,
    "entity": Json::empty_object(),
    "interfaceId": "",
  }
  let distinctCtx : Json = {
    "code": "customer_count",
    "aggregation": "DISTINCT_COUNT",
    "metric": distinctMetric,
    "entity": Json::empty_object(),
    "interfaceId": "",
  }
  assert_eq(
    report_aggregate_metrics(rows, [countCtx], Json::empty_object())[0].value,
    3.0,
  )
  assert_eq(
    report_aggregate_metrics(rows, [distinctCtx], Json::empty_object())[0].value,
    2.0,
  )
  let grouped = report_aggregate_metrics(rows, [countCtx], { "dimensions": [] })[0].aggregation
  let groupedValues = obj(get(grouped, "values"))
  let groupKeys = groupedValues.keys().collect()
  assert_eq(groupKeys.length(), 1)
  assert_eq(report_json_double(groupedValues[groupKeys[0]]), 3.0)
  let spec : Json = {
    "visualizations": [
      { "type": "TABLE", "columns": ["orderId", "order_count", "customer_count"] },
    ],
    "dimensions": [],
  }
  let context : Json = {
    "dimensions": [],
    "metrics": [
      { "code": "order_count", "metric": countMetric, "entity": Json::empty_object(), "interfaceId": "" },
      { "code": "customer_count", "metric": distinctMetric, "entity": Json::empty_object(), "interfaceId": "" },
    ],
    "allowedFields": ["orderId", "customerId", "state"],
  }
  let projected = report_project_detail_rows(
    rows,
    spec,
    context,
    countCtx,
    ["orderId", "customerId", "state"],
  )
  assert_eq(projected.length(), rows.length())
  for row_ in projected {
    assert_true(get(row_, "orderId") != @json.null)
    assert_true(get(row_, "order_count") == @json.null)
    assert_true(get(row_, "customer_count") == @json.null)
  }
}

///|
test "report restricted run spec withholds historical field keys" {
  let spec : Json = {
    "schemaVersion": "moonbridge.report/v1",
    "name": "月度订单",
    "description": "受限访问",
    "dataScope": { "type": "CURRENT_USER" },
    "agentBindings": [
      { "agentId": "agent-executor", "capability": "order", "version": 1 },
    ],
    "filters": [
      {
        "field": "orderedAt",
        "operator": "BETWEEN",
        "value": ["2026-01-01", "2026-12-31"],
      },
    ],
    "metrics": [{ "code": "order_count", "aggregation": "COUNT" }],
    "dimensions": ["customer", "order_month"],
    "visualizations": [
      {
        "type": "TABLE",
        "columns": ["orderId", "customer", "orderedAt", "order_count"],
      },
    ],
  }
  let restricted = report_restricted_spec_view(spec)
  assert_eq(s(restricted, "schemaVersion"), "moonbridge.report/v1")
  assert_eq(s(restricted, "name"), "月度订单")
  assert_eq(s(get(restricted, "dataScope"), "type"), "CURRENT_USER")
  assert_eq(get(restricted, "filters"), @json.null)
  assert_eq(get(restricted, "dimensions"), @json.null)
  assert_eq(get(restricted, "visualizations"), @json.null)
  assert_eq(get(restricted, "metrics"), @json.null)
  assert_eq(get(restricted, "agentBindings"), @json.null)
  let rendered = restricted.stringify()
  assert_false(rendered.contains("orderId"))
  assert_false(rendered.contains("orderedAt"))
  assert_false(rendered.contains("visualizations"))
  assert_eq(report_restricted_spec_view(@json.null).stringify(), "{}")
}

///|
test "report metrics unread notifications are scoped to the caller binding" {
  let predicate = report_metrics_unread_predicate()
  assert_true(predicate.contains("binding=($1::jsonb->>'binding')::uuid"))
  assert_true(predicate.contains("department=$1::jsonb->>'department'"))
  assert_true(predicate.contains("status='UNREAD'"))
}

///|
test "report run cancel and job sync cannot overwrite terminal states" {
  for state in ["QUEUED", "RUNNING", "DRAFT", "VALIDATING"] {
    assert_true(report_run_cancelable_state(state))
  }
  for state in [
    "COMPLETED", "PARTIAL", "CANCELLED", "FAILED", "PERMISSION_DENIED",
    "EXPIRED", "NEEDS_INPUT",
  ] {
    assert_false(report_run_cancelable_state(state))
  }
  let cancelSql = report_run_cancel_sql()
  assert_true(cancelSql.contains(report_run_cancelable_sql_predicate()))
  assert_true(cancelSql.contains("returning to_jsonb(id)"))
  let syncSql = report_run_job_sync_sql()
  assert_true(syncSql.contains(report_run_active_sql_predicate()))
  assert_true(syncSql.contains("returning to_jsonb(id)"))
  assert_true(syncSql.contains("error_code=$1::jsonb->>'code'"))
  assert_true(syncSql.contains("completed_at=coalesce(completed_at,now())"))
  assert_false(syncSql.contains("state in ('QUEUED','RUNNING','DRAFT','VALIDATING')"))
}

///|
test "report run job sync maps terminal job states" {
  assert_eq(
    report_run_job_sync_transition("INVALIDATED"),
    Some(("PERMISSION_DENIED", "REPORT_PERMISSION_CHANGED")),
  )
  assert_eq(
    report_run_job_sync_transition("EXPIRED"),
    Some(("PERMISSION_DENIED", "REPORT_PERMISSION_CHANGED")),
  )
  assert_eq(
    report_run_job_sync_transition("CANCELLED"),
    Some(("CANCELLED", "REPORT_CANCELLED")),
  )
  assert_eq(
    report_run_job_sync_transition("FAILED"),
    Some(("FAILED", "REPORT_EXECUTION_FAILED")),
  )
  for state in ["QUEUED", "RUNNING", "COMPLETED", "SUCCEEDED", ""] {
    assert_eq(report_run_job_sync_transition(state), None)
  }
  for (_, code) in [
    ("PERMISSION_DENIED", "REPORT_PERMISSION_CHANGED"),
    ("CANCELLED", "REPORT_CANCELLED"),
    ("FAILED", "REPORT_EXECUTION_FAILED"),
  ] {
    assert_true(!report_error_message_for(code).is_empty())
  }
}

///|
test "legacy export download fails closed when source dataset is missing" {
  let context : Json = {
    "allowedFields": ["orderId"],
    "metrics": [],
    "dimensions": [],
  }
  assert_false(report_export_legacy_columns_within_context(@json.null, context))
  let dataset : Json = {
    "schema": [{ "key": "orderId" }],
    "rows": [{ "orderId": "O1" }],
  }
  assert_true(report_export_legacy_columns_within_context(dataset, context))
  let leaked : Json = {
    "schema": [{ "key": "orderId" }, { "key": "customerPhone" }],
    "rows": [{ "orderId": "O1" }],
  }
  assert_false(report_export_legacy_columns_within_context(leaked, context))
  let leakedRows : Json = {
    "schema": [{ "key": "orderId" }],
    "rows": [{ "orderId": "O1", "customerPhone": "x" }],
  }
  assert_false(report_export_legacy_columns_within_context(leakedRows, context))
  assert_false(report_export_legacy_columns_within_context(dataset, @json.null))
}

///|
test "report template writes guard concurrent state and revision" {
  assert_eq(
    report_test_error_code(() => {
      ignore(report_template_save_expected_rev("", 4))
    }),
    "IF_MATCH_REQUIRED",
  )
  assert_eq(
    report_test_error_code(() => {
      ignore(report_template_save_expected_rev("\"3\"", 4))
    }),
    "REVISION_CHANGED",
  )
  assert_eq(
    report_test_error_code(() => {
      ignore(report_template_save_expected_rev("\"4\"", 4))
    }),
    "OK",
  )
  let contentPredicate = report_template_content_write_predicate()
  assert_true(contentPredicate.contains("rev=($1::jsonb->>'expectedRev')::int"))
  assert_true(
    contentPredicate.contains("status not in ('PENDING_REVIEW','ARCHIVED')"),
  )
  let transitionPredicate = report_template_transition_predicate()
  assert_true(transitionPredicate.contains("id=($1::jsonb->>'id')::uuid"))
  assert_true(
    transitionPredicate.contains("status=($1::jsonb->>'expectedStatus')"),
  )
  let reviewPredicate = report_template_review_predicate()
  assert_true(reviewPredicate.contains("status='PENDING_REVIEW'"))
  assert_eq(
    report_template_write_conflict_code("PENDING_REVIEW", true),
    "REPORT_TEMPLATE_STATE_CONFLICT",
  )
  assert_eq(
    report_template_write_conflict_code("ARCHIVED", true),
    "REPORT_TEMPLATE_STATE_CONFLICT",
  )
  assert_eq(
    report_template_write_conflict_code("ACTIVE", true),
    "REVISION_CHANGED",
  )
  assert_eq(
    report_template_write_conflict_code("ACTIVE", false),
    "REPORT_TEMPLATE_STATE_CONFLICT",
  )
}

///|
test "report center deletes and grants require matching If-Match revision" {
  assert_eq(
    report_test_error_code(() => {
      ignore(report_write_expected_rev("", 3))
    }),
    "IF_MATCH_REQUIRED",
  )
  assert_eq(
    report_test_error_code(() => {
      ignore(report_write_expected_rev("\"2\"", 3))
    }),
    "REVISION_CHANGED",
  )
  assert_eq(
    report_test_error_code(() => {
      ignore(report_write_expected_rev("3", 3))
    }),
    "REVISION_CHANGED",
  )
  assert_eq(report_write_expected_rev("\"3\"", 3), 3)
  let predicate = report_revision_guard_predicate()
  assert_true(predicate.contains("rev=($1::jsonb->>'expectedRev')::int"))
}

///|
fn report_test_comparison_context(granularity : String, aggregation : String) -> Json {
  let dimensions : Array[Json] = if granularity == "YEAR" {
    [
      { "code": "order_year", "dimension": { "code": "order_year", "transform": "YEAR" } },
      { "code": "customer", "dimension": { "code": "customer" } },
    ]
  } else {
    [
      { "code": "order_month", "dimension": { "code": "order_month", "transform": "MONTH" } },
      { "code": "customer", "dimension": { "code": "customer" } },
    ]
  }
  {
    "dimensions": Json::array(dimensions),
    "metrics": [{ "code": "order_count", "aggregation": aggregation }],
  }
}

///|
fn report_test_comparison_item(items : Array[Json], kind : String) -> Json {
  for item in items {
    if s(item, "type") == kind {
      return item
    }
  }
  @json.null
}

///|
test "report comparisons require exact calendar base period and nearest prior year" {
  let spec : Json = {
    "comparisons": [
      { "metric": "order_count", "type": "YOY" },
      { "metric": "order_count", "type": "MOM" },
    ],
  }
  let rows : Array[Json] = [
    { "order_month": "2024-11", "customer": "C1", "order_count": 10 },
    { "order_month": "2025-11", "customer": "C1", "order_count": 20 },
    { "order_month": "2026-10", "customer": "C1", "order_count": 15 },
    { "order_month": "2026-11", "customer": "C1", "order_count": 30 },
  ]
  let context = report_test_comparison_context("MONTH", "SUM")
  let result = report_compute_comparisons(spec, context, rows)
  assert_eq(result.length(), 2)
  let yoy = report_test_comparison_item(result, "YOY")
  assert_true(flag(yoy, "available"))
  assert_eq(s(yoy, "currentPeriod"), "2026-11")
  assert_eq(s(yoy, "basePeriod"), "2025-11")
  assert_eq(report_json_double(get(yoy, "current")), 30.0)
  assert_eq(report_json_double(get(yoy, "base")), 20.0)
  assert_eq(report_json_double(get(yoy, "delta")), 10.0)
  assert_eq(s(yoy, "deltaPercent"), "50.00%")
  let mom = report_test_comparison_item(result, "MOM")
  assert_true(flag(mom, "available"))
  assert_eq(s(mom, "currentPeriod"), "2026-11")
  assert_eq(s(mom, "basePeriod"), "2026-10")
  assert_eq(report_json_double(get(mom, "current")), 30.0)
  assert_eq(report_json_double(get(mom, "base")), 15.0)
  assert_eq(s(mom, "deltaPercent"), "100.00%")
  // January MOM wraps to December of the previous year.
  let janSpec : Json = {
    "comparisons": [{ "metric": "order_count", "type": "MOM" }],
  }
  let janRows : Array[Json] = [
    { "order_month": "2025-12", "customer": "C1", "order_count": 8 },
    { "order_month": "2026-01", "customer": "C1", "order_count": 12 },
  ]
  let jan = report_test_comparison_item(
    report_compute_comparisons(janSpec, context, janRows),
    "MOM",
  )
  assert_true(flag(jan, "available"))
  assert_eq(s(jan, "currentPeriod"), "2026-01")
  assert_eq(s(jan, "basePeriod"), "2025-12")
  assert_eq(report_json_double(get(jan, "base")), 8.0)
  // A missing calendar month is unavailable and never guessed from an older row.
  let gapRows : Array[Json] = [
    { "order_month": "2026-09", "customer": "C1", "order_count": 5 },
    { "order_month": "2026-11", "customer": "C1", "order_count": 15 },
  ]
  let gap = report_test_comparison_item(
    report_compute_comparisons(janSpec, context, gapRows),
    "MOM",
  )
  assert_false(flag(gap, "available"))
  assert_true(s(gap, "reason").contains("上一周期"))
  // Malformed labels fail closed instead of throwing.
  let badRows : Array[Json] = [
    { "order_month": "unknown", "customer": "C1", "order_count": 5 },
  ]
  let badItem = report_test_comparison_item(
    report_compute_comparisons(spec, context, badRows),
    "YOY",
  )
  assert_false(flag(badItem, "available"))
}

///|
test "report comparisons aggregate extra dimension groups and refuse unsafe averages" {
  let spec : Json = {
    "comparisons": [{ "metric": "order_count", "type": "YOY" }],
  }
  let rows : Array[Json] = [
    { "order_month": "2025-11", "customer": "C1", "order_count": 4 },
    { "order_month": "2025-11", "customer": "C2", "order_count": 7 },
    { "order_month": "2026-11", "customer": "C1", "order_count": 12 },
    { "order_month": "2026-11", "customer": "C2", "order_count": 18 },
  ]
  let summed = report_test_comparison_item(
    report_compute_comparisons(spec, report_test_comparison_context("MONTH", "SUM"), rows),
    "YOY",
  )
  assert_true(flag(summed, "available"))
  assert_eq(report_json_double(get(summed, "current")), 30.0)
  assert_eq(report_json_double(get(summed, "base")), 11.0)
  assert_eq(report_json_double(get(summed, "delta")), 19.0)
  let maxed = report_test_comparison_item(
    report_compute_comparisons(spec, report_test_comparison_context("MONTH", "MAX"), rows),
    "YOY",
  )
  assert_true(flag(maxed, "available"))
  assert_eq(report_json_double(get(maxed, "current")), 18.0)
  assert_eq(report_json_double(get(maxed, "base")), 7.0)
  // AVG/DISTINCT_COUNT cannot be reconstructed from grouped averages, so the
  // comparison must fail closed when more than one group exists per period.
  for aggregation in ["AVG", "DISTINCT_COUNT"] {
    let unsafeItem = report_test_comparison_item(
      report_compute_comparisons(
        spec,
        report_test_comparison_context("MONTH", aggregation),
        rows,
      ),
      "YOY",
    )
    assert_false(flag(unsafeItem, "available"))
    assert_true(s(unsafeItem, "reason").contains("无法可靠计算"))
  }
}

///|
test "report comparisons on year dimensions only support year over year" {
  let spec : Json = {
    "comparisons": [
      { "metric": "order_count", "type": "YOY" },
      { "metric": "order_count", "type": "MOM" },
    ],
  }
  let rows : Array[Json] = [
    { "order_year": "2024", "customer": "C1", "order_count": 10 },
    { "order_year": "2025", "customer": "C1", "order_count": 20 },
    { "order_year": "2026", "customer": "C1", "order_count": 30 },
  ]
  let result = report_compute_comparisons(
    spec,
    report_test_comparison_context("YEAR", "SUM"),
    rows,
  )
  let yoy = report_test_comparison_item(result, "YOY")
  assert_true(flag(yoy, "available"))
  assert_eq(s(yoy, "currentPeriod"), "2026")
  assert_eq(s(yoy, "basePeriod"), "2025")
  assert_eq(report_json_double(get(yoy, "base")), 20.0)
  let mom = report_test_comparison_item(result, "MOM")
  assert_false(flag(mom, "available"))
  assert_true(s(mom, "reason").contains("月份维度"))
}
///|
test "report schedule template binding preserves existing binding and rejects conflicts" {
  // New schedules may be unbound or bind an explicit template, and a schedule
  // created from a saved report inherits the saved report's binding.
  assert_eq(report_schedule_template_binding("", "", ""), "")
  assert_eq(report_schedule_template_binding("tpl-a", "", ""), "tpl-a")
  assert_eq(report_schedule_template_binding("", "", "tpl-a"), "tpl-a")
  assert_eq(report_schedule_template_binding("tpl-a", "", "tpl-a"), "tpl-a")
  // Editing a bound schedule without templateId/reportId keeps the binding.
  assert_eq(report_schedule_template_binding("", "tpl-a", ""), "tpl-a")
  assert_eq(report_schedule_template_binding("tpl-a", "tpl-a", ""), "tpl-a")
  // Omitting templateId while keeping the same saved report still inherits.
  assert_eq(report_schedule_template_binding("", "tpl-a", "tpl-a"), "tpl-a")
  // A bound schedule cannot be silently unbound or switched to another
  // template, and a conflicting saved report binding fails closed too.
  let conflicts = [
    ("tpl-b", "tpl-a", ""),
    ("tpl-b", "tpl-a", "tpl-a"),
    ("", "tpl-a", "tpl-b"),
    ("tpl-b", "", "tpl-a"),
  ]
  for (explicit, existing, savedReport) in conflicts {
    assert_eq(
      report_test_error_code(() =>
        ignore(report_schedule_template_binding(explicit, existing, savedReport))
      ),
      "REPORT_TEMPLATE_MISMATCH",
    )
  }
}

///|
test "report schedule keeps existing saved report reference for managers" {
  // New schedules or new report links resolve the saved report under the
  // caller's identity.
  assert_eq(report_schedule_saved_report_owner("", "", "", "owner-a"), "owner-a")
  assert_eq(
    report_schedule_saved_report_owner("rep-1", "", "", "owner-a"),
    "owner-a",
  )
  assert_eq(
    report_schedule_saved_report_owner("rep-2", "rep-1", "sales", "manager"),
    "manager",
  )
  // Keeping the schedule's frozen saved-report reference resolves it under
  // the schedule owner so a department manager can edit or toggle another
  // user's report-linked schedule without owning that saved report.
  assert_eq(
    report_schedule_saved_report_owner("rep-1", "rep-1", "sales", "manager"),
    "sales",
  )
  assert_eq(
    report_schedule_saved_report_owner("rep-1", "rep-1", "sales", "sales"),
    "sales",
  )
}

///|
test "report run spec view restricts non-owner runs in every state" {
  let spec : Json = {
    "schemaVersion": "moonbridge.report/v1",
    "name": "月度订单",
    "description": "受限访问",
    "dataScope": { "type": "CURRENT_USER" },
    "agentBindings": [
      { "agentId": "agent-executor", "capability": "order", "version": 1 },
    ],
    "filters": [
      {
        "field": "orderedAt",
        "operator": "BETWEEN",
        "value": ["2026-01-01", "2026-12-31"],
      },
    ],
    "metrics": [{ "code": "order_count", "aggregation": "COUNT" }],
    "dimensions": ["customer", "order_month"],
    "visualizations": [
      {
        "type": "TABLE",
        "columns": ["orderId", "customer", "orderedAt", "order_count"],
      },
    ],
  }
  // The owner keeps the full resolved spec, regardless of run state.
  assert_eq(report_run_spec_view(spec, true).stringify(), spec.stringify())
  // Any non-owner viewer (restricted/auditor, including failed, queued or
  // expired runs without a dataset) only gets safe metadata.
  let restricted = report_run_spec_view(spec, false)
  assert_eq(s(restricted, "schemaVersion"), "moonbridge.report/v1")
  assert_eq(s(restricted, "name"), "月度订单")
  assert_eq(get(restricted, "filters"), @json.null)
  assert_eq(get(restricted, "dimensions"), @json.null)
  assert_eq(get(restricted, "metrics"), @json.null)
  assert_eq(get(restricted, "visualizations"), @json.null)
  assert_eq(get(restricted, "agentBindings"), @json.null)
  let rendered = restricted.stringify()
  assert_false(rendered.contains("orderId"))
  assert_false(rendered.contains("orderedAt"))
  assert_eq(report_run_spec_view(@json.null, false).stringify(), "{}")
}

///|
test "report saved report last run summary stays scoped to its owner" {
  let predicate = report_my_last_run_predicate()
  assert_true(predicate.contains("r.id=p.last_run_id"))
  assert_true(predicate.contains("r.requested_by=p.owner"))
  assert_true(predicate.contains("r.department=p.department"))
  let pageSql = report_my_list_sql("owner=$1::jsonb->>'owner' and department=$1::jsonb->>'department'")
  assert_true(pageSql.contains("left join bridge.report_runs r on"))
  assert_true(pageSql.contains("case when r.id is null then null else"))
  assert_true(pageSql.contains("'__effective_state'"))
}

///|
test "report saved report last run updates require owner binding" {
  // Saved-report last-run pointer updates re-check owner and department so
  // schedule recipients who do not own the report cannot replace it.
  let updateSql = report_saved_last_run_update_sql()
  assert_true(updateSql.contains("update bridge.reports set last_run_id"))
  assert_true(updateSql.contains("last_run_id=($1::jsonb->>'run')::uuid"))
  assert_true(updateSql.contains("id=($1::jsonb->>'id')::uuid"))
  assert_true(updateSql.contains("owner=$1::jsonb->>'owner'"))
  assert_true(updateSql.contains("department=$1::jsonb->>'department'"))
  // The list projection and pointer update agree on the owner/department scope.
  let predicate = report_my_last_run_predicate()
  assert_true(predicate.contains("r.requested_by=p.owner"))
  assert_true(predicate.contains("r.department=p.department"))
}

///|
test "report saved report list projects only last run summary fields" {
  let projection = report_my_last_run_projection()
  for field in [
    "id", "template_id", "template_version", "template_name", "report_id",
    "schedule_id", "trigger", "requested_by", "department", "question",
    "state", "error_code", "error_message", "message", "created_at",
    "completed_at", "updated_at", "expires_at", "agent_execution_ids",
    "dataset_id",
  ] {
    assert_true(projection.contains("r." + field))
  }
  for field in [
    "resolved_spec", "data_scope_snapshot", "policy_snapshot", "binding",
    "cache_key", "job_id",
  ] {
    assert_false(projection.contains("r." + field))
  }
}

///|
test "report schedule edit keeps existing saved report reference when omitted" {
  assert_eq(report_schedule_effective_report_id("", ""), "")
  assert_eq(report_schedule_effective_report_id("rep-new", ""), "rep-new")
  assert_eq(report_schedule_effective_report_id("", "rep-old"), "rep-old")
  assert_eq(
    report_schedule_effective_report_id("rep-new", "rep-old"),
    "rep-new",
  )
  // An inherited saved report keeps contributing its template binding to edits.
  let inherited = report_schedule_effective_report_id("", "rep-old")
  assert_eq(inherited, "rep-old")
  assert_eq(report_schedule_template_binding("", "tpl-a", "tpl-a"), "tpl-a")
}
///|
test "report time variable contract includes current month end" {
  assert_true(report_variables.contains("currentMonthEnd"))
  let spec = join(report_test_valid_spec(), {
    "filters": [
      {
        "field": "orderedAt",
        "operator": "BETWEEN",
        "value": ["{{currentMonthStart}}", "{{currentMonthEnd}}"],
      },
    ],
  })
  report_validate_spec_shape(spec)
  let actor : Json = { "subject": "sales", "department": "sales-east" }
  let ctx : Json = {
    "currentMonthStart": "2026-11-01T00:00:00+08:00",
    "currentMonthEnd": "2026-12-01T00:00:00+08:00",
  }
  let rendered = report_resolve_variables(
    "{{currentMonthStart}}/{{currentMonthEnd}}",
    actor,
    ctx,
    [],
  )
  assert_eq(
    rendered,
    "2026-11-01T00:00:00+08:00/2026-12-01T00:00:00+08:00",
  )
}

///|
test "report schedule validates anomaly metric and duplicate recipients" {
  let spec = report_test_valid_spec()
  assert_true(report_anomaly_metric_in_spec(@json.null, spec))
  assert_true(
    report_anomaly_metric_in_spec(
      ({ "metric": "order_count" } : Json),
      spec,
    ),
  )
  assert_false(
    report_anomaly_metric_in_spec(
      ({ "metric": "unknown_metric" } : Json),
      spec,
    ),
  )
  assert_true(report_schedule_recipients_unique(["sales", "admin"]))
  assert_false(report_schedule_recipients_unique(["sales", "sales"]))
  assert_true(report_schedule_recipients_unique([]))
}

///|
test "report schedule rejects recipients without active bindings" {
  assert_eq(report_schedule_missing_recipients([], []), [])
  assert_eq(
    report_schedule_missing_recipients(["sales", "admin"], ["admin", "sales"]),
    [],
  )
  assert_eq(
    report_schedule_missing_recipients(
      ["sales", "ghost", "admin", "phantom"],
      ["admin", "sales"],
    ),
    ["ghost", "phantom"],
  )
  assert_eq(report_schedule_missing_recipients(["ghost"], []), ["ghost"])
}

///|
test "report interface fetch cache keys are isolated per agent" {
  let shared = report_interface_cache_key(
    "demo.sales.orders",
    "order",
    "agent-a",
  )
  let other = report_interface_cache_key(
    "demo.sales.orders",
    "order",
    "agent-b",
  )
  assert_true(shared != other)
  assert_true(shared.contains("demo.sales.orders"))
  assert_true(shared.contains("order"))
  assert_true(shared.contains("agent-a"))
  assert_eq(
    shared,
    report_interface_cache_key("demo.sales.orders", "order", "agent-a"),
  )
}
///|
test "report assistant rechecks identity and authorization epoch after model planning" {
  let before : Json = {
    "id": "binding-1",
    "epoch": 3,
    "department": "sales-east",
    "subject": "sales",
  }
  assert_true(identical_actor(before, before))
  assert_false(
    identical_actor(
      before,
      join(before, { "epoch": 4 }),
    ),
  )
  assert_false(
    identical_actor(
      before,
      join(before, { "id": "binding-2" }),
    ),
  )
  assert_false(
    identical_actor(
      before,
      join(before, { "department": "finance-only" }),
    ),
  )
}

///|
test "report assistant metadata preserves dual mode and degradation outcomes" {
  let degraded = report_assistant_plan_metadata({
    "state": "NEEDS_INPUT",
    "message": "请补充时间范围",
    "plannerMode": "rules",
    "matchedAgents": [],
    "degraded": true,
    "degradationReason": "REPORT_MODEL_UNAVAILABLE",
  })
  assert_eq(s(degraded, "plannerMessage"), "请补充时间范围")
  assert_eq(s(degraded, "plannerMode"), "rules")
  assert_true(flag(degraded, "degraded"))
  assert_eq(s(degraded, "degradationReason"), "REPORT_MODEL_UNAVAILABLE")
  let model = report_assistant_plan_metadata({
    "state": "READY",
    "message": "模型已生成",
    "plannerMode": "model",
    "matchedAgents": [{ "agentId": "agent-executor" }],
  })
  assert_eq(s(model, "plannerMode"), "model")
  assert_false(flag(model, "degraded"))
  assert_eq(s(model, "degradationReason"), "")
  assert_eq(arr(get(model, "matchedAgents")).length(), 1)
}

///|
fn report_test_compare_metric(items : Array[Json], code : String) -> Json {
  for item in items {
    if s(item, "code") == code {
      return item
    }
  }
  @json.null
}

///|
test "report run compare marks missing or invalid metrics unavailable" {
  let currentKpi : Json = {
    "order_count": {
      "label": "订单量", "unit": "笔", "currency": "", "value": 30,
    },
    "order_amount": {
      "label": "订单金额", "unit": "元", "currency": "CNY", "value": 300,
    },
    "zero_metric": {
      "label": "零值", "unit": "笔", "currency": "", "value": 0,
    },
    "bad_metric": {
      "label": "畸形指标", "unit": "笔", "currency": "", "value": 5,
    },
  }
  let baseKpi : Json = {
    "order_count": {
      "label": "订单量", "unit": "笔", "currency": "", "value": 20,
    },
    "zero_metric": {
      "label": "零值", "unit": "笔", "currency": "", "value": 0,
    },
    "bad_metric": {
      "label": "畸形指标", "unit": "笔", "currency": "", "value": "oops",
    },
    "removed_metric": {
      "label": "旧指标", "unit": "元", "currency": "CNY", "value": 50,
    },
  }
  let metrics = report_compare_metrics(currentKpi, baseKpi)
  assert_eq(metrics.length(), 5)
  let count = report_test_compare_metric(metrics, "order_count")
  assert_true(flag(count, "available"))
  assert_eq(s(count, "reason"), "")
  assert_eq(report_json_double(get(count, "base")), 20.0)
  assert_eq(report_json_double(get(count, "current")), 30.0)
  assert_eq(report_json_double(get(count, "delta")), 10.0)
  assert_eq(s(count, "deltaPercent"), "50.00%")
  let zero = report_test_compare_metric(metrics, "zero_metric")
  assert_true(flag(zero, "available"))
  assert_eq(report_json_double(get(zero, "delta")), 0.0)
  assert_eq(s(zero, "deltaPercent"), "")
  let missingBase = report_test_compare_metric(metrics, "order_amount")
  assert_false(flag(missingBase, "available"))
  assert_eq(s(missingBase, "reason"), "BASE_METRIC_MISSING")
  assert_true(get(missingBase, "base") == @json.null)
  assert_eq(report_json_double(get(missingBase, "current")), 300.0)
  assert_true(get(missingBase, "delta") == @json.null)
  assert_eq(s(missingBase, "deltaPercent"), "")
  let invalidBase = report_test_compare_metric(metrics, "bad_metric")
  assert_false(flag(invalidBase, "available"))
  assert_eq(s(invalidBase, "reason"), "BASE_METRIC_INVALID")
  assert_true(get(invalidBase, "base") == @json.null)
  assert_true(get(invalidBase, "delta") == @json.null)
  let removed = report_test_compare_metric(metrics, "removed_metric")
  assert_false(flag(removed, "available"))
  assert_eq(s(removed, "reason"), "CURRENT_METRIC_MISSING")
  assert_eq(report_json_double(get(removed, "base")), 50.0)
  assert_true(get(removed, "current") == @json.null)
  assert_true(get(removed, "delta") == @json.null)
}

///|
test "report schedule partial update inherits omitted fields" {
  let body : Json = {
    "id": "schedule-1",
    "name": "renamed",
    "hour": 0,
    "dayOfWeek": 0,
    "enabled": false,
    "recipients": [],
    "anomaly": null,
  }
  assert_true(report_schedule_request_has(body, "hour"))
  assert_true(report_schedule_request_has(body, "dayOfWeek"))
  assert_true(report_schedule_request_has(body, "enabled"))
  assert_true(report_schedule_request_has(body, "recipients"))
  assert_true(report_schedule_request_has(body, "anomaly"))
  assert_false(report_schedule_request_has(body, "kind"))
  assert_false(report_schedule_request_has(body, "cadence"))
  // Blank option text inherits the stored value on update and keeps creation defaults.
  assert_eq(report_schedule_effective_text(false, "", "", "SCHEDULE"), "SCHEDULE")
  assert_eq(report_schedule_effective_text(true, "", "ANOMALY", "SCHEDULE"), "ANOMALY")
  assert_eq(
    report_schedule_effective_text(true, "SCHEDULE", "ANOMALY", "SCHEDULE"),
    "SCHEDULE",
  )
  // Presence beats falsy values: explicit 0 / false / [] / null override.
  assert_eq(report_schedule_effective_int(true, false, 0, 23, 0), 23)
  assert_eq(report_schedule_effective_int(true, true, 0, 23, 0), 0)
  assert_eq(report_schedule_effective_int(false, false, 0, 23, 1), 1)
  assert_eq(report_schedule_effective_int(false, true, 0, 23, 1), 0)
  assert_false(report_schedule_effective_bool(true, false, true, false))
  assert_true(report_schedule_effective_bool(true, true, true, false))
  assert_true(report_schedule_effective_bool(false, false, true, false))
  assert_eq(
    report_schedule_effective_recipients(true, false, [], ["sales", "admin"]),
    ["sales", "admin"],
  )
  assert_eq(
    report_schedule_effective_recipients(true, true, [], ["sales", "admin"]),
    [],
  )
  assert_eq(
    report_schedule_effective_recipients(false, false, [], ["sales"]),
    [],
  )
  let existingAnomaly : Json = {
    "metric": "order_count",
    "comparator": "BELOW",
    "threshold": 5,
    "severity": "warning",
  }
  assert_eq(
    report_schedule_effective_anomaly(true, false, @json.null, existingAnomaly),
    existingAnomaly,
  )
  assert_eq(
    report_schedule_effective_anomaly(true, true, @json.null, existingAnomaly),
    @json.null,
  )
  let existingSpec : Json = { "metrics": [] }
  let existingRow : Json = { "spec": existingSpec }
  assert_eq(
    report_schedule_effective_spec(true, @json.null, existingRow),
    existingSpec,
  )
  assert_eq(
    report_schedule_effective_spec(false, @json.null, existingRow),
    @json.null,
  )
  let explicitSpec : Json = { "metrics": ["order_count"] }
  assert_eq(
    report_schedule_effective_spec(true, explicitSpec, existingRow),
    explicitSpec,
  )
}

///|
/// Explicit dayOfMonth must be a calendar day in 1-28; the historical
/// `0 -> 1` coercion is now only applied to legacy stored rows when the field
/// is omitted from an update.
test "report schedule day of month rejects explicit zero and out-of-range input" {
  assert_eq(report_schedule_resolve_day_of_month(false, false, 0, 1), 1)
  assert_eq(report_schedule_resolve_day_of_month(true, false, 0, 0), 1)
  assert_eq(report_schedule_resolve_day_of_month(true, false, 0, 15), 15)
  assert_eq(report_schedule_resolve_day_of_month(false, true, 28, 1), 28)
  let invalidDays : Array[Int32] = [0, 29, -1]
  for bad in invalidDays {
    assert_eq(
      report_test_error_code(() => {
        ignore(report_schedule_resolve_day_of_month(false, true, bad, 1))
      }),
      "REPORT_SPEC_INVALID",
    )
    assert_eq(
      report_test_error_code(() => {
        ignore(report_schedule_resolve_day_of_month(true, true, bad, 15))
      }),
      "REPORT_SPEC_INVALID",
    )
  }
}

///|
test "report schedule baseline resets only when execution rule changes" {
  let spec : Json = {
    "schemaVersion": "moonbridge.report/v1",
    "name": "异常检查",
    "metrics": [{ "code": "order_count", "aggregation": "COUNT" }],
  }
  let anomaly : Json = {
    "metric": "order_count",
    "comparator": "CHANGE_PCT_ABOVE",
    "threshold": 10,
    "severity": "warning",
  }
  let existing : Json = {
    "kind": "ANOMALY",
    "template_id": "tpl-a",
    "spec": spec,
    "anomaly": anomaly,
  }
  // Metadata-only edits keep the per-recipient baselines.
  assert_false(
    report_schedule_baseline_reset(existing, "ANOMALY", "tpl-a", spec, anomaly),
  )
  // Kind, template binding, execution spec or anomaly rule changes reset them.
  assert_true(
    report_schedule_baseline_reset(existing, "SCHEDULE", "tpl-a", spec, anomaly),
  )
  assert_true(
    report_schedule_baseline_reset(existing, "ANOMALY", "tpl-b", spec, anomaly),
  )
  let changedSpec : Json = {
    "schemaVersion": "moonbridge.report/v1",
    "name": "异常检查",
    "metrics": [{ "code": "order_amount", "aggregation": "SUM" }],
  }
  assert_true(
    report_schedule_baseline_reset(existing, "ANOMALY", "tpl-a", changedSpec, anomaly),
  )
  assert_true(
    report_schedule_baseline_reset(
      existing,
      "ANOMALY",
      "tpl-a",
      spec,
      join(anomaly, { "threshold": 20 }),
    ),
  )
  assert_true(
    report_schedule_baseline_reset(
      existing,
      "ANOMALY",
      "tpl-a",
      spec,
      join(anomaly, { "comparator": "CHANGE_PCT_BELOW" }),
    ),
  )
  assert_true(
    report_schedule_baseline_reset(
      existing,
      "ANOMALY",
      "tpl-a",
      spec,
      join(anomaly, { "severity": "critical" }),
    ),
  )
  // Stored `{}` and request `null` both mean no anomaly rule.
  let plain : Json = {
    "kind": "SCHEDULE",
    "template_id": "",
    "spec": spec,
    "anomaly": {},
  }
  assert_false(report_schedule_baseline_reset(plain, "SCHEDULE", "", spec, @json.null))
  assert_true(
    report_schedule_baseline_reset(plain, "SCHEDULE", "", spec, anomaly),
  )
  // A legacy rule missing severity defaults to warning and stays comparable.
  let legacy : Json = {
    "kind": "ANOMALY",
    "template_id": "tpl-a",
    "spec": spec,
    "anomaly": {
      "metric": "order_count",
      "comparator": "CHANGE_PCT_ABOVE",
      "threshold": 10,
    },
  }
  assert_false(
    report_schedule_baseline_reset(legacy, "ANOMALY", "tpl-a", spec, anomaly),
  )
}
///|
test "report run read and export paths map terminal job sync states" {
  assert_true(report_run_sync_required("QUEUED", "job-1"))
  assert_true(report_run_sync_required("RUNNING", "job-1"))
  assert_false(report_run_sync_required("QUEUED", ""))
  assert_false(report_run_sync_required("RUNNING", ""))
  for state in [
    "COMPLETED", "PARTIAL", "FAILED", "CANCELLED", "PERMISSION_DENIED",
    "EXPIRED", "NEEDS_INPUT",
  ] {
    assert_false(report_run_sync_required(state, "job-1"))
  }
  assert_eq(report_run_not_ready_code("EXPIRED"), "REPORT_EXPIRED")
  assert_eq(
    report_run_not_ready_code("FAILED"),
    "REPORT_EXECUTION_FAILED",
  )
  assert_eq(report_run_not_ready_code("CANCELLED"), "REPORT_CANCELLED")
  assert_eq(
    report_run_not_ready_code("PERMISSION_DENIED"),
    "REPORT_PERMISSION_CHANGED",
  )
  for state in ["QUEUED", "RUNNING", "NEEDS_INPUT", "DRAFT", ""] {
    assert_eq(report_run_not_ready_code(state), "REPORT_RUN_NOT_READY")
  }
  for code in [
    "REPORT_EXPIRED", "REPORT_EXECUTION_FAILED", "REPORT_CANCELLED",
    "REPORT_PERMISSION_CHANGED", "REPORT_RUN_NOT_READY",
  ] {
    assert_true(!report_error_message_for(code).is_empty())
  }
}
///|
test "report run list paths batch sync terminal job states" {
  let sql = report_run_batch_sync_sql()
  assert_true(sql.contains("r.state in ('QUEUED','RUNNING')"))
  assert_true(
    sql.contains("j.state in ('INVALIDATED','EXPIRED','CANCELLED','FAILED')"),
  )
  assert_true(sql.contains("r.job_id=j.id"))
  assert_true(sql.contains("when 'INVALIDATED' then 'PERMISSION_DENIED'"))
  assert_true(sql.contains("when 'EXPIRED' then 'PERMISSION_DENIED'"))
  assert_true(sql.contains("when 'CANCELLED' then 'CANCELLED'"))
  assert_true(sql.contains("when 'FAILED' then 'FAILED'"))
  assert_true(sql.contains("'REPORT_PERMISSION_CHANGED'"))
  assert_true(sql.contains("'REPORT_CANCELLED'"))
  assert_true(sql.contains("'REPORT_EXECUTION_FAILED'"))
  assert_true(sql.contains("completed_at=coalesce(r.completed_at,now())"))
  let messages = report_run_batch_sync_messages()
  assert_eq(
    s(messages, "syncPermissionDeniedMessage"),
    report_error_message_for("REPORT_PERMISSION_CHANGED"),
  )
  assert_eq(
    s(messages, "syncCancelledMessage"),
    report_error_message_for("REPORT_CANCELLED"),
  )
  assert_eq(
    s(messages, "syncFailedMessage"),
    report_error_message_for("REPORT_EXECUTION_FAILED"),
  )
  assert_true(!s(messages, "syncFailedMessage").is_empty())
}

///|
test "report terminal failure runs keep trigger and schedule linkage" {
  let scheduled = report_terminal_run_links(
    "SCHEDULE",
    "11111111-1111-1111-1111-111111111111",
    "",
  )
  assert_eq(s(scheduled, "trigger"), "SCHEDULE")
  assert_eq(
    s(scheduled, "scheduleId"),
    "11111111-1111-1111-1111-111111111111",
  )
  assert_eq(s(scheduled, "reportId"), "")
  assert_eq(s(report_terminal_run_links("TEMPLATE", "", ""), "trigger"), "TEMPLATE")
  assert_eq(s(report_terminal_run_links("ASSISTANT", "", ""), "trigger"), "ASSISTANT")
  assert_eq(s(report_terminal_run_links("PREVIEW", "", ""), "trigger"), "PREVIEW")
  assert_eq(s(report_terminal_run_links("", "", ""), "trigger"), "USER")
  let linked = report_terminal_run_links(
    "USER",
    "",
    "22222222-2222-2222-2222-222222222222",
  )
  assert_eq(s(linked, "reportId"), "22222222-2222-2222-2222-222222222222")
}
///|
test "report schedule failure notifications map task kind and reason" {
  assert_eq(report_schedule_failure_kind("ANOMALY"), "ANOMALY")
  assert_eq(report_schedule_failure_kind("SCHEDULE"), "SCHEDULE")
  assert_eq(report_schedule_failure_kind(""), "SCHEDULE")
  assert_eq(report_schedule_failure_code(""), "REPORT_EXECUTION_FAILED")
  assert_eq(
    report_schedule_failure_code("REPORT_TEMPLATE_FORBIDDEN"),
    "REPORT_TEMPLATE_FORBIDDEN",
  )
  assert_eq(report_schedule_failure_title("ANOMALY"), "异常检查未完成")
  assert_eq(report_schedule_failure_title("SCHEDULE"), "定时报表未完成")
  let content = report_schedule_failure_content(
    "销售月度异常检查",
    "ANOMALY",
    "REPORT_SCHEDULE_DENIED",
  )
  assert_true(content.contains("销售月度异常检查"))
  assert_true(content.contains("异常检查"))
  assert_true(
    content.contains(report_error_message_for("REPORT_SCHEDULE_DENIED")),
  )
  let fallback = report_schedule_failure_content("销售定时月报", "SCHEDULE", "")
  assert_true(fallback.contains("定时报表"))
  assert_true(
    fallback.contains(report_error_message_for("REPORT_EXECUTION_FAILED")),
  )
  let payload = report_schedule_failure_payload("sched-1", "run-1", "")
  assert_eq(s(payload, "scheduleId"), "sched-1")
  assert_eq(s(payload, "runId"), "run-1")
  assert_eq(s(payload, "status"), "FAILED")
  assert_eq(s(payload, "errorCode"), "REPORT_EXECUTION_FAILED")
  assert_true(!s(payload, "errorMessage").is_empty())
}

///|
test "report planner ranking uses explicit dimension and keeps axes declared" {
  let month : Json = {
    "code": "order_month",
    "label": "月份",
    "transform": "MONTH",
  }
  let owner : Json = { "code": "owner", "label": "业务员", "transform": "" }
  let supplier : Json = { "code": "supplier", "label": "供应商", "transform": "" }
  let ranked = report_planner_rank_dimension(
    [month, supplier],
    ["order_month"],
    "customer",
    "owner",
    "supplier",
  )
  assert_eq(ranked, "supplier")
  let dimensions = ["order_month"]
  report_planner_include_dimension(dimensions, ranked)
  assert_eq(dimensions, ["order_month", "supplier"])
  let ownerRanked = report_planner_rank_dimension(
    [month, owner],
    ["order_month"],
    "customer",
    "owner",
    "supplier",
  )
  assert_eq(ownerRanked, "owner")
  // Explicit non-month dimension wins over the implicit customer fallback.
  assert_eq(
    report_planner_rank_dimension(
      [owner],
      ["owner"],
      "customer",
      "owner",
      "supplier",
    ),
    "owner",
  )
  // Trend-only requests fall back to the Agent's customer dimension and add it
  // to the declared dimensions so the BAR axis is valid.
  let trendOnlyDimensions = ["order_month"]
  let fallback = report_planner_rank_dimension(
    [month],
    trendOnlyDimensions,
    "customer",
    "owner",
    "supplier",
  )
  assert_eq(fallback, "customer")
  report_planner_include_dimension(trendOnlyDimensions, fallback)
  assert_eq(trendOnlyDimensions, ["order_month", "customer"])
  // Without any candidate dimension no axis is emitted and inclusion is a no-op.
  let emptyDimensions : Array[String] = []
  let none = report_planner_rank_dimension([], emptyDimensions, "", "", "")
  assert_eq(none, "")
  report_planner_include_dimension(emptyDimensions, none)
  assert_eq(emptyDimensions, [])
  // A month-only Agent still gets a valid axis from the resolved dimensions.
  assert_eq(
    report_planner_rank_dimension([month], ["order_month"], "", "", ""),
    "order_month",
  )
}

///|
test "report previous month variable validates and resolves with every whitelisted name" {
  assert_true(report_variables.contains("previousMonthStart"))
  let spec = join(report_test_valid_spec(), {
    "filters": [
      {
        "field": "orderedAt",
        "operator": "BETWEEN",
        "value": ["{{previousMonthStart}}", "{{currentMonthStart}}"],
      },
    ],
  })
  report_validate_spec_shape(spec)
  let actor : Json = { "subject": "sales", "department": "sales-east" }
  let ctx : Json = {
    "currentDate": "2026-12-27",
    "currentYear": "2026",
    "currentMonth": "2026-12",
    "currentYearStart": "2026-01-01T00:00:00+08:00",
    "currentYearEnd": "2027-01-01T00:00:00+08:00",
    "currentMonthStart": "2026-12-01T00:00:00+08:00",
    "currentMonthEnd": "2027-01-01T00:00:00+08:00",
    "nextMonthStart": "2027-01-01T00:00:00+08:00",
    "previousMonthStart": "2026-11-01T00:00:00+08:00",
    "previousYearStart": "2025-01-01T00:00:00+08:00",
    "previousYearEnd": "2026-01-01T00:00:00+08:00",
  }
  assert_eq(
    report_resolve_variables(
      "{{previousMonthStart}}/{{currentMonthStart}}",
      actor,
      ctx,
      [],
    ),
    "2026-11-01T00:00:00+08:00/2026-12-01T00:00:00+08:00",
  )
  // Every whitelisted variable must have a matching server-side resolver and
  // must be advertised to the model planner.
  let hint = report_planner_variable_hint()
  for name in report_variables {
    let rendered = report_resolve_variables("{{" + name + "}}", actor, ctx, ["sub-1"])
    assert_false(rendered.contains("{{"))
    assert_true(!rendered.is_empty())
    assert_true(hint.contains("{{" + name + "}}"))
  }
}

///|
test "report planner never selects non-groupable dimensions" {
  let nonGroupable : Json = {
    "code": "customer_note",
    "label": "客户",
    "transform": "",
    "permissionScope": "sales.customer_month",
    "groupable": false,
  }
  let groupable : Json = {
    "code": "customer",
    "label": "客户",
    "transform": "",
    "permissionScope": "sales.customer_month",
  }
  assert_false(report_dimension_groupable(nonGroupable))
  assert_true(report_dimension_groupable(groupable))
  // Absent `groupable` keeps the historical default (groupable).
  assert_true(report_dimension_groupable({ "code": "month", "transform": "MONTH" }))
  // A non-groupable dimension never matches a question, even by exact label,
  // so it cannot score an Agent or enter `ReportSpec.dimensions`.
  assert_false(report_dimension_matches_question(nonGroupable, "按客户查看"))
  assert_true(report_dimension_matches_question(groupable, "按客户查看"))
  // Trend and ranking helpers skip them and fall back to a groupable one.
  let month : Json = { "code": "order_month", "transform": "MONTH" }
  let nonGroupableMonth : Json = {
    "code": "placed_month",
    "transform": "MONTH",
    "groupable": false,
  }
  assert_eq(report_dimension_code_by([nonGroupable, groupable], "customer"), "customer")
  assert_eq(report_dimension_code_by([nonGroupable], "customer"), "")
  assert_eq(
    report_dimension_code_by([nonGroupableMonth, month], "month"),
    "order_month",
  )
  assert_eq(report_dimension_code_by([nonGroupableMonth], "month"), "")
  let usable = report_planner_groupable_dimensions([nonGroupable, groupable])
  assert_eq(usable.length(), 1)
  assert_eq(s(usable[0], "code"), "customer")
  // The model hint lists only dimensions the resolver can accept.
  let agent : Json = {
    "agentId": "sales-agent",
    "name": "销售分析",
    "entities": [],
    "metrics": [
      { "code": "order_count", "label": "订单量", "aggregation": "COUNT" },
    ],
    "dimensions": [nonGroupable, groupable],
    "filters": [],
    "defaultDataScope": "CURRENT_USER",
    "allowedDataScopes": ["CURRENT_USER"],
  }
  let hinted = arr(get(report_model_agent_hint(agent), "dimensions"))
  assert_eq(hinted.length(), 1)
  assert_eq(s(hinted[0], "code"), "customer")
  assert_true(get(hinted[0], "groupable") == @json.null)
}

///|
test "report planner only emits filters within declared operator whitelists" {
  let anyOperator : Json = { "field": "orderedAt", "dataType": "date" }
  let betweenAndGte : Json = {
    "field": "orderedAt",
    "dataType": "date",
    "operators": ["BETWEEN", "GTE"],
  }
  let equalityOnly : Json = {
    "field": "orderedAt",
    "dataType": "date",
    "operators": ["EQ"],
  }
  let singleOperator : Json = {
    "field": "placedAt",
    "dataType": "date",
    "operator": "BETWEEN",
  }
  assert_true(report_filter_allows_operator(anyOperator, "BETWEEN"))
  assert_true(report_filter_allows_operator(betweenAndGte, "BETWEEN"))
  assert_false(report_filter_allows_operator(betweenAndGte, "IN"))
  assert_true(report_filter_allows_operator(equalityOnly, "EQ"))
  assert_false(report_filter_allows_operator(equalityOnly, "BETWEEN"))
  assert_true(report_filter_allows_operator(singleOperator, "BETWEEN"))
  assert_false(report_filter_allows_operator(singleOperator, "IN"))
  let metric : Json = { "code": "order_count", "timeField": "placedAt" }
  // A time filter that cannot express BETWEEN is never picked for the
  // planner's range filter; the next compatible time filter is used and no
  // filter is emitted when none supports BETWEEN.
  let picked = report_pick_time_filter([equalityOnly, betweenAndGte], metric)
  assert_eq(s(picked, "field"), "orderedAt")
  assert_eq(report_filter_operators(picked), ["BETWEEN", "GTE"])
  assert_eq(report_pick_time_filter([equalityOnly], metric), @json.null)
  // Source-field preference still applies among BETWEEN-capable filters.
  let preferred : Json = {
    "field": "placedAt",
    "dataType": "date",
    "operators": ["BETWEEN"],
    "sourceFields": { "order": "placedAt" },
  }
  assert_eq(
    s(report_pick_time_filter([betweenAndGte, preferred], metric), "field"),
    "placedAt",
  )
  // EQ/IN clauses only attach a capability filter that declares the operator.
  let capabilityFilters : Array[Json] = [
    { "field": "state", "operators": ["EQ"] },
    { "field": "customerId", "operators": ["EQ", "IN"] },
  ]
  assert_eq(report_planner_filter_for(capabilityFilters, "state", "IN"), @json.null)
  assert_eq(
    s(report_planner_filter_for(capabilityFilters, "customerId", "EQ"), "field"),
    "customerId",
  )
  assert_eq(report_planner_filter_for(capabilityFilters, "supplierId", "EQ"), @json.null)
}

///|
test "report multi-source detail projection stays scoped to primary metric source" {
  let orderMetric : Json = {
    "code": "order_count",
    "label": "订单量",
    "aggregation": "COUNT",
    "field": "orderId",
  }
  let amountMetric : Json = {
    "code": "amount_total",
    "label": "订单金额",
    "aggregation": "SUM",
    "field": "amount",
  }
  let costMetric : Json = {
    "code": "cost_total",
    "label": "成本合计",
    "aggregation": "SUM",
    "field": "cost",
  }
  let orderCapability : Json = {
    "enabled": true,
    "fields": ["orderId", "amount"],
    "entities": [
      {
        "code": "order",
        "interfaceId": "demo.orders",
        "fields": ["orderId", "amount", "ownerId", "department"],
        "ownerField": "ownerId",
        "departmentField": "department",
      },
    ],
    "metrics": [],
    "dimensions": [],
    "filters": [],
  }
  let costCapability : Json = {
    "enabled": true,
    "fields": ["cost", "internalCost"],
    "entities": [
      {
        "code": "cost",
        "interfaceId": "demo.costs",
        "fields": ["cost", "internalCost"],
      },
    ],
    "metrics": [],
    "dimensions": [],
    "filters": [],
  }
  let primary : Json = {
    "code": "order_count",
    "aggregation": "COUNT",
    "metric": orderMetric,
    "agentId": "agent-orders",
    "interfaceId": "demo.orders",
    "entity": { "code": "order", "interfaceId": "demo.orders" },
    "reportCapability": orderCapability,
  }
  let sameSource : Json = {
    "code": "amount_total",
    "aggregation": "SUM",
    "metric": amountMetric,
    "agentId": "agent-orders",
    "interfaceId": "demo.orders",
    "entity": { "code": "order", "interfaceId": "demo.orders" },
    "reportCapability": orderCapability,
  }
  let otherSource : Json = {
    "code": "cost_total",
    "aggregation": "SUM",
    "metric": costMetric,
    "agentId": "agent-costs",
    "interfaceId": "demo.costs",
    "entity": { "code": "cost", "interfaceId": "demo.costs" },
    "reportCapability": costCapability,
  }
  assert_true(
    report_metric_source_key(primary) == report_metric_source_key(sameSource),
  )
  assert_true(
    report_metric_source_key(primary) != report_metric_source_key(otherSource),
  )
  let unionFields = ["orderId", "amount", "cost", "internalCost"]
  let context : Json = {
    "dimensions": [],
    "metrics": [primary, sameSource, otherSource],
    "allowedFields": unionFields,
  }
  let spec : Json = {
    "dimensions": [],
    "visualizations": [
      {
        "type": "TABLE",
        "columns": [
          "orderId", "amount", "cost", "internalCost", "order_count",
          "amount_total", "cost_total",
        ],
      },
    ],
  }
  let rows : Array[Json] = [
    {
      "orderId": "O1",
      "amount": 120,
      "ownerId": "sales",
      "department": "sales-east",
      "cost": 999,
      "internalCost": "confidential",
    },
  ]
  let projected = report_project_detail_rows(
    rows,
    spec,
    context,
    primary,
    unionFields,
  )
  assert_eq(projected.length(), 1)
  assert_eq(s(projected[0], "orderId"), "O1")
  assert_eq(n(projected[0], "amount"), 120)
  assert_true(get(projected[0], "order_count") == @json.null)
  assert_true(get(projected[0], "amount_total") == @json.null)
  // A metric declared by another Agent is never evaluated against the primary
  // source's rows, even when the row happens to contain a field of that name.
  assert_true(get(projected[0], "cost_total") == @json.null)
  // Raw fields declared only by another Agent are not projected either.
  assert_true(get(projected[0], "cost") == @json.null)
  assert_true(get(projected[0], "internalCost") == @json.null)
  let schema = arr(report_dataset_schema(projected, context))
  let keys : Array[String] = schema.map(item => s(item, "key"))
  assert_true(keys.contains("orderId"))
  assert_true(keys.contains("amount"))
  assert_false(keys.contains("order_count"))
  assert_false(keys.contains("amount_total"))
  assert_false(keys.contains("cost"))
  assert_false(keys.contains("internalCost"))
  assert_false(keys.contains("cost_total"))
}

///|
test "report same-agent sibling entity fields stay out of primary detail projection" {
  let capability : Json = {
    "enabled": true,
    "fields": ["orderId"],
    "entities": [
      {
        "code": "order",
        "interfaceId": "demo.orders",
        "fields": ["orderId", "amount", "ownerId", "department"],
        "ownerField": "ownerId",
        "departmentField": "department",
      },
      {
        "code": "customer",
        "interfaceId": "demo.customers",
        "fields": ["customerSecret", "customerName"],
        "ownerField": "customerOwner",
        "departmentField": "customerDepartment",
      },
    ],
    "metrics": [],
    "dimensions": [],
    "filters": [
      { "field": "orderedAt", "sourceFields": { "customer": "customerSecret" } },
      { "field": "orderStatus", "sourceFields": { "order": "state" } },
    ],
  }
  let metric : Json = {
    "code": "order_count",
    "label": "订单量",
    "aggregation": "COUNT",
    "field": "orderId",
  }
  let primary : Json = {
    "code": "order_count",
    "aggregation": "COUNT",
    "metric": metric,
    "agentId": "agent-orders",
    "interfaceId": "demo.orders",
    "entity": { "code": "order", "interfaceId": "demo.orders" },
    "reportCapability": capability,
  }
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
        "code": "customer_segment",
        "dimension": {
          "code": "customer_segment",
          "label": "客户分层",
          "sourceField": "customerSecret",
          "agentId": "agent-orders",
          "entityCode": "customer",
        },
      },
    ],
    "metrics": [primary],
    "allowedFields": [
      "orderId", "amount", "state", "placedAt", "customerSecret",
      "customerName", "customerOwner", "customerDepartment",
    ],
  }
  let spec : Json = {
    "dimensions": ["order_month", "customer_segment"],
    "visualizations": [
      {
        "type": "TABLE",
        "columns": [
          "orderId", "amount", "state", "placedAt", "customerSecret",
          "customerName", "customerOwner", "customerDepartment",
          "order_count",
        ],
      },
    ],
  }
  let rows : Array[Json] = [
    {
      "orderId": "O1",
      "amount": 120,
      "state": "CONFIRMED",
      "placedAt": "2026-11-03T10:00:00+08:00",
      "ownerId": "sales",
      "department": "sales-east",
      "customerSecret": "confidential",
      "customerName": "ACME",
      "customerOwner": "other-owner",
      "customerDepartment": "other-dept",
    },
  ]
  let projected = report_project_detail_rows(
    rows,
    spec,
    context,
    primary,
    strings(get(context, "allowedFields")),
  )
  assert_eq(projected.length(), 1)
  assert_eq(s(projected[0], "orderId"), "O1")
  assert_eq(n(projected[0], "amount"), 120)
  assert_eq(s(projected[0], "state"), "CONFIRMED")
  assert_eq(s(projected[0], "placedAt"), "2026-11-03T10:00:00+08:00")
  assert_eq(s(projected[0], "order_month"), "2026-11")
  assert_true(get(projected[0], "order_count") == @json.null)
  assert_true(get(projected[0], "customerSecret") == @json.null)
  assert_true(get(projected[0], "customerName") == @json.null)
  assert_true(get(projected[0], "customerOwner") == @json.null)
  assert_true(get(projected[0], "customerDepartment") == @json.null)
  assert_true(get(projected[0], "customer_segment") == @json.null)
}
///|
test "report pagination offsets and page counts stay bounded for extreme values" {
  let params = report_query_map("page=2147483647&pageSize=100")
  assert_eq(report_query_int(params, "page", 1), 2147483647)
  assert_eq(report_query_int(params, "pageSize", 20), 100)
  assert_eq(report_page_offset(1, 20), 0)
  assert_eq(report_page_offset(0, 20), 0)
  assert_eq(report_page_offset(-3, 20), 0)
  assert_eq(report_page_offset(2, 20), 20)
  assert_eq(report_page_offset(107374183, 20), 2147483640)
  assert_eq(report_page_offset(107374184, 20), 2147483647)
  assert_eq(report_page_offset(2147483647, 100), 2147483647)
  assert_eq(report_page_count(0, 20), 1)
  assert_eq(report_page_count(5, 2), 3)
  assert_eq(report_page_count(4, 2), 2)
  assert_eq(report_page_count(2147483647, 100), 21474837)
  let items : Array[Json] = [
    { "n": 1 }, { "n": 2 }, { "n": 3 }, { "n": 4 }, { "n": 5 },
  ]
  let secondPage = report_page_items(items, 2, 2)
  assert_eq(secondPage.length(), 2)
  assert_eq(n(secondPage[0], "n"), 3)
  assert_eq(n(secondPage[1], "n"), 4)
  assert_eq(report_page_items(items, 3, 2).length(), 1)
  assert_eq(report_page_items(items, 99, 2).length(), 0)
  assert_eq(report_page_items(items, 2147483647, 100).length(), 0)
  assert_eq(report_page_items(items, 107374184, 20).length(), 0)
  let envelope = report_page_envelope(
    report_page_items(items, 2147483647, 100),
    5,
    2147483647,
    100,
    "items",
  )
  assert_eq(n(envelope, "page"), 2147483647)
  assert_eq(n(envelope, "pageCount"), 1)
  assert_eq(arr(get(envelope, "items")).length(), 0)
}

///|
test "report dataset SQL pages before returning rows without dropping total count" {
  let sql = report_dataset_page_sql()
  assert_true(sql.contains("to_jsonb(d)-'rows'"))
  assert_true(sql.contains("jsonb_array_elements(d.rows) with ordinality"))
  assert_true(sql.contains("limit ($1::jsonb->>'pageSize')::int"))
  assert_true(sql.contains("offset ($1::jsonb->>'offset')::int"))
  assert_true(sql.contains("'totalRows',jsonb_array_length(d.rows)"))
}

///|
test "report comparison metadata SQL excludes detail rows" {
  let sql = report_dataset_metadata_sql()
  assert_true(sql.contains("to_jsonb(d)-'rows'"))
  assert_true(sql.contains("'expired'"))
  assert_false(sql.contains("jsonb_array_elements"))
}
///|
test "report filters compare dates, decimal strings, numbers and text by value domain" {
  let descriptor : Json = { "field": "placedAt" }
  let row : Json = { "placedAt": "2026-11-14T18:30:00+08:00" }
  let early : Json = { "placedAt": "2025-01-01T00:00:00+08:00" }
  assert_true(report_filter_matches(
    row,
    { "field": "placedAt", "operator": "GTE", "value": "2026-11-01" },
    descriptor, {}, "",
  ))
  assert_false(report_filter_matches(
    early,
    { "field": "placedAt", "operator": "GTE", "value": "2026-11-01" },
    descriptor, {}, "",
  ))
  let november : Json = {
    "field": "placedAt",
    "operator": "BETWEEN",
    "value": ["2026-11-01", "2026-12-01"],
  }
  assert_true(report_filter_matches(row, november, descriptor, {}, ""))
  assert_false(report_filter_matches(early, november, descriptor, {}, ""))
  let boundary : Json = { "placedAt": "2026-12-01T00:00:00+08:00" }
  assert_false(report_filter_matches(boundary, november, descriptor, {}, ""))
  let lastSecond : Json = { "placedAt": "2026-11-30T23:59:59+08:00" }
  assert_true(report_filter_matches(lastSecond, november, descriptor, {}, ""))
  // The same instant expressed in UTC matches the +08:00 business boundary.
  let utcInstant : Json = { "placedAt": "2026-10-31T16:00:00Z" }
  assert_true(report_filter_matches(
    utcInstant,
    { "field": "placedAt", "operator": "EQ", "value": "2026-11-01T00:00:00+08:00" },
    descriptor, {}, "",
  ))
  let amount : Json = { "amount": "900.00" }
  let amountDescriptor : Json = { "field": "amount" }
  assert_false(report_filter_matches(
    amount,
    { "field": "amount", "operator": "GT", "value": 1000 },
    amountDescriptor, {}, "",
  ))
  assert_true(report_filter_matches(
    amount,
    { "field": "amount", "operator": "LT", "value": 1000 },
    amountDescriptor, {}, "",
  ))
  assert_true(report_filter_matches(
    amount,
    { "field": "amount", "operator": "GT", "value": "800" },
    amountDescriptor, {}, "",
  ))
  assert_true(report_filter_matches(
    { "amount": "1000.00" },
    { "field": "amount", "operator": "EQ", "value": 1000 },
    amountDescriptor, {}, "",
  ))
  assert_true(report_filter_matches(
    amount,
    { "field": "amount", "operator": "BETWEEN", "value": ["100", "1000"] },
    amountDescriptor, {}, "",
  ))
  assert_false(report_filter_matches(
    { "amount": "2000.00" },
    { "field": "amount", "operator": "BETWEEN", "value": ["100", "1000"] },
    amountDescriptor, {}, "",
  ))
  let codeDescriptor : Json = { "field": "code" }
  assert_true(report_filter_matches(
    { "code": "b" },
    { "field": "code", "operator": "GT", "value": "aa" },
    codeDescriptor, {}, "",
  ))
  assert_false(report_filter_matches(
    { "code": "aa" },
    { "field": "code", "operator": "GT", "value": "b" },
    codeDescriptor, {}, "",
  ))
}

///|
test "report time variables resolve padded tokens consistently with validation" {
  let a : Json = { "subject": "sales", "department": "sales-east" }
  let ctx : Json = {
    "currentYear": "2026",
    "currentYearStart": "2026-01-01T00:00:00+08:00",
    "currentYearEnd": "2027-01-01T00:00:00+08:00",
    "currentMonth": "2026-11",
    "currentMonthStart": "2026-11-01T00:00:00+08:00",
    "currentMonthEnd": "2026-12-01T00:00:00+08:00",
    "nextMonthStart": "2026-12-01T00:00:00+08:00",
    "currentDate": "2026-11-14",
    "previousMonthStart": "2026-10-01T00:00:00+08:00",
    "previousYearStart": "2025-01-01T00:00:00+08:00",
    "previousYearEnd": "2026-01-01T00:00:00+08:00",
  }
  assert_true(report_variables_ok("{{ currentMonthStart }}"))
  assert_eq(
    report_resolve_variables("{{ currentMonthStart }}", a, ctx, []),
    "2026-11-01T00:00:00+08:00",
  )
  assert_eq(
    report_resolve_variables("区间 {{ currentYear }}/{{ currentMonth }}", a, ctx, []),
    "区间 2026/2026-11",
  )
  assert_eq(
    report_resolve_variables("{{ currentDepartment }}:{{ currentUser }}", a, ctx, []),
    "sales-east:sales",
  )
  assert_eq(
    report_resolve_variables("{{ unknown }}", a, ctx, []),
    "{{ unknown }}",
  )
  let resolved = report_resolve_filter_value(
    Json::string("{{ currentMonthStart }}"), "GTE", a, ctx, [],
  )
  assert_eq(str(resolved), "2026-11-01T00:00:00+08:00")
  let subjects = report_resolve_filter_value(
    Json::string("{{ authorizedSubordinates }}"), "IN", a, ctx, ["a", "b"],
  )
  assert_eq(strings(subjects), ["a", "b"])
  let single = report_resolve_filter_value(
    Json::string("{{ authorizedSubordinates }}"), "EQ", a, ctx, ["a", "b"],
  )
  assert_eq(str(single), "sales")
}

///|
test "report capability rejects sensitive source fields and runtime guards never project them" {
  let badDimension : Json = {
    "code": "note",
    "label": "备注",
    "dataType": "string",
    "sourceField": "password_hash",
    "transform": "NONE",
    "permissionScope": "sales.customer_month",
  }
  let badMetric : Json = {
    "code": "order_count",
    "label": "订单量",
    "aggregation": "COUNT",
    "sourceAgentCapability": "order",
    "permissionScope": "sales.customer_month",
    "field": "api_key",
  }
  let badFilter : Json = {
    "field": "orderedAt",
    "label": "业务时间",
    "dataType": "date",
    "operators": ["BETWEEN"],
    "permissionScope": "sales.customer_month",
    "sourceFields": { "order": "connection_string" },
  }
  let variants : Array[Json] = [
    join(report_test_capability(), { "dimensions": [badDimension] }),
    join(report_test_capability(), { "metrics": [badMetric] }),
    join(report_test_capability(), { "filters": [badFilter] }),
  ]
  for variant in variants {
    let rejected = try {
      ignore(report_validate_agent_capability(variant))
      false
    } catch {
      Reject(_, code) => code == "REPORT_AGENT_CAPABILITY_INVALID"
      _ => false
    }
    assert_true(rejected)
  }
  let dimension : Json = { "code": "note", "sourceField": "password_hash" }
  assert_eq(
    report_dimension_value({ "password_hash": "$2b$12$hash" }, dimension, {}, ""),
    "",
  )
  let metric : Json = { "code": "total", "aggregation": "SUM", "field": "api_key" }
  assert_eq(report_metric_value({ "api_key": 42 }, metric), 0.0)
  assert_eq(
    report_metric_value(
      { "netRevenue": "100", "secretCost": "10" },
      { "code": "margin", "aggregation": "SUM", "expression": { "op": "SUBTRACT", "left": "netRevenue", "right": "secretCost" } },
    ),
    0.0,
  )
  assert_false(report_filter_matches(
    { "api_key": "abc" },
    { "field": "api_key", "operator": "EQ", "value": "abc" },
    { "field": "api_key" }, {}, "",
  ))
}
///|
test "report schedule save keeps frozen template snapshot on metadata-only edits" {
  let template : Json = {
    "id": "tpl-a",
    "status": "ACTIVE",
    "name": "monthly-analysis-v2",
    "version": 2,
    "spec": { "name": "v2-spec" },
  }
  let existing : Json = {
    "template_id": "tpl-a",
    "template_version": 1,
    "template_name": "monthly-analysis-v1",
    "spec": { "name": "v1-spec" },
  }
  let frozenSpec : Json = { "name": "v1-spec" }
  let saved : Json = {
    "template_id": "tpl-a",
    "template_version": 1,
    "template_name": "monthly-analysis-v1",
    "spec": { "name": "v1-spec" },
  }
  // Creating a new schedule snapshots the current template metadata.
  let (createVersion, createName) = report_schedule_save_template_meta(
    false, existing, "tpl-a", frozenSpec, @json.null, template,
  )
  assert_eq(createVersion, 2)
  assert_eq(createName, "monthly-analysis-v2")
  // Creating from a saved report keeps that report's frozen snapshot.
  let (savedVersion, savedName) = report_schedule_save_template_meta(
    false, @json.null, "tpl-a", frozenSpec, saved, template,
  )
  assert_eq(savedVersion, 1)
  assert_eq(savedName, "monthly-analysis-v1")
  // An explicit spec that differs from the saved report's spec pairs with the
  // current template metadata instead of the saved report's frozen version.
  let (overrideVersion, overrideName) = report_schedule_save_template_meta(
    false, @json.null, "tpl-a", { "name": "v2-spec" }, saved, template,
  )
  assert_eq(overrideVersion, 2)
  assert_eq(overrideName, "monthly-analysis-v2")
  // A legacy saved report without a stored spec cannot claim the frozen meta.
  let savedWithoutSpec : Json = {
    "template_id": "tpl-a",
    "template_version": 1,
    "template_name": "monthly-analysis-v1",
  }
  let (legacySavedVersion, legacySavedName) = report_schedule_save_template_meta(
    false, @json.null, "tpl-a", frozenSpec, savedWithoutSpec, template,
  )
  assert_eq(legacySavedVersion, 2)
  assert_eq(legacySavedName, "monthly-analysis-v2")
  // A metadata-only edit keeps the schedule's own frozen snapshot so the stored
  // template metadata never drifts from the frozen spec it was paired with.
  let (editVersion, editName) = report_schedule_save_template_meta(
    true, existing, "tpl-a", frozenSpec, @json.null, template,
  )
  assert_eq(editVersion, 1)
  assert_eq(editName, "monthly-analysis-v1")
  // Rewriting the spec refreshes metadata to the current template.
  let rewrittenSpec : Json = { "name": "v2-spec" }
  let (rewriteVersion, rewriteName) = report_schedule_save_template_meta(
    true, existing, "tpl-a", rewrittenSpec, @json.null, template,
  )
  assert_eq(rewriteVersion, 2)
  assert_eq(rewriteName, "monthly-analysis-v2")
  // Rebinding to another template also refreshes to that template's metadata.
  let other : Json = { "status": "ACTIVE", "name": "finance-v3", "version": 3 }
  let (rebindVersion, rebindName) = report_schedule_save_template_meta(
    true, existing, "tpl-b", frozenSpec, @json.null, other,
  )
  assert_eq(rebindVersion, 3)
  assert_eq(rebindName, "finance-v3")
  // Legacy rows without a stored snapshot fall back to the current template.
  let legacy : Json = {
    "template_id": "tpl-a",
    "template_version": 0,
    "template_name": "",
    "spec": frozenSpec,
  }
  let (legacyVersion, legacyName) = report_schedule_save_template_meta(
    true, legacy, "tpl-a", frozenSpec, @json.null, template,
  )
  assert_eq(legacyVersion, 2)
  assert_eq(legacyName, "monthly-analysis-v2")
  // Unbound schedules never carry template metadata.
  let (unboundVersion, unboundName) = report_schedule_save_template_meta(
    true, existing, "", frozenSpec, @json.null, @json.null,
  )
  assert_eq(unboundVersion, 0)
  assert_eq(unboundName, "")
}

///|
test "report run owner check gates cross-owner job sync writes" {
  let owner : Json = { "subject": "sales", "department": "sales-east" }
  let peer : Json = { "subject": "admin", "department": "sales-east" }
  let otherDept : Json = { "subject": "sales", "department": "finance-only" }
  let run_ : Json = { "requested_by": "sales", "department": "sales-east" }
  assert_true(report_run_owner_matches(owner, run_))
  assert_false(report_run_owner_matches(peer, run_))
  assert_false(report_run_owner_matches(otherDept, run_))
  let anonymousRun : Json = { "requested_by": "", "department": "" }
  assert_false(report_run_owner_matches(owner, anonymousRun))
}

///|
test "report template summary hides spec unless the caller can view" {
  assert_true(report_template_summary_exposes_spec(["VIEW", "USE"]))
  assert_true(report_template_summary_exposes_spec(["VIEW"]))
  assert_false(report_template_summary_exposes_spec(["USE"]))
  assert_false(report_template_summary_exposes_spec(["USE", "COPY"]))
  assert_false(report_template_summary_exposes_spec([]))
}

///|
test "report notification subscription requires an explicit boolean state" {
  assert_true(report_notification_subscription_enabled({ "enabled": true }))
  assert_false(report_notification_subscription_enabled({ "enabled": false }))
  let missing : Json = { "scheduleId": "x" }
  assert_eq(
    report_test_error_code(() => ignore(report_notification_subscription_enabled(missing))),
    "REPORT_SUBSCRIPTION_INVALID",
  )
  assert_eq(
    report_test_error_code(() => ignore(report_notification_subscription_enabled({ "enabled": "false" }))),
    "REPORT_SUBSCRIPTION_INVALID",
  )
  assert_eq(
    report_test_error_code(() => ignore(report_notification_subscription_enabled({ "enabled": @json.null }))),
    "REPORT_SUBSCRIPTION_INVALID",
  )
}

///|
test "report notification read all stays scoped to the current recipient" {
  let sql = report_notification_read_all_sql()
  assert_true(sql.contains("binding=($1::jsonb->>'binding')::uuid"))
  assert_true(sql.contains("department=$1::jsonb->>'department'"))
  assert_true(sql.contains("status='UNREAD'"))
  assert_true(sql.contains("read_at=coalesce(read_at,now())"))
}

///|
test "report notification single read returns its scoped update in one statement" {
  let sql = report_notification_read_sql()
  assert_true(sql.contains("returning to_jsonb(id)"))
  assert_true(sql.contains("binding=($1::jsonb->>'binding')::uuid"))
  assert_true(sql.contains("department=$1::jsonb->>'department'"))
  assert_false(sql.contains("select to_jsonb(exists"))
}
///|
test "report schedule metadata edits keep working after template becomes unusable" {
  let spec : Json = { "metrics": [] }
  let existing : Json = {
    "template_id": "tpl-a",
    "spec": spec,
    "enabled": true,
  }
  // Creating or changing the execution configuration still requires a usable
  // template (ACTIVE + USE performed by the caller after this helper returns).
  assert_true(
    report_schedule_requires_template_usable(false, @json.null, "tpl-a", spec, true),
  )
  assert_true(
    report_schedule_requires_template_usable(true, existing, "tpl-b", spec, true),
  )
  assert_true(
    report_schedule_requires_template_usable(
      true,
      existing,
      "tpl-a",
      { "metrics": [{ "code": "order_count" }] },
      true,
    ),
  )
  // Metadata-only edits (rename, recipients, cadence) keep working while the
  // schedule stays enabled and the frozen spec/template binding is unchanged.
  assert_false(
    report_schedule_requires_template_usable(true, existing, "tpl-a", spec, true),
  )
  // Disabling is always allowed; turning a disabled schedule back on is gated.
  let disabled = join(existing, { "enabled": false })
  assert_false(
    report_schedule_requires_template_usable(true, disabled, "tpl-a", spec, false),
  )
  assert_true(
    report_schedule_requires_template_usable(true, disabled, "tpl-a", spec, true),
  )
}

///|
test "report read paths persist expiry transitions only for the owner" {
  let caller : Json = { "subject": "sales", "department": "sales-east" }
  let owned : Json = {
    "requested_by": "sales",
    "department": "sales-east",
  }
  assert_true(report_run_owner_matches(caller, owned))
  assert_false(
    report_run_owner_matches(caller, join(owned, { "requested_by": "admin" })),
  )
  assert_false(
    report_run_owner_matches(caller, join(owned, { "department": "finance-only" })),
  )
  assert_true(report_export_owner_matches(caller, owned))
  assert_false(
    report_export_owner_matches(caller, join(owned, { "requested_by": "admin" })),
  )
  assert_false(
    report_export_owner_matches(caller, join(owned, { "department": "finance-only" })),
  )
}

///|
test "report run list reports effective expired state like run detail" {
  assert_eq(report_run_effective_state("COMPLETED", true), "EXPIRED")
  assert_eq(report_run_effective_state("PARTIAL", true), "EXPIRED")
  assert_eq(report_run_effective_state("COMPLETED", false), "COMPLETED")
  assert_eq(report_run_effective_state("PARTIAL", false), "PARTIAL")
  assert_eq(report_run_effective_state("EXPIRED", false), "EXPIRED")
  assert_eq(report_run_effective_state("FAILED", true), "FAILED")
  assert_eq(report_run_effective_state("RUNNING", true), "RUNNING")
  let stateSql = report_run_effective_state_sql()
  assert_true(stateSql.contains("r.state='EXPIRED'"))
  assert_true(stateSql.contains("r.state in ('COMPLETED','PARTIAL')"))
  assert_true(stateSql.contains("expires_at<=now()"))
  assert_true(stateSql.contains("from bridge.report_datasets"))
  let predicate = report_run_list_predicate()
  assert_true(predicate.contains(stateSql))
  assert_true(predicate.contains("($1::jsonb->>'state'='' or ("))
  assert_true(predicate.contains(")=$1::jsonb->>'state')"))
  let stored : Json = { "id": "run-1", "state": "COMPLETED" }
  assert_eq(s(report_run_summary(stored), "state"), "COMPLETED")
  let effective = join(stored, { "__effective_state": "EXPIRED" })
  let summary = report_run_summary(effective)
  assert_eq(s(summary, "state"), "EXPIRED")
  assert_eq(s(summary, "status"), "EXPIRED")
}

///|
test "report metrics aggregate effective run state" {
  let sql = report_metrics_summary_sql()
  // The summary must reuse the same effective-state expression as the run list
  // and detail view so expired-but-unswept runs are never counted as completed.
  assert_true(sql.contains(report_run_effective_state_sql()))
  assert_true(sql.contains("as effective_state"))
  assert_true(sql.contains("filter(where effective_state='COMPLETED') as completed"))
  assert_true(sql.contains("filter(where effective_state='PARTIAL') as partial"))
  assert_true(sql.contains("filter(where effective_state='EXPIRED') as expired"))
  assert_true(sql.contains("filter(where effective_state='FAILED') as failed"))
  assert_true(sql.contains("filter(where effective_state='PERMISSION_DENIED') as denied"))
  assert_false(sql.contains("filter(where state='COMPLETED')"))
  assert_true(sql.contains("from bridge.report_runs r where r.department=$1::jsonb->>'department'"))
}

///|
test "report run effective state projects terminal jobs read-only" {
  assert_eq(report_run_effective_job_state("QUEUED", "FAILED"), "FAILED")
  assert_eq(report_run_effective_job_state("RUNNING", "CANCELLED"), "CANCELLED")
  assert_eq(
    report_run_effective_job_state("QUEUED", "INVALIDATED"),
    "PERMISSION_DENIED",
  )
  assert_eq(
    report_run_effective_job_state("RUNNING", "EXPIRED"),
    "PERMISSION_DENIED",
  )
  assert_eq(report_run_effective_job_state("QUEUED", "RUNNING"), "QUEUED")
  assert_eq(report_run_effective_job_state("RUNNING", ""), "RUNNING")
  assert_eq(report_run_effective_job_state("COMPLETED", "FAILED"), "COMPLETED")
  assert_eq(report_run_effective_job_state("FAILED", "CANCELLED"), "FAILED")
  let stateSql = report_run_effective_state_sql()
  assert_true(stateSql.contains("r.state in ('QUEUED','RUNNING')"))
  assert_true(stateSql.contains("from bridge.resources j"))
  assert_true(stateSql.contains("j.id=r.job_id"))
  assert_true(stateSql.contains("when 'INVALIDATED' then 'PERMISSION_DENIED'"))
  assert_true(stateSql.contains("when 'CANCELLED' then 'CANCELLED'"))
  assert_true(stateSql.contains("when 'FAILED' then 'FAILED'"))
  let run_ : Json = {
    "state": "QUEUED",
    "job_id": "11111111-1111-1111-1111-111111111111",
    "error_code": "",
    "error_message": "",
  }
  let job : Json = { "state": "FAILED" }
  let projected = report_run_projected_job_state(run_, job)
  assert_eq(s(projected, "state"), "FAILED")
  assert_eq(s(projected, "error_code"), "REPORT_EXECUTION_FAILED")
  assert_eq(
    s(projected, "error_message"),
    report_error_message_for("REPORT_EXECUTION_FAILED"),
  )
  let existing = join(run_, {
    "error_code": "KEEP",
    "error_message": "keep",
  })
  assert_eq(
    s(report_run_projected_job_state(existing, job), "error_code"),
    "REPORT_EXECUTION_FAILED",
  )
  assert_eq(
    s(report_run_projected_job_state(existing, job), "error_message"),
    "keep",
  )
  assert_eq(
    s(report_run_projected_job_state(run_, { "state": "RUNNING" }), "state"),
    "QUEUED",
  )
  assert_eq(
    s(report_run_projected_job_state(run_, @json.null), "state"),
    "QUEUED",
  )
  let completed = join(run_, { "state": "COMPLETED" })
  assert_eq(
    s(report_run_projected_job_state(completed, job), "state"),
    "COMPLETED",
  )
  let unbound = join(run_, { "job_id": "" })
  assert_eq(s(report_run_projected_job_state(unbound, job), "state"), "QUEUED")
}

///|
test "report run expiry state persists owner-only before rejecting reads" {
  assert_true(report_run_should_persist_expired(true, "COMPLETED", true))
  assert_true(report_run_should_persist_expired(true, "PARTIAL", true))
  assert_false(report_run_should_persist_expired(false, "COMPLETED", true))
  assert_false(report_run_should_persist_expired(true, "COMPLETED", false))
  assert_false(report_run_should_persist_expired(true, "EXPIRED", true))
  assert_false(report_run_should_persist_expired(true, "FAILED", true))
  assert_false(report_run_should_persist_expired(true, "RUNNING", true))
  let sql = report_run_expire_sql()
  assert_true(sql.contains("set state='EXPIRED'"))
  assert_true(sql.contains("r.state in ('COMPLETED','PARTIAL')"))
  assert_true(sql.contains("from bridge.report_datasets"))
  assert_true(sql.contains("order by d.created_at desc limit 1"))
  assert_true(sql.contains("updated_at=now()"))
  // Null identities and malformed ids never touch the database.
  report_run_sync_before_request(@json.null, "not-a-uuid")
  report_run_expire_before_request(@json.null, "not-a-uuid")
  let base = "11111111-1111-1111-1111-111111111111"
  assert_eq(
    report_run_compare_base_id("/api/v1/reports/runs/abc/compare", "baseRunId=\{base}&x=1"),
    base,
  )
  assert_eq(
    report_run_compare_base_id("/api/v1/reports/runs/abc/dataset", "baseRunId=\{base}"),
    "",
  )
  assert_eq(
    report_run_compare_base_id("/api/v1/reports/runs/abc/compare", "baseRunId=bad"),
    "",
  )
}
///|
test "report export expiry persists owner-only before rejecting download" {
  assert_true(report_export_should_persist_expired(true, "READY", true))
  assert_false(report_export_should_persist_expired(false, "READY", true))
  assert_false(report_export_should_persist_expired(true, "READY", false))
  assert_false(report_export_should_persist_expired(true, "EXPIRED", true))
  assert_false(report_export_should_persist_expired(true, "FAILED", true))
  let sql = report_export_expire_sql()
  assert_true(sql.contains("set file_status='EXPIRED'"))
  assert_true(sql.contains("requested_by=$1::jsonb->>'subject'"))
  assert_true(sql.contains("department=$1::jsonb->>'department'"))
  assert_true(sql.contains("file_status='READY'"))
  assert_true(sql.contains("expires_at is null or expires_at<=now()"))
  // Null identities and malformed ids never touch the database.
  let id = "11111111-1111-1111-1111-111111111111"
  report_export_expire_before_request(@json.null, "not-a-uuid")
  report_export_expire_before_request(@json.null, id)
  assert_eq(
    report_test_error_code(() => {
      report_export_expire_state_committed(@json.null, id)
    }),
    "OK",
  )
  assert_eq(
    report_export_download_path_id("/api/v1/report-exports/\{id}/download"),
    id,
  )
  assert_eq(report_export_download_path_id("/api/v1/report-exports/\{id}"), "")
  assert_eq(
    report_export_download_path_id("/api/v1/report-exports/not-a-uuid/download"),
    "",
  )
  assert_eq(
    report_export_download_path_id("/api/v1/report-exports/\{id}/other"),
    "",
  )
  assert_eq(
    report_export_download_path_id("/api/v1/report-exports/\{id}/download/extra"),
    "",
  )
  assert_eq(
    report_export_download_path_id("/api/v1/report-exports/\{id}/x/download"),
    "",
  )
}

///|
test "report run body cancel route syncs pending terminal job states" {
  let runId = "11111111-1111-4111-8111-111111111111"
  let otherId = "22222222-2222-4222-8222-222222222222"
  assert_eq(
    report_run_cancel_body_id({ "id": runId, "runId": otherId }),
    runId,
  )
  assert_eq(report_run_cancel_body_id({ "id": "", "runId": otherId }), otherId)
  assert_eq(report_run_cancel_body_id({ "runId": otherId }), otherId)
  assert_eq(report_run_cancel_body_id({ "id": "not-a-uuid" }), "")
  assert_eq(report_run_cancel_body_id({ "id": "", "runId": "" }), "")
  assert_eq(report_run_cancel_body_id(Json::empty_object()), "")
  assert_eq(report_run_cancel_body_id(@json.null), "")
  let cancelSql = report_run_cancel_sql()
  assert_true(cancelSql.contains(report_run_cancelable_sql_predicate()))
  assert_true(cancelSql.contains("j.id=report_runs.job_id"))
  assert_true(
    cancelSql.contains(
      "j.state in ('INVALIDATED','EXPIRED','CANCELLED','FAILED')",
    ),
  )
  assert_true(cancelSql.contains("job_id is null"))
  assert_true(cancelSql.contains("returning to_jsonb(id)"))
}

///|
test "report run compare baseline shares pre-request committed sync" {
  let current = "11111111-1111-4111-8111-111111111111"
  let base = "22222222-2222-4222-8222-222222222222"
  assert_eq(
    report_run_pre_request_sync_ids(
      "/api/v1/reports/runs/\{current}/compare",
      "baseRunId=\{base}",
      Json::empty_object(),
    ),
    [current, base],
  )
  assert_eq(
    report_run_pre_request_sync_ids(
      "/api/v1/reports/runs/\{current}/compare",
      "baseRunId=\{current}",
      Json::empty_object(),
    ),
    [current],
  )
  assert_eq(
    report_run_pre_request_sync_ids(
      "/api/v1/reports/runs/\{current}/compare",
      "baseRunId=bad",
      Json::empty_object(),
    ),
    [current],
  )
  assert_eq(
    report_run_pre_request_sync_ids(
      "/api/v1/reports/runs/\{current}/dataset",
      "baseRunId=\{base}",
      Json::empty_object(),
    ),
    [current],
  )
  assert_eq(
    report_run_pre_request_sync_ids(
      "/api/v1/reports/cancel",
      "",
      { "id": current, "runId": base },
    ),
    [current],
  )
  assert_eq(
    report_run_pre_request_sync_ids(
      "/api/v1/reports/cancel",
      "",
      { "runId": base },
    ),
    [base],
  )
  assert_eq(
    report_run_pre_request_sync_ids(
      "/api/v1/report-exports/\{current}/download",
      "",
      Json::empty_object(),
    ),
    [],
  )
  assert_eq(
    report_run_pre_request_sync_ids("/api/v1/reports/runs", "", @json.null),
    [],
  )
  assert_eq(
    report_run_pre_request_sync_ids("/api/v1/reports", "", @json.null),
    [],
  )
}

///|
test "report notification event only emits when the row was inserted" {
  let inserted : Json = { "id": "11111111-1111-1111-1111-111111111111" }
  assert_true(report_notification_should_emit_event(inserted))
  assert_false(report_notification_should_emit_event(@json.null))
}
///|
test "report run terminal failure transition shares active guard and execution ids" {
  let plain = report_run_failure_update_sql(false)
  assert_true(plain.contains(report_run_active_sql_predicate()))
  assert_true(plain.contains("completed_at=now()"))
  assert_false(plain.contains("agent_execution_ids"))
  let withExec = report_run_failure_update_sql(true)
  assert_true(withExec.contains(report_run_active_sql_predicate()))
  assert_true(withExec.contains("agent_execution_ids=$1::jsonb->'executionIds'"))
  assert_true(withExec.contains("returning to_jsonb(id)"))
  // Both forms keep the update guarded by the shared active-state predicate
  // so a stale Worker cannot overwrite a cancelled or terminal run when the
  // failure transition and its audit event commit in one transaction.
  assert_true(plain.contains("state in ('QUEUED','RUNNING')"))
}

///|
test "report query parsing preserves values containing equals" {
  let params = report_query_map(
    "q=a%3Db%3Dc&baseRunId=11111111-1111-1111-1111-111111111111",
  )
  assert_eq(params.get("q").unwrap_or(""), "a=b=c")
  assert_eq(
    params.get("baseRunId").unwrap_or(""),
    "11111111-1111-1111-1111-111111111111",
  )
  assert_eq(report_query_map("q=a=b").get("q").unwrap_or(""), "a=b")
}

///|
test "report notifications and subscriptions enforce schedule ownership boundaries" {
  let schedule : Json = {
    "owner": "alice",
    "recipients": Json::array(["bob"]),
  }
  let owner : Json = { "subject": "alice" }
  let recipient : Json = { "subject": "bob" }
  let stranger : Json = { "subject": "mallory" }
  let admin : Json = { "client": "console", "subject": "admin" }
  assert_true(report_subscription_allowed(owner, schedule))
  assert_true(report_subscription_allowed(recipient, schedule))
  assert_true(report_subscription_allowed(admin, schedule))
  assert_false(report_subscription_allowed(stranger, schedule))
  assert_true(
    report_notification_schedule_matches(
      { "schedule_id": "11111111-1111-1111-1111-111111111111" },
      "11111111-1111-1111-1111-111111111111",
    ),
  )
  assert_false(
    report_notification_schedule_matches(
      { "schedule_id": "" },
      "11111111-1111-1111-1111-111111111111",
    ),
  )
}
///|
test "report keyword patterns escape LIKE wildcards and query length is bounded" {
  assert_eq(report_keyword_pattern(""), "%%")
  assert_eq(report_keyword_pattern("   "), "%%")
  assert_eq(report_keyword_pattern("Order_50%"), "%order\\_50\\%%")
  assert_eq(report_keyword_pattern("a\\b"), "%a\\\\b%")
  assert_eq(report_keyword_pattern("abc\\"), "%abc\\\\%")
  let chars : Array[Char] = []
  for i in 0..<1025 {
    ignore(i)
    chars.push('a')
  }
  let tooLong = "q=" + String::from_array(chars)
  assert_eq(
    report_test_error_code(() => {
      ignore(report_query_checked(tooLong))
    }),
    "QUERY_TOO_LONG",
  )
  let params = report_query_checked("q=a=b&page=2")
  assert_eq(params.get("q").unwrap_or(""), "a=b")
  assert_eq(params.get("page").unwrap_or(""), "2")
}

///|
test "report export download distinguishes expired, pending and failed states" {
  let (readyHttp, readyCode) = report_export_download_rejection("READY", false)
  assert_eq(readyHttp, 0)
  assert_eq(readyCode, "")
  let (expiredHttp, expiredCode) = report_export_download_rejection("READY", true)
  assert_eq(expiredHttp, 410)
  assert_eq(expiredCode, "REPORT_EXPORT_EXPIRED")
  let (storedHttp, storedCode) = report_export_download_rejection("EXPIRED", false)
  assert_eq(storedHttp, 410)
  assert_eq(storedCode, "REPORT_EXPORT_EXPIRED")
  let (pendingHttp, pendingCode) = report_export_download_rejection("PENDING", false)
  assert_eq(pendingHttp, 409)
  assert_eq(pendingCode, "REPORT_EXPORT_NOT_READY")
  let (failedHttp, failedCode) = report_export_download_rejection("FAILED", true)
  assert_eq(failedHttp, 409)
  assert_eq(failedCode, "REPORT_EXPORT_FAILED")
  let (unknownHttp, unknownCode) = report_export_download_rejection("UNKNOWN", false)
  assert_eq(unknownHttp, 409)
  assert_eq(unknownCode, "REPORT_EXPORT_NOT_READY")
}
///|
test "report schedule spec fallback prefers saved report over template" {
  let savedSpec : Json = { "name": "saved-v1" }
  let templateSpec : Json = { "name": "template-v2" }
  let requestedSpec : Json = { "name": "requested" }
  let saved : Json = { "spec": savedSpec }
  let template : Json = { "spec": templateSpec }
  assert_eq(
    report_schedule_fallback_spec(requestedSpec, saved, template),
    requestedSpec,
  )
  assert_eq(
    report_schedule_fallback_spec(@json.null, saved, template),
    savedSpec,
  )
  assert_eq(
    report_schedule_fallback_spec(@json.null, @json.null, template),
    templateSpec,
  )
  let savedWithoutSpec : Json = { "name": "legacy" }
  assert_eq(
    report_schedule_fallback_spec(@json.null, savedWithoutSpec, template),
    templateSpec,
  )
  assert_eq(
    report_schedule_fallback_spec(@json.null, @json.null, @json.null),
    @json.null,
  )
}

///|
test "report run template metadata follows the executed spec snapshot" {
  let template : Json = {
    "name": "monthly-analysis-v3",
    "version": 3,
  }
  let savedSpec : Json = { "name": "saved-v1" }
  let differentSpec : Json = { "name": "overridden-v2" }
  let saved : Json = {
    "template_id": "tpl-a",
    "template_version": 1,
    "template_name": "monthly-analysis-v1",
    "spec": savedSpec,
  }
  // Reusing the saved report's frozen spec keeps its frozen template snapshot.
  let (sameVersion, sameName) = report_run_template_meta(
    saved,
    "tpl-a",
    "tpl-a",
    savedSpec,
    template,
  )
  assert_eq(sameVersion, 1)
  assert_eq(sameName, "monthly-analysis-v1")
  // An explicit or merged different spec refreshes to the current template.
  let (overrideVersion, overrideName) = report_run_template_meta(
    saved,
    "tpl-a",
    "tpl-a",
    differentSpec,
    template,
  )
  assert_eq(overrideVersion, 3)
  assert_eq(overrideName, "monthly-analysis-v3")
  // Legacy rows with a missing snapshot field fall back only for that field.
  let legacy : Json = {
    "template_id": "tpl-a",
    "template_version": 0,
    "template_name": "",
    "spec": savedSpec,
  }
  let (legacyVersion, legacyName) = report_run_template_meta(
    legacy,
    "tpl-a",
    "tpl-a",
    savedSpec,
    template,
  )
  assert_eq(legacyVersion, 3)
  assert_eq(legacyName, "monthly-analysis-v3")
  // No template or an unbound/different template carries no saved snapshot.
  let (noneVersion, noneName) = report_run_template_meta(
    saved,
    "tpl-a",
    "",
    savedSpec,
    template,
  )
  assert_eq(noneVersion, 0)
  assert_eq(noneName, "")
  let (otherVersion, otherName) = report_run_template_meta(
    saved,
    "tpl-a",
    "tpl-b",
    savedSpec,
    template,
  )
  assert_eq(otherVersion, 3)
  assert_eq(otherName, "monthly-analysis-v3")
  let (nullVersion, nullName) = report_run_template_meta(
    saved,
    "tpl-a",
    "tpl-a",
    savedSpec,
    @json.null,
  )
  assert_eq(nullVersion, 0)
  assert_eq(nullName, "")
}

///|
test "report schedule relink adopts new saved report spec and snapshot" {
  let template : Json = {
    "id": "tpl-a",
    "status": "ACTIVE",
    "name": "monthly-analysis-v2",
    "version": 2,
    "spec": { "name": "v2-spec" },
  }
  let existing : Json = {
    "template_id": "tpl-a",
    "template_version": 1,
    "template_name": "monthly-analysis-v1",
    "report_id": "rep-old",
    "spec": { "name": "old-spec" },
  }
  let savedSpec : Json = { "name": "saved-v1" }
  let saved : Json = {
    "template_id": "tpl-a",
    "template_version": 1,
    "template_name": "monthly-analysis-v1",
    "spec": savedSpec,
  }
  // Same report reference keeps the stored spec on metadata-only edits.
  assert_eq(
    report_schedule_update_spec(true, @json.null, existing, false),
    { "name": "old-spec" },
  )
  // Relinking without an explicit spec clears it so the saved report spec wins.
  assert_eq(
    report_schedule_update_spec(true, @json.null, existing, true),
    @json.null,
  )
  let explicitSpec : Json = { "name": "explicit" }
  assert_eq(
    report_schedule_update_spec(true, explicitSpec, existing, true),
    explicitSpec,
  )
  assert_eq(
    report_schedule_update_spec(false, @json.null, @json.null, false),
    @json.null,
  )
  // Relinking to a saved report keeps that report's frozen template snapshot
  // when the stored spec matches it, instead of refreshing to the template.
  let (relinkVersion, relinkName) = report_schedule_save_template_meta(
    true, existing, "tpl-a", savedSpec, saved, template,
  )
  assert_eq(relinkVersion, 1)
  assert_eq(relinkName, "monthly-analysis-v1")
  // Metadata-only edits still keep the schedule's own snapshot.
  let sameSpec : Json = { "name": "old-spec" }
  let existingSame : Json = {
    "template_id": "tpl-a",
    "template_version": 1,
    "template_name": "monthly-analysis-v1",
    "spec": sameSpec,
  }
  let (keepVersion, keepName) = report_schedule_save_template_meta(
    true, existingSame, "tpl-a", sameSpec, @json.null, template,
  )
  assert_eq(keepVersion, 1)
  assert_eq(keepName, "monthly-analysis-v1")
  // An explicit unrelated spec still refreshes to the current template metadata.
  let (refreshVersion, refreshName) = report_schedule_save_template_meta(
    true, existing, "tpl-a", { "name": "v2-spec" }, saved, template,
  )
  assert_eq(refreshVersion, 2)
  assert_eq(refreshName, "monthly-analysis-v2")
}
///|
test "report schedule triggered runs carry saved report linkage" {
  let scheduleId = "11111111-1111-1111-1111-111111111111"
  let savedId = "22222222-2222-2222-2222-222222222222"
  let overrideId = "33333333-3333-3333-3333-333333333333"
  assert_eq(
    report_schedule_report_link({ "report_id": savedId, "id": scheduleId }),
    savedId,
  )
  assert_eq(report_schedule_report_link({ "report_id": "" }), "")
  assert_eq(report_schedule_report_link({ "report_id": "not-a-uuid" }), "")
  assert_eq(report_schedule_report_link(@json.null), "")
  // A schedule-triggered run persists the schedule's saved-report link while
  // explicit request-level report references still take precedence.
  assert_eq(report_run_report_link("", savedId), savedId)
  assert_eq(report_run_report_link(savedId, ""), savedId)
  assert_eq(report_run_report_link(overrideId, savedId), overrideId)
  assert_eq(report_run_report_link("", ""), "")
  assert_eq(report_run_report_link("", "not-a-uuid"), "")
  // Terminal failure runs from the same schedule carry both schedule and
  // saved-report provenance.
  let links = report_terminal_run_links("SCHEDULE", scheduleId, savedId)
  assert_eq(s(links, "trigger"), "SCHEDULE")
  assert_eq(s(links, "scheduleId"), scheduleId)
  assert_eq(s(links, "reportId"), savedId)
}
///|
test "report format number preserves large magnitudes beyond int32 scaling" {
  // Currency KPIs use 2 decimals; values above 21,474,836.47 previously clamped.
  assert_eq(report_format_number(30000000.0, 2), "30000000.00")
  assert_eq(report_format_number(25000000.5, 2), "25000000.50")
  assert_eq(report_format_number(-30000000.0, 2), "-30000000.00")
  // Anomaly baselines are persisted with 6 decimals; values above ~2147 clamped.
  assert_eq(report_format_number(5000.0, 6), "5000.000000")
  assert_eq(report_format_number(2147.483648, 6), "2147.483648")
  // Non-currency KPIs use 0 decimals.
  assert_eq(report_format_number(3000000000.0, 0), "3000000000")
}

///|
test "report aggregate sorting uses code-point order instead of shortlex" {
  assert_eq(report_compare_text("b", "aa"), 1)
  assert_eq(report_aggregate_sort_compare("b", "aa", false), 1)
  assert_eq(report_aggregate_sort_compare("b", "aa", true), -1)
  assert_eq(report_aggregate_sort_compare("同一", "同一", false), 0)
  let groups = ["b", "aa", "10", "9"]
  groups.sort_by((left, right) => report_aggregate_sort_compare(left, right, false))
  assert_eq(groups, ["10", "9", "aa", "b"])
}

///|
test "report schedule relink refreshes snapshot when saved spec matches existing" {
  let template : Json = {
    "id": "tpl-a",
    "status": "ACTIVE",
    "name": "monthly-analysis-v2",
    "version": 2,
    "spec": { "name": "v2-spec" },
  }
  let sharedSpec : Json = { "name": "shared-spec" }
  let existing : Json = {
    "template_id": "tpl-a",
    "template_version": 1,
    "template_name": "monthly-analysis-v1",
    "report_id": "rep-old",
    "spec": sharedSpec,
  }
  let saved : Json = {
    "id": "rep-new",
    "template_id": "tpl-a",
    "template_version": 2,
    "template_name": "monthly-analysis-v2",
    "spec": sharedSpec,
  }
  // Relinking to a new saved report with the same spec must adopt the new
  // report's frozen snapshot rather than keeping the old binding's snapshot.
  let (relinkVersion, relinkName) = report_schedule_save_template_meta(
    true,
    existing,
    "tpl-a",
    sharedSpec,
    saved,
    template,
  )
  assert_eq(relinkVersion, 2)
  assert_eq(relinkName, "monthly-analysis-v2")
  // Keeping the same saved report and spec keeps the schedule's own snapshot.
  let sameReport : Json = {
    "id": "rep-old",
    "template_id": "tpl-a",
    "template_version": 2,
    "template_name": "monthly-analysis-v2",
    "spec": sharedSpec,
  }
  let (keepVersion, keepName) = report_schedule_save_template_meta(
    true,
    existing,
    "tpl-a",
    sharedSpec,
    sameReport,
    template,
  )
  assert_eq(keepVersion, 1)
  assert_eq(keepName, "monthly-analysis-v1")
}

///|
test "report template copy requires view and grant deletion is department scoped" {
  let operator : Json = {
    "client": "console",
    "subject": "operator",
    "department": "sales-east",
    "denied": [],
    "person_scopes": [],
    "agent_scopes": [],
    "client_scopes": [],
  }
  let admin : Json = {
    "client": "console",
    "subject": "admin",
    "department": "sales-east",
    "denied": [],
    "person_scopes": [],
    "agent_scopes": [],
    "client_scopes": [],
  }
  let template : Json = {
    "owner_type": "PERSONAL",
    "owner_id": "sales",
    "created_by": "sales",
    "department": "sales-east",
    "status": "ACTIVE",
  }
  assert_false(report_template_decision(template, operator, "COPY", ["COPY"]))
  assert_true(
    report_template_decision(template, operator, "COPY", ["VIEW", "COPY"]),
  )
  assert_false(
    report_template_decision(template, operator, "COPY", ["USE", "COPY"]),
  )
  assert_true(report_template_grant_delete_allowed(operator, "sales-east"))
  assert_false(report_template_grant_delete_allowed(operator, "finance-only"))
  assert_false(report_template_grant_delete_allowed(operator, ""))
  assert_true(report_template_grant_delete_allowed(admin, "finance-only"))
  assert_true(report_template_grant_delete_allowed(admin, ""))
}

///|
test "report template metadata normalizes when no template is bound" {
  let (savedVersion, savedName) = report_saved_report_template_meta(
    4,
    "deleted-template",
    @json.null,
  )
  assert_eq(savedVersion, 0)
  assert_eq(savedName, "")
  let (scheduleVersion, scheduleName) = report_schedule_run_template_meta(
    4,
    "stale",
    @json.null,
  )
  assert_eq(scheduleVersion, 0)
  assert_eq(scheduleName, "")
  let (emptyVersion, emptyName) = report_template_meta_for_binding("", 9, "stale")
  assert_eq(emptyVersion, 0)
  assert_eq(emptyName, "")
  let (boundVersion, boundName) = report_template_meta_for_binding("tpl-a", 9, "v9")
  assert_eq(boundVersion, 9)
  assert_eq(boundName, "v9")
}

///|
test "report saved report deletion fails while a schedule references it" {
  assert_eq(
    report_test_error_code(() => report_saved_report_delete_guard(1)),
    "REPORT_IN_USE",
  )
  report_saved_report_delete_guard(0)
  assert_eq(
    report_error_message_for("REPORT_IN_USE"),
    "该保存报表仍被定时任务引用，请先解除定时任务关联或删除定时任务。",
  )
}

///|
test "report schedule run snapshot freezes definition for late side effects" {
  let schedule : Json = {
    "name": "月度异常检查",
    "kind": "ANOMALY",
    "template_id": "tpl-a",
    "spec": { "name": "spec-v1" },
    "anomaly": {
      "metric": "order_count",
      "comparator": "ABOVE",
      "threshold": 10,
      "severity": "warning",
    },
  }
  let snapshot = report_schedule_definition_snapshot(schedule)
  assert_eq(s(snapshot, "kind"), "ANOMALY")
  assert_eq(s(snapshot, "name"), "月度异常检查")
  assert_eq(s(snapshot, "templateId"), "tpl-a")
  assert_eq(s(get(snapshot, "spec"), "name"), "spec-v1")
  assert_true(report_schedule_snapshot_matches(snapshot, schedule))
  let renamed = join(schedule, { "name": "月度异常检查（改名）" })
  assert_true(report_schedule_snapshot_matches(snapshot, renamed))
  let changedRule = join(schedule, {
    "anomaly": {
      "metric": "order_count",
      "comparator": "ABOVE",
      "threshold": 20,
      "severity": "warning",
    },
  })
  assert_false(report_schedule_snapshot_matches(snapshot, changedRule))
  let changedSpec = join(schedule, { "spec": { "name": "spec-v2" } })
  assert_false(report_schedule_snapshot_matches(snapshot, changedSpec))
  let changedTemplate = join(schedule, { "template_id": "tpl-b" })
  assert_false(report_schedule_snapshot_matches(snapshot, changedTemplate))
  let run_ : Json = { "schedule_snapshot": snapshot }
  let definition = report_schedule_effective_definition(run_, changedRule)
  assert_eq(s(definition, "name"), "月度异常检查")
  assert_eq(n(get(definition, "anomaly"), "threshold"), 10)
  // Legacy runs without a snapshot fall back to the current schedule.
  let legacyRun : Json = Json::empty_object()
  assert_true(report_run_schedule_snapshot(legacyRun) == @json.null)
  assert_true(report_schedule_snapshot_matches(@json.null, changedRule))
  let fallback = report_schedule_effective_definition(legacyRun, renamed)
  assert_eq(s(fallback, "name"), "月度异常检查（改名）")
}

///|
test "report export view re-checks source run access for owners" {
  let owner : Json = { "subject": "sales", "department": "sales-east" }
  let auditor : Json = { "subject": "admin", "department": "sales-east" }
  let row_ : Json = {
    "requested_by": "sales",
    "department": "sales-east",
  }
  assert_true(report_export_view_needs_source_check(owner, row_))
  assert_false(report_export_view_needs_source_check(auditor, row_))
  assert_false(
    report_export_view_needs_source_check(
      owner,
      join(row_, { "requested_by": "admin" }),
    ),
  )
  assert_false(
    report_export_view_needs_source_check(
      owner,
      join(row_, { "department": "finance-only" }),
    ),
  )
  assert_eq(
    report_export_source_error_code("REPORT_SCOPE_CHANGED"),
    "REPORT_SCOPE_CHANGED",
  )
  assert_eq(
    report_export_source_error_code("REPORT_RUN_FORBIDDEN"),
    "REPORT_EXPORT_DENIED",
  )
  assert_eq(
    report_export_source_error_code("REPORT_EXPORT_DENIED"),
    "REPORT_EXPORT_DENIED",
  )
}
test "report export viewer metadata hides download address from non-owners" {
  let owner : Json = { "subject": "sales", "department": "sales-east" }
  let auditor : Json = { "subject": "admin", "department": "sales-east" }
  let row_ : Json = {
    "requested_by": "sales",
    "department": "sales-east",
    "file_status": "READY",
    "expires_at": "2099-01-01T00:00:00Z",
    "file_ref": "/api/v1/report-exports/abc/download",
  }
  let readyView : Json = {
    "fileStatus": "READY",
    "status": "READY",
    "downloadUrl": "/api/v1/report-exports/abc/download",
    "fileRef": "/api/v1/report-exports/abc/download",
    "expired": false,
  }
  let ownerView = report_export_viewer_view(owner, row_, readyView)
  assert_eq(s(ownerView, "downloadUrl"), "/api/v1/report-exports/abc/download")
  assert_eq(s(ownerView, "fileRef"), "/api/v1/report-exports/abc/download")
  assert_true(flag(ownerView, "canDownload"))
  let auditorView = report_export_viewer_view(auditor, row_, readyView)
  assert_eq(s(auditorView, "downloadUrl"), "")
  assert_eq(s(auditorView, "fileRef"), "")
  assert_false(flag(auditorView, "canDownload"))
  let expiredView = report_export_viewer_view(
    owner,
    row_,
    join(readyView, {
      "fileStatus": "EXPIRED",
      "status": "EXPIRED",
      "expired": true,
    }),
  )
  assert_eq(s(expiredView, "downloadUrl"), "")
  assert_eq(s(expiredView, "fileRef"), "")
  assert_false(flag(expiredView, "canDownload"))
}
///|
test "report export list masks revoked owner download metadata" {
  let owner : Json = { "subject": "sales", "department": "sales-east" }
  let auditor : Json = { "subject": "admin", "department": "sales-east" }
  let row_ : Json = {
    "requested_by": "sales",
    "department": "sales-east",
    "file_status": "READY",
    "expires_at": "2099-01-01T00:00:00Z",
    "file_ref": "/api/v1/report-exports/abc/download",
  }
  let readyView : Json = {
    "fileStatus": "READY",
    "status": "READY",
    "downloadUrl": "/api/v1/report-exports/abc/download",
    "fileRef": "/api/v1/report-exports/abc/download",
    "expired": false,
  }
  assert_true(report_export_list_needs_source_check(owner, row_, readyView))
  assert_false(report_export_list_needs_source_check(auditor, row_, readyView))
  let expiredView = join(readyView, {
    "fileStatus": "EXPIRED",
    "status": "EXPIRED",
    "expired": true,
  })
  assert_false(report_export_list_needs_source_check(owner, row_, expiredView))
  let allowed = report_export_list_item_view(owner, row_, readyView, true)
  assert_eq(s(allowed, "downloadUrl"), "/api/v1/report-exports/abc/download")
  assert_eq(s(allowed, "fileRef"), "/api/v1/report-exports/abc/download")
  assert_true(flag(allowed, "canDownload"))
  assert_false(flag(allowed, "sourceAccessDenied"))
  let denied = report_export_list_item_view(owner, row_, readyView, false)
  assert_eq(s(denied, "downloadUrl"), "")
  assert_eq(s(denied, "fileRef"), "")
  assert_false(flag(denied, "canDownload"))
  assert_true(flag(denied, "sourceAccessDenied"))
  let auditorView = report_export_list_item_view(auditor, row_, readyView, false)
  assert_eq(s(auditorView, "downloadUrl"), "")
  assert_eq(s(auditorView, "fileRef"), "")
  assert_false(flag(auditorView, "canDownload"))
  assert_false(flag(auditorView, "sourceAccessDenied"))
  let expired = report_export_list_item_view(owner, row_, expiredView, false)
  assert_eq(s(expired, "downloadUrl"), "")
  assert_false(flag(expired, "canDownload"))
  assert_false(flag(expired, "sourceAccessDenied"))
}

///|
test "report schedule management requires manager role in the same department" {
  let owner : Json = {
    "client": "console", "subject": "sales", "department": "sales-east",
    "person_scopes": ["report.use"], "agent_scopes": ["report.use"],
    "client_scopes": ["report.use"], "denied": [],
  }
  let manager : Json = {
    "client": "console", "subject": "manager", "department": "sales-east",
    "person_scopes": ["org.manage"], "agent_scopes": ["org.manage"],
    "client_scopes": ["org.manage"], "denied": [],
  }
  let otherDepartmentManager : Json = {
    "client": "console", "subject": "manager", "department": "finance-only",
    "person_scopes": ["org.manage"], "agent_scopes": ["org.manage"],
    "client_scopes": ["org.manage"], "denied": [],
  }
  let admin : Json = {
    "client": "console", "subject": "admin", "department": "sales-east",
    "person_scopes": [], "agent_scopes": [], "client_scopes": [], "denied": [],
  }
  let schedule : Json = { "department": "sales-east", "owner": "sales" }
  assert_false(report_schedule_can_manage(owner))
  assert_true(report_schedule_can_manage(manager))
  assert_true(report_schedule_can_manage(admin))
  assert_false(report_schedule_manage_allowed(owner, schedule))
  assert_true(report_schedule_manage_allowed(manager, schedule))
  assert_false(report_schedule_manage_allowed(otherDepartmentManager, schedule))
  assert_true(report_schedule_manage_allowed(admin, schedule))
}

///|
test "report schedule list predicate excludes owner-only rows for revoked managers" {
  let predicate = report_schedule_list_predicate()
  assert_true(predicate.contains("($1::jsonb->>'manager')::boolean"))
  assert_false(predicate.contains("owner="))
}
///|
test "report dimension projection fails closed for unmapped source field mapping" {
  let descriptor : Json = {
    "code": "customer_segment",
    "sourceField": "customerName",
    "sourceFields": { "customer": "customerName" },
  }
  let row : Json = { "customerName": "ACME" }
  assert_eq(
    report_dimension_value(row, descriptor, { "code": "order" }, "demo.orders"),
    "",
  )
  assert_eq(
    report_dimension_value(
      row,
      descriptor,
      { "code": "customer" },
      "demo.customers",
    ),
    "ACME",
  )
}

///|
test "report aggregate grouping ignores foreign agent and entity dimensions" {
  let capability : Json = {
    "enabled": true,
    "fields": ["orderId"],
    "entities": [
      {
        "code": "order",
        "interfaceId": "demo.orders",
        "fields": ["orderId", "amount", "ownerId", "department", "placedAt"],
        "ownerField": "ownerId",
        "departmentField": "department",
      },
      {
        "code": "customer",
        "interfaceId": "demo.customers",
        "fields": ["customerName"],
        "ownerField": "customerOwner",
        "departmentField": "customerDepartment",
      },
    ],
    "metrics": [],
    "dimensions": [],
    "filters": [],
  }
  let metric : Json = {
    "code": "order_count",
    "label": "订单量",
    "aggregation": "COUNT",
    "field": "orderId",
  }
  let primary : Json = {
    "code": "order_count",
    "aggregation": "COUNT",
    "metric": metric,
    "agentId": "agent-orders",
    "interfaceId": "demo.orders",
    "entity": { "code": "order", "interfaceId": "demo.orders" },
    "reportCapability": capability,
  }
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
        "code": "customer_segment",
        "dimension": {
          "code": "customer_segment",
          "label": "客户分层",
          "sourceFields": { "customer": "customerName" },
          "agentId": "agent-orders",
          "entityCode": "customer",
        },
      },
      {
        "code": "foreign_agent_dim",
        "dimension": {
          "code": "foreign_agent_dim",
          "label": "其他 Agent 维度",
          "sourceField": "customerName",
          "agentId": "agent-customers",
        },
      },
      {
        "code": "unmapped_dim",
        "dimension": {
          "code": "unmapped_dim",
          "label": "未映射维度",
          "sourceField": "customerName",
          "sourceFields": { "customer": "customerName" },
          "agentId": "agent-orders",
        },
      },
    ],
    "metrics": [primary],
    "allowedFields": [
      "orderId", "amount", "placedAt", "customerName",
    ],
  }
  let rows : Array[Json] = [
    {
      "orderId": "O1",
      "amount": 120,
      "placedAt": "2026-11-03T10:00:00+08:00",
      "ownerId": "sales",
      "department": "sales-east",
      "customerName": "ACME-undeclared",
    },
  ]
  let grouped = report_aggregate_metrics(rows, [primary], context)[0].aggregation
  let dimensionGroups = obj(get(grouped, "dimensions"))
  assert_eq(dimensionGroups.length(), 1)
  let groupKeys = dimensionGroups.keys().collect()
  let dims = dimensionGroups[groupKeys[0]]
  assert_eq(s(dims, "order_month"), "2026-11")
  assert_eq(s(dims, "customer_segment"), "")
  assert_eq(s(dims, "foreign_agent_dim"), "")
  assert_eq(s(dims, "unmapped_dim"), "")
  let values = obj(get(grouped, "values"))
  let valueKeys = values.keys().collect()
  assert_eq(valueKeys.length(), 1)
  assert_eq(report_json_double(values[valueKeys[0]]), 1.0)
}
///|
test "report filter matching keeps sourceFields scoped to the primary entity" {
  let row : Json = {
    "orderId": "O1",
    "state": "CONFIRMED",
    "customerSecret": "confidential",
    "orderedAt": "2026-11-14",
  }
  let entity : Json = { "code": "order", "interfaceId": "demo.orders" }
  // A filter mapped only to a sibling entity must not read the primary row.
  assert_false(report_filter_matches(
    row,
    { "field": "customerSecret", "operator": "EQ", "value": "confidential" },
    { "field": "customerSecret", "sourceFields": { "customer": "customerSecret" } },
    entity,
    "demo.orders",
  ))
  // The public request field name must not fall back as a row column.
  assert_false(report_filter_matches(
    row,
    { "field": "orderedAt", "operator": "EQ", "value": "2026-11-14" },
    { "field": "orderedAt", "sourceFields": { "customer": "customerSecret" } },
    entity,
    "demo.orders",
  ))
  // A mapping naming the primary entity still binds the real row column.
  assert_true(report_filter_matches(
    row,
    { "field": "orderStatus", "operator": "EQ", "value": "CONFIRMED" },
    { "field": "orderStatus", "sourceFields": { "order": "state" } },
    entity,
    "demo.orders",
  ))
  assert_true(report_filter_matches(
    row,
    { "field": "orderStatus", "operator": "EQ", "value": "CONFIRMED" },
    { "field": "orderStatus", "sourceFields": { "demo.orders": "state" } },
    entity,
    "demo.orders",
  ))
  // Descriptors without sourceFields keep the direct field fallback.
  assert_true(report_filter_matches(
    row,
    { "field": "state", "operator": "EQ", "value": "CONFIRMED" },
    { "field": "state" },
    {},
    "",
  ))
  // An empty resolved field fails closed instead of matching every row.
  assert_false(report_filter_matches(
    row,
    { "field": "", "operator": "EQ", "value": "x" },
    { "field": "" },
    {},
    "",
  ))
}

///|
test "report filter definitions stay scoped per bound agent" {
  let defs : Array[Json] = []
  let filter : Json = { "field": "state", "label": "状态" }
  report_register_filter_def(defs, filter, "agent-a")
  report_register_filter_def(defs, join(filter, { "label": "状态副本" }), "agent-b")
  report_register_filter_def(defs, { "field": "state", "label": "重复" }, "agent-a")
  assert_eq(defs.length(), 2)
  let a = report_find_filter_def(defs, "state", "agent-a")
  let b = report_find_filter_def(defs, "state", "agent-b")
  assert_eq(s(a, "field"), "state")
  assert_eq(s(a, "agentId"), "agent-a")
  assert_eq(s(get(a, "definition"), "label"), "状态")
  assert_eq(s(get(b, "definition"), "label"), "状态副本")
  // A lookup never falls back to another Agent's descriptor.
  assert_eq(report_find_filter_def(defs, "state", "agent-c"), @json.null)
  assert_eq(report_find_filter_def(defs, "amount", "agent-b"), @json.null)
  let lowVsHigh : Array[Json] = []
  report_register_filter_def(lowVsHigh, {
    "field": "probe",
    "sourceFields": { "order": "salary" },
  }, "agent-low")
  report_register_filter_def(lowVsHigh, {
    "field": "probe",
    "permissionScope": "finance.salary",
    "sourceFields": { "order": "salary" },
  }, "agent-high")
  assert_eq(lowVsHigh.length(), 2)
  assert_eq(
    s(get(report_find_filter_def(lowVsHigh, "probe", "agent-high"), "definition"), "permissionScope"),
    "finance.salary",
  )
  assert_eq(report_find_filter_def(lowVsHigh, "probe", "agent-other"), @json.null)
}
///|
test "report detail projection excludes capability fields gated by denied descriptor scopes" {
  let capability : Json = {
    "enabled": true,
    "fields": ["orderId"],
    "entities": [
      {
        "code": "order",
        "interfaceId": "demo.orders",
        "fields": ["orderId"],
        "ownerField": "ownerId",
        "departmentField": "department",
      },
    ],
    "metrics": [],
    "dimensions": [],
    "filters": [
      {
        "field": "profit_gt",
        "sourceField": "grossProfit",
        "permissionScope": "finance.gross_profit",
      },
    ],
  }
  let metric : Json = {
    "code": "order_count",
    "aggregation": "COUNT",
    "field": "orderId",
  }
  let primary : Json = {
    "code": "order_count",
    "aggregation": "COUNT",
    "metric": metric,
    "agentId": "agent-orders",
    "interfaceId": "demo.orders",
    "entity": { "code": "order", "interfaceId": "demo.orders" },
    "reportCapability": capability,
  }
  let context : Json = {
    "dimensions": [],
    "metrics": [primary],
    "allowedFields": ["orderId"],
  }
  let spec : Json = {
    "dimensions": [],
    "visualizations": [
      { "type": "TABLE", "columns": ["orderId", "grossProfit"] },
    ],
  }
  let rows : Array[Json] = [{ "orderId": "O1", "grossProfit": 123 }]
  let detailFields = report_detail_source_fields(primary, context, ["orderId"])
  assert_false(detailFields.contains("grossProfit"))
  let projected = report_project_detail_rows(
    rows,
    spec,
    context,
    primary,
    ["orderId"],
  )
  assert_eq(s(projected[0], "orderId"), "O1")
  assert_true(get(projected[0], "grossProfit") == @json.null)
  let authorized = report_project_detail_rows(
    rows,
    spec,
    context,
    primary,
    ["orderId", "grossProfit"],
  )
  assert_eq(n(authorized[0], "grossProfit"), 123)
}

///|
test "report template department templates stay hidden from other departments in owner scope" {
  assert_eq(
    report_template_owner_visible_predicate(),
    "((t.owner_type='PERSONAL' and (t.created_by=$1::jsonb->>'subject' or t.owner_id=$1::jsonb->>'subject')))",
  )
  let template : Json = {
    "id": "template-dept",
    "owner_type": "DEPARTMENT",
    "owner_id": "sales-east",
    "created_by": "sales",
    "department": "sales-east",
    "status": "ACTIVE",
  }
  let otherDepartmentUser : Json = {
    "client": "console",
    "subject": "sales",
    "department": "finance-only",
    "denied": [],
    "person_scopes": [],
    "agent_scopes": [],
    "client_scopes": [],
  }
  for action in ["VIEW", "USE", "COPY", "EDIT", "PUBLISH"] {
    assert_false(
      report_template_decision(template, otherDepartmentUser, action, []),
    )
  }
}

///|
test "report schedule request parsers reject wrong JSON types" {
  let body : Json = {
    "id": "schedule-1",
    "kind": "SCHEDULE",
    "hour": 8,
    "dayOfWeek": 1,
    "dayOfMonth": 28,
    "enabled": false,
    "recipients": ["sales", "admin"],
  }
  assert_eq(report_schedule_request_text(body, "id"), "schedule-1")
  assert_eq(report_schedule_request_text(body, "templateId"), "")
  assert_eq(report_schedule_request_int(body, "hour"), 8)
  assert_eq(report_schedule_request_int(body, "dayOfMonth"), 28)
  assert_false(report_schedule_request_bool(body, "enabled"))
  assert_eq(
    report_schedule_request_recipients(body, "recipients"),
    ["sales", "admin"],
  )
  let badKind : Json = { "kind": 7 }
  assert_eq(
    report_test_error_code(() => {
      ignore(report_schedule_request_text(badKind, "kind"))
    }),
    "REPORT_SPEC_INVALID",
  )
  let badInts : Array[Json] = [
    { "hour": "8" },
    { "hour": true },
    { "hour": null },
    { "hour": 8.5 },
    { "hour": [] },
    { "hour": 2147483648 },
    { "hour": -2147483649 },
  ]
  for badInt in badInts {
    assert_eq(
      report_test_error_code(() => {
        ignore(report_schedule_request_int(badInt, "hour"))
      }),
      "REPORT_SPEC_INVALID",
    )
  }
  let badBools : Array[Json] = [
    { "enabled": "false" },
    { "enabled": 0 },
    { "enabled": 1 },
    { "enabled": null },
    { "enabled": [] },
  ]
  for badBool in badBools {
    assert_eq(
      report_test_error_code(() => {
        ignore(report_schedule_request_bool(badBool, "enabled"))
      }),
      "REPORT_SPEC_INVALID",
    )
  }
  let badRecipients : Array[Json] = [
    { "recipients": "sales" },
    { "recipients": null },
    { "recipients": { "name": "sales" } },
    { "recipients": ["sales", 7] },
  ]
  for badRecipient in badRecipients {
    assert_eq(
      report_test_error_code(() => {
        ignore(report_schedule_request_recipients(badRecipient, "recipients"))
      }),
      "REPORT_SPEC_INVALID",
    )
  }
  let badAnomalyText : Json = "invalid"
  assert_eq(
    report_test_error_code(() => {
      ignore(report_validate_anomaly(badAnomalyText))
    }),
    "REPORT_SPEC_INVALID",
  )
  let badAnomalyArray : Json = []
  assert_eq(
    report_test_error_code(() => {
      ignore(report_validate_anomaly(badAnomalyArray))
    }),
    "REPORT_SPEC_INVALID",
  )
  let badAnomalySeverity : Json = {
    "metric": "order_count",
    "comparator": "BELOW",
    "threshold": 5,
    "severity": 7,
  }
  assert_eq(
    report_test_error_code(() => {
      ignore(report_validate_anomaly(badAnomalySeverity))
    }),
    "REPORT_SPEC_INVALID",
  )
  assert_eq(report_validate_anomaly(@json.null), @json.null)
  let validAnomaly : Json = {
    "metric": "order_count",
    "comparator": "BELOW",
    "threshold": 5,
    "severity": "warning",
  }
  assert_true(report_validate_anomaly(validAnomaly) is Object(_))
}

///|
/// Report write endpoints must reject wrong JSON types instead of coercing them
/// into `""`. A non-string `id` used to fall through to the create branch of
/// `/reports/save` and `/report-templates/save`, duplicating a record; a
/// non-string text field was silently dropped or replaced by a default.
test "report request parsers reject wrong JSON types" {
  let body : Json = {
    "id": "report-1",
    "reportId": "report-2",
    "description": "月度开单分析",
    "actions": ["VIEW", "USE"],
  }
  assert_eq(report_request_text(body, "description", "REPORT_SPEC_INVALID"), "月度开单分析")
  assert_eq(report_request_text(body, "missing", "REPORT_SPEC_INVALID"), "")
  assert_eq(
    report_request_text({ "note": null }, "note", "REPORT_SPEC_INVALID"),
    "",
  )
  assert_eq(
    report_request_id(body, "id", "reportId", "REPORT_SPEC_INVALID"),
    "report-1",
  )
  // An explicitly blank primary id still falls back to the alias.
  assert_eq(
    report_request_id(
      { "id": "", "reportId": "report-2" },
      "id",
      "reportId",
      "REPORT_SPEC_INVALID",
    ),
    "report-2",
  )
  assert_eq(
    report_request_id({}, "id", "reportId", "REPORT_SPEC_INVALID"),
    "",
  )
  assert_eq(
    report_request_texts(body, "actions", "REPORT_SPEC_INVALID"),
    ["VIEW", "USE"],
  )
  assert_eq(
    report_request_texts({ "actions": null }, "actions", "REPORT_SPEC_INVALID"),
    [],
  )
  let badIds : Array[Json] = [
    { "id": 7 },
    { "id": true },
    { "id": [] },
    { "id": {} },
  ]
  for badId in badIds {
    assert_eq(
      report_test_error_code(() => {
        ignore(report_request_text(badId, "id", "REPORT_TEMPLATE_INVALID"))
      }),
      "REPORT_TEMPLATE_INVALID",
    )
    assert_eq(
      report_test_error_code(() => {
        ignore(report_request_id(badId, "id", "reportId", "REPORT_SPEC_INVALID"))
      }),
      "REPORT_SPEC_INVALID",
    )
  }
  let badDescriptions : Array[Json] = [
    { "description": 7 },
    { "description": ["月度开单分析"] },
    { "description": false },
  ]
  for badDescription in badDescriptions {
    assert_eq(
      report_test_error_code(() => {
        ignore(
          report_request_text(
            badDescription,
            "description",
            "REPORT_TEMPLATE_INVALID",
          ),
        )
      }),
      "REPORT_TEMPLATE_INVALID",
    )
  }
  // A malformed identifier is rejected rather than silently becoming blank,
  // which is what made an update fall into the create branch.
  assert_eq(
    report_test_error_code(() => {
      ignore(
        report_request_id(
          { "id": "", "reportId": 9 },
          "id",
          "reportId",
          "REPORT_SPEC_INVALID",
        ),
      )
    }),
    "REPORT_SPEC_INVALID",
  )
  let badLists : Array[Json] = [
    { "actions": "VIEW" },
    { "actions": { "VIEW": true } },
    { "actions": ["VIEW", 1] },
    { "actions": ["VIEW", null] },
  ]
  for badList in badLists {
    assert_eq(
      report_test_error_code(() => {
        ignore(report_request_texts(badList, "actions", "REPORT_SPEC_INVALID"))
      }),
      "REPORT_SPEC_INVALID",
    )
  }
}

///|
/// Drilldown body fields and pagination query values must be typed strictly:
/// a non-string dimension/value or malformed `page`/`pageSize` fails closed with
/// 422 instead of collapsing to `""` / the default page and returning rows that
/// do not match the request.
test "report drilldown and pagination request values reject wrong types" {
  assert_eq(report_request_int({}, "page", 7, "REPORT_SPEC_INVALID"), 7)
  assert_eq(
    report_request_int({ "page": null }, "page", 7, "REPORT_SPEC_INVALID"),
    7,
  )
  assert_eq(
    report_request_int({ "page": 1 }, "page", 7, "REPORT_SPEC_INVALID"),
    1,
  )
  assert_eq(
    report_request_int(
      { "page": 2147483647 },
      "page",
      1,
      "REPORT_SPEC_INVALID",
    ),
    2147483647,
  )
  let badInts : Array[Json] = [
    { "page": "1" },
    { "page": true },
    { "page": [] },
    { "page": {} },
    { "page": 1.5 },
    { "page": 2147483648 },
    { "page": -2147483649 },
  ]
  for badInt in badInts {
    assert_eq(
      report_test_error_code(() => {
        ignore(report_request_int(badInt, "page", 1, "REPORT_SPEC_INVALID"))
      }),
      "REPORT_SPEC_INVALID",
    )
  }
  report_request_object_or_null({}, "filters", "REPORT_SPEC_INVALID")
  report_request_object_or_null(
    { "filters": null },
    "filters",
    "REPORT_SPEC_INVALID",
  )
  report_request_object_or_null(
    { "filters": {} },
    "filters",
    "REPORT_SPEC_INVALID",
  )
  let badObjects : Array[Json] = [
    { "filters": "customer" },
    { "filters": 1 },
    { "filters": [] },
    { "filters": true },
  ]
  for badObject in badObjects {
    assert_eq(
      report_test_error_code(() => {
        report_request_object_or_null(
          badObject,
          "filters",
          "REPORT_SPEC_INVALID",
        )
      }),
      "REPORT_SPEC_INVALID",
    )
  }
  let validQuery = report_query_map("page=2&pageSize=50")
  assert_eq(report_query_int(validQuery, "page", 1), 2)
  assert_eq(report_query_int(validQuery, "pageSize", 20), 50)
  assert_eq(report_query_int(report_query_map(""), "page", 1), 1)
  assert_eq(
    report_query_int(report_query_map("page=2147483647"), "page", 1),
    2147483647,
  )
  let badPages : Array[String] = [
    "abc",
    "",
    "0",
    "-1",
    "1.5",
    "2147483648",
    "99999999999999999999",
    "12x",
    " 2",
  ]
  for bad in badPages {
    let pageQuery = report_query_map("page=" + bad)
    assert_eq(
      report_test_error_code(() => {
        ignore(report_query_int(pageQuery, "page", 1))
      }),
      "REPORT_SPEC_INVALID",
    )
    let sizeQuery = report_query_map("pageSize=" + bad)
    assert_eq(
      report_test_error_code(() => {
        ignore(report_query_int(sizeQuery, "pageSize", 20))
      }),
      "REPORT_SPEC_INVALID",
    )
  }
}

///|
/// Object, array and required-text request parsers must fail closed on wrong
/// JSON types: a non-object `spec`/`filters` used to be silently replaced by a
/// template fallback or an empty object, and non-string required fields used to
/// report unrelated field errors.
test "report request object array and required parsers reject wrong types" {
  let fallback : Json = { "fallback": true }
  let object : Json = { "field": "customerId" }
  assert_eq(
    report_request_object(
      {},
      "spec",
      fallback,
      "REPORT_SPEC_INVALID",
    ),
    fallback,
  )
  assert_eq(
    report_request_object(
      { "spec": null },
      "spec",
      fallback,
      "REPORT_SPEC_INVALID",
    ),
    fallback,
  )
  assert_eq(
    report_request_object(
      { "spec": object },
      "spec",
      fallback,
      "REPORT_SPEC_INVALID",
    ),
    object,
  )
  let badObjects : Array[Json] = [
    { "spec": "report" },
    { "spec": 7 },
    { "spec": [] },
    { "spec": true },
  ]
  for badObject in badObjects {
    assert_eq(
      report_test_error_code(() => {
        ignore(
          report_request_object(
            badObject,
            "spec",
            fallback,
            "REPORT_SPEC_INVALID",
          ),
        )
      }),
      "REPORT_SPEC_INVALID",
    )
  }
  report_request_array_or_null({}, "metrics", "REPORT_SPEC_INVALID")
  report_request_array_or_null(
    { "metrics": null },
    "metrics",
    "REPORT_SPEC_INVALID",
  )
  report_request_array_or_null(
    { "metrics": [] },
    "metrics",
    "REPORT_SPEC_INVALID",
  )
  let badArrays : Array[Json] = [
    { "metrics": "order_count" },
    { "metrics": 1 },
    { "metrics": {} },
    { "metrics": false },
  ]
  for badArray in badArrays {
    assert_eq(
      report_test_error_code(() => {
        report_request_array_or_null(
          badArray,
          "metrics",
          "REPORT_SPEC_INVALID",
        )
      }),
      "REPORT_SPEC_INVALID",
    )
  }
  assert_eq(
    report_request_required_text(
      { "name": "我的报表" },
      "name",
      120,
      "REPORT_SPEC_INVALID",
    ),
    "我的报表",
  )
  let badNames : Array[Json] = [
    {},
    { "name": null },
    { "name": "" },
    { "name": "   " },
    { "name": 7 },
    { "name": ["我的报表"] },
    { "name": true },
    { "name": "a\u0000b" },
    { "name": "12345678901" },
  ]
  for badName in badNames {
    assert_eq(
      report_test_error_code(() => {
        ignore(
          report_request_required_text(
            badName,
            "name",
            10,
            "REPORT_SPEC_INVALID",
          ),
        )
      }),
      "REPORT_SPEC_INVALID",
    )
  }
  assert_eq(
    report_test_error_code(() => {
      ignore(
        report_request_required_text(
          { "name": 7 },
          "name",
          120,
          "REPORT_TEMPLATE_INVALID",
        ),
      )
    }),
    "REPORT_TEMPLATE_INVALID",
  )
}
///|
test "report template list SQL is balanced and filters apply after the visibility group" {
  let sql = report_template_list_visible_sql()
  let mut depth = 0
  let mut minDepth = 0
  for c in sql {
    if c == '(' {
      depth += 1
    } else if c == ')' {
      depth -= 1
      if depth < minDepth {
        minDepth = depth
      }
    }
  }
  assert_eq(depth, 0)
  assert_eq(minDepth, 0)
  let visibility = report_template_list_visibility_predicate()
  assert_true(visibility.has_prefix("("))
  assert_true(visibility.has_suffix(")"))
  assert_true(visibility.contains(report_template_grant_exists_predicate()))
  // The filter group follows the closing parenthesis of the visibility OR
  // chain, so ownerType/status/keyword apply to every visibility branch.
  assert_true(sql.contains(") and ($1::jsonb->>'ownerType'=''"))
  assert_true(sql.contains(") and ($1::jsonb->>'status'=''"))
  let grant = report_template_grant_exists_predicate()
  let mut grantDepth = 0
  let mut grantMin = 0
  for c in grant {
    if c == '(' {
      grantDepth += 1
    } else if c == ')' {
      grantDepth -= 1
      if grantDepth < grantMin {
        grantMin = grantDepth
      }
    }
  }
  assert_eq(grantDepth, 0)
  assert_eq(grantMin, 0)
}

///|
test "report run detail spec hides historical field keys when owner access is revoked" {
  let spec : Json = {
    "schemaVersion": 1,
    "name": "月度开单分析",
    "description": "按客户统计",
    "dataScope": { "type": "CURRENT_USER" },
    "metrics": [{ "code": "order_count", "aggregation": "COUNT" }],
    "dimensions": ["customer"],
    "filters": [{ "field": "customer", "op": "eq", "value": "C-102" }],
    "visualizations": [{ "type": "TABLE", "columns": ["orderId"] }],
  }
  let ownerView = report_run_detail_spec_view(spec, true, false)
  assert_true(ownerView is Object(_) && obj(ownerView).contains("metrics"))
  assert_true(obj(ownerView).contains("filters"))
  let revokedView = report_run_detail_spec_view(spec, true, true)
  assert_eq(s(revokedView, "name"), "月度开单分析")
  assert_false(obj(revokedView).contains("metrics"))
  assert_false(obj(revokedView).contains("dimensions"))
  assert_false(obj(revokedView).contains("filters"))
  assert_false(obj(revokedView).contains("visualizations"))
  let auditorView = report_run_detail_spec_view(spec, false, false)
  assert_false(obj(auditorView).contains("metrics"))
  assert_false(obj(auditorView).contains("visualizations"))
}

///|
fn report_spec_rejects_with(spec : Json, code : String) -> Bool {
  try {
    report_validate_spec_shape(spec)
    false
  } catch {
    Reject(_, actual) => actual == code
    _ => false
  }
}

///|
fn report_capability_rejects_with(capability : Json, code : String) -> Bool {
  try {
    ignore(report_validate_agent_capability(capability))
    false
  } catch {
    Reject(_, actual) => actual == code
    _ => false
  }
}

///|
/// ReportSpec nested fields must reject wrong JSON types instead of collapsing
/// through `s()`/`n_from_json()` into silent defaults. Optional fields remain
/// nullable, while a malformed required field now keeps the spec error code.
test "report spec rejects wrong nested JSON types" {
  let base = report_test_valid_spec()
  let invalid : Array[Json] = [
    join(base, { "name": 123 }),
    join(base, { "description": ["text"] }),
    join(base, { "schemaVersion": 1 }),
    join(base, {
      "agentBindings": [
        { "agentId": 7, "capability": "agent.report", "version": 1 },
      ],
    }),
    join(base, {
      "agentBindings": [
        { "agentId": "agent-executor", "capability": 7, "version": 1 },
      ],
    }),
    join(base, {
      "agentBindings": [
        { "agentId": "agent-executor", "capability": "agent.report", "version": 1.5 },
      ],
    }),
    join(base, {
      "agentBindings": [
        { "agentId": "agent-executor", "capability": "agent.report", "version": "1" },
      ],
    }),
    join(base, { "dataScope": { "type": 1 } }),
    join(base, {
      "filters": [{ "field": 7, "operator": "EQ", "value": "C-102" }],
    }),
    join(base, {
      "filters": [{ "field": "customerId", "operator": 7, "value": "C-102" }],
    }),
    join(base, { "metrics": [{ "code": 7, "aggregation": "COUNT" }] }),
    join(base, { "metrics": [{ "code": "order_count", "aggregation": 7 }] }),
    join(base, {
      "visualizations": [
        { "type": "KPI", "metrics": ["order_count"], "title": 7 },
      ],
    }),
    join(base, {
      "visualizations": [
        { "type": "LINE", "x": "order_month", "y": ["order_count"], "limit": 2.5 },
      ],
    }),
    join(base, {
      "visualizations": [
        { "type": "BAR", "x": "customer", "y": ["order_count"], "title": {} },
      ],
    }),
    join(base, {
      "visualizations": [
        { "type": "TABLE", "columns": ["customer"], "pageSize": 10.5 },
      ],
    }),
    join(base, {
      "visualizations": [
        { "type": "TABLE", "columns": [7] },
      ],
    }),
    join(base, {
      "comparisons": [{ "metric": 7, "type": "YOY" }],
    }),
    join(base, {
      "comparisons": [{ "metric": "order_count", "type": 7 }],
    }),
  ]
  for spec in invalid {
    assert_true(report_spec_rejects_with(spec, "REPORT_SPEC_INVALID"))
  }
  // Optional nested text and integers still accept null/missing values.
  let nullable = join(base, {
    "description": @json.null,
    "visualizations": [
      { "type": "KPI", "metrics": ["order_count"], "title": @json.null },
      {
        "type": "LINE",
        "x": "order_month",
        "y": ["order_count"],
        "limit": @json.null,
        "title": @json.null,
      },
      {
        "type": "TABLE",
        "columns": ["customer"],
        "pageSize": @json.null,
        "title": @json.null,
      },
    ],
  })
  report_validate_spec_shape(nullable)
}

///|
/// Agent report capability nested fields must fail closed on wrong JSON types.
/// In particular a non-string dimension/filter `permissionScope` must not
/// collapse to an empty scope that `report_field_scope_allowed` treats as
/// ungated; malformed metric fields must not silently compute as zero.
test "report capability rejects wrong nested JSON types" {
  let base = report_test_capability()
  let entity : Json = {
    "code": "order",
    "label": "订单",
    "interfaceId": "demo.sales.orders",
    "ownerField": "ownerId",
    "departmentField": "department",
    "fields": ["orderId", "customerId", "ownerId", "placedAt", "state", "amount"],
  }
  let metric : Json = {
    "code": "order_count",
    "label": "订单量",
    "description": "有效订单数量",
    "unit": "笔",
    "timeField": "placedAt",
    "formulaVersion": "v1",
    "aggregation": "COUNT",
    "sourceAgentCapability": "order",
    "entityCode": "order",
    "permissionScope": "sales.customer_month",
    "exportable": true,
    "field": "orderId",
    "rowFilter": { "field": "state", "operator": "IN", "value": ["CONFIRMED"] },
  }
  let dimension : Json = {
    "code": "order_month",
    "label": "月份",
    "dataType": "string",
    "sourceField": "placedAt",
    "transform": "MONTH",
    "permissionScope": "sales.customer_month",
    "defaultSort": "asc",
  }
  let filter : Json = {
    "field": "orderedAt",
    "label": "业务时间",
    "dataType": "date",
    "operators": ["BETWEEN"],
    "permissionScope": "sales.customer_month",
    "sourceFields": { "order": "placedAt" },
  }
  let invalid : Array[Json] = [
    join(base, {
      "dimensions": [join(dimension, { "allowedValuesSource": [7] })],
    }),
    join(base, {
      "dimensions": [join(dimension, { "allowedValuesSource": [""] })],
    }),
    join(base, {
      "dimensions": [join(dimension, { "allowedValuesSource": { "source": "x" } })],
    }),
    join(base, { "defaultDataScope": 7 }),
    join(base, { "ownerField": 7 }),
    join(base, { "departmentField": 7 }),
    join(base, { "sourceExecution": { "kind": 7 } }),
    join(base, { "sourceExecution": { "interfaceId": 7 } }),
    join(base, { "entities": [join(entity, { "code": 7 })] }),
    join(base, { "metrics": [join(metric, { "field": 7 })] }),
    join(base, { "metrics": [join(metric, { "label": 7 })] }),
    join(base, {
      "metrics": [
        join(metric, {
          "expression": { "op": "SUBTRACT", "left": 7, "right": "rightField" },
        }),
      ],
    }),
    join(base, {
      "metrics": [
        join(metric, {
          "rowFilter": { "field": "state", "operator": 7, "value": "CONFIRMED" },
        }),
      ],
    }),
    join(base, { "dimensions": [join(dimension, { "permissionScope": 7 })] }),
    join(base, { "dimensions": [join(dimension, { "sourceField": 7 })] }),
    join(base, { "dimensions": [join(dimension, { "transform": 7 })] }),
    join(base, { "filters": [join(filter, { "permissionScope": 7 })] }),
    join(base, { "filters": [join(filter, { "operators": 7 })] }),
    join(base, { "filters": [join(filter, { "operator": {} })] }),
    join(base, { "filters": [join(filter, { "operation": 7 })] }),
    join(base, { "filters": [join(filter, { "sourceField": 7 })] }),
  ]
  for capability in invalid {
    assert_true(
      report_capability_rejects_with(
        capability,
        "REPORT_AGENT_CAPABILITY_INVALID",
      ),
    )
  }
  // The unchanged capability still validates and non-string optional values
  // such as null description/title were never part of the accepted schema.
  ignore(report_validate_agent_capability(base))
  let sourceText : Json = "orders.status"
  let sourceList : Json = ["待确认", "已完成"]
  for source in [sourceText, sourceList] {
    ignore(
      report_validate_agent_capability(join(base, {
        "dimensions": [join(dimension, { "allowedValuesSource": source })],
      })),
    )
  }
  let forbiddenSource = try {
    ignore(
      report_validate_agent_capability(join(base, {
        "dimensions": [
          join(dimension, { "allowedValuesSource": "https://evil.example" }),
        ],
      })),
    )
    false
  } catch {
    Reject(_, code) => code == "REPORT_SPEC_FORBIDDEN"
    _ => false
  }
  assert_true(forbiddenSource)
}

///|
test "report detail projection ignores same-named grants from another agent" {
  let capability : Json = {
    "enabled": true,
    "fields": ["orderId"],
    "entities": [
      {
        "code": "order",
        "interfaceId": "demo.orders",
        "fields": ["orderId"],
        "ownerField": "ownerId",
        "departmentField": "department",
      },
    ],
    "metrics": [],
    "dimensions": [],
    "filters": [
      {
        "field": "profit_gt",
        "sourceField": "grossProfit",
        "sourceFields": { "order": "grossProfit" },
        "permissionScope": "finance.gross_profit",
      },
    ],
  }
  let metric : Json = {
    "code": "order_count",
    "aggregation": "COUNT",
    "field": "orderId",
  }
  let primary : Json = {
    "code": "order_count",
    "aggregation": "COUNT",
    "metric": metric,
    "agentId": "agent-orders",
    "sourceAllowedFields": ["orderId"],
    "interfaceId": "demo.orders",
    "entity": { "code": "order", "interfaceId": "demo.orders" },
    "reportCapability": capability,
  }
  // The union whitelist includes a same-named field granted by another bound
  // Agent with an unrestricted descriptor; the primary Agent's scoped whitelist
  // must still keep the field out of projection.
  let unionAllowed = ["orderId", "grossProfit"]
  let context : Json = {
    "dimensions": [],
    "metrics": [primary],
    "allowedFields": unionAllowed,
  }
  let spec : Json = {
    "dimensions": [],
    "visualizations": [
      { "type": "TABLE", "columns": ["orderId", "grossProfit"] },
    ],
  }
  let rows : Array[Json] = [{ "orderId": "O1", "grossProfit": 123 }]
  let detailFields = report_detail_source_fields(primary, context, unionAllowed)
  assert_false(detailFields.contains("grossProfit"))
  let projected = report_project_detail_rows(
    rows,
    spec,
    context,
    primary,
    unionAllowed,
  )
  assert_eq(s(projected[0], "orderId"), "O1")
  assert_true(get(projected[0], "grossProfit") == @json.null)
}

///|
test "report visible dataset keys intersect source allowed fields across metrics" {
  let multi : Json = {
    "allowedFields": ["orderId", "amount", "grossProfit"],
    "metrics": [
      {
        "code": "order_count",
        "sourceAllowedFields": ["orderId", "amount"],
      },
      { "code": "cost_total", "sourceAllowedFields": ["orderId"] },
    ],
    "dimensions": [{ "code": "order_month" }],
  }
  let keys = report_visible_dataset_keys(multi)
  assert_true(keys.contains("orderId"))
  assert_false(keys.contains("amount"))
  assert_false(keys.contains("grossProfit"))
  assert_true(keys.contains("order_count"))
  assert_true(keys.contains("cost_total"))
  assert_true(keys.contains("order_month"))
  let rows : Array[Json] = [
    { "orderId": "O1", "amount": 10, "grossProfit": 99 },
  ]
  let visible = report_dataset_rows_visible(rows, multi)
  assert_eq(visible.length(), 1)
  assert_eq(s(visible[0], "orderId"), "O1")
  assert_true(get(visible[0], "amount") == @json.null)
  assert_true(get(visible[0], "grossProfit") == @json.null)
  // A single-source dataset keeps its own authorized raw fields.
  let single : Json = {
    "allowedFields": ["orderId", "amount"],
    "metrics": [
      {
        "code": "order_count",
        "sourceAllowedFields": ["orderId", "amount"],
      },
    ],
    "dimensions": [],
  }
  let singleVisible = report_dataset_rows_visible(rows, single)
  assert_eq(s(singleVisible[0], "orderId"), "O1")
  assert_eq(n(singleVisible[0], "amount"), 10)
  assert_true(get(singleVisible[0], "grossProfit") == @json.null)
}

///|
test "report descriptor codes resolve uniquely across bound agents" {
  let defs : Array[Json] = [
    { "code": "revenue", "agentId": "agent-a", "label": "A" },
    { "code": "revenue", "agentId": "agent-b", "label": "B" },
    { "code": "orders", "agentId": "agent-b", "label": "订单" },
  ]
  let single = report_find_unique_by_code(
    defs,
    "orders",
    "REPORT_SPEC_INVALID",
  )
  assert_eq(s(single, "agentId"), "agent-b")
  assert_eq(
    report_find_unique_by_code(defs, "missing", "REPORT_SPEC_INVALID"),
    @json.null,
  )
  let ambiguous = try {
    ignore(
      report_find_unique_by_code(defs, "revenue", "REPORT_SPEC_INVALID"),
    )
    false
  } catch {
    Reject(422, "REPORT_SPEC_INVALID") => true
    _ => false
  }
  assert_true(ambiguous)
  let sameAgentDup : Array[Json] = [
    { "code": "orders", "agentId": "agent-a" },
    { "code": "orders", "agentId": "agent-a" },
  ]
  let duplicateRejected = try {
    ignore(
      report_find_unique_by_code(
        sameAgentDup,
        "orders",
        "REPORT_SPEC_INVALID",
      ),
    )
    false
  } catch {
    Reject(422, "REPORT_SPEC_INVALID") => true
    _ => false
  }
  assert_true(duplicateRejected)
}

///|
test "report descriptor scopes fail closed on malformed legacy values" {
  let actor : Json = {
    "client": "console",
    "subject": "sales",
    "department": "sales-east",
    "denied": [],
    "person_scopes": ["sales.customer_month"],
    "agent_scopes": ["sales.customer_month"],
    "client_scopes": ["sales.customer_month"],
  }
  let allowedDescriptor : Json = { "permissionScope": "sales.customer_month" }
  let deniedDescriptor : Json = { "permissionScope": "finance.salary" }
  let emptyDescriptor : Json = { "permissionScope": "" }
  let nullDescriptor : Json = { "permissionScope": @json.null }
  let noScopeDescriptor : Json = Json::empty_object()
  let numericDescriptor : Json = { "permissionScope": 7 }
  let arrayDescriptor : Json = { "permissionScope": ["sales.customer_month"] }
  let objectDescriptor : Json = {
    "permissionScope": { "scope": "sales.customer_month" },
  }
  assert_true(report_descriptor_scope_allowed(actor, allowedDescriptor))
  assert_false(report_descriptor_scope_allowed(actor, deniedDescriptor))
  assert_true(report_descriptor_scope_allowed(actor, emptyDescriptor))
  assert_true(report_descriptor_scope_allowed(actor, nullDescriptor))
  assert_true(report_descriptor_scope_allowed(actor, noScopeDescriptor))
  assert_false(report_descriptor_scope_allowed(actor, numericDescriptor))
  assert_false(report_descriptor_scope_allowed(actor, arrayDescriptor))
  assert_false(report_descriptor_scope_allowed(actor, objectDescriptor))
  let grantedScope : Json = "sales.customer_month"
  let deniedScope : Json = "finance.salary"
  let emptyScope : Json = ""
  let numericScope : Json = 7
  assert_true(report_scope_allowed(actor, grantedScope, false))
  assert_false(report_scope_allowed(actor, deniedScope, false))
  assert_false(report_scope_allowed(actor, emptyScope, false))
  assert_false(report_scope_allowed(actor, @json.null, false))
  assert_false(report_scope_allowed(actor, numericScope, false))
}

///|
test "report catalog visibility fails closed on malformed descriptor scopes" {
  let actor : Json = {
    "client": "console",
    "subject": "sales",
    "department": "sales-east",
    "denied": ["sales.customer_month#blocked"],
    "person_scopes": ["sales.customer_month"],
    "agent_scopes": ["sales.customer_month"],
    "client_scopes": ["sales.customer_month"],
  }
  let descriptors : Array[Json] = [
    { "code": "allowed", "permissionScope": "sales.customer_month" },
    { "code": "denied", "permissionScope": "finance.salary" },
    { "code": "empty", "permissionScope": "" },
    { "code": "null", "permissionScope": @json.null },
    { "code": "missing" },
    { "code": "numeric", "permissionScope": 7 },
    { "code": "array", "permissionScope": ["sales.customer_month"] },
    {
      "code": "object",
      "permissionScope": { "scope": "sales.customer_month" },
    },
  ]
  let visible = report_visible_descriptors(actor, descriptors)
  let codes = visible.map(item => s(item, "code"))
  assert_eq(codes, ["allowed", "empty", "null", "missing"])
  let metrics : Array[Json] = [
    {
      "code": "orders",
      "sourceAgentCapability": "agent.report",
      "permissionScope": "sales.customer_month",
    },
    {
      "code": "blocked",
      "sourceAgentCapability": "agent.report",
      "permissionScope": "sales.customer_month",
    },
    {
      "code": "malformed",
      "sourceAgentCapability": "agent.report",
      "permissionScope": 7,
    },
    {
      "code": "empty",
      "sourceAgentCapability": "agent.report",
      "permissionScope": "",
    },
    {
      "code": "other",
      "sourceAgentCapability": "agent.report",
      "permissionScope": "finance.salary",
    },
  ]
  assert_true(report_visible_metric_descriptor(actor, metrics[0]))
  assert_false(report_visible_metric_descriptor(actor, metrics[1]))
  assert_false(report_visible_metric_descriptor(actor, metrics[2]))
  assert_false(report_visible_metric_descriptor(actor, metrics[3]))
  assert_false(report_visible_metric_descriptor(actor, metrics[4]))
  let admin : Json = {
    "client": "console",
    "subject": "admin",
    "department": "finance-only",
    "denied": [],
    "person_scopes": [],
    "agent_scopes": [],
    "client_scopes": [],
  }
  assert_false(report_visible_metric_descriptor(admin, metrics[2]))
  assert_true(report_visible_metric_descriptor(admin, metrics[0]))
  assert_true(report_visible_descriptor(admin, descriptors[1]))
}

///|
/// KPI cards may only reference metrics selected in the same ReportSpec; an
/// unselected or unknown code would otherwise persist a template/run that
/// renders an empty card or silently mismatches the declared metric boundary.
test "report spec KPI visualizations only reference selected metrics" {
  let base = report_test_valid_spec()
  report_validate_spec_shape(base)
  let unknown = join(base, {
    "visualizations": [
      { "type": "KPI", "metrics": ["unknown_metric"] },
    ],
  })
  assert_true(report_spec_rejects_with(unknown, "REPORT_SPEC_INVALID"))
  let unselected = join(
    join(base, {
      "metrics": [
        { "code": "order_count", "aggregation": "COUNT" },
        { "code": "shipment_count", "aggregation": "COUNT" },
      ],
    }),
    {
      "visualizations": [
        { "type": "KPI", "metrics": ["order_count"] },
        { "type": "KPI", "metrics": ["customer"] },
      ],
    },
  )
  assert_true(report_spec_rejects_with(unselected, "REPORT_SPEC_INVALID"))
  let selected = join(
    join(base, {
      "metrics": [
        { "code": "order_count", "aggregation": "COUNT" },
        { "code": "shipment_count", "aggregation": "COUNT" },
      ],
    }),
    {
      "visualizations": [
        { "type": "KPI", "metrics": ["order_count", "shipment_count"] },
      ],
    },
  )
  report_validate_spec_shape(selected)
}
///|
/// Filter value shape must match its operator: scalar operators reject arrays
/// and array operators require an array (BETWEEN exactly two bounds), so a
/// malformed filter fails closed instead of matching every row at execution.
test "report filter values match their operator shape" {
  let base = report_test_valid_spec()
  let invalid : Array[Json] = [
    join(base, {
      "filters": [
        { "field": "customerId", "operator": "EQ", "value": ["C-102"] },
      ],
    }),
    join(base, {
      "filters": [
        { "field": "customerId", "operator": "CONTAINS", "value": ["C-102"] },
      ],
    }),
    join(base, {
      "filters": [
        { "field": "orderedAt", "operator": "GT", "value": ["2026-01-01"] },
      ],
    }),
    join(base, {
      "filters": [{ "field": "customerId", "operator": "IN", "value": "C-102" }],
    }),
    join(base, {
      "filters": [
        {
          "field": "orderedAt",
          "operator": "BETWEEN",
          "value": ["2026-01-01"],
        },
      ],
    }),
  ]
  for spec in invalid {
    assert_true(report_spec_rejects_with(spec, "REPORT_SPEC_INVALID"))
  }
  // Array operators accept scalar arrays, and IN still accepts the dynamic
  // subordinate variable that resolves to an array at execution time.
  report_validate_spec_shape(join(base, {
    "filters": [
      { "field": "customerId", "operator": "IN", "value": ["C-102", "C-103"] },
      { "field": "orderedAt", "operator": "GTE", "value": "2026-01-01" },
      {
        "field": "customerId",
        "operator": "IN",
        "value": "{{ authorizedSubordinates }}",
      },
    ],
  }))
  // Runtime filtering also fails closed for malformed legacy filters instead
  // of treating the array as empty text and matching every non-null row.
  let row : Json = { "state": "CONFIRMED", "amount": 1200 }
  assert_false(
    report_filter_matches(
      row,
      { "field": "state", "operator": "CONTAINS", "value": ["CON"] },
      { "field": "state" },
      {},
      "",
    ),
  )
  assert_false(
    report_filter_matches(
      row,
      { "field": "amount", "operator": "GTE", "value": [1000] },
      { "field": "amount" },
      {},
      "",
    ),
  )
  assert_true(
    report_filter_matches(
      row,
      { "field": "state", "operator": "CONTAINS", "value": "CON" },
      { "field": "state" },
      {},
      "",
    ),
  )
  assert_true(
    report_filter_matches(
      row,
      { "field": "state", "operator": "IN", "value": ["CONFIRMED"] },
      { "field": "state" },
      {},
      "",
    ),
  )
}

///|
/// Metrics and dimensions share the aggregated/detail row namespace, so the
/// same code cannot be declared as both a metric and a dimension.
test "report spec and capability reject metric dimension code collisions" {
  let base = report_test_valid_spec()
  let collisionSpec = join(base, {
    "dimensions": ["order_month", "customer", "order_count"],
  })
  assert_true(report_spec_rejects_with(collisionSpec, "REPORT_SPEC_INVALID"))
  let capability = report_test_capability()
  let collisionCapability = join(capability, {
    "dimensions": [
      {
        "code": "order_count",
        "label": "月份",
        "dataType": "string",
        "sourceField": "placedAt",
        "transform": "MONTH",
        "permissionScope": "sales.customer_month",
        "defaultSort": "asc",
      },
    ],
  })
  assert_true(
    report_capability_rejects_with(
      collisionCapability,
      "REPORT_AGENT_CAPABILITY_INVALID",
    ),
  )
}

///|
/// Capability metric row filters must also match their operator shape so a
/// malformed stored row filter cannot silently pass every row.
test "report capability row filter value matches operator shape" {
  let base = report_test_capability()
  let metric : Json = {
    "code": "order_count",
    "label": "订单量",
    "description": "有效订单数量",
    "unit": "笔",
    "timeField": "placedAt",
    "formulaVersion": "v1",
    "aggregation": "COUNT",
    "sourceAgentCapability": "order",
    "entityCode": "order",
    "permissionScope": "sales.customer_month",
    "exportable": true,
    "field": "orderId",
  }
  let invalidRowFilters : Array[Json] = [
    { "field": "state", "operator": "EQ", "value": ["CONFIRMED"] },
    { "field": "state", "operator": "CONTAINS", "value": ["CONF"] },
    { "field": "state", "operator": "IN", "value": "CONFIRMED" },
    { "field": "state", "operator": "BETWEEN", "value": ["A"] },
  ]
  for rowFilter in invalidRowFilters {
    let capability = join(base, {
      "metrics": [join(metric, { "rowFilter": rowFilter })],
    })
    assert_true(
      report_capability_rejects_with(
        capability,
        "REPORT_AGENT_CAPABILITY_INVALID",
      ),
    )
  }
}

///|
fn report_test_xml_text(value : String) -> String {
  let buf = @buffer.Buffer()
  report_xml_text_into(buf, value)
  @utf8.decode_lossy(buf.to_bytes())
}

///|
test "report format helpers preserve escaping and binary integrity" {
  assert_eq(report_test_xml_text("a&b<c>d\"e'f"), "a&amp;b&lt;c&gt;d&quot;e&apos;f")
  assert_eq(report_test_xml_text("&&<>''\"\""), "&amp;&amp;&lt;&gt;&apos;&apos;&quot;&quot;")
  assert_eq(report_test_xml_text("纯文本内容"), "纯文本内容")
  assert_eq(report_test_xml_text(""), "")
  assert_eq(report_csv_cell(""), "")
  assert_eq(report_csv_cell("plain"), "plain")
  assert_eq(report_csv_cell("\tvalue"), "'\tvalue")
  assert_eq(report_csv_cell("a\nb"), "\"a\nb\"")
  assert_eq(report_csv_cell("=1,2"), "\"'=1,2\"")
  assert_eq(report_csv_cell("a\"b,c"), "\"a\"\"b,c\"")
  assert_eq(report_csv_cell("a\"b\"c"), "\"a\"\"b\"\"c\"")
  assert_eq(report_csv_line(["a", "b,c"]), "a,\"b,c\"\r\n")
  assert_eq(report_csv_line([]), "\r\n")
  assert_eq(report_xlsx_column(0), "A")
  assert_eq(report_xlsx_column(25), "Z")
  assert_eq(report_xlsx_column(26), "AA")
  assert_eq(report_xlsx_column(51), "AZ")
  assert_eq(report_xlsx_column(702), "AAA")
  assert_eq(report_zip_crc32(@utf8.encode("")), 0U)
  assert_eq(report_zip_crc32(@utf8.encode("a")), 0xe8b7be43U)
  assert_eq(report_zip_crc32(@utf8.encode("abc")), 0x352441c2U)
  assert_eq(report_zip_crc32(@utf8.encode("123456789")), 0xcbf43926U)
}

///|
/// Whitebox entry point used by direct filter tests. Production dataset scans
/// prepare each filter once before iterating rows via `report_prepare_filter`.
fn report_filter_matches(row : Json, filter : Json, descriptor : Json, entity : Json, interfaceId : String) -> Bool {
  let field = report_primary_desc_source_field(descriptor, entity, interfaceId)
  report_prepared_filter_matches(row, report_prepare_filter(filter, field))
}

///|
test "report dataset visibility preserves row key order and drops hidden fields" {
  let context : Json = {
    "allowedFields": ["orderId", "amount", "status", "ownerId"],
    "metrics": [],
    "dimensions": [],
  }
  let rows : Array[Json] = [
    { "status": "DONE", "orderId": "O1", "amount": 12.5, "ownerId": "u1" },
    {
      "orderId": "O2",
      "secret": "hidden",
      "status": "OPEN",
      "ownerId": "u2",
    },
    {},
    Json::number(7),
  ]
  let visible = report_dataset_rows_visible(rows, context)
  assert_eq(visible.length(), 4)
  // Fully authorized rows keep the exact source object and insertion order.
  assert_eq(visible[0].stringify(), rows[0].stringify())
  assert_eq(
    visible[1].stringify(),
    "{\"orderId\":\"O2\",\"status\":\"OPEN\",\"ownerId\":\"u2\"}",
  )
  assert_true(get(visible[1], "secret") == @json.null)
  assert_eq(visible[2].stringify(), "{}")
  assert_eq(visible[3].stringify(), "{}")
  // Null context keeps failing closed for rows, schema and columns.
  let hidden = report_dataset_rows_visible(rows, @json.null)
  assert_eq(hidden[0].stringify(), "{}")
  assert_false(report_dataset_rows_within_context(rows, @json.null))
  assert_false(report_dataset_rows_within_context([{}], @json.null))
  assert_true(report_dataset_rows_within_context([], @json.null))
  assert_true(report_columns_within_context(["orderId", "status"], context))
  assert_false(report_columns_within_context(["orderId", "secret"], context))
}
///|
fn report_test_drilldown_reference(
  rows : Array[Json],
  context : Json,
  dimension : String,
  value : String,
  page : Int32,
  pageSize : Int32,
) -> (Int32, Array[Json]) {
  let filtered : Array[Json] = []
  for row_ in rows {
    if report_value_text(get(row_, dimension)) != value {
      continue
    }
    filtered.push(row_)
  }
  let visibleRows = report_dataset_rows_visible(filtered, context)
  let pageRows = report_page_items(visibleRows, if page < 1 { 1 } else { page }, pageSize)
  (visibleRows.length(), pageRows)
}

///|
test "report drilldown visible page matches full projection pipeline" {
  let context : Json = {
    "allowedFields": ["status", "orderId", "amount"],
    "metrics": [],
    "dimensions": [],
  }
  let rows : Array[Json] = [
    { "status": "DONE", "orderId": "O1", "amount": 12.5 },
    { "status": "OPEN", "orderId": "O2", "secret": "hidden", "amount": 3 },
    { "status": "DONE", "orderId": "O3", "amount": 7, "secret": "x" },
    { "status": "DONE", "orderId": "O4", "amount": 8 },
    Json::number(7),
  ]
  let cases : Array[(Int32, Int32, String)] = [
    (1, 2, "DONE"),
    (2, 2, "DONE"),
    (0, 2, "DONE"),
    (-3, 2, "DONE"),
    (99, 2, "DONE"),
    (1, 100, "DONE"),
    (1, 2, "OPEN"),
    (1, 2, "MISSING"),
    (1, 0, "DONE"),
    (1, 10, ""),
  ]
  for (page, pageSize, value) in cases {
    let (oldTotal, oldRows) = report_test_drilldown_reference(
      rows, context, "status", value, page, pageSize,
    )
    let (newTotal, newRows) = report_dataset_rows_visible_page(
      rows, context, "status", value, page, pageSize,
    )
    assert_eq(newTotal, oldTotal)
    assert_eq(Json::array(newRows).stringify(), Json::array(oldRows).stringify())
  }
  // Hidden fields are projected for page rows only; the page window counts
  // visible matches regardless of projection allocation.
  let (doneTotal, donePage) = report_dataset_rows_visible_page(
    rows, context, "status", "DONE", 1, 2,
  )
  assert_eq(doneTotal, 3)
  assert_eq(donePage.length(), 2)
  assert_eq(
    donePage[1].stringify(),
    "{\"status\":\"DONE\",\"orderId\":\"O3\",\"amount\":7}",
  )
  // Null context fails closed exactly like report_dataset_rows_visible.
  let (nullTotal, nullPage) = report_dataset_rows_visible_page(
    rows, @json.null, "status", "DONE", 1, 2,
  )
  assert_eq(nullTotal, 3)
  assert_eq(Json::array(nullPage).stringify(), "[{},{}]")
}///|
test "report row scope prepared plan preserves policy boundaries" {
  let actor : Json = { "subject": "u-1", "department": "sales-east" }
  let capability : Json = {
    "fields": ["department", "ownerId", "owner_id", "deptCode"],
    "allowedDataScopes": ["CURRENT_USER", "CURRENT_DEPARTMENT", "AUTHORIZED_SUBORDINATES"],
  }
  let entity : Json = { "code": "order" }
  let subordinateScope : Json = {
    "rowPolicy": "AUTHORIZED_SUBORDINATES",
    "permittedSubjects": ["u-1", "u-2"],
  }
  let plan = report_prepare_row_scope(actor, subordinateScope, capability, entity)
  assert_true(
    report_row_in_scope_prepared(
      { "department": "sales-east", "ownerId": "u-2" },
      plan,
    ),
  )
  assert_false(
    report_row_in_scope_prepared(
      { "department": "sales-east", "ownerId": "u-3" },
      plan,
    ),
  )
  assert_false(
    report_row_in_scope_prepared(
      { "department": "finance-only", "ownerId": "u-2" },
      plan,
    ),
  )
  // Missing default department field is tolerated only for non-department
  // policies; an explicitly configured department field still fails closed.
  assert_true(report_row_in_scope_prepared({ "ownerId": "u-2" }, plan))
  let explicitCapability = join(capability, { "departmentField": "deptCode" })
  let explicitPlan = report_prepare_row_scope(
    actor,
    subordinateScope,
    explicitCapability,
    entity,
  )
  assert_false(
    report_row_in_scope_prepared(
      { "department": "sales-east", "ownerId": "u-2" },
      explicitPlan,
    ),
  )
  assert_true(
    report_row_in_scope_prepared(
      { "deptCode": "sales-east", "ownerId": "u-2" },
      explicitPlan,
    ),
  )
  // Empty or non-array permittedSubjects deny every owner instead of failing open.
  let emptyPlan = report_prepare_row_scope(actor, {
    "rowPolicy": "AUTHORIZED_SUBORDINATES",
    "permittedSubjects": [],
  }, capability, entity)
  assert_false(
    report_row_in_scope_prepared(
      { "department": "sales-east", "ownerId": "u-1" },
      emptyPlan,
    ),
  )
  let invalidPlan = report_prepare_row_scope(actor, {
    "rowPolicy": "AUTHORIZED_SUBORDINATES",
    "permittedSubjects": "u-1",
  }, capability, entity)
  assert_false(
    report_row_in_scope_prepared(
      { "department": "sales-east", "ownerId": "u-1" },
      invalidPlan,
    ),
  )
  // A declared ownerField restricts lookup to that field; without one the
  // documented fallback order applies (ownerId before owner_id).
  let declaredCapability = join(capability, { "ownerField": "owner_id" })
  let declaredPlan = report_prepare_row_scope(
    actor,
    subordinateScope,
    declaredCapability,
    entity,
  )
  assert_true(
    report_row_in_scope_prepared(
      { "department": "sales-east", "ownerId": "u-3", "owner_id": "u-2" },
      declaredPlan,
    ),
  )
  assert_true(
    report_row_in_scope_prepared(
      { "department": "sales-east", "ownerId": @json.null, "owner_id": "u-2" },
      plan,
    ),
  )
  // CURRENT_USER_ONLY and CURRENT_DEPARTMENT retain their exact boundaries.
  let userPlan = report_prepare_row_scope(actor, {
    "rowPolicy": "CURRENT_USER_ONLY",
  }, capability, entity)
  assert_true(
    report_row_in_scope_prepared(
      { "department": "sales-east", "ownerId": "u-1" },
      userPlan,
    ),
  )
  assert_false(
    report_row_in_scope_prepared(
      { "department": "sales-east", "ownerId": "u-2" },
      userPlan,
    ),
  )
  let departmentPlan = report_prepare_row_scope(actor, {
    "rowPolicy": "CURRENT_DEPARTMENT",
  }, capability, entity)
  assert_true(
    report_row_in_scope_prepared(
      { "department": "sales-east", "ownerId": "u-9" },
      departmentPlan,
    ),
  )
  assert_false(report_row_in_scope_prepared({ "ownerId": "u-9" }, departmentPlan))
  assert_false(
    report_row_in_scope_prepared(
      { "department": "finance-only", "ownerId": "u-1" },
      departmentPlan,
    ),
  )
  // Unknown policies stay fail-closed.
  let unknownPlan = report_prepare_row_scope(actor, {
    "rowPolicy": "ALL_ROWS",
  }, capability, entity)
  assert_false(
    report_row_in_scope_prepared(
      { "department": "sales-east", "ownerId": "u-1" },
      unknownPlan,
    ),
  )
}