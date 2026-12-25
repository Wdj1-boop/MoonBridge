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

///|
/// Whether either the direct variable or its `_FILE` companion supplies
/// `key`. Mirrors `env_secret`'s own emptiness test so startup validation
/// catches ambiguous or unreadable configured sources even when the feature
/// using them is optional.
fn erp_token_source_configured(key : String) -> Bool {
  !env(key).is_empty() || !env(key + "_FILE").is_empty()
}

///|
/// Worker-side startup validation for the ERP connector. Outside the isolated
/// local demo the Worker requires an ERP instance id, a connector-valid URL in
/// every mode (test fixtures are loopback HTTP, production is HTTPS) and a
/// 24-character read credential. Verified write contracts additionally require
/// distinct 24-character write and lookup credentials. Any write/lookup source
/// configured while the contract is manual is still parsed so an ambiguous
/// environment/file pair or weak credential fails at startup rather than on
/// the first commit after switching contracts.
fn erp_worker_config_validate() -> Unit raise {
  let demo = local_demo()
  let url = env("MB_ERP_URL")
  if !demo || !url.is_empty() {
    check(url != "" && connector_url_valid(url), 503, "ERP_HTTPS_REQUIRED")
  }
  let readConfigured = erp_token_source_configured("MB_ERP_READ_TOKEN")
  let erpReadToken = env_secret("MB_ERP_READ_TOKEN", "ERP_NOT_CONFIGURED")
  if readConfigured {
    check(erpReadToken.length() >= 24, 503, "ERP_NOT_CONFIGURED")
  }
  check(
    env("MB_ERP_ID") != "" &&
    (demo || erpReadToken.length() >= 24),
    503,
    "ERP_NOT_CONFIGURED",
  )
  if write_contract_verified() && !demo {
    let erpWriteToken = env_secret(
      "MB_ERP_WRITE_TOKEN",
      "SEPARATE_WRITE_KEYS_REQUIRED",
    )
    let erpLookupToken = env_secret(
      "MB_ERP_LOOKUP_TOKEN",
      "SEPARATE_WRITE_KEYS_REQUIRED",
    )
    check(
      erpWriteToken.length() >= 24 &&
      erpLookupToken.length() >= 24 &&
      erpWriteToken != erpLookupToken &&
      erpWriteToken != erpReadToken &&
      erpReadToken != erpLookupToken,
      503,
      "SEPARATE_WRITE_KEYS_REQUIRED",
    )
  } else {
    for key in ["MB_ERP_WRITE_TOKEN", "MB_ERP_LOOKUP_TOKEN"] {
      if erp_token_source_configured(key) {
        let token = env_secret(key, "ERP_CONFIGURATION_INVALID")
        check(token.length() >= 24, 503, "ERP_CONFIGURATION_INVALID")
      }
    }
  }
}

///|
/// Validates the shared proxy credential used by `authenticate` for
/// `X-MoonBridge-Subject` requests. Production requires at least 32 characters
/// and a configured value in any mode must resolve cleanly from its environment
/// or `_FILE` source, so a short, conflicting or unreadable secret fails API
/// startup instead of only returning `INVALID_PROXY` after the proxy starts
/// forwarding traffic.
fn proxy_secret_validate() -> Unit raise {
  let configured = !env("MB_PROXY_SECRET").is_empty() ||
    !env("MB_PROXY_SECRET_FILE").is_empty()
  let secret = env_secret("MB_PROXY_SECRET", "PROXY_CONFIGURATION_REQUIRED")
  if env("MB_MODE") == "production" || configured {
    check(secret.length() >= 32, 503, "PROXY_CONFIGURATION_REQUIRED")
  }
}

///|
/// A listen address must be a canonical IP:port literal that `Addr::parse`
/// resolves to the exact same string. Rejecting hostnames, whitespace, leading
/// zeros, unbracketed IPv6, port 0 and out-of-range ports keeps the bound
/// address and the Host header comparison aligned and fails closed at startup
/// instead of aborting in `Addr::parse` after startup checks ran.
fn listen_config_valid(listen : String) -> Bool {
  if listen.length() < 3 || listen.length() > 64 || listen.has_suffix(":0") {
    return false
  }
  try {
    @socket.Addr::parse(listen).to_string() == listen
  } catch {
    _ => false
  }
}

///|
/// Validate MB_LISTEN before the server binds. The documented default stays
/// 127.0.0.1:8321; test mode still requires an explicit loopback API listener
/// while production may bind the container wildcard address.
fn listen_config_validate() -> String raise {
  let listen = env("MB_LISTEN", fallback="127.0.0.1:8321")
  check(listen_config_valid(listen), 503, "LISTEN_CONFIGURATION_INVALID")
  check(
    env("MB_MODE") != "test" || listen.has_prefix("127.0.0.1:"),
    503,
    "TEST_LOOPBACK_ONLY",
  )
  listen
}
