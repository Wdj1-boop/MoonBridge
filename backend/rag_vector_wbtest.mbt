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
