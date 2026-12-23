///|
test "p0 demo completes all eight stages with one business write" {
  let result = execute_demo(false)
  assert_true(result.operation_id.length() > 0)
  assert_true(result.query_redacted)
  assert_true(result.approval_required)
  assert_true(result.unknown_retry_blocked)
  assert_true(result.reconciled_status == "SUCCEEDED")
  assert_true(result.idempotent_replay)
  assert_true(result.business_writes == 1)
  assert_true(result.commit_calls == 1)
  assert_true(result.audit_verified)
}

///|
test "p0 demo is deterministic across repeated runs" {
  let first = execute_demo(false)
  let second = execute_demo(false)
  assert_true(first.operation_id == second.operation_id)
  assert_true(first.business_writes == second.business_writes)
  assert_true(first.commit_calls == second.commit_calls)
  assert_true(first.reconciled_status == second.reconciled_status)
  assert_true(first.query_redacted == second.query_redacted)
  assert_true(first.approval_required == second.approval_required)
  assert_true(first.unknown_retry_blocked == second.unknown_retry_blocked)
  assert_true(first.idempotent_replay == second.idempotent_replay)
  assert_true(first.audit_verified == second.audit_verified)
}
