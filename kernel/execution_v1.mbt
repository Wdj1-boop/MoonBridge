///|
/// V1 transitions are isolated from the frozen P0 wire protocol.
/// A lost write acknowledgement never returns to QUEUED.
pub fn permits_execution_v1(kind : String, from : String, to : String) -> Bool {
  match (kind, from, to) {
    ("runs" | "jobs", "QUEUED", "RUNNING" | "CANCELLED" | "INVALIDATED") => true
    (
      "runs"
      | "jobs",
      "RUNNING",
      "RUNNING"
      | "CANCELLED"
      | "FAILED"
      | "COMPLETED"
      | "INVALIDATED",
    ) => true
    ("runs", "RUNNING", "PARTIAL") => true
    ("operations", "PREVIEWED", "PENDING_APPROVAL") => true
    (
      "operations",
      "PENDING_APPROVAL",
      "PENDING_APPROVAL"
      | "APPROVED"
      | "REJECTED",
    ) => true
    ("operations", "APPROVED", "QUEUED") => true
    (
      "operations",
      "PREVIEWED"
      | "PENDING_APPROVAL"
      | "APPROVED"
      | "QUEUED",
      "EXPIRED"
      | "CANCELLED"
      | "INVALIDATED",
    ) => true
    ("operations", "QUEUED", "COMMITTING") => true
    (
      "operations",
      "COMMITTING"
      | "UNKNOWN"
      | "MANUAL_REQUIRED",
      "UNKNOWN"
      | "SUCCEEDED"
      | "NOT_EXECUTED"
      | "MANUAL_REQUIRED",
    ) => true
    (
      "tickets",
      "MANUAL_REQUIRED",
      "MANUAL_REQUIRED"
      | "MANUALLY_COMPLETED"
      | "NOT_EXECUTED",
    ) => true
    _ => false
  }
}

///|
test "uncertain, applied and manually reviewed commands can never be dispatched again" {
  for state in ["UNKNOWN", "MANUAL_REQUIRED", "SUCCEEDED", "NOT_EXECUTED"] {
    for
      forbidden in ["CANCELLED", "QUEUED", "COMMITTING", "APPROVED", "EXPIRED"] {
      assert_false(permits_execution_v1("operations", state, forbidden))
    }
  }
  assert_false(permits_execution_v1("tickets", "MANUAL_REQUIRED", "SUCCEEDED"))
  assert_false(
    permits_execution_v1("operations", "PENDING_APPROVAL", "COMMITTING"),
  )
  assert_true(permits_execution_v1("operations", "COMMITTING", "UNKNOWN"))
}
