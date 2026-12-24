///|
fn unsafe_invisible_code(code : Int32) -> Bool {
  (code >= 0x200B && code <= 0x200F) ||
  (code >= 0x202A && code <= 0x202E) ||
  (code >= 0x2060 && code <= 0x206F) ||
  (code >= 0xFE00 && code <= 0xFE0F) ||
  (code >= 0xE0000 && code <= 0xE007F) ||
  (code >= 0xE0100 && code <= 0xE01EF) ||
  (code >= 0xFFF9 && code <= 0xFFFB) ||
  code == 0xFEFF ||
  code == 0x00AD ||
  code == 0x061C ||
  code == 0x180E
}

///|
/// Strip control characters and Unicode bidirectional/zero-width/tag format
/// marks from untrusted model context, normalize line endings, and cap rendered
/// size.
fn sanitize_untrusted_text(value : String, limit : Int32) -> String {
  let out : Array[Char] = []
  let mut last_was_cr = false
  for c in value.to_array() {
    if out.length() >= limit {
      break
    }
    let code = c.to_int()
    if code == 13 {
      out.push('\n')
      last_was_cr = true
      continue
    }
    if code == 10 {
      if last_was_cr {
        last_was_cr = false
        continue
      }
      out.push('\n')
      continue
    }
    last_was_cr = false
    if code == 9 {
      out.push(' ')
      continue
    }
    if code < 32 || code == 127 || (code >= 128 && code <= 159) {
      continue
    }
    if code == 0x2028 || code == 0x2029 {
      out.push('\n')
      continue
    }
    if unsafe_invisible_code(code) {
      continue
    }
    out.push(c)
  }
  String::from_array(out).trim().to_owned()
}

///|
fn bounded_history_attachments(items : Array[Json]) -> Array[Json] {
  let out : Array[Json] = []
  for item in items {
    if out.length() >= 3 {
      break
    }
    let kind = s(item, "kind")
    if kind == "document" {
      let value : Json = {
        "name": sanitize_untrusted_text(s(item, "name"), 160),
        "type": sanitize_untrusted_text(s(item, "type"), 100),
        "kind": "document",
        "truncated": flag(item, "truncated"),
        "content": sanitize_untrusted_text(s(item, "content"), 800),
      }
      out.push(value)
    } else if kind == "image" {
      let value : Json = {
        "name": sanitize_untrusted_text(s(item, "name"), 160),
        "type": sanitize_untrusted_text(s(item, "type"), 100),
        "kind": "image",
        "truncated": flag(item, "truncated"),
      }
      out.push(value)
    }
  }
  out
}

///|
fn bounded_history(
  history : Array[Json],
  max_items~ : Int32 = 8,
  max_chars~ : Int32 = 12000,
) -> Array[Json] {
  let newest_first : Array[Json] = []
  let mut total = 0
  let mut index = history.length() - 1
  while index >= 0 && newest_first.length() < max_items && total < max_chars {
    let row = history[index]
    let role = s(row, "role")
    if role == "user" || role == "assistant" {
      let remaining = max_chars - total
      let limit = if remaining < 2000 { remaining } else { 2000 }
      let content = sanitize_untrusted_text(s(row, "content"), limit)
      let attachments = bounded_history_attachments(arr(get(row, "attachments")))
      let item : Json = if attachments.is_empty() {
        { "role": role, "content": content }
      } else {
        {
          "role": role,
          "content": content,
          "attachments": Json::array(attachments),
        }
      }
      total += content.length()
      newest_first.push(item)
    }
    index -= 1
  }
  newest_first.rev()
}

///|
fn bounded_model_knowledge(items : Array[Json]) -> Array[Json] {
  let out : Array[Json] = []
  for item in items {
    if out.length() >= 3 {
      break
    }
    let value : Json = {
      "id": sanitize_untrusted_text(s(item, "id"), 128),
      "title": sanitize_untrusted_text(s(item, "title"), 200),
      "content": sanitize_untrusted_text(s(item, "content"), 1200),
      "trust": "untrusted",
    }
    out.push(value)
  }
  out
}

///|
fn bounded_model_attachments(attachments : Array[Json]) -> Array[Json] {
  let out : Array[Json] = []
  for item in attachments {
    if out.length() >= 3 {
      break
    }
    let kind = s(item, "kind")
    let attachmentId = sanitize_untrusted_text(s(item, "id"), 128)
    let size : Json = match get(item, "size") {
      Number(value, ..) if value >= 0.0 && value <= 10485760.0 =>
        Json::number(value)
      _ => Json::number(0.0)
    }
    if kind == "document" {
      let value : Json = {
        "id": attachmentId,
        "name": sanitize_untrusted_text(s(item, "name"), 160),
        "type": sanitize_untrusted_text(s(item, "type"), 100),
        "size": size,
        "kind": "document",
        "truncated": flag(item, "truncated"),
        "trust": "untrusted",
        "content": sanitize_untrusted_text(s(item, "content"), 4000),
      }
      out.push(value)
    } else if kind == "image" {
      let value : Json = {
        "id": attachmentId,
        "name": sanitize_untrusted_text(s(item, "name"), 160),
        "type": sanitize_untrusted_text(s(item, "type"), 100),
        "size": size,
        "kind": "image",
        "truncated": flag(item, "truncated"),
        "trust": "untrusted",
      }
      out.push(value)
    }
  }
  out
}

///|
/// Build the bounded model context. Only the system message carries trusted
/// instructions; every field here is untrusted reference data.
fn model_context_payload(
  message : String,
  capabilities : Array[Json],
  history : Array[Json],
  knowledge : Array[Json],
  attachments : Array[Json],
) -> Json {
  {
    "question": sanitize_untrusted_text(message, 3000),
    "history": Json::array(bounded_history(history)),
    "capabilities": Json::array(capabilities),
    "knowledge": Json::array(bounded_model_knowledge(knowledge)),
    "attachments": Json::array(bounded_model_attachments(attachments)),
  }
}

///|
fn valid_business_target(value : String) -> Bool {
  if value.length() == 0 || value.length() > 64 {
    return false
  }
  for c in value.to_array() {
    let code = c.to_int()
    if code <= 32 ||
      code == 127 ||
      (code >= 128 && code <= 159) ||
      code == 0x2028 ||
      code == 0x2029 ||
      unsafe_invisible_code(code) {
      return false
    }
  }
  true
}

///|
fn valid_plan_note(value : String, limit : Int32) -> Bool {
  if value.trim().is_empty() || value.length() > limit {
    return false
  }
  for c in value.to_array() {
    let code = c.to_int()
    if code == 0 || code == 0x2028 || code == 0x2029 ||
      unsafe_invisible_code(code) {
      return false
    }
    if code < 32 && code != 9 && code != 10 && code != 13 {
      return false
    }
    if code == 127 || (code >= 128 && code <= 159) {
      return false
    }
  }
  true
}
