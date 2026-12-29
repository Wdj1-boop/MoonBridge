///|
/// Regression coverage for single-pass RAG chunk normalization and
/// StringBuilder-based chunk assembly.
test "hybrid chunks normalize every sentence boundary and preserve text" {
  assert_eq(
    hybrid_chunks("甲。乙！丙？丁；戊. 己. 庚"),
    ["甲。\n乙！\n丙？\n丁；\n戊.\n己.\n庚"],
  )
  assert_eq(
    hybrid_chunks("表情😀测试。下一个😀"),
    ["表情😀测试。\n下一个😀"],
  )
  assert_eq(hybrid_chunks("甲\r\n乙\r丙"), ["甲\n乙\n丙"])
  assert_eq(hybrid_chunks("甲\r\r\n乙"), ["甲\n乙"])
  assert_eq(
    hybrid_chunks("  \n  第一行  \n\n第二行 \t\n "),
    ["第一行\n第二行"],
  )
}

///|
test "semantic chunks keep lone CR while still splitting boundaries" {
  assert_eq(
    split_chunks("甲。乙！丙？丁；戊. 己", "semantic"),
    ["甲。\n乙！丙？丁；\n戊. 己"],
  )
  assert_eq(split_chunks("甲\r\n乙\r丙", "semantic"), ["甲\n乙\r丙"])
  assert_eq(split_chunks("  \r\n \n", "semantic"), [])
}

///|
test "chunk assembly flushes long lines and preserves overlap context" {
  let long = "长" + "a".repeat(950)
  let chunks = hybrid_chunks("前缀。\n" + long)
  assert_eq(chunks.length(), 3)
  assert_eq(chunks[0], "前缀。")
  assert_eq(chunks[1], long[:900].to_owned())
  assert_eq(chunks[2], long[700:].to_owned())

  let sb = StringBuilder()
  for i in 0..<40 {
    sb.write_string("第\{i}段说明文字用于验证重叠上下文是否正确保留并覆盖分组边界。\n")
  }
  let doc = sb.to_string()
  let grouped = hybrid_chunks(doc)
  assert_true(grouped.length() > 1)
  for chunk in grouped {
    assert_true(!chunk.is_empty())
    assert_true(chunk.length() <= 900)
  }
  let overlap = overlap_suffix(grouped[0], 150)
  assert_true(!overlap.is_empty())
  assert_true(grouped[1].has_prefix(overlap))
}

///|
test "fixed chunk method delegates unchanged" {
  let doc = "第一段。\n" + "内容".repeat(600) + "。\n尾段。"
  assert_eq(split_chunks(doc, "fixed"), fixed_chunks(doc))
}
