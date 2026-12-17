///| Authorization intersection, default-deny projection, masking, ten reject
/// cases, row-policy pushdown and four-level kill switches.

///|
test "effective scope intersection, capability discovery and default-deny projection" {
  let user = ["order:read", "order:refund:create", "extra:user"]
  let agent = ["order:read", "order:refund:create", "extra:agent"]
  let task = ["order:read", "order:refund:create", "extra:task"]
  let capability = ["order:read", "order:refund:create"]
  let effective = effective_scopes(user, agent, task, capability)
  assert_true(effective.length() == 2)
  assert_true(scope_in(effective, "order:read"))
  assert_true(scope_in(effective, "order:refund:create"))
  let partial = { ..fresh_identity("scope-1"), agent_grants: ["order:read"] }
  assert_true(scope_granted(partial, "order:read"))
  assert_true(!scope_granted(partial, "order:refund:create"))
  let discovered = discover_capabilities(partial)
  assert_true(discovered.length() == 1)
  assert_true(discovered[0].capability == "order.query")
  let none = { ..partial, task_grants: [] }
  assert_true(discover_capabilities(none).length() == 0)
  let response_map : Map[String, Json] = Map([])
  response_map["orderId"] = Json::string("SO1001")
  response_map["status"] = Json::string("PAID")
  response_map["secret"] = Json::string("top-secret")
  let customer : Map[String, Json] = Map([])
  customer["name"] = Json::string("Alice")
  customer["email"] = Json::string("alice@example.com")
  customer["secret"] = Json::string("hidden")
  response_map["customer"] = Json::object(customer)
  let first_item : Map[String, Json] = Map([])
  first_item["sku"] = Json::string("A")
  first_item["email"] = Json::string("bob@example.com")
  first_item["secret"] = Json::string("x")
  let second_item : Map[String, Json] = Map([])
  second_item["sku"] = Json::string("B")
  second_item["secret"] = Json::string("y")
  response_map["items"] = Json::array([Json::object(first_item), Json::object(second_item)])
  let readable = [
    "orderId",
    "customer.name",
    "customer.email",
    "items.sku",
    "items.email",
  ]
  let masks = [
    MaskRule::{ path: "customer.email", kind: Email },
    MaskRule::{ path: "items.email", kind: Email },
  ]
  let projected = project_readable(Json::object(response_map), readable, masks)
  let canonical = ok_value(canonicalize_jcs(projected))
  assert_true(
    canonical ==
    "{\"customer\":{\"email\":\"***@example.com\",\"name\":\"Alice\"},\"items\":[{\"email\":\"***@example.com\",\"sku\":\"A\"},{\"sku\":\"B\"}],\"orderId\":\"SO1001\"}",
  )
}

///|
test "ten authorization and schema reject cases plus row-policy pushdown" {
  let store = make_store()
  let adapter = make_adapter()
  let id_gen = SeqIdGen::new()
  let baseline_id = fresh_identity("baseline")
  let baseline_resp = execute_query(
    store,
    adapter,
    AsciiNfcNormalizer::new(),
    baseline_id,
    query_envelope("req-query-ok", "idem-query-0001", "SO1001"),
    now_ms(),
  )
  expect_response_ok(baseline_resp)
  assert_true(adapter.query_calls == 1)
  assert_true(adapter.unfiltered_fetches == 0)
  match adapter.last_request() {
    Some(req) => assert_true(req.row_policy_ref == "own-tenant-order")
    None => assert_true(false)
  }
  let body_text = baseline_resp.to_json().stringify()
  assert_true(!body_text.contains("secret"))
  assert_true(body_text.contains("***@example.com"))
  let query_calls = adapter.query_calls
  let dryrun_calls = adapter.dryrun_calls
  // 1 cross-tenant
  let id1 = { ..fresh_identity("case-1"), tenant: "tenant-b" }
  expect_response_error(
    execute_query(
      store,
      adapter,
      AsciiNfcNormalizer::new(),
      id1,
      query_envelope("req-q-1", "idem-q-0001", "SO1001"),
      now_ms(),
    ),
    AUTHZ_DENIED,
  )
  assert_true(adapter.query_calls == query_calls)
  // 2 cross-user (no live user-2)
  let id2 = { ..fresh_identity("case-2"), user_id: "user-2", session_id: "sess-2" }
  expect_response_error(
    execute_query(
      store,
      adapter,
      AsciiNfcNormalizer::new(),
      id2,
      query_envelope("req-q-2", "idem-q-0002", "SO1001"),
      now_ms(),
    ),
    AUTHZ_DENIED,
  )
  assert_true(adapter.query_calls == query_calls)
  // 3 cross-agent (no live agent-2)
  let id3 = { ..fresh_identity("case-3"), agent_id: "agent-2" }
  expect_response_error(
    execute_query(
      store,
      adapter,
      AsciiNfcNormalizer::new(),
      id3,
      query_envelope("req-q-3", "idem-q-0003", "SO1001"),
      now_ms(),
    ),
    AUTHZ_DENIED,
  )
  assert_true(adapter.query_calls == query_calls)
  // 4 missing capability scope in one grant set
  let id4 = { ..fresh_identity("case-4"), agent_grants: ["order:read"] }
  expect_response_error(
    execute_dryrun(
      store,
      adapter,
      id_gen,
      AsciiNfcNormalizer::new(),
      Fnv1a64Hasher::new(),
      id4,
      dryrun_envelope("req-d-4", "idem-d-0004", refund_params(100L)),
      now_ms(),
    ),
    AUTHZ_DENIED,
  )
  assert_true(adapter.dryrun_calls == dryrun_calls)
  // 5 wrong audience (token confusion)
  let id5 = { ..fresh_identity("case-5"), audience: "some-other-audience" }
  expect_response_error(
    execute_query(
      store,
      adapter,
      AsciiNfcNormalizer::new(),
      id5,
      query_envelope("req-q-5", "idem-q-0005", "SO1001"),
      now_ms(),
    ),
    AUTHZ_DENIED,
  )
  assert_true(adapter.query_calls == query_calls)
  // 6 expired token
  let id6 = { ..fresh_identity("case-6"), token_exp_ms: now_ms() - 1L }
  expect_response_error(
    execute_query(
      store,
      adapter,
      AsciiNfcNormalizer::new(),
      id6,
      query_envelope("req-q-6", "idem-q-0006", "SO1001"),
      now_ms(),
    ),
    AUTHZ_DENIED,
  )
  // 7 replay same jti (baseline_id already consumed)
  expect_response_error(
    execute_query(
      store,
      adapter,
      AsciiNfcNormalizer::new(),
      baseline_id,
      query_envelope("req-q-7", "idem-q-0007", "SO1001"),
      now_ms(),
    ),
    AUTHZ_DENIED,
  )
  assert_true(adapter.query_calls == query_calls)
  // 8 forged client context is rejected as an unknown envelope field
  let forged : Map[String, Json] = Map([])
  forged["protocolVersion"] = Json::string("1.0")
  forged["requestId"] = Json::string("req-q-8")
  forged["capability"] = Json::string("order.query")
  forged["contractVersion"] = Json::string("1.4.0")
  forged["mode"] = Json::string("query")
  forged["idempotencyKey"] = Json::string("idem-q-0008")
  forged["deadline"] = Json::string("2026-12-16T09:10:00+08:00")
  let qparams : Map[String, Json] = Map([])
  qparams["orderId"] = Json::string("SO1001")
  forged["params"] = Json::object(qparams)
  forged["traceparent"] = Json::string("00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01")
  forged["context"] = Json::string("tenant=other")
  expect_result_error(parse_envelope(Json::object(forged)), SCHEMA_INVALID)
  // 9 undeclared field rejected without adapter call
  let extra_params = refund_params(100L)
  match extra_params {
    Json::Object(map) => map["undeclared"] = Json::string("x")
    _ => assert_true(false)
  }
  expect_response_error(
    execute_dryrun(
      store,
      adapter,
      id_gen,
      AsciiNfcNormalizer::new(),
      Fnv1a64Hasher::new(),
      fresh_identity("case-9"),
      dryrun_envelope("req-d-9", "idem-d-0009", extra_params),
      now_ms(),
    ),
    SCHEMA_INVALID,
  )
  assert_true(adapter.dryrun_calls == dryrun_calls)
  // 10 declared but non-writable field rejected, never silently stripped
  let restricted_spec = {
    ..refund_create_spec(),
    declared_fields: ["orderId", "reason", "amountMinor", "currency", "internalOnly"],
  }
  let nonwritable = refund_params(100L)
  match nonwritable {
    Json::Object(map) => map["internalOnly"] = Json::string("x")
    _ => assert_true(false)
  }
  expect_result_error(
    validate_capability_params(restricted_spec, nonwritable),
    AUTHZ_DENIED,
  )
  // 11 revoked user and 12 epoch change are rejected fail-close
  store.upsert_live_user({
    tenant: "tenant-a",
    user_id: "user-1",
    active: false,
    auth_epoch: 1L,
  })
  expect_response_error(
    execute_query(
      store,
      adapter,
      AsciiNfcNormalizer::new(),
      fresh_identity("case-11"),
      query_envelope("req-q-11", "idem-q-0011", "SO1001"),
      now_ms(),
    ),
    AUTHZ_DENIED,
  )
  store.upsert_live_user({
    tenant: "tenant-a",
    user_id: "user-1",
    active: true,
    auth_epoch: 2L,
  })
  expect_response_error(
    execute_query(
      store,
      adapter,
      AsciiNfcNormalizer::new(),
      fresh_identity("case-12"),
      query_envelope("req-q-12", "idem-q-0012", "SO1001"),
      now_ms(),
    ),
    AUTHZ_DENIED,
  )
  assert_true(adapter.query_calls == query_calls)
}

///|
test "four write kill switch levels and independent dryrun stop fail-close" {
  let store = make_store()
  let adapter = make_adapter()
  let id_gen = SeqIdGen::new()
  let switches = store.switches()
  switches.set_global_write_kill(true)
  expect_response_error(
    execute_dryrun(
      store,
      adapter,
      id_gen,
      AsciiNfcNormalizer::new(),
      Fnv1a64Hasher::new(),
      fresh_identity("kill-global"),
      dryrun_envelope("req-kg", "idem-kill-0001", refund_params(100L)),
      now_ms(),
    ),
    AUTHZ_DENIED,
  )
  switches.set_global_write_kill(false)
  switches.set_tenant_write_kill("tenant-a", true)
  expect_response_error(
    execute_dryrun(
      store,
      adapter,
      id_gen,
      AsciiNfcNormalizer::new(),
      Fnv1a64Hasher::new(),
      fresh_identity("kill-tenant"),
      dryrun_envelope("req-kt", "idem-kill-0002", refund_params(100L)),
      now_ms(),
    ),
    AUTHZ_DENIED,
  )
  switches.set_tenant_write_kill("tenant-a", false)
  switches.set_agent_write_kill("agent-1", true)
  expect_response_error(
    execute_dryrun(
      store,
      adapter,
      id_gen,
      AsciiNfcNormalizer::new(),
      Fnv1a64Hasher::new(),
      fresh_identity("kill-agent"),
      dryrun_envelope("req-ka", "idem-kill-0003", refund_params(100L)),
      now_ms(),
    ),
    AUTHZ_DENIED,
  )
  switches.set_agent_write_kill("agent-1", false)
  switches.set_capability_write_kill("order.refund.create", true)
  expect_response_error(
    execute_dryrun(
      store,
      adapter,
      id_gen,
      AsciiNfcNormalizer::new(),
      Fnv1a64Hasher::new(),
      fresh_identity("kill-cap"),
      dryrun_envelope("req-kc", "idem-kill-0004", refund_params(100L)),
      now_ms(),
    ),
    AUTHZ_DENIED,
  )
  switches.set_capability_write_kill("order.refund.create", false)
  switches.set_stop_new_dryrun(true)
  expect_response_error(
    execute_dryrun(
      store,
      adapter,
      id_gen,
      AsciiNfcNormalizer::new(),
      Fnv1a64Hasher::new(),
      fresh_identity("stop-dryrun"),
      dryrun_envelope("req-sd", "idem-kill-0005", refund_params(100L)),
      now_ms(),
    ),
    AUTHZ_DENIED,
  )
  assert_true(adapter.dryrun_calls == 0)
  assert_true(adapter.commit_calls == 0)
  switches.set_stop_new_dryrun(false)
  let setup = setup_approved(store, adapter, id_gen, "idem-kill-0006", 100L)
  switches.set_stop_new_dryrun(true)
  let commit = execute_commit(
    store,
    adapter,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("commit-after-stop"),
    commit_envelope(
      "req-commit-after-stop",
      "idem-kill-0006",
      refund_params(100L),
      setup.dry_run_id,
      setup.base_version,
      setup.params_hash,
      Some(setup.approval_id),
    ),
    commit_now_ms(),
  )
  expect_response_ok(commit)
  assert_true(adapter.commit_calls == 1)
  assert_true(adapter.business_writes == 1)
  switches.set_stop_new_dryrun(false)
  let setup2 = setup_approved(store, adapter, id_gen, "idem-kill-0007", 200L)
  switches.set_agent_write_kill("agent-1", true)
  expect_response_error(
    execute_commit(
      store,
      adapter,
      AsciiNfcNormalizer::new(),
      Fnv1a64Hasher::new(),
      fresh_identity("commit-after-kill"),
      commit_envelope(
        "req-commit-after-kill",
        "idem-kill-0007",
        refund_params(200L),
        setup2.dry_run_id,
        setup2.base_version,
        setup2.params_hash,
        Some(setup2.approval_id),
      ),
      commit_now_ms(),
    ),
    AUTHZ_DENIED,
  )
  assert_true(adapter.commit_calls == 1)
  assert_true(adapter.business_writes == 1)
}
