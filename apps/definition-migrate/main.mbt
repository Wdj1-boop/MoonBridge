///|
/// Offline definition migration CLI. It never connects to a database or the
/// network: operators export definitions from the source API, build a v1
/// bundle, and generate a deterministic migration plan against the target
/// environment's exported definitions. Breaking contract changes stay blocked
/// unless explicitly accepted with `--allow-breaking`.

///|
async fn read_input_file(path : String, label : String) -> String raise MigrateError {
  let kind = try {
    @fs.kind(path, follow_symlink=false)
  } catch {
    _ => Unknown
  }
  if !(kind is Regular) {
    raise MigrateRejected(label + " is not a regular file: " + path)
  }
  try {
    @fs.read_text(path)
  } catch {
    _ => raise MigrateRejected(label + " could not be read: " + path)
  }
}

///|
async fn write_output_file(path : String, content : String) -> Unit raise MigrateError {
  let exists = try {
    @fs.exists(path)
  } catch {
    _ => raise MigrateRejected("output file could not be checked: " + path)
  }
  if exists {
    raise MigrateRejected("output file already exists: " + path)
  }
  try {
    @fs.write_text(path, content)
  } catch {
    _ => raise MigrateRejected(path + " could not be written")
  }
}

///|
async fn run_bundle(args : Array[String]) -> Int32 {
  if args.length() != 4 {
    println(
      failure_report(
        "bundle",
        "usage: definition-migrate bundle <exportedDefinitions.json> <bundle.json>",
      ).stringify(),
    )
    return 1
  }
  let source_path = args[2]
  let output_path = args[3]
  if source_path == output_path {
    println(failure_report("bundle", "output path must differ from input path").stringify())
    return 1
  }
  let outcome = try {
    let source_text = read_input_file(source_path, "source export")
    let snapshot = parse_published_export(source_text, source_path)
    let bundle = bundle_from_snapshot(snapshot)
    if bundle.definitions.is_empty() {
      raise MigrateRejected("source export contains no PUBLISHED definitions")
    }
    let output_text = bundle_json(bundle).stringify()
    write_output_file(output_path, output_text)
    let codes = bundle.definitions.map(definition => definition.code)
    let report : Json = {
      "format": REPORT_FORMAT,
      "command": "bundle",
      "verify": "PASS",
      "sourceDigest": digest_hex(source_text),
      "bundleDigest": digest_hex(output_text),
      "definitions": int_json(bundle.definitions.length()),
      "codes": Json(codes),
      "errors": Json::array([]),
    }
    Ok(report)
  } catch {
    MigrateRejected(message) => Err(message)
  }
  match outcome {
    Ok(report) => {
      println(report.stringify())
      0
    }
    Err(message) => {
      println(failure_report("bundle", message).stringify())
      1
    }
  }
}

///|
async fn run_plan(args : Array[String]) -> Int32 {
  let outcome = try {
    let allow_breaking = parse_plan_args(args)
    let bundle_text = read_input_file(args[2], "bundle")
    let target_text = read_input_file(args[3], "target export")
    let bundle = parse_bundle(bundle_text, args[2])
    let target = parse_published_export(target_text, args[3])
    let report = build_plan(
      bundle,
      target,
      allow_breaking,
      digest_hex(bundle_text),
      digest_hex(target_text),
    )
    Ok(report)
  } catch {
    MigrateRejected(message) => Err(message)
  }
  match outcome {
    Ok(report) => {
      println(report.stringify())
      if report_passed(report) {
        0
      } else {
        1
      }
    }
    Err(message) => {
      println(failure_report("plan", message).stringify())
      1
    }
  }
}

///|
async fn main {
  let args = @env.args()
  let code = if args.length() < 2 {
    println(
      failure_report(
        "usage",
        "usage: definition-migrate <bundle|plan> ...",
      ).stringify(),
    )
    1
  } else {
    match args[1] {
      "bundle" => run_bundle(args)
      "plan" => run_plan(args)
      _ => {
        println(
          failure_report(
            "usage",
            "usage: definition-migrate <bundle|plan> ...",
          ).stringify(),
        )
        1
      }
    }
  }
  @env.exit(code)
}
