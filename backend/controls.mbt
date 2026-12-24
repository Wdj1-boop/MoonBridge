///|
/// Granular kill switches shared by the HTTP layer and the write state machine.
/// An empty string returned by `control_block` means the action is allowed;
/// otherwise the stable error code is reported to the caller.
fn write_killed(cfg : Json, capability : String) -> Bool {
  !capability.is_empty() &&
  strings(get(cfg, "capability_write_kills")).contains(capability)
}

///|
fn control_block(cfg : Json, action : String, capability : String) -> String {
  match action {
    "task" => if flag(cfg, "stop_new_tasks") { "TASKS_PAUSED" } else { "" }
    "dryrun" =>
      if write_killed(cfg, capability) {
        "CAPABILITY_PAUSED"
      } else if flag(cfg, "stop_new_dryrun") {
        "DRYRUN_PAUSED"
      } else {
        ""
      }
    "commit" =>
      if write_killed(cfg, capability) {
        "CAPABILITY_PAUSED"
      } else if flag(cfg, "writes") {
        ""
      } else {
        "WRITE_PAUSED"
      }
    _ => ""
  }
}

///|
fn enforce_control(cfg : Json, action : String, capability : String) -> Unit raise {
  let code = control_block(cfg, action, capability)
  if !code.is_empty() {
    raise Reject(409, code)
  }
}

///|
fn control_view(cfg : Json) -> Json {
  let kills = strings(get(cfg, "capability_write_kills"))
  let view : Json = {
    "writes": flag(cfg, "writes"),
    "stopNewTasks": flag(cfg, "stop_new_tasks"),
    "stopNewDryrun": flag(cfg, "stop_new_dryrun"),
    "capabilityWriteKills": Json::array(kills.map(code => Json::string(code))),
    "revision": n(cfg, "revision"),
  }
  view
}

///|
fn valid_control_code(code : String) -> Bool {
  let length = code.length()
  if length == 0 || length > 120 {
    return false
  }
  code.iter().all(c => {
    (c >= 'a' && c <= 'z') ||
    (c >= 'A' && c <= 'Z') ||
    (c >= '0' && c <= '9') ||
    c == '.' ||
    c == '_' ||
    c == '-' ||
    c == ':'
  })
}

///|
/// Validates a partial control update. Only known switches are accepted, every
/// value must have the documented JSON type and capability codes are dedupe
/// normalized so repeated submissions stay idempotent.
fn control_update(b : Json) -> Json raise {
  let source = obj(b)
  let update : Map[String, Json] = Map([])
  for key, value in source {
    match key {
      "writes" | "stopNewTasks" | "stopNewDryrun" => {
        check(value is True || value is False, 422, "INVALID_CONTROL")
        update[key] = value
      }
      "capabilityWriteKills" => {
        let codes = match value {
          Array(items) => items
          _ => raise Reject(422, "INVALID_CONTROL")
        }
        check(codes.length() <= 128, 422, "INVALID_CONTROL")
        let seen : Map[String, Bool] = Map([])
        let normalized : Array[Json] = []
        for item in codes {
          let code = match item {
            String(text) => text
            _ => raise Reject(422, "INVALID_CONTROL")
          }
          check(valid_control_code(code), 422, "INVALID_CONTROL")
          if !seen.contains(code) {
            seen[code] = true
            normalized.push(Json::string(code))
          }
        }
        update["capabilityWriteKills"] = Json::array(normalized)
      }
      _ => raise Reject(422, "INVALID_CONTROL")
    }
  }
  check(update.length() > 0, 422, "INVALID_CONTROL")
  Json::object(update)
}
