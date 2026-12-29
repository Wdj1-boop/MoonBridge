///| RFC 8785 JSON Canonicalization Scheme (JCS) subset implementation with
///| linear-time escaping, UTF-16 code-unit key ordering and explicit Unicode
///| normalization port. No regex or catastrophic-backtracking engine is used.

///|
pub fn is_valid_utf16_string(value : String) -> Bool {
  let units = value.code_units()
  let len = units.length()
  let mut i = 0
  while i < len {
    let u = units[i].to_int()
    if u >= 0xD800 && u <= 0xDBFF {
      if i + 1 >= len {
        return false
      }
      let low = units[i + 1].to_int()
      if low < 0xDC00 || low > 0xDFFF {
        return false
      }
      i = i + 2
    } else if u >= 0xDC00 && u <= 0xDFFF {
      return false
    } else {
      i = i + 1
    }
  }
  true
}

///|
fn jcs_append_string(buf : @buffer.Buffer, value : String) -> Result[Unit, ErrorCode] {
  let units = value.code_units()
  let len = units.length()
  let hex_digits = "0123456789abcdef"
  buf.write_byte(34)
  let mut start = 0
  let mut i = 0
  while i < len {
    let code = units[i].to_int()
    if code >= 0xD800 && code <= 0xDBFF {
      if i + 1 >= len {
        return Err(SCHEMA_INVALID)
      }
      let low = units[i + 1].to_int()
      if low < 0xDC00 || low > 0xDFFF {
        return Err(SCHEMA_INVALID)
      }
      i += 2
      continue
    }
    if code >= 0xDC00 && code <= 0xDFFF {
      return Err(SCHEMA_INVALID)
    }
    if code == 34 || code == 92 || code < 32 {
      if i > start {
        buf.write_string_utf8(value[start:i])
      }
      if code == 34 {
        buf.write_bytesview(b"\\\"")
      } else if code == 92 {
        buf.write_bytesview(b"\\\\")
      } else if code == 8 {
        buf.write_bytesview(b"\\b")
      } else if code == 9 {
        buf.write_bytesview(b"\\t")
      } else if code == 10 {
        buf.write_bytesview(b"\\n")
      } else if code == 12 {
        buf.write_bytesview(b"\\f")
      } else if code == 13 {
        buf.write_bytesview(b"\\r")
      } else {
        buf.write_bytesview(b"\\u00")
        let high = (code >> 4) & 0x0F
        let low = code & 0x0F
        buf.write_char_utf8(hex_digits.get_char(high).unwrap())
        buf.write_char_utf8(hex_digits.get_char(low).unwrap())
      }
      i += 1
      start = i
    } else {
      i += 1
    }
  }
  if start < len {
    buf.write_string_utf8(value[start:len])
  }
  buf.write_byte(34)
  Ok(())
}

///|
fn jcs_write_value(
  buf : @buffer.Buffer,
  value : Json,
  depth : Int,
) -> Result[Unit, ErrorCode] {
  if depth > 64 {
    return Err(SCHEMA_INVALID)
  }
  match value {
    Json::Null => {
      buf.write_bytesview(b"null")
      Ok(())
    }
    Json::True => {
      buf.write_bytesview(b"true")
      Ok(())
    }
    Json::False => {
      buf.write_bytesview(b"false")
      Ok(())
    }
    Json::Number(number, ..) => {
      if !number.is_finite() {
        return Err(SCHEMA_INVALID)
      }
      buf.write_string_utf8(number.to_string())
      Ok(())
    }
    Json::String(text) => jcs_append_string(buf, text)
    Json::Array(items) => {
      buf.write_byte(91)
      let mut first = true
      for item in items {
        if !first {
          buf.write_byte(44)
        }
        first = false
        match jcs_write_value(buf, item, depth + 1) {
          Ok(_) => ()
          Err(err) => return Err(err)
        }
      }
      buf.write_byte(93)
      Ok(())
    }
    Json::Object(map) => {
      buf.write_byte(123)
      let keys : Array[String] = []
      for key, _ in map {
        keys.push(key)
      }
      keys.sort_by(fn(a : String, b : String) -> Int32 {
        a.lexical_compare(b)
      })
      let mut first = true
      for key in keys {
        if !first {
          buf.write_byte(44)
        }
        first = false
        match jcs_append_string(buf, key) {
          Ok(_) => ()
          Err(err) => return Err(err)
        }
        buf.write_byte(58)
        let child = match map.get(key) {
          Some(value) => value
          None => return Err(SCHEMA_INVALID)
        }
        match jcs_write_value(buf, child, depth + 1) {
          Ok(_) => ()
          Err(err) => return Err(err)
        }
      }
      buf.write_byte(125)
      Ok(())
    }
  }
}

///|
/// Canonical UTF-8 bytes for RFC 8785 hashing callers. Avoids decoding the
/// canonical buffer to a String only to re-encode it for the hash.
pub fn canonicalize_jcs_bytes(value : Json) -> Result[Bytes, ErrorCode] {
  let buf = @buffer.Buffer::Buffer(capacity=128)
  match jcs_write_value(buf, value, 0) {
    Ok(_) => ()
    Err(err) => return Err(err)
  }
  Ok(buf.to_bytes())
}

///|
pub fn canonicalize_jcs(value : Json) -> Result[String, ErrorCode] {
  match canonicalize_jcs_bytes(value) {
    Ok(bytes) => {
      try {
        Ok(@utf8.decode(bytes))
      } catch {
        _ => Err(SCHEMA_INVALID)
      }
    }
    Err(err) => Err(err)
  }
}

///|
fn[N : NormalizerPort] normalize_json_value(
  normalizer : N,
  value : Json,
  depth : Int,
) -> Result[Json, ErrorCode] {
  if depth > 64 {
    return Err(SCHEMA_INVALID)
  }
  match value {
    Json::String(text) => {
      let normalized = match NormalizerPort::normalize(normalizer, text) {
        Ok(value) => value
        Err(err) => return Err(err)
      }
      Ok(Json::string(normalized))
    }
    Json::Array(items) => {
      let output : Array[Json] = []
      for item in items {
        let normalized = match normalize_json_value(normalizer, item, depth + 1) {
          Ok(value) => value
          Err(err) => return Err(err)
        }
        output.push(normalized)
      }
      Ok(Json::array(output))
    }
    Json::Object(map) => {
      let output : Map[String, Json] = Map([])
      for key, child in map {
        let normalized_key = match NormalizerPort::normalize(normalizer, key) {
          Ok(value) => value
          Err(err) => return Err(err)
        }
        if output.contains(normalized_key) {
          return Err(SCHEMA_INVALID)
        }
        let normalized_child = match normalize_json_value(normalizer, child, depth + 1) {
          Ok(value) => value
          Err(err) => return Err(err)
        }
        output[normalized_key] = normalized_child
      }
      Ok(Json::object(output))
    }
    Json::Null | Json::True | Json::False | Json::Number(_, ..) => Ok(value)
  }
}

///|
pub fn[N : NormalizerPort] normalize_json(
  normalizer : N,
  value : Json,
) -> Result[Json, ErrorCode] {
  normalize_json_value(normalizer, value, 0)
}

///|
/// Normalize (through injected Unicode port), canonicalize with JCS and hash
/// through the injected Hasher port.
pub fn[N : NormalizerPort, H : Hasher] canonical_params_hash(
  normalizer : N,
  hasher : H,
  params : Json,
) -> Result[String, ErrorCode] {
  let normalized = match normalize_json(normalizer, params) {
    Ok(value) => value
    Err(err) => return Err(err)
  }
  let canonical = match canonicalize_jcs_bytes(normalized) {
    Ok(value) => value
    Err(err) => return Err(err)
  }
  Ok(Hasher::digest(hasher, canonical))
}

///|
pub fn[H : Hasher] canonical_json_hash(hasher : H, value : Json) -> Result[String, ErrorCode] {
  let canonical = match canonicalize_jcs_bytes(value) {
    Ok(value) => value
    Err(err) => return Err(err)
  }
  Ok(Hasher::digest(hasher, canonical))
}
