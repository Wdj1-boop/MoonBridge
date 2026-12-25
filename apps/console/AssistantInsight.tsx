import { useState } from "react";
import { BrainCircuit, CircleAlert, ListTree, ThumbsDown, ThumbsUp } from "lucide-react";
import type { AssistantIntent, AssistantSubtask } from "./model";

const stateLabels: Record<string, string> = {
  ANSWERED: "已回答",
  COMPLETED: "已完成",
  PREVIEWED: "预检完成",
  CLARIFICATION_REQUIRED: "待补充",
  EVIDENCE_INSUFFICIENT: "证据不足",
  ORCHESTRATION_REQUIRED: "待编排",
  NEEDS_INPUT: "待补充",
  UNSUPPORTED: "暂不支持",
  FAILED: "未完成",
  RUNNING: "执行中",
  QUEUED: "排队中",
};

export function AssistantInsight({ intent, subtasks = [], turnId, onFeedback }: {
  intent?: AssistantIntent;
  subtasks?: AssistantSubtask[];
  turnId?: string;
  onFeedback: (turnId: string, rating: 1 | -1) => Promise<void>;
}) {
  const [feedback, setFeedback] = useState<1 | -1 | 0>(0);
  const [pending, setPending] = useState(false);
  if (!intent?.primaryIntent) return null;
  const evidenceRelevant = ["KNOWLEDGE", "HYBRID"].includes(intent.route || "") || subtasks.some(task => task.needsKnowledge);
  const gaps = evidenceRelevant ? intent.answerability?.gaps || [] : [];
  const send = async (rating: 1 | -1) => {
    if (!turnId || pending) return;
    setPending(true);
    try {
      await onFeedback(turnId, rating);
      setFeedback(rating);
    } finally {
      setPending(false);
    }
  };
  return <section className="assistant-insight" aria-label="意图与响应决策摘要">
    <div className="assistant-intent-overview">
      <span className="assistant-intent-icon"><BrainCircuit /></span>
      <div><small>已理解</small><strong>{intent.primaryLabel || intent.primaryIntent}</strong></div>
      <span className="assistant-confidence">置信度 {intent.confidencePercent ?? Math.round((intent.confidence || 0) * 100)}%</span>
      <span className="assistant-route">{intent.routeLabel || intent.route}</span>
    </div>
    {!!subtasks.length && <details className="assistant-subtasks" open={subtasks.length > 1}>
      <summary><ListTree />{subtasks.length > 1 ? `${subtasks.length} 个子任务分别处理` : "查看响应决策"}</summary>
      <div className="assistant-subtask-list">{subtasks.map((task, index) => <div key={task.id || `${task.type}-${index}`}>
        <span>{index + 1}</span><div><strong>{task.label || task.type}</strong><p>{task.text || task.content}</p>{(task.timeRange?.text || !!task.requestedMetrics?.length || !!task.entities?.length) && <div className="assistant-slots">{task.timeRange?.text && <em>时间：{task.timeRange.text}</em>}{task.entities?.map(entity => <em key={entity.type + entity.value}>对象：{entity.value}</em>)}{!!task.requestedMetrics?.length && <em>指标：{task.requestedMetrics.join("、")}</em>}</div>}</div>
        <small className={task.status === "FAILED" || task.status === "EVIDENCE_INSUFFICIENT" ? "warning" : ""}>{stateLabels[task.status || ""] || task.status || "待处理"}</small>
      </div>)}</div>
    </details>}
    {intent.clarificationRequired && <div className="assistant-clarification"><CircleAlert /><span>需要您补充关键信息后再执行，当前未调用业务接口。</span></div>}
    {!!gaps.length && <details className="assistant-evidence-gaps"><summary><CircleAlert />证据充分性：{intent.answerability?.status === "SUFFICIENT" ? "充分" : intent.answerability?.status === "PARTIAL" ? "部分充分" : "不足"}</summary><ul>{gaps.map(gap => <li key={gap}>{gap}</li>)}</ul></details>}
    {turnId && <div className="assistant-feedback"><span>这次回答是否有帮助？</span><button type="button" aria-label="回答有帮助" title="回答有帮助" disabled={pending || feedback !== 0} className={feedback === 1 ? "selected" : ""} onClick={() => void send(1)}><ThumbsUp />{feedback === 1 ? "已反馈" : "有帮助"}</button><button type="button" aria-label="回答需要改进" title="回答需要改进" disabled={pending || feedback !== 0} className={feedback === -1 ? "selected" : ""} onClick={() => void send(-1)}><ThumbsDown />{feedback === -1 ? "已反馈" : "需改进"}</button></div>}
  </section>;
}
