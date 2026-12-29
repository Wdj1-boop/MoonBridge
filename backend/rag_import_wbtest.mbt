///|
/// Regression coverage for batching RAG chunk INSERT statements during
/// document indexing. Large documents previously issued one synchronous
/// database round trip per chunk (up to 500); payloads now stay in order and
/// preserve content/embedding values across bounded batches.
test "rag chunk insert batches split large documents in order" {
  let chunks : Array[String] = []
  let vectors : Array[Json] = []
  for i in 0..<500 {
    chunks.push("chunk-" + i.to_string())
    vectors.push(
      Json::array([Json::number(i.to_double()), Json::number(-i.to_double())]),
    )
  }
  let batches = rag_chunk_insert_batches("doc-500", chunks, vectors)
  assert_eq(batches.length(), 5)
  let seen : Array[Int32] = []
  for batch in batches {
    assert_eq(s(batch, "document"), "doc-500")
    for row in arr(get(batch, "chunks")) {
      let seq = n(row, "seq")
      assert_eq(seen.length(), seq)
      assert_eq(s(row, "content"), chunks[seq])
      let embedding = arr(get(row, "embedding"))
      assert_eq(embedding.length(), 2)
      assert_eq(vector_int(embedding[0]), seq * 1000)
      assert_eq(vector_int(embedding[1]), -seq * 1000)
      seen.push(seq)
    }
  }
  assert_eq(seen.length(), 500)
  assert_eq(seen[499], 499)
  let sizes : Array[Int32] = batches.map(batch => arr(get(batch, "chunks")).length())
  assert_eq(sizes, [100, 100, 100, 100, 100])
}

///|
test "rag chunk insert batches cover boundary sizes and keep SQL shape" {
  assert_eq(rag_chunk_insert_batches("d", [], []).length(), 0)
  for count in [1, 100, 101, 250] {
    let chunks : Array[String] = []
    let vectors : Array[Json] = []
    for i in 0..<count {
      chunks.push("c" + i.to_string())
      vectors.push(Json::array([Json::number(1.0)]))
    }
    let batches = rag_chunk_insert_batches("doc", chunks, vectors)
    let expectedBatches = (count + RAG_CHUNK_INSERT_BATCH - 1) / RAG_CHUNK_INSERT_BATCH
    assert_eq(batches.length(), expectedBatches)
    let mut seq = 0
    for batch in batches {
      let rows = arr(get(batch, "chunks"))
      assert_true(rows.length() > 0 && rows.length() <= RAG_CHUNK_INSERT_BATCH)
      for row in rows {
        assert_eq(n(row, "seq"), seq)
        seq += 1
      }
    }
    assert_eq(seq, count)
  }
  let numeric : Json = { "seq": 499 }
  assert_true(numeric.stringify().contains("\"seq\":499"))
  let sql = rag_chunk_insert_sql()
  assert_true(sql.contains("insert into bridge.rag_chunks(document_id,seq,content,embedding)"))
  assert_true(sql.contains("($1::jsonb->>'document')::uuid"))
  assert_true(sql.contains("from jsonb_array_elements($1::jsonb->'chunks')"))
  assert_true(sql.contains("(value->>'seq')::int"))
  assert_true(sql.contains("value->>'content'"))
  assert_true(sql.contains("value->'embedding'"))
}
