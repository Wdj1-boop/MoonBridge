///| Shared deterministic fixtures for white-box behavior tests.

///|
type TestAudit = AuditLedger[Fnv1a64Hasher, FakeSigner[Fnv1a64Hasher]]

///|
type TestStore = InMemoryStore[TestAudit]

///|
priv struct ApprovalSetup {
  operation_id : String
  dry_run_id : String
  params_hash : String
  base_version : Int64
  approval_id : String
}

///|
fn now_ms() -> Int64 {
  1797382800000L
}

///|
fn commit_now_ms() -> Int64 {
  1797382802000L
}

///|
fn deadline_ms() -> Int64 {
  1797383400000L
}

///|
fn dryrun_expires_text() -> String {
  "2026-12-16T09:05:00+08:00"
}

///|
fn fresh_identity(jti : String) -> TrustedIdentity {
  {
    tenant: "tenant-a",
    user_id: "user-1",
    session_id: "sess-1",
    agent_id: "agent-1",
    task_id: "task-1",
    policy_version: "policy-v1",
    audience: "moonbridge-gateway",
    token_jti: jti,
    token_exp_ms: now_ms() + 3600000L,
    user_auth_epoch: 1L,
    agent_auth_epoch: 1L,
    user_scopes: ["order:read", "order:refund:create"],
    agent_grants: ["order:read", "order:refund:create"],
    task_grants: ["order:read", "order:refund:create"],
  }
}

///|
fn make_store() -> TestStore {
  let ledger = AuditLedger::new(
    Fnv1a64Hasher::new(),
    FakeSigner::new(Fnv1a64Hasher::new()),
    checkpoint_every=4,
  )
  let store = InMemoryStore::new(ledger, "moonbridge-gateway")
  store.upsert_live_user({
    tenant: "tenant-a",
    user_id: "user-1",
    active: true,
    auth_epoch: 1L,
  })
  store.upsert_live_session({
    tenant: "tenant-a",
    session_id: "sess-1",
    user_id: "user-1",
    agent_id: "agent-1",
    task_id: "task-1",
    active: true,
  })
  store.upsert_live_agent({
    tenant: "tenant-a",
    agent_id: "agent-1",
    active: true,
    auth_epoch: 1L,
  })
  store.upsert_live_task({
    tenant: "tenant-a",
    task_id: "task-1",
    user_id: "user-1",
    agent_id: "agent-1",
    active: true,
  })
  store.set_policy_version("tenant-a", "policy-v1")
  store
}

///|
fn make_adapter() -> SpyHttpAdapter {
  SpyHttpAdapter::new(dryrun_expires_text())
}

///|
fn refund_params(amount_minor : Int64) -> Json {
  let map : Map[String, Json] = Map([])
  map["orderId"] = Json::string("SO1001")
  map["reason"] = Json::string("damaged item")
  map["amountMinor"] = Json::number(amount_minor.to_double())
  map["currency"] = Json::string("CNY")
  Json::object(map)
}

///|
fn dryrun_envelope(request_id : String, idem_key : String, params : Json) -> ParsedEnvelope {
  {
    request_id,
    capability: "order.refund.create",
    contract_version: "1.4.0",
    mode: DryRun,
    idempotency_key: idem_key,
    deadline_ms: deadline_ms(),
    params,
    trace_parent: "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
    dry_run_id: None,
    expected_version: None,
    params_hash: None,
    approval_id: None,
  }
}

///|
fn commit_envelope(
  request_id : String,
  idem_key : String,
  params : Json,
  dry_run_id : String,
  expected_version : Int64,
  params_hash : String,
  approval_id : String?,
) -> ParsedEnvelope {
  {
    request_id,
    capability: "order.refund.create",
    contract_version: "1.4.0",
    mode: Commit,
    idempotency_key: idem_key,
    deadline_ms: deadline_ms(),
    params,
    trace_parent: "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
    dry_run_id: Some(dry_run_id),
    expected_version: Some(expected_version),
    params_hash: Some(params_hash),
    approval_id,
  }
}

///|
fn query_envelope(request_id : String, idem_key : String, order_id : String) -> ParsedEnvelope {
  let params_map : Map[String, Json] = Map([])
  params_map["orderId"] = Json::string(order_id)
  {
    request_id,
    capability: "order.query",
    contract_version: "1.4.0",
    mode: Query,
    idempotency_key: idem_key,
    deadline_ms: deadline_ms(),
    params: Json::object(params_map),
    trace_parent: "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
    dry_run_id: None,
    expected_version: None,
    params_hash: None,
    approval_id: None,
  }
}

///|
fn expect_response_ok(response : ApiResponse) -> Unit raise {
  assert_true(response.ok)
  assert_true(response.error is None)
}

///|
fn expect_response_error(response : ApiResponse, code : ErrorCode) -> Unit raise {
  assert_true(!response.ok)
  assert_true(response.data == Json::null())
  match response.error {
    Some(err) => assert_true(err.code == code)
    None => assert_true(false)
  }
}

///|
fn response_data_map(response : ApiResponse) -> Map[String, Json] raise {
  match response.data {
    Json::Object(map) => map
    _ => {
      assert_true(false)
      Map([])
    }
  }
}

///|
fn response_data_string(response : ApiResponse, key : String) -> String raise {
  let map = response_data_map(response)
  match map.get(key) {
    Some(Json::String(value)) => value
    _ => {
      assert_true(false)
      ""
    }
  }
}

///|
fn response_data_int(response : ApiResponse, key : String) -> Int64 raise {
  let map = response_data_map(response)
  match map.get(key) {
    Some(Json::Number(value, ..)) => value.to_int64()
    _ => {
      assert_true(false)
      0L
    }
  }
}

///|
fn response_data_bool(response : ApiResponse, key : String) -> Bool raise {
  let map = response_data_map(response)
  match map.get(key) {
    Some(Json::True) => true
    Some(Json::False) => false
    _ => {
      assert_true(false)
      false
    }
  }
}

///|
fn setup_approved(
  store : TestStore,
  adapter : SpyHttpAdapter,
  id_gen : SeqIdGen,
  idem_key : String,
  amount_minor : Int64,
) -> ApprovalSetup raise {
  let dryrun = execute_dryrun(
    store,
    adapter,
    id_gen,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("dry-" + idem_key),
    dryrun_envelope("req-dry-" + idem_key, idem_key, refund_params(amount_minor)),
    now_ms(),
  )
  expect_response_ok(dryrun)
  let operation_id = response_data_string(dryrun, "operationId")
  let dry_run_id = response_data_string(dryrun, "dryRunId")
  let params_hash = response_data_string(dryrun, "paramsHash")
  let base_version = response_data_int(dryrun, "baseVersion")
  let approval_id = "ap_" + idem_key
  let op = match StorePort::get_operation(store, operation_id) {
    Ok(value) => value
    Err(_) => {
      assert_true(false)
      return { operation_id: "", dry_run_id: "", params_hash: "", base_version: 0L, approval_id: "" }
    }
  }
  let binding = make_approval_binding(
    op,
    approval_id,
    ["approver-1"],
    false,
    now_ms() + 600000L,
  )
  let approved = StorePort::store_approval(
    store,
    ApprovalRecord::new(binding),
    now_ms() + 1000L,
  )
  assert_true(approved is Ok(_))
  {
    operation_id,
    dry_run_id,
    params_hash,
    base_version,
    approval_id,
  }
}

///|
fn[T, E] ok_value(result : Result[T, E]) -> T raise {
  match result {
    Ok(value) => value
    Err(_) => {
      assert_true(false)
      abort("unreachable")
    }
  }
}

///|
fn[T] expect_result_error(result : Result[T, ErrorCode], code : ErrorCode) -> Unit raise {
  match result {
    Ok(_) => assert_true(false)
    Err(err) => assert_true(err == code)
  }
}

///|
fn commit_request(
  setup : ApprovalSetup,
  identity : TrustedIdentity,
  idem_key : String,
  amount_minor : Int64,
  at_ms : Int64,
) -> CommitTxnRequest {
  {
    operation_id: setup.operation_id,
    approval_id: Some(setup.approval_id),
    dry_run_id: setup.dry_run_id,
    expected_version: setup.base_version,
    idempotency_key: idem_key,
    identity,
    tenant: identity.tenant,
    user_id: identity.user_id,
    session_id: identity.session_id,
    agent_id: identity.agent_id,
    task_id: identity.task_id,
    params_hash: setup.params_hash,
    contract_version: "1.4.0",
    policy_version: identity.policy_version,
    amount_minor,
    rows: 1L,
    now_ms: at_ms,
  }
}
