///| Strict RFC 3339 timestamp parsing for envelope deadlines (no regex; linear scan).

///|
fn parse_digits(chars : Array[Char], start : Int, count : Int) -> Int64 {
  let mut value = 0L
  for i in 0..<count {
    let code = chars[start + i].to_int()
    if code < 48 || code > 57 {
      return -1L
    }
    value = value * 10L + (code - 48).to_int64()
  }
  value
}

///|
fn is_leap_year(year : Int64) -> Bool {
  (year % 4L == 0L) && (year % 100L != 0L || year % 400L == 0L)
}

///|
fn days_in_month(year : Int64, month : Int64) -> Int64 {
  match month {
    1L | 3L | 5L | 7L | 8L | 10L | 12L => 31L
    4L | 6L | 9L | 11L => 30L
    2L => if is_leap_year(year) { 29L } else { 28L }
    _ => 0L
  }
}

///|
/// Days since 1970-01-01 using Howard Hinnant's civil-date algorithm.
fn days_from_civil(year : Int64, month : Int64, day : Int64) -> Int64 {
  let y = if month <= 2L { year - 1L } else { year }
  let era = y / 400L
  let yoe = y - era * 400L
  let mp = if month > 2L { month - 3L } else { month + 9L }
  let doy = (153L * mp + 2L) / 5L + day - 1L
  let doe = yoe * 365L + yoe / 4L - yoe / 100L + doy
  era * 146097L + doe - 719468L
}

///|
/// Parse a timezone-qualified RFC 3339 timestamp into epoch milliseconds.
/// Leap seconds (second=60) and missing timezone offsets are rejected.
pub fn parse_rfc3339_ms(input : String) -> Result[Int64, ErrorCode] {
  let chars = input.to_array()
  let len = chars.length()
  if len < 20 || len > 40 {
    return Err(SCHEMA_INVALID)
  }
  if chars[4].to_int() != 45 || chars[7].to_int() != 45 ||
    (chars[10].to_int() != 84 && chars[10].to_int() != 116) ||
    chars[13].to_int() != 58 || chars[16].to_int() != 58 {
    return Err(SCHEMA_INVALID)
  }
  let year = parse_digits(chars, 0, 4)
  let month = parse_digits(chars, 5, 2)
  let day = parse_digits(chars, 8, 2)
  let hour = parse_digits(chars, 11, 2)
  let minute = parse_digits(chars, 14, 2)
  let second = parse_digits(chars, 17, 2)
  if year < 1970L || year > 9999L || month < 1L || month > 12L ||
    day < 1L || day > days_in_month(year, month) ||
    hour < 0L || hour > 23L || minute < 0L || minute > 59L ||
    second < 0L || second > 59L {
    return Err(SCHEMA_INVALID)
  }
  let mut index = 19
  let mut millis = 0L
  if index < len && chars[index].to_int() == 46 {
    index = index + 1
    let mut digits = 0
    let mut scale = 100L
    while index < len && chars[index].to_int() >= 48 && chars[index].to_int() <= 57 {
      if digits < 3 {
        millis = millis + (chars[index].to_int() - 48).to_int64() * scale
        scale = scale / 10L
      }
      digits = digits + 1
      index = index + 1
    }
    if digits == 0 || digits > 9 {
      return Err(SCHEMA_INVALID)
    }
  }
  if index >= len {
    return Err(SCHEMA_INVALID)
  }
  let zone = chars[index].to_int()
  let mut offset_minutes = 0L
  if zone == 90 || zone == 122 {
    if index + 1 != len {
      return Err(SCHEMA_INVALID)
    }
  } else if zone == 43 || zone == 45 {
    if index + 6 != len || chars[index + 3].to_int() != 58 {
      return Err(SCHEMA_INVALID)
    }
    let zone_hour = parse_digits(chars, index + 1, 2)
    let zone_minute = parse_digits(chars, index + 4, 2)
    if zone_hour < 0L || zone_hour > 23L || zone_minute < 0L || zone_minute > 59L {
      return Err(SCHEMA_INVALID)
    }
    offset_minutes = zone_hour * 60L + zone_minute
    if zone == 45 {
      offset_minutes = -offset_minutes
    }
  } else {
    return Err(SCHEMA_INVALID)
  }
  let days = days_from_civil(year, month, day)
  let seconds = days * 86400L + hour * 3600L + minute * 60L + second
  Ok(seconds * 1000L + millis - offset_minutes * 60000L)
}
