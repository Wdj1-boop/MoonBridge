///|
test "Approved agent selection and business metrics are computed from real rows" {
  let orderAgent : Json = {
    "id": "orders", "name": "MES 生产订单统计", "category": "MES", "subcategory": "生产管理",
    "scopes": [], "definition": {
      "goal": "查询生产订单", "description": "订单查询统计",
      "steps": [{ "interfaceId": "orders" }],
      "outputContract": { "metrics": [
        { "name": "rows", "label": "记录数", "kind": "count", "field": "" },
        { "name": "orders", "label": "订单数", "kind": "distinctCount", "field": "orderId" },
        { "name": "gross", "label": "毛利", "kind": "sum", "field": "gross" },
        { "name": "average", "label": "平均毛利", "kind": "avg", "field": "gross" },
      ] },
    },
  }
  let financeAgent : Json = {
    "id": "finance", "name": "财务分析", "category": "ERP", "subcategory": "财务",
    "scopes": [], "definition": { "steps": [{ "interfaceId": "finance" }] },
  }
  assert_eq(s(agent_choose_for_goal("查询 MES 订单", [orderAgent, financeAgent]), "id"), "orders")
  let shared : Json = {
    "0:orders": {
      "items": [
        { "orderId": "A", "gross": 10 },
        { "orderId": "A", "gross": 20 },
        { "orderId": "B", "gross": 30 },
      ],
      "pages": 2,
      "complete": true,
    },
  }
  let result = agent_result_summary([orderAgent], shared, "统计订单", true)
  assert_eq(n(result, "recordsRead"), 3)
  assert_eq(n(result, "pagesRead"), 2)
  let metrics = arr(get(result, "metrics"))
  assert_eq(n(metrics[0], "value"), 3)
  assert_eq(n(metrics[1], "value"), 2)
  assert_eq(n(metrics[2], "value"), 60)
  assert_eq(n(metrics[3], "value"), 20)
  assert_true(flag(result, "complete"))
}

///|
test "Pagination cursor follows contract before schema conventions" {
  let schema : Json = { "type": "object", "properties": { "pageNo": { "type": "integer" }, "cursor": { "type": "string" } } }
  assert_eq(agent_cursor_field(schema, { "pagination": { "cursorField": "offset" } }), "offset")
  assert_eq(agent_cursor_field(schema, {}), "cursor")
}
