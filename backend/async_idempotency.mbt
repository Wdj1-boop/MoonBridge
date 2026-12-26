///| Idempotency for commands that call a model before creating their job.
///| A reservation prevents duplicate work; failures release it for safe retry.

///|
fn idempotency_begin(a : Json, route : String, key : String, body : Json) -> Json raise {
  check(key.length() > 0 && key.length() <= 160, 422, "IDEMPOTENCY_KEY_REQUIRED")
  let p : Json = { "actor": s(a, "id"), "route": route, "key": key, "digest": hash(body) }
  let inserted = db("insert into bridge.requests(binding,route,key,digest,response) select (x->>'actor')::uuid,x->>'route',x->>'key',x->>'digest',jsonb_build_object('state','IN_PROGRESS','authEpoch',(x->>'epoch')::int) from (select $1::jsonb x) t on conflict do nothing returning to_jsonb(key)", args=join(p, { "epoch": n(a, "epoch") }))
  if inserted != @json.null { return { "accepted": true } }
  let old = db("select to_jsonb(t)||jsonb_build_object('stale',created<now()-interval '5 minutes') from bridge.requests t where binding=($1::jsonb->>'actor')::uuid and route=$1::jsonb->>'route' and key=$1::jsonb->>'key'", args=p)
  check(old != @json.null && s(old, "digest") == s(p, "digest"), 409, "KEY_CONFLICT")
  let response = get(old, "response")
  if s(response, "state") == "IN_PROGRESS" && flag(old, "stale") {
    ignore(db("delete from bridge.requests where binding=($1::jsonb->>'actor')::uuid and route=$1::jsonb->>'route' and key=$1::jsonb->>'key' and response->>'state'='IN_PROGRESS'", args=p))
    return idempotency_begin(a, route, key, body)
  }
  if s(response, "state") != "IN_PROGRESS" { check(n(response, "authEpoch") == n(a, "epoch"), 409, "AUTH_CHANGED") }
  { "accepted": false, "response": response }
}

///|
fn idempotency_finish(a : Json, route : String, key : String, body : Json, response : Json) -> Json raise {
  let p : Json = { "actor": s(a, "id"), "route": route, "key": key, "digest": hash(body), "response": join(response, { "authEpoch": n(a, "epoch") }) }
  let updated = db("update bridge.requests set response=$1::jsonb->'response' where binding=($1::jsonb->>'actor')::uuid and route=$1::jsonb->>'route' and key=$1::jsonb->>'key' and digest=$1::jsonb->>'digest' and response->>'state'='IN_PROGRESS' returning to_jsonb(key)", args=p)
  check(updated != @json.null, 409, "IDEMPOTENCY_STATE_CHANGED")
  response
}

///|
fn idempotency_abort(a : Json, route : String, key : String) -> Json raise {
  ignore(db("delete from bridge.requests where binding=($1::jsonb->>'actor')::uuid and route=$1::jsonb->>'route' and key=$1::jsonb->>'key' and response->>'state'='IN_PROGRESS'", args={ "actor": s(a, "id"), "route": route, "key": key }))
  @json.null
}
