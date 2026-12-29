///| Bounded SOAP adapter for reviewed flat or nested Genero result rows.

///|
fn xml_local_name(name : String) -> String {
  let parts = name.split(":").to_array()
  parts[parts.length() - 1].to_owned()
}

///|
fn xml_unescape(value : String) -> String {
  value.replace_all(old="&lt;", new="<").replace_all(old="&gt;", new=">").replace_all(old="&quot;", new="\"").replace_all(old="&apos;", new="'").replace_all(old="&amp;", new="&")
}

///|
fn xml_escape(value : String) -> String {
  value.replace_all(old="&", new="&amp;").replace_all(old="<", new="&lt;").replace_all(old=">", new="&gt;").replace_all(old="\"", new="&quot;").replace_all(old="'", new="&apos;")
}

///|
fn put_xml_path(root : Map[String, Json], path : Array[String], value : Json) -> Unit raise {
  check(!path.is_empty() && path.length() <= 16, 502, "SOAP_XML_DEPTH_LIMIT")
  let key = path[0]
  if path.length() == 1 {
    if root.contains(key) {
      let old = root[key]
      root[key] = if old is Array(_) { Json::array(arr(old) + [value]) } else { Json::array([old, value]) }
    } else {
      root[key] = value
    }
    return
  }
  let child = root.get(key).unwrap_or(Json::object(Map([])))
  check(child is Object(_), 502, "SOAP_XML_PATH_CONFLICT")
  let nested = obj(child)
  put_xml_path(nested, path[1:].to_owned(), value)
  root[key] = Json::object(nested)
}

///|
fn json_path(value : Json, path : String) -> Json {
  let mut current = value
  for part in path.split(".").to_array() {
    if part.is_empty() { return @json.null }
    current = get(current, part.to_owned())
  }
  current
}

///|
fn parse_soap_rows(xml : String, itemTag : String) -> Array[Json] raise {
  check(xml.length() <= 1048576 && !itemTag.is_empty(), 502, "SOAP_RESPONSE_INVALID")
  let rows : Array[Json] = []
  let stack : Array[String] = []
  let mut current : Map[String, Json] = Map([])
  let mut inside = false
  let mut itemDepth = -1
  let single : Map[String, Json] = Map([])
  let mut lastEnd = 0
  let tokens = re"<(/?)([A-Za-z_][A-Za-z0-9_:]*)[^>]*>"
  for matched in tokens.find(xml) {
    let start = matched.before().length()
    let raw = matched.content().to_owned()
    let finish = start + raw.length()
    let text = xml_unescape(xml[lastEnd:start].to_owned().trim().to_owned())
    if !text.is_empty() && !stack.is_empty() {
      let field = xml_local_name(stack[stack.length() - 1])
      if inside {
        let path : Array[String] = []
        for index in (itemDepth + 1)..<stack.length() { path.push(xml_local_name(stack[index])) }
        put_xml_path(current, path, @json.to_json(text))
      } else {
        single[field] = @json.to_json(text)
      }
    }
    let closing = raw.has_prefix("</")
    let fullName = matched.group(2).unwrap().to_owned()
    let localName = xml_local_name(fullName)
    if closing {
      check(!stack.is_empty() && stack[stack.length() - 1] == fullName, 502, "SOAP_XML_MISMATCH")
      ignore(stack.pop())
      if localName == itemTag {
        check(inside, 502, "SOAP_XML_MISMATCH")
        rows.push(Json::object(current))
        current = Map([])
        inside = false
        itemDepth = -1
        check(rows.length() <= 1000, 502, "SOAP_ROW_LIMIT")
      }
    } else {
      if localName == itemTag {
        check(!inside, 502, "SOAP_NESTED_ITEMS_UNSUPPORTED")
        inside = true
        current = Map([])
        itemDepth = stack.length()
      }
      if !raw.trim().has_suffix("/>") { stack.push(fullName) }
    }
    lastEnd = finish
  }
  check(stack.is_empty() && !inside, 502, "SOAP_XML_MISMATCH")
  if itemTag == "__single__" { rows.push(Json::object(single)) }
  rows
}

///|
fn valid_xml_name(value : String) -> Bool {
  match re"^[A-Za-z_][A-Za-z0-9_]*$".execute(value) {
    Some(_) => true
    None => false
  }
}

///|
fn soap_envelope(operation : String, ns : String, input : Json) -> String raise {
  check(valid_xml_name(operation) && !ns.is_empty() && ns.length() <= 500 && !ns.contains("\"") && !ns.contains("<"), 422, "SOAP_CONTRACT_INVALID")
  let mut fields = ""
  for key, value in obj(input) {
    check(valid_xml_name(key), 422, "SOAP_INPUT_FIELD_INVALID")
    let text = if str(value).is_empty() { value.stringify() } else { str(value) }
    fields = fields + "<" + key + ">" + xml_escape(text) + "</" + key + ">"
  }
  "<soap:Envelope xmlns:soap=\"http://schemas.xmlsoap.org/soap/envelope/\" xmlns:tns=\"" + xml_escape(ns) + "\"><soap:Body><tns:" + operation + ">" + fields + "</tns:" + operation + "></soap:Body></soap:Envelope>"
}

///|
async fn invoke_genero_soap(a : Json, row : Json, input : Json) -> Json {
  let mapping = get(row, "response_mapping")
  check(flag(mapping, "endpointVerified"), 422, "SOAP_ENDPOINT_NOT_VERIFIED")
  let operation = required(mapping, "operation", limit=190)
  let ns = required(mapping, "namespace", limit=500)
  let itemTag = required(mapping, "itemTag", limit=100)
  let action = s(mapping, "soapAction")
  check(valid_xml_name(itemTag) && !ns.contains("\r") && !ns.contains("\n") && action.length() <= 500 && !action.contains("\r") && !action.contains("\n"), 422, "SOAP_CONTRACT_INVALID")
  let envelope = soap_envelope(operation, ns, input)
  let token = if s(row, "auth_type") == "bearer" { s(row, "credential") } else { "" }
  let (status, bytes, responseType) = business_request_bytes(a, s(row, "service_id"), s(row, "scope"), "POST", s(row, "base_url") + s(row, "path"), token, "text/xml; charset=utf-8", envelope, soapAction=action)
  check(status >= 200 && status < 300, 502, "INTERFACE_HTTP_STATUS")
  let (raw, attachments) = if responseType.to_lower().has_prefix("multipart/related") { parse_mtom(bytes, responseType, flag(mapping, "includeAttachments")) } else { (@utf8.decode(bytes), []) }
  check(!raw.contains("soap:Fault") && !raw.contains("SOAP-ENV:Fault"), 502, "SOAP_UPSTREAM_FAULT")
  let rows = parse_soap_rows(raw, itemTag)
  let departmentField = s(mapping, "departmentField")
  if !departmentField.is_empty() {
    for item in rows { check(str(json_path(item, departmentField)) == s(a, "department"), 502, "RESPONSE_SCOPE_MISMATCH") }
  }
  { "items": Json::array(rows), "attachments": Json::array(attachments), "complete": true }
}
