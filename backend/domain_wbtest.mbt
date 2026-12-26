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
  let score = similarity_score(left, right, true)
  assert_true(score >= 0 && score <= 100)
  assert_true(similarity_score(left, right, false) < score)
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
