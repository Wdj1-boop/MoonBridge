///|
#borrow(sql, data)
extern "C" fn pq(sql : Bytes, data : Bytes) -> Bytes = "mb_sql"

///|
priv suberror Problem {
  Reject(Int32, String)
}

///|
fn env(key : String, fallback~ : String = "") -> String {
  @env.get_env_var(key).unwrap_or(fallback)
}

///|
#borrow(path)
extern "C" fn mb_read_secret_file(path : Bytes) -> Bytes = "mb_read_secret_file"

///|
/// Resolves a secret from a Docker/Kubernetes secret file (`<KEY>_FILE`) or the
/// `<KEY>` environment variable. Setting both a non-empty `<KEY>` and
/// `<KEY>_FILE` is ambiguous and fails closed, as do missing/unreadable files,
/// empty files, embedded NUL bytes and values above 64 KiB. Trailing CR/LF
/// characters are stripped from file content (secret files commonly end in a
/// newline); environment variable values are returned unchanged. Returns
/// `fallback` when neither source is configured.
fn env_secret(
  key : String,
  error_code : String,
  fallback~ : String = "",
) -> String raise {
  let direct = @env.get_env_var(key).unwrap_or("")
  let file_path = @env.get_env_var(key + "_FILE").unwrap_or("")
  if !direct.is_empty() && !file_path.is_empty() {
    raise Reject(503, error_code)
  }
  if !file_path.is_empty() {
    let raw = @utf8.decode(
      mb_read_secret_file(@utf8.encode(file_path + "\u0000")),
    ) catch {
      _ => raise Reject(503, error_code)
    }
    match raw.get_char(0) {
      Some('v') => raw[1:].to_owned()
      _ => raise Reject(503, error_code)
    }
  } else if !direct.is_empty() {
    if @utf8.encode(direct).length() > 65536 {
      raise Reject(503, error_code)
    }
    direct
  } else {
    fallback
  }
}

///|
fn api_path(req : @http.RequestHeader) -> String {
  let chars = req.path.to_array()
  let result : Array[Char] = []
  for c in chars {
    if c == '?' { break }
    result.push(c)
  }
  String::from_array(result)
}

///|
fn api_query(req : @http.RequestHeader) -> String {
  let chars = req.path.to_array()
  let result : Array[Char] = []
  let mut seen = false
  for c in chars {
    if seen {
      result.push(c)
    } else if c == '?' {
      seen = true
    }
  }
  String::from_array(result)
}

///|
fn valid_uuid(value : String) -> Bool {
  if value.length() != 36 { return false }
  let chars = value.to_array()
  for i in 0..<chars.length() {
    if [8, 13, 18, 23].contains(i) {
      if chars[i] != '-' { return false }
    } else {
      let c = chars[i]
      if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')) { return false }
    }
  }
  true
}

fn check(ok : Bool, status : Int32, code : String) -> Unit raise {
  if !ok {
    raise Reject(status, code)
  }
}

///|
/// Maps a PostgreSQL bridge result sentinel to the HTTP error contract. A
/// foreign-key violation (23503) is a stale reference/conflict (for example a
/// concurrent template delete racing a new report/schedule reference), not a
/// store outage, so it fails closed with 409 CONFLICT instead of 503.
fn db_error_reject(out : String) -> (Int32, String)? {
  if out == "!conflict" {
    return Some((409, "CONFLICT"))
  }
  if out == "!state:23503" {
    return Some((409, "CONFLICT"))
  }
  if out == "!transaction:nested" {
    return Some((503, "TRANSACTION_NESTED"))
  }
  if out == "!transaction:inactive" {
    return Some((503, "TRANSACTION_INACTIVE"))
  }
  if out.has_prefix("!state:22") {
    return Some((422, "INVALID_DATA"))
  }
  if out.has_prefix("!state:42") {
    return Some((422, "INVALID_SQL"))
  }
  if out.has_prefix("!") {
    return Some((503, "STORE_UNAVAILABLE"))
  }
  None
}

///|
fn db(sql : String, args? : Json) -> Json raise {
  let data = match args {
    Some(v) => v.stringify()
    None => ""
  }
  let out = @utf8.decode(
    pq(@utf8.encode(sql + "\u0000"), @utf8.encode(data + "\u0000")),
  )
  match db_error_reject(out) {
    Some((status, code)) => raise Reject(status, code)
    None => ()
  }
  @json.parse(out)
}

///|
/// Set once a process has passed its startup configuration and is guaranteed a
/// working PostgreSQL connection. Optional runtime enrichment checks this flag
/// instead of ambient environment variables, because unit tests run with the same
/// process environment and the C bridge aborts the process when libpq is missing.
let store_ready : Array[Bool] = [false]

///|
fn store_ready_mark() -> Unit {
  store_ready[0] = true
}

///|
fn store_ready_flag() -> Bool {
  store_ready[0]
}

///|
/// Guards against nested transactions on the process-wide connection.
let transaction_active : Array[Bool] = [false]

///|
/// Enter the transaction guard. The process shares one PostgreSQL connection
/// (`backend/postgres.c`) and MoonBit async tasks are cooperative, so a
/// transaction must never suspend: every statement in the closure is a
/// synchronous `db()` call, which also makes nested or interleaved transactions
/// impossible. The closure type `() -> Json raise` enforces at compile time
/// that no `async` function can be awaited inside it; this runtime guard and
/// the SQL-level `BEGIN`/`COMMIT` state check fail closed if a future caller
/// still attempts to nest transactions.
fn transaction_enter() -> Unit raise {
  check(!transaction_active[0], 503, "TRANSACTION_NESTED")
  transaction_active[0] = true
}

///|
fn transaction_leave() -> Unit {
  transaction_active[0] = false
}

///|
/// Run `f` inside one synchronous transaction on the shared connection.
///
/// The closure must stay synchronous: never call an `async` function or
/// `@async.sleep` from inside `f`, because the single connection would remain
/// inside `BEGIN` while other coroutines run queries (and could commit or roll
/// back someone else's work). The compiler rejects direct async calls; the
/// guard below plus the native transaction state check reject nesting.
fn transaction(f : () -> Json raise) -> Json raise {
  transaction_enter()
  defer {
    transaction_leave()
  }
  ignore(db("BEGIN"))
  errdefer ignore(db("ROLLBACK") catch { _ => @json.null })
  let out = f()
  ignore(db("COMMIT"))
  out
}

///|
fn obj(j : Json) -> Map[String, Json] {
  match j {
    Object(m) => m
    _ => {}
  }
}

///|
fn arr(j : Json) -> Array[Json] {
  match j {
    Array(a) => a
    _ => []
  }
}

///|
fn get(j : Json, k : String) -> Json {
  obj(j).get(k).unwrap_or(@json.null)
}

///|
fn str(j : Json) -> String {
  match j {
    String(s) => s
    _ => ""
  }
}

///|
fn s(j : Json, k : String) -> String {
  str(get(j, k))
}

///|
fn n(j : Json, k : String) -> Int32 {
  match get(j, k) {
    Number(x, ..) => x.to_int()
    _ => 0
  }
}

///|
fn strings(j : Json) -> Array[String] {
  arr(j).map(str)
}

///|
fn flag(j : Json, k : String) -> Bool {
  get(j, k) == Json::boolean(true)
}

///|
fn join(a : Json, b : Json) -> Json {
  let m = obj(a).copy()
  for k, v in obj(b) {
    m[k] = v
  }
  Json::object(m)
}

///|
fn select_fields(v : Json, fields : Array[String]) -> Json {
  let m : Map[String, Json] = Map([])
  for key in fields {
    if obj(v).contains(key) {
      m[key] = get(v, key)
    }
  }
  Json::object(m)
}

///|
fn exact(v : Json, keys : Array[String]) -> Unit raise {
  check(v == select_fields(v, keys), 422, "UNEXPECTED_FIELDS")
}

///|
fn control_free(value : String) -> Bool {
  value.iter().all(c => c.to_int() >= 32 && c.to_int() != 127)
}

fn required(j : Json, key : String, limit~ : Int32 = 128) -> String raise {
  let value = s(j, key)
  check(
    !value.trim().is_empty() &&
    value.length() <= limit &&
    !value.contains("\u0000"),
    422,
    "INVALID_" + key,
  )
  value
}

///|
fn uuid() -> String raise {
  str(db("select to_jsonb(gen_random_uuid())"))
}

///|
/// The actor captured before an external model call must still resolve to the
/// same binding, authorization epoch and department before any state is
/// committed. Permission, delegation or binding changes fail closed instead of
/// committing under stale pre-call authorization.
fn identical_actor(before : Json, after : Json) -> Bool {
  s(before, "id") == s(after, "id") &&
  n(before, "epoch") == n(after, "epoch") &&
  s(before, "department") == s(after, "department")
}

///|
fn hash(v : Json) -> String raise {
  str(
    db(
      "select to_jsonb(encode(sha256(convert_to($1::jsonb::text,'UTF8')),'hex'))",
      args=v,
    ),
  )
}

///|
fn event(
  actor : String,
  id : String,
  action : String,
  details~ : Json = @json.null,
) -> Unit raise {
  ignore(
    db(
      "insert into bridge.events(actor,ref,action,details) select x->>'actor',x->>'id',x->>'action',x->'details' from (select $1::jsonb x)t",
      args={ "actor": actor, "id": id, "action": action, "details": details },
    ),
  )
}

///|
fn log_event(action : String, id : String) -> Unit {
  let j : Json = {
    "event": action,
    "ref": id,
    "timeMs": @env.now().to_string(),
  }
  println(j.stringify())
}

///|
fn actor(key : String, value : String, department~ : String = "") -> Json raise {
  let cond = match key {
    "token" => "token_hash=sha256(convert_to($1::jsonb->>'value','UTF8')) and ($1::jsonb->>'department'='' or department=$1::jsonb->>'department') and not exists(select 1 from bridge.bindings other where other.token_hash=b.token_hash and (other.subject<>b.subject or other.client<>b.client or other.agent<>b.agent))"
    "subject" => "subject=$1::jsonb->>'value' and client='console' and agent='' and ($1::jsonb->>'department'='' or department=$1::jsonb->>'department')"
    _ => "id::text=$1::jsonb->>'value'"
  }
  // Without an explicit department header a multi-department identity must not fall back
  // to the alphabetically first binding: in local demo mode prefer the department that
  // local login reports, otherwise keep the deterministic department order.
  let preferred = identity_department_preference(department, local_demo())
  let a = db(
    "select to_jsonb(b)-'token_hash' from bridge.bindings b where active and valid_until>clock_timestamp() and not exists(select 1 from bridge.personnel p where p.subject=b.subject and p.status='disabled') and " +
    cond +
    " order by case when department=$1::jsonb->>'preferred' then 0 else 1 end, department limit 1 for share",
    args={ "value": value, "department": department, "preferred": preferred },
  )
  check(a != @json.null, 401, "INVALID_IDENTITY")
  a
}

///|
fn system_admin(a : Json) -> Bool {
  s(a, "client") == "console" && s(a, "subject") == "admin"
}

///|
fn permission_scope(code : String) -> String raise {
  str(db("select to_jsonb(coalesce(i.scope,d.code)) from bridge.definitions d left join bridge.interface_catalog i on i.id=d.code where d.code=$1::jsonb->>'code'", args={ "code": code }))
}

///|
/// Exact `strings(value).contains(needle)` without materializing the mapped
/// array: `strings` maps every non-array input to `[]` and every non-string
/// element to `""`, which only matters when `needle` is empty.
fn permission_string_list_contains(value : Json, needle : String) -> Bool {
  match value {
    Array(items) => {
      for item in items {
        match item {
          String(text) => if text == needle { return true }
          _ => if needle.is_empty() { return true }
        }
      }
      false
    }
    _ => false
  }
}

///|
/// `effective_scopes(person, agent, client, [scope])` contains `scope`
/// exactly when all three scope lists contain it, so the single-scope
/// authorization check is a direct membership test. This runs on every
/// permission check (catalog projection, report resolution, row visibility,
/// route guards), so avoiding the four `strings()` array allocations and the
/// kernel intersection output keeps hot request paths allocation-free.
fn allowed(a : Json, scope : String) -> Bool {
  if permission_string_list_contains(get(a, "denied"), scope) {
    return false
  }
  if system_admin(a) {
    return true
  }
  permission_string_list_contains(get(a, "person_scopes"), scope) &&
  permission_string_list_contains(get(a, "agent_scopes"), scope) &&
  permission_string_list_contains(get(a, "client_scopes"), scope)
}

///|
fn need(a : Json, scope : String) -> Unit raise {
  check(allowed(a, scope), 403, "NOT_AUTHORIZED")
}

///|
fn console_only(a : Json) -> Unit raise {
  check(s(a, "client") == "console", 403, "INTERACTIVE_ONLY")
}

///|
fn definition(code : String, department~ : String = "") -> Json raise {
  let v = if department.is_empty() {
    db(
      "select to_jsonb(d) from bridge.definitions d where code=$1::jsonb->>'code' and status='PUBLISHED' for share",
      args={ "code": code },
    )
  } else {
    db(
      "select to_jsonb(d) from bridge.definitions d where d.code=$1::jsonb->>'code' and (d.status='PUBLISHED' or (d.status='CANARY' and (d.canary->'departments') ? ($1::jsonb->>'department'))) order by case when d.status='CANARY' then 0 else 1 end limit 1 for share",
      args={ "code": code, "department": department },
    )
  }
  check(v != @json.null, 422, "CAPABILITY_UNAVAILABLE")
  v
}

///|
fn settings() -> Json raise {
  db("select to_jsonb(x) from bridge.settings x for share")
}

///|
fn row(id : String) -> Json raise {
  let r = db(
    "select to_jsonb(r)||jsonb_build_object('expired',coalesce(expires<=clock_timestamp(),false)) from bridge.resources r where id::text=$1::jsonb->>'id' for update",
    args={ "id": id },
  )
  check(r != @json.null, 404, "NOT_FOUND")
  r
}

///|
fn public_resource(r : Json) -> Json {
  let fields = select_fields(r, [
    "id", "kind", "state", "rev", "capability", "version", "target", "owner_name",
    "department", "result", "digest", "created", "updated", "expires", "parent",
    "command",
  ])
  join(fields, {
    "status": s(r, "state"),
    "input": get(get(r, "data"), "input"),
  })
}

///|
fn visible(a : Json, r : Json) -> Bool raise {
  if s(r, "department") != s(a, "department") {
    return false
  }
  let mine = s(r, "binding") == s(a, "id") ||
    (s(a, "client") == "console" && s(a, "subject") == s(r, "owner_name"))
  (mine && (allowed(a, s(r, "scope")) || (s(r, "scope") == "agent.entitlement" && !assigned_agent_ids(a).is_empty()))) ||
  (
    s(a, "client") == "console" &&
    (
      allowed(a, "audit") ||
      (s(r, "kind") == "operations" && allowed(a, "approve")) ||
      (
        ["operations", "tickets"].contains(s(r, "kind")) &&
        allowed(a, "resolve")
      )
    )
  )
}

///|
fn create_resource(
  a : Json,
  d : Json,
  kind : String,
  state : String,
  target : String,
  data : Json,
  scope~ : String = "",
  result~ : Json = @json.null,
  digest~ : String = "",
  parent~ : String = "",
  expires~ : String = "",
) -> Json raise {
  if kind == "runs" {
    enforce_control(settings(), "task", "")
  }
  let p : Json = {
    "a": a,
    "code": s(d, "code"),
    "scope": if scope.is_empty() { permission_scope(s(d, "code")) } else { scope },
    "version": n(d, "version"),
    "kind": kind,
    "state": state,
    "target": target,
    "data": data,
    "result": result,
    "digest": digest,
    "parent": parent,
    "expires": expires,
  }
  let v = db(
    (
      #|insert into bridge.resources as r (kind,binding,department,owner_name,capability,scope,version,epoch,target,state,data,result,digest,parent,expires)
      #|select x->>'kind',(a->>'id')::uuid,a->>'department',a->>'subject',x->>'code',x->>'scope',(x->>'version')::int,(a->>'epoch')::int,x->>'target',x->>'state',x->'data',x->'result',x->>'digest',nullif(x->>'parent','')::uuid,
      #|case when coalesce(x->>'expires','')<>'' then (x->>'expires')::timestamptz else case x->>'kind' when 'operations' then now()+interval '10 minutes' when 'plans' then now()+interval '5 minutes' end end
      #|from (select $1::jsonb x,$1::jsonb->'a' a)t returning to_jsonb(r)
    ),
    args=p,
  )
  event(s(a, "subject"), s(v, "id"), state, details={
    "binding": s(a, "id"),
    "version": n(d, "version"),
    "capability": s(d, "code"),
    "digest": digest,
  })
  v
}

///|
fn change(
  r : Json,
  state : String,
  result : Json,
  who : String,
  delay~ : Int32 = 0,
) -> Json raise {
  check(
    @kernel.permits_execution_v1(s(r, "kind"), s(r, "state"), state),
    409,
    "ILLEGAL_TRANSITION",
  )
  let updated = db(
    (
      #|update bridge.resources r set state=x->>'state',result=x->'result',rev=rev+1,updated=clock_timestamp(),
      #|lease=case when x->>'state'='COMMITTING' then now()+interval '45 seconds' else null end,
      #|command=case when kind='operations' and x->>'state'='QUEUED' then gen_random_uuid() else command end,
      #|due=now()+make_interval(secs=>(x->>'delay')::int)
      #|from (select $1::jsonb x)t where id=(x->>'id')::uuid and rev=(x->>'rev')::int and fence=(x->>'fence')::bigint returning to_jsonb(r)
    ),
    args={
      "id": s(r, "id"),
      "rev": n(r, "rev"),
      "fence": n(r, "fence"),
      "state": state,
      "result": result,
      "delay": delay,
    },
  )
  check(updated != @json.null, 409, "STALE_WORK")
  event(who, s(r, "id"), state, details={
    "rev": n(updated, "rev"),
    "previous": s(r, "state"),
    "command": s(updated, "command"),
  })
  updated
}
