///|
/// Regression tests for the automated backup/restore drill model: argument and
/// loopback guards, migration sequence validation, scratch database naming,
/// deterministic command planning, migration/restore output parsing, backup
/// archive inspection, secret redaction, and JSON report rendering.

///|
fn bd_field(value : Json, key : String) -> Json {
  match value {
    Json::Object(map) => map.get(key).unwrap_or(@json.null)
    _ => @json.null
  }
}

///|
fn bd_int(value : Json, key : String) -> Int32 {
  match bd_field(value, key) {
    Json::Number(number, ..) => number.to_int()
    _ => -1
  }
}

///|
fn bd_text(value : Json, key : String) -> String {
  match bd_field(value, key) {
    Json::String(text) => text
    _ => ""
  }
}

///|
fn bd_array(value : Json, key : String) -> Array[Json] {
  match bd_field(value, key) {
    Json::Array(items) => items
    _ => []
  }
}

///|
fn bd_step(plan : Array[StepSpec], id : String) -> StepSpec raise {
  let mut found : StepSpec? = None
  for step in plan {
    if step.id == id {
      found = Some(step)
    }
  }
  match found {
    Some(step) => step
    None => fail("missing step " + id)
  }
}

///|
test "arguments parse defaults and reject invalid options" {
  let defaults = parse_args([]) catch { _ => fail("defaults rejected") }
  assert_eq(defaults.root, ".")
  assert_eq(defaults.migrate, DEFAULT_MIGRATE)
  assert_eq(defaults.enroll, DEFAULT_ENROLL)
  assert_eq(defaults.step_timeout_seconds, DEFAULT_STEP_TIMEOUT_SECONDS)
  assert_true(!defaults.help)
  let custom = parse_args([
    "--root", "repo", "--migrate", "migrate.mjs", "--enroll", "enroll.sql", "--step-timeout-seconds",
    "120",
  ]) catch {
    _ => fail("custom options rejected")
  }
  assert_eq(custom.root, "repo")
  assert_eq(custom.migrate, "migrate.mjs")
  assert_eq(custom.enroll, "enroll.sql")
  assert_eq(custom.step_timeout_seconds, 120)
  let help = parse_args(["--help"]) catch { _ => fail("help rejected") }
  assert_true(help.help)
  let cases : Array[Array[String]] = [
    ["--unknown"],
    ["--root"],
    ["--root", "--migrate"],
    ["--root", "a", "--root", "b"],
    ["--step-timeout-seconds", "29"],
    ["--step-timeout-seconds", "3601"],
    ["--step-timeout-seconds", "abc"],
    ["extra"],
  ]
  for args in cases {
    let message = try {
      ignore(parse_args(args))
      "ok"
    } catch {
      DrillRejected(message) => message
    }
    assert_true(message.contains("DRILL_USAGE_INVALID"))
  }
}

///|
test "loopback host guard and path joining" {
  assert_true(valid_loopback_host("127.0.0.1"))
  assert_true(valid_loopback_host("localhost"))
  assert_true(valid_loopback_host("::1"))
  for host in ["", "10.0.0.1", "127.0.0.2", "LOCALHOST", "db.internal"] {
    assert_true(!valid_loopback_host(host))
  }
  assert_true(path_is_absolute("/abs/file"))
  assert_true(path_is_absolute("C:/data/file"))
  assert_true(path_is_absolute("C:\\data\\file"))
  assert_true(!path_is_absolute("relative/file"))
  assert_eq(join_path("repo", "migrations"), "repo/migrations")
  assert_eq(join_path("repo/", "migrations"), "repo/migrations")
  assert_eq(join_path(".", "migrations"), "migrations")
  assert_eq(join_path("repo", "/abs/file"), "/abs/file")
  assert_eq(join_path("repo", "C:/abs/file"), "C:/abs/file")
}

///|
test "migration bundle sections count as logical versions in preflight" {
  let bundle = "-- moonbridge:bundle version=1 count=3 first=1 last=3\n" +
    "-- moonbridge:migration version=1 name=001_a.sql sha256=abc lfsha256=def\nselect 1;\n-- moonbridge:end version=1\n\n" +
    "-- moonbridge:migration version=2 name=002_b.sql sha256=abc lfsha256=def\nselect 2;\n-- moonbridge:end version=2\n\n" +
    "-- moonbridge:migration version=3 name=003_c.sql sha256=abc lfsha256=def\nselect 3;\n-- moonbridge:end version=3\n\n" +
    "-- moonbridge:bundle-end\n"
  let fromBundle = migration_versions_from_content("baseline_bundle.sql", bundle)
  assert_eq(fromBundle, [1, 2, 3])
  let standalone = migration_versions_from_content("004_next.sql", "select 4;\n")
  assert_eq(standalone, [4])
  assert_eq(migration_versions_from_content("README.md", "hello"), [])
  for v in standalone { fromBundle.push(v) }
  assert_eq(validate_migration_inventory(fromBundle) catch { _ => -1 }, 4)
  assert_eq(validate_migration_inventory([1, 3]) catch { _ => -1 }, -1)
}

fn validate_test_migration_names(names : Array[String]) -> Int32 raise DrillError {
  let versions : Array[Int32] = []
  for name in names {
    if migration_version(name) is Some(version) {
      versions.push(version)
    }
  }
  validate_migration_inventory(versions)
}

test "migration filename validation enforces contiguous sequence" {
  assert_eq(migration_version("001_bridge.sql"), Some(1))
  assert_eq(migration_version("038_outbound_bulkhead.sql"), Some(38))
  assert_eq(migration_version("1_bad.sql"), None)
  assert_eq(migration_version("001_BAD.sql"), None)
  assert_eq(migration_version("001_bad.txt"), None)
  assert_eq(migration_version("001_bad.sql.bak"), None)
  assert_eq(migration_version("001_.sql"), None)
  assert_eq(
    validate_test_migration_names([
      "001_a.sql", "002_b.sql", "003_c.sql", "README.md", ".keep",
    ]) catch {
      _ => -1
    },
    3,
  )
  assert_eq(
    validate_test_migration_names(["003_c.sql", "001_a.sql", "002_b.sql"]) catch {
      _ => -1
    },
    3,
  )
  let cases : Array[(Array[String], String)] = [
    ([], "MIGRATION_BASE_MISSING"),
    (["002_b.sql"], "MIGRATION_BASE_MISSING"),
    (["001_a.sql", "003_c.sql"], "MIGRATION_SEQUENCE_INVALID"),
    (["001_a.sql", "001_b.sql"], "MIGRATION_SEQUENCE_INVALID"),
  ]
  for item in cases {
    let (names, expected) = item
    let message = try {
      ignore(validate_test_migration_names(names))
      "ok"
    } catch {
      DrillRejected(message) => message
    }
    assert_eq(message, expected)
  }
}

///|
test "database names require lowercase hex seed and stay within identifier limit" {
  let seed = "0123456789abcdef0123456789abcdef"
  let (source, restored) = probe_database_names(seed) catch {
    _ => fail("valid seed rejected")
  }
  assert_eq(source, "mb_drill_" + seed)
  assert_eq(restored, "mb_restore_" + seed)
  assert_true(source.length() <= 63 && restored.length() <= 63)
  for
    bad in [
      "", "0123456789abcdef0123456789abcde", "0123456789abcdef0123456789abcdef0",
      "0123456789ABCDEF0123456789abcdef", "g123456789abcdef0123456789abcdef",
    ] {
    let message = try {
      ignore(probe_database_names(bad))
      "ok"
    } catch {
      DrillRejected(message) => message
    }
    assert_eq(message, "DRILL_SEED_INVALID")
  }
}

///|
test "step plan mirrors rehearsal sequence and isolates databases" {
  let options = {
    root: "repo",
    migrate: "apps/console/migrate.mjs",
    enroll: "deploy/enroll.sql",
    step_timeout_seconds: 600,
    help: false,
  }
  let plan = plan_steps(
    options, "mb_drill_abc", "mb_restore_abc", "/tmp/drill/drill.dump",
  )
  let ids = plan.map(step => step.id)
  assert_eq(ids, [
    "create_source", "create_restored", "migrate_source_initial", "migrate_source_repeat",
    "enroll_reviewer", "enable_writes", "backup", "verify_archive", "restore", "disable_writes",
    "verify_restore",
  ])
  let create_source = bd_step(plan, "create_source")
  assert_eq(create_source.program, "psql")
  assert_true(create_source.args.contains("CREATE DATABASE mb_drill_abc"))
  assert_eq(create_source.env.get("PGDATABASE"), Some("postgres"))
  let create_restored = bd_step(plan, "create_restored")
  assert_true(create_restored.args.contains("CREATE DATABASE mb_restore_abc"))
  let migrate = bd_step(plan, "migrate_source_initial")
  assert_eq(migrate.program, "node")
  assert_eq(migrate.args, ["apps/console/migrate.mjs"])
  assert_eq(migrate.env.get("PGDATABASE"), Some("mb_drill_abc"))
  assert_eq(migrate.env.get("MB_MIGRATE_EXPECT_DATABASE"), Some("mb_drill_abc"))
  assert_eq(bd_step(plan, "migrate_source_repeat").id, "migrate_source_repeat")
  let enroll = bd_step(plan, "enroll_reviewer")
  assert_eq(enroll.args[enroll.args.length() - 1], "deploy/enroll.sql")
  assert_true(enroll.args.contains("ON_ERROR_STOP=1"))
  assert_true(enroll.args.contains("profile=reviewer"))
  let enable = bd_step(plan, "enable_writes")
  assert_true(enable.args.contains("UPDATE bridge.settings SET writes=true"))
  let backup = bd_step(plan, "backup")
  assert_eq(backup.program, "pg_dump")
  assert_true(backup.args.contains("--format=custom"))
  assert_true(backup.args.contains("--no-owner"))
  assert_true(backup.args.contains("--file=/tmp/drill/drill.dump"))
  assert_true(backup.args.contains("--dbname=mb_drill_abc"))
  let archive = bd_step(plan, "verify_archive")
  assert_eq(archive.program, "pg_restore")
  assert_eq(archive.args, ["--list", "/tmp/drill/drill.dump"])
  assert_eq(archive.env.length(), 0)
  let restore = bd_step(plan, "restore")
  assert_eq(restore.program, "pg_restore")
  assert_true(restore.args.contains("--exit-on-error"))
  assert_true(restore.args.contains("--single-transaction"))
  assert_true(restore.args.contains("--no-owner"))
  assert_true(restore.args.contains("--dbname=mb_restore_abc"))
  assert_true(restore.args.contains("/tmp/drill/drill.dump"))
  assert_eq(restore.env.get("PGDATABASE"), Some("mb_restore_abc"))
  let disable = bd_step(plan, "disable_writes")
  assert_true(
    disable.args.contains(
      "UPDATE bridge.settings SET writes=false,revision=revision+1",
    ),
  )
  let verify = bd_step(plan, "verify_restore")
  assert_true(verify.args.contains(RESTORE_CHECK_SQL))
  assert_true(RESTORE_CHECK_SQL.contains("public.moonbridge_migrations"))
  let cleanup = cleanup_steps("mb_drill_abc", "mb_restore_abc")
  assert_eq(cleanup.map(step => step.id), ["drop_restored", "drop_source"])
  assert_true(
    cleanup[0].args.contains("DROP DATABASE IF EXISTS mb_restore_abc"),
  )
  assert_true(cleanup[1].args.contains("DROP DATABASE IF EXISTS mb_drill_abc"))
  assert_eq(cleanup[0].env.get("PGDATABASE"), Some("postgres"))
}

///|
test "migrate output parsing enforces database, total and idempotency" {
  let initial =
    #|{"database":"mb_drill_abc","applied":[{"version":1},{"version":2},{"version":3}],"total":3}
  assert_eq(
    interpret_migrate_output(initial, "mb_drill_abc", 3, false) catch {
      _ => -1
    },
    3,
  )
  let repeated =
    #|{"database":"mb_drill_abc","applied":[],"total":3}
  assert_eq(
    interpret_migrate_output(repeated, "mb_drill_abc", 3, true) catch {
      _ => -1
    },
    0,
  )
  let partial = "{\"database\":\"mb_drill_abc\",\"applied\":[{\"version\":1}],\"total\":3}"
  let duplicate = "{\"database\":\"mb_drill_abc\",\"applied\":[],\"total\":3,\"total\":3}"
  let cases : Array[(String, String, Int32, Bool, String)] = [
    (initial, "mb_drill_abc", 3, true, "DRILL_MIGRATION_NOT_IDEMPOTENT"),
    (initial, "mb_drill_abc", 4, false, "DRILL_MIGRATE_OUTPUT_INVALID"),
    (initial, "mb_drill_other", 3, false, "DRILL_MIGRATE_OUTPUT_INVALID"),
    (partial, "mb_drill_abc", 3, false, "DRILL_MIGRATION_INCOMPLETE"),
    ("not-json", "mb_drill_abc", 3, false, "DRILL_MIGRATE_OUTPUT_INVALID"),
    (duplicate, "mb_drill_abc", 3, true, "DRILL_MIGRATE_OUTPUT_INVALID"),
  ]
  for item in cases {
    let (stdout, database, total, repeat, expected) = item
    let message = try {
      ignore(interpret_migrate_output(stdout, database, total, repeat))
      "ok"
    } catch {
      DrillRejected(message) => message
    }
    assert_true(message.contains(expected))
  }
}

///|
test "restore check validates counts and write switch" {
  let valid =
    #|{"bindings":1,"events":1,"definitions":9,"migrations":38,"writes":false}
  let counts = interpret_restore_check(valid, 38) catch {
    _ => fail("valid restore check rejected")
  }
  assert_eq(counts.bindings, 1L)
  assert_eq(counts.events, 1L)
  assert_eq(counts.definitions, 9L)
  assert_eq(counts.migrations, 38L)
  assert_true(!counts.writes)
  let mismatch_cases = [
    "{\"bindings\":1,\"events\":1,\"definitions\":9,\"migrations\":38,\"writes\":true}",
    "{\"bindings\":2,\"events\":1,\"definitions\":9,\"migrations\":38,\"writes\":false}",
    "{\"bindings\":1,\"events\":0,\"definitions\":9,\"migrations\":38,\"writes\":false}",
    "{\"bindings\":1,\"events\":1,\"definitions\":4,\"migrations\":38,\"writes\":false}",
    "{\"bindings\":1,\"events\":1,\"definitions\":9,\"migrations\":37,\"writes\":false}",
  ]
  for stdout in mismatch_cases {
    let message = try {
      ignore(interpret_restore_check(stdout, 38))
      "ok"
    } catch {
      DrillRejected(message) => message
    }
    assert_eq(message, "DRILL_RESTORE_MISMATCH")
  }
  let invalid_cases = [
    "not-json", "{\"bindings\":1.5,\"events\":1,\"definitions\":9,\"migrations\":38,\"writes\":false}",
    "{\"bindings\":1,\"events\":1,\"definitions\":9,\"migrations\":38,\"writes\":\"no\"}",
    "{\"bindings\":1,\"events\":1,\"definitions\":9,\"migrations\":38}",
  ]
  for stdout in invalid_cases {
    let message = try {
      ignore(interpret_restore_check(stdout, 38))
      "ok"
    } catch {
      DrillRejected(message) => message
    }
    assert_true(message.contains("DRILL_RESTORE_CHECK_INVALID"))
  }
}

///|
test "backup inspection requires pg custom dump magic and hashes content" {
  let payload : Bytes = b"PGDMP-custom-format-archive"
  let info = inspect_backup(payload) catch {
    _ => fail("valid backup rejected")
  }
  assert_eq(info.sha256, @kernel.sha256_hex(payload[:]))
  assert_eq(info.bytes, payload.length().to_int64())
  for bad in [b"", b"PG", b"PGDMx-archive", b"SQLITE-archive"] {
    let message = try {
      ignore(inspect_backup(bad))
      "ok"
    } catch {
      DrillRejected(message) => message
    }
    assert_eq(message, "DRILL_BACKUP_FORMAT_INVALID")
  }
}

///|
test "report rendering and detail redaction never leak secrets" {
  let counts : RestoredCounts = {
    bindings: 1L,
    events: 1L,
    definitions: 9L,
    migrations: 38L,
    writes: false,
  }
  let ok = success_report(38, 38, 0, "abc123", 2048L, 45UL, counts, 100UL)
  assert_eq(bd_text(ok, "format"), REPORT_FORMAT)
  assert_eq(bd_text(ok, "verify"), "PASS")
  let migrations = bd_field(ok, "migrations")
  assert_eq(bd_int(migrations, "count"), 38)
  assert_eq(bd_int(migrations, "initialApplied"), 38)
  assert_eq(bd_int(migrations, "repeatApplied"), 0)
  let backup = bd_field(ok, "backup")
  assert_eq(bd_text(backup, "sha256"), "abc123")
  assert_eq(bd_int(backup, "bytes"), 2048)
  let restore = bd_field(ok, "restore")
  assert_eq(bd_int(restore, "milliseconds"), 45)
  assert_eq(bd_int(restore, "definitions"), 9)
  assert_eq(bd_int(restore, "migrations"), 38)
  assert_true(bd_field(restore, "writes") is False)
  assert_eq(bd_array(ok, "errors").length(), 0)
  let cleanup = bd_field(ok, "cleanup")
  assert_eq(bd_int(cleanup, "databasesDropped"), 2)
  assert_true(bd_field(cleanup, "workdirRemoved") is True)
  let failed = failure_report(
    "restore",
    ["DRILL_RESTORE_MISMATCH"],
    ["DRILL_CLEANUP_FAILED: drop_source"],
    9UL,
  )
  assert_eq(bd_text(failed, "verify"), "FAIL")
  assert_eq(bd_text(failed, "failedStep"), "restore")
  match bd_array(failed, "errors") {
    [Json::String(message)] => assert_eq(message, "DRILL_RESTORE_MISMATCH")
    _ => fail("unexpected error list")
  }
  match bd_array(bd_field(failed, "cleanup"), "errors") {
    [Json::String(message)] =>
      assert_eq(message, "DRILL_CLEANUP_FAILED: drop_source")
    _ => fail("unexpected cleanup list")
  }
  let redacted = sanitize_detail(
    "connect failed\r\nPGPASSWORD=sup3rs3cret tail\tsup3rs3cret",
    ["sup3rs3cret"],
  )
  assert_true(!redacted.contains("sup3rs3cret"))
  assert_true(redacted.contains("***"))
  assert_true(!redacted.contains("\n"))
  assert_true(!redacted.contains("\r"))
  let long : String = "x".repeat(900)
  assert_eq(sanitize_detail(long, []).length(), 600)
}
