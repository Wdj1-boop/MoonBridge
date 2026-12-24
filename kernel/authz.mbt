///| Pure authorization scope intersection, default-deny response projection,
///| post-projection masking and capability discovery (design section 5.1/5.2).

///|
pub fn scope_in(scopes : Array[String], scope : String) -> Bool {
  for item in scopes {
    if item == scope {
      return true
    }
  }
  false
}

///|
pub fn effective_scopes(
  user_scopes : Array[String],
  agent_grants : Array[String],
  task_grants : Array[String],
  capability_scopes : Array[String],
) -> Array[String] {
  let output : Array[String] = []
  for scope in user_scopes {
    if scope_in(agent_grants, scope) && scope_in(task_grants, scope) &&
      scope_in(capability_scopes, scope) && !scope_in(output, scope) {
      output.push(scope)
    }
  }
  output
}

///|
/// Intersect field whitelists across user, Agent, task and interface grants.
/// An empty array means "unrestricted"; restrictions intersect in the order
/// of the first restricted list. A non-empty set of restrictions with an
/// empty intersection is denied, never treated as unrestricted.
pub fn effective_fields(restrictions : Array[Array[String]]) -> (Bool, Array[String]) {
  let active : Array[Array[String]] = []
  for set in restrictions {
    if !set.is_empty() {
      active.push(set)
    }
  }
  if active.is_empty() {
    return (true, [])
  }
  let output : Array[String] = []
  for field in active[0] {
    let mut allowed = true
    for i in 1..<active.length() {
      if !scope_in(active[i], field) {
        allowed = false
      }
    }
    if allowed && !scope_in(output, field) {
      output.push(field)
    }
  }
  (!output.is_empty(), output)
}

///|
pub fn scope_granted(identity : TrustedIdentity, required_scope : String) -> Bool {
  let effective = effective_scopes(
    identity.user_scopes,
    identity.agent_grants,
    identity.task_grants,
    [required_scope],
  )
  scope_in(effective, required_scope)
}

///|
pub fn discover_capabilities(identity : TrustedIdentity) -> Array[CapabilitySpec] {
  let output : Array[CapabilitySpec] = []
  for spec in p0_capabilities() {
    if scope_granted(identity, spec.scope) {
      output.push(spec)
    }
  }
  output
}

///|
fn projection_relevant(prefix : String, readable_fields : Array[String]) -> Bool {
  for field in readable_fields {
    if field == prefix || field.has_prefix(prefix + ".") || prefix.has_prefix(field + ".") {
      return true
    }
  }
  false
}

///|
fn path_allowed(path : String, readable_fields : Array[String]) -> Bool {
  for field in readable_fields {
    if field == path || path.has_prefix(field + ".") {
      return true
    }
  }
  false
}

///|
fn project_value(
  value : Json,
  prefix : String,
  readable_fields : Array[String],
) -> Json? {
  if prefix != "" && !projection_relevant(prefix, readable_fields) {
    return None
  }
  match value {
    Json::Object(map) => {
      let output : Map[String, Json] = Map([])
      for key, child in map {
        let child_prefix = if prefix == "" { key } else { prefix + "." + key }
        match project_value(child, child_prefix, readable_fields) {
          Some(projected) => output[key] = projected
          None => ()
        }
      }
      Some(Json::object(output))
    }
    Json::Array(items) => {
      let output : Array[Json] = []
      for item in items {
        match project_value(item, prefix, readable_fields) {
          Some(projected) => output.push(projected)
          None => ()
        }
      }
      Some(Json::array(output))
    }
    _ => if path_allowed(prefix, readable_fields) { Some(value) } else { None }
  }
}

///|
fn mask_string(kind : MaskKind, value : String) -> String {
  match kind {
    Redact => "***"
    Last4 => {
      let chars = value.to_array()
      let len = chars.length()
      if len <= 4 {
        "***"
      } else {
        let tail : Array[Char] = []
        for i in (len - 4)..<len {
          tail.push(chars[i])
        }
        "***" + String::from_array(tail)
      }
    }
    Email => {
      let chars = value.to_array()
      let mut at = -1
      for i in 0..<chars.length() {
        if chars[i].to_int() == 64 {
          at = i
        }
      }
      if at > 0 {
        let domain : Array[Char] = []
        for i in at..<chars.length() {
          domain.push(chars[i])
        }
        "***" + String::from_array(domain)
      } else {
        "***"
      }
    }
  }
}

///|
fn masking_for(path : String, rules : Array[MaskRule]) -> MaskKind? {
  for rule in rules {
    if rule.path == path {
      return Some(rule.kind)
    }
  }
  None
}

///|
fn apply_masking(
  value : Json,
  prefix : String,
  rules : Array[MaskRule],
) -> Json {
  match value {
    Json::Object(map) => {
      let output : Map[String, Json] = Map([])
      for key, child in map {
        let child_prefix = if prefix == "" { key } else { prefix + "." + key }
        output[key] = apply_masking(child, child_prefix, rules)
      }
      Json::object(output)
    }
    Json::Array(items) => {
      let output : Array[Json] = []
      for item in items {
        output.push(apply_masking(item, prefix, rules))
      }
      Json::array(output)
    }
    Json::String(text) =>
      match masking_for(prefix, rules) {
        Some(kind) => Json::string(mask_string(kind, text))
        None => Json::string(text)
      }
    _ => value
  }
}

///|
/// Default-deny white-list projection applied recursively to objects and
/// arrays, followed by masking. Unlisted fields are omitted (never leaked).
pub fn project_readable(
  value : Json,
  readable_fields : Array[String],
  masking : Array[MaskRule],
) -> Json {
  let projected = match project_value(value, "", readable_fields) {
    Some(result) => result
    None => Json::object(Map([]))
  }
  apply_masking(projected, "", masking)
}
