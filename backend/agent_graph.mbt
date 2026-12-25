///|
fn graph_int(value : Json) -> Int32 {
  match value {
    Number(number, ..) => number.to_int()
    _ => 0
  }
}

///|
fn graph_step_agent(step : Json) -> String {
  let planned = s(step, "agentId")
  if planned.is_empty() { s(step, "agent_id") } else { planned }
}

///|
fn graph_step_seq(step : Json, index : Int32) -> Int32 {
  match get(step, "seq") {
    Number(_, ..) => n(step, "seq")
    _ => index
  }
}

///|
fn graph_agent_snapshot(agents : Array[Json], agent_id : String) -> Json {
  let matches = agents.filter(agent => s(agent, "id") == agent_id)
  if matches.is_empty() {
    { "id": agent_id, "name": agent_id, "role": "agent", "model": "", "status": "unknown" }
  } else {
    matches[0]
  }
}

///|
fn graph_node_for_step(nodes : Array[Json], seq : Int32) -> Json {
  let matches = nodes.filter(node => arr(get(node, "stepSeqs")).iter().any(value => graph_int(value) == seq))
  if matches.is_empty() { @json.null } else { matches[0] }
}

///|
fn graph_node_index(nodes : Array[Json], id : String) -> Int32 {
  for i in 0..<nodes.length() {
    if s(nodes[i], "id") == id { return i }
  }
  -1
}

///|
fn graph_hash(nodes : Json, edges : Json) -> String raise {
  let canonical = match @kernel.canonicalize_jcs({ "nodes": nodes, "edges": edges }) {
    Ok(value) => value
    Err(_) => raise Reject(500, "AGENT_FLOW_HASH_FAILED")
  }
  "sha256:" + @kernel.sha256_hex(@utf8.encode(canonical)[:])
}

///|
/// Compile the immutable Agent invocation graph from the same validated steps
/// that create the orchestration. Interface identifiers are deliberately not
/// copied into this projection.
fn compile_agent_graph(
  steps : Array[Json],
  agents : Array[Json],
  agent_calls~ : Json = @json.null,
) -> Json raise {
  check(!steps.is_empty() && steps.length() <= 64, 422, "AGENT_FLOW_INVALID")
  let nodes : Array[Json] = []
  for i in 0..<steps.length() {
    let agent_id = graph_step_agent(steps[i])
    check(!agent_id.is_empty(), 422, "AGENT_FLOW_AGENT_MISSING")
    let seq = graph_step_seq(steps[i], i)
    if !nodes.is_empty() && s(nodes[nodes.length() - 1], "agentId") == agent_id {
      let previous = nodes[nodes.length() - 1]
      let seqs = arr(get(previous, "stepSeqs"))
      seqs.push(@json.to_json(seq))
      nodes[nodes.length() - 1] = join(previous, { "stepSeqs": Json::array(seqs) })
      continue
    }
    let agent = graph_agent_snapshot(agents, agent_id)
    let invocation_seq = nodes.filter(node => s(node, "agentId") == agent_id).length() + 1
    nodes.push({
      "id": "invocation-" + (nodes.length() + 1).to_string(),
      "agentId": agent_id,
      "agentName": s(agent, "name"),
      "agentRole": s(agent, "role"),
      "agentModel": s(agent, "model"),
      "invocationSeq": invocation_seq,
      "stepSeqs": [@json.to_json(seq)],
    })
  }
  let edges : Array[Json] = []
  let explicit = arr(agent_calls)
  if explicit.is_empty() {
    for i in 1..<nodes.length() {
      let source = nodes[i - 1]
      let target = nodes[i]
      let target_agent = s(target, "agentId")
      let appeared = nodes.filter(node => s(node, "agentId") == target_agent).length() > 1
      let kind = if appeared { "CALLBACK" } else { "CALL" }
      edges.push({
        "id": "edge-" + edges.length().to_string(),
        "sourceNodeId": s(source, "id"),
        "targetNodeId": s(target, "id"),
        "kind": kind,
        "label": if kind == "CALLBACK" { "结果回调" } else { "调用" },
      })
    }
  } else {
    check(explicit.length() <= 128, 422, "AGENT_FLOW_INVALID")
    for call in explicit {
      for key, _ in obj(call) {
        check(["sourceStep", "targetStep", "kind", "label"].contains(key), 422, "AGENT_FLOW_INVALID")
      }
      let source_seq = graph_int(get(call, "sourceStep"))
      let target_seq = graph_int(get(call, "targetStep"))
      let source = graph_node_for_step(nodes, source_seq)
      let target = graph_node_for_step(nodes, target_seq)
      check(source != @json.null && target != @json.null, 422, "AGENT_FLOW_STEP_LINK_INVALID")
      let source_id = s(source, "id")
      let target_id = s(target, "id")
      check(source_id != target_id, 422, "AGENT_FLOW_STEP_LINK_INVALID")
      let kind = s(call, "kind")
      check(["CALL", "CALLBACK"].contains(kind), 422, "AGENT_FLOW_STEP_LINK_INVALID")
      if kind == "CALLBACK" {
        let source_index = graph_node_index(nodes, source_id)
        let target_agent = s(target, "agentId")
        let mut appeared = false
        for i in 0..<source_index {
          if s(nodes[i], "agentId") == target_agent { appeared = true }
        }
        check(appeared, 422, "AGENT_FLOW_STEP_LINK_INVALID")
      }
      edges.push({
        "id": "edge-" + edges.length().to_string(),
        "sourceNodeId": source_id,
        "targetNodeId": target_id,
        "kind": kind,
        "label": if s(call, "label").is_empty() {
          if kind == "CALLBACK" { "结果回调" } else { "调用" }
        } else {
          s(call, "label")
        },
      })
    }
  }
  let node_json = Json::array(nodes)
  let edge_json = Json::array(edges)
  {
    "schemaVersion": 1,
    "planHash": graph_hash(node_json, edge_json),
    "nodes": node_json,
    "edges": edge_json,
  }
}

///|
fn graph_node_state(node_steps : Array[Json]) -> String {
  let states = node_steps.map(step => s(step, "state"))
  if states.contains("FAILED") {
    "FAILED"
  } else if states.contains("RUNNING") {
    "RUNNING"
  } else if states.contains("PREVIEW_REQUIRED") {
    "PREVIEW_REQUIRED"
  } else if !states.is_empty() && states.iter().all(state => state == "PENDING") {
    "PENDING"
  } else if !states.is_empty() && states.iter().all(state => state == "SUCCEEDED") {
    "SUCCEEDED"
  } else {
    "PARTIAL"
  }
}

///|
fn graph_node_progress(node_steps : Array[Json]) -> Json {
  {
    "total": node_steps.length(),
    "succeeded": node_steps.filter(step => s(step, "state") == "SUCCEEDED").length(),
    "failed": node_steps.filter(step => s(step, "state") == "FAILED").length(),
    "pending": node_steps.filter(step => s(step, "state") == "PENDING").length(),
    "running": node_steps.filter(step => s(step, "state") == "RUNNING").length(),
    "previewRequired": node_steps.filter(step => s(step, "state") == "PREVIEW_REQUIRED").length(),
  }
}

///|
fn graph_time(node_steps : Array[Json], field : String, first : Bool) -> String {
  let values = strings(Json::array(node_steps.map(step => get(step, field)))).filter(value => !value.is_empty())
  values.sort()
  if values.is_empty() {
    ""
  } else if first {
    values[0]
  } else {
    values[values.length() - 1]
  }
}

///|
/// Merge the immutable graph with the current step rows. No graph runtime state
/// is persisted separately, so timeline and canvas cannot drift apart.
fn agent_graph_view(run : Json, steps : Array[Json], agents : Array[Json]) -> Json raise {
  let stored = get(run, "agent_graph")
  let reconstructed = arr(get(stored, "nodes")).is_empty()
  let graph = if reconstructed { compile_agent_graph(steps, agents) } else { stored }
  let nodes = arr(get(graph, "nodes"))
  let edges = arr(get(graph, "edges"))
  check(graph_hash(Json::array(nodes), Json::array(edges)) == s(graph, "planHash"), 409, "AGENT_FLOW_SNAPSHOT_MISMATCH")
  let expected : Array[Int32] = []
  for i in 0..<steps.length() { expected.push(graph_step_seq(steps[i], i)) }
  let covered : Array[Int32] = []
  for node in nodes {
    for seq in arr(get(node, "stepSeqs")) { covered.push(graph_int(seq)) }
  }
  expected.sort()
  covered.sort()
  check(expected == covered && expected.length() == covered.length(), 409, "AGENT_FLOW_SNAPSHOT_MISMATCH")
  let runtime_nodes : Array[Json] = []
  for node in nodes {
    let node_steps : Array[Json] = []
    for i in 0..<steps.length() {
      if arr(get(node, "stepSeqs")).iter().any(value => graph_int(value) == graph_step_seq(steps[i], i)) {
        node_steps.push(steps[i])
      }
    }
    check(!node_steps.is_empty(), 409, "AGENT_FLOW_SNAPSHOT_MISMATCH")
    let base_state = graph_node_state(node_steps)
    let state = if base_state == "PENDING" && s(run, "state") == "FAILED" { "SKIPPED" } else { base_state }
    let agent = graph_agent_snapshot(agents, s(node, "agentId"))
    runtime_nodes.push(join(node, {
      "state": state,
      "progress": graph_node_progress(node_steps),
      "startedAt": graph_time(node_steps, "started_at", true),
      "finishedAt": if ["SUCCEEDED", "FAILED", "PREVIEW_REQUIRED"].contains(state) { graph_time(node_steps, "finished_at", false) } else { "" },
      "agentStatus": s(agent, "status"),
    }))
  }
  let runtime_edges : Array[Json] = []
  for edge in edges {
    let target = runtime_nodes.filter(node => s(node, "id") == s(edge, "targetNodeId"))
    check(!target.is_empty(), 409, "AGENT_FLOW_SNAPSHOT_MISMATCH")
    let target_state = s(target[0], "state")
    let state = if target_state == "RUNNING" {
      "ACTIVE"
    } else if ["SUCCEEDED", "PREVIEW_REQUIRED"].contains(target_state) {
      "COMPLETED"
    } else if target_state == "FAILED" {
      "FAILED"
    } else if ["PARTIAL", "SKIPPED"].contains(target_state) && s(run, "state") == "FAILED" {
      "SKIPPED"
    } else {
      "PENDING"
    }
    runtime_edges.push(join(edge, { "state": state }))
  }
  {
    "schemaVersion": 1,
    "runId": s(run, "id"),
    "planHash": s(graph, "planHash"),
    "stateVersion": s(run, "updated"),
    "reconstructed": reconstructed,
    "nodes": Json::array(runtime_nodes),
    "edges": Json::array(runtime_edges),
  }
}
