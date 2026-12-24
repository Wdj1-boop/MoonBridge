///|
/// Task recovery helpers for read-only query runs.
///
/// A retry never replays the original run: it creates a new QUEUED resource
/// with the same authorized input after re-checking the current binding,
/// permission scope, capability version and kill switches. Only failed,
/// invalidated or partially completed read-only query runs are eligible.

///|
fn run_retryable(state : String) -> Bool {
  ["FAILED", "INVALIDATED", "PARTIAL"].contains(state)
}

///|
fn run_retry_type_supported(spec : Json) -> Bool {
  ["query", "registered"].contains(s(spec, "type"))
}

///|
fn run_retry_data(r : Json) -> Json {
  join(get(r, "data"), { "retryOf": s(r, "id") })
}

///|
fn run_retry_actor_allowed(a : Json, r : Json) -> Bool {
  s(r, "kind") == "runs" &&
  s(r, "binding") == s(a, "id") &&
  s(a, "subject") == s(r, "owner_name") &&
  s(a, "department") == s(r, "department") &&
  allowed(a, s(r, "scope"))
}

///|
fn retry_run(a : Json, r : Json) -> Json raise {
  check(s(r, "kind") == "runs", 409, "NOT_RUN")
  check(run_retry_actor_allowed(a, r), 403, "NOT_AUTHORIZED")
  let who = s(a, "subject")
  check(run_retryable(s(r, "state")), 409, "CANNOT_RETRY")
  ignore(authorized(r))
  let d = definition(s(r, "capability"), department=s(r, "department"))
  check(run_retry_type_supported(get(d, "spec")), 409, "RETRY_UNSUPPORTED")
  let next = create_resource(
    a,
    d,
    "runs",
    "QUEUED",
    s(r, "target"),
    run_retry_data(r),
    parent=s(r, "id"),
  )
  event(who, s(r, "id"), "retry", details={ "runId": s(next, "id") })
  join(public_resource(next), { "runId": s(next, "id"), "retryOf": s(r, "id") })
}

///|
fn run_timeline(a : Json, r : Json) -> Json raise {
  let id = s(r, "id")
  let timeline = db(
    (
      #|select coalesce(jsonb_agg(to_jsonb(e) order by e.seq),'[]'::jsonb)
      #|from bridge.events e where ref=$1::jsonb->>'id'
    ),
    args={ "id": id },
  )
  event(s(a, "subject"), id, "timeline.view", details={ "kind": s(r, "kind") })
  { "resource": public_resource(r), "events": timeline }
}
