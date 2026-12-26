///| Bounded multipart/related (MTOM) parser. Binary parts never pass through
///| UTF-8 decoding; only XML and small MIME headers are decoded as text.

///|
fn bytes_find(haystack : Bytes, needle : Bytes, start : Int) -> Int {
  if start < 0 || start > haystack.length() { return -1 }
  match haystack[start:].find(needle) {
    Some(index) => start + index
    None => -1
  }
}

///|
fn skip_crlf(body : Bytes, index : Int) -> Int {
  if index + 2 <= body.length() && body[index] == 13 && body[index + 1] == 10 { index + 2 } else { index }
}

///|
fn mime_headers(raw : String) -> Map[String, String] {
  let headers : Map[String, String] = Map([])
  for line in raw.split("\r\n").to_array() {
    let parts = line.split(":").to_array()
    if parts.length() >= 2 {
      let key = parts[0].trim().to_lower().to_owned()
      headers[key] = parts[1:].to_owned().join(":")
    }
  }
  headers
}

///|
fn mtom_boundary(contentType : String) -> String raise {
  check(contentType.to_lower().has_prefix("multipart/related"), 422, "SOAP_NOT_MULTIPART")
  for part in contentType.split(";").to_array() {
    let trimmed = part.trim()
    if trimmed.has_prefix("boundary=") {
      let mut boundary = trimmed[9:].to_owned().trim().to_owned()
      if boundary.has_prefix("\"") && boundary.has_suffix("\"") && boundary.length() >= 2 { boundary = boundary[1:boundary.length() - 1].to_owned() }
      check(!boundary.is_empty() && boundary.length() <= 70 && !boundary.contains("\r") && !boundary.contains("\n"), 422, "SOAP_BOUNDARY_INVALID")
      return boundary
    }
  }
  check(false, 422, "SOAP_BOUNDARY_REQUIRED")
  ""
}

///|
fn mtom_part_bytes(part : Bytes, encoding : String) -> Bytes raise {
  if encoding.to_lower() == "base64" { @base64.decode(@utf8.decode(part), ignore_whitespace=true) } else { part }
}

///|
fn parse_mtom(body : Bytes, contentType : String, includeAttachments : Bool) -> (String, Array[Json]) raise {
  check(body.length() <= 1048576, 502, "SOAP_RESPONSE_LIMIT")
  let boundary = mtom_boundary(contentType)
  let marker = @utf8.encode("--" + boundary)
  let first = bytes_find(body, marker, 0)
  check(first >= 0, 502, "SOAP_MULTIPART_INVALID")
  let mut cursor = first
  let mut xml = ""
  let attachments : Array[Json] = []
  let mut finished = false
  for index in 0..<16 {
    if finished { break }
    let headerStart = skip_crlf(body, cursor + marker.length())
    let headerEnd = bytes_find(body, @utf8.encode("\r\n\r\n"), headerStart)
    check(headerEnd >= 0, 502, "SOAP_MIME_HEADER_NOT_FOUND")
    check(headerEnd - headerStart <= 8192, 502, "SOAP_MIME_HEADER_LIMIT")
    let headers = mime_headers(@utf8.decode(body[headerStart:headerEnd]))
    let dataStart = headerEnd + 4
    let next = bytes_find(body, @utf8.encode("\r\n" + "--" + boundary), dataStart)
    check(next >= dataStart, 502, "SOAP_MULTIPART_INVALID")
    let encoding = headers.get("content-transfer-encoding").unwrap_or("binary").trim().to_lower().to_owned()
    let bytes = mtom_part_bytes(body[dataStart:next].to_owned(), encoding)
    let partType = headers.get("content-type").unwrap_or("application/octet-stream").trim().to_lower().to_owned()
    if xml.is_empty() && (partType.has_prefix("application/xop+xml") || partType.has_prefix("text/xml")) {
      xml = @utf8.decode(bytes)
    } else {
      check(bytes.length() <= 262144, 502, "SOAP_ATTACHMENT_LIMIT")
      check(!includeAttachments || bytes.length() <= 65536, 422, "SOAP_ATTACHMENT_INLINE_LIMIT")
      let cid = headers.get("content-id").unwrap_or("part-" + index.to_string()).trim().replace_all(old="<", new="").replace_all(old=">", new="")
      let encoded = @base64.encode(bytes)
      let sha = str(db("select to_jsonb(encode(sha256(decode($1::jsonb->>'encoded','base64')),'hex'))", args={ "encoded": encoded }))
      let base : Json = { "cid": cid, "contentType": partType, "size": bytes.length(), "sha256": sha }
      attachments.push(if includeAttachments { join(base, { "contentBase64": encoded }) } else { base })
    }
    let after = next + 2 + marker.length()
    if after + 2 <= body.length() && body[after] == 45 && body[after + 1] == 45 {
      finished = true
    } else {
      cursor = next + 2
    }
  }
  check(finished && !xml.is_empty(), 502, "SOAP_MULTIPART_INVALID")
  (xml, attachments)
}
