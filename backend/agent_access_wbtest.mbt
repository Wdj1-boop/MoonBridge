///|
test "Agent public catalog hides internal interface scopes while application view keeps approved steps" {
  let agent : Json = {
    "id": "agent-orders",
    "name": "生产订单统计",
    "role": "capability",
    "category": "MES",
    "subcategory": "生产管理",
    "lifecycle": "published",
    "status": "active",
    "version": 2,
    "scopes": ["mes.orders.read"],
    "definition": {
      "description": "统计生产订单",
      "steps": [{ "interfaceId": "mes.orders", "agentId": "agent-orders", "input": {} }],
    },
  }
  let publicView = agent_public_view(agent)
  assert_eq(publicView.stringify().contains("mes.orders.read"), false)
  assert_eq(s(publicView, "category"), "MES")
  assert_eq(s(publicView, "description"), "统计生产订单")
  let application = agent_application_view(agent)
  assert_eq(arr(get(application, "steps")).length(), 1)
  assert_eq(s(application, "subcategory"), "生产管理")
}
