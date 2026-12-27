///|
test "transaction guard rejects nesting and recovers after release" {
  transaction_leave()
  transaction_enter()
  let nested = try {
    transaction_enter()
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
  assert_eq(nested, "TRANSACTION_NESTED")
  // Leave releases the guard so the next top-level transaction can start.
  transaction_leave()
  transaction_enter()
  transaction_leave()
}

///|
fn db_error_reject_text(out : String) -> String {
  match db_error_reject(out) {
    Some((status, code)) => "\{status}:\{code}"
    None => "none"
  }
}

///|
test "db error mapping treats foreign key conflicts as 409 conflict" {
  assert_eq(db_error_reject_text("!conflict"), "409:CONFLICT")
  assert_eq(db_error_reject_text("!state:23503"), "409:CONFLICT")
  assert_eq(db_error_reject_text("!transaction:nested"), "503:TRANSACTION_NESTED")
  assert_eq(
    db_error_reject_text("!transaction:inactive"),
    "503:TRANSACTION_INACTIVE",
  )
  assert_eq(db_error_reject_text("!state:22P02"), "422:INVALID_DATA")
  assert_eq(db_error_reject_text("!state:42P01"), "422:INVALID_SQL")
  assert_eq(db_error_reject_text("!connection"), "503:STORE_UNAVAILABLE")
  assert_eq(db_error_reject_text("!db"), "503:STORE_UNAVAILABLE")
  assert_eq(db_error_reject_text("{\"ok\":true}"), "none")
}
