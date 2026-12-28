///|
/// Automated PostgreSQL backup/restore drill CLI.
///
/// The drill only creates and drops randomly named scratch databases on a
/// loopback test cluster. Every failure path still attempts cleanup and prints
/// a single JSON report with secrets redacted; production clusters are refused
/// by the loopback host guard.

///|
async fn run_step(
  options : DrillOptions,
  step : StepSpec,
) -> String raise DrillError {
  if options.root.is_empty() {
    raise DrillRejected("DRILL_ROOT_INVALID")
  }
  let timeout_ms = options.step_timeout_seconds * 1000
  let outcome = @async.with_timeout_opt(timeout_ms, () => {
    @process.run(
      step.program,
      step.args[:],
      extra_env=step.env,
      inherit_env=true,
      stdin=Empty,
      stdout=Collect,
      stderr=Collect,
      cwd=options.root,
    )
  }) catch {
    _ => raise DrillRejected("DRILL_COMMAND_FAILED: " + step.id)
  }
  match outcome {
    None => raise DrillRejected("DRILL_STEP_TIMEOUT: " + step.id)
    Some(result) => {
      let stdout = result.stdout_text() catch {
        _ => raise DrillRejected("DRILL_OUTPUT_INVALID: " + step.id)
      }
      let stderr = result.stderr_text() catch { _ => "" }
      if result.exit_code != 0 {
        let detail = sanitize_detail(
          stdout + " " + stderr,
          known_secret_values(),
        )
        let suffix = if detail.is_empty() { "" } else { ": " + detail }
        raise DrillRejected(
          "DRILL_STEP_FAILED: " +
          step.id +
          " exit " +
          result.exit_code.to_string() +
          suffix,
        )
      }
      stdout
    }
  }
}

///|
async fn preflight(options : DrillOptions) -> Int32 raise DrillError {
  let host = @env.get_env_var("PGHOST").unwrap_or("")
  if !valid_loopback_host(host) {
    raise DrillRejected("DRILL_HOST_NOT_LOOPBACK")
  }
  let root_kind = @fs.kind(options.root, follow_symlink=false) catch {
    _ => Unknown
  }
  if !(root_kind is Directory) {
    raise DrillRejected("DRILL_ROOT_INVALID")
  }
  let migrations_dir = join_path(options.root, "migrations")
  let migrations_kind = @fs.kind(migrations_dir, follow_symlink=false) catch {
    _ => Unknown
  }
  if !(migrations_kind is Directory) {
    raise DrillRejected("DRILL_MIGRATIONS_MISSING")
  }
  let names = @fs.readdir(migrations_dir, sort=true) catch {
    _ => raise DrillRejected("DRILL_MIGRATIONS_UNREADABLE")
  }
  let versions : Array[Int32] = []
  for name in names {
    if !name.has_suffix(".sql") {
      continue
    }
    let path = join_path(migrations_dir, name)
    let entry_kind = @fs.kind(path, follow_symlink=false) catch {
      _ => Unknown
    }
    if entry_kind is Regular {
      let raw = @fs.read_binary(path) catch {
        _ => raise DrillRejected("DRILL_MIGRATIONS_UNREADABLE")
      }
      let content = @utf8.decode(raw) catch {
        _ => raise DrillRejected("DRILL_MIGRATIONS_UNREADABLE")
      }
      for version in migration_versions_from_content(name, content) {
        versions.push(version)
      }
    }
  }
  let total = validate_migration_inventory(versions)
  let migrate_kind = @fs.kind(
    join_path(options.root, options.migrate),
    follow_symlink=false,
  ) catch {
    _ => Unknown
  }
  if !(migrate_kind is Regular) {
    raise DrillRejected("DRILL_MIGRATE_INVALID")
  }
  let enroll_kind = @fs.kind(
    join_path(options.root, options.enroll),
    follow_symlink=false,
  ) catch {
    _ => Unknown
  }
  if !(enroll_kind is Regular) {
    raise DrillRejected("DRILL_ENROLL_INVALID")
  }
  total
}

///|
async fn run_cleanup_steps(
  options : DrillOptions,
  source : String,
  restored : String,
) -> Array[String] {
  let errors : Array[String] = []
  for step in cleanup_steps(source, restored) {
    ignore(run_step(options, step)) catch {
      DrillRejected(message) => errors.push(message)
    }
  }
  errors
}

///|
async fn run_drill(args : Array[String]) -> Int32 {
  let started = @env.now()
  let options = parse_args(args) catch {
    DrillRejected(message) => {
      let detail = sanitize_detail(message, known_secret_values())
      println(
        failure_report("preflight", [detail], [], @env.now() - started).stringify(),
      )
      return 1
    }
  }
  if options.help {
    println(USAGE)
    return 0
  }
  let mut stage = "preflight"
  let mut source = ""
  let mut restored = ""
  let mut workdir : String? = None
  let mut drop_attempted = false
  let mut total_migrations = 0
  let mut initial_applied = 0
  let mut repeat_applied = 0
  let mut backup_sha256 = ""
  let mut backup_bytes = 0L
  let mut restore_ms : UInt64 = 0UL
  let mut restored_counts : RestoredCounts? = None
  let outcome : Result[Unit, String] = try {
    total_migrations = preflight(options)
    let seed = random_seed()
    let names = probe_database_names(seed)
    source = names.0
    restored = names.1
    let directory = @fs.tmpdir(prefix="moonbridge-backup-drill-") catch {
      _ => raise DrillRejected("DRILL_WORKDIR_FAILED")
    }
    workdir = Some(directory)
    let dump_path = join_path(directory, "drill.dump")
    for step in plan_steps(options, source, restored, dump_path) {
      stage = step.id
      if step.id == "create_source" || step.id == "create_restored" {
        drop_attempted = true
      }
      let step_started = @env.now()
      let stdout = run_step(options, step)
      if step.id == "migrate_source_initial" {
        initial_applied = interpret_migrate_output(
          stdout, source, total_migrations, false,
        )
      } else if step.id == "migrate_source_repeat" {
        repeat_applied = interpret_migrate_output(
          stdout, source, total_migrations, true,
        )
      } else if step.id == "backup" {
        let bytes = @fs.read_binary(dump_path) catch {
          _ => raise DrillRejected("DRILL_BACKUP_UNREADABLE")
        }
        let info = inspect_backup(bytes)
        backup_sha256 = info.sha256
        backup_bytes = info.bytes
      } else if step.id == "restore" {
        restore_ms = @env.now() - step_started
      } else if step.id == "verify_restore" {
        let counts = interpret_restore_check(stdout, total_migrations)
        restored_counts = Some(counts)
      }
    }
    Ok(())
  } catch {
    DrillRejected(message) =>
      Err(sanitize_detail(message, known_secret_values()))
  }
  if outcome is Ok(_) {
    stage = "cleanup"
  }
  let cleanup_errors : Array[String] = if drop_attempted {
    run_cleanup_steps(options, source, restored)
  } else {
    []
  }
  match workdir {
    Some(directory) =>
      @fs.remove(directory, recursive=true, allow_missing=true) catch {
        _ => cleanup_errors.push("DRILL_CLEANUP_FAILED: workdir")
      }
    None => ()
  }
  let duration_ms = @env.now() - started
  let passed = outcome is Ok(_) && cleanup_errors.is_empty()
  let report = if passed {
    match restored_counts {
      Some(counts) =>
        success_report(
          total_migrations, initial_applied, repeat_applied, backup_sha256, backup_bytes,
          restore_ms, counts, duration_ms,
        )
      None =>
        failure_report(
          stage,
          ["DRILL_RESTORE_CHECK_INVALID"],
          cleanup_errors,
          duration_ms,
        )
    }
  } else {
    let errors : Array[String] = []
    match outcome {
      Ok(_) => ()
      Err(message) => errors.push(message)
    }
    if outcome is Ok(_) && !cleanup_errors.is_empty() {
      errors.push("DRILL_CLEANUP_FAILED")
    }
    for cleanup_error in cleanup_errors {
      errors.push(cleanup_error)
    }
    if errors.is_empty() {
      errors.push("DRILL_FAILED")
    }
    failure_report(stage, errors, cleanup_errors, duration_ms)
  }
  println(report.stringify())
  if passed {
    0
  } else {
    1
  }
}

///|
async fn main {
  let args = @env.args()[1:].to_owned()
  let code = run_drill(args)
  @env.exit(code)
}
