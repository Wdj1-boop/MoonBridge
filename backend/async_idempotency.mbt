///| Idempotency for commands that call a model before creating their job.
///| A reservation prevents duplicate work; failures release it for safe retry.

///|
fn idempotency_begin_sql() -> String {
  "insert into bridge.requests(binding,route,key,digest,response) select (x->>'actor')::uuid,x->>'route',x->>'key',x->>'digest',jsonb_build_object('state','IN_PROGRESS','authEpoch',(x->>'epoch')::int,'ticket',x->>'ticket') from (select $1::jsonb x) t on conflict do nothing returning to_jsonb(key)"
}

///|
fn idempotency_read_sql() -> String {
  "select to_jsonb(t)||jsonb_build_object('stale',created<now()-interval '5 minutes') from bridge.requests t where binding=($1::jsonb->>'actor')::uuid and route=$1::jsonb->>'route' and key=$1::jsonb->>'key'"
}

///|
/// Stale takeover must still match the exact stale reservation it read, so a
/// concurrent recovery that already installed a fresh reservation cannot be
/// deleted by the slower request.
fn idempotency_stale_delete_sql() -> String {
  "delete from bridge.requests where binding=($1::jsonb->>'actor')::uuid and route=$1::jsonb->>'route' and key=$1::jsonb->>'key' and response->>'state'='IN_PROGRESS' and coalesce(response->>'ticket','')=$1::jsonb->>'ticket' and created<now()-interval '5 minutes' returning to_jsonb(key)"
}

///|
fn idempotency_finish_sql() -> String {
  "update bridge.requests set response=$1::jsonb->'response' where binding=($1::jsonb->>'actor')::uuid and route=$1::jsonb->>'route' and key=$1::jsonb->>'key' and digest=$1::jsonb->>'digest' and response->>'state'='IN_PROGRESS' and response->>'ticket'=$1::jsonb->>'ticket' returning to_jsonb(key)"
}

///|
fn idempotency_abort_sql() -> String {
  "delete from bridge.requests where binding=($1::jsonb->>'actor')::uuid and route=$1::jsonb->>'route' and key=$1::jsonb->>'key' and response->>'state'='IN_PROGRESS' and response->>'ticket'=$1::jsonb->>'ticket'"
}

///|
/// Public replay or in-progress view of a stored idempotency response. The
/// reservation ticket is an internal capability that only `idempotency_finish`
/// and `idempotency_abort` may present, so callers never receive it.
fn idempotency_public_response(response : Json) -> Json {
  let copy : Map[String, Json] = Map([])
  for key, value in obj(response) {
    if key != "ticket" {
      copy[key] = value
    }
  }
  Json::object(copy)
}

///|
/// Reserve an idempotency key before an external model call. A successful
/// reservation returns its opaque ticket; only that ticket can complete or
/// release the reservation. Completed replays return the stored response,
/// while an in-flight duplicate receives the IN_PROGRESS state. Every replay
/// re-checks the authorization epoch and never exposes the stored ticket.
fn idempotency_begin(a : Json, route : String, key : String, body : Json) -> Json raise {
  check(key.length() > 0 && key.length() <= 160, 422, "IDEMPOTENCY_KEY_REQUIRED")
  let ticket = uuid()
  let p : Json = { "actor": s(a, "id"), "route": route, "key": key, "digest": hash(body), "ticket": ticket }
  let inserted = db(idempotency_begin_sql(), args=join(p, { "epoch": n(a, "epoch") }))
  if inserted != @json.null { return { "accepted": true, "ticket": ticket } }
  let old = db(idempotency_read_sql(), args=p)
  if old == @json.null { return idempotency_begin(a, route, key, body) }
  check(s(old, "digest") == s(p, "digest"), 409, "KEY_CONFLICT")
  let response = get(old, "response")
  if s(response, "state") == "IN_PROGRESS" && flag(old, "stale") {
    let staleArgs = join(p, { "ticket": s(response, "ticket") })
    let deleted = db(idempotency_stale_delete_sql(), args=staleArgs)
    if deleted != @json.null { return idempotency_begin(a, route, key, body) }
    let current = db(idempotency_read_sql(), args=p)
    if current == @json.null { return idempotency_begin(a, route, key, body) }
    check(s(current, "digest") == s(p, "digest"), 409, "KEY_CONFLICT")
    let currentResponse = get(current, "response")
    check(n(currentResponse, "authEpoch") == n(a, "epoch"), 409, "AUTH_CHANGED")
    return { "accepted": false, "response": idempotency_public_response(currentResponse) }
  }
  check(n(response, "authEpoch") == n(a, "epoch"), 409, "AUTH_CHANGED")
  { "accepted": false, "response": idempotency_public_response(response) }
}

///|
/// Complete a reservation identified by its ticket. Callers run this in the
/// same transaction that creates the resource so a failed completion rolls the
/// resource back instead of leaving an orphan retry would duplicate.
fn idempotency_finish(a : Json, route : String, key : String, body : Json, ticket : String, response : Json) -> Json raise {
  let p : Json = { "actor": s(a, "id"), "route": route, "key": key, "digest": hash(body), "ticket": ticket, "response": join(response, { "authEpoch": n(a, "epoch") }) }
  let updated = db(idempotency_finish_sql(), args=p)
  check(updated != @json.null, 409, "IDEMPOTENCY_STATE_CHANGED")
  response
}

///|
fn idempotency_abort(a : Json, route : String, key : String, ticket : String) -> Json raise {
  ignore(db(idempotency_abort_sql(), args={ "actor": s(a, "id"), "route": route, "key": key, "ticket": ticket }))
  @json.null
}
