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
