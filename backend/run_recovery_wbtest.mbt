///|
test "run retry only accepts failed, invalidated or partial states" {
  assert_true(run_retryable("FAILED"))
  assert_true(run_retryable("INVALIDATED"))
  assert_true(run_retryable("PARTIAL"))
  for state in ["QUEUED", "RUNNING", "COMPLETED", "CANCELLED", ""] {
    assert_false(run_retryable(state))
  }
}

///|
test "run retry only supports read-only query capabilities" {
  assert_true(run_retry_type_supported({ "type": "query" }))
  assert_true(run_retry_type_supported({ "type": "registered" }))
  for kind in [
    "orchestration",
    "knowledge",
    "assistant-plan",
    "orchestration-plan",
    "remote-scan",
    "",
  ] {
    assert_false(run_retry_type_supported({ "type": kind }))
  }
}

///|
test "run retry preserves original input and links the previous run" {
  let original : Json = {
    "id": "run-1",
    "data": {
      "input": {
        "customerId": "C-102",
        "month": "2026-11",
        "metrics": ["order_count", "posted_gross_profit"],
      },
      "planId": "plan-1",
    },
  }
  let data = run_retry_data(original)
  assert_eq(s(data, "retryOf"), "run-1")
  assert_eq(s(data, "planId"), "plan-1")
  assert_eq(s(get(data, "input"), "customerId"), "C-102")
  assert_eq(s(get(data, "input"), "month"), "2026-11")
  assert_eq(strings(get(get(data, "input"), "metrics")), [
    "order_count", "posted_gross_profit",
  ])
  // The source resource is copied by value, not mutated.
  assert_false(obj(get(original, "data")).contains("retryOf"))
}

///|
test "run retry requires the same active binding owner and scope" {
  let actorJson : Json = {
    "id": "binding-1",
    "subject": "sales",
    "department": "sales-east",
    "person_scopes": ["sales.customer_month"],
    "client_scopes": ["sales.customer_month"],
    "agent_scopes": ["sales.customer_month"],
  }
  let runJson : Json = {
    "kind": "runs",
    "binding": "binding-1",
    "owner_name": "sales",
    "department": "sales-east",
    "scope": "sales.customer_month",
  }
  assert_true(run_retry_actor_allowed(actorJson, runJson))
  assert_false(
    run_retry_actor_allowed(join(actorJson, { "id": "binding-2" }), runJson),
  )
  assert_false(
    run_retry_actor_allowed(join(actorJson, { "subject": "finance" }), runJson),
  )
  assert_false(
    run_retry_actor_allowed(
      join(actorJson, { "department": "finance-only" }),
      runJson,
    ),
  )
  assert_false(
    run_retry_actor_allowed(actorJson, join(runJson, { "kind": "operations" })),
  )
  assert_false(
    run_retry_actor_allowed(actorJson, join(runJson, { "scope": "other.scope" })),
  )
}
