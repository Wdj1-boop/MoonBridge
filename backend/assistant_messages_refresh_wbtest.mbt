///|
/// Regression coverage for the batched assistant message refresh: the previous
/// `conversation_messages` path validated ownership, read messages, issued one
/// `row(id)` SELECT per referenced run/operation, one UPDATE per changed
/// message and re-read the list, growing with conversation history. These tests
/// pin the single-statement shapes and the pure refresh planner semantics.

///|
fn assistant_test_actor() -> Json {
  {
    "id": "binding-1",
    "subject": "alice",
    "client": "console",
    "department": "sales-east",
    "binding": "binding-1",
    "epoch": 1,
    "person_scopes": ["sales.customer_month"],
    "agent_scopes": ["sales.customer_month"],
    "client_scopes": ["sales.customer_month"],
    "denied": [],
  }
}

///|
fn assistant_test_resource(id : String, scope : String, state : String) -> Json {
  {
    "id": id,
    "binding": "binding-1",
    "scope": scope,
    "owner_name": "alice",
    "department": "sales-east",
    "epoch": 1,
    "capability": scope,
    "kind": "runs",
    "state": state,
    "expired": false,
    "data": { "input": { "metrics": [] } },
    "result": { "metrics": [] },
  }
}

///|
fn assistant_test_message(id : Int32, payload : Json) -> Json {
  {
    "id": id,
    "conversation": "11111111-1111-1111-1111-111111111111",
    "role": "assistant",
    "content": "旧内容",
    "payload": payload,
    "created": "2026-12-29T09:00:00+08:00",
  }
}

///|
test "assistant message refresh keeps one statement per phase" {
  let conversationSql = assistant_conversation_messages_sql()
  assert_true(conversationSql.has_prefix("select jsonb_build_object('messages'"))
  assert_false(conversationSql.contains(";"))
  assert_true(
    conversationSql.contains(
      "from bridge.conversations c where c.id=($1::jsonb->>'conversation')::uuid",
    ),
  )
  assert_true(conversationSql.contains("c.binding=($1::jsonb->>'binding')::uuid"))
  assert_true(
    conversationSql.contains(
      "c.department=$1::jsonb->>'department' and not c.deleted",
    ),
  )
  assert_true(
    conversationSql.contains(
      "jsonb_agg(to_jsonb(m) order by m.id) from bridge.assistant_messages m where m.conversation=c.id",
    ),
  )
  let resourceSql = assistant_message_resource_sql()
  assert_true(resourceSql.has_prefix("select coalesce(jsonb_agg("))
  assert_false(resourceSql.contains(";"))
  assert_true(
    resourceSql.contains(
      "'expired',coalesce(r.expires<=clock_timestamp(),false)",
    ),
  )
  assert_true(
    resourceSql.contains(
      "from (select * from bridge.resources where id::text in (select jsonb_array_elements_text($1::jsonb->'ids')) order by id for update) r",
    ),
  )
  let updateSql = assistant_message_updates_sql()
  assert_true(
    updateSql.has_prefix(
      "update bridge.assistant_messages m set content=e.item->>'content',payload=e.item->'payload'",
    ),
  )
  assert_true(
    updateSql.contains(
      "from jsonb_array_elements($1::jsonb->'updates') as e(item)",
    ),
  )
  assert_true(updateSql.contains("where m.id=(e.item->>'id')::bigint"))
  assert_false(updateSql.contains(";"))
  for statement in [conversationSql, resourceSql, updateSql] {
    let mut depth = 0
    let mut balanced = true
    for c in statement {
      if c == '(' {
        depth += 1
      } else if c == ')' {
        depth -= 1
        if depth < 0 {
          balanced = false
        }
      }
    }
    assert_true(balanced && depth == 0)
  }
}

///|
test "assistant message resource ids are distinct in message order" {
  let rows : Array[Json] = [
    assistant_test_message(1, { "runId": "run-1", "operationId": "" }),
    assistant_test_message(2, { "runId": "run-1", "operationId": "op-1" }),
    assistant_test_message(3, { "operationId": "op-1" }),
    assistant_test_message(4, { "plannerMode": "LOCAL" }),
  ]
  assert_eq(assistant_message_resource_ids(rows).join(","), "run-1,op-1")
  let empty : Array[Json] = []
  assert_eq(assistant_message_resource_ids(empty).length(), 0)
}

///|
test "assistant message refresh hides inaccessible and syncs run states" {
  let a = assistant_test_actor()
  let resources : Map[String, Json] = Map([])
  resources["run-done"] = assistant_test_resource(
    "run-done",
    "sales.customer_month",
    "COMPLETED",
  )
  resources["op-pending"] = assistant_test_resource(
    "op-pending",
    "sales.customer_month",
    "PENDING_APPROVAL",
  )
  // Same binding and department but a scope the actor is not granted, so the
  // old accessible() check treated the resource as hidden.
  resources["run-foreign"] = assistant_test_resource(
    "run-foreign",
    "finance.cost",
    "COMPLETED",
  )
  let rows : Array[Json] = [
    assistant_test_message(10, {
      "runId": "run-done",
      "state": "RUNNING",
      "plannerMode": "MODEL",
      "knowledge": [{ "scope": "sales.customer_month", "title": "可见" }],
    }),
    assistant_test_message(11, {
      "runId": "run-missing",
      "state": "RUNNING",
      "plannerMode": "LOCAL",
    }),
    assistant_test_message(12, {
      "operationId": "op-pending",
      "state": "PREVIEW",
      "plannerMode": "LOCAL",
    }),
    assistant_test_message(13, {
      "runId": "run-foreign",
      "state": "RUNNING",
      "plannerMode": "MODEL",
    }),
    assistant_test_message(14, {
      "runId": "run-done",
      "state": "COMPLETED",
      "plannerMode": "MODEL",
    }),
  ]
  let (updated, updates) = assistant_message_refresh_plan(a, rows, resources)
  assert_eq(updated.length(), 5)
  // Only the four stale or hidden messages are rewritten; the already synced
  // COMPLETED message stays untouched.
  assert_eq(updates.length(), 4)
  // Terminal run state refreshes content and payload while keeping knowledge.
  let done = updated[0]
  assert_eq(s(done, "content"), "任务已完成，结果和证据已生成，请查看任务详情。")
  let donePayload = get(done, "payload")
  assert_eq(s(donePayload, "state"), "COMPLETED")
  assert_true(get(donePayload, "run") != @json.null)
  assert_eq(arr(get(donePayload, "knowledge")).length(), 1)
  // Missing or inaccessible resource hides the task result with the same
  // POLICY_CHANGED payload the previous per-message update wrote.
  let missing = updated[1]
  assert_eq(
    s(missing, "content"),
    "历史任务结果已因权限变化隐藏，您可以在当前权限范围内继续提问。",
  )
  assert_eq(s(get(missing, "payload"), "state"), "POLICY_CHANGED")
  assert_eq(s(get(missing, "payload"), "plannerMode"), "LOCAL")
  assert_eq(arr(get(get(missing, "payload"), "knowledge")).length(), 0)
  let foreign = updated[3]
  assert_eq(s(get(foreign, "payload"), "state"), "POLICY_CHANGED")
  // Operation state change updates its own message.
  let operation = updated[2]
  assert_eq(
    s(operation, "content"),
    "预检状态已更新为 PENDING_APPROVAL。AI 未直接提交写入，请按审批流程继续。",
  )
  let operationPayload = get(operation, "payload")
  assert_eq(s(operationPayload, "state"), "PENDING_APPROVAL")
  assert_true(get(operationPayload, "operation") != @json.null)
  // Already synced message is returned unchanged.
  assert_eq(s(updated[4], "content"), "旧内容")
  // Update ids follow the original message order.
  assert_eq(n(updates[0], "id"), 10)
  assert_eq(n(updates[1], "id"), 11)
  assert_eq(n(updates[2], "id"), 12)
  assert_eq(n(updates[3], "id"), 13)
}

///|
test "assistant message refresh keeps last write per message for run and operation" {
  let a = assistant_test_actor()
  let resources : Map[String, Json] = Map([])
  resources["run-1"] = assistant_test_resource(
    "run-1",
    "sales.customer_month",
    "COMPLETED",
  )
  resources["op-1"] = assistant_test_resource(
    "op-1",
    "sales.customer_month",
    "APPROVED",
  )
  let rows : Array[Json] = [
    assistant_test_message(20, {
      "runId": "run-1",
      "operationId": "op-1",
      "state": "RUNNING",
      "plannerMode": "MODEL",
    }),
  ]
  let (updated, updates) = assistant_message_refresh_plan(a, rows, resources)
  // The original sequential UPDATE statements left the operation write last;
  // the batched update deduplicates by message id and keeps that write.
  assert_eq(updates.length(), 1)
  let record = updates[0]
  assert_eq(n(record, "id"), 20)
  assert_eq(
    s(record, "content"),
    "预检状态已更新为 APPROVED。AI 未直接提交写入，请按审批流程继续。",
  )
  assert_eq(s(updated[0], "content"), s(record, "content"))
  let payload = get(updated[0], "payload")
  assert_eq(s(payload, "state"), "APPROVED")
  assert_eq(get(payload, "run"), @json.null)
  assert_true(get(payload, "operation") != @json.null)
}

///|
test "assistant message view projects fields and filters knowledge by scope" {
  let a = assistant_test_actor()
  let message : Json = {
    "id": 7,
    "conversation": "11111111-1111-1111-1111-111111111111",
    "role": "assistant",
    "content": "回答",
    "payload": {
      "state": "COMPLETED",
      "knowledge": [
        { "scope": "sales.customer_month", "title": "可见" },
        { "scope": "finance.cost", "title": "不可见" },
      ],
    },
    "created": "2026-12-29T09:00:00+08:00",
  }
  let view = assistant_message_view(a, message)
  assert_eq(n(view, "id"), 7)
  assert_eq(s(view, "role"), "assistant")
  assert_eq(s(view, "content"), "回答")
  assert_eq(s(view, "createdAt"), "2026-12-29T09:00:00+08:00")
  // Only the public message fields are returned, matching the previous
  // jsonb_build_object projection.
  assert_eq(get(view, "conversation"), @json.null)
  assert_eq(get(view, "created"), @json.null)
  let knowledge = arr(get(get(view, "payload"), "knowledge"))
  assert_eq(knowledge.length(), 1)
  assert_eq(s(knowledge[0], "title"), "可见")
}
