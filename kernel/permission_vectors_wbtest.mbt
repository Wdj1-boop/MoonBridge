///| Shared permission vectors embedded from kernel/spec/permission-vectors.json.
///| Keep the embedded JSON block identical to the canonical file; scripts/permission-vectors.mjs checks it.

///|
let shared_permission_vectors_json : String =
  #|{
  #|  "version": 1,
  #|  "description": "Shared permission test vectors consumed by both the MoonBit kernel tests and the Node Web permission tests. Empty field arrays mean unrestricted; non-empty restrictions intersect, and an empty intersection of non-empty restrictions is denied.",
  #|  "fieldRestrictions": [
  #|    {
  #|      "name": "both unrestricted",
  #|      "sets": [[], []],
  #|      "expected": { "allowed": true, "fields": [] }
  #|    },
  #|    {
  #|      "name": "user restricted and agent unrestricted",
  #|      "sets": [["id", "title", "amount"], []],
  #|      "expected": { "allowed": true, "fields": ["id", "title", "amount"] }
  #|    },
  #|    {
  #|      "name": "user unrestricted and agent restricted",
  #|      "sets": [[], ["title", "owner"]],
  #|      "expected": { "allowed": true, "fields": ["title", "owner"] }
  #|    },
  #|    {
  #|      "name": "intersection preserves first list order",
  #|      "sets": [["id", "title", "amount"], ["amount", "title", "owner"]],
  #|      "expected": { "allowed": true, "fields": ["title", "amount"] }
  #|    },
  #|    {
  #|      "name": "three stage intersection with unrestricted middle",
  #|      "sets": [["id", "title", "content", "owner"], [], ["owner", "title", "id"]],
  #|      "expected": { "allowed": true, "fields": ["id", "title", "owner"] }
  #|    },
  #|    {
  #|      "name": "duplicate fields are removed once",
  #|      "sets": [["id", "id", "title"], ["title", "id"]],
  #|      "expected": { "allowed": true, "fields": ["id", "title"] }
  #|    },
  #|    {
  #|      "name": "disjoint user and agent restrictions deny",
  #|      "sets": [["id"], ["content"]],
  #|      "expected": { "allowed": false, "fields": [] }
  #|    },
  #|    {
  #|      "name": "disjoint user and interface restrictions deny",
  #|      "sets": [["id", "title"], ["content", "owner"]],
  #|      "expected": { "allowed": false, "fields": [] }
  #|    },
  #|    {
  #|      "name": "disjoint restrictions separated by unrestricted set deny",
  #|      "sets": [["id"], [], ["content"]],
  #|      "expected": { "allowed": false, "fields": [] }
  #|    }
  #|  ],
  #|  "scopeIntersection": [
  #|    {
  #|      "name": "all four grant sets intersect",
  #|      "user": ["order:read", "order:refund:create", "extra:user"],
  #|      "agent": ["order:read", "order:refund:create", "extra:agent"],
  #|      "task": ["order:read", "order:refund:create", "extra:task"],
  #|      "capability": ["order:read", "order:refund:create"],
  #|      "expected": ["order:read", "order:refund:create"],
  #|      "required": "order:read",
  #|      "granted": true
  #|    },
  #|    {
  #|      "name": "missing agent grant narrows outcome",
  #|      "user": ["order:read", "order:refund:create"],
  #|      "agent": ["order:read"],
  #|      "task": ["order:read", "order:refund:create"],
  #|      "capability": ["order:read", "order:refund:create"],
  #|      "expected": ["order:read"],
  #|      "required": "order:refund:create",
  #|      "granted": false
  #|    },
  #|    {
  #|      "name": "empty task grant denies all",
  #|      "user": ["order:read", "order:refund:create"],
  #|      "agent": ["order:read", "order:refund:create"],
  #|      "task": [],
  #|      "capability": ["order:read", "order:refund:create"],
  #|      "expected": [],
  #|      "required": "order:read",
  #|      "granted": false
  #|    },
  #|    {
  #|      "name": "capability scope narrows outcome",
  #|      "user": ["order:read", "order:refund:create"],
  #|      "agent": ["order:read", "order:refund:create"],
  #|      "task": ["order:read", "order:refund:create"],
  #|      "capability": ["order:refund:create"],
  #|      "expected": ["order:refund:create"],
  #|      "required": "order:read",
  #|      "granted": false
  #|    },
  #|    {
  #|      "name": "duplicate user scopes are reported once",
  #|      "user": ["order:read", "order:read"],
  #|      "agent": ["order:read"],
  #|      "task": ["order:read"],
  #|      "capability": ["order:read"],
  #|      "expected": ["order:read"],
  #|      "required": "order:read",
  #|      "granted": true
  #|    },
  #|    {
  #|      "name": "empty user scopes deny all",
  #|      "user": [],
  #|      "agent": ["order:read"],
  #|      "task": ["order:read"],
  #|      "capability": ["order:read"],
  #|      "expected": [],
  #|      "required": "order:read",
  #|      "granted": false
  #|    },
  #|    {
  #|      "name": "unmatched extra scope is not granted",
  #|      "user": ["order:read", "extra:user"],
  #|      "agent": ["order:read", "extra:agent"],
  #|      "task": ["order:read", "extra:task"],
  #|      "capability": ["order:read", "extra:capability"],
  #|      "expected": ["order:read"],
  #|      "required": "extra:user",
  #|      "granted": false
  #|    }
  #|  ],
  #|  "projection": [
  #|    {
  #|      "name": "nested whitelist projection and email masking",
  #|      "value": "{\"orderId\":\"SO1001\",\"status\":\"PAID\",\"secret\":\"top-secret\",\"customer\":{\"name\":\"Alice\",\"email\":\"alice@example.com\",\"secret\":\"hidden\"},\"items\":[{\"sku\":\"A\",\"email\":\"bob@example.com\",\"secret\":\"x\"},{\"sku\":\"B\",\"secret\":\"y\"}]}",
  #|      "readable": ["orderId", "status", "customer.name", "customer.email", "items.sku", "items.email"],
  #|      "masking": [
  #|        { "path": "customer.email", "kind": "email" },
  #|        { "path": "items.email", "kind": "email" }
  #|      ],
  #|      "expected": "{\"orderId\":\"SO1001\",\"status\":\"PAID\",\"customer\":{\"name\":\"Alice\",\"email\":\"***@example.com\"},\"items\":[{\"sku\":\"A\",\"email\":\"***@example.com\"},{\"sku\":\"B\"}]}"
  #|    },
  #|    {
  #|      "name": "redact and last4 masking",
  #|      "value": "{\"card\":\"1234567890123456\",\"token\":\"abc\",\"note\":\"hidden\",\"short\":\"12\"}",
  #|      "readable": ["card", "token", "short"],
  #|      "masking": [
  #|        { "path": "card", "kind": "last4" },
  #|        { "path": "token", "kind": "redact" },
  #|        { "path": "short", "kind": "last4" }
  #|      ],
  #|      "expected": "{\"card\":\"***3456\",\"token\":\"***\",\"short\":\"***\"}"
  #|    },
  #|    {
  #|      "name": "email mask without at sign fully redacts",
  #|      "value": "{\"contact\":\"alice\"}",
  #|      "readable": ["contact"],
  #|      "masking": [{ "path": "contact", "kind": "email" }],
  #|      "expected": "{\"contact\":\"***\"}"
  #|    },
  #|    {
  #|      "name": "empty readable fields deny every field",
  #|      "value": "{\"orderId\":\"SO1001\",\"status\":\"PAID\"}",
  #|      "readable": [],
  #|      "masking": [],
  #|      "expected": "{}"
  #|    }
  #|  ],
  #|  "webSubjectDecisions": [
  #|    {
  #|      "name": "no allow rule denies",
  #|      "rules": [],
  #|      "withAgent": false,
  #|      "expected": { "allowed": false, "reason": "USER_PERMISSION_DENIED", "detail": "NO_ALLOW_RULE" }
  #|    },
  #|    {
  #|      "name": "explicit deny overrides allow",
  #|      "rules": [
  #|        { "subjectType": "user", "effect": "allow", "recordScope": "department", "fields": [] },
  #|        { "subjectType": "user", "effect": "deny", "recordScope": "own", "fields": [] }
  #|      ],
  #|      "withAgent": false,
  #|      "expected": { "allowed": false, "reason": "USER_PERMISSION_DENIED", "detail": "EXPLICIT_DENY" }
  #|    },
  #|    {
  #|      "name": "additive allow rules union fields",
  #|      "rules": [
  #|        { "subjectType": "user", "effect": "allow", "recordScope": "department", "fields": ["id"] },
  #|        { "subjectType": "user", "effect": "allow", "recordScope": "department", "fields": ["title"] }
  #|      ],
  #|      "withAgent": false,
  #|      "expected": { "allowed": true, "scope": "department", "fields": ["id", "title"] }
  #|    },
  #|    {
  #|      "name": "unrestricted allow rule grants all fields",
  #|      "rules": [
  #|        { "subjectType": "user", "effect": "allow", "recordScope": "department", "fields": ["id"] },
  #|        { "subjectType": "user", "effect": "allow", "recordScope": "department", "fields": [] }
  #|      ],
  #|      "withAgent": false,
  #|      "expected": { "allowed": true, "scope": "department", "fields": [] }
  #|    },
  #|    {
  #|      "name": "narrowest scope and field intersection across user and agent",
  #|      "rules": [
  #|        { "subjectType": "user", "effect": "allow", "recordScope": "tenant", "fields": ["id", "title", "owner"] },
  #|        { "subjectType": "user", "effect": "allow", "recordScope": "department", "fields": ["id", "title"] },
  #|        { "subjectType": "agent", "effect": "allow", "recordScope": "department", "fields": ["title", "owner"] }
  #|      ],
  #|      "withAgent": true,
  #|      "expected": { "allowed": true, "scope": "department", "fields": ["title", "owner"] }
  #|    },
  #|    {
  #|      "name": "disjoint user and agent fields deny",
  #|      "rules": [
  #|        { "subjectType": "user", "effect": "allow", "recordScope": "department", "fields": ["id"] },
  #|        { "subjectType": "agent", "effect": "allow", "recordScope": "department", "fields": ["content"] }
  #|      ],
  #|      "withAgent": true,
  #|      "expected": { "allowed": false, "reason": "FIELD_PERMISSION_DENIED" }
  #|    },
  #|    {
  #|      "name": "invalid record scope denies",
  #|      "rules": [
  #|        { "subjectType": "user", "effect": "allow", "recordScope": "unexpected-scope", "fields": [] }
  #|      ],
  #|      "withAgent": false,
  #|      "expected": { "allowed": false, "reason": "USER_PERMISSION_DENIED", "detail": "INVALID_RECORD_SCOPE" }
  #|    }
  #|  ]
  #|}

///|
fn shared_vector_doc() -> Json raise {
  match parse_json_text_strict(shared_permission_vectors_json) {
    Ok(value) => value
    Err(_) => {
      assert_true(false)
      Json::null()
    }
  }
}

///|
fn shared_vector_field(value : Json, key : String) -> Json {
  match value {
    Json::Object(map) =>
      match map.get(key) {
        Some(item) => item
        None => Json::null()
      }
    _ => Json::null()
  }
}

///|
fn shared_vector_string(value : Json, key : String) -> String {
  match shared_vector_field(value, key) {
    Json::String(text) => text
    _ => ""
  }
}

///|
fn shared_vector_bool(value : Json, key : String) -> Bool {
  match shared_vector_field(value, key) {
    Json::True => true
    _ => false
  }
}

///|
fn shared_vector_strings(value : Json) -> Array[String] {
  match value {
    Json::Array(items) =>
      items.map(item =>
        match item {
          Json::String(text) => text
          _ => ""
        }
      )
    _ => []
  }
}

///|
fn shared_vector_string_arrays(value : Json) -> Array[Array[String]] {
  match value {
    Json::Array(items) => items.map(shared_vector_strings)
    _ => []
  }
}

///|
fn shared_vector_objects(value : Json, key : String) -> Array[Json] {
  match shared_vector_field(value, key) {
    Json::Array(items) => items
    _ => []
  }
}

///|
fn shared_vector_same_strings(actual : Array[String], expected : Array[String]) -> Bool {
  if actual.length() != expected.length() {
    return false
  }
  for i in 0..<actual.length() {
    if actual[i] != expected[i] {
      return false
    }
  }
  true
}

///|
fn shared_vector_mask_rules(value : Json) -> Array[MaskRule] raise {
  let masks : Array[MaskRule] = []
  for item in shared_vector_objects(value, "masking") {
    let path = shared_vector_string(item, "path")
    let kind = match shared_vector_string(item, "kind") {
      "redact" => Redact
      "last4" => Last4
      "email" => Email
      _ => {
        assert_true(false)
        Redact
      }
    }
    masks.push(MaskRule::{ path, kind })
  }
  masks
}

///|
test "shared permission vectors: field restrictions" {
  let doc = shared_vector_doc()
  for item in shared_vector_objects(doc, "fieldRestrictions") {
    let name = shared_vector_string(item, "name")
    assert_true(!name.is_empty())
    let sets = shared_vector_string_arrays(shared_vector_field(item, "sets"))
    let expected = shared_vector_field(item, "expected")
    let (allowed, fields) = effective_fields(sets)
    assert_true(allowed == shared_vector_bool(expected, "allowed"))
    assert_true(
      shared_vector_same_strings(fields, shared_vector_strings(shared_vector_field(expected, "fields"))),
    )
  }
}

///|
test "shared permission vectors: scope intersection" {
  let doc = shared_vector_doc()
  for item in shared_vector_objects(doc, "scopeIntersection") {
    let name = shared_vector_string(item, "name")
    assert_true(!name.is_empty())
    let user = shared_vector_strings(shared_vector_field(item, "user"))
    let agent = shared_vector_strings(shared_vector_field(item, "agent"))
    let task = shared_vector_strings(shared_vector_field(item, "task"))
    let capability = shared_vector_strings(shared_vector_field(item, "capability"))
    let expected = shared_vector_strings(shared_vector_field(item, "expected"))
    let actual = effective_scopes(user, agent, task, capability)
    assert_true(shared_vector_same_strings(actual, expected))
    let required = shared_vector_string(item, "required")
    let granted = shared_vector_bool(item, "granted")
    assert_true(scope_in(actual, required) == granted)
  }
}

///|
test "shared permission vectors: default-deny projection and masking" {
  let doc = shared_vector_doc()
  for item in shared_vector_objects(doc, "projection") {
    let name = shared_vector_string(item, "name")
    assert_true(!name.is_empty())
    let value = match parse_json_text_strict(shared_vector_string(item, "value")) {
      Ok(parsed) => parsed
      Err(_) => {
        assert_true(false)
        Json::null()
      }
    }
    let expected = match parse_json_text_strict(shared_vector_string(item, "expected")) {
      Ok(parsed) => parsed
      Err(_) => {
        assert_true(false)
        Json::null()
      }
    }
    let readable = shared_vector_strings(shared_vector_field(item, "readable"))
    let masks = shared_vector_mask_rules(item)
    let projected = project_readable(value, readable, masks)
    let actual_canonical = match canonicalize_jcs(projected) {
      Ok(canonical) => canonical
      Err(_) => {
        assert_true(false)
        ""
      }
    }
    let expected_canonical = match canonicalize_jcs(expected) {
      Ok(canonical) => canonical
      Err(_) => {
        assert_true(false)
        ""
      }
    }
    assert_true(actual_canonical == expected_canonical)
  }
}
