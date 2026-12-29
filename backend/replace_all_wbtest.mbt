///|
/// Regression coverage for every-occurrence text normalization. MoonBit's
/// `String::replace` only replaces the first match, so user/upstream text with
/// repeated punctuation, entities, placeholders or secrets must use
/// `replace_all` at these boundaries.
test "soap escape and unescape cover repeated entities" {
  let raw = "A&B<tag>\"q\"'a' && <<>>"
  let escaped = xml_escape(raw)
  assert_eq(
    escaped,
    "A&amp;B&lt;tag&gt;&quot;q&quot;&apos;a&apos; &amp;&amp; &lt;&lt;&gt;&gt;",
  )
  assert_eq(xml_unescape(escaped), raw)
  let envelope = soap_envelope(
    "query",
    "http://tempuri.org/",
    { "customerId": "A&B<C>\"D\"'E' &&" },
  )
  assert_true(
    envelope.contains(
      "<customerId>A&amp;B&lt;C&gt;&quot;D&quot;&apos;E&apos; &amp;&amp;</customerId>",
    ),
  )
  let xml = "<item><note>A&amp;B &lt;x&gt; &quot;q&quot; &apos;a&apos;</note></item>"
  let rows = parse_soap_rows(xml, "item")
  assert_eq(s(rows[0], "note"), "A&B <x> \"q\" 'a'")
}

///|
test "rag chunk normalization splits every sentence boundary and CRLF" {
  let sentences : Array[String] = []
  for index in 0..<30 {
    sentences.push("第\{index + 1}句" + "说明文字".repeat(10) + "。")
  }
  let doc = sentences.join("")
  let hybrid = hybrid_chunks(doc)
  assert_true(hybrid.length() > 1)
  for chunk in hybrid {
    assert_true(chunk.has_suffix("。"))
    assert_true(chunk.length() <= 900)
  }
  let semantic = split_chunks(doc, "semantic")
  assert_true(semantic.length() > 1)
  for chunk in semantic {
    assert_true(chunk.has_suffix("。"))
  }
  let multiline = split_chunks("第一行\r\n第二行\r\n第三行", "semantic")
  assert_true(multiline.length() >= 1)
  for chunk in multiline {
    assert_false(chunk.contains("\r"))
  }
}

///|
test "report keyword escaping and query plus decoding handle every occurrence" {
  assert_eq(report_keyword_pattern("50%_100%_off"), "%50\\%\\_100\\%\\_off%")
  assert_eq(report_keyword_pattern("a\\b\\c"), "%a\\\\b\\\\c%")
  let params = report_query_map("q=a+b+c&x=1+2")
  assert_eq(params.get("q").unwrap_or(""), "a b c")
  assert_eq(params.get("x").unwrap_or(""), "1 2")
}

///|
test "assistant intent segmentation and followup context normalize all separators" {
  let segments = intent_segments("查询订单；查询利润；另外查询客户；同时查询库存；还有查询回款")
  assert_eq(
    segments,
    ["查询订单", "查询利润", "另外查询客户", "同时查询库存", "还有查询回款"],
  )
  let history : Array[Json] = [
    { "role": "user", "content": "查询订单。查询利润；另外看客户。同时看库存" },
    { "role": "assistant", "content": "已查询" },
  ]
  let resolved = resolve_intent_followup("那他呢", history)
  assert_true(resolved.contains("当前追问"))
  let context = resolved.split("，当前追问：").to_array()[0]
  assert_false(context.contains("。"))
  assert_false(context.contains("；"))
  assert_false(context.contains("另外"))
  assert_false(context.contains("同时"))
}

///|
test "assistant target and month parsing handle repeated punctuation" {
  assert_eq(find_target("查询 C-102??", Json::empty_object()), "C-102")
  assert_eq(normalized_month("2026年13月 2027年04月"), "2027-04")
}

///|
test "remote errors redact every secret occurrence" {
  assert_eq(
    remote_public_error(
      "worker failed secret-value and secret-value",
      secret="secret-value",
    ),
    "worker failed *** and ***",
  )
}

///|
test "integration path renders repeated placeholders" {
  assert_eq(
    rendered_path("/api/{id}/copy/{id}", { "id": "C-102" }),
    "/api/C-102/copy/C-102",
  )
}

///|
test "fenced model payload strips repeated fences" {
  assert_eq(
    parse_model_payload("```json\n{\"ok\":true}\n```").stringify(),
    "{\"ok\":true}",
  )
  assert_eq(
    parse_model_payload("前缀\n```\n{\"ok\":true}\n```\n后缀").stringify(),
    "{\"ok\":true}",
  )
}
