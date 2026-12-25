///|
fn flow_test_agents() -> Array[Json] {
  [
    { "id": "coordinator", "name": "任务编排器", "role": "coordinator", "model": "default", "status": "active" },
    { "id": "executor", "name": "业务执行 Agent", "role": "executor", "model": "default", "status": "active" },
    { "id": "summarizer", "name": "结果汇总 Agent", "role": "summarizer", "model": "default", "status": "active" },
  ]
}

///|
fn flow_test_steps() -> Array[Json] {
  [
    { "interfaceId": "demo.customer", "agentId": "coordinator", "input": {} },
    { "interfaceId": "demo.orders", "agentId": "coordinator", "input": {} },
    { "interfaceId": "demo.shipments", "agentId": "executor", "input": {} },
    { "interfaceId": "demo.summary", "agentId": "summarizer", "input": {} },
    { "interfaceId": "demo.answer", "agentId": "coordinator", "input": {} },
  ]
}

///|
test "agent graph groups consecutive steps and derives callbacks" {
  let graph = compile_agent_graph(flow_test_steps(), flow_test_agents())
  let nodes = arr(get(graph, "nodes"))
  let edges = arr(get(graph, "edges"))
  assert_eq(nodes.length(), 4)
  assert_eq(arr(get(nodes[0], "stepSeqs")).length(), 2)
  assert_eq(s(nodes[0], "agentName"), "任务编排器")
  assert_eq(n(nodes[3], "invocationSeq"), 2)
  assert_eq(edges.map(edge => s(edge, "kind")), ["CALL", "CALL", "CALLBACK"])
  assert_true(s(graph, "planHash").has_prefix("sha256:"))
  let text = graph.stringify()
  assert_false(text.contains("interfaceId"))
  assert_false(text.contains("demo."))
}

///|
test "agent graph validates explicit callback links" {
  let steps : Array[Json] = [
    { "interfaceId": "a", "agentId": "coordinator", "input": {} },
    { "interfaceId": "b", "agentId": "executor", "input": {} },
    { "interfaceId": "c", "agentId": "coordinator", "input": {} },
  ]
  let calls : Json = [
    { "sourceStep": 0, "targetStep": 1, "kind": "CALL" },
    { "sourceStep": 1, "targetStep": 2, "kind": "CALLBACK" },
  ]
  let graph = compile_agent_graph(steps, flow_test_agents(), agent_calls=calls)
  assert_eq(arr(get(graph, "edges")).map(edge => s(edge, "kind")), ["CALL", "CALLBACK"])
  let denied = try {
    ignore(compile_agent_graph(steps, flow_test_agents(), agent_calls=[{ "sourceStep": 0, "targetStep": 1, "kind": "CALLBACK" }]))
    false
  } catch {
    Reject(_, "AGENT_FLOW_STEP_LINK_INVALID") => true
    _ => false
  }
  assert_true(denied)
}

///|
test "agent graph runtime state comes from step rows" {
  let graph = compile_agent_graph(flow_test_steps(), flow_test_agents())
  let run : Json = { "id": "run-1", "state": "RUNNING", "updated": "version-2", "agent_graph": graph }
  let steps : Array[Json] = [
    { "seq": 0, "agent_id": "coordinator", "state": "SUCCEEDED", "started_at": "t1", "finished_at": "t2" },
    { "seq": 1, "agent_id": "coordinator", "state": "SUCCEEDED", "started_at": "t2", "finished_at": "t3" },
    { "seq": 2, "agent_id": "executor", "state": "RUNNING", "started_at": "t4", "finished_at": "" },
    { "seq": 3, "agent_id": "summarizer", "state": "PENDING", "started_at": "", "finished_at": "" },
    { "seq": 4, "agent_id": "coordinator", "state": "PENDING", "started_at": "", "finished_at": "" },
  ]
  let view = agent_graph_view(run, steps, flow_test_agents())
  let nodes = arr(get(view, "nodes"))
  let edges = arr(get(view, "edges"))
  assert_eq(s(nodes[0], "state"), "SUCCEEDED")
  assert_eq(s(nodes[1], "state"), "RUNNING")
  assert_eq(s(nodes[2], "state"), "PENDING")
  assert_eq(s(nodes[0], "startedAt"), "t1")
  assert_eq(s(nodes[0], "finishedAt"), "t3")
  assert_eq(n(get(nodes[0], "progress"), "total"), 2)
  assert_eq(s(edges[0], "state"), "ACTIVE")
  assert_eq(s(view, "stateVersion"), "version-2")
  assert_false(view.stringify().contains("interfaceId"))
}

///|
test "agent graph rebuilds historical runs and rejects tampering" {
  let run : Json = { "id": "old-run", "state": "COMPLETED", "updated": "v1", "agent_graph": {} }
  let steps : Array[Json] = [
    { "seq": 0, "agent_id": "coordinator", "state": "SUCCEEDED", "started_at": "t1", "finished_at": "t1" },
  ]
  let rebuilt = agent_graph_view(run, steps, flow_test_agents())
  assert_true(flag(rebuilt, "reconstructed"))
  assert_eq(arr(get(rebuilt, "nodes")).length(), 1)
  let graph = compile_agent_graph(flow_test_steps(), flow_test_agents())
  let nodes = arr(get(graph, "nodes"))
  nodes[0] = join(nodes[0], { "stepSeqs": [99] })
  let tampered = join(graph, { "nodes": Json::array(nodes) })
  let denied = try {
    ignore(agent_graph_view(join(run, { "agent_graph": tampered }), steps, flow_test_agents()))
    false
  } catch {
    Reject(_, "AGENT_FLOW_SNAPSHOT_MISMATCH") => true
    _ => false
  }
  assert_true(denied)
}
