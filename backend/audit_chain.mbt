///|
/// Tamper-evident hash chain for the native audit event log.
///
/// Events remain append-only in `bridge.events`. The Worker seals committed
/// rows into `bridge.audit_chain_entries` ordered by `chain_seq`, where each
/// entry hash covers the canonical event record and the previous entry hash.
/// Verification replays the sealed chain against the current event rows, so
/// edits or deletions made after sealing fail closed. Like any local chain,
/// this detects tampering but does not stop an administrator from rewriting
/// both the event rows and the chain; pair it with offline archive verification
/// and write-once/offsite storage.
const AUDIT_EVENT_PROJECTION : String =
  #|jsonb_build_object(
  #|  'seq', e.seq::text,
  #|  'eid', e.eid::text,
  #|  'at', to_char(e.at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
  #|  'actor', e.actor,
  #|  'ref', e.ref,
  #|  'action', e.action,
  #|  'details', e.details::text
  #|)

///|
/// Compute the canonical chain hash for one event record and previous hash.
fn audit_chain_hash(prev_hash : String, event : Json) -> String raise {
  let payload : Json = {
    "prevHash": prev_hash,
    "seq": s(event, "seq"),
    "eid": s(event, "eid"),
    "at": s(event, "at"),
    "actor": s(event, "actor"),
    "ref": s(event, "ref"),
    "action": s(event, "action"),
    "details": s(event, "details"),
  }
  let canonical = match @kernel.canonicalize_jcs(payload) {
    Ok(value) => value
    Err(_) => raise Reject(500, "AUDIT_CHAIN_HASH_FAILED")
  }
  @kernel.sha256_hex(@utf8.encode(canonical)[:])
}

///|
/// Pure chain extension used by the Worker sealing transaction. `next_seq` is
/// the chain sequence assigned to the first event (1-based, contiguous).
fn audit_chain_extend(
  next_seq : Int32,
  prev_hash : String,
  events : Array[Json],
) -> Json raise {
  let records : Array[Json] = []
  let mut seq = next_seq
  let mut prev = prev_hash
  for event in events {
    let entry_hash = audit_chain_hash(prev, event)
    records.push({
      "chainSeq": seq.to_string(),
      "eventSeq": s(event, "seq"),
      "eventEid": s(event, "eid"),
      "prevHash": prev,
      "entryHash": entry_hash,
    })
    prev = entry_hash
    seq += 1
  }
  {
    "records": Json::array(records),
    "entries": seq - 1,
    "lastHash": prev,
  }
}

///|
/// Pure replay of one batch of joined chain entries and current event rows.
/// Returns the first integrity error and the last verified hash so callers can
/// continue across batches without trusting the database state alone.
fn audit_chain_replay(
  rows : Array[Json],
  start_seq~ : Int32 = 1,
  prev_hash~ : String = "",
) -> Json {
  let mut prev = prev_hash
  let mut seq = start_seq
  let mut checked = 0
  let mut error = ""
  let mut failed = ""
  for row in rows {
    let chain_seq = s(row, "chainSeq")
    if chain_seq != seq.to_string() {
      error = "AUDIT_CHAIN_SEQUENCE"
      failed = chain_seq
    } else if s(row, "prevHash") != prev {
      error = "AUDIT_CHAIN_PREVIOUS_HASH"
      failed = chain_seq
    } else if get(row, "event") == @json.null {
      error = "AUDIT_EVENT_MISSING"
      failed = chain_seq
    } else {
      let recomputed = audit_chain_hash(prev, get(row, "event")) catch {
        _ => ""
      }
      if recomputed.is_empty() || recomputed != s(row, "entryHash") {
        error = "AUDIT_ENTRY_TAMPERED"
        failed = chain_seq
      } else {
        prev = s(row, "entryHash")
        seq += 1
        checked += 1
      }
    }
    if !error.is_empty() {
      break
    }
  }
  ({
    "ok": error.is_empty(),
    "checked": checked,
    "nextSeq": seq.to_string(),
    "lastHash": prev,
    "error": error,
    "failedChainSeq": failed,
  } : Json)
}

///|
/// Seal one bounded batch of committed events into the hash chain. The state
/// row is locked for the duration of the short transaction so concurrent
/// Workers cannot assign the same chain sequence.
fn seal_audit_chain_batch(max_batch~ : Int32 = 500) -> Json raise {
  check(max_batch > 0 && max_batch <= 1000, 422, "AUDIT_CHAIN_BATCH_INVALID")
  transaction(() => {
    let state = db(
      "select to_jsonb(s) from bridge.audit_chain_state s where id=true for update",
    )
    check(state != @json.null, 503, "AUDIT_CHAIN_UNAVAILABLE")
    let entries_before = n(state, "entries")
    let previous = s(state, "last_hash")
    let rows = arr(
      db(
        "select coalesce(jsonb_agg(x order by seq_num),'[]'::jsonb) from (select e.seq as seq_num," +
        AUDIT_EVENT_PROJECTION +
        " as x from bridge.events e where not exists(select 1 from bridge.audit_chain_entries c where c.event_seq=e.seq) order by e.seq limit ($1::jsonb->>'limit')::int) s",
        args={ "limit": max_batch },
      ),
    )
    let extended = audit_chain_extend(entries_before + 1, previous, rows)
    let records = arr(get(extended, "records"))
    if !records.is_empty() {
      ignore(
        db(
          "insert into bridge.audit_chain_entries(chain_seq,event_seq,event_eid,prev_hash,entry_hash) select (value->>'chainSeq')::bigint,(value->>'eventSeq')::bigint,(value->>'eventEid')::uuid,value->>'prevHash',value->>'entryHash' from jsonb_array_elements($1::jsonb->'records') as e(value)",
          args={ "records": Json::array(records) },
        ),
      )
      ignore(
        db(
          "update bridge.audit_chain_state set entries=($1::jsonb->>'entries')::bigint,last_hash=$1::jsonb->>'last' where id=true",
          args={
            "entries": n(extended, "entries").to_string(),
            "last": s(extended, "lastHash"),
          },
        ),
      )
    }
    {
      "sealed": records.length(),
      "entries": n(extended, "entries"),
      "lastHash": s(extended, "lastHash"),
    }
  })
}

///|
/// Verify the sealed chain against current event rows and the chain state.
/// Unsealed events are counted and reported; `verify` covers the sealed chain,
/// while `complete` requires that no unsealed tail remains.
fn verify_audit_chain() -> Json raise {
  let mut cursor = 0
  let mut checked = 0
  let mut prev = ""
  let mut error = ""
  let mut failed = ""
  let mut events = 0
  let mut unsealed = 0
  let mut consistent = false
  let mut rounds = 0
  while error.is_empty() && !consistent && rounds < 1000 {
    rounds += 1
    while error.is_empty() {
      let rows = arr(
        db(
          "select coalesce(jsonb_agg(jsonb_build_object('chainSeq',c.chain_seq::text,'prevHash',c.prev_hash,'entryHash',c.entry_hash,'event',case when e.eid is null then null::jsonb else " +
          AUDIT_EVENT_PROJECTION +
          " end) order by c.chain_seq),'[]'::jsonb) from (select chain_seq,prev_hash,entry_hash,event_eid from bridge.audit_chain_entries where chain_seq > ($1::jsonb->>'cursor')::bigint order by chain_seq limit 1000) c left join bridge.events e on e.eid=c.event_eid",
          args={ "cursor": cursor.to_string() },
        ),
      )
      if rows.is_empty() {
        break
      }
      let replay = audit_chain_replay(rows, start_seq=checked + 1, prev_hash=prev)
      checked += n(replay, "checked")
      prev = s(replay, "lastHash")
      error = s(replay, "error")
      failed = s(replay, "failedChainSeq")
      cursor = checked
    }
    if !error.is_empty() {
      break
    }
    let snapshot = db(
      "select jsonb_build_object('stateEntries',s.entries,'stateHash',s.last_hash,'entries',(select count(*) from bridge.audit_chain_entries),'events',(select count(*) from bridge.events),'unsealed',(select count(*) from bridge.events e where not exists(select 1 from bridge.audit_chain_entries c where c.event_seq=e.seq))) from bridge.audit_chain_state s where s.id=true",
    )
    check(snapshot != @json.null, 503, "AUDIT_CHAIN_UNAVAILABLE")
    let state_entries = n(snapshot, "stateEntries")
    let state_hash = s(snapshot, "stateHash")
    let actual_entries = n(snapshot, "entries")
    events = n(snapshot, "events")
    unsealed = n(snapshot, "unsealed")
    if actual_entries != state_entries || actual_entries < checked {
      error = "AUDIT_CHAIN_STATE_MISMATCH"
    } else if actual_entries > checked {
      continue
    } else if state_hash != prev {
      error = "AUDIT_CHAIN_STATE_HASH"
    } else if checked + unsealed != events {
      error = "AUDIT_CHAIN_EVENT_COUNT"
    } else {
      consistent = true
    }
  }
  if error.is_empty() && !consistent {
    error = "AUDIT_CHAIN_STATE_MISMATCH"
  }
  let ok = error.is_empty()
  ({
    "format": "moonbridge-audit-chain-report/1",
    "verify": if ok { "PASS" } else { "FAIL" },
    "entries": checked,
    "checked": checked,
    "events": events,
    "unsealed": unsealed,
    "lastHash": prev,
    "error": error,
    "failedChainSeq": failed,
    "complete": ok && unsealed == 0,
  } : Json)
}

///|
/// `GET /api/v1/audit/integrity`: read-only authorization + chain verification.
/// The verification attempt is audited as a normal event, so it appears in the
/// unsealed tail until the Worker seals it.
fn audit_chain_integrity(a : Json) -> Json raise {
  console_only(a)
  need(a, "audit")
  let report = verify_audit_chain()
  event(
    s(a, "subject"),
    "audit",
    "audit.chain.verify",
    details={
      "verify": s(report, "verify"),
      "entries": n(report, "entries"),
      "unsealed": n(report, "unsealed"),
      "error": s(report, "error"),
    },
  )
  report
}
