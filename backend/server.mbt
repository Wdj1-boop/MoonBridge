///|
fn header(
  req : @http.RequestHeader,
  key : @http.CaseInsensitiveString,
) -> String {
  req.headers.get(key).unwrap_or("")
}

///|
fn authenticate(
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
    let secret = env("MB_PROXY_SECRET")
    if req.meth == Post {
      check(header(req, "Origin") == env("MB_ORIGIN"), 403, "ORIGIN_REQUIRED")
    }
    check(
      secret.length() >= 32 && secret == header(req, "X-MoonBridge-Proxy"),
      401,
      "INVALID_PROXY",
    )
    actor("subject", subject, department=header(req, "X-MoonBridge-Department"))
  } else {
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
  }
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
async fn dispatch(
  req : @http.RequestHeader,
  b : Json,
  trace : String,
) -> (Int32, Json) {
  let path = req.path
  if path == "/health" {
    return (
      200,
      {
        "status": "ok",
        "service": "MoonBridge Native",
        "version": env("MB_BUILD_VERSION", fallback="1.0.0"),
        "localDemo": local_demo(),
      },
    )
  }
  if path == "/ready" {
    ignore(settings())
    return (200, { "status": "ready", "version": env("MB_BUILD_VERSION", fallback="1.0.0") })
  }
  let origin = header(req, "Origin")
  check(origin == "" || origin == env("MB_ORIGIN"), 403, "ORIGIN_DENIED")
  let post_request = req.meth == Post
  check(post_request || req.meth == Get, 405, "METHOD_NOT_ALLOWED")
  if post_request {
    check(
      header(req, "Content-Type").split(";").to_array()[0] == "application/json",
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
    introspect(req)
  } else {
    @json.null
  }
  let key = header(req, "Idempotency-Key")
  let etag = header(req, "If-Match")
  let result = transaction(() => {
    let a = authenticate(req, delegation=external)
    let out = if path == "/mcp" && post_request {
      mcp(a, b)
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
        read_route(a, components)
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
  } else if path == "/api/v1/operations" ||
    path == "/api/v1/runs" ||
    path == "/api/v1/tools/invoke" ||
    path == "/api/v1/tools/revalidate" ||
    path == "/api/v1/reports/runs" ||
    path == "/api/v1/integration/remote-scans" ||
    (path.has_prefix("/api/v1/rag/uploads/") && path.has_suffix("/complete")) ||
    path.has_suffix("/commit") ||
    path.has_suffix("/compensations") ||
    path.has_suffix("/reconcile") ||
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
  let listen = env("MB_LISTEN", fallback="127.0.0.1:8321")
  check(
    env("MB_MODE") == "test" || env("MB_MODE") == "production",
    503,
    "MODE_REQUIRED",
  )
  check(
    env("MB_MODE") != "test" || listen.has_prefix("127.0.0.1:"),
    503,
    "TEST_LOOPBACK_ONLY",
  )
  check(
    env("MB_WRITE_CONTRACT") != "verified" || env("MB_ERP_ID") != "",
    503,
    "ERP_ID_REQUIRED",
  )
  check(
    env("MB_MODE") != "production" ||
    (
      env("MB_ORIGIN").has_prefix("https://") &&
      env("MB_PROXY_SECRET").length() >= 32
    ),
    503,
    "PROXY_CONFIGURATION_REQUIRED",
  )
  let server = @http.Server(@socket.Addr::parse(listen))
  defer server.close()
  log_event("api.start", s(settings(), "installation"))
  server.run_forever(
    (req, conn) => {
      if env("MB_HTTP_LOG") == "true" { log_event("http.request", req.meth.to_string() + " " + req.path) }
      let trace = uuid() catch { _ => "unavailable" }
      let mut input = @json.null
      let (status, out) = try {
        if local_demo() {
          check(header(req, "Host") == env("MB_LISTEN"), 403, "HOST_DENIED")
          if local_page(req, conn) {
            return
          }
        }
        if req.meth == Post {
          let largeBody = ["/api/v1/rag/documents", "/api/v1/integration/document-import"].contains(req.path)
          let form = req.path == "/api/v1/token/exchange" && header(req, "Content-Type").has_prefix("application/x-www-form-urlencoded")
          input = @async.with_timeout(if largeBody { 20000 } else { 5000 }, () => if form { parse_form_body(raw_body(conn)) } else { body(conn, limit=if largeBody { 4194304 } else { 65536 }) })
        }
        if req.path == "/api/v1/assistant/chat-stream" && req.meth == Post {
          check(header(req, "Origin") == "" || header(req, "Origin") == env("MB_ORIGIN"), 403, "ORIGIN_DENIED")
          check(header(req, "Content-Type").has_prefix("application/json"), 415, "JSON_REQUIRED")
          assistant_chat_stream(req, conn, input)
          return
        }
        if ["/api/v1/rag/documents", "/api/v1/rag/search", "/api/v1/integration/invoke", "/api/v1/orchestrations", "/api/v1/assistant/orchestrate", "/api/v1/middleware/test", "/api/v1/integration/document-import", "/api/v1/integration/remote-sources/test", "/api/v1/delegation/introspect", "/api/v1/tools/generate", "/api/v1/reports/generate", "/api/v1/token/exchange"].contains(req.path) && req.meth == Post {
          check(
            header(req, "Origin") == "" ||
            header(req, "Origin") == env("MB_ORIGIN"),
            403,
            "ORIGIN_DENIED",
          )
          check(
            header(req, "Content-Type").has_prefix("application/json") || (req.path == "/api/v1/token/exchange" && header(req, "Content-Type").has_prefix("application/x-www-form-urlencoded")),
            415,
            "JSON_REQUIRED",
          )
          let output = match req.path {
            "/api/v1/rag/documents" => rag_import(req, input)
            "/api/v1/rag/search" => rag_search(req, input)
            "/api/v1/integration/invoke" => invoke_interface(req, input)
            "/api/v1/middleware/test" => middleware_test(req, input)
            "/api/v1/integration/document-import" => integration_document_import(req, input)
            "/api/v1/integration/remote-sources/test" => test_remote_source(req, input)
            "/api/v1/delegation/introspect" => introspect_delegation_service(req, input)
            "/api/v1/tools/generate" => generate_dynamic_tool(req, input)
            "/api/v1/reports/generate" => generate_ai_report(req, input)
            "/api/v1/token/exchange" => exchange_delegation_request(req, input)
            _ => queue_orchestration(req, input)
          }
          (if ["/api/v1/integration/invoke", "/api/v1/orchestrations", "/api/v1/assistant/orchestrate", "/api/v1/rag/documents", "/api/v1/assistant/plan", "/api/v1/integration/remote-scans", "/api/v1/tools/generate", "/api/v1/reports/generate"].contains(req.path) && (!s(output, "runId").is_empty() || !s(output, "planningRunId").is_empty() || s(output, "state") == "IN_PROGRESS") { 202 } else { 200 }, output)
        } else if req.path == "/api/v1/model-config/test" && req.meth == Post {
          check(
            header(req, "Origin") == "" ||
            header(req, "Origin") == env("MB_ORIGIN"),
            403,
            "ORIGIN_DENIED",
          )
          check(
            header(req, "Content-Type").has_prefix("application/json"),
            415,
            "JSON_REQUIRED",
          )
          (200, test_model_provider(req, input))
        } else if req.path == "/api/v1/model-config/discover" && req.meth == Post {
          check(
            header(req, "Origin") == "" ||
            header(req, "Origin") == env("MB_ORIGIN"),
            403,
            "ORIGIN_DENIED",
          )
          check(
            header(req, "Content-Type").has_prefix("application/json"),
            415,
            "JSON_REQUIRED",
          )
          (200, discover_model_provider(req, input))
        } else if req.path == "/api/v1/assistant/plan" && req.meth == Post {
          check(
            header(req, "Origin") == "" ||
            header(req, "Origin") == env("MB_ORIGIN"),
            403,
            "ORIGIN_DENIED",
          )
          check(
            header(req, "Content-Type").has_prefix("application/json"),
            415,
            "JSON_REQUIRED",
          )
          let output = assistant_plan(req, input)
          (if !s(output, "planningRunId").is_empty() { 202 } else { 200 }, output)
        } else if req.path == "/api/v1/suggestions" && req.meth == Post {
          check(
            header(req, "Origin") == "" ||
            header(req, "Origin") == env("MB_ORIGIN"),
            403,
            "ORIGIN_DENIED",
          )
          check(
            header(req, "Content-Type").has_prefix("application/json"),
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
          if req.path == "/mcp" && code != 401 {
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
      }
      if n(out, "rev") > 0 {
        h["ETag"] = "\"" + n(out, "rev").to_string() + "\""
      }
      if status == 401 {
        h["WWW-Authenticate"] = if req.path == "/mcp" {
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
      if !(req.path == "/mcp" && status == 202) {
        conn.text.write(out.stringify())
      }
    },
    allow_failure=true,
    max_connections=128,
  )
}
