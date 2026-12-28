///|
/// Automated, isolated PostgreSQL backup/restore drill model.
///
/// The drill never touches an existing database: it creates two randomly named
/// scratch databases on a loopback test cluster, migrates the source twice to
/// prove migration idempotency, enrolls a reviewer, enables writes, takes a
/// custom-format backup, restores it into the second scratch database, checks
/// the restored settings and counts, and finally drops both databases and
/// removes the temporary backup file. Pure planning, output parsing, report
/// rendering, and secret redaction live here so they can be regression-tested
/// without PostgreSQL.

///|
const REPORT_FORMAT : String = "moonbridge-backup-drill-report/1"

///|
const DEFAULT_MIGRATE : String = "apps/console/migrate.mjs"

///|
const DEFAULT_ENROLL : String = "deploy/enroll.sql"

///|
const DEFAULT_STEP_TIMEOUT_SECONDS : Int32 = 600

///|
const MIN_STEP_TIMEOUT_SECONDS : Int32 = 30

///|
const MAX_STEP_TIMEOUT_SECONDS : Int32 = 3600

///|
const RESTORE_CHECK_SQL : String =
  #|select jsonb_build_object(
  #|  'bindings',(select count(*) from bridge.bindings),
  #|  'events',(select count(*) from bridge.events),
  #|  'definitions',(select count(*) from bridge.definitions),
  #|  'migrations',(select count(*) from public.moonbridge_migrations),
  #|  'writes',(select writes from bridge.settings)
  #|)

///|
const USAGE : String =
  #|usage: backup-drill [--root <dir>] [--migrate <script>] [--enroll <file>]
  #|                     [--step-timeout-seconds <30-3600>]
  #|
  #|Runs an isolated PostgreSQL backup/restore drill against a loopback test
  #|cluster. Requires PGHOST=127.0.0.1, localhost or ::1 and pg_dump, pg_restore,
  #|psql and node on PATH. Prints one JSON report; exit 0 only when the drill and
  #|its cleanup both pass.

///|
#derive(Debug)
suberror DrillError {
  DrillRejected(String)
}

///|
struct DrillOptions {
  root : String
  migrate : String
  enroll : String
  step_timeout_seconds : Int32
  help : Bool
}

///|
fn default_options() -> DrillOptions {
  {
    root: ".",
    migrate: DEFAULT_MIGRATE,
    enroll: DEFAULT_ENROLL,
    step_timeout_seconds: DEFAULT_STEP_TIMEOUT_SECONDS,
    help: false,
  }
}

///|
fn require_option_value(
  args : Array[String],
  index : Int32,
  flag : String,
) -> String raise DrillError {
  if index + 1 >= args.length() {
    raise DrillRejected("DRILL_USAGE_INVALID: missing value for " + flag)
  }
  let value = args[index + 1]
  if value.is_empty() || value.has_prefix("--") {
    raise DrillRejected("DRILL_USAGE_INVALID: missing value for " + flag)
  }
  value
}

///|
fn parse_step_timeout(value : String) -> Int32 raise DrillError {
  let parsed : Int32 = @string.from_str(value) catch {
    _ => raise DrillRejected("DRILL_USAGE_INVALID: invalid step timeout")
  }
  if parsed < MIN_STEP_TIMEOUT_SECONDS || parsed > MAX_STEP_TIMEOUT_SECONDS {
    raise DrillRejected("DRILL_USAGE_INVALID: step timeout out of range")
  }
  parsed
}

///|
fn parse_args(args : Array[String]) -> DrillOptions raise DrillError {
  let mut options = default_options()
  let mut root_set = false
  let mut migrate_set = false
  let mut enroll_set = false
  let mut timeout_set = false
  let mut index = 0
  while index < args.length() {
    let arg = args[index]
    if arg == "--help" || arg == "-h" {
      options = { ..options, help: true, }
      index += 1
    } else if arg == "--root" {
      if root_set {
        raise DrillRejected("DRILL_USAGE_INVALID: duplicate --root")
      }
      options = { ..options, root: require_option_value(args, index, arg), }
      root_set = true
      index += 2
    } else if arg == "--migrate" {
      if migrate_set {
        raise DrillRejected("DRILL_USAGE_INVALID: duplicate --migrate")
      }
      options = { ..options, migrate: require_option_value(args, index, arg), }
      migrate_set = true
      index += 2
    } else if arg == "--enroll" {
      if enroll_set {
        raise DrillRejected("DRILL_USAGE_INVALID: duplicate --enroll")
      }
      options = { ..options, enroll: require_option_value(args, index, arg), }
      enroll_set = true
      index += 2
    } else if arg == "--step-timeout-seconds" {
      if timeout_set {
        raise DrillRejected(
          "DRILL_USAGE_INVALID: duplicate --step-timeout-seconds",
        )
      }
      let value = require_option_value(args, index, arg)
      options = { ..options, step_timeout_seconds: parse_step_timeout(value), }
      timeout_set = true
      index += 2
    } else {
      raise DrillRejected("DRILL_USAGE_INVALID: unexpected argument " + arg)
    }
  }
  if !options.help {
    if options.root.is_empty() ||
      options.migrate.is_empty() ||
      options.enroll.is_empty() {
      raise DrillRejected("DRILL_USAGE_INVALID: empty path option")
    }
  }
  options
}

///|
fn path_is_absolute(path : String) -> Bool {
  if path.length() == 0 {
    return false
  }
  if path[0] == '/' || path[0] == '\\' {
    return true
  }
  path.length() >= 2 && path[1] == ':' && path[0] != ':'
}

///|
fn join_path(root : String, path : String) -> String {
  if path_is_absolute(path) || root == "." || root.is_empty() {
    return path
  }
  if root.has_suffix("/") || root.has_suffix("\\") {
    return root + path
  }
  root + "/" + path
}

///|
fn valid_loopback_host(host : String) -> Bool {
  host == "127.0.0.1" || host == "localhost" || host == "::1"
}

///|
fn is_digit(code : UInt16) -> Bool {
  code >= '0' && code <= '9'
}

///|
fn migration_version(name : String) -> Int32? {
  if name.length() < 9 || !name.has_suffix(".sql") {
    return None
  }
  if name[3] != '_' {
    return None
  }
  for index in 0..<3 {
    if !is_digit(name[index]) {
      return None
    }
  }
  let last = name.length() - 4
  if last <= 4 {
    return None
  }
  for index in 4..<last {
    let code = name[index]
    let allowed = (code >= 'a' && code <= 'z') || is_digit(code) || code == '_'
    if !allowed {
      return None
    }
  }
  let hundreds = name[0].to_int() - 48
  let tens = name[1].to_int() - 48
  let units = name[2].to_int() - 48
  Some(hundreds * 100 + tens * 10 + units)
}

///|
fn validate_migration_inventory(versions : Array[Int32]) -> Int32 raise DrillError {
  if versions.is_empty() {
    raise DrillRejected("MIGRATION_BASE_MISSING")
  }
  versions.sort()
  if versions[0] != 1 {
    raise DrillRejected("MIGRATION_BASE_MISSING")
  }
  for index in 1..<versions.length() {
    if versions[index] != versions[index - 1] + 1 {
      raise DrillRejected("MIGRATION_SEQUENCE_INVALID")
    }
  }
  versions.length()
}

///|
/// Returns logical migration versions for a standalone `NNN_*.sql` file or a
/// consolidated bundle (`-- moonbridge:bundle ...`) containing section headers.
fn migration_versions_from_content(name : String, content : String) -> Array[Int32] {
  let versions : Array[Int32] = []
  let prefix = "-- moonbridge:migration "
  for raw in content.split("\n") {
    let line = raw.to_owned()
    if line.has_prefix(prefix) {
      for token in line[prefix.length():].split(" ") {
        let part = token.to_owned()
        if part.has_prefix("version=") {
          let value = part[8:].trim().to_owned()
          let parsed : Int32 = @string.from_str(value) catch { _ => -1 }
          if parsed > 0 {
            versions.push(parsed)
          }
        }
      }
    }
  }
  if !versions.is_empty() {
    return versions
  }
  match migration_version(name) {
    Some(version) => versions.push(version)
    None => ()
  }
  versions
}

///|
fn valid_seed(seed : String) -> Bool {
  if seed.length() != 32 {
    return false
  }
  for index in 0..<seed.length() {
    let code = seed[index]
    let allowed = (code >= '0' && code <= '9') || (code >= 'a' && code <= 'f')
    if !allowed {
      return false
    }
  }
  true
}

///|
fn probe_database_names(seed : String) -> (String, String) raise DrillError {
  if !valid_seed(seed) {
    raise DrillRejected("DRILL_SEED_INVALID")
  }
  let source = "mb_drill_" + seed
  let restored = "mb_restore_" + seed
  if source.length() > 63 || restored.length() > 63 {
    raise DrillRejected("DRILL_SEED_INVALID")
  }
  (source, restored)
}

///|
fn random_seed() -> String {
  let alphabet = "0123456789abcdef"
  let chars : Array[Char] = []
  for _ in 0..<32 {
    let index = @random.int32(limit=16)
    match alphabet.get_char(index) {
      Some(character) => chars.push(character)
      None => ()
    }
  }
  String::from_array(chars[:])
}

///|
struct StepSpec {
  id : String
  program : String
  args : Array[String]
  env : Map[String, String]
}

///|
fn postgres_env() -> Map[String, String] {
  { "PGDATABASE": "postgres" }
}

///|
fn database_env(database : String) -> Map[String, String] {
  { "PGDATABASE": database }
}

///|
fn migrate_env(database : String) -> Map[String, String] {
  { "PGDATABASE": database, "MB_MIGRATE_EXPECT_DATABASE": database }
}

///|
fn plan_steps(
  options : DrillOptions,
  source : String,
  restored : String,
  dump_path : String,
) -> Array[StepSpec] {
  [
    {
      id: "create_source",
      program: "psql",
      args: [
        "-X",
        "-q",
        "-v",
        "ON_ERROR_STOP=1",
        "-c",
        "CREATE DATABASE " + source,
      ],
      env: postgres_env(),
    },
    {
      id: "create_restored",
      program: "psql",
      args: [
        "-X",
        "-q",
        "-v",
        "ON_ERROR_STOP=1",
        "-c",
        "CREATE DATABASE " + restored,
      ],
      env: postgres_env(),
    },
    {
      id: "migrate_source_initial",
      program: "node",
      args: [options.migrate],
      env: migrate_env(source),
    },
    {
      id: "migrate_source_repeat",
      program: "node",
      args: [options.migrate],
      env: migrate_env(source),
    },
    {
      id: "enroll_reviewer",
      program: "psql",
      args: [
        "-X",
        "-q",
        "-v",
        "ON_ERROR_STOP=1",
        "-v",
        "subject=backup-review",
        "-v",
        "department=demo",
        "-v",
        "profile=reviewer",
        "-v",
        "days=1",
        "-f",
        options.enroll,
      ],
      env: database_env(source),
    },
    {
      id: "enable_writes",
      program: "psql",
      args: [
        "-X", "-q", "-v", "ON_ERROR_STOP=1", "-c", "UPDATE bridge.settings SET writes=true",
      ],
      env: database_env(source),
    },
    {
      id: "backup",
      program: "pg_dump",
      args: [
        "--format=custom",
        "--no-owner",
        "--file=" + dump_path,
        "--dbname=" + source,
      ],
      env: database_env(source),
    },
    {
      id: "verify_archive",
      program: "pg_restore",
      args: ["--list", dump_path],
      env: Map([]),
    },
    {
      id: "restore",
      program: "pg_restore",
      args: [
        "--exit-on-error",
        "--single-transaction",
        "--no-owner",
        "--dbname=" + restored,
        dump_path,
      ],
      env: database_env(restored),
    },
    {
      id: "disable_writes",
      program: "psql",
      args: [
        "-X", "-q", "-v", "ON_ERROR_STOP=1", "-c", "UPDATE bridge.settings SET writes=false,revision=revision+1",
      ],
      env: database_env(restored),
    },
    {
      id: "verify_restore",
      program: "psql",
      args: ["-X", "-At", "-v", "ON_ERROR_STOP=1", "-c", RESTORE_CHECK_SQL],
      env: database_env(restored),
    },
  ]
}

///|
fn cleanup_steps(source : String, restored : String) -> Array[StepSpec] {
  [
    {
      id: "drop_restored",
      program: "psql",
      args: [
        "-X",
        "-q",
        "-v",
        "ON_ERROR_STOP=1",
        "-c",
        "DROP DATABASE IF EXISTS " + restored,
      ],
      env: postgres_env(),
    },
    {
      id: "drop_source",
      program: "psql",
      args: [
        "-X",
        "-q",
        "-v",
        "ON_ERROR_STOP=1",
        "-c",
        "DROP DATABASE IF EXISTS " + source,
      ],
      env: postgres_env(),
    },
  ]
}

///|
fn exact_nonnegative_int(
  value : Double,
  field : String,
) -> Int64 raise DrillError {
  let converted = value.to_int64()
  if converted.to_double() != value ||
    converted < 0L ||
    converted > 9007199254740991L {
    raise DrillRejected("DRILL_RESTORE_CHECK_INVALID: " + field)
  }
  converted
}

///|
fn interpret_migrate_output(
  stdout : String,
  expected_database : String,
  expected_total : Int32,
  repeat : Bool,
) -> Int32 raise DrillError {
  let parsed = @json.parse(stdout.trim(), reject_duplicate_keys=true) catch {
    _ => raise DrillRejected("DRILL_MIGRATE_OUTPUT_INVALID")
  }
  guard parsed
    is {
      "database": String(database),
      "applied": Array(applied),
      "total": Number(total, ..),
      ..
    } else {
    raise DrillRejected("DRILL_MIGRATE_OUTPUT_INVALID")
  }
  if database != expected_database {
    raise DrillRejected("DRILL_MIGRATE_OUTPUT_INVALID: database")
  }
  let total_value = exact_nonnegative_int(total, "total")
  if total_value != expected_total.to_int64() {
    raise DrillRejected("DRILL_MIGRATE_OUTPUT_INVALID: total")
  }
  let applied_count = applied.length()
  if repeat {
    if applied_count != 0 {
      raise DrillRejected("DRILL_MIGRATION_NOT_IDEMPOTENT")
    }
  } else if applied_count != expected_total {
    raise DrillRejected("DRILL_MIGRATION_INCOMPLETE")
  }
  applied_count
}

///|
struct RestoredCounts {
  bindings : Int64
  events : Int64
  definitions : Int64
  migrations : Int64
  writes : Bool
}

///|
fn interpret_restore_check(
  stdout : String,
  expected_migrations : Int32,
) -> RestoredCounts raise DrillError {
  let parsed = @json.parse(stdout.trim(), reject_duplicate_keys=true) catch {
    _ => raise DrillRejected("DRILL_RESTORE_CHECK_INVALID")
  }
  guard parsed
    is {
      "bindings": Number(bindings, ..),
      "events": Number(events, ..),
      "definitions": Number(definitions, ..),
      "migrations": Number(migrations, ..),
      "writes": writes,
      ..
    } else {
    raise DrillRejected("DRILL_RESTORE_CHECK_INVALID")
  }
  let writes_value = match writes {
    Json::True => true
    Json::False => false
    _ => raise DrillRejected("DRILL_RESTORE_CHECK_INVALID: writes")
  }
  let counts : RestoredCounts = {
    bindings: exact_nonnegative_int(bindings, "bindings"),
    events: exact_nonnegative_int(events, "events"),
    definitions: exact_nonnegative_int(definitions, "definitions"),
    migrations: exact_nonnegative_int(migrations, "migrations"),
    writes: writes_value,
  }
  if counts.bindings != 1L ||
    counts.events != 1L ||
    counts.definitions < 5L ||
    counts.migrations != expected_migrations.to_int64() ||
    counts.writes {
    raise DrillRejected("DRILL_RESTORE_MISMATCH")
  }
  counts
}

///|
struct BackupInfo {
  sha256 : String
  bytes : Int64
}

///|
fn inspect_backup(bytes : Bytes) -> BackupInfo raise DrillError {
  if bytes.length() < 5 {
    raise DrillRejected("DRILL_BACKUP_FORMAT_INVALID")
  }
  let magic = b"PGDMP"
  for index in 0..<5 {
    if bytes[index] != magic[index] {
      raise DrillRejected("DRILL_BACKUP_FORMAT_INVALID")
    }
  }
  { sha256: @kernel.sha256_hex(bytes[:]), bytes: bytes.length().to_int64(), }
}

///|
fn known_secret_values() -> Array[String] {
  let keys = [
    "PGPASSWORD", "MB_MODEL_CONFIG_KEY", "MB_REMOTE_WORKER_TOKEN", "MB_ALERT_WEBHOOK_TOKEN",
    "MB_OTLP_TOKEN", "MB_VAULT_TOKEN", "MB_EVENTS_TOKEN", "MB_PROXY_SECRET", "MB_INTROSPECT_SECRET",
    "MB_OIDC_LOGIN_CLIENT_SECRET", "MB_ERP_READ_TOKEN", "MB_ERP_WRITE_TOKEN", "MB_ERP_LOOKUP_TOKEN",
    "MB_MODEL_TOKEN",
  ]
  let values : Array[String] = []
  for key in keys {
    match @env.get_env_var(key) {
      Some(value) if value.length() >= 4 => values.push(value)
      _ => ()
    }
  }
  values
}

///|
fn sanitize_detail(text : String, secrets : Array[String]) -> String {
  let mut cleaned = text
  for secret in secrets {
    if secret.length() >= 4 {
      let mut replaced = 0
      while cleaned.contains(secret) && replaced < 1000 {
        let next = cleaned.replace(old=secret, new="***")
        if next == cleaned {
          break
        }
        cleaned = next
        replaced += 1
      }
    }
  }
  let chars : Array[Char] = []
  for character in cleaned {
    if chars.length() >= 600 {
      break
    }
    let code = character.to_int()
    if code == 10 || code == 13 || code == 9 {
      chars.push(' ')
    } else if code >= 32 && code != 127 {
      chars.push(character)
    }
  }
  String::from_array(chars[:]).trim().to_owned()
}

///|
fn int_json(value : Int32) -> Json {
  Json::number(value.to_double(), repr=value.to_string())
}

///|
fn int64_json(value : Int64) -> Json {
  Json::number(value.to_double(), repr=value.to_string())
}

///|
fn duration_json(value : UInt64) -> Json {
  Json::number(value.to_double(), repr=value.to_string())
}

///|
fn success_report(
  migrations_total : Int32,
  initial_applied : Int32,
  repeat_applied : Int32,
  backup_sha256 : String,
  backup_bytes : Int64,
  restore_ms : UInt64,
  counts : RestoredCounts,
  duration_ms : UInt64,
) -> Json {
  let report : Json = {
    "format": REPORT_FORMAT,
    "verify": "PASS",
    "migrations": {
      "count": int_json(migrations_total),
      "initialApplied": int_json(initial_applied),
      "repeatApplied": int_json(repeat_applied),
    },
    "backup": {
      "sha256": backup_sha256,
      "bytes": int64_json(backup_bytes),
      "archiveListed": true,
    },
    "restore": {
      "milliseconds": duration_json(restore_ms),
      "bindings": int64_json(counts.bindings),
      "events": int64_json(counts.events),
      "definitions": int64_json(counts.definitions),
      "migrations": int64_json(counts.migrations),
      "writes": false,
    },
    "cleanup": {
      "databasesDropped": int_json(2),
      "workdirRemoved": true,
      "errors": Json::array([]),
    },
    "durationMs": duration_json(duration_ms),
    "errors": Json::array([]),
  }
  report
}

///|
fn failure_report(
  stage : String,
  errors : Array[String],
  cleanup_errors : Array[String],
  duration_ms : UInt64,
) -> Json {
  let report : Json = {
    "format": REPORT_FORMAT,
    "verify": "FAIL",
    "failedStep": stage,
    "durationMs": duration_json(duration_ms),
    "errors": Json(errors),
    "cleanup": { "errors": Json(cleanup_errors) },
  }
  report
}
