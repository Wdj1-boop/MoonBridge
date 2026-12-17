///| StorePort single-transaction, approval binding, idempotency and quota tests.

///|
fn audit_event_count(store : TestStore, operation_id : String, event_type : AuditEventType) -> Int {
  let mut count = 0
  for entry in AuditPort::entries_for_operation(store.audit, operation_id) {
    if entry.event_type == event_type {
      count = count + 1
    }
  }
  count
}

///|
test "commit transaction atomically writes fence, quota, idempotency, approval, audit and outbox" {
  let store = make_store()
  let adapter = make_adapter()
  let id_gen = SeqIdGen::new()
  let setup = setup_approved(store, adapter, id_gen, "idem-tx-0001", 19900L)
  let before = ok_value(StorePort::get_operation(store, setup.operation_id))
  assert_true(before.state == APPROVED)
  assert_true(before.version == 4L)
  assert_true(before.fence_token == 0L)
  assert_true(StorePort::validate_adapter_commit(store, setup.operation_id, 1L) is Err(_))
  let req = commit_request(setup, fresh_identity("tx-commit-1"), "idem-tx-0001", 19900L, commit_now_ms())
  let outcome = ok_value(StorePort::commit_transaction(store, req))
  let receipt = match outcome {
    Committed(value) => value
    Existing(_, _) => {
      assert_true(false)
      abort("unreachable")
    }
  }
  assert_true(receipt.operation_id == setup.operation_id)
  assert_true(receipt.fence_token == 1L)
  assert_true(receipt.version == 5L)
  assert_true(receipt.base_version == 7L)
  let after = ok_value(StorePort::get_operation(store, setup.operation_id))
  assert_true(after.state == COMMITTING)
  assert_true(after.version == 5L)
  assert_true(after.fence_token == 1L)
  assert_true(after.quota_reservation_id == Some("quota_" + setup.operation_id))
  match store.quota_for_operation(setup.operation_id) {
    Some(quota) => {
      assert_true(quota.state == QuotaReserved)
      assert_true(quota.rows == 1L)
      assert_true(quota.amount_minor == 19900L)
      assert_true(quota.window_day == quota_day(commit_now_ms()))
      assert_true(quota.window_minute == quota_minute(commit_now_ms()))
    }
    None => assert_true(false)
  }
  match store.lookup_idempotency("tenant-a", "agent-1", "order.refund.create", "idem-tx-0001") {
    Some(record) => {
      assert_true(record.operation_id == setup.operation_id)
      assert_true(record.state == Reserved)
      assert_true(record.created_at_ms == now_ms())
      assert_true(record.updated_at_ms == commit_now_ms())
    }
    None => assert_true(false)
  }
  match store.approvals.get(setup.approval_id) {
    Some(approval) => {
      assert_true(approval.used)
      assert_true(approval.consumed_at_ms == Some(commit_now_ms()))
    }
    None => assert_true(false)
  }
  assert_true(audit_event_count(store, setup.operation_id, CommitStarted) == 1)
  assert_true(audit_event_count(store, setup.operation_id, CommitObserved) == 0)
  let outbox = store.outbox_for_operation(setup.operation_id)
  assert_true(outbox.length() == 3)
  assert_true(outbox[0].sequence == 1L)
  assert_true(outbox[1].sequence == 2L)
  assert_true(outbox[2].sequence == 3L)
  assert_true(outbox[2].event_type == "operation.commit_started")
  assert_true(store.mark_outbox_published(outbox[2].event_id))
  assert_true(!store.mark_outbox_published("ev_missing"))
  assert_true(StorePort::validate_adapter_commit(store, setup.operation_id, 1L) is Ok(_))
  assert_true(StorePort::validate_adapter_commit(store, setup.operation_id, 0L) is Err(_))
  let result = "{\"refundId\":\"rf_op_1\",\"status\":\"REFUNDED\",\"amountMinor\":19900,\"currency\":\"CNY\"}"
  let applied = ok_value(
    StorePort::record_commit_result(
      store,
      {
        operation_id: setup.operation_id,
        fence_token: 1L,
        observation: Applied("rf_op_1", result),
        now_ms: commit_now_ms() + 1000L,
      },
    ),
  )
  assert_true(applied.state == SUCCEEDED)
  assert_true(applied.original_write_observed)
  assert_true(applied.upstream_record_id == Some("rf_op_1"))
  assert_true(applied.fence_token == 1L)
  assert_true(audit_event_count(store, setup.operation_id, CommitStarted) == 1)
  assert_true(audit_event_count(store, setup.operation_id, CommitObserved) == 1)
  match store.quota_for_operation(setup.operation_id) {
    Some(quota) => assert_true(quota.state == Settled)
    None => assert_true(false)
  }
  match store.lookup_idempotency("tenant-a", "agent-1", "order.refund.create", "idem-tx-0001") {
    Some(record) => assert_true(record.state == Completed)
    None => assert_true(false)
  }
  assert_true(ok_value(StorePort::verify_audit(store)) == ())
  let replay_req = commit_request(
    setup,
    fresh_identity("tx-replay-1"),
    "idem-tx-0001",
    19900L,
    commit_now_ms() + 2000L,
  )
  match ok_value(StorePort::commit_transaction(store, replay_req)) {
    Existing(op_id, state) => {
      assert_true(op_id == setup.operation_id)
      assert_true(state == SUCCEEDED)
    }
    Committed(_) => assert_true(false)
  }
  assert_true(audit_event_count(store, setup.operation_id, CommitStarted) == 1)
  assert_true(ok_value(StorePort::get_operation(store, setup.operation_id)).fence_token == 1L)
  assert_true(store.idempotency_count() == 1)
}

///|
test "failed commit transaction leaves fence, quota, approval, jti and audit untouched" {
  let store = make_store()
  let adapter = make_adapter()
  let id_gen = SeqIdGen::new()
  let setup = setup_approved(store, adapter, id_gen, "idem-atomic-0001", 1000L)
  let wrong_approval = {
    ..commit_request(
      setup,
      fresh_identity("atomic-wrong-approval"),
      "idem-atomic-0001",
      1000L,
      commit_now_ms(),
    ),
    approval_id: Some("ap_wrong"),
  }
  expect_result_error(StorePort::commit_transaction(store, wrong_approval), APPROVAL_MISMATCH)
  let mismatched_version = {
    ..commit_request(
      setup,
      fresh_identity("atomic-version"),
      "idem-atomic-0001",
      1000L,
      commit_now_ms(),
    ),
    expected_version: 8L,
  }
  expect_result_error(StorePort::commit_transaction(store, mismatched_version), PRECONDITION_FAILED)
  let expired = commit_request(
    setup,
    fresh_identity("atomic-expired"),
    "idem-atomic-0001",
    1000L,
    now_ms() + 300001L,
  )
  expect_result_error(StorePort::commit_transaction(store, expired), PRECONDITION_FAILED)
  let wrong_hash = {
    ..commit_request(
      setup,
      fresh_identity("atomic-hash"),
      "idem-atomic-0001",
      1000L,
      commit_now_ms(),
    ),
    params_hash: "p0-fnv1a64:different",
  }
  expect_result_error(StorePort::commit_transaction(store, wrong_hash), PRECONDITION_FAILED)
  let seed : QuotaReservation = {
    reservation_id: "seed-quota",
    tenant: "tenant-a",
    agent_id: "agent-1",
    capability: "order.refund.create",
    operation_id: "seed-op",
    window_day: quota_day(commit_now_ms()),
    window_minute: quota_minute(commit_now_ms()),
    rows: 1L,
    amount_minor: 20000000L,
    state: QuotaReserved,
    created_at_ms: commit_now_ms(),
    updated_at_ms: commit_now_ms(),
  }
  store.quotas[seed.reservation_id] = seed
  let quota_req = commit_request(
    setup,
    fresh_identity("atomic-quota"),
    "idem-atomic-0001",
    1000L,
    commit_now_ms(),
  )
  expect_result_error(StorePort::commit_transaction(store, quota_req), QUOTA_EXCEEDED)
  store.quotas.remove("seed-quota")
  StorePort::set_audit_available(store, false)
  let audit_req = commit_request(
    setup,
    fresh_identity("atomic-audit"),
    "idem-atomic-0001",
    1000L,
    commit_now_ms(),
  )
  expect_result_error(StorePort::commit_transaction(store, audit_req), AUDIT_UNAVAILABLE)
  StorePort::set_audit_available(store, true)
  let op = ok_value(StorePort::get_operation(store, setup.operation_id))
  assert_true(op.state == APPROVED)
  assert_true(op.version == 4L)
  assert_true(op.fence_token == 0L)
  assert_true(store.quota_for_operation(setup.operation_id) is None)
  assert_true(audit_event_count(store, setup.operation_id, CommitStarted) == 0)
  match store.approvals.get(setup.approval_id) {
    Some(approval) => assert_true(!approval.used)
    None => assert_true(false)
  }
  assert_true(!store.used_jtis.get_or_default("atomic-audit", false))
  assert_true(ok_value(StorePort::verify_audit(store)) == ())
}

///|
test "approval binding checks all fields, separation, expiry, R3 dual confirm and single use" {
  let store = make_store()
  let adapter = make_adapter()
  let id_gen = SeqIdGen::new()
  let dryrun = execute_dryrun(
    store,
    adapter,
    id_gen,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("approval-dry"),
    dryrun_envelope("req-approval-dry", "idem-approval-0001", refund_params(500L)),
    now_ms(),
  )
  expect_response_ok(dryrun)
  let op_id = response_data_string(dryrun, "operationId")
  let op = ok_value(StorePort::get_operation(store, op_id))
  assert_true(op.state == APPROVAL_PENDING)
  let valid = make_approval_binding(
    op,
    "ap-valid",
    ["approver-1"],
    false,
    now_ms() + 600000L,
  )
  assert_true(validate_approval_binding(op, valid, now_ms()) is Ok(_))
  assert_true(validate_approval_binding(op, { ..valid, params_hash: "other" }, now_ms()) is Err(_))
  assert_true(validate_approval_binding(op, { ..valid, diff_hash: "other" }, now_ms()) is Err(_))
  assert_true(validate_approval_binding(op, { ..valid, risk: R1 }, now_ms()) is Err(_))
  assert_true(validate_approval_binding(op, { ..valid, expires_at_ms: now_ms() }, now_ms()) is Err(_))
  assert_true(validate_approval_binding(op, { ..valid, approvers: ["user-1"] }, now_ms()) is Err(_))
  assert_true(
    validate_approval_binding(
      op,
      { ..valid, approvers: ["approver-1", "approver-1"] },
      now_ms(),
    ) is Err(_),
  )
  assert_true(
    validate_approval_binding(
      op,
      { ..valid, adapter_version: "different-adapter" },
      now_ms(),
    ) is Err(_),
  )
  let r3_op = { ..op, risk: R3 }
  let r3_single = make_approval_binding(
    r3_op,
    "ap-r3-single",
    ["approver-1"],
    true,
    now_ms() + 600000L,
  )
  assert_true(validate_approval_binding(r3_op, r3_single, now_ms()) is Err(_))
  let r3_no_confirm = make_approval_binding(
    r3_op,
    "ap-r3-no-confirm",
    ["approver-1", "approver-2"],
    false,
    now_ms() + 600000L,
  )
  assert_true(validate_approval_binding(r3_op, r3_no_confirm, now_ms()) is Err(_))
  let r3_valid = make_approval_binding(
    r3_op,
    "ap-r3-valid",
    ["approver-1", "approver-2"],
    true,
    now_ms() + 600000L,
  )
  assert_true(validate_approval_binding(r3_op, r3_valid, now_ms()) is Ok(_))
  let tampered = { ..valid, diff_hash: "tampered" }
  expect_result_error(
    StorePort::store_approval(store, ApprovalRecord::new(tampered), now_ms() + 1000L),
    APPROVAL_MISMATCH,
  )
  assert_true(store.approval_count() == 0)
  assert_true(ok_value(StorePort::get_operation(store, op_id)).state == APPROVAL_PENDING)
  let approved = ok_value(
    StorePort::store_approval(store, ApprovalRecord::new(valid), now_ms() + 1000L),
  )
  assert_true(approved.state == APPROVED)
  assert_true(approved.version == 4L)
  assert_true(approved.approval_id == Some("ap-valid"))
  assert_true(store.approval_count() == 1)
  let second = make_approval_binding(
    op,
    "ap-valid-2",
    ["approver-2"],
    false,
    now_ms() + 600000L,
  )
  expect_result_error(
    StorePort::store_approval(store, ApprovalRecord::new(second), now_ms() + 1500L),
    APPROVAL_MISMATCH,
  )
  let setup_placeholder : ApprovalSetup = {
    operation_id: op_id,
    dry_run_id: op.dry_run_id,
    params_hash: op.params_hash,
    base_version: op.base_version,
    approval_id: "ap-valid",
  }
  let no_approval = {
    ..commit_request(
      setup_placeholder,
      fresh_identity("approval-missing-commit"),
      "idem-approval-0001",
      500L,
      commit_now_ms(),
    ),
    approval_id: None,
  }
  expect_result_error(StorePort::commit_transaction(store, no_approval), APPROVAL_REQUIRED)
  let failed = commit_request(
    setup_placeholder,
    fresh_identity("approval-commit"),
    "idem-approval-0001",
    500L,
    commit_now_ms(),
  )
  assert_true(StorePort::commit_transaction(store, failed) is Ok(Committed(_)))
  match store.approvals.get("ap-valid") {
    Some(record) => assert_true(record.used)
    None => assert_true(false)
  }
}

///|
test "idempotency key conflict and same-key replay preserve the original binding" {
  let store = make_store()
  let adapter = make_adapter()
  let id_gen = SeqIdGen::new()
  let first = execute_dryrun(
    store,
    adapter,
    id_gen,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("idem-first"),
    dryrun_envelope("req-idem-1", "idem-key-0001", refund_params(100L)),
    now_ms(),
  )
  expect_response_ok(first)
  let op_id = response_data_string(first, "operationId")
  let replay = execute_dryrun(
    store,
    adapter,
    id_gen,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("idem-replay"),
    dryrun_envelope("req-idem-2", "idem-key-0001", refund_params(100L)),
    now_ms(),
  )
  expect_response_ok(replay)
  assert_true(replay.idempotent_replay)
  assert_true(response_data_string(replay, "operationId") == op_id)
  assert_true(adapter.dryrun_calls == 1)
  let conflict = execute_dryrun(
    store,
    adapter,
    id_gen,
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    fresh_identity("idem-conflict"),
    dryrun_envelope("req-idem-3", "idem-key-0001", refund_params(200L)),
    now_ms(),
  )
  expect_response_error(conflict, IDEMPOTENCY_CONFLICT)
  assert_true(adapter.dryrun_calls == 1)
  assert_true(store.idempotency_count() == 1)
  match store.lookup_idempotency("tenant-a", "agent-1", "order.refund.create", "idem-key-0001") {
    Some(record) => assert_true(record.operation_id == op_id)
    None => assert_true(false)
  }
  store.upsert_live_session({
    tenant: "tenant-a",
    session_id: "sess-2",
    user_id: "user-1",
    agent_id: "agent-1",
    task_id: "task-2",
    active: true,
  })
  store.upsert_live_task({
    tenant: "tenant-a",
    task_id: "task-2",
    user_id: "user-1",
    agent_id: "agent-1",
    active: true,
  })
  let other_delegation = {
    ..fresh_identity("idem-delegation"),
    session_id: "sess-2",
    task_id: "task-2",
  }
  expect_response_error(
    execute_dryrun(
      store,
      adapter,
      id_gen,
      AsciiNfcNormalizer::new(),
      Fnv1a64Hasher::new(),
      other_delegation,
      dryrun_envelope("req-idem-4", "idem-key-0001", refund_params(100L)),
      now_ms(),
    ),
    IDEMPOTENCY_CONFLICT,
  )
  assert_true(adapter.dryrun_calls == 1)
}

///|
test "quota rpm limit is enforced atomically and leaves no partial reservation" {
  let store = make_store()
  let adapter = make_adapter()
  let id_gen = SeqIdGen::new()
  let setup = setup_approved(store, adapter, id_gen, "idem-rpm-0001", 100L)
  for i in 0..<20 {
    let reservation : QuotaReservation = {
      reservation_id: "seed-rpm-" + i.to_string(),
      tenant: "tenant-a",
      agent_id: "agent-1",
      capability: "order.refund.create",
      operation_id: "seed-rpm-op-" + i.to_string(),
      window_day: quota_day(commit_now_ms()),
      window_minute: quota_minute(commit_now_ms()),
      rows: 1L,
      amount_minor: 1L,
      state: QuotaReserved,
      created_at_ms: commit_now_ms(),
      updated_at_ms: commit_now_ms(),
    }
    store.quotas[reservation.reservation_id] = reservation
  }
  let req = commit_request(
    setup,
    fresh_identity("rpm-commit"),
    "idem-rpm-0001",
    100L,
    commit_now_ms(),
  )
  expect_result_error(StorePort::commit_transaction(store, req), QUOTA_EXCEEDED)
  let op = ok_value(StorePort::get_operation(store, setup.operation_id))
  assert_true(op.state == APPROVED)
  assert_true(op.fence_token == 0L)
  assert_true(store.quota_for_operation(setup.operation_id) is None)
  assert_true(audit_event_count(store, setup.operation_id, CommitStarted) == 0)
  match store.approvals.get(setup.approval_id) {
    Some(approval) => assert_true(!approval.used)
    None => assert_true(false)
  }
}


///|
test "settled reservations continue consuming daily quota capacity" {
  let store = make_store()
  let adapter = make_adapter()
  let id_gen = SeqIdGen::new()
  let setup = setup_approved(store, adapter, id_gen, "idem-settled-quota-0001", 100L)
  let settled : QuotaReservation = {
    reservation_id: "seed-settled",
    tenant: "tenant-a",
    agent_id: "agent-1",
    capability: "order.refund.create",
    operation_id: "seed-settled-op",
    window_day: quota_day(commit_now_ms()),
    window_minute: quota_minute(commit_now_ms()) - 5L,
    rows: 1L,
    amount_minor: 20000000L,
    state: Settled,
    created_at_ms: now_ms(),
    updated_at_ms: now_ms(),
  }
  store.quotas[settled.reservation_id] = settled
  let req = commit_request(
    setup,
    fresh_identity("settled-quota-commit"),
    "idem-settled-quota-0001",
    100L,
    commit_now_ms(),
  )
  expect_result_error(StorePort::commit_transaction(store, req), QUOTA_EXCEEDED)
  let op = ok_value(StorePort::get_operation(store, setup.operation_id))
  assert_true(op.state == APPROVED)
  assert_true(op.fence_token == 0L)
  assert_true(store.quota_for_operation(setup.operation_id) is None)
  assert_true(audit_event_count(store, setup.operation_id, CommitStarted) == 0)
}
