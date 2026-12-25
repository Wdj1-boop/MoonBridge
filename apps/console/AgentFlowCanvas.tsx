import { useEffect, useMemo, useRef, useState, type PointerEvent as ReactPointerEvent } from "react";
import { Bot, Maximize2, Minus, Plus, RotateCcw } from "lucide-react";
import "./agent-flow.css";

export type FlowNode = {
  id: string;
  agentId: string;
  agentName: string;
  agentRole: string;
  agentModel?: string;
  agentStatus?: string;
  invocationSeq: number;
  stepSeqs: number[];
  state?: string;
  startedAt?: string;
  finishedAt?: string;
  progress?: { total: number; succeeded: number; failed: number; pending: number; running: number; previewRequired: number };
  aggregate?: boolean;
  taskCount?: number;
  callCount?: number;
  stepCount?: number;
  taskIds?: string[];
};
export type FlowEdge = { id: string; sourceNodeId: string; targetNodeId: string; kind: "CALL" | "CALLBACK"; label: string; state?: string; taskIds?: string[]; callCount?: number };
export type AgentGraph = {
  schemaVersion: number;
  planHash: string;
  stateVersion?: string;
  reconstructed?: boolean;
  nodes: FlowNode[];
  edges: FlowEdge[];
};
type Point = { x: number; y: number };
type Props = { graph?: AgentGraph; onOpenTimeline?: (stepSeqs: number[]) => void; onOpenRun?: (runId: string) => void; runGoals?: Record<string, string> };

const NODE_WIDTH = 196;
const NODE_HEIGHT = 112;
const NODE_GAP = 72;
const CANVAS_HEIGHT = 500;
const stateText: Record<string, string> = {
  PENDING: "等待执行",
  RUNNING: "执行中",
  SUCCEEDED: "已完成",
  FAILED: "执行失败",
  PREVIEW_REQUIRED: "等待预检",
  PARTIAL: "部分完成",
  SKIPPED: "已跳过",
};
const roleText: Record<string, string> = { coordinator: "协调 Agent", executor: "执行 Agent", summarizer: "汇总 Agent", agent: "业务 Agent" };
const clamp = (value: number, min: number, max: number) => Math.min(max, Math.max(min, value));
const short = (value: string, length = 14) => value.length > length ? value.slice(0, length - 1) + "…" : value;

export function AgentFlowCanvas({ graph, onOpenTimeline, onOpenRun, runGoals = {} }: Props) {
  const nodes = graph?.nodes || [];
  const edges = graph?.edges || [];
  const nodeIds = nodes.map(node => node.id).join("|");
  const autoPositions = useMemo(() => Object.fromEntries(nodes.map((node, index) => [node.id, {
    x: 28 + index * (NODE_WIDTH + NODE_GAP),
    y: 64,
  }])) as Record<string, Point>, [nodeIds]);
  const baseWidth = Math.max(900, nodes.length * (NODE_WIDTH + NODE_GAP) + 56);
  const [positions, setPositions] = useState<Record<string, Point>>(autoPositions);
  const [selectedNodeId, setSelectedNodeId] = useState("");
  const [zoom, setZoom] = useState(1);
  const [showCallbacks, setShowCallbacks] = useState(true);
  const [viewportScroll, setViewportScroll] = useState({ left: 0, top: 0 });
  const viewportRef = useRef<HTMLDivElement>(null);
  const dragRef = useRef<{ id: string; pointerId: number; startX: number; startY: number; origin: Point; moved: boolean } | undefined>(undefined);
  const dragCleanupRef = useRef<(() => void) | undefined>(undefined);

  useEffect(() => {
    setPositions(autoPositions);
    setSelectedNodeId("");
    setZoom(1);
  }, [autoPositions, graph?.planHash]);
  useEffect(() => () => dragCleanupRef.current?.(), []);

  if (!graph || !nodes.length) {
    return <div className="agent-flow-empty"><Bot /><strong>暂无 Agent 图编排</strong><span>任务计划生成后，将自动显示 Agent 调用与回调关系。</span></div>;
  }

  const point = (id: string) => positions[id] || autoPositions[id];
  const selectedNode = nodes.find(node => node.id === selectedNodeId);
  const fitView = () => {
    const available = viewportRef.current?.clientWidth || baseWidth;
    setZoom(clamp(available / baseWidth, 0.55, 1.25));
    viewportRef.current?.scrollTo({ left: 0, behavior: "smooth" });
  };
  const resetLayout = () => {
    setPositions(autoPositions);
    setZoom(1);
    setShowCallbacks(true);
  };
  const startDrag = (event: ReactPointerEvent<SVGGElement>, node: FlowNode) => {
    if (event.button !== 0) return;
    event.preventDefault();
    dragRef.current = { id: node.id, pointerId: event.pointerId, startX: event.clientX, startY: event.clientY, origin: point(node.id), moved: false };
    window.addEventListener("pointermove", moveDrag);
    window.addEventListener("pointerup", endDrag, { once: true });
    dragCleanupRef.current = () => {
      window.removeEventListener("pointermove", moveDrag);
      window.removeEventListener("pointerup", endDrag);
    };
  };
  const moveDrag = (event: { clientX: number; clientY: number; pointerId: number }) => {
    const drag = dragRef.current;
    if (!drag || drag.pointerId !== event.pointerId) return;
    const dx = (event.clientX - drag.startX) / zoom;
    const dy = (event.clientY - drag.startY) / zoom;
    if (Math.hypot(dx, dy) < 3) return;
    drag.moved = true;
    setPositions(current => ({
      ...current,
      [drag.id]: {
        x: clamp(drag.origin.x + dx, 0, baseWidth - NODE_WIDTH),
        y: clamp(drag.origin.y + dy, 18, CANVAS_HEIGHT - NODE_HEIGHT - 24),
      },
    }));
  };
  const endDrag = (event: { pointerId: number }) => {
    const drag = dragRef.current;
    if (drag?.pointerId === event.pointerId) {
      if (!drag.moved) setSelectedNodeId(drag.id);
      dragCleanupRef.current?.();
      dragCleanupRef.current = undefined;
      dragRef.current = undefined;
    }
  };
  const visibleEdges = edges.filter(edge => showCallbacks || edge.kind !== "CALLBACK");
  const selectedPoint = selectedNode ? point(selectedNode.id) : undefined;
  const popoverWidth = 460;
  const viewportWidth = viewportRef.current?.clientWidth || 720;
  const viewportHeight = viewportRef.current?.clientHeight || 520;
  const preferredLeft = selectedPoint ? selectedPoint.x * zoom + NODE_WIDTH * zoom + 12 - viewportScroll.left : 0;
  const fallbackLeft = selectedPoint ? selectedPoint.x * zoom - popoverWidth - 12 - viewportScroll.left : 0;
  const popoverLeft = clamp(preferredLeft + popoverWidth > viewportWidth - 8 ? fallbackLeft : preferredLeft, 8, Math.max(8, viewportWidth - popoverWidth - 8));
  const popoverTop = selectedPoint ? clamp(selectedPoint.y * zoom - viewportScroll.top, 8, Math.max(8, viewportHeight - 480)) : 8;

  return <section className="agent-flow" aria-label="Agent 图编排" data-plan-hash={graph.planHash} data-state-version={graph.stateVersion || ""} data-aggregate={nodes.some(node => node.aggregate) ? "true" : "false"}>
    <div className="agent-flow-toolbar">
      <div className="agent-flow-legend"><span className="call-line">调用</span><span className="callback-line">回调</span>{graph.reconstructed && <small>按执行步骤重建</small>}</div>
      <div className="agent-flow-actions">
        <button type="button" onClick={fitView}><Maximize2 />适应画布</button>
        <button type="button" aria-label="放大" title="放大" onClick={() => setZoom(value => clamp(value + 0.1, 0.55, 1.5))}><Plus /></button>
        <button type="button" aria-label="缩小" title="缩小" onClick={() => setZoom(value => clamp(value - 0.1, 0.55, 1.5))}><Minus /></button>
        <button type="button" onClick={resetLayout}><RotateCcw />重置布局</button>
        <button type="button" aria-pressed={showCallbacks} onClick={() => setShowCallbacks(value => !value)}>{showCallbacks ? "隐藏回调边" : "显示回调边"}</button>
      </div>
    </div>
    <div className="agent-flow-canvas-wrap"><div className="agent-flow-viewport" ref={viewportRef} onScroll={event => setViewportScroll({ left: event.currentTarget.scrollLeft, top: event.currentTarget.scrollTop })} onPointerDown={event => { if (event.target === event.currentTarget) setSelectedNodeId(""); }}>
      <svg
        className="agent-flow-svg"
        viewBox={"0 0 " + baseWidth + " " + CANVAS_HEIGHT}
        style={{ width: baseWidth * zoom, height: CANVAS_HEIGHT * zoom }}
        aria-label="Agent 调用关系画布"
      >
        <defs>
          <marker id="agent-flow-arrow-call" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse"><path d="M 0 0 L 10 5 L 0 10 z" /></marker>
          <marker id="agent-flow-arrow-callback" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse"><path d="M 0 0 L 10 5 L 0 10 z" /></marker>
        </defs>
        <g className="agent-flow-edges">
          {visibleEdges.map(edge => {
            const source = point(edge.sourceNodeId);
            const target = point(edge.targetNodeId);
            if (!source || !target) return null;
            const callback = edge.kind === "CALLBACK";
            const path = callback
              ? "M " + (source.x + NODE_WIDTH / 2) + " " + (source.y + NODE_HEIGHT) + " C " + (source.x + NODE_WIDTH / 2) + " " + (CANVAS_HEIGHT - 12) + ", " + (target.x + NODE_WIDTH / 2) + " " + (CANVAS_HEIGHT - 12) + ", " + (target.x + NODE_WIDTH / 2) + " " + (target.y + NODE_HEIGHT)
              : "M " + (source.x + NODE_WIDTH) + " " + (source.y + NODE_HEIGHT / 2) + " C " + (source.x + NODE_WIDTH + NODE_GAP / 2) + " " + (source.y + NODE_HEIGHT / 2) + ", " + (target.x - NODE_GAP / 2) + " " + (target.y + NODE_HEIGHT / 2) + ", " + target.x + " " + (target.y + NODE_HEIGHT / 2);
            const labelX = callback ? (source.x + target.x) / 2 + NODE_WIDTH / 2 : (source.x + target.x + NODE_WIDTH) / 2;
            const labelY = callback ? CANVAS_HEIGHT - 26 : (source.y + target.y) / 2 + NODE_HEIGHT / 2 - 12;
            return <g key={edge.id} className={"agent-flow-edge " + edge.kind.toLowerCase() + " " + (edge.state || "PENDING").toLowerCase()} data-edge-kind={edge.kind} data-edge-state={edge.state || "PENDING"}>
              <path className="agent-flow-edge-line" d={path} markerEnd={"url(#agent-flow-arrow-" + edge.kind.toLowerCase() + ")"} />
              <text x={labelX} y={labelY} textAnchor="middle">{edge.label}</text>
            </g>;
          })}
        </g>
        <g className="agent-flow-nodes">
          {nodes.map(node => {
            const position = point(node.id);
            const state = node.state || "PENDING";
            const progress = node.progress;
            const completed = progress ? progress.succeeded + progress.previewRequired : 0;
            const percent = progress?.total ? Math.round(completed / progress.total * 100) : 0;
            return <g
              key={node.id}
              className={"agent-flow-node role-" + node.agentRole + " state-" + state.toLowerCase() + " " + (selectedNode?.id === node.id ? "selected" : "")}
              transform={"translate(" + position.x + "," + position.y + ")"}
              role="button"
              tabIndex={0}
              aria-label={node.agentName + "，" + (roleText[node.agentRole] || "业务 Agent") + "，" + (stateText[state] || state)}
              data-node-id={node.id}
              data-agent-id={node.agentId}
              data-state={state}
              onPointerDown={event => startDrag(event, node)}
              onKeyDown={event => { if (event.key === "Enter" || event.key === " ") { event.preventDefault(); setSelectedNodeId(node.id); } }}
            >
              <title>{node.agentName + " · 第 " + node.invocationSeq + " 次调用"}</title>
              <rect className="agent-flow-node-card" width={NODE_WIDTH} height={NODE_HEIGHT} rx={14} />
              <circle className="agent-flow-node-icon" cx={24} cy={25} r={12} />
              <text className="agent-flow-node-icon-text" x={24} y={30} textAnchor="middle">A</text>
              <text className="agent-flow-node-role" x={44} y={22}>{roleText[node.agentRole] || "业务 Agent"}</text>
              <text className="agent-flow-node-name" x={44} y={42}>{short(node.agentName, 12)}</text>
              <text className="agent-flow-node-meta" x={16} y={67}>{node.aggregate ? (node.taskCount + " 个任务 · " + node.callCount + " 次调用") : ("第 " + node.invocationSeq + " 次调用 · " + node.stepSeqs.length + " 个步骤")}</text>
              <rect className="agent-flow-progress-track" x={16} y={79} width={164} height={5} rx={2.5} />
              <rect className="agent-flow-progress-value" x={16} y={79} width={164 * percent / 100} height={5} rx={2.5} />
              <text className="agent-flow-node-state" x={16} y={101}>{stateText[state] || state}</text>
              <text className="agent-flow-node-percent" x={180} y={101} textAnchor="end">{percent + "%"}</text>
            </g>;
          })}
        </g>
      </svg>
    </div>
    {selectedNode && (
      <div className="agent-flow-popover agent-flow-details" role="dialog" aria-modal="false" aria-label={selectedNode.agentName + " · Agent 节点说明"} style={{ left: popoverLeft, top: popoverTop }} onPointerDown={event => event.stopPropagation()}>
        <button type="button" className="agent-flow-popover-close" aria-label="关闭节点说明" onClick={() => setSelectedNodeId("")}>×</button>
        <div className="agent-flow-details-content">
          <div className="agent-flow-detail-title"><span className={"agent-flow-detail-icon role-" + selectedNode.agentRole}><Bot /></span><div><strong>{selectedNode.agentName}</strong><small>{selectedNode.aggregate ? (roleText[selectedNode.agentRole] || "业务 Agent") + " · 跨任务协作" : (roleText[selectedNode.agentRole] || "业务 Agent") + " · 第 " + selectedNode.invocationSeq + " 次调用"}</small></div><span className={"badge " + (selectedNode.state === "SUCCEEDED" ? "green" : selectedNode.state === "FAILED" ? "red" : "amber")}>{stateText[selectedNode.state || "PENDING"] || selectedNode.state}</span></div>
          <div className="agent-flow-detail-grid">
            {selectedNode.aggregate ? <>
              <span>关联任务<strong>{selectedNode.taskCount || 0}</strong></span>
              <span>调用次数<strong>{selectedNode.callCount || 0}</strong></span>
              <span>执行步骤<strong>{selectedNode.stepCount || 0}</strong></span>
              <span>节点状态<strong>{stateText[selectedNode.state || "PENDING"] || selectedNode.state}</strong></span>
            </> : <>
              <span>执行步骤<strong>{selectedNode.stepSeqs.map(seq => seq + 1).join("、")}</strong></span>
              <span>步骤进度<strong>{selectedNode.progress ? String(selectedNode.progress.succeeded + selectedNode.progress.previewRequired) + " / " + selectedNode.progress.total : selectedNode.stepSeqs.length}</strong></span>
              <span>开始时间<strong>{selectedNode.startedAt || "—"}</strong></span>
              <span>结束时间<strong>{selectedNode.finishedAt || "—"}</strong></span>
            </>}
          </div>
          {selectedNode.aggregate && onOpenRun && !!selectedNode.taskIds?.length && <div className="agent-flow-task-list"><small>关联任务</small><div>{selectedNode.taskIds.map(runId => <button type="button" className="agent-flow-task-link" key={runId} onClick={() => { setSelectedNodeId(""); onOpenRun(runId); }}>{runGoals[runId] || runId}<span>#{runId.slice(0, 8)}</span></button>)}</div></div>}
          {selectedNode.agentStatus && selectedNode.agentStatus !== "active" && <small className="agent-flow-history-note">{"当前 Agent 状态：" + selectedNode.agentStatus + "，历史节点仍按任务创建时的快照展示。"}</small>}
          {!selectedNode.aggregate && onOpenTimeline && <button type="button" className="primary" onClick={() => onOpenTimeline(selectedNode.stepSeqs)}>在执行时间线中查看步骤</button>}
        </div>
      </div>
    )}
    </div>
  </section>;
}
