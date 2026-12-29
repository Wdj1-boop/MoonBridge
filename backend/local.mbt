// Explicit, isolated loopback sandbox only. No local identity or ERP fallback in production.

///|
fn local_demo() -> Bool {
  env("MB_MODE") == "test" &&
  env("MB_LOCAL_DEMO") == "1" &&
  env("PGHOST") == "127.0.0.1" &&
  env("PGDATABASE") == "moonbridge_local"
}

///|
/// Local demo identities are provisioned in this department. Local login reports it and
/// requests that omit the department header must resolve to the same identity.
fn local_demo_department() -> String {
  "sales-east"
}

///|
/// Ordering preference for identities that resolve to several bindings. An explicit
/// department header always wins; in local demo mode a request without one prefers the
/// department local login reports, so `/api/v1/local-login` and `/api/v1/me` agree.
fn identity_department_preference(department : String, demo : Bool) -> String {
  if department == "" && demo {
    local_demo_department()
  } else {
    ""
  }
}

///|
fn local_login(input : Json) -> Json raise {
  exact(input, ["username", "password"])
  let username = required(input, "username", limit=128).trim().to_owned()
  if local_demo() {
    let candidate = personnel_login_candidate(username, s(input, "password"))
    if candidate != @json.null && flag(candidate, "hasPassword") {
      check(s(candidate, "status") == "active", 403, "ACCOUNT_DISABLED")
      check(flag(candidate, "passwordOk"), 401, "INVALID_LOGIN")
      let subject = s(candidate, "subject")
      let token = personnel_login_token(subject)
      personnel_sync_all_bindings(subject)
      ignore(db("update bridge.personnel set last_login=now() where subject=$1::jsonb->>'subject'", args={ "subject": subject }))
      return { "token": token, "department": s(candidate, "department") }
    }
  }
  let token = match username.to_lower() {
    "admin" => env("MB_LOCAL_ADMIN")
    "sales" => env("MB_LOCAL_SALES")
    "finance" => env("MB_LOCAL_FINANCE")
    _ => ""
  }
  check(
    token.length() >= 32 &&
    s(input, "password") == env("MB_LOCAL_PASSWORD"),
    401,
    "INVALID_LOGIN",
  )
  ignore(db("update bridge.personnel set last_login=now() where subject=$1::jsonb->>'subject' and password_hash=''", args={ "subject": username.to_lower() }) catch { _ => @json.null })
  { "token": token, "department": local_demo_department() }
}

///|
fn local_request_path(path : String) -> String {
  let chars = path.to_array()
  let result : Array[Char] = []
  for c in chars {
    if c == '?' { break }
    result.push(c)
  }
  String::from_array(result)
}

///|
async fn local_page(
  req : @http.RequestHeader,
  conn : @http.ServerConnection,
) -> Bool {
  if !local_demo() || req.meth != Get {
    return false
  }
  let path = local_request_path(req.path)
  let (file, mime) = if path == "/" || path == "/index.html" {
    ("/index.html", "text/html")
  } else if path == env("MB_LOCAL_JS") {
    (env("MB_LOCAL_JS"), "text/javascript")
  } else if path == env("MB_LOCAL_CSS") {
    (env("MB_LOCAL_CSS"), "text/css")
  } else if path.has_prefix("/assets/") && !path.contains("..") {
    let mime = if path.has_suffix(".css") {
      "text/css"
    } else if path.has_suffix(".js") || path.has_suffix(".mjs") {
      "text/javascript"
    } else if path.has_suffix(".woff2") {
      "font/woff2"
    } else if path.has_suffix(".svg") {
      "image/svg+xml"
    } else {
      "application/octet-stream"
    }
    (path, mime)
  } else {
    return false
  }
  let content = try {
    @fs.read_binary(env("MB_LOCAL_DIST", fallback="apps/console/dist") + file)
  } catch {
    _ => {
      conn.send_response(404, "Not Found", extra_headers={ "Content-Type": "text/plain; charset=utf-8", "Cache-Control": "no-store" })
      conn.end_response()
      return true
    }
  }
  conn.send_response(200, "OK", extra_headers={
    "Content-Type": mime + "; charset=utf-8",
    "Content-Length": content.length().to_string(),
    "Cache-Control": "no-store",
    "X-Content-Type-Options": "nosniff",
    "Content-Security-Policy": "default-src 'self'; img-src 'self' data: blob:; style-src 'self' 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'",
  })
  conn.write(content) catch { _ => () }
  conn.end_response() catch { _ => () }
  true
}

///|
/// Only the external ERP is simulated. Plans, evidence, approvals and the job queue
/// go through the same handlers as a configured connector.
fn local_erp(action : String, p : Json) -> Json raise {
  let scope = select_fields(p, ["target", "department"])
  let customer = s(p, "target") == "C-102"
  let supplier = s(p, "target") == "V-102"
  check(s(p, "department") == "sales-east", 403, "ERP_SCOPE_MISMATCH")
  if action == "resolve" {
    let found = (customer && s(p, "subject") == "customerId") ||
      (supplier && s(p, "subject") == "supplierId")
    return join(scope, {
      "matches": if found {
        1
      } else {
        0
      },
      "snapshot": "demo-nov-01",
      "asOf": "2026-12-01T00:00:00+08:00",
    })
  }
  if action == "read" {
    let source = s(p, "source")
    check(
      (supplier && source == "purchases") ||
      (customer && ["orders", "shipments", "postings"].contains(source)),
      404,
      "SOURCE_UNAVAILABLE",
    )
    let rows = db(
      "select payload from sandbox.samples where source=$1::jsonb->>'source'",
      args=p,
    )
    check(rows is Array(_), 404, "SOURCE_UNAVAILABLE")
    return join(scope, {
      "snapshot": "demo-nov-01",
      "items": rows,
      "total": arr(rows).length(),
      "complete": true,
      "next": "",
    })
  }
  check(customer, 404, "CUSTOMER_NOT_FOUND")
  let result = transaction(() => {
    let before = db(
      "select jsonb_build_object('version',version,'note',note) from sandbox.customer where id=1 for update",
    )
    let note = s(get(p, "input"), "note")
    if action == "preview" {
      return {
        "risk": "R2",
        "before": before,
        "after": { "note": note },
        "affected": 1,
        "readOnly": true,
      }
    }
    let command = required(p, "commandId")
    let existing = db(
      "select receipt from sandbox.receipts where id=$1::jsonb->>'commandId'",
      args=p,
    )
    if existing != @json.null || action == "lookup" {
      return existing
    }
    check(action == "commit", 404, "UNKNOWN_ACTION")
    let v = n(before, "version") + 1
    let receipt : Json = if n(p, "expectedVersion") == n(before, "version") {
      ignore(
        db(
          "update sandbox.customer set version=version+1,note=$1::jsonb->'input'->>'note' where id=1",
          args=p,
        ),
      )
      {
        "commandId": command,
        "version": v,
        "note": note,
        "authoritative": true,
        "outcome": "SUCCEEDED",
        "externalRef": "demo-" + v.to_string(),
      }
    } else {
      {
        "commandId": command,
        "terminal": true,
        "authoritative": true,
        "outcome": "NOT_EXECUTED",
        "externalRef": "conflict-" + command,
      }
    }
    ignore(
      db(
        "insert into sandbox.receipts(id,receipt) values($1::jsonb->>'commandId',$1::jsonb)",
        args=receipt,
      ),
    )
    receipt
  })
  join(scope, result)
}
