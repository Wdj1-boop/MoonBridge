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
