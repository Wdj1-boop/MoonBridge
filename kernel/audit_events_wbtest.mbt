///| Audit hash-chain, signed checkpoint, fail-close and outbox consumer tests.

///|
test "audit hash chain, periodic signed checkpoints and tamper detection" {
  let signer = FakeSigner::new(Fnv1a64Hasher::new())
  let ledger = AuditLedger::new(
    Fnv1a64Hasher::new(),
    signer,
    checkpoint_every=3,
  )
  for i in 1..=6 {
    let payload = payload_from_pairs([("step", i.to_string())])
    let entry = ok_value(
      AuditPort::append(
        ledger,
        "op-audit-1",
        Requested,
        now_ms() + i.to_int64(),
        "tester",
        payload,
      ),
    )
    assert_true(entry.seq == i.to_int64())
    assert_true(entry.event_id == "au_" + i.to_string() + "_op-audit-1")
  }
  assert_true(ok_value(AuditPort::verify_chain(ledger)) == ())
  let checkpoints = AuditPort::checkpoints(ledger)
  assert_true(checkpoints.length() == 2)
  assert_true(checkpoints[0].seq == 3L)
  assert_true(checkpoints[1].seq == 6L)
  assert_true(
    Signer::verify(signer, @utf8.encode(checkpoints[0].entry_hash), checkpoints[0].signature),
  )
  assert_true(AuditPort::entries_for_operation(ledger, "op-audit-1").length() == 6)
  assert_true(AuditPort::last_event_id(ledger, "op-audit-1") == Some("au_6_op-audit-1"))
  let original = ledger.entries[2]
  ledger.entries[2] = { ..original, payload_json: "{\"tampered\":\"yes\"}" }
  expect_result_error(AuditPort::verify_chain(ledger), AUDIT_UNAVAILABLE)
  ledger.entries[2] = original
  assert_true(ok_value(AuditPort::verify_chain(ledger)) == ())
  let checkpoint_ledger = AuditLedger::new(
    Fnv1a64Hasher::new(),
    FakeSigner::new(Fnv1a64Hasher::new()),
    checkpoint_every=1,
  )
  let _ = ok_value(
    AuditPort::append(
      checkpoint_ledger,
      "op-audit-2",
      Approved,
      now_ms(),
      "tester",
      "{}",
    ),
  )
  let cp = AuditPort::checkpoints(checkpoint_ledger)
  assert_true(cp.length() == 1)
  checkpoint_ledger.checkpoint_list[0] = {
    seq: cp[0].seq,
    entry_hash: cp[0].entry_hash,
    signature: "forged-signature",
  }
  expect_result_error(AuditPort::verify_chain(checkpoint_ledger), AUDIT_UNAVAILABLE)
}

///|
test "audit unavailable fails append closed without mutating chain" {
  let ledger = AuditLedger::new(
    Fnv1a64Hasher::new(),
    FakeSigner::new(Fnv1a64Hasher::new()),
    checkpoint_every=4,
  )
  AuditPort::set_available(ledger, false)
  expect_result_error(
    AuditPort::append(
      ledger,
      "op-audit-3",
      CommitStarted,
      now_ms(),
      "tester",
      "{}",
    ),
    AUDIT_UNAVAILABLE,
  )
  AuditPort::set_available(ledger, true)
  assert_true(ledger.entries.length() == 0)
  assert_true(ok_value(AuditPort::verify_chain(ledger)) == ())
}

///|
test "event inbox handles duplicate and out-of-order outbox delivery" {
  let inbox = EventInbox::new()
  let e2 = {
    event_id: "ev_2",
    operation_id: "op-1",
    sequence: 2L,
    event_type: "operation.commit_started",
    payload_json: "{}",
    created_at_ms: now_ms(),
    published: false,
  }
  let e1 = {
    event_id: "ev_1",
    operation_id: "op-1",
    sequence: 1L,
    event_type: "operation.prepared",
    payload_json: "{}",
    created_at_ms: now_ms(),
    published: false,
  }
  let conflict = {
    event_id: "ev_2_conflict",
    operation_id: "op-1",
    sequence: 2L,
    event_type: "operation.fake",
    payload_json: "{}",
    created_at_ms: now_ms(),
    published: false,
  }
  assert_true(ok_value(inbox.consume(e2)).length() == 0)
  assert_true(ok_value(inbox.consume(e2)).length() == 0)
  expect_result_error(inbox.consume(conflict), PRECONDITION_FAILED)
  let drained = ok_value(inbox.consume(e1))
  assert_true(drained.length() == 2)
  assert_true(drained[0] == "operation.prepared")
  assert_true(drained[1] == "operation.commit_started")
  assert_true(ok_value(inbox.consume(e1)).length() == 0)
  assert_true(inbox.next_expected_sequence() == 3L)
  let applied = inbox.applied_event_types()
  assert_true(applied.length() == 2)
  assert_true(applied[0] == "operation.prepared")
  assert_true(applied[1] == "operation.commit_started")
}
