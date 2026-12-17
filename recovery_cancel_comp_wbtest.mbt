///| Recovery fencing, cancel resumeState and compensation-boundary tests.

///|
test "recovery lease fencing rejects stale instances and supports expiry takeover" {
  let store = make_store()
  let adapter = make_adapter()
  let id_gen = SeqIdGen::new()
  let setup = setup_approved(store, adapter, id_gen, "idem-fence-0001", 1000L)
  let req = commit_request(
    setup,
    fresh_identity("fence-commit"),
    "idem-fence-0001",
    1000L,
    commit_now_ms(),
  )
  let receipt = match ok_value(StorePort::commit_transaction(store, req)) {
    Committed(value) => value
    Existing(_, _) => {
      assert_true(false)
      abort("unreachable")
    }
  }
  assert_true(receipt.fence_token == 1L)
  assert_true(StorePort::validate_adapter_commit(store, setup.operation_id, 1L) is Ok(_))
  let lease1 = ok_value(
    StorePort::acquire_recovery_lease(
      store,
      setup.operation_id,
      "recovery-1",
      commit_now_ms() + 100L,
      5000L,
    ),
  )
  assert_true(lease1.fence_token == 2L)
  assert_true(lease1.expires_at_ms == commit_now_ms() + 5100L)
  expect_result_error(
    StorePort::validate_adapter_commit(store, setup.operation_id, 1L),
    PRECONDITION_FAILED,
  )
  expect_result_error(
    StorePort::validate_adapter_commit(store, setup.operation_id, 2L),
    PRECONDITION_FAILED,
  )
  expect_result_error(
    StorePort::record_commit_result(
      store,
      {
        operation_id: setup.operation_id,
        fence_token: 1L,
        observation: Applied("rf_stale", "{\"status\":\"REFUNDED\"}"),
        now_ms: commit_now_ms() + 200L,
      },
    ),
    PRECONDITION_FAILED,
  )
  expect_result_error(
    StorePort::mark_operation_unknown(
      store,
      setup.operation_id,
      1L,
      commit_now_ms() + 200L,
    ),
    PRECONDITION_FAILED,
  )
  expect_result_error(
    StorePort::acquire_recovery_lease(
      store,
      setup.operation_id,
      "recovery-2",
      commit_now_ms() + 200L,
      1000L,
    ),
    PRECONDITION_FAILED,
  )
  let still_unknown = ok_value(
    StorePort::reconcile_observation(
      store,
      {
        operation_id: setup.operation_id,
        worker_id: "recovery-1",
        lease_fence: 2L,
        observation: StillUnknown,
        now_ms: commit_now_ms() + 300L,
      },
    ),
  )
  assert_true(still_unknown.state == UNKNOWN)
  assert_true(still_unknown.recovery_attempts == 1L)
  assert_true(!still_unknown.original_write_observed)
  let reconciled = ok_value(
    StorePort::reconcile_observation(
      store,
      {
        operation_id: setup.operation_id,
        worker_id: "recovery-1",
        lease_fence: 2L,
        observation: Applied(
          "rf_recovered",
          "{\"refundId\":\"rf_recovered\",\"status\":\"REFUNDED\",\"amountMinor\":1000,\"currency\":\"CNY\"}",
        ),
        now_ms: commit_now_ms() + 5000L,
      },
    ),
  )
  assert_true(reconciled.state == SUCCEEDED)
  assert_true(reconciled.original_write_observed)
  assert_true(reconciled.upstream_record_id == Some("rf_recovered"))
  assert_true(reconciled.recovery_attempts == 2L)
  assert_true(store.leases.get(setup.operation_id) is None)
  match store.quota_for_operation(setup.operation_id) {
    Some(quota) => assert_true(quota.state == Settled)
    None => assert_true(false)
  }
  assert_true(StorePort::validate_adapter_commit(store, setup.operation_id, 2L) is Err(_))
  assert_true(ok_value(StorePort::verify_audit(store)) == ())
  let setup2 = setup_approved(store, adapter, id_gen, "idem-fence-0002", 2000L)
  let req2 = commit_request(
    setup2,
    fresh_identity("fence-commit-2"),
    "idem-fence-0002",
    2000L,
    commit_now_ms(),
  )
  assert_true(StorePort::commit_transaction(store, req2) is Ok(Committed(_)))
  let lease_a = ok_value(
    StorePort::acquire_recovery_lease(
      store,
      setup2.operation_id,
      "worker-a",
      commit_now_ms() + 100L,
      1000L,
    ),
  )
  assert_true(lease_a.fence_token == 2L)
  expect_result_error(
    StorePort::acquire_recovery_lease(
      store,
      setup2.operation_id,
      "worker-b",
      commit_now_ms() + 500L,
      1000L,
    ),
    PRECONDITION_FAILED,
  )
  let lease_b = ok_value(
    StorePort::acquire_recovery_lease(
      store,
      setup2.operation_id,
      "worker-b",
      commit_now_ms() + 2000L,
      1000L,
    ),
  )
  assert_true(lease_b.fence_token == 3L)
  expect_result_error(
    StorePort::reconcile_observation(
      store,
      {
        operation_id: setup2.operation_id,
        worker_id: "worker-a",
        lease_fence: 2L,
        observation: NotExecuted,
        now_ms: commit_now_ms() + 2100L,
      },
    ),
    PRECONDITION_FAILED,
  )
  let not_executed = ok_value(
    StorePort::reconcile_observation(
      store,
      {
        operation_id: setup2.operation_id,
        worker_id: "worker-b",
        lease_fence: 3L,
        observation: NotExecuted,
        now_ms: commit_now_ms() + 2200L,
      },
    ),
  )
  assert_true(not_executed.state == FAILED)
  assert_true(!not_executed.original_write_observed)
  assert_true(not_executed.failure_code == Some("NOT_EXECUTED"))
}

///|
test "cancel request saves resumeState; in-flight tracking resumes and side effect remains recorded" {
  let store = make_store()
  let adapter = make_adapter()
  let id_gen = SeqIdGen::new()
  let pre = setup_approved(store, adapter, id_gen, "idem-cancel-0001", 100L)
  match ok_value(StorePort::request_cancel(store, pre.operation_id, commit_now_ms())) {
    Cancelled => ()
    MustResumeTracking(_) => assert_true(false)
  }
  let cancelled = ok_value(StorePort::get_operation(store, pre.operation_id))
  assert_true(cancelled.state == CANCELLED)
  assert_true(cancelled.cancel_resume == Some(APPROVED))
  expect_result_error(
    StorePort::resume_cancelled_tracking(store, pre.operation_id, commit_now_ms() + 100L),
    PRECONDITION_FAILED,
  )
  let flight = setup_approved(store, adapter, id_gen, "idem-cancel-0002", 200L)
  let req = commit_request(
    flight,
    fresh_identity("cancel-commit"),
    "idem-cancel-0002",
    200L,
    commit_now_ms(),
  )
  assert_true(StorePort::commit_transaction(store, req) is Ok(Committed(_)))
  match ok_value(StorePort::request_cancel(store, flight.operation_id, commit_now_ms() + 1000L)) {
    MustResumeTracking(state) => assert_true(state == COMMITTING)
    Cancelled => assert_true(false)
  }
  let cancel_requested = ok_value(StorePort::get_operation(store, flight.operation_id))
  assert_true(cancel_requested.state == CANCEL_REQUESTED)
  assert_true(cancel_requested.cancel_resume == Some(COMMITTING))
  expect_result_error(
    StorePort::record_commit_result(
      store,
      {
        operation_id: flight.operation_id,
        fence_token: 1L,
        observation: Applied("rf_cancel_late", "{\"status\":\"REFUNDED\"}"),
        now_ms: commit_now_ms() + 1100L,
      },
    ),
    PRECONDITION_FAILED,
  )
  let restored = ok_value(
    StorePort::resume_cancelled_tracking(store, flight.operation_id, commit_now_ms() + 1200L),
  )
  assert_true(restored.state == COMMITTING)
  assert_true(restored.cancel_resume is None)
  assert_true(restored.fence_token == 1L)
  let succeeded = ok_value(
    StorePort::record_commit_result(
      store,
      {
        operation_id: flight.operation_id,
        fence_token: 1L,
        observation: Applied(
          "rf_cancel_late",
          "{\"refundId\":\"rf_cancel_late\",\"status\":\"REFUNDED\"}",
        ),
        now_ms: commit_now_ms() + 1300L,
      },
    ),
  )
  assert_true(succeeded.state == SUCCEEDED)
  assert_true(succeeded.original_write_observed)
  assert_true(succeeded.result_json is Some(_))
  expect_result_error(
    StorePort::request_cancel(store, flight.operation_id, commit_now_ms() + 1400L),
    PRECONDITION_FAILED,
  )
  let mut cancelled_events = 0
  let mut resume_events = 0
  for entry in AuditPort::entries_for_operation(store.audit, flight.operation_id) {
    if entry.event_type == Cancelled {
      cancelled_events = cancelled_events + 1
    }
    if entry.event_type == Reconciliation {
      resume_events = resume_events + 1
    }
  }
  assert_true(cancelled_events == 0)
  assert_true(resume_events >= 1)
}

///|
test "compensation failure enters unresolved manual queue and never claims rollback" {
  let store = make_store()
  let adapter = make_adapter()
  let id_gen = SeqIdGen::new()
  let setup = setup_approved(store, adapter, id_gen, "idem-comp-0001", 300L)
  adapter.set_commit_mode(SpyFailExplicit)
  let response = execute_commit(
    store,
    adapter,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("comp-fail-commit"),
    commit_envelope(
      "req-comp-fail",
      "idem-comp-0001",
      refund_params(300L),
      setup.dry_run_id,
      setup.base_version,
      setup.params_hash,
      Some(setup.approval_id),
    ),
    commit_now_ms(),
  )
  expect_response_error(response, UPSTREAM_ERROR)
  match response.error {
    Some(err) => assert_true(!err.retryable)
    None => assert_true(false)
  }
  let failed = ok_value(StorePort::get_operation(store, setup.operation_id))
  assert_true(failed.state == FAILED)
  assert_true(failed.original_write_observed)
  assert_true(failed.fence_token == 1L)
  let compensating = ok_value(
    StorePort::begin_compensation(store, setup.operation_id, commit_now_ms() + 2000L),
  )
  assert_true(compensating.state == COMPENSATING)
  assert_true(compensating.fence_token == 2L)
  assert_true(compensating.original_write_observed)
  expect_result_error(
    StorePort::validate_adapter_compensation(store, setup.operation_id, 1L),
    PRECONDITION_FAILED,
  )
  assert_true(
    StorePort::validate_adapter_compensation(store, setup.operation_id, 2L) is Ok(_),
  )
  let final_state = ok_value(
    StorePort::finish_compensation(
      store,
      setup.operation_id,
      2L,
      false,
      "compensation_rejected",
      commit_now_ms() + 3000L,
    ),
  )
  assert_true(final_state.state == COMPENSATION_FAILED)
  assert_true(final_state.original_write_observed)
  assert_true(final_state.manual_review_reason == Some("compensation_rejected"))
  let queue = store.manual_queue_items()
  assert_true(queue.length() == 1)
  assert_true(queue[0].operation_id == setup.operation_id)
  assert_true(queue[0].reason == "compensation_rejected")
  assert_true(!queue[0].resolved)
  match store.quota_for_operation(setup.operation_id) {
    Some(quota) => assert_true(quota.state == QuotaReserved)
    None => assert_true(false)
  }
  match store.lookup_idempotency("tenant-a", "agent-1", "order.refund.create", "idem-comp-0001") {
    Some(record) => assert_true(record.state == Reserved)
    None => assert_true(false)
  }
  assert_true(store.mark_manual_item_resolved(setup.operation_id))
  assert_true(!store.mark_manual_item_resolved(setup.operation_id))
  assert_true(store.manual_queue_items()[0].resolved)
  let mut comp_started = 0
  let mut comp_failed = 0
  for entry in AuditPort::entries_for_operation(store.audit, setup.operation_id) {
    if entry.event_type == CompensationStarted {
      comp_started = comp_started + 1
    }
    if entry.event_type == CompensationFailed {
      comp_failed = comp_failed + 1
    }
  }
  assert_true(comp_started == 1)
  assert_true(comp_failed == 1)
  expect_result_error(
    StorePort::begin_compensation(store, setup.operation_id, commit_now_ms() + 4000L),
    PRECONDITION_FAILED,
  )
  assert_true(ok_value(StorePort::verify_audit(store)) == ())
  let setup_not_executed = setup_approved(store, adapter, id_gen, "idem-comp-0002", 400L)
  adapter.set_commit_mode(SpyNotExecuted)
  let not_executed_resp = execute_commit(
    store,
    adapter,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("not-executed-commit"),
    commit_envelope(
      "req-not-executed",
      "idem-comp-0002",
      refund_params(400L),
      setup_not_executed.dry_run_id,
      setup_not_executed.base_version,
      setup_not_executed.params_hash,
      Some(setup_not_executed.approval_id),
    ),
    commit_now_ms(),
  )
  expect_response_error(not_executed_resp, UPSTREAM_ERROR)
  let not_executed_op = ok_value(
    StorePort::get_operation(store, setup_not_executed.operation_id),
  )
  assert_true(not_executed_op.state == FAILED)
  assert_true(!not_executed_op.original_write_observed)
  expect_result_error(
    StorePort::begin_compensation(
      store,
      setup_not_executed.operation_id,
      commit_now_ms() + 2000L,
    ),
    PRECONDITION_FAILED,
  )
  let setup_success = setup_approved(store, adapter, id_gen, "idem-comp-0003", 500L)
  adapter.set_commit_mode(SpyFailExplicit)
  let _ = execute_commit(
    store,
    adapter,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("comp-success-commit"),
    commit_envelope(
      "req-comp-success",
      "idem-comp-0003",
      refund_params(500L),
      setup_success.dry_run_id,
      setup_success.base_version,
      setup_success.params_hash,
      Some(setup_success.approval_id),
    ),
    commit_now_ms(),
  )
  let _ = ok_value(
    StorePort::begin_compensation(store, setup_success.operation_id, commit_now_ms() + 2000L),
  )
  let compensated = ok_value(
    StorePort::finish_compensation(
      store,
      setup_success.operation_id,
      2L,
      true,
      "compensation_completed",
      commit_now_ms() + 3000L,
    ),
  )
  assert_true(compensated.state == COMPENSATED)
  assert_true(compensated.original_write_observed)
  match store.lookup_idempotency("tenant-a", "agent-1", "order.refund.create", "idem-comp-0003") {
    Some(record) => assert_true(record.state == Completed)
    None => assert_true(false)
  }
  assert_true(store.manual_queue_items().length() == 1)
  let setup_unknown = setup_approved(store, adapter, id_gen, "idem-comp-0004", 600L)
  adapter.set_commit_mode(SpyTimeoutBeforeWrite)
  let unknown_resp = execute_commit(
    store,
    adapter,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("unknown-no-comp"),
    commit_envelope(
      "req-unknown-no-comp",
      "idem-comp-0004",
      refund_params(600L),
      setup_unknown.dry_run_id,
      setup_unknown.base_version,
      setup_unknown.params_hash,
      Some(setup_unknown.approval_id),
    ),
    commit_now_ms(),
  )
  expect_response_error(unknown_resp, OPERATION_UNKNOWN)
  expect_result_error(
    StorePort::begin_compensation(store, setup_unknown.operation_id, commit_now_ms() + 2000L),
    PRECONDITION_FAILED,
  )
}

///|
test "compensation adapter failure, timeout and success go through HttpPort and manual queue" {
  let store = make_store()
  let adapter = make_adapter()
  let id_gen = SeqIdGen::new()
  adapter.set_commit_mode(SpyFailExplicit)
  let a = setup_approved(store, adapter, id_gen, "idem-comp-gw-0001", 700L)
  let _ = execute_commit(
    store,
    adapter,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("comp-gw-a-commit"),
    commit_envelope(
      "req-comp-gw-a",
      "idem-comp-gw-0001",
      refund_params(700L),
      a.dry_run_id,
      a.base_version,
      a.params_hash,
      Some(a.approval_id),
    ),
    commit_now_ms(),
  )
  adapter.set_compensation_mode(SpyCompensateFail)
  let failed = execute_compensation(
    store,
    adapter,
    a.operation_id,
    commit_now_ms() + 2000L,
    "req-comp-gw-fail",
    "trace-comp-gw-fail",
  )
  expect_response_error(failed, COMPENSATION_FAILED)
  match failed.error {
    Some(err) => {
      assert_true(err.operation_status == COMPENSATION_FAILED)
      assert_true(!err.retryable)
    }
    None => assert_true(false)
  }
  assert_true(adapter.compensation_calls == 1)
  assert_true(adapter.compensation_writes == 0)
  let a_op = ok_value(StorePort::get_operation(store, a.operation_id))
  assert_true(a_op.state == COMPENSATION_FAILED)
  assert_true(a_op.original_write_observed)
  let queue_after_fail = store.manual_queue_items()
  assert_true(queue_after_fail.length() == 1)
  assert_true(queue_after_fail[0].operation_id == a.operation_id)
  assert_true(queue_after_fail[0].reason == "compensation_rejected")
  match store.quota_for_operation(a.operation_id) {
    Some(quota) => assert_true(quota.state == QuotaReserved)
    None => assert_true(false)
  }
  adapter.set_commit_mode(SpyFailExplicit)
  let b = setup_approved(store, adapter, id_gen, "idem-comp-gw-0002", 800L)
  let _ = execute_commit(
    store,
    adapter,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("comp-gw-b-commit"),
    commit_envelope(
      "req-comp-gw-b",
      "idem-comp-gw-0002",
      refund_params(800L),
      b.dry_run_id,
      b.base_version,
      b.params_hash,
      Some(b.approval_id),
    ),
    commit_now_ms(),
  )
  adapter.set_compensation_mode(SpyCompensateOk)
  let succeeded = execute_compensation(
    store,
    adapter,
    b.operation_id,
    commit_now_ms() + 2000L,
    "req-comp-gw-ok",
    "trace-comp-gw-ok",
  )
  expect_response_ok(succeeded)
  assert_true(response_data_string(succeeded, "operationStatus") == "COMPENSATED")
  assert_true(adapter.compensation_calls == 2)
  assert_true(adapter.compensation_writes == 1)
  let b_op = ok_value(StorePort::get_operation(store, b.operation_id))
  assert_true(b_op.state == COMPENSATED)
  assert_true(b_op.original_write_observed)
  match store.quota_for_operation(b.operation_id) {
    Some(quota) => assert_true(quota.state == Released)
    None => assert_true(false)
  }
  assert_true(store.manual_queue_items().length() == 1)
  let c = setup_approved(store, adapter, id_gen, "idem-comp-gw-0003", 900L)
  let _ = execute_commit(
    store,
    adapter,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("comp-gw-c-commit"),
    commit_envelope(
      "req-comp-gw-c",
      "idem-comp-gw-0003",
      refund_params(900L),
      c.dry_run_id,
      c.base_version,
      c.params_hash,
      Some(c.approval_id),
    ),
    commit_now_ms(),
  )
  adapter.set_compensation_mode(SpyCompensateTimeout)
  let timed_out = execute_compensation(
    store,
    adapter,
    c.operation_id,
    commit_now_ms() + 2000L,
    "req-comp-gw-timeout",
    "trace-comp-gw-timeout",
  )
  expect_response_error(timed_out, COMPENSATION_FAILED)
  assert_true(adapter.compensation_calls == 3)
  assert_true(adapter.compensation_writes == 1)
  let queue_after_timeout = store.manual_queue_items()
  assert_true(queue_after_timeout.length() == 2)
  assert_true(queue_after_timeout[1].operation_id == c.operation_id)
  assert_true(queue_after_timeout[1].reason == "compensation_transport_uncertain")
  assert_true(ok_value(StorePort::verify_audit(store)) == ())
}
