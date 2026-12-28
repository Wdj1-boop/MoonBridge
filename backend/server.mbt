///|
fn header(
  req : @http.RequestHeader,
  key : @http.CaseInsensitiveString,
) -> String {
  req.headers.get(key).unwrap_or("")
}

///|
fn json_request(req : @http.RequestHeader) -> Bool {
  header(req, "Content-Type").split(";").to_array()[0].trim().to_lower() == "application/json"
}

///|
/// Resolves the caller's active binding from request credentials without any
/// write. Used both by the request transaction's `authenticate` (which adds
/// rate limiting) and by the read-only pre-request check that decides whether
/// a report-run terminal-state sync may persist before the transaction opens.
fn resolve_identity(
  req : @http.RequestHeader,
  delegation~ : Json = @json.null,
) -> Json raise {
  let auth = header(req, "Authorization")
  let subject = header(req, "X-MoonBridge-Subject")
  let a = if delegation != @json.null {
    let person = actor("id", s(delegation, "id"))
    check(
      s(person, "subject") == s(delegation, "subject") &&
      s(person, "client") == s(delegation, "client"),
      403,
      "DELEGATION_CHANGED",
    )
    person
  } else if subject != "" {
    let secret = env_secret("MB_PROXY_SECRET", "INVALID_PROXY")
    if req.meth == Post {
      check(header(req, "Origin") == env("MB_ORIGIN"), 403, "ORIGIN_REQUIRED")
    }
    check(
      secret.length() >= 32 && secret == header(req, "X-MoonBridge-Proxy"),
      401,
      "INVALID_PROXY",
    )
    actor("subject", subject, department=header(req, "X-MoonBridge-Department"))
  } else if auth != "" {
    check(
      auth.has_prefix("Bearer ") && auth.length() >= 39 && auth.length() <= 512,
      401,
      "LOGIN_REQUIRED",
    )
    let principal = actor(
      "token",
      auth[7:].to_owned(),
      department=header(req, "X-MoonBridge-Department"),
    )
    check(
      env("MB_MODE") == "test" || s(principal, "client") != "console",
      401,
      "INTERACTIVE_LOGIN_REQUIRED",
    )
    principal
  } else {
    let token = match oidc_login_session_token(req) {
      Some(value) => value
      None => raise Reject(401, "LOGIN_REQUIRED")
    }
    if req.meth == Post {
      check(
        env("MB_ORIGIN") != "" && header(req, "Origin") == env("MB_ORIGIN"),
        403,
        "ORIGIN_REQUIRED",
      )
    }
    let session_subject = oidc_login_session_subject(token)
    actor(
      "subject",
      session_subject,
      department=header(req, "X-MoonBridge-Department"),
    )
  }
  a
}

///|
/// Resolves the caller identity and applies the per-binding rate limit.
fn authenticate(
  req : @http.RequestHeader,
  delegation~ : Json = @json.null,
) -> Json raise {
  let a = resolve_identity(req, delegation=delegation)
  let limited = db(
    (
      #|insert into bridge.limits as l(binding,window_start,calls) values(($1::jsonb->>'id')::uuid,date_trunc('minute',now()),1)
      #|on conflict(binding) do update set calls=case when l.window_start=excluded.window_start then l.calls+1 else 1 end,window_start=excluded.window_start
      #|returning to_jsonb(calls>300)
    ),
    args={ "id": s(a, "id") },
  )
  check(limited != Json::boolean(true), 429, "RATE_LIMITED")
  a
}

///|
/// Re-resolve the caller after an external model call and require the exact
/// same binding, authorization epoch and department before committing. The
/// read-only resolver is used so the post-call recheck does not consume a
/// second rate-limit slot.
fn identity_revalidate(req : @http.RequestHeader, before : Json) -> Json raise {
  let current = resolve_identity(req)
  check(identical_actor(before, current), 409, "IDENTITY_CHANGED")
  current
}

///|
async fn dispatch(
  req : @http.RequestHeader,
  b : Json,
  trace : String,
) -> (Int32, Json) {
  let path = api_path(req)
  if path == "/health" {
    return (
      200,
      {
        "status": "ok",
        "service": "MoonBridge",
        "version": build_version(),
        "buildCommit": env("MB_BUILD_COMMIT"),
        "buildTime": env("MB_BUILD_TIME"),
        "buildDirty": env("MB_BUILD_DIRTY"),
        "localDemo": local_demo(),
      },
    )
  }
  if path == "/ready" {
    if shutdown_is_draining() {
      return shutdown_draining_response()
    }
    ignore(settings())
    return (200, { "status": "ready", "version": build_version() })
  }
  let origin = header(req, "Origin")
  check(origin == "" || origin == env("MB_ORIGIN"), 403, "ORIGIN_DENIED")
  let post_request = req.meth == Post
  check(post_request || req.meth == Get, 405, "METHOD_NOT_ALLOWED")
  if post_request {
    check(
      json_request(req),
      415,
      "JSON_REQUIRED",
    )
  }
  if local_demo() && post_request && path == "/api/v1/local-login" {
    check(origin == env("MB_ORIGIN"), 403, "ORIGIN_REQUIRED")
    return (200, local_login(b))
  }
  if path == "/.well-known/oauth-protected-resource/mcp" && !post_request {
    return (200, resource_metadata())
  }
  let external = if path == "/mcp" && env("MB_MODE") == "production" {
    external_identity(req)
  } else {
    @json.null
  }
  let key = header(req, "Idempotency-Key")
  let etag = header(req, "If-Match")
  // A report run read that discovers a terminal job state or an expired
  // dataset persists it in its own committed transaction: those read paths
  // reject with 409 right after syncing, and the request transaction would
  // roll that durable write back. The same applies to the compare baseline
  // run and to an expired report export download that rejects with 410.
  // Resolve the caller read-only first so only an authenticated owner can
  // persist the transition; auth failures and the rate limit still surface
  // from the request transaction with the standard error contract.
  let queryText = api_query(req)
  let syncIds = report_run_pre_request_sync_ids(path, queryText, b)
  let exportId = report_export_download_path_id(path)
  let previewRunId = report_export_preview_path_id(path, post_request)
  if !syncIds.is_empty() || !exportId.is_empty() || !previewRunId.is_empty() {
    let pre = try {
      Some(resolve_identity(req, delegation=external))
    } catch {
      _ => None
    }
    match pre {
      Some(a) => {
        for syncId in syncIds {
          report_run_sync_before_request(a, syncId)
        }
        if !exportId.is_empty() {
          report_export_expire_before_request(a, exportId)
          report_minio_hydrate_before_request(a, exportId)
        }
        if !previewRunId.is_empty() {
          let candidate = report_minio_preview_candidate_id(previewRunId, s(b, "fileType"), a) catch { _ => "" }
          if !candidate.is_empty() {
            report_minio_hydrate_before_request(a, candidate)
          }
        }
      }
      None => ()
    }
  }
  let result = transaction(() => {
    let a = authenticate(req, delegation=external)
    let out = if path == "/mcp" && post_request {
      mcp(a, b, idempotencyKey=key)
    } else {
      check(
        path.has_prefix("/api/v1/") && path.length() <= 250,
        404,
        "NOT_FOUND",
      )
      let components = path[8:]
        .to_owned()
        .split("/")
        .map(t => t.to_owned())
        .to_array()
      if post_request {
        once(a, path, key, { "input": b, "etag": etag }, () => {
          command(a, components, b, etag)
        })
      } else {
        read_route(a, components, query=queryText)
      }
    }
    if post_request {
      event(s(a, "subject"), trace, "request", details={
        "path": path,
        "resource": s(out, "id"),
        "binding": s(a, "id"),
      })
    }
    out
  })
  let code = if !post_request {
    200
  } else if path == "/api/v1/plans" {
    201
  } else if path == "/api/v1/reports/assistant:generate" ||
    path == "/api/v1/reports/preview" ||
    path == "/api/v1/reports/runs" ||
    path == "/api/v1/reports/refresh" {
    202
  } else if path == "/api/v1/operations" ||
    path == "/api/v1/runs" ||
    path == "/api/v1/tools/invoke" ||
    path == "/api/v1/tools/revalidate" ||
    path == "/api/v1/integration/remote-scans" ||
    (path.has_prefix("/api/v1/rag/uploads/") && path.has_suffix("/complete")) ||
    path.has_suffix("/commit") ||
    path.has_suffix("/compensations") ||
    path.has_suffix("/reconcile") ||
    path.has_suffix("/retry") ||
    (path == "/mcp" && s(b, "method") == "notifications/initialized") {
    202
  } else {
    200
  }
  (code, result)
}

///|
async fn body(conn : @http.ServerConnection, limit~ : Int32 = 65536) -> Json {
  match @kernel.parse_json_bytes_strict(@utf8.encode(raw_body(conn, limit~))) {
    Ok(value) if value is Object(_) => value
    _ => raise Reject(400, "INVALID_JSON")
  }
}

///|
async fn reject_shutting_down(conn : @http.ServerConnection) -> Unit {
  let headers : Map[@http.CaseInsensitiveString, String] = {
    "Content-Type": "application/json; charset=utf-8",
    "Cache-Control": "no-store",
    "Connection": "close",
    "X-Content-Type-Options": "nosniff",
  }
  conn.send_response(503, "Service Unavailable", extra_headers=headers) catch {
    _ => ()
  }
  conn.text.write(shutdown_rejection_body().stringify()) catch { _ => () }
  conn.end_response() catch { _ => () }
  conn.close()
}

///|
async fn raw_body(conn : @http.ServerConnection, limit~ : Int32 = 65536) -> String {
  let buf = @buffer.Buffer()
  while conn.read() is Some(chunk) {
    check(buf.length() + chunk.length() <= limit, 413, "BODY_LIMIT")
    buf.write_bytesview(chunk)
  }
  @utf8.decode(buf.to_bytes())
}

///|
pub async fn serve() -> Unit {
  check(
    env("MB_MODE") == "test" || env("MB_MODE") == "production",
    503,
    "MODE_REQUIRED",
  )
  let listen = listen_config_validate()
  vault_load_secrets()
  credential_key_load()
  model_env_validate()
  ignore(cost_config())
  ignore(tool_promote_calls())
  ignore(outbound_guard_config())
  ignore(remote_worker_endpoint_config())
  // The metrics endpoint evaluates alerts and heartbeat retention on demand;
  // validate their limits at startup so a malformed value never surfaces as a
  // per-request failure after the API already reports ready.
  ignore(alert_thresholds())
  ignore(worker_heartbeat_ttl_seconds())
  ignore(report_dataset_ttl_seconds())
  ignore(write_contract())
  let httpLog = http_log_enabled()
  check(
    !write_contract_verified() || env("MB_ERP_ID") != "",
    503,
    "ERP_ID_REQUIRED",
  )
  check(
    env("MB_MODE") != "production" || env("MB_ORIGIN").has_prefix("https://"),
    503,
    "PROXY_CONFIGURATION_REQUIRED",
  )
  proxy_secret_validate()
  startup_origin_validate()
  startup_issuer_validate()
  oidc_tuning_validate()
  local_demo_config_validate()
  runtime_metadata_validate()
  if oidc_login_enabled() {
    ignore(oidc_login_config())
  }
  if !env("MB_OIDC_JWKS_URL").trim().is_empty() {
    ignore(oidc_config())
  }
  ignore(oauth_introspection_config())
  let otel = otel_config()
  let shutdown = shutdown_config()
  let spanBuffer : OtelSpanBuffer = { spans: [] }
  @signal.set_global_cancellation_signals([])
  shutdown_install_signal_handler()
  let server = @http.Server(@socket.Addr::parse(listen))
  defer server.close()
  log_event("api.start", s(settings(), "installation"))
  // The settings read above is the first successful query, so the store is known
  // usable from here on and optional runtime enrichment may query it.
  store_ready_mark()
  let inFlight : Array[Int32] = [0]
  let rejectNew : Array[Bool] = [false]
  @async.with_task_group(group => {
    let background : Array[@async.Task[Unit]] = []
    if !otel.endpoint.is_empty() {
      let otelConfig = otel
      background.push(group.spawn(no_wait=true, () => {
        while true {
          @async.sleep(5000)
          otel_trace_tick(spanBuffer, otelConfig) catch {
            Reject(_, code) => log_event("otel.export.error", code)
            _ => log_event("otel.export.error", "INTERNAL")
          }
        }
      }))
    }
    let serverTask = group.spawn(no_wait=true, () => {
    server.run_forever(
    (req, conn) => {
      if rejectNew[0] {
        reject_shutting_down(conn)
        return
      }
      inFlight[0] += 1
      defer {
        inFlight[0] -= 1
      }
      let routePath = api_path(req)
      let started_ms = @env.now()
      let incoming_traceparent = header(req, "traceparent")
      if httpLog { log_event("http.request", req.meth.to_string() + " " + routePath) }
      let trace = uuid() catch { _ => "unavailable" }
      let trace_parent = traceparent_next(incoming_traceparent, @env.rand(24), started_ms)
      let mut input = @json.null
      let (status, out) = try {
        if local_demo() {
          check(header(req, "Host") == listen, 403, "HOST_DENIED")
          if local_page(req, conn) {
            return
          }
        }
        if routePath == "/api/v1/auth/oidc/login" ||
          routePath == "/api/v1/auth/oidc/callback" ||
          routePath == "/api/v1/auth/oidc/logout" {
          let handled = oidc_login_route(req, conn, routePath, trace)
          if handled {
            return
          }
        }
        if req.meth == Post {
          let largeBody = ["/api/v1/rag/documents", "/api/v1/integration/document-import"].contains(routePath)
          let form = routePath == "/api/v1/token/exchange" && header(req, "Content-Type").has_prefix("application/x-www-form-urlencoded")
          input = try {
            @async.with_timeout(if largeBody { 20000 } else { 5000 }, () => {
              if form { parse_form_body(raw_body(conn)) } else { body(conn, limit=if largeBody { 4194304 } else { 65536 }) }
            })
          } catch {
            Reject(code, reason) => raise Reject(code, reason)
            _ => raise Reject(408, "REQUEST_TIMEOUT")
          }
        }
        if routePath == "/api/v1/assistant/chat-stream" && req.meth == Post {
          check(header(req, "Origin") == "" || header(req, "Origin") == env("MB_ORIGIN"), 403, "ORIGIN_DENIED")
          check(json_request(req), 415, "JSON_REQUIRED")
          assistant_chat_stream(req, conn, input)
          return
        }
        if ["/api/v1/rag/documents", "/api/v1/rag/search", "/api/v1/integration/invoke", "/api/v1/orchestrations", "/api/v1/assistant/orchestrate", "/api/v1/middleware/test", "/api/v1/integration/document-import", "/api/v1/integration/remote-sources/test", "/api/v1/integration/remote-sources/host-key", "/api/v1/reports/assistant:generate", "/api/v1/delegation/introspect", "/api/v1/tools/generate", "/api/v1/token/exchange"].contains(routePath) && req.meth == Post {
          check(
            header(req, "Origin") == "" ||
            header(req, "Origin") == env("MB_ORIGIN"),
            403,
            "ORIGIN_DENIED",
          )
          check(
            json_request(req) || (routePath == "/api/v1/token/exchange" && header(req, "Content-Type").has_prefix("application/x-www-form-urlencoded")),
            415,
            "JSON_REQUIRED",
          )
          let output = match routePath {
            "/api/v1/rag/documents" => rag_import(req, input)
            "/api/v1/rag/search" => rag_search(req, input)
            "/api/v1/integration/invoke" => invoke_interface(req, input)
            "/api/v1/middleware/test" => middleware_test(req, input)
            "/api/v1/integration/document-import" => integration_document_import(req, input)
            "/api/v1/integration/remote-sources/test" => test_remote_source(req, input)
            "/api/v1/integration/remote-sources/host-key" => discover_remote_host_key(req, input)
            "/api/v1/reports/assistant:generate" => report_assistant_generate_api(req, input)
            "/api/v1/delegation/introspect" => introspect_delegation_service(req, input)
            "/api/v1/tools/generate" => generate_dynamic_tool(req, input)
            "/api/v1/token/exchange" => exchange_delegation_request(req, input)
            _ => queue_orchestration(req, input)
          }
          (if ["/api/v1/integration/invoke", "/api/v1/orchestrations", "/api/v1/assistant/orchestrate", "/api/v1/rag/documents", "/api/v1/assistant/plan", "/api/v1/integration/remote-scans", "/api/v1/reports/assistant:generate", "/api/v1/tools/generate"].contains(routePath) && (!s(output, "runId").is_empty() || !s(output, "planningRunId").is_empty() || s(output, "state") == "IN_PROGRESS") { 202 } else { 200 }, output)
        } else if ["/api/v1/assistant/intent:analyze", "/api/v1/assistant/respond", "/api/v1/assistant/intent:confirm"].contains(routePath) && req.meth == Post {
          check(header(req, "Origin") == "" || header(req, "Origin") == env("MB_ORIGIN"), 403, "ORIGIN_DENIED")
          check(json_request(req), 415, "JSON_REQUIRED")
          let output = match routePath {
            "/api/v1/assistant/intent:analyze" => assistant_intent_analyze_api(req, input)
            "/api/v1/assistant/respond" => assistant_respond_api(req, input)
            _ => assistant_intent_confirm_api(req, input)
          }
          (200, output)
        } else if routePath == "/api/v1/model-config/test" && req.meth == Post {
          check(
            header(req, "Origin") == "" ||
            header(req, "Origin") == env("MB_ORIGIN"),
            403,
            "ORIGIN_DENIED",
          )
          check(
            json_request(req),
            415,
            "JSON_REQUIRED",
          )
          (200, test_model_provider(req, input))
        } else if routePath == "/api/v1/model-config/discover" && req.meth == Post {
          check(
            header(req, "Origin") == "" ||
            header(req, "Origin") == env("MB_ORIGIN"),
            403,
            "ORIGIN_DENIED",
          )
          check(
            json_request(req),
            415,
            "JSON_REQUIRED",
          )
          (200, discover_model_provider(req, input))
        } else if routePath == "/api/v1/assistant/plan" && req.meth == Post {
          check(
            header(req, "Origin") == "" ||
            header(req, "Origin") == env("MB_ORIGIN"),
            403,
            "ORIGIN_DENIED",
          )
          check(
            json_request(req),
            415,
            "JSON_REQUIRED",
          )
          let output = assistant_plan(req, input)
          (if !s(output, "planningRunId").is_empty() { 202 } else { 200 }, output)
        } else if routePath == "/api/v1/suggestions" && req.meth == Post {
          check(
            header(req, "Origin") == "" ||
            header(req, "Origin") == env("MB_ORIGIN"),
            403,
            "ORIGIN_DENIED",
          )
          check(
            json_request(req),
            415,
            "JSON_REQUIRED",
          )
          (200, propose(req, input))
        } else {
          dispatch(req, input, trace)
        }
      } catch {
        Reject(code, reason) => {
          log_event(reason, trace)
          if routePath == "/mcp" && code != 401 && reason != "OAUTH_UNAVAILABLE" {
            (
              200,
              (
                {
                  "jsonrpc": "2.0",
                  "id": get(input, "id"),
                  "error": {
                    "code": if code == 404 {
                      -32601
                    } else {
                      -32602
                    },
                    "message": reason,
                  },
                } : Json),
            )
          } else {
            (code, ({ "code": reason, "traceId": trace } : Json))
          }
        }
        _ => {
          log_event("unhandled", trace)
          (500, ({ "code": "INTERNAL", "traceId": trace } : Json))
        }
      }
      let h : Map[@http.CaseInsensitiveString, String] = {
        "Content-Type": "application/json; charset=utf-8",
        "Cache-Control": "no-store",
        "X-Content-Type-Options": "nosniff",
        "X-Request-Id": trace,
        "traceparent": trace_parent,
      }
      let export_route = status == 200 &&
        (routePath == "/api/v1/audit/events/export" ||
          routePath == "/api/v1/alerts/deliveries/export")
      let report_download = status == 200 &&
        routePath.has_prefix("/api/v1/report-exports/") &&
        routePath.has_suffix("/download")
      if report_download {
        let filename = s(out, "filename")
        let safe = !filename.is_empty() && filename.length() <= 120 &&
          !filename.contains("\"") && !filename.contains("\r") &&
          !filename.contains("\n") && control_free(filename)
        h["Content-Type"] = s(out, "mimeType")
        if h["Content-Type"].is_empty() { h["Content-Type"] = "text/csv; charset=utf-8" }
        h["Content-Disposition"] = "attachment; filename=\"" +
          (if safe { filename } else { "report.csv" }) + "\""
      }
      let csv_export = export_route && accepts_csv_export(header(req, "Accept"))
      if export_route {
        h["Vary"] = "Accept"
      }
      if csv_export {
        h["Content-Type"] = "text/csv; charset=utf-8"
        for entry in csv_export_headers(routePath, out) {
          h[entry.0] = entry.1
        }
      }
      if n(out, "rev") > 0 {
        h["ETag"] = "\"" + n(out, "rev").to_string() + "\""
      }
      if status == 401 {
        h["WWW-Authenticate"] = if routePath == "/mcp" {
          "Bearer resource_metadata=\"" +
          env("MB_ORIGIN") +
          "/.well-known/oauth-protected-resource/mcp\""
        } else {
          "Bearer"
        }
      }
      conn.send_response(
        status,
        if status < 400 {
          "OK"
        } else {
          "Error"
        },
        extra_headers=h,
      )
      if csv_export || (report_download && s(out, "fileType") == "CSV") {
        write_csv_response(conn, s(out, "csv"))
      } else if report_download {
        let binary = @base64.decode(s(out, "contentBase64")) catch { _ => Default::default() }
        conn.write(binary)
      } else if !(routePath == "/mcp" && status == 202) {
        conn.text.write(out.stringify())
      }
      conn.end_response()
      ignore(
        otel_record_span(
          spanBuffer,
          incoming_traceparent,
          trace_parent,
          req.meth.to_string(),
          routePath,
          status,
          started_ms,
          @env.now(),
        ),
      )
    },
    allow_failure=true,
    max_connections=128,
    )
    })
    let mut stopRequested = false
    while !stopRequested {
      if shutdown_requested() {
        stopRequested = true
      } else {
        @async.sleep(100)
      }
    }
    shutdown_begin_draining()
    log_event("api.shutdown", "draining")
    if shutdown.drain_ms > 0 {
      @async.sleep(shutdown.drain_ms)
    }
    rejectNew[0] = true
    let deadline = @env.now() + shutdown.grace_ms.to_uint64()
    while inFlight[0] > 0 && @env.now() < deadline {
      @async.sleep(50)
    }
    let forced = inFlight[0] > 0
    log_event("api.shutdown", if forced { "forced" } else { "complete" })
    serverTask.cancel()
    for task in background {
      task.cancel()
    }
  })
}
