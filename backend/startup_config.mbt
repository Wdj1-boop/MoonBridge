///|
/// Validates the browser-facing origin used for Origin/CSRF checks, OIDC
/// redirects and MCP resource metadata. Production requires an exact HTTPS
/// origin without path, query, fragment, trailing slash, credentials or
/// loopback/link-local/metadata hosts. Test mode additionally allows an
/// explicit-port loopback HTTP origin for local fixtures.
fn startup_origin_valid(origin : String) -> Bool {
  if origin.length() < 8 || origin.length() > 512 || !control_free(origin) {
    return false
  }
  match parse_url_target(origin) {
    Some(target) => {
      let schemeLength = if target.scheme == "https" { 8 } else { 7 }
      let authority = origin[schemeLength:].to_owned()
      if authority.contains("/") ||
        authority.contains("?") ||
        authority.contains("#") {
        return false
      }
      if target.scheme == "https" {
        !url_denies_loopback(target.host)
      } else {
        env("MB_MODE") == "test" &&
        target.port != 0 &&
        (target.host == "127.0.0.1" ||
        target.host == "localhost" ||
        target.host == "::1")
      }
    }
    None => false
  }
}

///|
/// An unset MB_ORIGIN is allowed in test mode (production already requires an
/// HTTPS origin in its proxy/startup gate), but any configured value must be a
/// valid exact origin so Origin comparisons, OIDC redirects and metadata URLs
/// cannot silently drift.
fn startup_origin_validate() -> Unit raise {
  let origin = env("MB_ORIGIN")
  if origin.is_empty() {
    return
  }
  check(startup_origin_valid(origin), 503, "ORIGIN_CONFIGURATION_INVALID")
}

///|
/// MB_ISSUER and its MB_OIDC_ISSUER override are optional while MCP and native
/// OIDC login are disabled, but any configured authorization server identifier
/// must be a safe HTTPS URL (no credentials, query, fragment, loopback,
/// link-local or metadata hosts), matching the contract enforced when
/// introspection or native OIDC is enabled. Validating the override at startup
/// prevents a configuration that bypasses the shared address policy from only
/// surfacing when the first login or MCP request arrives.
fn startup_issuer_validate() -> Unit raise {
  let issuer = env("MB_ISSUER")
  check(
    issuer.is_empty() || oidc_issuer_valid(issuer),
    503,
    "ISSUER_CONFIGURATION_INVALID",
  )
  let oidcIssuer = env("MB_OIDC_ISSUER").trim().to_owned()
  check(
    oidcIssuer.is_empty() || oidc_issuer_valid(oidcIssuer),
    503,
    "ISSUER_CONFIGURATION_INVALID",
  )
}

///|
fn local_demo_token_valid(token : String) -> Bool {
  token.length() >= 32 &&
  token.length() <= 512 &&
  token.iter().all(c => {
    let code = c.to_int()
    code > 32 && code < 127
  })
}

///|
fn local_demo_password_valid(password : String) -> Bool {
  password.length() >= 8 &&
  password.length() <= 128 &&
  password.iter().all(c => {
    let code = c.to_int()
    code >= 32 && code < 127
  })
}

///|
/// Local demo login is loopback-only and test-mode-only. Its flag must use an
/// explicit value, its PostgreSQL target must remain the isolated local
/// database and every identity token/password must be present and usable so a
/// misconfigured launcher fails at startup instead of serving rejected logins.
fn local_demo_config_validate() -> Unit raise {
  let mode = env("MB_MODE")
  let demoFlag = env("MB_LOCAL_DEMO")
  check(
    demoFlag == "" || demoFlag == "0" || demoFlag == "1",
    503,
    "LOCAL_DEMO_CONFIGURATION",
  )
  if demoFlag != "1" {
    return
  }
  check(mode == "test" && local_demo(), 503, "LOCAL_DEMO_CONFIGURATION")
  let admin = env("MB_LOCAL_ADMIN")
  let sales = env("MB_LOCAL_SALES")
  let finance = env("MB_LOCAL_FINANCE")
  check(
    local_demo_token_valid(admin) &&
    local_demo_token_valid(sales) &&
    local_demo_token_valid(finance) &&
    admin != sales &&
    admin != finance &&
    sales != finance &&
    local_demo_password_valid(env("MB_LOCAL_PASSWORD")) &&
    !env("MB_ORIGIN").is_empty(),
    503,
    "LOCAL_DEMO_CONFIGURATION",
  )
}

///|
/// Normalizes `MB_BUILD_VERSION` for health/readiness responses, Worker
/// heartbeats and OTLP scope metadata. Unset or blank values keep the
/// documented `1.0.0` default instead of publishing an empty version.
fn build_version() -> String {
  match env("MB_BUILD_VERSION").trim() {
    "" => "1.0.0"
    value => value.to_owned()
  }
}

///|
/// Bounded visible ASCII token used for runtime metadata values.
fn runtime_metadata_token_valid(value : String, max_length : Int32) -> Bool {
  value.length() >= 1 &&
  value.length() <= max_length &&
  value.iter().all(c => {
    let code = c.to_int()
    code > 32 && code < 127
  })
}

///|
/// Build version and Worker instance id appear in health/readiness responses,
/// Worker heartbeats, metrics snapshots and OTLP attributes. Blank values fall
/// back to their documented defaults; configured values must be bounded
/// visible ASCII without whitespace so malformed deployment metadata fails at
/// startup instead of corrupting responses or collapsing worker heartbeat keys.
fn runtime_metadata_validate() -> Unit raise {
  let version = env("MB_BUILD_VERSION").trim().to_owned()
  if !version.is_empty() {
    check(
      runtime_metadata_token_valid(version, 64),
      503,
      "BUILD_VERSION_INVALID",
    )
  }
  let workerId = env("MB_WORKER_ID").trim().to_owned()
  if !workerId.is_empty() {
    check(runtime_metadata_token_valid(workerId, 64), 503, "WORKER_ID_INVALID")
  }
}
