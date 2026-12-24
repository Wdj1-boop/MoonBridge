///|
test "traceparent validates W3C version 00 fields and rejects malformed input" {
  let valid = "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"
  assert_true(traceparent_valid(valid))
  assert_true(traceparent_valid("00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-00"))
  let invalid = [
    "",
    "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-0",
    "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-010",
    "01-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
    "ff-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
    "00-00000000000000000000000000000000-00f067aa0ba902b7-01",
    "00-4bf92f3577b34da6a3ce929d0e0e4736-0000000000000000-01",
    "00-4BF92F3577B34DA6A3CE929D0E0E4736-00f067aa0ba902b7-01",
    "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-zz",
    "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01-extra",
  ]
  for value in invalid {
    assert_false(traceparent_valid(value), msg="invalid traceparent accepted")
  }
}

///|
test "traceparent_next keeps the incoming trace id and issues a new span id" {
  let incoming = "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"
  let random = @utf8.encode("0123456789abcdef01234567")
  let next = traceparent_next(incoming, Some(random), 1000UL)
  assert_true(traceparent_valid(next), msg="generated child traceparent must be valid")
  let parts = next.split("-").collect()
  assert_eq(parts[0], "00")
  assert_eq(parts[1], "4bf92f3577b34da6a3ce929d0e0e4736")
  assert_eq(parts[2], "3031323334353637")
  assert_eq(parts[3], "01")
  assert_true(parts[2] != "00f067aa0ba902b7")

  let unsampled = traceparent_next(
    "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-00",
    Some(random),
    1000UL,
  )
  assert_eq(unsampled.split("-").collect()[3], "00")
}

///|
test "traceparent_next generates a fresh root context for invalid input and non-zero ids" {
  let random = Bytes::from_array(Array::make(24, 0L.to_byte()))
  let generated = traceparent_next("not-a-traceparent", Some(random), 1000UL)
  assert_true(traceparent_valid(generated), msg="generated root traceparent must be valid")
  let parts = generated.split("-").collect()
  assert_eq(parts[0], "00")
  assert_eq(parts[1], "00000000000000000000000000000001")
  assert_eq(parts[2], "0000000000000001")
  assert_eq(parts[3], "01")

  let fallback = traceparent_next("", None, 0x123456789abcdef0UL)
  assert_true(traceparent_valid(fallback), msg="fallback traceparent must be valid")
  let other = traceparent_next("", None, 0x123456789abcdef1UL)
  assert_true(other != fallback)
}

///|
test "traceparent_next uses environment randomness while keeping valid ids" {
  let generated = traceparent_next("", @env.rand(24), @env.now())
  assert_true(traceparent_valid(generated), msg="random root traceparent must be valid")
  let incoming = "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"
  let child = traceparent_next(incoming, @env.rand(24), @env.now())
  assert_true(traceparent_valid(child), msg="random child traceparent must be valid")
  assert_eq(child.split("-").collect()[1], "4bf92f3577b34da6a3ce929d0e0e4736")
}
