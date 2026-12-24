///|
fn compat_test_base() -> Json {
  {
    "type": "query",
    "subject": "customerId",
    "name": "客户月度经营核对",
    "risk": "R1",
    "period": true,
    "metrics": [
      {
        "code": "order_count",
        "source": "orders",
        "key": "orderId",
        "date": "placedAt",
        "states": ["CONFIRMED", "SHIPPED"],
        "kind": "count",
      },
      {
        "code": "posted_gross_profit",
        "source": "postings",
        "key": "entryId",
        "date": "postedAt",
        "states": ["POSTED"],
        "kind": "difference",
        "left": "netRevenue",
        "right": "cost",
      },
    ],
  }
}

///|
fn compat_test_metric(index : Int32, field : String, value : Json) -> Json {
  let base = compat_test_base()
  let metrics = arr(get(base, "metrics")).map(item => item)
  let metric = obj(metrics[index]).copy()
  metric[field] = value
  metrics[index] = Json::object(metric)
  join(base, { "metrics": Json::array(metrics) })
}

///|
test "contract compatibility treats display rename as compatible" {
  let base = compat_test_base()
  let next = join(base, { "name": "客户月度经营核对（新版）" })
  let result = contract_compat(base, next)
  assert_true(flag(result, "compatible"))
  assert_eq(n(result, "breakingCount"), 0)
  assert_false(flag(result, "initial"))
  let changes = arr(get(result, "changes"))
  assert_eq(changes.length(), 1)
  assert_eq(s(changes[0], "path"), "name")
  assert_eq(s(changes[0], "kind"), "compatible")
  assert_eq(s(changes[0], "reason"), "DISPLAY_FIELD_CHANGED")
}

///|
test "contract compatibility rejects formula, time, filter, key and side effect changes" {
  let base = compat_test_base()
  let cases : Array[(Json, String, String)] = [
    (
      compat_test_metric(0, "date", Json::string("orderedAt")),
      "metrics[order_count].date",
      "TIME_FIELD_CHANGED",
    ),
    (
      compat_test_metric(
        0,
        "states",
        Json::array([Json::string("CONFIRMED")]),
      ),
      "metrics[order_count].states",
      "FILTER_CHANGED",
    ),
    (
      compat_test_metric(0, "key", Json::string("customerOrderId")),
      "metrics[order_count].key",
      "PRIMARY_KEY_CHANGED",
    ),
    (
      compat_test_metric(0, "source", Json::string("purchases")),
      "metrics[order_count].source",
      "SOURCE_CHANGED",
    ),
    (
      compat_test_metric(0, "kind", Json::string("difference")),
      "metrics[order_count].kind",
      "FORMULA_CHANGED",
    ),
    (
      compat_test_metric(1, "left", Json::string("grossRevenue")),
      "metrics[posted_gross_profit].left",
      "FORMULA_CHANGED",
    ),
    (join(base, { "period": false }), "period", "FILTER_CHANGED"),
    (join(base, { "subject": "supplierId" }), "subject", "SUBJECT_CHANGED"),
    (join(base, { "risk": "R2" }), "risk", "SIDE_EFFECT_CHANGED"),
    (join(base, { "type": "write" }), "type", "SIDE_EFFECT_CHANGED"),
  ]
  for (next, path, reason) in cases {
    let result = contract_compat(base, next)
    assert_false(flag(result, "compatible"))
    assert_eq(n(result, "breakingCount"), 1)
    let changes = arr(get(result, "changes"))
    assert_eq(changes.length(), 1)
    assert_eq(s(changes[0], "path"), path)
    assert_eq(s(changes[0], "kind"), "breaking")
    assert_eq(s(changes[0], "reason"), reason)
  }
}

///|
test "contract compatibility detects metric additions, removals and ignores order" {
  let base = compat_test_base()
  let metrics = arr(get(base, "metrics"))
  let reordered = contract_compat(
    base,
    join(base, { "metrics": Json::array([metrics[1], metrics[0]]) }),
  )
  assert_true(flag(reordered, "compatible"))
  assert_eq(arr(get(reordered, "changes")).length(), 0)

  let extra : Json = {
    "code": "shipment_count",
    "source": "shipments",
    "key": "shipmentId",
    "date": "shippedAt",
    "states": ["SHIPPED"],
    "kind": "count",
  }
  let with_extra = join(base, {
    "metrics": Json::array([metrics[0], metrics[1], extra]),
  })
  let added = contract_compat(base, with_extra)
  assert_false(flag(added, "compatible"))
  assert_eq(n(added, "breakingCount"), 1)
  let added_changes = arr(get(added, "changes"))
  assert_eq(added_changes.length(), 1)
  assert_eq(s(added_changes[0], "path"), "metrics[shipment_count]")
  assert_eq(s(added_changes[0], "reason"), "METRIC_ADDED")

  let removed = contract_compat(with_extra, base)
  assert_false(flag(removed, "compatible"))
  assert_eq(n(removed, "breakingCount"), 1)
  let removed_changes = arr(get(removed, "changes"))
  assert_eq(s(removed_changes[0], "path"), "metrics[shipment_count]")
  assert_eq(s(removed_changes[0], "reason"), "METRIC_REMOVED")
}

///|
test "contract compatibility ignores state ordering but not membership" {
  let base = compat_test_base()
  let swapped = compat_test_metric(0, "states", Json::array([
    Json::string("SHIPPED"),
    Json::string("CONFIRMED"),
  ]))
  let same = contract_compat(base, swapped)
  assert_true(flag(same, "compatible"))
  assert_eq(arr(get(same, "changes")).length(), 0)

  let narrowed = compat_test_metric(0, "states", Json::array([
    Json::string("CONFIRMED"),
  ]))
  let changed = contract_compat(base, narrowed)
  assert_false(flag(changed, "compatible"))
  assert_eq(
    s(arr(get(changed, "changes"))[0], "reason"),
    "FILTER_CHANGED",
  )
}

///|
test "contract compatibility fails closed on unknown fields and removed fields" {
  let base = compat_test_base()
  let unknown = contract_compat(base, join(base, { "displayHint": "compact" }))
  assert_false(flag(unknown, "compatible"))
  assert_eq(
    s(arr(get(unknown, "changes"))[0], "reason"),
    "UNKNOWN_FIELD_CHANGED",
  )

  let without_period : Json = {
    "type": "query",
    "subject": "customerId",
    "name": "客户月度经营核对",
    "risk": "R1",
    "metrics": arr(get(base, "metrics")),
  }
  let removed = contract_compat(base, without_period)
  assert_false(flag(removed, "compatible"))
  assert_eq(n(removed, "breakingCount"), 1)
  assert_eq(s(arr(get(removed, "changes"))[0], "path"), "period")
  assert_eq(s(arr(get(removed, "changes"))[0], "reason"), "FILTER_CHANGED")

  let initial = contract_compat(@json.null, base)
  assert_true(flag(initial, "initial"))
  assert_true(flag(initial, "compatible"))
  assert_eq(n(initial, "breakingCount"), 0)
  assert_eq(arr(get(initial, "changes")).length(), 0)
}

///|
test "contract compatibility reports changes in deterministic order" {
  let base = compat_test_base()
  let next = join(compat_test_metric(0, "date", Json::string("orderedAt")), {
    "name": "客户月度经营核对（新版）",
    "risk": "R2",
  })
  let result = contract_compat(base, next)
  let paths = arr(get(result, "changes")).map(change => s(change, "path"))
  assert_eq(paths, [
    "name",
    "risk",
    "metrics[order_count].date",
  ])
  assert_eq(n(result, "breakingCount"), 2)
}

///|
test "definition change details summarize compatibility and impact" {
  let out : Json = { "version": 4 }
  let compat : Json = { "compatible": false, "breakingCount": 2 }
  let impact : Json = {
    "inFlight": { "total": 3 },
    "pendingApprovals": { "total": 1 },
  }
  let details = definition_change_details(out, compat, impact)
  assert_eq(n(details, "version"), 4)
  assert_false(flag(details, "compatible"))
  assert_eq(n(details, "breakingCount"), 2)
  assert_eq(n(details, "inFlight"), 3)
  assert_eq(n(details, "pendingApprovals"), 1)
  let suspend = definition_change_details(out, @json.null, @json.null)
  assert_eq(n(suspend, "version"), 4)
  assert_false(obj(suspend).contains("compatible"))
  assert_false(obj(suspend).contains("inFlight"))
}

///|
test "definition rollback only accepts a retired different version" {
  assert_true(definition_rollback_allowed(2, 1, "RETIRED"))
  assert_true(definition_rollback_allowed(0, 1, "RETIRED"))
  assert_true(definition_rollback_allowed(1, 2, "RETIRED"))
  assert_false(definition_rollback_allowed(1, 1, "RETIRED"))
  assert_false(definition_rollback_allowed(2, 1, "PUBLISHED"))
  assert_false(definition_rollback_allowed(2, 1, "SUSPENDED"))
  assert_false(definition_rollback_allowed(2, 1, "REVIEWED"))
  assert_false(definition_rollback_allowed(2, 1, "DRAFT"))
  assert_false(definition_rollback_allowed(2, 0, "RETIRED"))
}

///|
test "definition canary departments validate allow-list" {
  let valid = definition_canary_departments({
    "departments": ["sales-east", "finance-only", "研发部"],
  })
  assert_eq(strings(valid), ["sales-east", "finance-only", "研发部"])

  let invalid : Array[Json] = [
    {},
    { "departments": [] },
    { "departments": "sales-east" },
    { "departments": [""] },
    { "departments": [" sales-east"] },
    { "departments": ["sales-east "] },
    { "departments": ["sales-east", "sales-east"] },
    { "departments": [1] },
    { "departments": ["bad\n"] },
    { "departments": ["".repeat(65)] },
  ]
  for input in invalid {
    let rejected = try {
      ignore(definition_canary_departments(input))
      false
    } catch {
      Reject(422, "INVALID_DEPARTMENTS") => true
      _ => false
    }
    assert_true(rejected)
  }
  let many : Array[Json] = []
  for i in 0..<21 {
    many.push(Json::string("dept-" + i.to_string()))
  }
  let rejected_many = try {
    ignore(definition_canary_departments({ "departments": Json::array(many) }))
    false
  } catch {
    Reject(422, "INVALID_DEPARTMENTS") => true
    _ => false
  }
  assert_true(rejected_many)
}
