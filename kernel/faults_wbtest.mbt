///| Fault-injection coverage for timeout, response loss, crashes, audit gaps,
///| status re-authorization and read-only audit replay.

///|
test "timeout before write enters UNKNOWN, never resubmits and reconciles NOT_EXECUTED" {
  let store = make_store()
  let adapter = make_adapter()
  let id_gen = SeqIdGen::new()
  let setup = setup_approved(store, adapter, id_gen, "idem-timeout-0001", 1000L)
  adapter.set_commit_mode(SpyTimeoutBeforeWrite)
  let envelope = commit_envelope(
    "req-timeout-1",
    "idem-timeout-0001",
    refund_params(1000L),
    setup.dry_run_id,
    setup.base_version,
    setup.params_hash,
    Some(setup.approval_id),
  )
  let first = execute_commit(
    store,
    adapter,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("timeout-commit-1"),
    envelope,
    commit_now_ms(),
  )
  expect_response_error(first, OPERATION_UNKNOWN)
  assert_true(adapter.commit_calls == 1)
  assert_true(adapter.business_writes == 0)
  let replay = execute_commit(
    store,
    adapter,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("timeout-commit-2"),
    envelope,
    commit_now_ms() + 1000L,
  )
  expect_response_error(replay, OPERATION_UNKNOWN)
  assert_true(adapter.commit_calls == 1)
  assert_true(adapter.business_writes == 0)
  let unknown = ok_value(StorePort::get_operation(store, setup.operation_id))
  assert_true(unknown.state == UNKNOWN)
  assert_true(unknown.fence_token == 1L)
  let status = query_operation(
    store,
    setup.operation_id,
    fresh_identity("timeout-status"),
    commit_now_ms() + 1500L,
    "req-timeout-status",
    "trace-timeout-status",
  )
  expect_response_error(status, OPERATION_UNKNOWN)
  assert_true(adapter.status_calls == 0)
  let reconciled = reconcile_operation(
    store,
    adapter,
    setup.operation_id,
    "timeout-recovery",
    5000L,
    commit_now_ms() + 3000L,
    "req-timeout-reconcile",
    "trace-timeout-reconcile",
  )
  expect_response_error(reconciled, UPSTREAM_ERROR)
  match reconciled.error {
    Some(err) => assert_true(err.operation_status == FAILED)
    None => assert_true(false)
  }
  assert_true(adapter.status_calls == 1)
  assert_true(adapter.commit_calls == 1)
  assert_true(adapter.business_writes == 0)
  let failed = ok_value(StorePort::get_operation(store, setup.operation_id))
  assert_true(failed.state == FAILED)
  assert_true(!failed.original_write_observed)
  assert_true(failed.failure_code == Some("NOT_EXECUTED"))
  match store.quota_for_operation(setup.operation_id) {
    Some(quota) => assert_true(quota.state == Released)
    None => assert_true(false)
  }
  expect_result_error(
    StorePort::begin_compensation(store, setup.operation_id, commit_now_ms() + 4000L),
    PRECONDITION_FAILED,
  )
  assert_true(ok_value(StorePort::verify_audit(store)) == ())
}

///|
test "Gateway crash before adapter dispatch is recovered through fenced lease without a write" {
  let store = make_store()
  let adapter = make_adapter()
  let id_gen = SeqIdGen::new()
  let setup = setup_approved(store, adapter, id_gen, "idem-gw-crash-0001", 800L)
  let req = commit_request(
    setup,
    fresh_identity("gw-crash-commit"),
    "idem-gw-crash-0001",
    800L,
    commit_now_ms(),
  )
  assert_true(StorePort::commit_transaction(store, req) is Ok(Committed(_)))
  let in_flight = ok_value(StorePort::get_operation(store, setup.operation_id))
  assert_true(in_flight.state == COMMITTING)
  assert_true(in_flight.fence_token == 1L)
  assert_true(adapter.commit_calls == 0)
  let recovered = reconcile_operation(
    store,
    adapter,
    setup.operation_id,
    "gateway-crash-recovery",
    5000L,
    commit_now_ms() + 1000L,
    "req-gw-crash-reconcile",
    "trace-gw-crash-reconcile",
  )
  expect_response_error(recovered, UPSTREAM_ERROR)
  match recovered.error {
    Some(err) => assert_true(err.operation_status == FAILED)
    None => assert_true(false)
  }
  assert_true(adapter.commit_calls == 0)
  assert_true(adapter.status_calls == 1)
  assert_true(adapter.business_writes == 0)
  let final_op = ok_value(StorePort::get_operation(store, setup.operation_id))
  assert_true(final_op.state == FAILED)
  assert_true(!final_op.original_write_observed)
  assert_true(final_op.failure_code == Some("NOT_EXECUTED"))
  assert_true(final_op.fence_token == 2L)
  assert_true(final_op.recovery_attempts == 1L)
}

///|
test "Adapter crash after write stays UNKNOWN and reconciliation observes exactly one write" {
  let store = make_store()
  let adapter = make_adapter()
  let id_gen = SeqIdGen::new()
  let setup = setup_approved(store, adapter, id_gen, "idem-adapter-crash-0001", 900L)
  adapter.set_commit_mode(SpyTimeoutAfterWrite)
  let response = execute_commit(
    store,
    adapter,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("adapter-crash-commit"),
    commit_envelope(
      "req-adapter-crash",
      "idem-adapter-crash-0001",
      refund_params(900L),
      setup.dry_run_id,
      setup.base_version,
      setup.params_hash,
      Some(setup.approval_id),
    ),
    commit_now_ms(),
  )
  expect_response_error(response, OPERATION_UNKNOWN)
  assert_true(adapter.commit_calls == 1)
  assert_true(adapter.business_writes == 1)
  let unknown = ok_value(StorePort::get_operation(store, setup.operation_id))
  assert_true(unknown.state == UNKNOWN)
  let reconciled = reconcile_operation(
    store,
    adapter,
    setup.operation_id,
    "adapter-crash-recovery",
    5000L,
    commit_now_ms() + 2000L,
    "req-adapter-crash-reconcile",
    "trace-adapter-crash-reconcile",
  )
  expect_response_ok(reconciled)
  assert_true(response_data_string(reconciled, "operationStatus") == "SUCCEEDED")
  assert_true(adapter.commit_calls == 1)
  assert_true(adapter.status_calls == 1)
  assert_true(adapter.business_writes == 1)
  let succeeded = ok_value(StorePort::get_operation(store, setup.operation_id))
  assert_true(succeeded.state == SUCCEEDED)
  assert_true(succeeded.original_write_observed)
  assert_true(succeeded.recovery_attempts == 1L)
}

///|
test "old system written but audit unavailable fails closed then reconciles truthful evidence" {
  let store = make_store()
  let adapter = make_adapter()
  let id_gen = SeqIdGen::new()
  let setup = setup_approved(store, adapter, id_gen, "idem-audit-gap-0001", 1200L)
  let envelope = commit_envelope(
    "req-audit-gap",
    "idem-audit-gap-0001",
    refund_params(1200L),
    setup.dry_run_id,
    setup.base_version,
    setup.params_hash,
    Some(setup.approval_id),
  )
  let identity = fresh_identity("audit-gap-commit")
  let req = commit_request(setup, identity, "idem-audit-gap-0001", 1200L, commit_now_ms())
  let receipt = match ok_value(StorePort::commit_transaction(store, req)) {
    Committed(value) => value
    Existing(_, _) => {
      assert_true(false)
      abort("unreachable")
    }
  }
  let http_req = commit_http_request(setup, envelope, identity, receipt.fence_token)
  let reply = ok_value(HttpPort::call(adapter, http_req))
  assert_true(reply.status == 200)
  assert_true(adapter.business_writes == 1)
  StorePort::set_audit_available(store, false)
  let result_json = "{\"refundId\":\"rf_audit_gap\",\"status\":\"REFUNDED\",\"amountMinor\":1200,\"currency\":\"CNY\"}"
  expect_result_error(
    StorePort::record_commit_result(
      store,
      {
        operation_id: setup.operation_id,
        fence_token: receipt.fence_token,
        observation: Applied("rf_audit_gap", result_json),
        now_ms: commit_now_ms() + 500L,
      },
    ),
    AUDIT_UNAVAILABLE,
  )
  let pending = ok_value(StorePort::get_operation(store, setup.operation_id))
  assert_true(pending.state == UNKNOWN)
  assert_true(pending.original_write_observed)
  assert_true(pending.result_json is Some(_))
  let entries_before = AuditPort::entries_for_operation(store.audit, setup.operation_id)
  let mut observed_before = 0
  for entry in entries_before {
    if entry.event_type == CommitObserved {
      observed_before = observed_before + 1
    }
  }
  assert_true(observed_before == 0)
  assert_true(ok_value(AuditPort::verify_chain(store.audit)) == ())
  StorePort::set_audit_available(store, true)
  let reconciled = reconcile_operation(
    store,
    adapter,
    setup.operation_id,
    "audit-recovery",
    5000L,
    commit_now_ms() + 2000L,
    "req-audit-reconcile",
    "trace-audit-reconcile",
  )
  expect_response_ok(reconciled)
  assert_true(response_data_string(reconciled, "operationStatus") == "SUCCEEDED")
  assert_true(adapter.commit_calls == 1)
  assert_true(adapter.status_calls == 1)
  assert_true(adapter.business_writes == 1)
  let entries_after = AuditPort::entries_for_operation(store.audit, setup.operation_id)
  let mut observed_after = 0
  for entry in entries_after {
    if entry.event_type == CommitObserved {
      observed_after = observed_after + 1
    }
  }
  assert_true(observed_after == 1)
  assert_true(ok_value(StorePort::verify_audit(store)) == ())
  let final_op = ok_value(StorePort::get_operation(store, setup.operation_id))
  assert_true(final_op.state == SUCCEEDED)
  assert_true(final_op.original_write_observed)
  assert_true(final_op.failure_code is None)
}

///|
test "audit unavailable before R2 commit returns AUDIT_UNAVAILABLE with zero upstream calls" {
  let store = make_store()
  let adapter = make_adapter()
  let id_gen = SeqIdGen::new()
  let setup = setup_approved(store, adapter, id_gen, "idem-audit-pre-0001", 400L)
  StorePort::set_audit_available(store, false)
  let response = execute_commit(
    store,
    adapter,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("audit-pre-commit"),
    commit_envelope(
      "req-audit-pre",
      "idem-audit-pre-0001",
      refund_params(400L),
      setup.dry_run_id,
      setup.base_version,
      setup.params_hash,
      Some(setup.approval_id),
    ),
    commit_now_ms(),
  )
  expect_response_error(response, AUDIT_UNAVAILABLE)
  match response.error {
    Some(err) => {
      assert_true(err.operation_status == APPROVED)
      assert_true(!err.retryable)
    }
    None => assert_true(false)
  }
  assert_true(adapter.commit_calls == 0)
  assert_true(adapter.business_writes == 0)
  let op = ok_value(StorePort::get_operation(store, setup.operation_id))
  assert_true(op.state == APPROVED)
  assert_true(op.fence_token == 0L)
  StorePort::set_audit_available(store, true)
  assert_true(ok_value(StorePort::verify_audit(store)) == ())
}

///|
test "status query reauthorizes and audit replay remains strictly read-only" {
  let store = make_store()
  let adapter = make_adapter()
  let id_gen = SeqIdGen::new()
  let setup = setup_approved(store, adapter, id_gen, "idem-replay-0001", 600L)
  let committed = execute_commit(
    store,
    adapter,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("replay-commit"),
    commit_envelope(
      "req-replay-commit",
      "idem-replay-0001",
      refund_params(600L),
      setup.dry_run_id,
      setup.base_version,
      setup.params_hash,
      Some(setup.approval_id),
    ),
    commit_now_ms(),
  )
  expect_response_ok(committed)
  assert_true(adapter.commit_calls == 1)
  assert_true(adapter.status_calls == 0)
  let outbox_before = store.outbox_for_operation(setup.operation_id).length()
  let op_before = ok_value(StorePort::get_operation(store, setup.operation_id))
  let entries_before = ok_value(replay_audit_readonly(store, setup.operation_id))
  let entries_again = ok_value(replay_audit_readonly(store, setup.operation_id))
  assert_true(entries_before.length() == entries_again.length())
  assert_true(entries_before.length() > 0)
  assert_true(adapter.commit_calls == 1)
  assert_true(adapter.status_calls == 0)
  assert_true(adapter.query_calls == 0)
  assert_true(store.outbox_for_operation(setup.operation_id).length() == outbox_before)
  let op_after = ok_value(StorePort::get_operation(store, setup.operation_id))
  assert_true(op_after.state == op_before.state)
  assert_true(op_after.version == op_before.version)
  assert_true(op_after.fence_token == op_before.fence_token)
  store.upsert_live_user({
    tenant: "tenant-a",
    user_id: "user-1",
    active: false,
    auth_epoch: 1L,
  })
  let denied = query_operation(
    store,
    setup.operation_id,
    fresh_identity("revoked-status-query"),
    commit_now_ms() + 1000L,
    "req-status-revoked",
    "trace-status-revoked",
  )
  expect_response_error(denied, AUTHZ_DENIED)
  assert_true(adapter.status_calls == 0)
  assert_true(adapter.commit_calls == 1)
  store.upsert_live_user({
    tenant: "tenant-a",
    user_id: "user-1",
    active: true,
    auth_epoch: 1L,
  })
  let ok_status = query_operation(
    store,
    setup.operation_id,
    fresh_identity("allowed-status-query"),
    commit_now_ms() + 2000L,
    "req-status-allowed",
    "trace-status-allowed",
  )
  expect_response_ok(ok_status)
  assert_true(adapter.status_calls == 0)
}

///|
test "crash after downstream response before save reconciles with exactly one write" {
  let store = make_store()
  let adapter = make_adapter()
  let id_gen = SeqIdGen::new()
  let setup = setup_approved(store, adapter, id_gen, "idem-response-crash-0001", 1500L)
  let envelope = commit_envelope(
    "req-response-crash",
    "idem-response-crash-0001",
    refund_params(1500L),
    setup.dry_run_id,
    setup.base_version,
    setup.params_hash,
    Some(setup.approval_id),
  )
  let identity = fresh_identity("response-crash-commit")
  let req = commit_request(
    setup,
    identity,
    "idem-response-crash-0001",
    1500L,
    commit_now_ms(),
  )
  let receipt = match ok_value(StorePort::commit_transaction(store, req)) {
    Committed(value) => value
    Existing(_, _) => {
      assert_true(false)
      abort("unreachable")
    }
  }
  let http_req = commit_http_request(setup, envelope, identity, receipt.fence_token)
  let reply = ok_value(HttpPort::call(adapter, http_req))
  assert_true(reply.status == 200)
  assert_true(adapter.commit_calls == 1)
  assert_true(adapter.business_writes == 1)
  // The gateway process dies after receiving the APPLIED reply but before it
  // persists the observation. Only the upstream side effect exists.
  let crashed = ok_value(StorePort::get_operation(store, setup.operation_id))
  assert_true(crashed.state == COMMITTING)
  assert_true(!crashed.original_write_observed)
  assert_true(crashed.result_json is None)
  assert_true(crashed.upstream_record_id is None)
  // A replacement worker reconciles through a read-only status query.
  let reconciled = reconcile_operation(
    store,
    adapter,
    setup.operation_id,
    "recovery-after-response",
    5000L,
    commit_now_ms() + 1000L,
    "req-response-reconcile",
    "trace-response-reconcile",
  )
  expect_response_ok(reconciled)
  assert_true(response_data_string(reconciled, "operationStatus") == "SUCCEEDED")
  assert_true(adapter.commit_calls == 1)
  assert_true(adapter.status_calls == 1)
  assert_true(adapter.business_writes == 1)
  let succeeded = ok_value(StorePort::get_operation(store, setup.operation_id))
  assert_true(succeeded.state == SUCCEEDED)
  assert_true(succeeded.original_write_observed)
  assert_true(succeeded.upstream_record_id == Some("rf_" + setup.operation_id))
  assert_true(succeeded.recovery_attempts == 1L)
  match store.quota_for_operation(setup.operation_id) {
    Some(quota) => assert_true(quota.state == Settled)
    None => assert_true(false)
  }
  // A stale token from the crashed process cannot overwrite the outcome.
  expect_result_error(
    StorePort::record_commit_result(
      store,
      {
        operation_id: setup.operation_id,
        fence_token: receipt.fence_token,
        observation: Applied("rf_stale", "{\"status\":\"REFUNDED\"}"),
        now_ms: commit_now_ms() + 2000L,
      },
    ),
    PRECONDITION_FAILED,
  )
  assert_true(adapter.commit_calls == 1)
  assert_true(adapter.business_writes == 1)
  assert_true(ok_value(StorePort::verify_audit(store)) == ())
}
