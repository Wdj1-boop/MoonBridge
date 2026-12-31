///|
test "PUT and DELETE preserve non-GET request bodies" {
  for httpMethod in ["PUT", "DELETE"] {
    let (path, body) = transport_request("/write", httpMethod, { "note": "update" })
    assert_eq(path, "/write")
    assert_eq(body.stringify(), "{\"note\":\"update\"}")
  }
}

test "GET keeps parameters in the query string" {
  let (path, body) = transport_request("/read", "GET", { "note": "query" })
  assert_eq(path, "/read?note=query")
  assert_eq(body.stringify(), "{}")
}
