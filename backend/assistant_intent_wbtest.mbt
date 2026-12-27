///|
fn intent_test_capabilities() -> Array[Json] {
  [
    {
      "code": "sales.customer_month",
      "name": "客户经营查询",
      "risk": "R1",
      "subject": "customerId",
      "metrics": ["order_count", "posted_gross_profit"],
      "period": true,
      "keywords": ["客户", "订单", "利润", "毛利"],
      "metricInfo": [
        { "code": "order_count", "label": "订单", "keywords": ["订单"] },
        { "code": "posted_gross_profit", "label": "毛利", "keywords": ["利润", "毛利"] },
      ],
    },
    {
      "code": "crm.customer_note_update",
      "name": "客户备注修改",
      "risk": "R2",
      "subject": "customerId",
      "metrics": [],
      "period": false,
      "keywords": ["客户", "备注"],
      "metricInfo": [],
    },
  ]
}

///|
test "intent help never enters knowledge retrieval" {
  let frame = decide_intent(heuristic_intent_frame("你能做什么", intent_test_capabilities(), []), default_intent_policy(), query="你能做什么")
  assert_eq(s(frame, "primaryIntent"), "HELP")
  assert_eq(intent_route(frame), "DIRECT_ANSWER")
  assert_false(intent_needs_knowledge(frame))
  assert_eq(n(frame, "confidencePercent"), 99)
}

///|
test "intent distinguishes knowledge, business and general conversation" {
  let knowledge = decide_intent(heuristic_intent_frame("公司的请假制度是什么", [], []), default_intent_policy())
  assert_eq(s(knowledge, "primaryIntent"), "KNOWLEDGE_QA")
  assert_eq(intent_route(knowledge), "KNOWLEDGE")
  assert_true(intent_needs_knowledge(knowledge))
  let business = decide_intent(heuristic_intent_frame("查询 C-102 在 2026-11 的订单和利润", intent_test_capabilities(), []), default_intent_policy())
  assert_eq(s(business, "primaryIntent"), "BUSINESS_QUERY")
  assert_eq(intent_route(business), "BUSINESS")
  assert_true(intent_allows_execution(business))
  let general = decide_intent(heuristic_intent_frame("你好", [], []), default_intent_policy())
  assert_eq(intent_route(general), "DIRECT_ANSWER")
}

///|
test "intent asks one useful clarification for vague or incomplete writes" {
  let vague = decide_intent(heuristic_intent_frame("查一下", intent_test_capabilities(), []), default_intent_policy())
  assert_eq(intent_route(vague), "CLARIFY")
  assert_false(intent_allows_execution(vague))
  let write = decide_intent(heuristic_intent_frame("修改客户备注为每周对账", intent_test_capabilities(), []), default_intent_policy())
  assert_eq(intent_route(write), "CLARIFY")
  assert_true(strings(get(get(write, "decision"), "missingFields")).contains("业务对象"))
  assert_true(flag(get(write, "decision"), "requiresConfirmation"))
}

///|
test "intent splits independent goals but not metric lists" {
  let single = heuristic_intent_frame("查询 C-102 在 2026-11 的订单、出货和毛利", intent_test_capabilities(), [])
  assert_eq(arr(get(single, "subtasks")).length(), 1)
  let multiple = decide_intent(heuristic_intent_frame("查询 C-102 在 2026-11 的订单。另外公司的请假制度是什么", intent_test_capabilities(), []), default_intent_policy())
  assert_eq(arr(get(multiple, "subtasks")).length(), 2)
  assert_eq(intent_route(multiple), "MULTI_STEP")
  assert_true(intent_needs_knowledge(multiple))
  assert_true(intent_allows_execution(multiple))
}

///|
test "intent caps subtasks and reports truncation" {
  let frame = decide_intent(heuristic_intent_frame("查询 C-102 在 2026-11 的订单。另外查询利润。还有请假制度。同时查询库存", intent_test_capabilities(), [], maxSubtasks=3), default_intent_policy())
  assert_eq(arr(get(frame, "subtasks")).length(), 3)
  assert_true(flag(frame, "truncated"))
  assert_true(get(get(frame, "decision"), "reasons").stringify().contains("其余请分批发问"))
}

///|
test "answerability requires relevant evidence and detects conflict" {
  let empty = evaluate_answerability("请假制度", [])
  assert_eq(s(empty, "status"), "INSUFFICIENT")
  let evidence : Array[Json] = [
    { "id": "doc#0", "title": "员工请假制度", "content": "员工请假需要部门负责人审批。", "score": 80 },
  ]
  let sufficient = evaluate_answerability("请假制度", evidence)
  assert_eq(s(sufficient, "status"), "SUFFICIENT")
  assert_true(n(sufficient, "score") >= 70)
  let conflict = evaluate_answerability("请假制度", [join(evidence[0], { "conflict": true })])
  assert_eq(s(conflict, "status"), "CONFLICT")
  assert_false(strings(get(conflict, "gaps")).is_empty())
}

///|
test "model intent candidates cannot invent capabilities or subtasks" {
  let fallback = heuristic_intent_frame("查询 C-102 在 2026-11 的订单", intent_test_capabilities(), [])
  let candidate : Json = {
    "primaryIntent": "BUSINESS_QUERY",
    "confidence": 0.91,
    "subtasks": [
      { "type": "BUSINESS_QUERY", "text": "查询 C-102 在 2026-11 的订单", "confidence": 0.91, "capability": "finance.private", "needsKnowledge": false, "needsRealtime": true, "write": false },
    ],
  }
  let denied = try {
    ignore(validate_model_intent(candidate, fallback, intent_test_capabilities(), 3))
    false
  } catch {
    Reject(_, "INTENT_CAPABILITY_DENIED") => true
    _ => false
  }
  assert_true(denied)
  let valid = validate_model_intent(join(candidate, { "subtasks": [join(arr(get(candidate, "subtasks"))[0], { "capability": "sales.customer_month" })] }), fallback, intent_test_capabilities(), 3)
  assert_eq(s(valid, "plannerMode"), "model")
  assert_eq(n(valid, "confidencePercent"), 91)
}

///|
test "followup resolution retains prior business object" {
  let history : Array[Json] = [
    { "role": "user", "content": "查询 C-102 在 2026-11 的订单" },
    { "role": "assistant", "content": "已查询" },
  ]
  let resolved = resolve_intent_followup("那他利润呢", history)
  assert_true(resolved.contains("C-102"))
  assert_true(resolved.contains("当前追问"))
  assert_eq(arr(get(heuristic_intent_frame(resolved, intent_test_capabilities(), []), "subtasks")).length(), 1)
  assert_eq(resolve_intent_followup("查询 C-102 在 2026-11 的订单", history), "查询 C-102 在 2026-11 的订单")
}

///|
test "intent policy validates threshold ordering and subtask bound" {
  let valid : Json = { "autoExecuteThreshold": 80, "retrieveThreshold": 60, "clarifyThreshold": 40, "maxSubtasks": 3, "enabled": true }
  assert_eq(n(validate_intent_policy(valid), "maxSubtasks"), 3)
  for invalid in [join(valid, { "autoExecuteThreshold": 50 }), join(valid, { "maxSubtasks": 4 })] {
    let denied = try {
      ignore(validate_intent_policy(invalid))
      false
    } catch {
      _ => true
    }
    assert_true(denied)
  }
}

///|
test "public intent contains decision summary but no hidden reasoning" {
  let frame = decide_intent(heuristic_intent_frame("查询 C-102 在 2026-11 的订单", intent_test_capabilities(), []), default_intent_policy())
  let text = intent_public_frame(frame).stringify()
  assert_true(text.contains("BUSINESS_QUERY"))
  assert_true(text.contains("routeLabel"))
  assert_false(text.contains("reasons"))
  assert_false(text.contains("思维"))
}

///|
test "clarification confirmation is single-use and owner scoped" {
  let actor : Json = { "id": "11111111-1111-1111-1111-111111111111", "department": "sales-east" }
  let turn : Json = {
    "binding": "11111111-1111-1111-1111-111111111111",
    "department": "sales-east",
    "status": "CLARIFICATION_REQUIRED",
    "conversation": "22222222-2222-2222-2222-222222222222",
    "question": "查一下",
  }
  assert_true(assistant_turn_confirmable(actor, turn))
  // A confirmed, unsupported or foreign turn cannot be claimed again, so a
  // replayed or concurrent confirmation never runs chat a second time.
  assert_false(assistant_turn_confirmable(actor, join(turn, { "status": "CONFIRMED" })))
  assert_false(assistant_turn_confirmable(actor, join(turn, { "status": "ANSWERED" })))
  assert_false(assistant_turn_confirmable(actor, join(turn, { "binding": "33333333-3333-3333-3333-333333333333" })))
  assert_false(assistant_turn_confirmable(actor, join(turn, { "department": "finance-only" })))
  let sql = assistant_turn_confirm_sql()
  assert_true(sql.contains("set status='CONFIRMED'"))
  assert_true(sql.contains("binding=($1::jsonb->>'binding')::uuid"))
  assert_true(sql.contains("department=$1::jsonb->>'department'"))
  assert_true(sql.contains("status='CLARIFICATION_REQUIRED'"))
  assert_true(sql.contains("returning jsonb_build_object('turnId',id,'conversation',conversation,'question',question)"))
}
