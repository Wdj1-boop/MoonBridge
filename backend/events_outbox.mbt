///|
/// Enterprise event sink for the transactional outbox.
///
/// The Worker forwards committed `bridge.outbox` rows to `MB_EVENTS_URL` with
/// the `MB_EVENTS_TOKEN` bearer credential. Both values are resolved and
/// validated once at Worker startup with the same predicates the delivery path
/// uses, so a malformed endpoint or credential fails closed instead of letting
/// every outbox row burn through its retry budget and dead-letter silently.
/// Leaving both unset keeps event dispatch disabled: events stay in the
/// database and only need retention monitoring.
priv struct EventsEndpoint {
  url : String
  token : String
}

///|
/// Event tokens are sent as an `Authorization: Bearer` header, so they must be
/// printable ASCII without whitespace and long enough to be a real secret.
fn events_token_valid(token : String) -> Bool {
  token.length() >= 24 &&
  token.length() <= 512 &&
  token.iter().all(c => c.to_int() > 32 && c.to_int() < 127)
}

///|
/// Resolve the outbox event sink configuration.  Disabled means both the URL
/// and the token source are absent; a token without an endpoint is a partial
/// configuration that would silently stop delivery, so it is rejected rather
/// than ignored.  Enabled requires an endpoint accepted by the outbound URL
/// policy (HTTPS and no loopback, link-local, metadata, userinfo, query or
/// fragment; test mode additionally allows an explicit loopback HTTP fixture)
/// plus a valid bearer token.
fn events_endpoint_config() -> EventsEndpoint raise {
  let url = env("MB_EVENTS_URL").trim().to_owned()
  if url.is_empty() {
    let stray = env("MB_EVENTS_TOKEN").trim().to_owned()
    let strayFile = env("MB_EVENTS_TOKEN_FILE").trim().to_owned()
    check(stray.is_empty() && strayFile.is_empty(), 503, "EVENTS_CONFIG_INVALID")
    return { url: "", token: "" }
  }
  let token = env_secret("MB_EVENTS_TOKEN", "EVENTS_CONFIG_INVALID")
    .trim()
    .to_owned()
  check(
    connector_url_valid(url) && events_token_valid(token),
    503,
    "EVENTS_CONFIG_INVALID",
  )
  { url: url, token: token }
}
