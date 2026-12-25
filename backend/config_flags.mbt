///|
/// `MB_WRITE_CONTRACT` selects how ERP write commits are handled: `manual`
/// (also what an unset or blank value means, matching `deploy/.env.example`)
/// parks them for manual handling, `verified` routes them through the
/// contract-tested connector. Any other spelling fails closed instead of being
/// silently treated as `manual`: a typo must not downgrade a verified
/// deployment, publish `writes: false` without explanation, or skip the
/// Worker's separate write-key checks.
fn write_contract() -> String raise {
  match env("MB_WRITE_CONTRACT").trim() {
    "" | "manual" => "manual"
    "verified" => "verified"
    _ => raise Reject(503, "WRITE_CONTRACT_INVALID")
  }
}

///|
fn write_contract_verified() -> Bool raise {
  write_contract() == "verified"
}

///|
/// Parses the API request-logging switch `MB_HTTP_LOG`. Unset or `false`
/// disables the per-request method and route-path log line; any value other
/// than `true`/`false` fails closed instead of being silently treated as
/// disabled, so an operator who asked for request logging cannot end up
/// without it because of a spelling mistake.
fn http_log_enabled() -> Bool raise {
  match env("MB_HTTP_LOG").trim() {
    "" | "false" => false
    "true" => true
    _ => raise Reject(503, "HTTP_LOG_INVALID")
  }
}
