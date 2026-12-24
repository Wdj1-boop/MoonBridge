///|
/// Offline connector SDK CLI. Validates `moonbridge.service-import/v1`
/// documents against the same contract shape used by the backend import flow
/// without connecting to a database, network or model provider.

///|
#derive(Debug)
suberror CliError {
  CliRejected(String, String)
}

///|
const USAGE : String = "usage: connector-sdk validate <service-import.json> [--mode production|test]"

///|
fn failure_report(command : String, code : String, message : String) -> Json {
  let entry : Json = {
    "path": "document",
    "code": code,
    "message": message,
  }
  let report : Json = {
    "format": @connector.connector_report_format(),
    "command": command,
    "verify": "FAIL",
    "errors": Json::array([entry]),
    "warnings": Json::array([]),
  }
  report
}

///|
fn report_verify(report : Json) -> Bool {
  match report {
    Json::Object(map) =>
      match map.get("verify") {
        Some(Json::String(value)) => value == "PASS"
        _ => false
      }
    _ => false
  }
}

///|
fn with_command(report : Json, command : String) -> Json {
  match report {
    Json::Object(map) => {
      let copy = map.copy()
      copy["command"] = @json.to_json(command)
      Json::object(copy)
    }
    _ => report
  }
}

///|
async fn read_input_file(path : String) -> String raise CliError {
  let kind = try {
    @fs.kind(path, follow_symlink=false)
  } catch {
    _ => Unknown
  }
  if !(kind is Regular) {
    raise CliRejected(
      "INPUT_FILE_INVALID",
      "input is not a regular file: " + path,
    )
  }
  let text = try {
    @fs.read_text(path)
  } catch {
    _ => raise CliRejected(
      "INPUT_FILE_INVALID",
      "input could not be read: " + path,
    )
  }
  if text.length() > 1048576 {
    raise CliRejected("INPUT_LIMIT", "input exceeds the 1 MiB limit")
  }
  text
}

///|
async fn run_validate(args : Array[String]) -> Int32 {
  let outcome = try {
    if args.length() != 3 && args.length() != 5 {
      raise CliRejected("USAGE_INVALID", USAGE)
    }
    let path = args[2]
    let mut mode = "production"
    if args.length() == 5 {
      if args[3] != "--mode" {
        raise CliRejected("USAGE_INVALID", "unknown option: " + args[3])
      }
      mode = args[4]
      if !["production", "test"].contains(mode) {
        raise CliRejected("SDK_MODE_INVALID", "mode must be production or test")
      }
    }
    let text = read_input_file(path)
    let document = try {
      @json.parse(text, reject_duplicate_keys=true)
    } catch {
      _ => raise CliRejected("IMPORT_DOCUMENT_INVALID", "input is not valid JSON")
    }
    let digest = @kernel.sha256_hex(@utf8.encode(text)[:])
    let report = @connector.validate_service_import(
      document,
      mode=mode,
      source_digest=digest,
    )
    Ok(with_command(report, "validate"))
  } catch {
    CliRejected(code, message) => Err((code, message))
  }
  match outcome {
    Ok(report) => {
      println(report.stringify())
      if report_verify(report) {
        0
      } else {
        1
      }
    }
    Err((code, message)) => {
      println(failure_report("validate", code, message).stringify())
      1
    }
  }
}

///|
async fn main {
  let args = @env.args()
  let code = if args.length() < 2 {
    println(failure_report("usage", "USAGE_INVALID", USAGE).stringify())
    1
  } else if args[1] == "validate" {
    run_validate(args)
  } else {
    println(failure_report("usage", "USAGE_INVALID", USAGE).stringify())
    1
  }
  @env.exit(code)
}
