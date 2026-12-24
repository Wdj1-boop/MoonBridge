///|
/// Minimal W3C Trace Context (`traceparent`) validation and propagation so
/// request traces can be correlated with OpenTelemetry-compatible collectors
/// without adding an external dependency.
fn trace_hex_segment(value : String, length : Int32) -> Bool {
  value.length() == length &&
  value.iter().all(c => (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))
}

///|
fn trace_hex_is_zero(value : String) -> Bool {
  value.iter().all(c => c == '0')
}

///|
fn traceparent_valid(value : String) -> Bool {
  if value.length() != 55 {
    return false
  }
  let parts = value.split("-").collect()
  if parts.length() != 4 {
    return false
  }
  let version = parts[0].to_owned()
  let trace_id = parts[1].to_owned()
  let parent_id = parts[2].to_owned()
  let flags = parts[3].to_owned()
  version == "00" &&
  trace_hex_segment(trace_id, 32) &&
  !trace_hex_is_zero(trace_id) &&
  trace_hex_segment(parent_id, 16) &&
  !trace_hex_is_zero(parent_id) &&
  trace_hex_segment(flags, 2)
}

///|
fn trace_random_hex(
  bytes : Bytes?,
  offset : Int32,
  nibbles : Int32,
  fallback : UInt64,
) -> String {
  let alphabet = "0123456789abcdef".to_array()
  let result : Array[Char] = []
  for i in 0..<nibbles {
    let byte_index = offset + i / 2
    let nibble = match bytes {
      Some(data) if byte_index >= 0 && byte_index < data.length() => {
        let raw = data[byte_index].to_int()
        if i % 2 == 0 { raw / 16 } else { raw % 16 }
      }
      _ => ((fallback >> ((i % 16) * 4)) & 15UL).to_int()
    }
    result.push(alphabet[nibble % 16])
  }
  String::from_array(result)
}

///|
fn trace_nonzero_hex(value : String) -> String {
  if trace_hex_is_zero(value) {
    value[:value.length() - 1].to_owned() + "1"
  } else {
    value
  }
}

///|
/// Build the outgoing `traceparent` for one request. A valid incoming context
/// keeps its trace id and sampling flags while receiving a new span id;
/// otherwise a fresh root context is generated. Invalid input is ignored.
fn traceparent_next(
  incoming : String,
  random : Bytes?,
  now_ms : UInt64,
) -> String {
  let valid = traceparent_valid(incoming)
  let parts = if valid { incoming.split("-").collect() } else { [] }
  let trace_id = if valid {
    parts[1].to_owned()
  } else {
    trace_nonzero_hex(trace_random_hex(random, 0, 32, now_ms))
  }
  let span_id = trace_nonzero_hex(
    trace_random_hex(random, 16, 16, now_ms ^ 0x9e3779b97f4a7c15UL),
  )
  let flags = if valid { parts[3].to_owned() } else { "01" }
  "00-" + trace_id + "-" + span_id + "-" + flags
}
