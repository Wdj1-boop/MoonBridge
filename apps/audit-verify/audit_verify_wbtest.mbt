///|
/// Regression tests for the offline audit archive verifier, retention policy
/// evaluation, and purge flow.

///|
test "sha256 matches FIPS 180-4 vectors" {
  assert_eq(sha256_hex(@utf8.encode("")[:]), sha256_empty())
  assert_eq(
    sha256_hex(@utf8.encode("abc")[:]),
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
  )
  assert_eq(
    sha256_hex(@utf8.encode("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq")[:]),
    "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1",
  )
  assert_eq(
    sha256_hex(@utf8.encode("The quick brown fox jumps over the lazy dog")[:]),
    "d7a8fbb307d7809469ca9abcb0082e4f8d5651e46d3cdb762d02d0bf37c9e592",
  )
}

///|
test "format_utc round trips RFC 3339 instants" {
  assert_eq(format_utc(0L), "1970-01-01T00:00:00Z")
  assert_eq(format_utc(1700000000000L), "2023-11-14T22:13:20Z")
  for text in [
    "2026-12-01T00:01:00Z", "2027-01-01T00:00:00Z", "2024-02-29T23:59:59Z",
  ] {
    let parsed = try parse_time(text, "test") catch { _ => 0L }
    assert_eq(format_utc(parsed), text)
  }
}

///|
fn event_line(seq : Int64, eid : String) -> String {
  "{\"seq\":\{seq},\"eid\":\"\{eid}\",\"at\":\"2026-12-01T00:00:00Z\",\"actor\":\"user-1\",\"ref\":\"res-1\",\"action\":\"demo.act\",\"details\":{}}"
}

///|
fn replace_text(text : String, old : String, new : String) -> String {
  text.replace(old~, new~)
}

///|
fn manifest_with_digests(digest1 : String, digest2 : String) -> String {
  (
    $|{
  $|  "format": "moonbridge-audit-archive-manifest/1",
  $|  "database": "moonbridge_test",
  $|  "exportedAt": "2026-12-23T00:00:00Z",
  $|  "runs": [
  $|    {"runId":"run-1","status":"SUCCEEDED","started":"2026-12-01T00:00:00Z","finished":"2026-12-01T00:01:00Z","firstSeq":1,"lastSeq":4,"itemCount":3,"digest":"\{digest1}","artifact":"run-1.jsonl","pendingSeq":[3]},
  $|    {"runId":"run-2","status":"SUCCEEDED","started":"2026-12-02T00:00:00Z","finished":"2026-12-02T00:01:00Z","firstSeq":3,"lastSeq":6,"itemCount":3,"digest":"\{digest2}","artifact":"run-2.jsonl","pendingSeq":[]}
  $|  ]
  $|}
  )
}

///|
fn fixture() -> (ArchiveManifest, Map[String, Bytes], String, String) raise {
  let one = event_line(1L, "e1") +
    "\n" +
    event_line(2L, "e2") +
    "\n" +
    event_line(4L, "e4") +
    "\n"
  let two = event_line(3L, "e3") +
    "\n" +
    event_line(5L, "e5") +
    "\n" +
    event_line(6L, "e6") +
    "\n"
  let digest1 = sha256_hex(@utf8.encode(one)[:])
  let digest2 = sha256_hex(@utf8.encode(two)[:])
  let manifest = parse_manifest(manifest_with_digests(digest1, digest2))
  let artifacts : Map[String, Bytes] = Map([])
  artifacts["run-1.jsonl"] = @utf8.encode(one)
  artifacts["run-2.jsonl"] = @utf8.encode(two)
  (manifest, artifacts, one, two)
}

///|
fn has_error(errors : Array[String], needle : String) -> Bool {
  for message in errors {
    if message.contains(needle) {
      return true
    }
  }
  false
}

///|
fn policy_text(retention_days : Int64, holds_json : String) -> String {
  "{\"format\":\"moonbridge-audit-retention-policy/1\",\"retentionDays\":\{retention_days},\"approvedBy\":\"data-owner\",\"approvedAt\":\"2026-12-01T00:00:00Z\",\"legalHolds\":\{holds_json}}"
}

///|
fn receipt_text(
  run_id : String,
  artifact : String,
  digest : String,
  item_count : Int64,
  seqs_json : String,
  bytes : Int64,
  deleted_at : String,
  policy_digest : String,
  approved_by : String,
  approved_at : String,
) -> String {
  "{\"format\":\"moonbridge-audit-purge-receipt/1\",\"runId\":\"\{run_id}\",\"artifact\":\"\{artifact}\",\"digest\":\"\{digest}\",\"itemCount\":\{item_count},\"seqs\":\{seqs_json},\"bytes\":\{bytes},\"deletedAt\":\"\{deleted_at}\",\"policyDigest\":\"\{policy_digest}\",\"approvedBy\":\"\{approved_by}\",\"approvedAt\":\"\{approved_at}\"}"
}

///|
fn rejects_manifest(text : String) -> Bool {
  try {
    ignore(parse_manifest(text))
    false
  } catch {
    ArchiveRejected(_) => true
  }
}

///|
fn rejects_policy(text : String) -> Bool {
  try {
    ignore(parse_policy(@utf8.encode(text)))
    false
  } catch {
    ArchiveRejected(_) => true
  }
}

///|
fn rejects_receipt(text : String) -> Bool {
  try {
    ignore(parse_receipt(text))
    false
  } catch {
    ArchiveRejected(_) => true
  }
}

///|
test "manifest parsing rejects corruption and unsafe fields" {
  let (one, two) = (
    event_line(1L, "e1") +
    "\n" +
    event_line(2L, "e2") +
    "\n" +
    event_line(4L, "e4") +
    "\n",
    event_line(3L, "e3") +
    "\n" +
    event_line(5L, "e5") +
    "\n" +
    event_line(6L, "e6") +
    "\n",
  )
  let d1 = sha256_hex(@utf8.encode(one)[:])
  let d2 = sha256_hex(@utf8.encode(two)[:])
  let good = manifest_with_digests(d1, d2)
  assert_false(rejects_manifest(good))
  let extra = replace_text(
    good,
    "\"pendingSeq\":[3]}",
    "\"pendingSeq\":[3],\"extra\":true}",
  )
  assert_true(rejects_manifest(extra))
  let duplicate = replace_text(good, "\"runId\":\"run-2\"", "\"runId\":\"run-1\"")
  assert_true(rejects_manifest(duplicate))
  let bad_artifact = replace_text(good, "\"run-1.jsonl\"", "\"../run-1.jsonl\"")
  assert_true(rejects_manifest(bad_artifact))
  let bad_digest = replace_text(good, d1, "not-a-digest")
  assert_true(rejects_manifest(bad_digest))
  let unsorted = replace_text(good, "\"pendingSeq\":[3]", "\"pendingSeq\":[3,3]")
  assert_true(rejects_manifest(unsorted))
  let failed_with_data = replace_text(
    good,
    "\"status\":\"SUCCEEDED\",\"started\":\"2026-12-02T00:00:00Z\"",
    "\"status\":\"FAILED\",\"started\":\"2026-12-02T00:00:00Z\"",
  )
  assert_true(rejects_manifest(failed_with_data))
  let running = replace_text(
    good,
    "\"status\":\"SUCCEEDED\",\"started\":\"2026-12-02T00:00:00Z\",\"finished\":\"2026-12-02T00:01:00Z\",\"firstSeq\":3,\"lastSeq\":6,\"itemCount\":3,\"digest\":\"\{d2}\",\"artifact\":\"run-2.jsonl\",\"pendingSeq\":[]",
    "\"status\":\"RUNNING\",\"started\":\"2026-12-02T00:00:00Z\",\"finished\":null,\"firstSeq\":null,\"lastSeq\":null,\"itemCount\":0,\"digest\":\"\",\"artifact\":\"\",\"pendingSeq\":[]",
  )
  let parsed = parse_manifest(running) catch { _ => fail("running manifest must parse") }
  assert_eq(parsed.runs.length(), 2)
}

///|
test "retention policy parsing enforces approval, bounds, and holds" {
  let ok = parse_policy(@utf8.encode(policy_text(30L, "[]"))) catch {
    _ => fail("policy must parse")
  }
  assert_eq(ok.retention_days, 30L)
  assert_eq(ok.digest, sha256_hex(@utf8.encode(policy_text(30L, "[]"))[:]))
  assert_true(rejects_policy(policy_text(0L, "[]")))
  assert_true(rejects_policy(policy_text(3651L, "[]")))
  let missing_approval = "{\"format\":\"moonbridge-audit-retention-policy/1\",\"retentionDays\":30,\"approvedAt\":\"2026-12-01T00:00:00Z\",\"legalHolds\":[]}"
  assert_true(rejects_policy(missing_approval))
  let empty_constraint = "[{\"id\":\"H1\",\"reason\":\"litigation\",\"all\":false,\"runIds\":[]}]"
  assert_true(rejects_policy(policy_text(30L, empty_constraint)))
  let conflicting = "[{\"id\":\"H1\",\"reason\":\"litigation\",\"all\":true,\"runIds\":[\"run-1\"]}]"
  assert_true(rejects_policy(policy_text(30L, conflicting)))
  let bad_window = "[{\"id\":\"H1\",\"reason\":\"litigation\",\"all\":false,\"from\":\"2026-12-02T00:00:00Z\",\"to\":\"2026-12-01T00:00:00Z\"}]"
  assert_true(rejects_policy(policy_text(30L, bad_window)))
  let duplicate_hold = "[{\"id\":\"H1\",\"reason\":\"a\",\"all\":true},{\"id\":\"H1\",\"reason\":\"b\",\"all\":true}]"
  assert_true(rejects_policy(policy_text(30L, duplicate_hold)))
  let valid_holds = "[{\"id\":\"H1\",\"reason\":\"litigation\",\"runIds\":[\"run-1\"]},{\"id\":\"H2\",\"reason\":\"audit\",\"from\":\"2026-11-01T00:00:00Z\"}]"
  let parsed = parse_policy(@utf8.encode(policy_text(30L, valid_holds))) catch {
    _ => fail("valid holds must parse")
  }
  assert_eq(parsed.holds.length(), 2)
}

///|
test "purge receipt parsing validates shape and ordering" {
  let policy_digest = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let good = receipt_text(
    "run-1",
    "run-1.jsonl",
    "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
    3L,
    "[1,2,4]",
    120L,
    "2026-12-10T00:00:00Z",
    policy_digest,
    "data-owner",
    "2026-12-01T00:00:00Z",
  )
  let parsed = parse_receipt(good) catch { _ => fail("receipt must parse") }
  assert_eq(parsed.run_id, "run-1")
  assert_eq(parsed.item_count, 3L)
  assert_eq(parsed.bytes, 120L)
  assert_eq(parsed.policy_digest, policy_digest)
  assert_eq(parsed.approved_by, "data-owner")
  assert_eq(format_utc(parsed.deleted_at_ms), "2026-12-10T00:00:00Z")
  assert_eq(format_utc(parsed.approved_at_ms), "2026-12-01T00:00:00Z")
  assert_eq(parsed.seqs.length(), 3)
  let count_mismatch = replace_text(good, "\"itemCount\":3", "\"itemCount\":2")
  assert_true(rejects_receipt(count_mismatch))
  let unsorted = replace_text(good, "[1,2,4]", "[1,4,2]")
  assert_true(rejects_receipt(unsorted))
  let wrong_artifact = replace_text(
    good,
    "\"artifact\":\"run-1.jsonl\"",
    "\"artifact\":\"run-2.jsonl\"",
  )
  assert_true(rejects_receipt(wrong_artifact))
  let unknown = replace_text(
    good,
    "\"approvedBy\":",
    "\"operator\":\"x\",\"approvedBy\":",
  )
  assert_true(rejects_receipt(unknown))
}

///|
test "offline verification accepts a consistent archive chain" {
  let (manifest, artifacts, _, _) = fixture() catch { _ => fail("fixture") }
  let outcome = verify_archive(manifest, artifacts, [], [])
  assert_true(outcome_ok(outcome))
  assert_eq(outcome.succeeded_runs, 2)
  assert_eq(outcome.active_artifacts, 2)
  assert_eq(outcome.events_active, 6L)
  assert_eq(outcome.pending_final, 0L)
  assert_eq(outcome.last_seq, 6L)
  let seqs1 = match outcome.seqs_by_run.get("run-1") {
    Some(value) => value
    None => []
  }
  assert_eq(seqs1.length(), 3)
  assert_eq(seqs1[0], 1L)
  assert_eq(seqs1[2], 4L)
}

///|
test "offline verification detects digest, sequence, and coverage tampering" {
  let (manifest, artifacts, one, two) = fixture() catch { _ => fail("fixture") }
  let bad : Map[String, Bytes] = Map([])
  bad["run-1.jsonl"] = @utf8.encode(replace_text(one, "e2", "e9"))
  bad["run-2.jsonl"] = @utf8.encode(two)
  let outcome = verify_archive(manifest, bad, [], [])
  assert_false(outcome_ok(outcome))
  assert_true(has_error(outcome.errors, "digest mismatch"))
  let missing : Map[String, Bytes] = Map([])
  missing["run-2.jsonl"] = @utf8.encode(two)
  let missing_outcome = verify_archive(manifest, missing, [], [])
  assert_true(has_error(missing_outcome.errors, "artifact is missing"))
  let gap = replace_text(
    manifest_with_digests(
      sha256_hex(@utf8.encode(one)[:]),
      sha256_hex(@utf8.encode(two)[:]),
    ),
    "\"pendingSeq\":[3]",
    "\"pendingSeq\":[]",
  )
  let gap_manifest = parse_manifest(gap) catch { _ => fail("gap manifest") }
  let gap_outcome = verify_archive(gap_manifest, artifacts, [], [])
  assert_true(has_error(gap_outcome.errors, "coverage mismatch"))
  let dup_text = event_line(1L, "e1") +
    "\n" +
    event_line(2L, "e2") +
    "\n" +
    event_line(3L, "e3") +
    "\n"
  let dup_digest = sha256_hex(@utf8.encode(dup_text)[:])
  let dup_manifest_str = $|{
  $|  "format": "moonbridge-audit-archive-manifest/1",
  $|  "database": "moonbridge_test",
  $|  "exportedAt": "2026-12-23T00:00:00Z",
  $|  "runs": [
  $|    {"runId":"run-1","status":"SUCCEEDED","started":"2026-12-01T00:00:00Z","finished":"2026-12-01T00:01:00Z","firstSeq":1,"lastSeq":3,"itemCount":3,"digest":"\{dup_digest}","artifact":"run-1.jsonl","pendingSeq":[]},
  $|    {"runId":"run-2","status":"SUCCEEDED","started":"2026-12-02T00:00:00Z","finished":"2026-12-02T00:01:00Z","firstSeq":3,"lastSeq":3,"itemCount":1,"digest":"\{dup_digest}","artifact":"run-2.jsonl","pendingSeq":[]}
  $|  ]
  $|}
  let dup_manifest = parse_manifest(dup_manifest_str) catch { _ => fail("dup manifest") }
  let single = event_line(3L, "e3") + "\n"
  let dup_artifacts : Map[String, Bytes] = Map([])
  dup_artifacts["run-1.jsonl"] = @utf8.encode(dup_text)
  dup_artifacts["run-2.jsonl"] = @utf8.encode(single)
  let dup_outcome = verify_archive(dup_manifest, dup_artifacts, [], [])
  assert_true(has_error(dup_outcome.errors, "duplicate archived sequence"))
  let dup_eid = event_line(1L, "e1") +
    "\n" +
    event_line(2L, "e1") +
    "\n" +
    event_line(4L, "e4") +
    "\n"
  let dup_eid_digest = sha256_hex(@utf8.encode(dup_eid)[:])
  let eid_manifest = parse_manifest(
    manifest_with_digests(dup_eid_digest, sha256_hex(@utf8.encode(two)[:])),
  ) catch {
    _ => fail("eid manifest")
  }
  let eid_artifacts : Map[String, Bytes] = Map([])
  eid_artifacts["run-1.jsonl"] = @utf8.encode(dup_eid)
  eid_artifacts["run-2.jsonl"] = @utf8.encode(two)
  let eid_outcome = verify_archive(eid_manifest, eid_artifacts, [], [])
  assert_true(has_error(eid_outcome.errors, "eid is duplicated"))
}

///|
test "purged runs are verified through receipts while keeping the chain intact" {
  let (manifest, artifacts, one, _) = fixture() catch { _ => fail("fixture") }
  let digest1 = sha256_hex(@utf8.encode(one)[:])
  let policy_digest = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let receipt = parse_receipt(
    receipt_text(
      "run-1",
      "run-1.jsonl",
      digest1,
      3L,
      "[1,2,4]",
      100L,
      "2026-12-10T00:00:00Z",
      policy_digest,
      "data-owner",
      "2026-12-01T00:00:00Z",
    ),
  ) catch {
    _ => fail("receipt")
  }
  let remaining : Map[String, Bytes] = Map([])
  remaining["run-2.jsonl"] = artifacts["run-2.jsonl"]
  let outcome = verify_archive(manifest, remaining, [receipt], [])
  assert_true(outcome_ok(outcome))
  assert_eq(outcome.purged_artifacts, 1)
  assert_eq(outcome.active_artifacts, 1)
  assert_eq(outcome.events_purged, 3L)
  assert_eq(outcome.events_active, 3L)
  assert_eq(outcome.receipt_details.length(), 1)
  let stale = verify_archive(manifest, artifacts, [receipt], [])
  assert_true(has_error(stale.errors, "purged artifact is still present"))
  let late_receipt = parse_receipt(
    receipt_text(
      "run-1",
      "run-1.jsonl",
      digest1,
      3L,
      "[1,2,4]",
      100L,
      "2026-12-10T00:00:00Z",
      policy_digest,
      "data-owner",
      "2026-12-11T00:00:00Z",
    ),
  ) catch {
    _ => fail("late receipt")
  }
  let late = verify_archive(manifest, remaining, [late_receipt], [])
  assert_true(has_error(late.errors, "approval postdates deletion"))
  let unknown_receipt = parse_receipt(
    receipt_text(
      "run-9",
      "run-9.jsonl",
      digest1,
      3L,
      "[1,2,4]",
      100L,
      "2026-12-10T00:00:00Z",
      policy_digest,
      "data-owner",
      "2026-12-01T00:00:00Z",
    ),
  ) catch {
    _ => fail("unknown receipt")
  }
  let unknown = verify_archive(manifest, remaining, [unknown_receipt], [])
  assert_true(has_error(unknown.errors, "does not match a SUCCEEDED run"))
}

///|
test "retention evaluation honors window, holds, and purged runs" {
  let (manifest, artifacts, one, _) = fixture() catch { _ => fail("fixture") }
  let outcome = verify_archive(manifest, artifacts, [], [])
  let policy = parse_policy(@utf8.encode(policy_text(30L, "[]"))) catch {
    _ => fail("policy")
  }
  let now_ms = try {
    parse_time("2027-01-01T00:00:00Z", "now")
  } catch {
    _ => fail("now")
  }
  let plan = evaluate_retention(manifest, outcome, policy, now_ms)
  assert_eq(plan.expire_count, 1)
  assert_eq(plan.retain_count, 1)
  assert_eq(plan.decisions[0].decision, "EXPIRE")
  assert_eq(plan.decisions[0].reason, "RETENTION_EXPIRED")
  assert_eq(plan.decisions[1].decision, "RETAIN")
  assert_eq(plan.decisions[1].reason, "RETENTION_WINDOW")
  let boundary_ms = try {
    parse_time("2026-12-31T00:01:00Z", "boundary")
  } catch {
    _ => fail("boundary")
  }
  let boundary = evaluate_retention(manifest, outcome, policy, boundary_ms)
  assert_eq(boundary.expire_count, 0)
  let expire_ms = try {
    parse_time("2027-01-03T00:00:00Z", "expire")
  } catch {
    _ => fail("expire")
  }
  let held_policy = parse_policy(
    @utf8.encode(
      policy_text(
        30L,
        "[{\"id\":\"H1\",\"reason\":\"litigation\",\"runIds\":[\"run-1\"]}]",
      ),
    ),
  ) catch {
    _ => fail("held policy")
  }
  let held = evaluate_retention(manifest, outcome, held_policy, expire_ms)
  assert_eq(held.expire_count, 1)
  assert_eq(held.decisions[0].reason, "LEGAL_HOLD")
  match held.decisions[0].hold_id {
    Some(value) => assert_eq(value, "H1")
    None => fail("hold id must be present")
  }
  let window_policy = parse_policy(
    @utf8.encode(
      policy_text(
        30L,
        "[{\"id\":\"H2\",\"reason\":\"audit\",\"from\":\"2026-11-30T00:00:00Z\",\"to\":\"2026-12-01T12:00:00Z\"}]",
      ),
    ),
  ) catch {
    _ => fail("window policy")
  }
  let windowed = evaluate_retention(manifest, outcome, window_policy, expire_ms)
  assert_eq(windowed.decisions[0].reason, "LEGAL_HOLD")
  assert_eq(windowed.decisions[1].decision, "EXPIRE")
  let global_policy = parse_policy(
    @utf8.encode(
      policy_text(30L, "[{\"id\":\"H3\",\"reason\":\"legal\",\"all\":true}]"),
    ),
  ) catch {
    _ => fail("global policy")
  }
  let global = evaluate_retention(manifest, outcome, global_policy, expire_ms)
  assert_eq(global.expire_count, 0)
  let digest1 = sha256_hex(@utf8.encode(one)[:])
  let receipt = parse_receipt(
    receipt_text(
      "run-1",
      "run-1.jsonl",
      digest1,
      3L,
      "[1,2,4]",
      100L,
      "2026-12-10T00:00:00Z",
      "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      "data-owner",
      "2026-12-01T00:00:00Z",
    ),
  ) catch {
    _ => fail("receipt")
  }
  let remaining : Map[String, Bytes] = Map([])
  remaining["run-2.jsonl"] = artifacts["run-2.jsonl"]
  let purged_outcome = verify_archive(manifest, remaining, [receipt], [])
  let purged_plan = evaluate_retention(manifest, purged_outcome, policy, expire_ms)
  assert_eq(purged_plan.expire_count, 1)
  assert_eq(purged_plan.decisions[0].decision, "PURGED")
  assert_eq(purged_plan.decisions[0].reason, "ALREADY_PURGED")
  assert_eq(purged_plan.decisions[1].decision, "EXPIRE")
}

///|
test "empty archived runs stay retained without an artifact" {
  let empty_digest = sha256_empty()
  let text = $|{
  $|  "format": "moonbridge-audit-archive-manifest/1",
  $|  "database": "moonbridge_test",
  $|  "exportedAt": "2026-12-23T00:00:00Z",
  $|  "runs": [
  $|    {"runId":"empty-run","status":"SUCCEEDED","started":"2026-12-01T00:00:00Z","finished":"2026-12-01T00:01:00Z","firstSeq":null,"lastSeq":0,"itemCount":0,"digest":"\{empty_digest}","artifact":"","pendingSeq":[]}
  $|  ]
  $|}
  let manifest = parse_manifest(text) catch { _ => fail("empty manifest") }
  let outcome = verify_archive(manifest, Map([]), [], [])
  assert_true(outcome_ok(outcome))
  assert_eq(outcome.empty_runs, 1)
  let policy = parse_policy(@utf8.encode(policy_text(1L, "[]"))) catch {
    _ => fail("policy")
  }
  let now_ms = try {
    parse_time("2030-01-01T00:00:00Z", "now")
  } catch {
    _ => fail("now")
  }
  let plan = evaluate_retention(manifest, outcome, policy, now_ms)
  assert_eq(plan.expire_count, 0)
  assert_eq(plan.decisions[0].reason, "EMPTY_RUN")
}

///|
async test "purge command is dry-run by default and writes verifiable receipts" {
  let dir = @fs.tmpdir(prefix="audit-verify-test-")
  let (_, _, one, two) = fixture() catch { _ => fail("fixture") }
  let manifest_path = dir + "/manifest.json"
  let policy_path = dir + "/policy.json"
  let digest1 = sha256_hex(@utf8.encode(one)[:])
  let digest2 = sha256_hex(@utf8.encode(two)[:])
  @fs.write_text(manifest_path, manifest_with_digests(digest1, digest2))
  @fs.write_text(policy_path, policy_text(30L, "[]"))
  @fs.write_text(dir + "/run-1.jsonl", one)
  @fs.write_text(dir + "/run-2.jsonl", two)
  let now = "2027-01-01T00:00:00Z"
  let verify_code = run_verify(["audit-verify", "verify", manifest_path, dir])
  assert_eq(verify_code, 0)
  let plan_code = run_retention_plan(
    ["audit-verify", "retention-plan", manifest_path, policy_path, dir, "--now", now],
  )
  assert_eq(plan_code, 0)
  let dry_code = run_purge(
    ["audit-verify", "purge", manifest_path, policy_path, dir, "--now", now],
  )
  assert_eq(dry_code, 0)
  assert_true(@fs.exists(dir + "/run-1.jsonl"))
  assert_false(@fs.exists(dir + "/purge-run-1.json"))
  let apply_code = run_purge(
    ["audit-verify", "purge", manifest_path, policy_path, dir, "--now", now, "--apply"],
  )
  assert_eq(apply_code, 0)
  assert_false(@fs.exists(dir + "/run-1.jsonl"))
  assert_true(@fs.exists(dir + "/purge-run-1.json"))
  assert_true(@fs.exists(dir + "/run-2.jsonl"))
  assert_false(@fs.exists(dir + "/purge-run-1.jsonl.deleting"))
  let scan = scan_archive(dir)
  assert_eq(scan.pre_errors.length(), 0)
  assert_eq(scan.receipts.length(), 1)
  let manifest = parse_manifest(manifest_with_digests(digest1, digest2)) catch {
    _ => fail("manifest")
  }
  let outcome = verify_archive(manifest, scan.artifacts, scan.receipts, scan.pre_errors)
  assert_true(outcome_ok(outcome))
  assert_eq(outcome.purged_artifacts, 1)
  assert_eq(outcome.active_artifacts, 1)
  let verify_after = run_verify(["audit-verify", "verify", manifest_path, dir])
  assert_eq(verify_after, 0)
  let purge_again = run_purge(
    ["audit-verify", "purge", manifest_path, policy_path, dir, "--now", now, "--apply"],
  )
  assert_eq(purge_again, 0)
  @fs.write_text(dir + "/run-2.jsonl", replace_text(two, "e6", "e9"))
  let verify_bad = run_verify(["audit-verify", "verify", manifest_path, dir])
  assert_eq(verify_bad, 1)
  let purge_bad = run_purge(
    ["audit-verify", "purge", manifest_path, policy_path, dir, "--now", now, "--apply"],
  )
  assert_eq(purge_bad, 1)
  @fs.remove(dir, recursive=true, allow_missing=true)
}
