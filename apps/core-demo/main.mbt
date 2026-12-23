///|
/// MoonBridge P0 deterministic in-memory demo.
/// This is not a production server and must not be exposed to a network.
const DEMO_NOW_MS : Int64 = 1797382800000L

///|
const DEMO_COMMIT_MS : Int64 = 1797382802000L

///|
const DEMO_DEADLINE_MS : Int64 = 1797383400000L

///|
fn identity(jti : String) -> @core.TrustedIdentity {
  {
    tenant: "tenant-a",
    user_id: "user-1",
    session_id: "sess-1",
    agent_id: "agent-1",
    task_id: "task-1",
    policy_version: "policy-v1",
    audience: "moonbridge-gateway",
    token_jti: jti,
    token_exp_ms: DEMO_NOW_MS + 3600000L,
    user_auth_epoch: 1L,
    agent_auth_epoch: 1L,
    user_scopes: ["order:read", "order:refund:create"],
    agent_grants: ["order:read", "order:refund:create"],
    task_grants: ["order:read", "order:refund:create"],
  }
}

///|
fn refund_params() -> @json.Json {
  let map : Map[String, @json.Json] = Map([])
  map["orderId"] = @json.Json::string("SO1001")
  map["reason"] = @json.Json::string("damaged item")
  map["amountMinor"] = @json.Json::number(19900.0)
  map["currency"] = @json.Json::string("CNY")
  @json.Json::object(map)
}

///|
fn dryrun_envelope(params : @json.Json) -> @core.ParsedEnvelope {
  {
    request_id: "req-demo-dryrun",
    capability: "order.refund.create",
    contract_version: "1.4.0",
    mode: @core.DryRun,
    idempotency_key: "idem-demo-0001",
    deadline_ms: DEMO_DEADLINE_MS,
    params,
    trace_parent: "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
    dry_run_id: None,
    expected_version: None,
    params_hash: None,
    approval_id: None,
  }
}

///|
fn query_envelope() -> @core.ParsedEnvelope {
  let params : Map[String, @json.Json] = Map([])
  params["orderId"] = @json.Json::string("SO1001")
  {
    request_id: "req-demo-query",
    capability: "order.query",
    contract_version: "1.4.0",
    mode: @core.Query,
    idempotency_key: "idem-demo-query",
    deadline_ms: DEMO_DEADLINE_MS,
    params: @json.Json::object(params),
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
  params : @json.Json,
  dry_run_id : String,
  base_version : Int64,
  params_hash : String,
  approval_id : String,
) -> @core.ParsedEnvelope {
  {
    request_id,
    capability: "order.refund.create",
    contract_version: "1.4.0",
    mode: @core.Commit,
    idempotency_key: "idem-demo-0001",
    deadline_ms: DEMO_DEADLINE_MS,
    params,
    trace_parent: "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
    dry_run_id: Some(dry_run_id),
    expected_version: Some(base_version),
    params_hash: Some(params_hash),
    approval_id: Some(approval_id),
  }
}

///|
struct DemoResult {
  operation_id : String
  business_writes : Int
  commit_calls : Int
  query_redacted : Bool
  approval_required : Bool
  unknown_retry_blocked : Bool
  reconciled_status : String
  idempotent_replay : Bool
  audit_verified : Bool
}

///|
fn require(condition : Bool, message : String) -> Unit {
  if !condition {
    println("DEMO FAILED: " + message)
    panic()
  }
}

///|
fn show_step(
  name : String,
  response : @core.ApiResponse,
  verbose : Bool,
) -> Unit {
  if verbose {
    println("\n=== " + name + " ===")
    println(response.to_json().stringify())
  }
}

///|
fn expect_ok(
  response : @core.ApiResponse,
  name : String,
  verbose : Bool,
) -> Unit {
  show_step(name, response, verbose)
  require(response.ok, name + " should succeed")
}

///|
fn expect_error(
  response : @core.ApiResponse,
  code : @core.ErrorCode,
  name : String,
  verbose : Bool,
) -> Unit {
  show_step(name, response, verbose)
  require(!response.ok, name + " should fail")
  match response.error {
    Some(error) => require(error.code == code, name + " returned wrong error")
    None => {
      println("DEMO FAILED: " + name + " has no error")
      panic()
    }
  }
}

///|
fn data_string(response : @core.ApiResponse, key : String) -> String {
  match response.data {
    @json.Json::Object(map) =>
      match map.get(key) {
        Some(@json.Json::String(value)) => value
        _ => {
          println("DEMO FAILED: missing string field " + key)
          panic()
        }
      }
    _ => {
      println("DEMO FAILED: response data is not an object")
      panic()
    }
  }
}

///|
fn data_int(response : @core.ApiResponse, key : String) -> Int64 {
  match response.data {
    @json.Json::Object(map) =>
      match map.get(key) {
        Some(@json.Json::Number(value, ..)) => value.to_int64()
        _ => {
          println("DEMO FAILED: missing number field " + key)
          panic()
        }
      }
    _ => {
      println("DEMO FAILED: response data is not an object")
      panic()
    }
  }
}

///|
fn execute_demo(verbose : Bool) -> DemoResult {
  let ledger = @core.AuditLedger::new(
    @core.Fnv1a64Hasher::new(),
    @core.FakeSigner::new(@core.Fnv1a64Hasher::new()),
    checkpoint_every=4,
  )
  let store = @core.InMemoryStore::new(ledger, "moonbridge-gateway")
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
  let adapter = @core.SpyHttpAdapter::new("2026-12-16T09:05:00+08:00")

  let query = @core.execute_query(
    store,
    adapter,
    @core.AsciiNfcNormalizer::new(),
    identity("demo-query"),
    query_envelope(),
    DEMO_NOW_MS,
  )
  expect_ok(query, "1/8 authorized order.query", verbose)
  let query_text = query.data.stringify()
  require(!query_text.contains("internalNote"), "query leaked internalNote")
  require(!query_text.contains("hidden"), "query leaked nested secret")
  let query_redacted = !query_text.contains("internalNote") &&
    !query_text.contains("hidden")

  let params = refund_params()
  let dryrun = @core.execute_dryrun(
    store,
    adapter,
    @core.SeqIdGen::new(),
    @core.AsciiNfcNormalizer::new(),
    @core.Fnv1a64Hasher::new(),
    identity("demo-dryrun"),
    dryrun_envelope(params),
    DEMO_NOW_MS,
  )
  expect_ok(dryrun, "2/8 server-side dryrun", verbose)
  let operation_id = data_string(dryrun, "operationId")
  let dry_run_id = data_string(dryrun, "dryRunId")
  let params_hash = data_string(dryrun, "paramsHash")
  let base_version = data_int(dryrun, "baseVersion")
  require(adapter.commit_calls == 0, "dryrun caused a business write")

  // Build a commit envelope without an approval to prove R2 fail-closed behavior.
  let no_approval_envelope = {
    ..commit_envelope(
      "req-demo-no-approval", params, dry_run_id, base_version, params_hash, "unused",
    ),
    approval_id: None,
  }
  let missing_approval = @core.execute_commit(
    store,
    adapter,
    @core.AsciiNfcNormalizer::new(),
    @core.Fnv1a64Hasher::new(),
    identity("demo-no-approval"),
    no_approval_envelope,
    DEMO_COMMIT_MS,
  )
  expect_error(
    missing_approval,
    @core.APPROVAL_REQUIRED,
    "3/8 missing approval rejected",
    verbose,
  )
  let approval_required = match missing_approval.error {
    Some(error) => error.code == @core.APPROVAL_REQUIRED
    None => false
  }
  require(
    adapter.business_writes == 0,
    "unapproved request reached the adapter",
  )

  let pending = match @core.StorePort::get_operation(store, operation_id) {
    Ok(operation) => operation
    Err(_) => {
      println("DEMO FAILED: operation not found after dryrun")
      panic()
    }
  }
  let approval_id = "ap_demo_1"
  let binding = @core.make_approval_binding(
    pending,
    approval_id,
    ["approver-1"],
    false,
    DEMO_NOW_MS + 600000L,
  )
  let approved = match
    @core.StorePort::store_approval(
      store,
      @core.ApprovalRecord::new(binding),
      DEMO_NOW_MS + 1000L,
    ) {
    Ok(operation) => operation
    Err(_) => {
      println("DEMO FAILED: could not store approval")
      panic()
    }
  }
  require(approved.state == @core.APPROVED, "operation did not enter APPROVED")
  if verbose {
    println("\n=== 4/8 approval stored; operation is APPROVED ===")
  }

  adapter.set_commit_mode(@core.SpyConnectionResetAfterWrite)
  let commit = @core.execute_commit(
    store,
    adapter,
    @core.AsciiNfcNormalizer::new(),
    @core.Fnv1a64Hasher::new(),
    identity("demo-commit"),
    commit_envelope(
      "req-demo-commit", params, dry_run_id, base_version, params_hash, approval_id,
    ),
    DEMO_COMMIT_MS,
  )
  expect_error(
    commit,
    @core.OPERATION_UNKNOWN,
    "5/8 lost commit response becomes UNKNOWN",
    verbose,
  )
  require(
    adapter.business_writes == 1,
    "demo should have exactly one upstream write",
  )

  let retry = @core.execute_commit(
    store,
    adapter,
    @core.AsciiNfcNormalizer::new(),
    @core.Fnv1a64Hasher::new(),
    identity("demo-unknown-retry"),
    commit_envelope(
      "req-demo-retry", params, dry_run_id, base_version, params_hash, approval_id,
    ),
    DEMO_COMMIT_MS + 1000L,
  )
  expect_error(
    retry,
    @core.OPERATION_UNKNOWN,
    "6/8 UNKNOWN retry does not resubmit",
    verbose,
  )
  let unknown_retry_blocked = match retry.error {
    Some(error) => error.code == @core.OPERATION_UNKNOWN
    None => false
  }
  require(
    adapter.commit_calls == 1,
    "UNKNOWN retry caused a second adapter call",
  )
  require(
    adapter.business_writes == 1,
    "UNKNOWN retry caused a second business write",
  )

  let reconciled = @core.reconcile_operation(
    store,
    adapter,
    operation_id,
    "demo-recovery-worker",
    5000L,
    DEMO_COMMIT_MS + 3000L,
    "req-demo-reconcile",
    "trace-demo-reconcile",
  )
  expect_ok(
    reconciled, "7/8 fenced reconciliation observes the upstream result", verbose,
  )
  let reconciled_status = data_string(reconciled, "operationStatus")
  require(
    reconciled_status == "SUCCEEDED",
    "reconciliation did not reach SUCCEEDED",
  )
  require(
    adapter.business_writes == 1,
    "reconciliation repeated the business write",
  )

  let replay = @core.execute_commit(
    store,
    adapter,
    @core.AsciiNfcNormalizer::new(),
    @core.Fnv1a64Hasher::new(),
    identity("demo-idempotent-replay"),
    commit_envelope(
      "req-demo-replay", params, dry_run_id, base_version, params_hash, approval_id,
    ),
    DEMO_COMMIT_MS + 5000L,
  )
  expect_ok(
    replay, "8/8 idempotent replay returns the projected result", verbose,
  )
  require(
    replay.idempotent_replay,
    "final response was not marked idempotent replay",
  )
  require(
    adapter.business_writes == 1,
    "idempotent replay repeated the business write",
  )
  let audit_verified = match
    @core.StorePort::verify_audit(store) {
    Ok(_) => true
    Err(_) => false
  }
  require(audit_verified, "audit verification failed")
  {
    operation_id,
    business_writes: adapter.business_writes,
    commit_calls: adapter.commit_calls,
    query_redacted,
    approval_required,
    unknown_retry_blocked,
    reconciled_status,
    idempotent_replay: replay.idempotent_replay,
    audit_verified,
  }
}

///|
fn main {
  println("MoonBridge P0 demo starting...")
  println(
    "WARNING: in-memory store, Spy Adapter and non-cryptographic test doubles.",
  )
  println("WARNING: development only; no HTTP listener; not production-ready.")
  let result = execute_demo(true)
  // These stage invariants are surfaced in the demo result and asserted by tests.
  ignore((
    result.query_redacted,
    result.approval_required,
    result.unknown_retry_blocked,
    result.reconciled_status,
    result.idempotent_replay,
  ))
  println("\nMoonBridge P0 demo completed successfully.")
  println("operationId=" + result.operation_id)
  println("businessWrites=" + result.business_writes.to_string())
  println("adapterCommitCalls=" + result.commit_calls.to_string())
  println("auditVerified=" + result.audit_verified.to_string())
  println("mode=P0_DEMO_ONLY")
}
