///| End-to-end R2 vertical slice, approval tamper, revocation and dual-replica
/// commit race over memory ports and SpyHttpAdapter.

///|
fn commit_http_request(
  setup : ApprovalSetup,
  envelope : ParsedEnvelope,
  identity : TrustedIdentity,
  fence_token : Int64,
) -> HttpRequest raise {
  {
    http_method: "POST",
    path: "/refund/create",
    capability: "order.refund.create",
    operation_id: setup.operation_id,
    idempotency_key: envelope.idempotency_key,
    dry_run_id: setup.dry_run_id,
    expected_version: setup.base_version,
    fence_token,
    approval_id: Some(setup.approval_id),
    row_policy_ref: "own-tenant-refundable-order",
    tenant: identity.tenant,
    user_id: identity.user_id,
    body_json: ok_value(canonicalize_jcs(refund_params(19900L))),
    trace_id: envelope.request_id,
  }
}

///|
test "R2 vertical slice: dryrun, approval, commit, UNKNOWN, status query, reconciliation, replay" {
  let store = make_store()
  let adapter = make_adapter()
  let id_gen = SeqIdGen::new()
  let params = refund_params(19900L)
  let dryrun = execute_dryrun(
    store,
    adapter,
    id_gen,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("slice-dry"),
    dryrun_envelope("req-slice-dry", "idem-slice-0001", params),
    now_ms(),
  )
  expect_response_ok(dryrun)
  assert_true(!dryrun.idempotent_replay)
  let operation_id = response_data_string(dryrun, "operationId")
  let dry_run_id = response_data_string(dryrun, "dryRunId")
  let params_hash = response_data_string(dryrun, "paramsHash")
  let base_version = response_data_int(dryrun, "baseVersion")
  assert_true(response_data_bool(dryrun, "approvalRequired"))
  assert_true(response_data_string(dryrun, "operationStatus") == "APPROVAL_PENDING")
  assert_true(adapter.dryrun_calls == 1)
  assert_true(adapter.commit_calls == 0)
  let missing_approval = execute_commit(
    store,
    adapter,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("slice-missing-approval"),
    commit_envelope(
      "req-slice-no-approval",
      "idem-slice-0001",
      params,
      dry_run_id,
      base_version,
      params_hash,
      None,
    ),
    commit_now_ms(),
  )
  expect_response_error(missing_approval, APPROVAL_REQUIRED)
  assert_true(adapter.commit_calls == 0)
  let pending = ok_value(StorePort::get_operation(store, operation_id))
  assert_true(pending.state == APPROVAL_PENDING)
  let approval_id = "ap_slice_1"
  let binding = make_approval_binding(
    pending,
    approval_id,
    ["approver-1"],
    false,
    now_ms() + 600000L,
  )
  let approved = ok_value(
    StorePort::store_approval(store, ApprovalRecord::new(binding), now_ms() + 1000L),
  )
  assert_true(approved.state == APPROVED)
  adapter.set_commit_mode(SpyConnectionResetAfterWrite)
  let commit = execute_commit(
    store,
    adapter,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("slice-commit"),
    commit_envelope(
      "req-slice-commit",
      "idem-slice-0001",
      params,
      dry_run_id,
      base_version,
      params_hash,
      Some(approval_id),
    ),
    commit_now_ms(),
  )
  expect_response_error(commit, OPERATION_UNKNOWN)
  assert_true(commit.operation_id == Some(operation_id))
  match commit.error {
    Some(err) => {
      assert_true(err.operation_status == UNKNOWN)
      assert_true(!err.retryable)
    }
    None => assert_true(false)
  }
  assert_true(adapter.commit_calls == 1)
  assert_true(adapter.business_writes == 1)
  assert_true(adapter.status_calls == 0)
  let unknown_op = ok_value(StorePort::get_operation(store, operation_id))
  assert_true(unknown_op.state == UNKNOWN)
  assert_true(unknown_op.fence_token == 1L)
  assert_true(!unknown_op.original_write_observed)
  let replay_commit = execute_commit(
    store,
    adapter,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("slice-commit-retry"),
    commit_envelope(
      "req-slice-commit-retry",
      "idem-slice-0001",
      params,
      dry_run_id,
      base_version,
      params_hash,
      Some(approval_id),
    ),
    commit_now_ms() + 1000L,
  )
  expect_response_error(replay_commit, OPERATION_UNKNOWN)
  assert_true(adapter.commit_calls == 1)
  assert_true(adapter.business_writes == 1)
  let status_unknown = query_operation(
    store,
    operation_id,
    fresh_identity("slice-status-unknown"),
    commit_now_ms() + 2000L,
    "req-status-unknown",
    "trace-status-unknown",
  )
  expect_response_error(status_unknown, OPERATION_UNKNOWN)
  match status_unknown.error {
    Some(err) => assert_true(err.operation_status == UNKNOWN)
    None => assert_true(false)
  }
  assert_true(adapter.status_calls == 0)
  store.switches().set_global_write_kill(true)
  let reconciled = reconcile_operation(
    store,
    adapter,
    operation_id,
    "reconcile-worker-1",
    5000L,
    commit_now_ms() + 3000L,
    "req-reconcile",
    "trace-reconcile",
  )
  expect_response_ok(reconciled)
  assert_true(response_data_string(reconciled, "operationStatus") == "SUCCEEDED")
  let reconciled_text = reconciled.data.stringify()
  assert_true(reconciled_text.contains("rf_" + operation_id))
  assert_true(!reconciled_text.contains("internalSecret"))
  assert_true(adapter.status_calls == 1)
  assert_true(adapter.commit_calls == 1)
  assert_true(adapter.business_writes == 1)
  store.switches().set_global_write_kill(false)
  let succeeded_op = ok_value(StorePort::get_operation(store, operation_id))
  assert_true(succeeded_op.state == SUCCEEDED)
  assert_true(succeeded_op.fence_token == 2L)
  assert_true(succeeded_op.original_write_observed)
  assert_true(succeeded_op.recovery_attempts == 1L)
  match store.quota_for_operation(operation_id) {
    Some(quota) => assert_true(quota.state == Settled)
    None => assert_true(false)
  }
  match store.lookup_idempotency("tenant-a", "agent-1", "order.refund.create", "idem-slice-0001") {
    Some(record) => assert_true(record.state == Completed)
    None => assert_true(false)
  }
  let status_ok = query_operation(
    store,
    operation_id,
    fresh_identity("slice-status-ok"),
    commit_now_ms() + 4000L,
    "req-status-ok",
    "trace-status-ok",
  )
  expect_response_ok(status_ok)
  assert_true(response_data_string(status_ok, "operationStatus") == "SUCCEEDED")
  assert_true(status_ok.operation_id == Some(operation_id))
  assert_true(!status_ok.idempotent_replay)
  assert_true(!status_ok.data.stringify().contains("internalSecret"))
  let replay_ok = execute_commit(
    store,
    adapter,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("slice-commit-replay-ok"),
    commit_envelope(
      "req-slice-commit-replay",
      "idem-slice-0001",
      params,
      dry_run_id,
      base_version,
      params_hash,
      Some(approval_id),
    ),
    commit_now_ms() + 5000L,
  )
  expect_response_ok(replay_ok)
  assert_true(replay_ok.idempotent_replay)
  assert_true(replay_ok.operation_id == Some(operation_id))
  assert_true(!replay_ok.data.stringify().contains("internalSecret"))
  assert_true(adapter.commit_calls == 1)
  assert_true(adapter.business_writes == 1)
  let narrow_spec = { ..refund_create_spec(), readable_fields: ["refundId", "status"] }
  let reprojected = operation_status_response(
    store,
    operation_id,
    narrow_spec,
    "req-reproject",
    "trace-reproject",
    false,
  )
  expect_response_ok(reprojected)
  let reprojected_text = reprojected.data.stringify()
  assert_true(reprojected_text.contains("refundId"))
  assert_true(!reprojected_text.contains("amountMinor"))
  assert_true(!reprojected_text.contains("internalSecret"))
  let entries = ok_value(replay_audit_readonly(store, operation_id))
  let mut commit_started = 0
  let mut commit_observed = 0
  let mut unknown_events = 0
  let mut commit_started_before_observed = false
  for entry in entries {
    if entry.event_type == CommitStarted {
      commit_started = commit_started + 1
    }
    if entry.event_type == CommitObserved {
      commit_observed = commit_observed + 1
      if commit_started == 1 {
        commit_started_before_observed = true
      }
    }
    if entry.event_type == OperationUnknown {
      unknown_events = unknown_events + 1
    }
  }
  assert_true(commit_started == 1)
  assert_true(commit_observed == 1)
  assert_true(commit_started_before_observed)
  assert_true(unknown_events == 1)
  assert_true(adapter.commit_calls == 1)
  assert_true(adapter.status_calls == 1)
  let outbox = store.outbox_for_operation(operation_id)
  let mut last_seq = 0L
  for event in outbox {
    assert_true(event.sequence > last_seq)
    last_seq = event.sequence
  }
  assert_true(ok_value(StorePort::verify_audit(store)) == ())
}

///|
test "approval swap, post-dryrun modification and approval-time revocation reach zero adapter writes" {
  let store = make_store()
  let adapter = make_adapter()
  let id_gen = SeqIdGen::new()
  let a = setup_approved(store, adapter, id_gen, "idem-swap-0001", 100L)
  let b = setup_approved(store, adapter, id_gen, "idem-swap-0002", 200L)
  let swapped = execute_commit(
    store,
    adapter,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("swap-commit"),
    commit_envelope(
      "req-swap",
      "idem-swap-0002",
      refund_params(200L),
      b.dry_run_id,
      b.base_version,
      b.params_hash,
      Some(a.approval_id),
    ),
    commit_now_ms(),
  )
  expect_response_error(swapped, APPROVAL_MISMATCH)
  assert_true(adapter.commit_calls == 0)
  let modified = execute_commit(
    store,
    adapter,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("modified-commit"),
    commit_envelope(
      "req-modified",
      "idem-swap-0002",
      refund_params(999L),
      b.dry_run_id,
      b.base_version,
      b.params_hash,
      Some(b.approval_id),
    ),
    commit_now_ms(),
  )
  expect_response_error(modified, PRECONDITION_FAILED)
  assert_true(adapter.commit_calls == 0)
  let wrong_version = execute_commit(
    store,
    adapter,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("wrong-version"),
    commit_envelope(
      "req-wrong-version",
      "idem-swap-0002",
      refund_params(200L),
      b.dry_run_id,
      b.base_version + 1L,
      b.params_hash,
      Some(b.approval_id),
    ),
    commit_now_ms(),
  )
  expect_response_error(wrong_version, PRECONDITION_FAILED)
  assert_true(adapter.commit_calls == 0)
  let unchanged = ok_value(StorePort::get_operation(store, b.operation_id))
  assert_true(unchanged.state == APPROVED)
  assert_true(unchanged.fence_token == 0L)
  let c = setup_approved(store, adapter, id_gen, "idem-swap-0003", 300L)
  store.upsert_live_user({
    tenant: "tenant-a",
    user_id: "user-1",
    active: false,
    auth_epoch: 1L,
  })
  let revoked = execute_commit(
    store,
    adapter,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("revoked-commit"),
    commit_envelope(
      "req-revoked",
      "idem-swap-0003",
      refund_params(300L),
      c.dry_run_id,
      c.base_version,
      c.params_hash,
      Some(c.approval_id),
    ),
    commit_now_ms(),
  )
  expect_response_error(revoked, AUTHZ_DENIED)
  assert_true(adapter.commit_calls == 0)
  assert_true(adapter.business_writes == 0)
  let c_op = ok_value(StorePort::get_operation(store, c.operation_id))
  assert_true(c_op.state == APPROVED)
  assert_true(c_op.fence_token == 0L)
}

///|
test "dual replica commit race produces one fence and exactly one business write" {
  let store = make_store()
  let adapter = make_adapter()
  let id_gen = SeqIdGen::new()
  let setup = setup_approved(store, adapter, id_gen, "idem-race-0001", 777L)
  let env1 = commit_envelope(
    "req-race-1",
    "idem-race-0001",
    refund_params(777L),
    setup.dry_run_id,
    setup.base_version,
    setup.params_hash,
    Some(setup.approval_id),
  )
  let env2 = commit_envelope(
    "req-race-2",
    "idem-race-0001",
    refund_params(777L),
    setup.dry_run_id,
    setup.base_version,
    setup.params_hash,
    Some(setup.approval_id),
  )
  let id1 = fresh_identity("race-replica-1")
  let id2 = fresh_identity("race-replica-2")
  let req1 = commit_request(setup, id1, "idem-race-0001", 777L, commit_now_ms())
  let req2 = commit_request(setup, id2, "idem-race-0001", 777L, commit_now_ms())
  let first = ok_value(StorePort::commit_transaction(store, req1))
  let fence = match first {
    Committed(receipt) => receipt.fence_token
    Existing(_, _) => {
      assert_true(false)
      0L
    }
  }
  match ok_value(StorePort::commit_transaction(store, req2)) {
    Existing(op_id, state) => {
      assert_true(op_id == setup.operation_id)
      assert_true(state == COMMITTING)
    }
    Committed(_) => assert_true(false)
  }
  let mut commit_started_count = 0
  for entry in AuditPort::entries_for_operation(store.audit, setup.operation_id) {
    if entry.event_type == CommitStarted {
      commit_started_count = commit_started_count + 1
    }
  }
  assert_true(commit_started_count == 1)
  let request = commit_http_request(setup, env1, id1, fence)
  let reply = ok_value(HttpPort::call(adapter, request))
  assert_true(reply.status == 200)
  assert_true(adapter.commit_calls == 1)
  assert_true(adapter.business_writes == 1)
  let result_json = "{\"refundId\":\"rf_race\",\"status\":\"REFUNDED\",\"amountMinor\":777,\"currency\":\"CNY\"}"
  let final_op = ok_value(
    StorePort::record_commit_result(
      store,
      {
        operation_id: setup.operation_id,
        fence_token: fence,
        observation: Applied("rf_race", result_json),
        now_ms: commit_now_ms() + 1000L,
      },
    ),
  )
  assert_true(final_op.state == SUCCEEDED)
  let gateway_replay = execute_commit(
    store,
    adapter,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("race-replay"),
    env2,
    commit_now_ms() + 2000L,
  )
  expect_response_ok(gateway_replay)
  assert_true(gateway_replay.idempotent_replay)
  assert_true(adapter.commit_calls == 1)
  assert_true(adapter.business_writes == 1)
}
