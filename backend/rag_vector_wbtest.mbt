test "deterministic Qdrant point UUIDs are valid, stable and sequence-distinct" {
  let doc = "11111111-2222-3333-4444-555555555555"
  let p0 = rag_point_id(doc, 0)
  let p1 = rag_point_id(doc, 1)
  assert_eq(p0, rag_point_id(doc, 0))
  assert_true(p0 != p1)
  assert_eq(p0.length(), 36)
  assert_eq(p0[14], '5')
  assert_eq(p0[19], '8')
  assert_true(p0[8] == '-' && p0[13] == '-' && p0[18] == '-' && p0[23] == '-')
  assert_true(rag_point_id("aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee", 1) != p1)
}

test "Qdrant collection naming sanitizes unsafe input and separates vector dimensions" {
  let name = qdrant_collection_name("prod / kb ..", 1024)
  assert_true(valid_qdrant_collection_name(name))
  assert_true(name.has_suffix("_1024"))
  assert_true(!name.contains("..") && !name.contains("/") && !name.contains(" "))
  assert_eq(qdrant_collection_name("", 768), "moonbridge_kb_768")
  assert_false(valid_qdrant_collection_name("../other"))
  assert_false(valid_qdrant_collection_name("a/b"))
  assert_false(valid_qdrant_collection_name(""))
}

test "Qdrant payload filter narrows department and scopes" {
  let nonAdmin = qdrant_payload_filter("sales-east", ["a", "b"], false)
  assert_eq(arr(get(nonAdmin, "must")).length(), 2)
  let admin = qdrant_payload_filter("sales-east", ["a"], true)
  assert_eq(arr(get(admin, "must")).length(), 1)
}

test "embedding group keys separate configs, named models and local vectors" {
  assert_eq(rag_embedding_group_key({ "embedding_config_id": "emb-1", "embedding_model": "bge-m3" }), "cfg:emb-1")
  assert_eq(rag_embedding_group_key({ "embedding_config_id": "", "embedding_model": "bge-m3" }), "model:bge-m3")
  assert_eq(rag_embedding_group_key({ "embedding_config_id": "local", "embedding_model": "bge-m3" }), "local")
  assert_eq(rag_embedding_group_key({ "embedding_model": "local-keywords-v1" }), "local")
}

test "split_chunks honors semantic, fixed and hybrid methods" {
  let text = "第一段：订单确认口径说明，按客户归属统计有效订单。\n第二段：利润核算规则，按财务过账金额汇总，不含未过账草稿。\n第三段：报销与差旅制度要求，需部门负责人审批后入账。\n".repeat(18)
  let fixed = split_chunks(text, "fixed")
  let semantic = split_chunks(text, "semantic")
  let hybrid = split_chunks(text, "hybrid")
  assert_true(!fixed.is_empty() && !semantic.is_empty() && !hybrid.is_empty())
  assert_true(fixed[0].length() <= 900)
  assert_true(hybrid[0].length() <= 950)
  // Fixed chunks split every 900 chars (700 step); semantic groups whole lines first.
  assert_true(fixed.length() != semantic.length())
}

test "rag_error_message maps embedding upstream codes to specific Chinese message" {
  assert_true(rag_error_message("EMBEDDING_UPSTREAM").contains("向量模型服务调用失败"))
  assert_true(rag_error_message("OUTBOUND_CONNECT_FAILED").contains("向量模型服务调用失败"))
}
test "prepared vector scoring keeps cosine semantics and lexical bonus" {
  // Exact binary fractions: scaled ints are [500,-250,500] and [250,-500,500].
  let left : Json = Json::array([Json::number(0.5), Json::number(-0.25), Json::number(0.5)])
  let right : Json = Json::array([Json::number(0.25), Json::number(-0.5), Json::number(0.5)])
  let prepared = prepare_vector(left)
  let plain = similarity_score_prepared(prepared, right, false)
  let lexical = similarity_score_prepared(prepared, right, true)
  // dot = 500000; both squared norms = 562500.
  let expected = (500000.0 / (@math.pow(562500.0, 0.5) * @math.pow(562500.0, 0.5)) * 80.0).to_int()
  assert_eq(plain, expected)
  assert_eq(lexical, plain + 20)
  // Zero vectors and mismatched lengths stay bounded without panicking.
  let zero : Json = Json::array([0.0, 0.0])
  assert_eq(similarity_score_prepared(prepared, zero, false), 0)
  assert_eq(similarity_score_prepared(prepare_vector(zero), right, false), 0)
  let short : Json = Json::array([Json::number(0.5), Json::number(-0.25)])
  assert_true(similarity_score_prepared(prepared, short, false) >= 0)
}

test "query keyword extraction preserves lexical hit semantics" {
  let keywords = rag_query_keywords("请总结订单与权限说明")
  assert_eq(keywords, ["订单", "权限"])
  let hit : Json = { "title": "制度", "content": "权限边界说明" }
  let miss : Json = { "title": "制度", "content": "其他内容" }
  assert_true(rag_lexical_hit_keywords(hit, keywords))
  assert_false(rag_lexical_hit_keywords(miss, keywords))
  assert_false(rag_lexical_hit_keywords(hit, rag_query_keywords("没有任何命中词")))
}
///|
fn rag_point_id_legacy_reference(documentId : String, seq : Int32) -> String {
  let clean : Array[Char] = []
  for c in documentId.to_array() {
    let code = c.to_int()
    if (code >= 48 && code <= 57) || (code >= 97 && code <= 102) {
      clean.push(c)
    }
  }
  while clean.length() < 32 { clean.push('0') }
  let seqCode = seq.to_int() & 0xffff
  for k in 0..<4 {
    let pos = 28 + k
    let shift = (3 - k) * 4
    let seqNibble = (seqCode >> shift) & 15
    let current = clean[pos].to_int()
    let currentNibble = if current >= 48 && current <= 57 {
      current - 48
    } else if current >= 97 && current <= 102 {
      current - 87
    } else {
      0
    }
    let next = currentNibble ^ seqNibble
    clean[pos] = (if next < 10 { 48 + next } else { 87 + next }).to_char().unwrap_or('0')
  }
  clean[12] = '5'
  clean[16] = '8'
  String::from_array(clean[:8].to_owned()) + "-" +
    String::from_array(clean[8:12].to_owned()) + "-" +
    String::from_array(clean[12:16].to_owned()) + "-" +
    String::from_array(clean[16:20].to_owned()) + "-" +
    String::from_array(clean[20:32].to_owned())
}

///|
test "Qdrant point id preserves every legacy nibble, padding and seq boundary" {
  let docs = [
    "11111111-2222-3333-4444-555555555555",
    "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
    "",
    "----",
    "abcdef",
    "0123456789abcdefABCDEF",
    "0123456789abcdef0123456789abcdef-extra-suffix",
    "x非十六进制XYZ-0000-ffff",
  ]
  let seqs = [0, 1, 15, 16, 255, 256, 4095, 4096, 65535, 65536, 100000, -1, -65536]
  for doc in docs {
    for seq in seqs {
      let actual = rag_point_id(doc, seq)
      assert_eq(actual, rag_point_id_legacy_reference(doc, seq))
      assert_eq(actual.length(), 36)
      assert_true(actual[8] == '-' && actual[13] == '-' && actual[18] == '-' && actual[23] == '-')
      assert_eq(actual[14], '5')
      assert_eq(actual[19], '8')
    }
  }
}
///|
fn rag_lexical_hit_legacy_reference(row : Json, keywords : Array[String]) -> Bool {
  if keywords.is_empty() { return false }
  let haystack = s(row, "title") + s(row, "content")
  for keyword in keywords {
    if haystack.contains(keyword) { return true }
  }
  false
}

///|
test "rag lexical hit matches concatenated haystack without boundary copy" {
  let lefts = ["", "订", "订单", "请查看订", "权限边界", "A😀", "abc"]
  let rights = ["", "单", "单明细", "出货", "B", "说明", "naïve"]
  let needles = ["", "订单", "单明", "权限边界说明", "A😀B", "bc", "不存在"]
  for left in lefts {
    for right in rights {
      for needle in needles {
        let row : Json = { "title": left, "content": right }
        assert_eq(
          rag_lexical_hit_keywords(row, [needle]),
          rag_lexical_hit_legacy_reference(row, [needle]),
        )
      }
    }
  }
  let cross1 : Json = { "title": "请查看订", "content": "单明细" }
  assert_true(rag_lexical_hit_keywords(cross1, ["订单"]))
  let cross2 : Json = { "title": "订", "content": "单出" }
  assert_true(rag_lexical_hit_keywords(cross2, ["订单出"]))
  let miss : Json = { "title": "订", "content": "货单" }
  assert_false(rag_lexical_hit_keywords(miss, ["订单"]))
  let missing : Json = { "title": "制度说明" }
  assert_false(rag_lexical_hit_keywords(missing, ["订单"]))
  let multi : Json = { "title": "制度", "content": "订单与权限说明" }
  assert_true(rag_lexical_hit_keywords(multi, rag_query_keywords("请总结订单与权限说明")))
  assert_true(rag_lexical_hit_keywords(Json::object(Map([])), [""]))
}
