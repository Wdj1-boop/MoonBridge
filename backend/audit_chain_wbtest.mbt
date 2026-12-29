///|
fn audit_chain_test_event(
  seq : String,
  eid : String,
  actor : String,
  details : String,
) -> Json {
  ({
    "seq": seq,
    "eid": eid,
    "at": "2026-12-23T00:00:00.000000Z",
    "actor": actor,
    "ref": "ref-1",
    "action": "audit.test",
    "details": details,
  } : Json)
}

///|
fn audit_chain_test_rows(events : Array[Json]) -> Array[Json] raise {
  let extended = audit_chain_extend(1, "", events)
  let records = arr(get(extended, "records"))
  let rows : Array[Json] = []
  for i in 0..<records.length() {
    rows.push(join(records[i], { "event": events[i] }))
  }
  rows
}

///|
test "audit chain hash is canonical and sensitive to every field" {
  let e1 = audit_chain_test_event(
    "1",
    "00000000-0000-0000-0000-000000000001",
    "admin",
    "{\"a\":1,\"b\":2}",
  )
  let same = audit_chain_test_event(
    "1",
    "00000000-0000-0000-0000-000000000001",
    "admin",
    "{\"a\":1,\"b\":2}",
  )
  let h1 = audit_chain_hash("", e1)
  let h1b = audit_chain_hash("", same)
  assert_eq(h1.length(), 64)
  assert_eq(h1, h1b)
  let changed_actor = audit_chain_test_event(
    "1",
    "00000000-0000-0000-0000-000000000001",
    "mallory",
    "{\"a\":1,\"b\":2}",
  )
  assert_true(audit_chain_hash("", changed_actor) != h1)
  let changed_details = audit_chain_test_event(
    "1",
    "00000000-0000-0000-0000-000000000001",
    "admin",
    "{\"a\":2,\"b\":2}",
  )
  assert_true(audit_chain_hash("", changed_details) != h1)
  assert_true(audit_chain_hash(h1, e1) != h1)
  let changed_at = join(e1, { "at": "2026-12-23T00:00:00.000001Z" })
  assert_true(audit_chain_hash("", changed_at) != h1)
}

///|
test "audit chain extend links records deterministically across batches" {
  let e1 = audit_chain_test_event(
    "7",
    "00000000-0000-0000-0000-000000000001",
    "admin",
    "{\"a\":1}",
  )
  let e2 = audit_chain_test_event(
    "8",
    "00000000-0000-0000-0000-000000000002",
    "sales",
    "{\"a\":2}",
  )
  let events : Array[Json] = [e1, e2]
  let first = audit_chain_extend(1, "", events)
  assert_eq(n(first, "entries"), 2)
  let records = arr(get(first, "records"))
  assert_eq(records.length(), 2)
  assert_eq(s(records[0], "chainSeq"), "1")
  assert_eq(s(records[0], "eventSeq"), "7")
  assert_eq(s(records[0], "prevHash"), "")
  assert_eq(s(records[1], "chainSeq"), "2")
  assert_eq(s(records[1], "prevHash"), s(records[0], "entryHash"))
  assert_eq(s(first, "lastHash"), s(records[1], "entryHash"))
  assert_eq(
    first,
    audit_chain_extend(1, "", [e1, e2]),
  )
  let e3 = audit_chain_test_event(
    "9",
    "00000000-0000-0000-0000-000000000003",
    "reviewer",
    "{\"a\":3}",
  )
  let second = audit_chain_extend(3, s(first, "lastHash"), [e3])
  let next_records = arr(get(second, "records"))
  assert_eq(s(next_records[0], "chainSeq"), "3")
  assert_eq(s(next_records[0], "prevHash"), s(first, "lastHash"))
  assert_eq(n(second, "entries"), 3)
  let empty = audit_chain_extend(4, s(second, "lastHash"), [])
  assert_eq(n(empty, "entries"), 3)
  assert_eq(s(empty, "lastHash"), s(second, "lastHash"))
  assert_eq(arr(get(empty, "records")).length(), 0)
}

///|
test "audit chain replay detects tampering deletion gaps and broken links" {
  let events : Array[Json] = [
    audit_chain_test_event(
      "1",
      "00000000-0000-0000-0000-000000000001",
      "admin",
      "{\"a\":1}",
    ),
    audit_chain_test_event(
      "2",
      "00000000-0000-0000-0000-000000000002",
      "sales",
      "{\"a\":2}",
    ),
    audit_chain_test_event(
      "3",
      "00000000-0000-0000-0000-000000000003",
      "reviewer",
      "{\"a\":3}",
    ),
  ]
  let rows = audit_chain_test_rows(events)
  let valid = audit_chain_replay(rows)
  assert_true(flag(valid, "ok"))
  assert_eq(n(valid, "checked"), 3)
  assert_eq(s(valid, "nextSeq"), "4")
  assert_eq(s(valid, "lastHash"), s(rows[2], "entryHash"))

  let tampered_rows = rows.copy()
  let tampered_event = join(get(rows[1], "event"), { "actor": "mallory" })
  tampered_rows[1] = join(rows[1], { "event": tampered_event })
  let tampered = audit_chain_replay(tampered_rows)
  assert_false(flag(tampered, "ok"))
  assert_eq(s(tampered, "error"), "AUDIT_ENTRY_TAMPERED")
  assert_eq(s(tampered, "failedChainSeq"), "2")

  let missing_rows = rows.copy()
  missing_rows[2] = join(rows[2], { "event": @json.null })
  let missing = audit_chain_replay(missing_rows)
  assert_false(flag(missing, "ok"))
  assert_eq(s(missing, "error"), "AUDIT_EVENT_MISSING")
  assert_eq(s(missing, "failedChainSeq"), "3")

  let broken_rows = rows.copy()
  broken_rows[1] = join(rows[1], { "prevHash": "broken" })
  let broken = audit_chain_replay(broken_rows)
  assert_false(flag(broken, "ok"))
  assert_eq(s(broken, "error"), "AUDIT_CHAIN_PREVIOUS_HASH")
  assert_eq(s(broken, "failedChainSeq"), "2")

  let gap_rows = rows.copy()
  gap_rows[1] = join(rows[1], { "chainSeq": "3" })
  let gap = audit_chain_replay(gap_rows)
  assert_false(flag(gap, "ok"))
  assert_eq(s(gap, "error"), "AUDIT_CHAIN_SEQUENCE")
  assert_eq(s(gap, "failedChainSeq"), "3")

  let first_batch = audit_chain_replay([rows[0]])
  assert_true(flag(first_batch, "ok"))
  assert_eq(n(first_batch, "checked"), 1)
  let second_batch = audit_chain_replay(
    [rows[1], rows[2]],
    start_seq=2,
    prev_hash=s(first_batch, "lastHash"),
  )
  assert_true(flag(second_batch, "ok"))
  assert_eq(n(second_batch, "checked"), 2)
  assert_eq(s(second_batch, "lastHash"), s(rows[2], "entryHash"))
}

///|
test "audit chain hash golden vector stays stable across canonicalization changes" {
  let e1 = audit_chain_test_event(
    "1",
    "00000000-0000-0000-0000-000000000001",
    "admin",
    "{\"a\":1,\"b\":2}",
  )
  let h0 = audit_chain_hash("", e1)
  let h1 = audit_chain_hash("abc", e1)
  assert_eq(
    h0,
    "f26dea6e13ed028d1686ac8a8811a22c82dabaf3db02948ad6b80759b3552b92",
  )
  assert_eq(
    h1,
    "726884bc734835c8bc8726fbd0332ba4638e49ff3604d192ae99373343ca9011",
  )
}