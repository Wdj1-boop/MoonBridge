import { useEffect, useState } from "react";
import { Activity, BrainCircuit, Check, Settings2 } from "lucide-react";

const evaluationCases = [
  { question: "你能做什么", expectedIntent: "HELP", expectedRoute: "DIRECT_ANSWER" },
  { question: "公司的请假制度是什么", expectedIntent: "KNOWLEDGE_QA", expectedRoute: "KNOWLEDGE" },
  { question: "查询 C-102 在 2026-11 的订单", expectedIntent: "BUSINESS_QUERY", expectedRoute: "BUSINESS" },
  { question: "查一下", expectedIntent: "BUSINESS_QUERY", expectedRoute: "CLARIFY" },
  { question: "把 C-102 的备注改为每周三对账", expectedIntent: "BUSINESS_ACTION", expectedRoute: "BUSINESS" },
];

type Policy = { autoExecuteThreshold: number; retrieveThreshold: number; clarifyThreshold: number; maxSubtasks: number; enabled: boolean };
type Evaluation = { evaluationId: string; metrics: { total: number; passed: number; passRate: number; intentAccuracy: number; routeAccuracy: number }; createdAt: string };

export function IntentPolicyPanel({ api, notify }: { api: (path: string, body?: unknown) => Promise<any>; notify: (message: string) => void }) {
  const [policy, setPolicy] = useState<Policy>({ autoExecuteThreshold: 80, retrieveThreshold: 60, clarifyThreshold: 40, maxSubtasks: 3, enabled: true });
  const [evaluation, setEvaluation] = useState<Evaluation>();
  const [busy, setBusy] = useState("");
  const [error, setError] = useState("");
  const load = async () => {
    try {
      const [next, history] = await Promise.all([api("assistant/intent-policy"), api("assistant/evaluations")]);
      setPolicy(next); setEvaluation(history?.[0]);
    } catch (reason) { setError(reason instanceof Error ? reason.message : "意图策略读取失败"); }
  };
  useEffect(() => { void load(); }, []);
  const update = (key: keyof Policy, value: number | boolean) => setPolicy(current => ({ ...current, [key]: value }));
  const save = async () => {
    setBusy("save"); setError("");
    try { setPolicy(await api("assistant/intent-policy", policy)); notify("意图与响应策略已保存"); }
    catch (reason) { setError(reason instanceof Error ? reason.message : "策略保存失败"); }
    finally { setBusy(""); }
  };
  const evaluate = async () => {
    setBusy("evaluate"); setError("");
    try { const result = await api("assistant/evaluations", { cases: evaluationCases }); setEvaluation(result); notify("意图回归评测已完成"); }
    catch (reason) { setError(reason instanceof Error ? reason.message : "评测执行失败"); }
    finally { setBusy(""); }
  };
  return <section className="intent-policy-card">
    <div className="intent-policy-head"><span><Settings2 /></span><div><h2>意图与响应策略</h2><p>先理解目的，再决定知识检索、业务接口、多任务或澄清；阈值不会扩大用户权限。</p></div><label className="check"><input type="checkbox" checked={policy.enabled} onChange={event => update("enabled", event.target.checked)} />启用策略</label></div>
    {error && <p className="enterprise-error" role="alert">{error}</p>}
    <div className="intent-threshold-grid">
      <label>自动执行阈值<small>达到该置信度且参数完整时自动处理</small><div><input aria-label="自动执行阈值" type="number" min={0} max={100} value={policy.autoExecuteThreshold} onChange={event => update("autoExecuteThreshold", Number(event.target.value))} /><span>%</span></div></label>
      <label>检索评估阈值<small>中间区间先检索，再根据证据决定</small><div><input aria-label="检索评估阈值" type="number" min={0} max={100} value={policy.retrieveThreshold} onChange={event => update("retrieveThreshold", Number(event.target.value))} /><span>%</span></div></label>
      <label>澄清阈值<small>低于该值时不执行业务调用</small><div><input aria-label="澄清阈值" type="number" min={0} max={100} value={policy.clarifyThreshold} onChange={event => update("clarifyThreshold", Number(event.target.value))} /><span>%</span></div></label>
      <label>最多子任务<small>多意图最多拆分数量</small><select aria-label="最多子任务" value={policy.maxSubtasks} onChange={event => update("maxSubtasks", Number(event.target.value))}><option value={1}>1</option><option value={2}>2</option><option value={3}>3</option></select></label>
    </div>
    <div className="intent-policy-foot"><div className="intent-evaluation-summary"><BrainCircuit />{evaluation ? <><span>最近评测</span><strong>{evaluation.metrics.passRate}%</strong><small>意图 {evaluation.metrics.intentAccuracy}% · 路由 {evaluation.metrics.routeAccuracy}% · {evaluation.metrics.passed}/{evaluation.metrics.total} 通过</small></> : <small>尚未运行意图回归评测</small>}</div><div className="actions"><button type="button" disabled={!!busy} onClick={() => void evaluate()}><Activity />{busy === "evaluate" ? "评测中…" : "运行回归评测"}</button><button type="button" className="primary" disabled={!!busy} onClick={() => void save()}><Check />{busy === "save" ? "保存中…" : "保存策略"}</button></div></div>
  </section>;
}
