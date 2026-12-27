///|
test "async idempotency reservations are ticket scoped" {
  let begin = idempotency_begin_sql()
  assert_true(begin.contains("'state','IN_PROGRESS'"))
  assert_true(begin.contains("'ticket',x->>'ticket'"))
  assert_true(begin.contains("on conflict do nothing returning to_jsonb(key)"))
  let read = idempotency_read_sql()
  assert_true(read.contains("'stale',created<now()-interval '5 minutes'"))
  assert_true(read.contains("binding=($1::jsonb->>'actor')::uuid"))
  let finish = idempotency_finish_sql()
  assert_true(finish.contains("response->>'state'='IN_PROGRESS'"))
  assert_true(finish.contains("response->>'ticket'=$1::jsonb->>'ticket'"))
  assert_true(finish.contains("digest=$1::jsonb->>'digest'"))
  let abort = idempotency_abort_sql()
  assert_true(abort.contains("response->>'state'='IN_PROGRESS'"))
  assert_true(abort.contains("response->>'ticket'=$1::jsonb->>'ticket'"))
  // A stale takeover must only remove the exact stale reservation it read,
  // never a fresh reservation installed by a concurrent recovery request.
  let stale = idempotency_stale_delete_sql()
  assert_true(stale.contains("response->>'state'='IN_PROGRESS'"))
  assert_true(stale.contains("coalesce(response->>'ticket','')=$1::jsonb->>'ticket'"))
  assert_true(stale.contains("created<now()-interval '5 minutes'"))
  assert_true(stale.contains("returning to_jsonb(key)"))
}

///|
test "actor identity across external model calls checks binding epoch and department" {
  let before : Json = {
    "id": "11111111-1111-1111-1111-111111111111",
    "epoch": 7,
    "department": "sales-east",
  }
  assert_true(identical_actor(before, before))
  assert_false(
    identical_actor(
      before,
      join(before, { "id": "22222222-2222-2222-2222-222222222222" }),
    ),
  )
  assert_false(identical_actor(before, join(before, { "epoch": 8 })))
  assert_false(
    identical_actor(before, join(before, { "department": "finance-only" })),
  )
}

///|
test "idempotency replay hides reservation tickets" {
  let stored : Json = { "state": "IN_PROGRESS", "authEpoch": 4, "ticket": "t-123" }
  let view = idempotency_public_response(stored)
  assert_eq(s(view, "state"), "IN_PROGRESS")
  assert_eq(n(view, "authEpoch"), 4)
  assert_false(obj(view).contains("ticket"))
  assert_eq(s(stored, "ticket"), "t-123")
  let completed = idempotency_public_response({
    "state": "COMPLETED", "authEpoch": 4, "runId": "r-1",
  })
  assert_eq(s(completed, "runId"), "r-1")
  assert_false(obj(completed).contains("ticket"))
}
