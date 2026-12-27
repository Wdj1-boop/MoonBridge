///|
fn shutdown_test_save_env(keys : Array[String]) -> Array[(String, String?)] {
  keys.map(key => (key, @env.get_env_var(key)))
}

///|
fn shutdown_test_restore_env(saved : Array[(String, String?)]) -> Unit {
  for entry in saved {
    match entry.1 {
      Some(value) => @env.set_env_var(entry.0, value)
      None => @env.unset_env_var(entry.0)
    }
  }
}

///|
fn shutdown_test_error(f : () -> Unit raise) -> String {
  try {
    f()
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
}

///|
test "shutdown config defaults and validates bounds" {
  let keys = [
    "MB_MODE", "MB_SHUTDOWN_DRAIN_SECONDS", "MB_SHUTDOWN_GRACE_SECONDS",
  ]
  let saved = shutdown_test_save_env(keys)
  defer shutdown_test_restore_env(saved)
  for key in keys {
    @env.unset_env_var(key)
  }
  @env.set_env_var("MB_MODE", "production")
  let production = shutdown_config()
  assert_eq(production.drain_ms, 5000)
  assert_eq(production.grace_ms, 30000)
  @env.set_env_var("MB_MODE", "test")
  let testMode = shutdown_config()
  assert_eq(testMode.drain_ms, 0)
  assert_eq(testMode.grace_ms, 30000)
  @env.set_env_var("MB_SHUTDOWN_DRAIN_SECONDS", "30")
  @env.set_env_var("MB_SHUTDOWN_GRACE_SECONDS", "120")
  let maximum = shutdown_config()
  assert_eq(maximum.drain_ms, 30000)
  assert_eq(maximum.grace_ms, 120000)
  @env.set_env_var("MB_SHUTDOWN_DRAIN_SECONDS", "0")
  @env.set_env_var("MB_SHUTDOWN_GRACE_SECONDS", "1")
  let minimum = shutdown_config()
  assert_eq(minimum.drain_ms, 0)
  assert_eq(minimum.grace_ms, 1000)
  for
    (drain, grace) in [
      ("-1", "30"),
      ("31", "30"),
      ("abc", "30"),
      ("5", "0"),
      ("5", "121"),
      ("5", "abc"),
    ] {
    @env.set_env_var("MB_SHUTDOWN_DRAIN_SECONDS", drain)
    @env.set_env_var("MB_SHUTDOWN_GRACE_SECONDS", grace)
    assert_eq(
      shutdown_test_error(() => ignore(shutdown_config())),
      "SHUTDOWN_CONFIG_INVALID",
    )
  }
}

///|
test "shutdown readiness and rejection contract" {
  let draining = shutdown_draining_response()
  assert_eq(draining.0, 503)
  assert_eq(s(draining.1, "status"), "draining")
  assert_eq(s(draining.1, "version"), build_version())
  assert_eq(s(shutdown_rejection_body(), "code"), "SHUTTING_DOWN")
  assert_false(shutdown_requested())
  assert_false(shutdown_is_draining())
}
///|
async test "shutdown rejection response returns 503 shutting down" {
  let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
  @async.with_task_group(group => {
    group.add_defer(() => server.close())
    group.spawn_bg(no_wait=true, () => {
      server.run_forever(async fn(_req, conn) { reject_shutting_down(conn) })
    })
    let port = server.local_addr().port
    let (res, body) = @http.get("http://127.0.0.1:\{port}/ready")
    assert_eq(res.code, 503)
    assert_true(body.text().contains("\"code\":\"SHUTTING_DOWN\""))
  })
}
