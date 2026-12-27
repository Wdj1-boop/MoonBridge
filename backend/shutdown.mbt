///|
/// Graceful API shutdown contract.
///
/// The API installs a SIGTERM/SIGINT flag handler through the native stub and
/// polls it instead of letting the runtime cancel the server abruptly:
///   - readiness (`/ready`) answers 503 `draining` while shutting down so load
///     balancers stop routing new traffic;
///   - existing requests finish during the drain window and grace period;
///   - after the drain window new requests receive 503 `SHUTTING_DOWN` and the
///     listener closes once in-flight work reaches zero (or the grace deadline).
/// Invalid configuration fails startup closed with `SHUTDOWN_CONFIG_INVALID`.

///|
priv struct ShutdownConfig {
  drain_ms : Int32
  grace_ms : Int32
}

///|
extern "C" fn mb_shutdown_handler_install() -> Unit = "mb_shutdown_handler_install"

///|
extern "C" fn mb_shutdown_requested() -> Int32 = "mb_shutdown_requested"

///|
let shutdown_draining : Array[Bool] = [false]

///|
fn shutdown_requested() -> Bool {
  mb_shutdown_requested() != 0
}

///|
fn shutdown_install_signal_handler() -> Unit {
  mb_shutdown_handler_install()
}

///|
fn shutdown_begin_draining() -> Unit {
  shutdown_draining[0] = true
}

///|
fn shutdown_is_draining() -> Bool {
  shutdown_draining[0]
}

///|
fn shutdown_env_int(key : String, fallback : Int32) -> Int32 raise {
  match @env.get_env_var(key) {
    None => fallback
    Some(raw) => {
      let parsed : Int32 = @string.from_str(raw.trim()) catch {
        _ => raise Reject(503, "SHUTDOWN_CONFIG_INVALID")
      }
      parsed
    }
  }
}

///|
fn shutdown_config() -> ShutdownConfig raise {
  // Test-mode processes exit immediately by default so test harnesses that
  // terminate the API are not delayed; production keeps a readiness drain window.
  let defaultDrain = if env("MB_MODE") == "test" { 0 } else { 5 }
  let drainSeconds = shutdown_env_int("MB_SHUTDOWN_DRAIN_SECONDS", defaultDrain)
  let graceSeconds = shutdown_env_int("MB_SHUTDOWN_GRACE_SECONDS", 30)
  check(
    drainSeconds >= 0 &&
    drainSeconds <= 30 &&
    graceSeconds >= 1 &&
    graceSeconds <= 120,
    503,
    "SHUTDOWN_CONFIG_INVALID",
  )
  { drain_ms: drainSeconds * 1000, grace_ms: graceSeconds * 1000, }
}

///|
fn shutdown_draining_response() -> (Int32, Json) {
  (503, ({ "status": "draining", "version": build_version() } : Json))
}

///|
fn shutdown_rejection_body() -> Json {
  { "code": "SHUTTING_DOWN" }
}
