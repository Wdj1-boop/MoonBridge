///| Minimal S3-compatible client for MinIO with AWS Signature V4.

let minio_hex_lower_digits : ReadOnlyArray[Char] = [
  '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f',
]

let minio_hex_upper_digits : ReadOnlyArray[Char] = [
  '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'A', 'B', 'C', 'D', 'E', 'F',
]

fn hmac_sha256(key : Bytes, data : Bytes) -> Bytes {
  let effectiveKey = if key.length() > 64 {
    @kernel.sha256_digest(key[:])
  } else {
    key
  }
  let keyLen = effectiveKey.length()
  let innerBuf = @buffer.Buffer(capacity=64 + data.length())
  for i in 0..<64 {
    let b = if i < keyLen { effectiveKey[i] ^ 0x36 } else { 0x36 }
    innerBuf.write_byte(b)
  }
  innerBuf.write_bytesview(data[:])
  let innerHash = @kernel.sha256_digest(innerBuf.to_bytes()[:])
  let outerBuf = @buffer.Buffer(capacity=96)
  for i in 0..<64 {
    let b = if i < keyLen { effectiveKey[i] ^ 0x5c } else { 0x5c }
    outerBuf.write_byte(b)
  }
  outerBuf.write_bytesview(innerHash[:])
  @kernel.sha256_digest(outerBuf.to_bytes()[:])
}

fn bytes_hex_lower(data : Bytes) -> String {
  let out = StringBuilder(capacity=data.length() * 2)
  for b in data {
    let v = b.to_int() & 255
    out.write_char(minio_hex_lower_digits[(v >> 4) & 15])
    out.write_char(minio_hex_lower_digits[v & 15])
  }
  out.to_string()
}

fn s3_pad2(value : Int32) -> String {
  if value < 10 { "0" + value.to_string() } else { value.to_string() }
}

///|
/// Pure UTC timestamp formatter for SigV4 from epoch milliseconds.
fn minio_amz_time_from_ms(epochMs : Int64) -> (String, String) {
  let totalSeconds = epochMs / 1000L
  let days = report_schedule_floor_div(totalSeconds, 86400L)
  let secOfDay = totalSeconds - days * 86400L
  let (year, month, day) = report_schedule_civil_from_days(days)
  let hour = (secOfDay / 3600L).to_int()
  let minute = ((secOfDay % 3600L) / 60L).to_int()
  let second = (secOfDay % 60L).to_int()
  let yearStr = year.to_string()
  let yearPadded = if yearStr.length() == 4 { yearStr } else { "0".repeat(4 - yearStr.length()) + yearStr }
  let dateStamp = yearPadded + s3_pad2(month) + s3_pad2(day)
  let amzDate = dateStamp + "T" + s3_pad2(hour) + s3_pad2(minute) + s3_pad2(second) + "Z"
  (amzDate, dateStamp)
}

///|
/// Normalizes a user-entered bucket label to a valid S3 bucket name.
fn s3_normalize_bucket_name(raw : String) -> String {
  let chars : Array[Char] = []
  for c in raw.trim().to_lower().to_array() {
    let code = c.to_int()
    let ok = (code >= 'a'.to_int() && code <= 'z'.to_int()) || (code >= '0'.to_int() && code <= '9'.to_int()) || c == '.' || c == '-'
    if ok {
      chars.push(c)
    } else if (c == '_' || c == ' ') && !chars.is_empty() && chars[chars.length() - 1] != '-' {
      chars.push('-')
    }
    if chars.length() >= 63 { break }
  }
  let mut start = 0
  while start < chars.length() && (chars[start] == '.' || chars[start] == '-') { start += 1 }
  let mut end = chars.length()
  while end > start && (chars[end - 1] == '.' || chars[end - 1] == '-') { end -= 1 }
  let core = if end <= start { "moonbridge" } else { String::from_array(chars[start:end].to_owned()) }
  if core.length() < 3 { "mb-" + core } else { core }
}

fn s3_valid_bucket_name(name : String) -> Bool {
  if name.length() < 3 || name.length() > 63 || name.contains("..") || name.contains(".-") || name.contains("-.") {
    return false
  }
  let chars = name.to_array()
  let firstCode = chars[0].to_int()
  let lastCode = chars[chars.length() - 1].to_int()
  let firstOk = (firstCode >= 'a'.to_int() && firstCode <= 'z'.to_int()) || (firstCode >= '0'.to_int() && firstCode <= '9'.to_int())
  let lastOk = (lastCode >= 'a'.to_int() && lastCode <= 'z'.to_int()) || (lastCode >= '0'.to_int() && lastCode <= '9'.to_int())
  if !firstOk || !lastOk { return false }
  for c in chars {
    let code = c.to_int()
    let ok = (code >= 'a'.to_int() && code <= 'z'.to_int()) || (code >= '0'.to_int() && code <= '9'.to_int()) || c == '.' || c == '-'
    if !ok { return false }
  }
  true
}

fn s3_valid_object_key(key : String) -> Bool {
  if key.is_empty() || key.has_prefix("/") || key.contains("..") || key.has_suffix("/") { return false }
  control_free(key) && key.length() <= 512
}

fn s3_is_uri_unreserved(b : Int, preserveSlash : Bool) -> Bool {
  (b >= 'A'.to_int() && b <= 'Z'.to_int()) ||
    (b >= 'a'.to_int() && b <= 'z'.to_int()) ||
    (b >= '0'.to_int() && b <= '9'.to_int()) ||
    b == '-'.to_int() || b == '.'.to_int() || b == '_'.to_int() || b == '~'.to_int() ||
    (preserveSlash && b == '/'.to_int())
}

fn s3_uri_encode(text : String, preserveSlash : Bool) -> String {
  let out = StringBuilder(capacity=text.length())
  for byte in @utf8.encode(text) {
    let v = byte.to_int() & 255
    if s3_is_uri_unreserved(v, preserveSlash) {
      out.write_char((v).to_char().unwrap_or('a'))
    } else {
      out.write_char('%')
      out.write_char(minio_hex_upper_digits[(v >> 4) & 15])
      out.write_char(minio_hex_upper_digits[v & 15])
    }
  }
  out.to_string()
}

fn minio_s3_canonical_uri(bucket : String, objectKey : String) -> String raise {
  check(s3_valid_bucket_name(bucket), 422, "REPORT_EXPORT_STORAGE_INVALID")
  if objectKey.is_empty() { return "/" + bucket }
  check(s3_valid_object_key(objectKey), 422, "REPORT_EXPORT_STORAGE_INVALID")
  "/" + bucket + "/" + s3_uri_encode(objectKey, true)
}

fn minio_url_authority(url : String) -> String {
  let parts = url.split("://").to_array()
  let rest = if parts.length() == 2 { parts[1].to_owned() } else { url }
  match rest.split("/").to_array().get(0) {
    Some(v) => v.to_owned()
    None => ""
  }
}

///|
/// Pure SigV4 Authorization and x-amz headers for one request.
fn minio_s3_authorization_headers(
  accessKey : String,
  secretKey : String,
  region : String,
  httpMethod : String,
  hostHeader : String,
  canonicalUri : String,
  payloadHash : String,
  amzDate : String,
  dateStamp : String,
  contentType : String,
) -> @http.Headers {
  let signedHeaders = "host;x-amz-content-sha256;x-amz-date"
  let canonicalHeaders = "host:" + hostHeader + "\n" +
    "x-amz-content-sha256:" + payloadHash + "\n" +
    "x-amz-date:" + amzDate + "\n"
  let canonicalRequest = httpMethod + "\n" + canonicalUri + "\n\n" + canonicalHeaders + "\n" +
    signedHeaders + "\n" + payloadHash
  let scope = dateStamp + "/" + region + "/s3/aws4_request"
  let stringToSign = "AWS4-HMAC-SHA256\n" + amzDate + "\n" + scope + "\n" +
    @kernel.sha256_hex(@utf8.encode(canonicalRequest)[:])
  let kDate = hmac_sha256(@utf8.encode("AWS4" + secretKey), @utf8.encode(dateStamp))
  let kRegion = hmac_sha256(kDate, @utf8.encode(region))
  let kService = hmac_sha256(kRegion, @utf8.encode("s3"))
  let kSigning = hmac_sha256(kService, @utf8.encode("aws4_request"))
  let signature = bytes_hex_lower(hmac_sha256(kSigning, @utf8.encode(stringToSign)))
  let headers : @http.Headers = {
    "Authorization": "AWS4-HMAC-SHA256 Credential=" + accessKey + "/" + scope + ", SignedHeaders=" + signedHeaders + ", Signature=" + signature,
    "x-amz-date": amzDate,
    "x-amz-content-sha256": payloadHash,
  }
  if !contentType.is_empty() { headers["Content-Type"] = contentType }
  headers
}

///|
async fn minio_s3_request(
  config : Json,
  region : String,
  httpMethod : String,
  bucket : String,
  objectKey : String,
  body : Bytes,
  contentType : String,
) -> (Int32, Bytes) {
  let rawBase = s(config, "url")
  let endpoint = if rawBase.has_suffix("/") { rawBase[:rawBase.length() - 1].to_owned() } else { rawBase }
  let canonicalUri = minio_s3_canonical_uri(bucket, objectKey)
  let url = endpoint + canonicalUri
  let hostHeader = minio_url_authority(endpoint)
  let (amzDate, dateStamp) = minio_amz_time_from_ms(@env.now().reinterpret_as_int64())
  let payloadHash = @kernel.sha256_hex(body[:])
  let headers = minio_s3_authorization_headers(
    s(config, "username"), s(config, "token"), region, httpMethod, hostHeader,
    canonicalUri, payloadHash, amzDate, dateStamp, contentType,
  )
  headers["Content-Length"] = body.length().to_string()
  outbound_guarded("service", url, async fn() {
    @async.with_timeout(12000, () => {
      let proxy = outbound_proxy(OutboundService, url)
      let conn = @http.request_stream(@http.RequestMethod::Extension(httpMethod), url, headers~, proxy~)
      defer conn.close()
      if body.length() > 0 { conn.write(body) }
      let res = conn.end_request()
      // HTTP semantics: HEAD and 204/304 responses never carry a body. Reading
      // them can block until keep-alive timeout when no Content-Length is sent.
      if httpMethod == "HEAD" || res.code == 204 || res.code == 304 {
        return (res.code, Default::default())
      }
      let buf = @buffer.Buffer()
      while conn.read() is Some(part) {
        check(buf.length() + part.length() <= 33554432, 502, "REPORT_EXPORT_STORAGE_LIMIT")
        buf.write_bytesview(part)
      }
      if res.code >= 500 || res.code == 429 {
        raise Reject(502, "REPORT_EXPORT_STORAGE_UPSTREAM")
      }
      (res.code, buf.to_bytes())
    })
  })
}
