import type { AgentGraph, FlowEdge, FlowNode } from "./AgentFlowCanvas";

const nodeState = (progress: FlowNode["progress"], hasPartial: boolean) => {
  if (!progress) return "PENDING";
  if (progress.running > 0) return "RUNNING";
  if (progress.failed > 0) return "FAILED";
  if (progress.previewRequired > 0) return "PREVIEW_REQUIRED";
  if (hasPartial || (progress.pending > 0 && progress.succeeded > 0)) return "PARTIAL";
  if (progress.pending > 0) return "PENDING";
  return "SUCCEEDED";
};
const edgeState = (states: string[]) => {
  if (states.includes("ACTIVE")) return "ACTIVE";
  if (states.includes("FAILED")) return "FAILED";
  if (states.includes("PENDING")) return "PENDING";
  if (states.includes("SKIPPED")) return "SKIPPED";
  return "COMPLETED";
};
const emptyProgress = () => ({ total: 0, succeeded: 0, failed: 0, pending: 0, running: 0, previewRequired: 0 });

/** Build a cross-task Agent collaboration projection from the same run graphs
 * used by task details. No interface catalog or request data is read here.
 */
export function buildAggregateAgentGraph(runs: any[]): AgentGraph {
  const nodes = new Map<string, FlowNode & { taskIds: string[]; callCount: number; stepCount: number; partial: boolean }>();
  const edges = new Map<string, FlowEdge & { taskIds: string[]; callCount: number; states: string[] }>();
  for (const run of runs) {
    const graph = run.agentGraph;
    if (!graph) continue;
    for (const source of graph.nodes || []) {
      const id = source.agentId;
      const current = nodes.get(id) || {
        ...source,
        id: "agent-" + id,
        aggregate: true,
        invocationSeq: 0,
        stepSeqs: [],
        taskIds: [],
        callCount: 0,
        stepCount: 0,
        progress: emptyProgress(),
        partial: false,
      };
      current.taskIds = [...new Set([...current.taskIds, run.id])];
      current.callCount += 1;
      current.stepCount += source.stepSeqs?.length || 0;
      current.invocationSeq = current.callCount;
      current.partial ||= source.state === "PARTIAL" || source.state === "SKIPPED";
      for (const key of ["total", "succeeded", "failed", "pending", "running", "previewRequired"] as const) {
        current.progress![key] += source.progress?.[key] || 0;
      }
      current.agentStatus = source.agentStatus || current.agentStatus;
      nodes.set(id, current);
    }
    for (const source of graph.edges || []) {
      const sourceNode = (graph.nodes || []).find((node: FlowNode) => node.id === source.sourceNodeId);
      const targetNode = (graph.nodes || []).find((node: FlowNode) => node.id === source.targetNodeId);
      if (!sourceNode || !targetNode) continue;
      const id = sourceNode.agentId + "->" + targetNode.agentId + ":" + source.kind;
      const current = edges.get(id) || {
        ...source,
        id,
        sourceNodeId: "agent-" + sourceNode.agentId,
        targetNodeId: "agent-" + targetNode.agentId,
        taskIds: [],
        callCount: 0,
        states: [],
      };
      current.taskIds = [...new Set([...current.taskIds, run.id])];
      current.callCount += 1;
      current.states.push(source.state || "PENDING");
      edges.set(id, current);
    }
  }
  const outputNodes = [...nodes.values()].map(node => {
    const { partial, ...rest } = node;
    return { ...rest, taskCount: node.taskIds.length, state: nodeState(node.progress, partial) };
  });
  const outputEdges = [...edges.values()].map(edge => {
    const { states, ...rest } = edge;
    return {
      ...rest,
      state: edgeState(states),
      label: (edge.kind === "CALLBACK" ? "回调" : "调用") + " · " + edge.taskIds.length + " 任务",
    };
  });
  return {
    schemaVersion: 1,
    planHash: "aggregate:" + runs.map(run => run.id).join("|"),
    stateVersion: runs.map(run => run.agentGraph?.stateVersion || run.updated || "").sort().at(-1) || "",
    reconstructed: runs.some(run => run.agentGraph?.reconstructed),
    nodes: outputNodes,
    edges: outputEdges,
  };
}


export type AgentFlowGroup = {
  id: string;
  title: string;
  taskCount: number;
  agentCount: number;
  callCount: number;
  state: string;
  graph: AgentGraph;
};

/** Split the aggregate projection into independent connected flows. Repeated
 * runs stay merged inside their own flow; disconnected flows get separate tabs.
 */
export function buildAgentFlowGroups(runs: any[]): AgentFlowGroup[] {
  const aggregate = buildAggregateAgentGraph(runs);
  const adjacency = new Map<string, Set<string>>();
  for (const node of aggregate.nodes) adjacency.set(node.id, new Set());
  for (const edge of aggregate.edges) {
    adjacency.get(edge.sourceNodeId)?.add(edge.targetNodeId);
    adjacency.get(edge.targetNodeId)?.add(edge.sourceNodeId);
  }
  const visited = new Set<string>();
  const groups: AgentFlowGroup[] = [];
  for (const node of aggregate.nodes) {
    if (visited.has(node.id)) continue;
    const queue = [node.id];
    const ids = new Set<string>();
    while (queue.length) {
      const current = queue.shift()!;
      if (visited.has(current)) continue;
      visited.add(current);
      ids.add(current);
      for (const next of adjacency.get(current) || []) if (!visited.has(next)) queue.push(next);
    }
    const nodes = aggregate.nodes.filter(item => ids.has(item.id));
    const edges = aggregate.edges.filter(item => ids.has(item.sourceNodeId) && ids.has(item.targetNodeId));
    const taskIds = [...new Set(nodes.flatMap(item => item.taskIds || []))];
    const states = nodes.map(item => item.state || "PENDING");
    const state = states.includes("RUNNING") ? "RUNNING" : states.includes("FAILED") ? "FAILED" : states.includes("PREVIEW_REQUIRED") ? "PREVIEW_REQUIRED" : states.includes("PARTIAL") ? "PARTIAL" : states.includes("PENDING") ? "PENDING" : "SUCCEEDED";
    const first = nodes[0];
    const title = edges.length ? first.agentName + "协作流程" : first.agentName + "独立执行";
    groups.push({
      id: "flow-" + (groups.length + 1),
      title,
      taskCount: taskIds.length,
      agentCount: nodes.length,
      callCount: nodes.reduce((sum, item) => sum + (item.callCount || 0), 0),
      state,
      graph: {
        ...aggregate,
        planHash: aggregate.planHash + ":flow-" + (groups.length + 1),
        nodes,
        edges,
      },
    });
  }
  return groups;
}
