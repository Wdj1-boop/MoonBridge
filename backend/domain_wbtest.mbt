///|
test "request path strips query" {
  assert_eq(local_request_path("me?foo=bar"), "me")
}

///|
test "decimal calculations, signed and exact" {
  assert_eq(cents("-0.05") + cents("1.2"), 115L)
  assert_eq(decimal(-305L), "-3.05")
  for invalid in ["", "0.005", "1e2", "+42", "1000000000000", "", "1,000", "-"] {
    let denied = try {
      ignore(cents(invalid))
      false
    } catch {
      _ => true
    }
    assert_true(denied)
  }
}

///|
test "scope intersection and explicit deny" {
  let a : Json = {
    "person_scopes": ["sales"],
    "client_scopes": ["sales"],
    "agent_scopes": ["sales"],
  }
  assert_true(allowed(a, "sales"))
  assert_false(allowed(join(a, { "denied": ["sales"] }), "sales"))
  assert_false(allowed(join(a, { "person_scopes": [] }), "sales"))
  assert_false(allowed(join(a, { "client_scopes": [] }), "sales"))
  assert_false(allowed(join(a, { "agent_scopes": [] }), "sales"))
}

///|
test "system administrator receives wildcard scopes with explicit deny" {
  let a : Json = {
    "subject": "admin",
    "client": "console",
    "person_scopes": ["sales"],
    "client_scopes": ["sales"],
    "agent_scopes": ["sales"],
  }
  assert_true(allowed(a, "future.business.scope"))
  assert_false(allowed(join(a, { "denied": ["future.business.scope"] }), "future.business.scope"))
  assert_false(allowed(join(a, { "subject": "sales" }), "future.business.scope"))
}

///|
test "period filter, cancellation, duplicate and conflict" {
  let m : Json = {
    "code": "orders",
    "key": "id",
    "kind": "count",
    "date": "when",
    "states": ["OK"],
  }
  let r : Json = {
    "id": "A",
    "state": "OK",
    "when": "2026-11-01T00:00:00+08:00",
  }
  let res = aggregate(
    m,
    [
      r,
      r,
      join(r, { "id": "B", "state": "CANCELLED" }),
      join(r, { "id": "C", "when": "2026-12-01T00:00:00+08:00" }),
    ],
    "2026-11",
  )
  assert_eq(n(res, "value"), 1)
  let refused = try {
    ignore(aggregate(m, [r, join(r, { "extra": 1 })], "2026-11"))
    false
  } catch {
    _ => true
  }
  assert_true(refused)
}

///|
test "strict month input" {
  assert_true(valid_month("2026-12"))
  for bad in ["2026-13", "2026-00", "abc", "2026-1", "2026-01-02"] {
    assert_false(valid_month(bad))
  }
}

///|
test "definitions must be read only" {
  let refused = try {
    validate_spec({ "type": "write", "risk": "R0" })
    false
  } catch {
    _ => true
  }
  assert_true(refused)
}

///|
test "empty financial set differentiated from zero" {
  let m : Json = {
    "code": "gp",
    "key": "entry",
    "kind": "difference",
    "date": "when",
    "states": ["POSTED"],
    "left": "rev",
    "right": "cost",
  }
  let r : Json = {
    "entry": "F1",
    "state": "POSTED",
    "rev": "120.00",
    "cost": "120.00",
    "currency": "USD",
    "when": "2026-11-01T00:00:00+08:00",
  }
  assert_true(flag(aggregate(m, [], "2026-11"), "empty"))
  assert_eq(s(get(aggregate(m, [r], "2026-11"), "amounts"), "USD"), "0.00")
}

///|
test "assistant formats live metrics without JSON quotes" {
  let run : Json = {
    "result": {
      "metrics": [
        { "code": "order_count", "value": 2, "unit": "笔" },
        { "code": "posted_gross_profit", "amounts": { "CNY": "650.00" } },
      ],
    },
  }
  let answer = run_answer(run)
  assert_true(answer.contains("订单：2笔"))
  assert_true(answer.contains("毛利：650.00 CNY"))
  assert_false(answer.contains("\"650.00\""))
}

///|
test "assistant plan is bounded to the advertised capability" {
  let capabilities : Array[Json] = [
    {
      "code": "sales.customer_month",
      "risk": "R1",
      "subject": "customerId",
      "metrics": ["order_count"],
    },
  ]
  let plan : Json = {
    "action": "query",
    "capability": "sales.customer_month",
    "target": "C-102",
    "month": "2026-11",
    "metrics": ["order_count"],
    "note": "",
    "unsupported": false,
  }
  assert_true(valid_chat_plan(plan, capabilities))
  assert_false(valid_chat_plan(join(plan, { "capability": "finance.private" }), capabilities))
  assert_false(valid_chat_plan(join(plan, { "metrics": ["posted_gross_profit"] }), capabilities))
  assert_false(valid_chat_plan(join(plan, { "action": "preview" }), capabilities))
}

///|
test "registered no-parameter interface plans allow an empty query input" {
  let capabilities : Array[Json] = [
    {
      "code": "service-import.example.4",
      "risk": "R1",
      "subject": "interfaceId",
      "metrics": [],
      "period": false,
    },
  ]
  let plan : Json = {
    "action": "query",
    "capability": "service-import.example.4",
    "target": "",
    "month": "",
    "metrics": [],
    "note": "",
    "unsupported": false,
  }
  assert_true(valid_chat_plan(plan, capabilities))
  assert_false(valid_chat_plan(join(plan, { "target": "C-102" }), capabilities))
  assert_false(valid_chat_plan(join(plan, { "month": "2026-11" }), capabilities))
  assert_false(valid_chat_plan(join(plan, { "metrics": ["order_count"] }), capabilities))
}

///|
test "model config follows main base URL conventions" {
  assert_eq(model_endpoint({ "baseUrl": "https://api.example.com/v1" }), "https://api.example.com/v1/chat/completions")
  assert_eq(model_endpoint({ "baseUrl": "http://127.0.0.1:11434" }), "http://127.0.0.1:11434/v1/chat/completions")
  assert_eq(model_endpoint({ "baseUrl": "https://api.example.com/v1/chat/completions" }), "https://api.example.com/v1/chat/completions")
  assert_true(valid_model_url("http://127.0.0.1:11434/v1", "ollama"))
  assert_true(valid_model_url("https://api.example.com/v1", "openai-compatible"))
  assert_false(valid_model_url("http://192.168.1.8/v1", "openai-compatible"))
}

///|
test "model answer plans do not require a business capability" {
  let plan : Json = {
    "action": "answer",
    "capability": "",
    "target": "",
    "month": "",
    "metrics": [],
    "note": "根据权限内知识回答",
    "unsupported": false,
  }
  assert_true(valid_chat_plan(plan, []))
  assert_false(valid_chat_plan(join(plan, { "note": "" }), []))
  assert_false(valid_chat_plan(join(plan, { "capability": "finance.private" }), []))
}


///|
test "hybrid chunks respect structure length and overlap" {
  let mut text = "# 客户经营规则\n"
  for i in 0..<120 {
    text = text + "第" + i.to_string() + "段订单、出货与毛利说明。\n"
  }
  let chunks = split_chunks(text, "hybrid")
  assert_true(chunks.length() > 1)
  assert_true(chunks[0].contains("客户经营规则"))
  for chunk in chunks {
    assert_true(chunk.length() <= 901)
  }
  let overlap = overlap_suffix(chunks[0], 50)
  assert_true(chunks[1].contains(overlap))
}


///|
test "retrieval relevance is a readable bounded percentage" {
  let left = keyword_embedding("订单毛利")
  let right = keyword_embedding("订单")
  let prepared = prepare_vector(left)
  let score = similarity_score_prepared(prepared, right, true)
  assert_true(score >= 0 && score <= 100)
  assert_true(similarity_score_prepared(prepared, right, false) < score)
}

///|
test "registered interface schemas enforce nested types and bounds" {
  let schema : Json = {
    "type": "object",
    "properties": {
      "customerId": { "type": "string", "minLength": 3, "maxLength": 12 },
      "filters": {
        "type": "object",
        "properties": { "limit": { "type": "integer", "minimum": 1, "maximum": 10 } },
        "required": ["limit"],
      },
      "states": { "type": "array", "items": { "type": "string", "enum": ["OPEN", "CLOSED"] }, "maxItems": 2 },
    },
    "required": ["customerId", "filters"],
    "additionalProperties": false,
  }
  validate_interface_input(schema, { "customerId": "C-102", "filters": { "limit": 2 }, "states": ["OPEN"] })
  let invalidInputs : Array[Json] = [
    { "customerId": "C-102", "filters": { "limit": 0 } },
    { "customerId": "C-102", "filters": { "limit": 2.5 } },
    { "customerId": "C-102", "filters": { "limit": 2 }, "states": ["OTHER"] },
    { "customerId": "C-102", "filters": { "limit": 2 }, "extra": true },
  ]
  for input in invalidInputs {
    let denied = try {
      validate_interface_input(schema, input)
      false
    } catch {
      _ => true
    }
    assert_true(denied)
  }
}

///|
test "registered transport separates path query and body values" {
  let input : Json = { "customerId": "C/102", "month": "2026-11", "note": "a b" }
  let get = transport_request("/customers/{customerId}", "GET", input)
  assert_eq(get.0, "/customers/C%2F102?month=2026-11&note=a%20b")
  assert_eq(get.1, {})
  let post = transport_request("/customers/{customerId}", "POST", input)
  assert_eq(post.0, "/customers/C%2F102")
  assert_eq(obj(post.1).contains("customerId"), false)
  assert_eq(s(post.1, "month"), "2026-11")
  let projected = project_interface_output({ "items": [{ "id": "A", "secret": "x" }] }, { "fields": ["id"] })
  assert_eq(projected.stringify(), "{\"items\":[{\"id\":\"A\"}]}")
}

///|
test "role inheritance is bounded and disabled roots lose grants" {
  let roles : Array[Json] = [
    { "id": "parent", "parent_id": "", "status": "active", "scopes": ["read"], "denied": [] },
    { "id": "child", "parent_id": "parent", "status": "active", "scopes": ["write"], "denied": ["read"] },
  ]
  let inherited = role_closure(roles, "child")
  assert_eq(strings(get(inherited, "scopes")), ["write", "read"])
  assert_eq(strings(get(inherited, "denied")), ["read"])
  let disabled = role_closure([roles[0], join(roles[1], { "status": "disabled" })], "child")
  assert_eq(strings(get(disabled, "scopes")), [])
  let cycle = [join(roles[0], { "parent_id": "child" }), roles[1]]
  let denied = try {
    ignore(role_closure(cycle, "child"))
    false
  } catch {
    _ => true
  }
  assert_true(denied)
}

///|
test "unsupported model protocols remain disabled" {
  assert_false(supported_model_provider("deepseek"))
  assert_false(valid_model_url("https://api.deepseek.com/v1", "deepseek"))
  assert_true(supported_model_provider("openai-compatible"))
}

///|
test "local page paths preserve frontend routes and ignore query strings" {
  assert_eq(local_request_path("/"), "/")
  assert_eq(local_request_path("/?tab=services"), "/")
  assert_eq(local_request_path("/index.html?tab=services"), "/index.html")
  assert_eq(local_request_path("/assets/index.js?v=1"), "/assets/index.js")
}

///|
test "local login department matches the default identity preference" {
  // The demo console posts the login department explicitly; a direct API client that
  // omits the department header must resolve to the same identity.
  assert_eq(local_demo_department(), "sales-east")
  assert_eq(identity_department_preference("", true), local_demo_department())
  assert_eq(identity_department_preference("finance-only", true), "")
  assert_eq(identity_department_preference("", false), "")
}

///|
test "remote scan errors redact secrets and map driver failures" {
  assert_eq(
    remote_public_error("ORA-12154: connect failed for secret-value", secret="secret-value"),
    "T100_METADATA_CONNECTION_FAILED",
  )
  assert_eq(
    remote_public_error("connect ERPUSER/secret-value@db failed", secret="secret-value"),
    "T100_METADATA_CONNECTION_FAILED",
  )
  assert_eq(
    remote_public_error("worker failed with secret-value", secret="secret-value"),
    "worker failed with ***",
  )
  assert_eq(
    remote_public_error("T100_CONNECTION_PARAMETER_INVALID:password"),
    "T100_CONNECTION_PARAMETER_INVALID:password",
  )
}

///|
test "remote ref validation accepts plain refs and rejects unsafe values" {
  assert_true(remote_ref_valid(""))
  assert_true(remote_ref_valid("main"))
  assert_true(remote_ref_valid("release/2026.12"))
  assert_true(remote_ref_valid("refs/tags/v1.0.0"))
  assert_false(remote_ref_valid("-main"))
  assert_false(remote_ref_valid("main branch"))
  assert_false(remote_ref_valid("main\nnext"))
  assert_false(remote_ref_valid("a..b"))
  assert_false(remote_ref_valid("/main"))
  assert_false(remote_ref_valid("main/"))
  assert_false(remote_ref_valid("a//b"))
  assert_false(remote_ref_valid("a".repeat(256)))
}
///|
test "remote ref validation enforces git check-ref-format rules" {
  for valid in ["", "main", "release/2026.12", "refs/tags/v1.0.0", "feature@2"] {
    assert_true(remote_ref_valid(valid))
  }
  for invalid in [
    "-main", "main branch", "main\nnext", "a..b", "/main", "main/", "a//b",
    "@", "main~1", "main^", "a:b", "a?b", "a*b", "a[b", "a\\b", "a@{b",
    "main.", ".hidden", "refs/heads/foo.lock",
  ] {
    assert_false(remote_ref_valid(invalid))
  }
  assert_false(remote_ref_valid("a".repeat(256)))
}

///|
test "remote source parameter helpers reject unsafe values" {
  assert_true(remote_repository_valid("git@example.com:team/project.git"))
  assert_true(remote_repository_valid("ssh://git@example.com/team/project.git"))
  assert_false(remote_repository_valid("https://example.com/repo.git"))
  assert_false(remote_repository_valid("git@example.com:team/project.git\n"))
  assert_false(remote_repository_valid("git@example.com:team/project name.git"))
  assert_true(remote_host_valid("db.internal"))
  assert_true(remote_host_valid("10.0.0.8"))
  assert_true(remote_host_valid("::1"))
  assert_false(remote_host_valid("-oProxyCommand=sh"))
  assert_false(remote_host_valid("host name"))
  assert_false(remote_host_valid("host/path"))
  assert_true(remote_username_valid("scanner_01"))
  assert_false(remote_username_valid("-root"))
  assert_false(remote_username_valid("root\nnext"))
  assert_false(remote_username_valid(""))
  assert_true(remote_root_path_valid("examples/demo-project", "local"))
  assert_true(remote_root_path_valid("/opt/app", "sftp"))
  assert_false(remote_root_path_valid("/opt/app\nrm", "sftp"))
  assert_false(remote_root_path_valid("/opt/../etc", "sftp"))
  assert_false(remote_root_path_valid("/opt/my app", "sftp"))
  assert_true(remote_endpoint_valid("https://erp.example.com/api"))
  assert_false(remote_endpoint_valid("https://user:pass@erp.example.com"))
  assert_false(remote_endpoint_valid("https://erp.example.com/path?x=1"))
  assert_false(remote_endpoint_valid("https://erp.example.com/path#frag"))
  assert_false(remote_endpoint_valid("http://erp.example.com"))
}

///|
test "remote endpoints reject malformed identifiers with not-found errors" {
  let admin : Json = {
    "id": "binding-admin",
    "subject": "admin",
    "department": "sales-east",
    "client": "console",
    "person_scopes": ["catalog"],
    "client_scopes": ["catalog"],
    "agent_scopes": ["catalog"],
  }
  let scanView = try {
    ignore(remote_scan_view(admin, "not-a-uuid"))
    ""
  } catch {
    Reject(_, code) => code
    _ => "UNEXPECTED"
  }
  assert_eq(scanView, "REMOTE_SCAN_NOT_FOUND")
  let cancel = try {
    ignore(cancel_remote_scan(admin, ({ "id": "not-a-uuid" } : Json)))
    ""
  } catch {
    Reject(_, code) => code
    _ => "UNEXPECTED"
  }
  assert_eq(cancel, "REMOTE_SCAN_NOT_FOUND")
  let resultView = try {
    ignore(remote_result_view(admin, "not-a-uuid"))
    ""
  } catch {
    Reject(_, code) => code
    _ => "UNEXPECTED"
  }
  assert_eq(resultView, "REMOTE_RESULT_NOT_FOUND")
  let resultStatus = try {
    ignore(remote_result_status(admin, ({ "id": "not-a-uuid", "action": "disable" } : Json)))
    ""
  } catch {
    Reject(_, code) => code
    _ => "UNEXPECTED"
  }
  assert_eq(resultStatus, "REMOTE_RESULT_NOT_FOUND")
  let deleteSource = try {
    ignore(delete_remote_source(admin, ({ "id": "not-a-uuid" } : Json)))
    ""
  } catch {
    Reject(_, code) => code
    _ => "UNEXPECTED"
  }
  assert_eq(deleteSource, "REMOTE_SOURCE_NOT_FOUND")
}
///|
fn control_update_value(b : Json) -> Json {
  try {
    control_update(b)
  } catch {
    _ => @json.null
  }
}

///|
fn control_update_code(b : Json) -> String {
  try {
    ignore(control_update(b))
    ""
  } catch {
    Reject(_, code) => code
    _ => "UNEXPECTED"
  }
}

///|
test "granular kill switches block only their own action" {
  let open : Json = {
    "writes": true,
    "stop_new_tasks": false,
    "stop_new_dryrun": false,
    "capability_write_kills": Json::array([]),
    "revision": 3,
  }
  assert_eq(control_block(open, "task", "crm.customer_note_update"), "")
  assert_eq(control_block(open, "dryrun", "crm.customer_note_update"), "")
  assert_eq(control_block(open, "commit", "crm.customer_note_update"), "")
  let tasks = join(open, { "stop_new_tasks": true })
  assert_eq(control_block(tasks, "task", ""), "TASKS_PAUSED")
  assert_eq(control_block(tasks, "dryrun", "crm.customer_note_update"), "")
  assert_eq(control_block(tasks, "commit", "crm.customer_note_update"), "")
  let dryrun = join(open, { "stop_new_dryrun": true })
  assert_eq(control_block(dryrun, "task", ""), "")
  assert_eq(
    control_block(dryrun, "dryrun", "crm.customer_note_update"),
    "DRYRUN_PAUSED",
  )
  assert_eq(control_block(dryrun, "commit", "crm.customer_note_update"), "")
  let paused = join(open, { "writes": false })
  assert_eq(control_block(paused, "dryrun", "crm.customer_note_update"), "")
  assert_eq(control_block(paused, "commit", "crm.customer_note_update"), "WRITE_PAUSED")
  let killed = join(paused, {
    "capability_write_kills": Json::array([Json::string("crm.customer_note_update")]),
  })
  assert_eq(
    control_block(killed, "dryrun", "crm.customer_note_update"),
    "CAPABILITY_PAUSED",
  )
  assert_eq(
    control_block(killed, "commit", "crm.customer_note_update"),
    "CAPABILITY_PAUSED",
  )
  assert_eq(control_block(killed, "dryrun", "sales.customer_month"), "")
  assert_eq(control_block(killed, "commit", "sales.customer_month"), "WRITE_PAUSED")
  assert_eq(control_block(open, "unknown", "crm.customer_note_update"), "")
  let refused = try {
    enforce_control(killed, "commit", "crm.customer_note_update")
    ""
  } catch {
    Reject(_, code) => code
    _ => "UNEXPECTED"
  }
  assert_eq(refused, "CAPABILITY_PAUSED")
  let allowed = try {
    enforce_control(open, "task", "")
    "OK"
  } catch {
    _ => "UNEXPECTED"
  }
  assert_eq(allowed, "OK")
}

///|
test "control view and partial updates are validated and normalized" {
  let cfg : Json = {
    "writes": true,
    "stop_new_tasks": true,
    "stop_new_dryrun": false,
    "capability_write_kills": Json::array([Json::string("crm.customer_note_update")]),
    "revision": 7,
  }
  let view = control_view(cfg)
  assert_true(flag(view, "writes"))
  assert_true(flag(view, "stopNewTasks"))
  assert_false(flag(view, "stopNewDryrun"))
  assert_eq(strings(get(view, "capabilityWriteKills")), ["crm.customer_note_update"])
  assert_eq(n(view, "revision"), 7)
  let update = control_update_value({
    "stopNewDryrun": true,
    "capabilityWriteKills": Json::array([
      Json::string("b.capability"),
      Json::string("a.capability"),
      Json::string("b.capability"),
    ]),
  })
  assert_eq(get(update, "stopNewDryrun"), Json::boolean(true))
  assert_eq(strings(get(update, "capabilityWriteKills")), ["b.capability", "a.capability"])
  assert_false(obj(update).contains("writes"))
  assert_eq(control_update_code({ "writes": true }), "")
  assert_eq(control_update_code({}), "INVALID_CONTROL")
  assert_eq(control_update_code({ "writes": "yes" }), "INVALID_CONTROL")
  assert_eq(control_update_code({ "unknownSwitch": true }), "INVALID_CONTROL")
  assert_eq(control_update_code({ "capabilityWriteKills": "crm.customer_note_update" }), "INVALID_CONTROL")
  assert_eq(control_update_code({ "capabilityWriteKills": Json::array([Json::string("bad code")]) }), "INVALID_CONTROL")
  assert_eq(control_update_code({ "capabilityWriteKills": Json::array([Json::boolean(true)]) }), "INVALID_CONTROL")
  assert_eq(control_update_code({ "capabilityWriteKills": Json::array([]) }), "")
}

///|
fn semantic_planner_capabilities() -> Array[Json] {
  [
    {
      "code": "sales.customer_month",
      "name": "客户月度经营核对",
      "risk": "R1",
      "subject": "customerId",
      "metrics": ["order_count", "shipment_count", "posted_gross_profit"],
      "period": true,
    },
    {
      "code": "procurement.supplier_month",
      "name": "供应商采购入库核对",
      "risk": "R1",
      "subject": "supplierId",
      "metrics": ["purchase_count", "receipt_count"],
      "period": true,
      "keywords": ["供应商", "采购", "入库"],
      "metricInfo": [
        { "code": "purchase_count", "label": "采购订单", "keywords": ["采购", "下单"] },
        { "code": "receipt_count", "label": "入库单数", "keywords": ["入库", "收货"] },
      ],
    },
  ]
}

///|
test "semantic planner selects configured capability and metrics without code changes" {
  let capabilities = semantic_planner_capabilities()
  let legacy = local_chat_plan("查询 C-102 2026-11 订单", capabilities)
  assert_eq(s(legacy, "capability"), "sales.customer_month")
  assert_eq(strings(get(legacy, "metrics")), ["order_count"])
  assert_eq(s(legacy, "target"), "C-102")
  assert_eq(s(legacy, "month"), "2026-11")
  assert_true(valid_chat_plan(legacy, capabilities))

  let receipt = local_chat_plan("查询 V-102 2026-11 入库单和采购订单", capabilities)
  assert_eq(s(receipt, "action"), "query")
  assert_eq(s(receipt, "capability"), "procurement.supplier_month")
  assert_eq(strings(get(receipt, "metrics")), ["purchase_count", "receipt_count"])
  assert_eq(s(receipt, "target"), "V-102")
  assert_eq(s(receipt, "month"), "2026-11")
  assert_true(valid_chat_plan(receipt, capabilities))

  let receiving = local_chat_plan("查询 V-102 2026-11 收货", capabilities)
  assert_eq(s(receiving, "capability"), "procurement.supplier_month")
  assert_eq(strings(get(receiving, "metrics")), ["receipt_count"])
  assert_true(valid_chat_plan(receiving, capabilities))

  let shipment = local_chat_plan("查询 C-102 2026-11 发货", capabilities)
  assert_eq(s(shipment, "capability"), "sales.customer_month")
  assert_eq(strings(get(shipment, "metrics")), ["shipment_count"])
}

///|
test "metric semantic matching prefers configured keywords over legacy table" {
  let metric : Json = {
    "code": "receipt_count",
    "label": "入库单数",
    "keywords": ["入库", "收货"],
  }
  assert_true(metric_semantic_match(metric, "receipt_count", "查询入库明细"))
  assert_true(metric_semantic_match(metric, "receipt_count", "查看入库单数"))
  assert_false(metric_semantic_match(metric, "receipt_count", "查询订单"))
  let legacy : Json = { "code": "purchase_count" }
  assert_true(metric_semantic_match(legacy, "purchase_count", "采购情况"))
  assert_false(metric_semantic_match(legacy, "purchase_count", "订单"))
  assert_eq(
    capability_semantic_score(
      semantic_planner_capabilities()[1],
      "查询采购入库",
    ),
    8,
  )
}

///|
test "assistant formats configured metric labels and keeps legacy names" {
  let run : Json = {
    "result": {
      "metrics": [
        { "code": "receipt_count", "value": 3, "unit": "笔", "label": "入库单数" },
        { "code": "order_count", "value": 2, "unit": "笔" },
      ],
    },
  }
  let answer = run_answer(run)
  assert_true(answer.contains("入库单数：3笔"))
  assert_true(answer.contains("订单：2笔"))
}

///|
test "aggregate carries configured metric label" {
  let m : Json = {
    "code": "receipt_count",
    "key": "id",
    "kind": "count",
    "date": "when",
    "states": ["CONFIRMED"],
    "source": "purchases",
    "label": "入库单数",
  }
  let row : Json = {
    "id": "R1",
    "state": "CONFIRMED",
    "when": "2026-11-02T00:00:00+08:00",
  }
  let result = aggregate(m, [row], "2026-11")
  assert_eq(s(result, "label"), "入库单数")
  assert_eq(n(result, "value"), 1)
  let unlabeled = aggregate(join(m, { "label": "" }), [row], "2026-11")
  assert_eq(s(unlabeled, "label"), "")
  assert_eq(n(unlabeled, "value"), 1)
}

///|
fn role_error_code(f : () -> Unit raise) -> String {
  try {
    f()
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
}

///|
test "role hierarchy validation catches cycles, gaps and over-deep chains" {
  let roles : Array[Json] = [
    { "id": "root", "parent_id": "", "status": "active", "scopes": ["a"], "denied": [] },
    { "id": "middle", "parent_id": "root", "status": "active", "scopes": ["b"], "denied": [] },
    { "id": "leaf", "parent_id": "middle", "status": "active", "scopes": ["c"], "denied": [] },
  ]
  assert_eq(role_chain_depth(roles, "new", ""), 1)
  assert_eq(role_chain_depth(roles, "new", "root"), 2)
  assert_eq(role_chain_depth(roles, "new", "leaf"), 4)
  assert_eq(
    role_error_code(() => {
      ignore(role_chain_depth(roles, "root", "leaf"))
    }),
    "ROLE_HIERARCHY_CYCLE",
  )
  assert_eq(
    role_error_code(() => {
      ignore(role_chain_depth(roles, "new", "missing"))
    }),
    "ROLE_PARENT_INVALID",
  )
  let cyclic : Array[Json] = [
    join(roles[0], { "parent_id": "leaf" }),
    roles[1],
    roles[2],
  ]
  assert_eq(
    role_error_code(() => {
      ignore(role_closure(cyclic, "leaf"))
    }),
    "ROLE_HIERARCHY_CYCLE",
  )
  let chain : Array[Json] = []
  for i in 0..<ROLE_HIERARCHY_MAX_ROLES {
    let parent = if i == 0 { "" } else { "role-\{i - 1}" }
    chain.push(
      {
        "id": "role-\{i}",
        "parent_id": parent,
        "status": "active",
        "scopes": [],
        "denied": [],
      },
    )
  }
  ignore(role_closure(chain, "role-\{ROLE_HIERARCHY_MAX_ROLES - 1}"))
  assert_eq(
    role_chain_depth(chain, "role-new", "role-\{ROLE_HIERARCHY_MAX_ROLES - 2}"),
    ROLE_HIERARCHY_MAX_ROLES,
  )
  assert_eq(
    role_error_code(() => {
      ignore(
        role_chain_depth(chain, "role-new", "role-\{ROLE_HIERARCHY_MAX_ROLES - 1}"),
      )
    }),
    "ROLE_HIERARCHY_DEPTH",
  )
  let extended = chain.copy()
  extended.push(
    {
      "id": "role-\{ROLE_HIERARCHY_MAX_ROLES}",
      "parent_id": "role-\{ROLE_HIERARCHY_MAX_ROLES - 1}",
      "status": "active",
      "scopes": [],
      "denied": [],
    },
  )
  assert_eq(
    role_error_code(() => {
      ignore(role_closure(extended, "role-\{ROLE_HIERARCHY_MAX_ROLES}"))
    }),
    "ROLE_HIERARCHY_DEPTH",
  )
}

///|
test "role scope and id validation reject malformed values" {
  let list = role_scope_list(
    {
      "scopes": ["catalog", "qa.extra.scope", "192.168.10.250.getemployee"],
      "denied": [],
    },
    "scopes",
  )
  assert_eq(list.length(), 3)
  assert_eq(role_scope_list({ "denied": [] }, "scopes").length(), 0)
  assert_eq(
    role_scope_list(
      {
        "scopes": ["catalog"],
        "denied": ["sales.customer_month#posted_gross_profit"],
      },
      "denied",
    ).length(),
    1,
  )
  for bad in ["", " ", "bad scope", "catalog,approve", "*", "a\tb", "角色", "..."] {
    assert_eq(
      role_error_code(() => {
        ignore(role_scope_list({ "scopes": [bad] }, "scopes"))
      }),
      "INVALID_ROLE_SCOPE",
    )
  }
  assert_eq(
    role_error_code(() => {
      ignore(role_scope_list({ "scopes": "catalog" }, "scopes"))
    }),
    "INVALID_ROLE_SCOPE",
  )
  assert_eq(
    role_error_code(() => {
      ignore(role_scope_list({ "scopes": [1] }, "scopes"))
    }),
    "INVALID_ROLE_SCOPE",
  )
  assert_eq(
    role_error_code(() => {
      ignore(role_scope_list({ "scopes": null }, "scopes"))
    }),
    "INVALID_ROLE_SCOPE",
  )
  assert_eq(
    role_error_code(() => {
      ignore(role_scope_list({ "scopes": ["catalog", "catalog"] }, "scopes"))
    }),
    "DUPLICATE_ROLE_SCOPE",
  )
  let long = StringBuilder()
  while long.to_string().length() < 161 {
    long.write_string("a")
  }
  assert_eq(
    role_error_code(() => {
      ignore(role_scope_list({ "scopes": [long.to_string()] }, "scopes"))
    }),
    "INVALID_ROLE_SCOPE",
  )
  assert_true(valid_role_id("role-123e4567-e89b-12d3-a456-426614174000"))
  assert_true(valid_role_id("qa-cycle-a"))
  assert_false(valid_role_id(""))
  assert_false(valid_role_id("bad role"))
  assert_false(valid_role_id("role/child"))
  let longId = StringBuilder()
  while longId.to_string().length() < 129 {
    longId.write_string("a")
  }
  assert_false(valid_role_id(longId.to_string()))
  assert_true(valid_role_scope("192.168.10.250.getemployee"))
  assert_true(valid_role_scope("org.manage"))
  assert_true(valid_role_scope("sales.customer_month#posted_gross_profit"))
  assert_false(valid_role_scope("..."))
}
///|
test "role delegation ceiling covers grants and explicit denies" {
  let closure : Json = {
    "scopes": ["sales.customer_month", "org.manage"],
    "denied": ["approve"],
  }
  let allow : (String) -> Bool = scope => {
    scope == "sales.customer_month" || scope == "org.manage" || scope == "approve"
  }
  assert_true(role_within_delegation(closure, allow))
  assert_false(
    role_within_delegation(join(closure, { "scopes": ["catalog"] }), allow),
  )
  assert_false(
    role_within_delegation(join(closure, { "denied": ["audit"] }), allow),
  )
  let no_approve : (String) -> Bool = scope => scope != "approve"
  assert_false(role_within_delegation(closure, no_approve))
  assert_true(
    role_within_delegation({ "scopes": [], "denied": [] }, no_approve),
  )
}

///|
test "delegated audience tokens cannot be exchanged as subject credentials" {
  assert_true(delegation_exchange_subject_allowed("Bearer interactive-token"))
  assert_true(delegation_exchange_subject_allowed(""))
  assert_false(delegation_exchange_subject_allowed("Bearer mbd_0123456789abcdef"))
}

///|
test "department managers only see grantable and assigned role definitions" {
  let roles : Array[Json] = [
    { "id": "employee", "parent_id": "", "status": "active", "scopes": ["sales.customer_month"], "denied": [] },
    { "id": "manager", "parent_id": "employee", "status": "active", "scopes": ["org.manage"], "denied": [] },
    { "id": "admin", "parent_id": "manager", "status": "active", "scopes": ["catalog"], "denied": [] },
    { "id": "restricted", "parent_id": "", "status": "active", "scopes": [], "denied": ["audit"] },
    { "id": "disabled", "parent_id": "", "status": "disabled", "scopes": ["catalog"], "denied": [] },
  ]
  let allow : (String) -> Bool = scope => {
    scope == "sales.customer_month" || scope == "org.manage"
  }
  let assignments : Array[Json] = [
    { "subject": "qa", "department": "sales-east", "role_id": "admin" },
  ]
  let visible = manager_visible_roles(roles, assignments, allow)
  let ids = visible.map(role => s(role, "id"))
  assert_true(ids.contains("employee"))
  assert_true(ids.contains("manager"))
  assert_true(ids.contains("admin"))
  assert_false(ids.contains("restricted"))
  assert_false(ids.contains("disabled"))
  let assigned_only = manager_visible_roles(roles, assignments, _ => false)
  let assigned_ids = assigned_only.map(role => s(role, "id"))
  assert_eq(assigned_ids.length(), 3)
  assert_true(assigned_ids.contains("employee"))
  assert_true(assigned_ids.contains("manager"))
  assert_true(assigned_ids.contains("admin"))
  let disabled_assigned = manager_visible_roles(
    roles,
    [{ "role_id": "disabled" }],
    _ => false,
  )
  assert_eq(disabled_assigned.map(role => s(role, "id")), ["disabled"])
}

///|
test "assignable roles reject disabled or missing roots and skip disabled parents" {
  let roles : Array[Json] = [
    { "id": "root", "parent_id": "", "status": "active", "scopes": ["a"], "denied": ["x"] },
    { "id": "middle", "parent_id": "root", "status": "disabled", "scopes": ["b"], "denied": ["y"] },
    { "id": "leaf", "parent_id": "middle", "status": "active", "scopes": ["c"], "denied": [] },
    { "id": "disabled", "parent_id": "", "status": "disabled", "scopes": ["catalog"], "denied": [] },
  ]
  assert_eq(s(assignable_role(roles, "leaf"), "id"), "leaf")
  assert_eq(
    role_error_code(() => {
      ignore(assignable_role(roles, "disabled"))
    }),
    "ROLE_DISABLED",
  )
  assert_eq(
    role_error_code(() => {
      ignore(assignable_role(roles, "missing"))
    }),
    "ROLE_HIERARCHY_BROKEN",
  )
  let closure = role_closure(roles, "leaf")
  assert_eq(strings(get(closure, "scopes")), ["c", "a"])
  assert_eq(strings(get(closure, "denied")), ["x"])
}

///|
test "runtime tool catalog exposes archived tools and rejects forged ids" {
  let id = "11111111-2222-3333-4444-555555555555"
  let row : Json = { "id": id, "version": 2 }
  assert_eq(dynamic_tool_mcp_name(row), "tool_" + id)
  assert_eq(dynamic_tool_mcp_tool_id("tool_" + id), id)
  for name in ["", "tool", "sales_customer_month", "tool_sales_customer_month", "tool_" + id + "x"] {
    let code = try {
      ignore(dynamic_tool_mcp_tool_id(name))
      ""
    } catch {
      Reject(_, reason) => reason
      _ => "OTHER"
    }
    assert_eq(code, "TOOL_NOT_ALLOWED")
  }
  // A name is built from a uuid, so a caller cannot smuggle a path separator or
  // any other character through the machine-facing catalog.
  let rejectedName = try {
    ignore(dynamic_tool_mcp_name({ "id": id + "/../../etc/passwd" }))
    false
  } catch { _ => true }
  assert_true(rejectedName)
  // An empty or non-uuid id must never yield a usable machine tool name.
  for badId in ["", "not-a-uuid", "tool_00000000-0000-0000-0000-000000000000", "x"] {
    let rejected = try {
      ignore(dynamic_tool_mcp_name({ "id": badId }))
      false
    } catch { _ => true }
    assert_true(rejected)
  }
}

///|
test "runtime tool schema stays a closed plain object contract" {
  let code : Json = {
    "requestSchema": {
      "type": "object",
      "properties": { "customerId": { "type": "string" } },
      "required": ["customerId"],
    },
  }
  let projected = dynamic_tool_mcp_input_schema(code)
  assert_eq(obj(projected).contains("type"), true)
  assert_eq(obj(projected).contains("properties"), true)
  assert_eq(obj(projected).contains("required"), true)
  assert_eq(obj(get(projected, "properties")).contains("customerId"), true)
  let badSchemas : Array[Json] = [{ "type": "array", "items": {} }, { "type": "object", "properties": [] }, { "type": "string" }]
  for bad in badSchemas {
    let rejected = try {
      ignore(dynamic_tool_mcp_input_schema({ "requestSchema": bad }))
      false
    } catch { _ => true }
    assert_true(rejected)
  }
}

///|
test "dynamic tool DSL is data-only and bounded" {
  let code : Json = {
    "language": "moonbridge-tool/v1", "name": "客户订单摘要", "description": "只读摘要",
    "requestSchema": { "type": "object", "properties": { "customerId": { "type": "string" } }, "required": ["customerId"] },
    "steps": [
      { "op": "interface", "interfaceId": "demo.sales.orders", "input": { "customerId": "$input.customerId" }, "as": "orders" },
      { "op": "project", "fields": ["orderId"] },
      { "op": "limit", "count": 2 },
    ],
  }
  validate_tool_code(code)
  assert_eq(tool_resolve({ "customerId": "$input.customerId" }, { "customerId": "C-102" }).stringify(), "{\"customerId\":\"C-102\"}")
  assert_eq(limited_items({ "items": [{ "id": 1 }, { "id": 2 }, { "id": 3 }] }, 2).stringify(), "{\"items\":[{\"id\":1},{\"id\":2}],\"total\":2}")
  let denied = try {
    validate_tool_code(join(code, { "steps": [{ "op": "shell", "command": "whoami" }] }))
    false
  } catch { _ => true }
  assert_true(denied)
}

///|
test "SOAP adapter parses reviewed flat rows and escapes input" {
  let xml = "<soap:Envelope xmlns:soap=\"http://schemas.xmlsoap.org/soap/envelope/\"><soap:Body><queryResponse><item><orderId>A&amp;1</orderId><department>sales-east</department></item><item><orderId>A2</orderId><department>sales-east</department></item></queryResponse></soap:Body></soap:Envelope>"
  let rows = parse_soap_rows(xml, "item")
  assert_eq(rows.length(), 2)
  assert_eq(s(rows[0], "orderId"), "A&1")
  assert_eq(s(rows[1], "department"), "sales-east")
  let nestedXml = "<soap:Envelope xmlns:soap=\"http://schemas.xmlsoap.org/soap/envelope/\"><soap:Body><queryResponse><item><orderId>N1</orderId><party><department>sales-east</department><contacts><phone>10086</phone><phone>10010</phone></contacts></party></item></queryResponse></soap:Body></soap:Envelope>"
  let nested = parse_soap_rows(nestedXml, "item")
  assert_eq(str(json_path(nested[0], "party.department")), "sales-east")
  assert_eq(arr(get(json_path(nested[0], "party.contacts"), "phone")).length(), 2)
  let envelope = soap_envelope("query", "http://tempuri.org/", { "customerId": "A&B<" })
  assert_true(envelope.contains("A&amp;B&lt;"))
  assert_true(valid_xml_name("queryCustomerOrders"))
  assert_false(valid_xml_name("query;delete"))
  let denied = try {
    ignore(parse_soap_rows("<item><id>1</item>", "item"))
    false
  } catch { _ => true }
  assert_true(denied)
}

///|
test "dynamic tool promotion threshold is validated at startup" {
  let previous = @env.get_env_var("MB_TOOL_PROMOTE_CALLS")
  defer {
    match previous {
      Some(value) => @env.set_env_var("MB_TOOL_PROMOTE_CALLS", value)
      None => @env.unset_env_var("MB_TOOL_PROMOTE_CALLS")
    }
  }
  @env.unset_env_var("MB_TOOL_PROMOTE_CALLS")
  assert_eq(tool_promote_calls(), 20)
  @env.set_env_var("MB_TOOL_PROMOTE_CALLS", "1")
  assert_eq(tool_promote_calls(), 1)
  for invalid in ["", "0", "100001", "abc", "1.5"] {
    @env.set_env_var("MB_TOOL_PROMOTE_CALLS", invalid)
    let code = try {
      ignore(tool_promote_calls())
      ""
    } catch {
      Reject(_, reason) => reason
      _ => "OTHER"
    }
    assert_eq(code, "TOOL_CONFIG_INVALID")
  }
}

///|
test "dynamic tool invocation re-checks lifecycle at execution time" {
  let owner : Json = { "status": "TEMPORARY_ACTIVE", "binding": "binding-owner" }
  assert_true(dynamic_tool_invocable(owner, "binding-owner"))
  assert_false(dynamic_tool_invocable(owner, "binding-other"))
  let pending : Json = { "status": "PENDING_APPROVAL", "binding": "binding-owner" }
  assert_true(dynamic_tool_invocable(pending, "binding-owner"))
  assert_false(dynamic_tool_invocable(pending, "binding-other"))
  let archived : Json = { "status": "PROJECT_ACTIVE", "binding": "binding-owner" }
  assert_true(dynamic_tool_invocable(archived, "binding-owner"))
  assert_true(dynamic_tool_invocable(archived, "binding-other"))
  for status in [
    "SUSPENDED", "REJECTED", "SANDBOX_QUEUED", "SANDBOX_FAILED", "UNKNOWN", "",
  ] {
    for binding in ["binding-owner", "binding-other"] {
      assert_false(
        dynamic_tool_invocable({ "status": status, "binding": "binding-owner" }, binding),
      )
    }
  }
}

///|
test "dynamic tool sandbox completion stays conditional on queued generation" {
  let success = dynamic_tool_sandbox_success_sql()
  assert_true(success.contains("status='SANDBOX_QUEUED'"))
  assert_true(success.contains("version=($1::jsonb->>'version')::int"))
  assert_true(success.contains("contract_hash=$1::jsonb->>'expectedContract'"))
  assert_true(success.contains("binding=($1::jsonb->>'binding')::uuid"))
  assert_true(success.contains("returning to_jsonb(dynamic_tools)"))
  let failure = dynamic_tool_sandbox_failure_sql()
  assert_true(failure.contains("status='SANDBOX_QUEUED'"))
  assert_true(failure.contains("version=($1::jsonb->>'version')::int"))
  assert_true(failure.contains("binding=($1::jsonb->>'binding')::uuid"))
  assert_true(failure.contains("department=$1::jsonb->>'department'"))
}

///|
test "dynamic tool DSL validates projection fields, step order and schema shape" {
  let base : Json = {
    "language": "moonbridge-tool/v1",
    "name": "客户订单摘要",
    "description": "只读摘要",
    "requestSchema": {
      "type": "object",
      "properties": { "customerId": { "type": "string" } },
      "required": ["customerId"],
    },
    "steps": [
      { "op": "interface", "interfaceId": "demo.sales.orders", "input": { "customerId": "$input.customerId" }, "as": "orders" },
      { "op": "project", "fields": ["orderId"] },
      { "op": "limit", "count": 2 },
    ],
  }
  validate_tool_code(base)
  let cases : Array[(Json, String)] = [
    (
      join(base, {
        "steps": [
          { "op": "interface", "interfaceId": "demo.sales.orders", "input": {}, "as": "orders" },
          { "op": "project", "fields": ["orderId", 7] },
        ],
      }),
      "TOOL_FIELD_INVALID",
    ),
    (
      join(base, {
        "steps": [
          { "op": "interface", "interfaceId": "demo.sales.orders", "input": {}, "as": "orders" },
          { "op": "project", "fields": ["orderId", ""] },
        ],
      }),
      "TOOL_FIELD_INVALID",
    ),
    (
      join(base, {
        "steps": [
          { "op": "interface", "interfaceId": "demo.sales.orders", "input": {}, "as": "orders" },
          { "op": "project", "fields": "orderId" },
        ],
      }),
      "TOOL_PROJECTION_LIMIT",
    ),
    (
      join(base, {
        "steps": [
          { "op": "project", "fields": ["orderId"] },
          { "op": "interface", "interfaceId": "demo.sales.orders", "input": {}, "as": "orders" },
        ],
      }),
      "TOOL_TRANSFORM_ORDER",
    ),
    (
      join(base, {
        "steps": [
          { "op": "limit", "count": 2 },
          { "op": "interface", "interfaceId": "demo.sales.orders", "input": {}, "as": "orders" },
        ],
      }),
      "TOOL_TRANSFORM_ORDER",
    ),
    (
      join(base, {
        "steps": [
          { "op": "interface", "interfaceId": "demo.sales.orders", "input": {}, "as": "orders" },
          { "op": "interface", "interfaceId": "demo.sales.orders", "input": {}, "as": "orders" },
        ],
      }),
      "TOOL_RESULT_DUPLICATE",
    ),
    (
      join(base, {
        "requestSchema": {
          "type": "object",
          "properties": { "customerId": { "type": "string" } },
          "required": "customerId",
        },
      }),
      "TOOL_SCHEMA_INVALID",
    ),
    (
      join(base, {
        "requestSchema": {
          "type": "object",
          "properties": { "customerId": { "type": 7 } },
        },
      }),
      "TOOL_SCHEMA_INVALID",
    ),
  ]
  for item in cases {
    let (candidate, expected) = item
    let got = try {
      validate_tool_code(candidate)
      ""
    } catch {
      Reject(_, code) => code
      _ => "OTHER"
    }
    assert_eq(got, expected)
  }
  let schemaRejected = try {
    ignore(
      dynamic_tool_mcp_schema({
        "type": "object",
        "properties": { "name": { "type": "string" } },
        "required": "name",
      }, 0),
    )
    ""
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
  assert_eq(schemaRejected, "TOOL_SCHEMA_INVALID")
}
///|
fn allowed_legacy_reference(a : Json, scope : String) -> Bool {
  if system_admin(a) {
    return !strings(get(a, "denied")).contains(scope)
  }
  !strings(get(a, "denied")).contains(scope) &&
  @kernel.effective_scopes(
    strings(get(a, "person_scopes")),
    strings(get(a, "agent_scopes")),
    strings(get(a, "client_scopes")),
    [scope],
  ).contains(scope)
}

///|
test "allowed single-scope check matches effective scope intersection" {
  let base : Json = {
    "person_scopes": ["sales", "report", "audit", "sales"],
    "agent_scopes": ["sales", "report", "audit"],
    "client_scopes": ["sales", "report"],
  }
  let actors : Array[Json] = [
    base,
    join(base, { "denied": ["audit"] }),
    join(base, { "denied": ["sales"] }),
    join(base, { "denied": [] }),
    join(base, { "denied": "report" }),
    join(base, { "person_scopes": [] }),
    join(base, { "agent_scopes": [] }),
    join(base, { "client_scopes": [] }),
    join(base, { "client_scopes": ["sales", 7, @json.null] }),
    join(base, { "person_scopes": ["sales", "", 7] }),
    join(
      {
        "subject": "admin",
        "client": "console",
        "denied": ["audit"],
      },
      {
        "person_scopes": ["sales"],
        "agent_scopes": ["sales"],
        "client_scopes": ["sales"],
      },
    ),
  ]
  let scopes = ["", "sales", "report", "audit", "future.business.scope", "7"]
  for actor in actors {
    for scope in scopes {
      assert_eq(allowed(actor, scope), allowed_legacy_reference(actor, scope))
    }
  }
  // Metric-level deny entries keep the exact `capability#metric` key.
  let denied : Json = join(base, { "denied": ["demo.sales.orders#profit"] })
  assert_false(metric_allowed(denied, "demo.sales.orders", "profit"))
  assert_true(metric_allowed(denied, "demo.sales.orders", "orders"))
}
