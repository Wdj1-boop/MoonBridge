///|
async test "oauth introspection transport rejects metadata and loopback dns answers" {
  // https loopback and metadata addresses are denied in every MB_MODE, so this
  // test does not touch shared environment variables.
  let metadata = try {
    ignore(outbound_proxy(OutboundService, "https://169.254.169.254/introspect"))
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
  assert_eq(metadata, "OUTBOUND_HOST_BLOCKED")
  let loopback = try {
    ignore(outbound_proxy(OutboundService, "https://127.0.0.1/introspect"))
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
  assert_eq(loopback, "OUTBOUND_HOST_BLOCKED")
  let namedLoopback = try {
    ignore(outbound_proxy(OutboundService, "https://localhost/introspect"))
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
  assert_eq(namedLoopback, "OUTBOUND_HOST_BLOCKED")
}
