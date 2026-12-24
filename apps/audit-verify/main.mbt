///|
/// CLI for offline verification, retention planning, and expiry purging of
/// exported audit archive artifacts. Every command fails closed: malformed
/// inputs, failed verification, missing policy approval, or unexpected archive
/// files never proceed to deletion.

///|
struct ArchiveScan {
  artifacts : Map[String, Bytes]
  receipts : Array[PurgeReceipt]
  pre_errors : Array[String]
}

///|
fn failure_report(command : String, errors : Array[String]) -> Json {
  let report : Json = {
    "format": "moonbridge-audit-verify-report/1",
    "command": command,
    "verify": "FAIL",
    "errors": Json(errors),
  }
  report
}

///|
fn failure_json(command : String, message : String) -> Json {
  failure_report(command, [message])
}

///|
fn int_json(value : Int64) -> Json {
  Json::number(value.to_double(), repr=value.to_string())
}

///|
fn decision_json(decision : RetentionDecision) -> Json {
  let finished = match decision.run.finished_ms {
    Some(value) => format_utc(value)
    None => ""
  }
  let hold_id : Json = match decision.hold_id {
    Some(value) => Json(value)
    None => @json.null
  }
  let hold_reason : Json = match decision.hold_reason {
    Some(value) => Json(value)
    None => @json.null
  }
  let item : Json = {
    "runId": decision.run.run_id,
    "artifact": decision.run.artifact,
    "digest": decision.run.digest,
    "itemCount": int_json(decision.run.item_count),
    "finished": finished,
    "decision": decision.decision,
    "reason": decision.reason,
    "holdId": hold_id,
    "holdReason": hold_reason,
  }
  item
}

///|
fn receipt_json(receipt : PurgeReceipt) -> Json {
  let item : Json = {
    "runId": receipt.run_id,
    "artifact": receipt.artifact,
    "digest": receipt.digest,
    "itemCount": int_json(receipt.item_count),
    "bytes": int_json(receipt.bytes),
    "deletedAt": format_utc(receipt.deleted_at_ms),
    "approvedBy": receipt.approved_by,
    "approvedAt": format_utc(receipt.approved_at_ms),
    "policyDigest": receipt.policy_digest,
  }
  item
}

///|
fn verify_report(
  command : String,
  manifest : ArchiveManifest,
  outcome : VerifyOutcome,
) -> Json {
  let ok = outcome_ok(outcome)
  let runs : Json = {
    "succeeded": outcome.succeeded_runs,
    "failed": outcome.failed_runs,
    "running": outcome.running_runs,
    "activeArtifacts": outcome.active_artifacts,
    "purgedArtifacts": outcome.purged_artifacts,
    "emptyRuns": outcome.empty_runs,
    "eventsActive": int_json(outcome.events_active),
    "eventsPurged": int_json(outcome.events_purged),
    "pending": int_json(outcome.pending_final),
    "lastSeq": int_json(outcome.last_seq),
    "receipts": outcome.receipts,
  }
  let report : Json = {
    "format": "moonbridge-audit-verify-report/1",
    "command": command,
    "verify": if ok { "PASS" } else { "FAIL" },
    "database": manifest.database,
    "exportedAt": format_utc(manifest.exported_at_ms),
    "runs": runs,
    "purgeReceipts": Json::array(outcome.receipt_details.map(receipt_json)),
    "errors": Json(outcome.errors),
  }
  report
}

///|
fn retention_report(
  command : String,
  manifest : ArchiveManifest,
  policy : RetentionPolicy,
  plan : RetentionPlan,
  now_ms : Int64,
) -> Json {
  let report : Json = {
    "format": "moonbridge-audit-verify-report/1",
    "command": command,
    "verify": "PASS",
    "database": manifest.database,
    "exportedAt": format_utc(manifest.exported_at_ms),
    "now": format_utc(now_ms),
    "retentionDays": int_json(policy.retention_days),
    "cutoff": format_utc(plan.cutoff_ms),
    "approvedBy": policy.approved_by,
    "approvedAt": format_utc(policy.approved_at_ms),
    "policyDigest": policy.digest,
    "expire": plan.expire_count,
    "retain": plan.retain_count,
    "decisions": Json::array(plan.decisions.map(decision_json)),
  }
  report
}

///|
async fn scan_archive(directory : String) -> ArchiveScan {
  let artifacts : Map[String, Bytes] = Map([])
  let receipts : Array[PurgeReceipt] = []
  let pre_errors : Array[String] = []
  let kind = try {
    @fs.kind(directory, follow_symlink=false)
  } catch {
    _ => Unknown
  }
  if !(kind is Directory) {
    pre_errors.push("archive directory is not a directory: " + directory)
    return { artifacts, receipts, pre_errors }
  }
  let names : Array[String] = try {
    @fs.readdir(directory, sort=true)
  } catch {
    _ => {
      pre_errors.push("archive directory could not be listed")
      []
    }
  }
  for name in names {
    let path = directory + "/" + name
    if name.has_suffix(".jsonl") {
      let entry_kind = try {
        @fs.kind(path, follow_symlink=false)
      } catch {
        _ => Unknown
      }
      if entry_kind is Regular {
        let data : Bytes? = try {
          Some(@fs.read_binary(path))
        } catch {
          _ => None
        }
        match data {
          Some(bytes) => artifacts[name] = bytes
          None => pre_errors.push("artifact could not be read: " + name)
        }
      } else {
        pre_errors.push("archive entry is not a regular file: " + name)
      }
    } else if is_receipt_file_name(name) {
      let entry_kind = try {
        @fs.kind(path, follow_symlink=false)
      } catch {
        _ => Unknown
      }
      if entry_kind is Regular {
        let text : String? = try {
          Some(@fs.read_text(path))
        } catch {
          _ => None
        }
        match text {
          Some(content) => {
            let parsed : PurgeReceipt? = try {
              Some(parse_receipt(content))
            } catch {
              ArchiveRejected(message) => {
                pre_errors.push("receipt " + name + " is invalid: " + message)
                None
              }
            }
            match parsed {
              Some(receipt) => {
                if receipt_file_name(receipt.run_id) != name {
                  pre_errors.push("receipt file name does not match run id: " + name)
                } else {
                  receipts.push(receipt)
                }
              }
              None => ()
            }
          }
          None => pre_errors.push("receipt could not be read: " + name)
        }
      } else {
        pre_errors.push("archive entry is not a regular file: " + name)
      }
    } else if name.has_suffix(".tmp") || name.has_suffix(".deleting") {
      pre_errors.push("leftover temporary archive file: " + name)
    }
  }
  { artifacts, receipts, pre_errors }
}

///|
async fn load_manifest_text(path : String) -> String? {
  try {
    Some(@fs.read_text(path))
  } catch {
    _ => None
  }
}

///|
async fn load_policy_bytes(path : String) -> Bytes? {
  try {
    Some(@fs.read_binary(path))
  } catch {
    _ => None
  }
}

///|
async fn run_verify(args : Array[String]) -> Int32 {
  if args.length() != 4 {
    println(failure_json("verify", "usage: audit-verify verify <manifest.json> <archiveDir>").stringify())
    return 1
  }
  let manifest_text = match load_manifest_text(args[2]) {
    Some(text) => text
    None => {
      println(failure_json("verify", "manifest file could not be read").stringify())
      return 1
    }
  }
  let manifest : ArchiveManifest = try {
    parse_manifest(manifest_text)
  } catch {
    ArchiveRejected(message) => {
      println(failure_json("verify", message).stringify())
      return 1
    }
  }
  let scan = scan_archive(args[3])
  let outcome = verify_archive(manifest, scan.artifacts, scan.receipts, scan.pre_errors)
  println(verify_report("verify", manifest, outcome).stringify())
  if outcome_ok(outcome) {
    0
  } else {
    1
  }
}

///|
async fn run_retention_plan(args : Array[String]) -> Int32 {
  if args.length() != 7 || args[5] != "--now" {
    println(
      failure_json(
        "retention-plan",
        "usage: audit-verify retention-plan <manifest.json> <policy.json> <archiveDir> --now <RFC3339>",
      ).stringify(),
    )
    return 1
  }
  let manifest_text = match load_manifest_text(args[2]) {
    Some(text) => text
    None => {
      println(failure_json("retention-plan", "manifest file could not be read").stringify())
      return 1
    }
  }
  let manifest : ArchiveManifest = try {
    parse_manifest(manifest_text)
  } catch {
    ArchiveRejected(message) => {
      println(failure_json("retention-plan", message).stringify())
      return 1
    }
  }
  let policy_bytes = match load_policy_bytes(args[3]) {
    Some(bytes) => bytes
    None => {
      println(failure_json("retention-plan", "policy file could not be read").stringify())
      return 1
    }
  }
  let policy : RetentionPolicy = try {
    parse_policy(policy_bytes)
  } catch {
    ArchiveRejected(message) => {
      println(failure_json("retention-plan", message).stringify())
      return 1
    }
  }
  let now_ms : Int64 = try {
    parse_time(args[6], "--now")
  } catch {
    ArchiveRejected(message) => {
      println(failure_json("retention-plan", message).stringify())
      return 1
    }
  }
  let scan = scan_archive(args[4])
  let outcome = verify_archive(manifest, scan.artifacts, scan.receipts, scan.pre_errors)
  if !outcome_ok(outcome) {
    println(verify_report("retention-plan", manifest, outcome).stringify())
    return 1
  }
  let plan = evaluate_retention(manifest, outcome, policy, now_ms)
  println(retention_report("retention-plan", manifest, policy, plan, now_ms).stringify())
  0
}

///|
async fn run_purge(args : Array[String]) -> Int32 {
  let valid_shape = (args.length() == 7 && args[5] == "--now") ||
    (args.length() == 8 && args[5] == "--now" && args[7] == "--apply")
  if !valid_shape {
    println(
      failure_json(
        "purge",
        "usage: audit-verify purge <manifest.json> <policy.json> <archiveDir> --now <RFC3339> [--apply]",
      ).stringify(),
    )
    return 1
  }
  let apply = args.length() == 8
  let manifest_text = match load_manifest_text(args[2]) {
    Some(text) => text
    None => {
      println(failure_json("purge", "manifest file could not be read").stringify())
      return 1
    }
  }
  let manifest : ArchiveManifest = try {
    parse_manifest(manifest_text)
  } catch {
    ArchiveRejected(message) => {
      println(failure_json("purge", message).stringify())
      return 1
    }
  }
  let policy_bytes = match load_policy_bytes(args[3]) {
    Some(bytes) => bytes
    None => {
      println(failure_json("purge", "policy file could not be read").stringify())
      return 1
    }
  }
  let policy : RetentionPolicy = try {
    parse_policy(policy_bytes)
  } catch {
    ArchiveRejected(message) => {
      println(failure_json("purge", message).stringify())
      return 1
    }
  }
  let now_ms : Int64 = try {
    parse_time(args[6], "--now")
  } catch {
    ArchiveRejected(message) => {
      println(failure_json("purge", message).stringify())
      return 1
    }
  }
  let directory = args[4]
  let scan = scan_archive(directory)
  let outcome = verify_archive(manifest, scan.artifacts, scan.receipts, scan.pre_errors)
  if !outcome_ok(outcome) {
    println(verify_report("purge", manifest, outcome).stringify())
    return 1
  }
  let plan = evaluate_retention(manifest, outcome, policy, now_ms)
  let deleted : Array[Json] = []
  let purge_errors : Array[String] = []
  if apply {
    for decision in plan.decisions {
      if decision.decision != "EXPIRE" {
        continue
      }
      let run = decision.run
      let artifact_path = directory + "/" + run.artifact
      let temp_path = directory + "/purge-" + run.run_id + ".jsonl.deleting"
      let receipt_name = receipt_file_name(run.run_id)
      let receipt_path = directory + "/" + receipt_name
      let temp_receipt_path = receipt_path + ".tmp"
      let bytes = try {
        Some(@fs.read_binary(artifact_path))
      } catch {
        _ => None
      }
      match bytes {
        None => {
          purge_errors.push("artifact could not be re-read before purge: " + run.run_id)
          continue
        }
        Some(data) => {
          if sha256_hex(data[:]) != run.digest {
            purge_errors.push("artifact changed before purge: " + run.run_id)
            continue
          }
          let seqs = match outcome.seqs_by_run.get(run.run_id) {
            Some(value) => value
            None => []
          }
          let renamed = try {
            @fs.rename(artifact_path, temp_path, replace=false)
            true
          } catch {
            _ => false
          }
          if !renamed {
            purge_errors.push("artifact could not be moved for purge: " + run.run_id)
            continue
          }
          let receipt_document : Json = {
            "format": "moonbridge-audit-purge-receipt/1",
            "runId": run.run_id,
            "artifact": run.artifact,
            "digest": run.digest,
            "itemCount": int_json(run.item_count),
            "seqs": Json::array(seqs.map(int_json)),
            "bytes": int_json(data.length().to_int64()),
            "deletedAt": format_utc(now_ms),
            "policyDigest": policy.digest,
            "approvedBy": policy.approved_by,
            "approvedAt": format_utc(policy.approved_at_ms),
          }
          let receipt_text = receipt_document.stringify() + "\n"
          let written = try {
            @fs.write_binary(
              temp_receipt_path,
              @utf8.encode(receipt_text)[:],
              create_mode=@fs.CreateNew,
              permission=384,
            )
            @fs.rename(temp_receipt_path, receipt_path, replace=false)
            true
          } catch {
            _ => false
          }
          if !written {
            let restored = try {
              @fs.rename(temp_path, artifact_path, replace=false)
              true
            } catch {
              _ => false
            }
            if restored {
              purge_errors.push("purge receipt could not be written for run " + run.run_id)
            } else {
              purge_errors.push("purge receipt could not be written and artifact restore failed for run " + run.run_id)
            }
            continue
          }
          try {
            @fs.remove(temp_path)
          } catch {
            _ => purge_errors.push("purged artifact temporary file could not be removed: " + run.run_id)
          }
          let entry : Json = {
            "runId": run.run_id,
            "artifact": run.artifact,
            "digest": run.digest,
            "bytes": int_json(data.length().to_int64()),
            "deletedAt": format_utc(now_ms),
            "receipt": receipt_name,
          }
          deleted.push(entry)
        }
      }
    }
  }
  let errors : Array[String] = purge_errors
  let report : Json = {
    "format": "moonbridge-audit-verify-report/1",
    "command": "purge",
    "verify": "PASS",
    "database": manifest.database,
    "exportedAt": format_utc(manifest.exported_at_ms),
    "now": format_utc(now_ms),
    "retentionDays": int_json(policy.retention_days),
    "cutoff": format_utc(plan.cutoff_ms),
    "approvedBy": policy.approved_by,
    "approvedAt": format_utc(policy.approved_at_ms),
    "policyDigest": policy.digest,
    "expire": plan.expire_count,
    "retain": plan.retain_count,
    "decisions": Json::array(plan.decisions.map(decision_json)),
    "applied": apply,
    "deleted": Json::array(deleted),
    "errors": Json(errors),
  }
  println(report.stringify())
  if purge_errors.length() > 0 {
    1
  } else {
    0
  }
}

///|
async fn main {
  let args = @env.args()
  let code = if args.length() < 2 {
    println(
      failure_json(
        "usage",
        "usage: audit-verify <verify|retention-plan|purge> ...",
      ).stringify(),
    )
    1
  } else {
    match args[1] {
      "verify" => run_verify(args)
      "retention-plan" => run_retention_plan(args)
      "purge" => run_purge(args)
      _ =>
        {
          println(
            failure_json(
              "usage",
              "usage: audit-verify <verify|retention-plan|purge> ...",
            ).stringify(),
          )
          1
        }
    }
  }
  @env.exit(code)
}
