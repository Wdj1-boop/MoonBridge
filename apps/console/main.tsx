import { useState, useEffect } from "react";
import { createRoot } from "react-dom/client";
import {
  Boxes,
  FileCode2,
  History,
  ChevronDown,
  Sparkles,
  ArrowRight,
  Check,
  ClipboardList,
  ShieldCheck,
  Activity,
  Eye,
  Download,
  X,
  Search,
  ChevronRight,
  ChevronLeft,
  LoaderCircle,
  FileSearch,
  Send,
  TriangleAlert,
  ChartNoAxesCombined,
  LockKeyhole,
} from "lucide-react";
import {
  SignIn,
  Frame,
  Empty,
  Toast,
  Confirm,
  Raw,
  type Confirmation,
} from "./elements";
import {
  type Actor,
  type Item,
  type Cap,
  type Definition,
  label,
  fmt,
} from "./model";
import { Brand } from "./Brand";
import "./ui.css";

let bearer = "";
let localDemo = false;
const sessionKey = "moonbridge.native.local";
async function request<T>(
  path: string,
  body?: unknown,
  rev?: number,
): Promise<T> {
  const headers: Record<string, string> = {
    "Content-Type": "application/json",
  };
  if (bearer) headers.Authorization = "Bearer " + bearer;
  if (rev) headers["If-Match"] = '"' + rev + '"';
  if (body) headers["Idempotency-Key"] = crypto.randomUUID();
  const r = await fetch("/api/v1/" + path, {
    method: body ? "POST" : "GET",
    headers,
    body: body ? JSON.stringify(body) : undefined,
    signal: AbortSignal.timeout(12000),
  });
  if (!r.headers.get("content-type")?.includes("application/json"))
    throw Error("请通过企业身份入口重新登录");
  const x = await r.json();
  if (!r.ok) throw Error(label(x.code) + " · " + x.traceId);
  return x;
}

const theme = (k: string) =>
  [
    "SUCCEEDED",
    "COMPLETED",
    "READY",
    "PUBLISHED",
    "APPROVED",
    "MANUALLY_COMPLETED",
  ].includes(k)
    ? "green"
    : ["FAILED", "REJECTED", "INVALIDATED", "UNKNOWN"].includes(k)
      ? "red"
      : [
            "PENDING_APPROVAL",
            "PARTIAL",
            "MANUAL_REQUIRED",
            "PREVIEWED",
            "BLOCKED",
          ].includes(k)
        ? "amber"
        : ["RUNNING", "COMMITTING", "QUEUED", "VALIDATED", "REVIEWED"].includes(
              k,
            )
          ? "blue"
          : "grey";
function Status({ value }: { value: string }) {
  return <span className={"badge " + theme(value)}>{label(value)}</span>;
}
const pretty = (v: unknown) => JSON.stringify(v, null, 2);
function App() {
  const [connecting, setConnecting] = useState(true);
  const [me, setMe] = useState<Actor>(),
    [tab, setTab] = useState("我的业务"),
    [msg, setMsg] = useState(""),
    [busy, setBusy] = useState(false);
  const [items, setItems] = useState<Item[]>([]),
    [item, setItem] = useState<Item>(),
    [evidence, setEvidence] = useState("");
  const [code, setCode] = useState(""),
    [target, setTarget] = useState(""),
    [month, setMonth] = useState(""),
    [metrics, setMetrics] = useState<string[]>([]),
    [note, setNote] = useState("");
  const [reason, setReason] = useState(""),
    [question, setQuestion] = useState(""),
    [remote, setRemote] = useState(false),
    [defs, setDefs] = useState<Definition[]>([]),
    [spec, setSpec] = useState(""),
    [newCode, setNewCode] = useState(""),
    [report, setReport] = useState(""),
    [scope, setScope] = useState("");
  const [success, notify] = useState(""),
    [confirming, confirmWith] = useState<Confirmation>();
  const ask = (title: string, message: string, danger = false) =>
    new Promise<boolean>((resolve) =>
      confirmWith({ title, message, danger, resolve }),
    );
  useEffect(() => {
    if (success) {
      const t = setTimeout(() => notify(""), 3400);
      return () => clearTimeout(t);
    }
  }, [success]);
  useEffect(() => {
    document.title = (me ? tab : "登录工作台") + " · MoonBridge Native";
  }, [tab, me]);
  useEffect(() => {
    if (item?.id) {
      document
        .querySelector<HTMLElement>(".detail")
        ?.focus({ preventScroll: true });
      document.querySelector(".detail")?.scrollIntoView({ block: "nearest" });
    }
  }, [item?.id]);
  const caps = me?.capabilities || [],
    cap = caps.find((c) => c.code === code),
    write = cap?.risk === "R2";
  const [bindings, setBindings] = useState<
    {
      id: string;
      subject: string;
      client: string;
      agent: string;
      active: boolean;
      valid_until: string;
    }[]
  >([]);
  const [binding, setBinding] = useState("");
  const right = (r: string) => !!me?.rights.includes(r);
  const choose = (c?: Cap) => {
    if (localDemo) {
      setTarget(c?.subject === "supplierId" ? "V-102" : "C-102");
      setMonth("2026-11");
    }
    setCode(c?.code || "");
    setMetrics(c?.metrics || []);
    setQuestion("");
    setNote("");
    setItem(undefined);
  };
  const open = (v?: Item) => {
    setItem(v);
    setEvidence("");
    setReason("");
  };
  const task = async (f: () => Promise<void>) => {
    if (busy) return;
    setBusy(true);
    notify("");
    setMsg("");
    try {
      await f();
    } catch (e) {
      setMsg(
        e instanceof SyntaxError
          ? "请检查 JSON 格式，包括字段引号和逗号"
          : e instanceof TypeError ||
              (e instanceof DOMException && e.name === "TimeoutError")
            ? "请求失败或超时，请检查网络并刷新任务，避免重复提交"
            : e instanceof Error
              ? e.message
              : "请求异常，请刷新任务记录核对结果",
      );
    } finally {
      setBusy(false);
    }
  };
  const refresh = async () => {
    const data = await request<Actor>("me");
    setMe(data);
    setItems(await request<Item[]>("history"));
    if (!data.capabilities.some((c) => c.code === code))
      choose(
        (localDemo &&
          data.capabilities.find((c) => c.code === "sales.customer_month")) ||
          data.capabilities[0],
      );
  };
  const load = async (t: string) => {
    setTab(t);
    if (t === tab) notify("");
    open();
    setReport("");
    await refresh();
    if (t === "能力管理") setDefs(await request<Definition[]>("definitions"));
    if (t === "访问治理" && right("audit"))
      setBindings(await request("bindings"));
    if (t === "运行监控") setReport(pretty(await request("metrics")));
  };
  useEffect(() => {
    void task(async () => {
      if (location.hostname === "127.0.0.1") {
        const info = await fetch("/health", {
          cache: "no-store",
          signal: AbortSignal.timeout(3000),
        })
          .then((r) => r.json())
          .catch(() => null);
        localDemo =
          info?.service === "MoonBridge Native" && info.localDemo === true;
      }
      if (localDemo) {
        bearer = sessionStorage.getItem(sessionKey) || "";
        if (!bearer) return;
      }
      await refresh();
    }).finally(() => setConnecting(false));
  }, []);
  useEffect(() => {
    if (
      !item ||
      ![
        "PENDING_APPROVAL",
        "RUNNING",
        "QUEUED",
        "COMMITTING",
        "UNKNOWN",
      ].includes(item.state)
    )
      return;
    let live = true;
    const t = setInterval(async () => {
      try {
        const v = await request<Item>(item.kind + "/" + item.id);
        if (live && v.rev !== item.rev) {
          setItem(v);
          setItems(await request<Item[]>("history"));
        }
      } catch {
        if (live) {
          setMsg("权限或连接变化，请刷新任务记录");
          open();
        }
      }
    }, 1200);
    return () => {
      live = false;
      clearInterval(t);
    };
  }, [item]);
  const run = async () => {
    if (!cap) return;
    const input = write
      ? { customerId: target, note }
      : { [cap.subject]: target, month, metrics };
    open(
      await request<Item>(write ? "operations" : "plans", {
        capability: code,
        input,
      }),
    );
    await refresh();
  };
  const act = async (action: string, payload: object = {}) => {
    if (!item) return;
    const title =
      action === "decisions"
        ? "decision" in payload && payload.decision === "APPROVE"
          ? "批准此版本"
          : "驳回申请"
        : label(action);
    if (
      !(await ask(
        title,
        "目标 " +
          item.target +
          " · 当前修订 " +
          item.rev +
          "。请核对变更内容和当前状态。",
        ["取消申请", "驳回申请", "提交变更"].includes(title),
      ))
    )
      return;
    const v = await request<Item>(
      item.kind + "/" + item.id + "/" + action,
      payload,
      item.rev,
    );
    open(v);
    await refresh();
    notify(title + "请求已处理");
  };
  const preview = async (design = false) => {
    const data = await request<{
      draft: { metrics: string[]; month: string } | null;
      issue: string;
      mode: string;
    }>("suggestions", {
      capability: design ? "sales.customer_month" : code,
      question,
      design,
      allowModel: remote,
    });
    if (!data.draft) {
      setMsg(label(data.issue) || "未生成候选，请手动填写");
      return;
    }
    if (design) setSpec(pretty(data.draft));
    else {
      setMonth(data.draft.month);
      setMetrics(data.draft.metrics);
    }
    notify(
      (data.mode === "model" ? "模型建议" : "本地规则或降级结果") +
        " · 请逐项确认条件后再预览",
    );
  };
  const suggest = (design: boolean) => (
    <details className="assistant">
      <summary>
        <Sparkles />
        {design ? "辅助生成指标映射" : "用自然语言填写条件"}
        <ChevronDown />
      </summary>
      <textarea
        aria-label="需求描述"
        value={question}
        onChange={(e) => setQuestion(e.target.value)}
        placeholder={design ? "输入已脱敏的字段说明" : "上月订单、出货和毛利"}
      />
      <label className="check">
        <input
          type="checkbox"
          checked={remote}
          onChange={(e) => setRemote(e.target.checked)}
        />
        允许使用已配置模型处理本次脱敏描述
      </label>
      <button
        type="button"
        disabled={!question.trim()}
        onClick={() => task(() => preview(design))}
      >
        生成候选
      </button>
    </details>
  );
  if (connecting)
    return (
      <main className="loading">
        <Brand />
        <LoaderCircle className="spin" />
        <span role="status">正在连接工作台…</span>
      </main>
    );
  if (!me)
    return (
      <SignIn
        demo={localDemo}
        busy={busy}
        error={msg}
        onLogin={(username, password) =>
          void task(async () => {
            bearer = "";
            const result = await request<{ token: string }>("local-login", {
              username,
              password,
            });
            bearer = result.token;
            await refresh();
            sessionStorage.setItem(sessionKey, bearer);
          })
        }
        onToken={(key) => {
          bearer = key;
          void task(refresh);
        }}
      />
    );
  const mine = item?.owner_name === me.name;
  const bound = { expectedDigest: item?.digest };
  const op = item?.kind === "operations",
    manual = op || item?.kind === "tickets";
  const state = item?.state;
  const tabs = [
    "我的业务",
    "审批与处理",
    ...(right("catalog") ? ["能力管理"] : []),
    "访问治理",
    ...(right("operate") ? ["运行监控"] : []),
  ];
  const records = items.filter((i) =>
    tab === "审批与处理"
      ? ["operations", "tickets"].includes(i.kind)
      : i.owner_name === me.name,
  );

  const pending = items.filter(
    (v) =>
      v.state === "PENDING_APPROVAL" &&
      v.owner_name !== me.name &&
      right("approve"),
  ).length;
  return (
    <Frame
      name={me.name}
      department={me.department}
      writes={me.writes}
      demo={localDemo}
      busy={busy}
      tab={tab}
      tabs={tabs}
      pending={pending}
      go={(t) =>
        void task(async () => {
          await load(t);
          if (t === tab) notify("已刷新当前页面");
        })
      }
      logout={() => {
        sessionStorage.removeItem(sessionKey);
        bearer = "";
        location.reload();
      }}
    >
      {confirming && (
        <Confirm
          data={confirming}
          finish={(ok) => {
            confirmWith(undefined);
            confirming.resolve(ok);
          }}
        />
      )}
      {(msg || success) && (
        <Toast
          key={msg || success}
          text={msg || success}
          error={!!msg}
          close={() => {
            setMsg("");
            notify("");
          }}
        />
      )}
      <fieldset disabled={busy} className="stack" aria-busy={busy}>
        {tab === "我的业务" && (
          <div className="columns">
            <article className="composer">
              <div className="row">
                <h2>
                  <Boxes />
                  选择业务能力
                </h2>
                {cap && (
                  <span className={"badge " + (write ? "amber" : "blue")}>
                    {cap.risk} · {write ? "受控变更" : "只读查询"}
                  </span>
                )}
              </div>
              {!caps.length ? (
                <Empty title="暂无可用能力">
                  请联系管理员确认授权与发布状态
                </Empty>
              ) : (
                <form
                  onSubmit={(e) => {
                    e.preventDefault();
                    void task(run);
                  }}
                >
                  <div className={"fields " + (write ? "writeFields" : "")}>
                    <label>
                      已发布能力
                      <select
                        value={code}
                        onChange={(e) =>
                          choose(caps.find((c) => c.code === e.target.value))
                        }
                      >
                        {caps.map((c) => (
                          <option key={c.code} value={c.code}>
                            {c.name} · v{c.version}
                          </option>
                        ))}
                      </select>
                    </label>
                    <label>
                      {cap?.subject === "supplierId"
                        ? "供应商编号"
                        : "客户编号"}
                      <input
                        required
                        maxLength={128}
                        value={target}
                        onChange={(e) => setTarget(e.target.value)}
                        placeholder="输入业务系统中的唯一编号"
                      />
                    </label>
                    {!write && (
                      <label>
                        统计月份
                        <input
                          type="month"
                          value={month}
                          required
                          onChange={(e) => setMonth(e.target.value)}
                        />
                      </label>
                    )}
                  </div>
                  {write ? (
                    <label>
                      拟修改的备注
                      <textarea
                        required
                        maxLength={500}
                        value={note}
                        onChange={(e) => setNote(e.target.value)}
                      />
                    </label>
                  ) : (
                    <>
                      <div className="checks">
                        <span>统计指标</span>
                        {cap?.metrics.map((k) => (
                          <label className="check" key={k}>
                            <input
                              type="checkbox"
                              checked={metrics.includes(k)}
                              onChange={() =>
                                setMetrics(
                                  metrics.includes(k)
                                    ? metrics.filter((x) => x !== k)
                                    : [...metrics, k],
                                )
                              }
                            />
                            {label(k)}
                          </label>
                        ))}
                      </div>
                      {suggest(false)}
                    </>
                  )}
                  <div className="row submit">
                    <small>
                      {localDemo
                        ? (cap?.subject === "supplierId"
                            ? "样例 · V-102"
                            : "样例 · C-102") + (write ? "" : " / 2026-11")
                        : write
                          ? "预检不会写入系统"
                          : "按上海时区统计"}
                    </small>
                    <button
                      className="primary"
                      disabled={busy || !cap || (!write && !metrics.length)}
                    >
                      {write ? "创建变更预检" : "预览查询条件"}
                      <ArrowRight />
                    </button>
                  </div>
                </form>
              )}
            </article>
            <Process
              cap={cap}
              item={item}
              target={target}
              month={month}
              write={write}
            />
          </div>
        )}
        {item && (
          <article className="detail" tabIndex={-1}>
            <div className="row">
              <h2>
                <FileSearch />
                {label(item.kind)} · {item.target} ·{" "}
                {item.input?.month || "业务变更"}
              </h2>
              <Status value={item.state} />
              <button
                className="icon ghost"
                aria-label="关闭"
                onClick={() => open()}
              >
                <X />
              </button>
            </div>
            <small className="mono">
              {item.id} · {item.owner_name} · v{item.version}
            </small>
            {["RUNNING", "QUEUED", "COMMITTING"].includes(item.state) && (
              <div className="pending" role="status">
                <LoaderCircle className="spin" />
                正在处理，结果将自动更新
              </div>
            )}
            {item.input?.metrics && (
              <p>{item.input.metrics.map(label).join(" / ")} · 上海时区</p>
            )}
            {item.result?.metrics && (
              <div className="grid">
                {item.result.metrics.map((m) => (
                  <section key={m.code}>
                    <small>{label(m.code)}</small>
                    <strong>
                      {m.error
                        ? "数据不完整"
                        : m.empty
                          ? "无入账记录"
                          : m.amounts
                            ? Object.entries(m.amounts)
                                .map(([k, v]) => v + " " + k)
                                .join(" / ")
                            : m.value + " 笔"}
                    </strong>
                    <small>{m.error || m.source + " · " + m.dateField}</small>
                  </section>
                ))}
              </div>
            )}
            {item.result?.asOf && (
              <p>数据截止 {item.result.asOf} · 各指标独立统计</p>
            )}
            {item.result?.error && (
              <p role="alert">{label(item.result.error)}</p>
            )}
            {op && (
              <>
                <div className="grid">
                  <section>
                    当前备注 · 版本 {item.result.before?.version}
                    <strong>{item.result.before?.note || "空"}</strong>
                  </section>
                  <section>
                    拟修改为<strong>{item.result.after?.note}</strong>
                  </section>
                </div>
                <p>
                  审批有效期至 {fmt(item.expires)} ·{" "}
                  {item.result?.risk === "R3"
                    ? "R3 沙箱双人审批"
                    : "R2 独立审批"}
                </p>
                {item.result.reason && <p>审批意见　{item.result.reason}</p>}
              </>
            )}
            {["UNKNOWN", "MANUAL_REQUIRED"].includes(item.state) && (
              <p role="alert">
                结果未确认，请勿重复提交。流水号 {item.command || "人工办理单"}
              </p>
            )}
            {manual &&
              ((state === "PENDING_APPROVAL" && !mine && right("approve")) ||
                (state === "MANUAL_REQUIRED" && right("resolve"))) && (
                <label>
                  审批意见或 ERP 核对凭据
                  <input
                    value={reason}
                    onChange={(e) => setReason(e.target.value)}
                  />
                </label>
              )}
            {manual && state === "MANUAL_REQUIRED" && right("resolve") && (
              <div>
                {item.result.assignee ? (
                  <p>处理人 {item.result.assignee}</p>
                ) : (
                  <button onClick={() => task(() => act("claim"))}>
                    认领处理
                  </button>
                )}
                {item.result.proposal && (
                  <p>
                    {item.result.proposal.by} 提议{" "}
                    {label(item.result.proposal.outcome)}
                    ，请独立核实并输入相同的凭据编号 {item.result.proposal.ref}
                  </p>
                )}
              </div>
            )}
            <div className="actions detailActions">
              {state === "READY" && (
                <button
                  className="primary"
                  onClick={() =>
                    task(async () => {
                      open(await request<Item>("runs", { planId: item.id }));
                      await refresh();
                    })
                  }
                >
                  确认查询
                </button>
              )}
              {item.result?.operationId && (
                <button
                  className="primary"
                  onClick={() =>
                    task(async () =>
                      open(
                        await request<Item>(
                          "operations/" + item.result.operationId,
                        ),
                      ),
                    )
                  }
                >
                  查看变更差异
                </button>
              )}
              {state === "PREVIEWED" && mine && (
                <button
                  className="primary"
                  onClick={() => task(() => act("submit", bound))}
                >
                  确认送审
                </button>
              )}
              {state === "PENDING_APPROVAL" &&
                !mine &&
                right("approve") &&
                ["APPROVE", "REJECT"].map((d) => (
                  <button
                    key={d}
                    className={d === "APPROVE" ? "primary" : "danger"}
                    disabled={!reason.trim()}
                    onClick={() =>
                      task(() =>
                        act("decisions", { ...bound, decision: d, reason }),
                      )
                    }
                  >
                    {d === "APPROVE" ? "批准此版本" : "驳回"}
                  </button>
                ))}
              {mine && state === "APPROVED" && (
                <button
                  disabled={!me.writes}
                  className="primary"
                  onClick={() => task(() => act("commit", bound))}
                >
                  提交变更
                </button>
              )}
              {mine &&
                [
                  "PREVIEWED",
                  "PENDING_APPROVAL",
                  "APPROVED",
                  "QUEUED",
                  "RUNNING",
                ].includes(item.state) && (
                  <button onClick={() => task(() => act("cancel"))}>
                    取消申请
                  </button>
                )}
              {mine && state === "SUCCEEDED" && item.result.version && (
                <button onClick={() => task(() => act("compensations"))}>
                  申请恢复旧值
                </button>
              )}
              {op &&
                ["MANUAL_REQUIRED", "UNKNOWN"].includes(item.state) &&
                right("resolve") && (
                  <button onClick={() => task(() => act("reconcile"))}>
                    只读查证
                  </button>
                )}
              {manual && state === "MANUAL_REQUIRED" && right("resolve") && (
                <>
                  {item.result.proposal ? (
                    <button
                      disabled={reason !== item.result.proposal.ref}
                      onClick={() =>
                        task(() => act("reviews", { externalRef: reason }))
                      }
                    >
                      独立复核结案
                    </button>
                  ) : (
                    ["SUCCEEDED", "NOT_EXECUTED"].map((x) => (
                      <button
                        key={x}
                        disabled={!reason}
                        onClick={() =>
                          task(() =>
                            act("proposals", {
                              outcome: x,
                              externalRef: reason,
                            }),
                          )
                        }
                      >
                        提议 · {label(x)}
                      </button>
                    ))
                  )}
                </>
              )}
              <button
                onClick={() =>
                  task(async () =>
                    setEvidence(pretty(await request("evidence/" + item.id))),
                  )
                }
              >
                <Eye />
                查看证据
              </button>
            </div>
            {evidence && (
              <>
                <a
                  href={
                    "data:application/json;charset=utf-8," +
                    encodeURIComponent(evidence)
                  }
                  download={item.id + ".json"}
                >
                  <Download />
                  导出证据
                </a>
                <pre tabIndex={0}>{evidence}</pre>
              </>
            )}
          </article>
        )}
        {["我的业务", "审批与处理"].includes(tab) && (
          <HistoryList
            key={tab}
            records={records}
            caps={caps}
            approval={tab === "审批与处理"}
            active={item?.id}
            open={open}
          />
        )}
        {tab === "能力管理" && (
          <div className="columns catalog">
            <article>
              <div className="row">
                <h2>
                  <Boxes />
                  定义与发布
                </h2>
                <small>{defs.length} 个版本</small>
              </div>
              {!defs.length && (
                <Empty title="暂无业务定义">使用编辑器创建第一份草稿</Empty>
              )}
              {defs.map((d) => (
                <section
                  key={d.code + d.version}
                  className={
                    "definition " + (newCode === d.code ? "chosen" : "")
                  }
                >
                  <div className="row">
                    <strong>{String(d.spec.name || d.code)}</strong>
                    <Status value={d.status} />
                  </div>
                  <small className="mono">
                    {d.code} · v{d.version}
                  </small>
                  <div className="row">
                    <small>创建人 · {d.author}</small>
                    <div className="actions">
                      <button
                        onClick={() => {
                          setSpec(pretty(d.spec));
                          setNewCode(d.code);
                          document
                            .querySelector<HTMLElement>("#editor")
                            ?.focus();
                        }}
                      >
                        查看定义
                      </button>
                      {Object.entries({
                        DRAFT: "validate",
                        VALIDATED: "review",
                        REVIEWED: "publish",
                        PUBLISHED: "suspend",
                      }).map(
                        ([k, v]) =>
                          k === d.status &&
                          d.spec.type === "query" && (
                            <button
                              key={k}
                              className={v === "suspend" ? "danger" : "primary"}
                              onClick={() =>
                                task(async () => {
                                  if (
                                    await ask(
                                      label(v) + "能力",
                                      d.code +
                                        " · v" +
                                        d.version +
                                        (v === "suspend"
                                          ? "。停用后，用户将无法发起新查询。"
                                          : "。请检查定义版本及指标映射。"),
                                      v === "suspend",
                                    )
                                  ) {
                                    await request("definitions", {
                                      code: d.code,
                                      version: d.version,
                                      action: v,
                                    });
                                    await load(tab);
                                    notify("能力已" + label(v));
                                  }
                                })
                              }
                            >
                              {label(v)}
                            </button>
                          ),
                      )}
                    </div>
                  </div>
                </section>
              ))}
            </article>
            <article>
              <h2>
                <FileCode2 />
                定义编辑器
              </h2>
              <form
                className="vert"
                onSubmit={(e) => {
                  e.preventDefault();
                  void task(async () => {
                    let parsed;
                    try {
                      parsed = JSON.parse(spec);
                    } catch {
                      throw Error("定义格式有误，请检查 JSON 引号、逗号及括号");
                    }
                    await request("definitions", {
                      code: newCode,
                      action: "draft",
                      spec: parsed,
                    });
                    await load(tab);
                    notify("新草稿已保存");
                  });
                }}
              >
                <label>
                  查询能力编码
                  <input
                    id="editor"
                    required
                    placeholder="例如 sales.customer_month"
                    value={newCode}
                    onChange={(e) => setNewCode(e.target.value)}
                  />
                </label>
                <label>
                  JSON 定义
                  <textarea
                    spellCheck={false}
                    required
                    className="mono"
                    rows={12}
                    placeholder="选择已有定义查看，或输入新的 JSON 定义"
                    value={spec}
                    onChange={(e) => setSpec(e.target.value)}
                  />
                </label>
                {suggest(true)}
                <div className="row">
                  <small>保存为新版本，审核后发布</small>
                  <button
                    className="primary"
                    disabled={!spec.trim() || !newCode.trim()}
                  >
                    <Send />
                    保存新草稿
                  </button>
                </div>
              </form>
            </article>
          </div>
        )}
        {tab === "访问治理" && (
          <div className="columns policy">
            <article>
              <h2>
                <ShieldCheck />
                身份权限求值
              </h2>
              <form
                className="vert"
                onSubmit={(e) => {
                  e.preventDefault();
                  void task(async () => {
                    setReport("");
                    setReport(
                      pretty(
                        await request("policy/evaluate", { scope, binding }),
                      ),
                    );
                  });
                }}
              >
                {right("audit") && (
                  <label>
                    本部门委派
                    <select
                      value={binding}
                      onChange={(e) => {
                        setBinding(e.target.value);
                        setReport("");
                      }}
                    >
                      <option value="">当前身份 · {me.name}</option>
                      {bindings.map((v) => (
                        <option
                          key={v.id}
                          value={v.id}
                          disabled={
                            !v.active || Date.parse(v.valid_until) <= Date.now()
                          }
                        >
                          {v.subject} · {v.client} · {v.agent || "工作台"} ·{" "}
                          {fmt(v.valid_until)}
                        </option>
                      ))}
                    </select>
                  </label>
                )}
                <label>
                  能力编码
                  <input
                    list="capcodes"
                    required
                    placeholder="选择或输入能力编码"
                    value={scope}
                    onChange={(e) => {
                      setScope(e.target.value);
                      setReport("");
                    }}
                  />
                </label>
                <datalist id="capcodes">
                  {caps.map((c) => (
                    <option key={c.code} value={c.code}>
                      {c.name}
                    </option>
                  ))}
                </datalist>
                <div className="actions">
                  {caps.map((c) => (
                    <button
                      type="button"
                      key={c.code}
                      className="chip"
                      aria-pressed={scope === c.code}
                      onClick={() => {
                        setScope(c.code);
                        setReport("");
                      }}
                    >
                      {c.name}
                    </button>
                  ))}
                </div>
                <button className="primary" disabled={!scope.trim()}>
                  <ShieldCheck />
                  检查权限交集
                </button>
              </form>
            </article>
            <article>
              <h2>
                <LockKeyhole />
                求值结果
              </h2>
              {report ? (
                <Evaluation value={report} />
              ) : (
                <Empty title="等待权限检查">
                  选择身份与能力，查看各层授权结果
                </Empty>
              )}
            </article>
          </div>
        )}
        {tab === "运行监控" && (
          <>
            {report && <Monitor value={report} />}
            <article className="row controls">
              <div>
                <h2>
                  <LockKeyhole />
                  写入控制
                </h2>
                <p>切换开关会使旧预检失效，审批和版本校验仍会生效。</p>
              </div>
              <button
                className={me.writes ? "danger" : "primary"}
                onClick={() =>
                  task(async () => {
                    const action = me.writes ? "暂停写入" : "开放写入";
                    if (
                      await ask(
                        action,
                        "切换后，已有预检将失效。请通知相关人员重新预检，再提交变更。",
                        true,
                      )
                    ) {
                      await request("controls", { writes: !me.writes });
                      await load(tab);
                      notify("写入设置已更新");
                    }
                  })
                }
              >
                {me.writes ? "暂停写入" : "开放写入"}
              </button>
            </article>
            {report && <Raw value={report} />}
          </>
        )}
      </fieldset>
    </Frame>
  );
}

function Process({
  cap,
  item,
  target,
  month,
  write,
}: {
  cap?: Cap;
  item?: Item;
  target: string;
  month: string;
  write: boolean;
}) {
  const linked =
    item?.capability === cap?.code &&
    item?.target === target &&
    (write || item?.input?.month === month);
  const steps = write
    ? ["填写变更", "预检差异", "独立审批", "提交变更"]
    : ["填写条件", "预览确认", "执行查询"];
  const step = !linked
    ? 0
    : write
      ? item?.state === "APPROVED" || item?.state === "SUCCEEDED"
        ? 3
        : item?.state === "PENDING_APPROVAL"
          ? 2
          : 1
      : item?.kind === "plans"
        ? 1
        : 2;
  const complete =
    linked &&
    ["COMPLETED", "SUCCEEDED"].includes(item?.state || "") &&
    item?.kind !== "jobs";
  return (
    <article className="process">
      <h2>
        <ClipboardList />
        操作流程
      </h2>
      <ol>
        {steps.map((s, i) => (
          <li
            key={s}
            className={
              i < step || complete ? "done" : i === step ? "current" : ""
            }
          >
            <b>{i < step || complete ? <Check /> : i + 1}</b>
            {s}
            {i === step && linked && item && <Status value={item.state} />}
          </li>
        ))}
      </ol>
      <div className="scopeNote">
        <ShieldCheck />
        <div>
          <b>{write ? "变更需独立审批" : "查询不会修改数据"}</b>
          <small>
            {write
              ? "提交前请核对变更前后的内容。"
              : "可在任务详情中查看并导出证据。"}
          </small>
        </div>
      </div>
    </article>
  );
}

function HistoryList({
  records,
  caps,
  active,
  approval,
  open,
}: {
  records: Item[];
  caps: Cap[];
  active?: string;
  approval: boolean;
  open: (v: Item) => void;
}) {
  const [filter, setFilter] = useState(""),
    [search, setSearch] = useState(""),
    [page, setPage] = useState(0);
  const name = (v: Item) =>
    caps.find((c) => c.code === v.capability)?.name || v.capability;
  const rows = records.filter(
    (v) =>
      (!filter || v.state === filter) &&
      [v.owner_name, v.target, name(v), v.capability, v.id]
        .join(" ")
        .toLowerCase()
        .includes(search.trim().toLowerCase()),
  );
  const maxPage = Math.max(0, Math.ceil(rows.length / 8) - 1),
    index = Math.min(maxPage, page);
  return (
    <article className="history">
      <div className="row">
        <h2>
          {approval ? <ClipboardList /> : <History />}
          {approval ? "审批与处理记录" : "最近任务"}
          <small>{rows.length}</small>
        </h2>
        <div className="tools">
          <span className="inside">
            <Search />
            <input
              aria-label="搜索任务"
              placeholder="搜索对象、能力或发起人"
              type="search"
              value={search}
              onChange={(e) => {
                setPage(0);
                setSearch(e.target.value);
              }}
            />
          </span>
          <select
            value={filter}
            aria-label="按状态筛选"
            onChange={(e) => {
              setPage(0);
              setFilter(e.target.value);
            }}
          >
            <option value="">全部状态</option>
            {Array.from(
              new Set([
                ...records.map((v) => v.state),
                ...(filter ? [filter] : []),
              ]),
            ).map((s) => (
              <option key={s} value={s}>
                {label(s)}
              </option>
            ))}
          </select>
        </div>
      </div>
      {rows.length ? (
        <>
          <div className="record headings">
            <span>业务对象</span>
            <span>任务类型</span>
            <span>发起人</span>
            <span>创建时间</span>
            <span>状态</span>
          </div>
          {rows.slice(index * 8, index * 8 + 8).map((v) => (
            <button
              key={v.id}
              className="record"
              aria-pressed={active === v.id}
              onClick={() => open(v)}
            >
              <span>
                <b>{v.target}</b>
                <small>{name(v)}</small>
              </span>
              <span>{label(v.kind)}</span>
              <span>{v.owner_name}</span>
              <span>{fmt(v.created)}</span>
              <Status value={v.state} />
              <ChevronRight />
            </button>
          ))}
          {maxPage > 0 && (
            <div className="actions end pages">
              <small>
                第 {index + 1} / {maxPage + 1} 页
              </small>
              <button
                aria-label="上一页"
                className="icon"
                disabled={!index}
                onClick={() => setPage(index - 1)}
              >
                <ChevronLeft />
              </button>
              <button
                aria-label="下一页"
                className="icon"
                disabled={index === maxPage}
                onClick={() => setPage(index + 1)}
              >
                <ChevronRight />
              </button>
            </div>
          )}
        </>
      ) : (
        <Empty
          title={
            records.length
              ? "没有匹配的任务"
              : approval
                ? "暂无审批或人工处理记录"
                : "还没有任务"
          }
        >
          {records.length ? (
            <button
              onClick={() => {
                setSearch("");
                setFilter("");
                setPage(0);
              }}
            >
              清除筛选
            </button>
          ) : approval ? (
            "新的变更申请和人工办理单会显示在这里。"
          ) : (
            "发起查询或变更后，可在这里查看进度和证据。"
          )}
        </Empty>
      )}
    </article>
  );
}
function Evaluation({ value }: { value: string }) {
  const data = JSON.parse(value);
  return (
    <>
      <div className="row score">
        <b>{data.department}</b>
        <span className={"badge " + (data.allowed ? "green" : "red")}>
          {data.allowed ? "允许访问" : "拒绝访问"}
        </span>
      </div>
      {Object.entries({
        person: "人员授权",
        client: "客户端授权",
        agent: "代理授权",
        denied: "显式拒绝",
      }).map(([k, v]) => (
        <div className="row rule" key={k}>
          {v}
          <span
            className={!!data[k] !== (k === "denied") ? "positive" : "negative"}
          >
            {k === "denied"
              ? data[k]
                ? "命中"
                : "未命中"
              : data[k]
                ? "已授权"
                : "未授权"}
          </span>
        </div>
      ))}
      <p>排除的指标 · {data.excludedMetrics?.map(label).join("、") || "无"}</p>
      <Raw value={value} />
    </>
  );
}
function Monitor({ value }: { value: string }) {
  const data = JSON.parse(value),
    states: Record<string, number> = data.states || {},
    sum = (...keys: string[]) =>
      keys.reduce((total, k) => total + (states[k] || 0), 0),
    total = sum(...Object.keys(states));
  const stats = [
    { icon: ChartNoAxesCombined, name: "资源总数", n: total },
    {
      icon: Activity,
      name: "执行中",
      n: sum("QUEUED", "RUNNING", "COMMITTING"),
    },
    {
      icon: FileSearch,
      name: "需核对或人工处理",
      n: sum("UNKNOWN", "MANUAL_REQUIRED"),
    },
    { icon: TriangleAlert, name: "投递死信", n: data.deadLetters },
  ];
  return (
    <>
      <div className="stats">
        {stats.map(({ icon: Icon, name, n }) => (
          <article key={name}>
            <Icon />
            <div>
              <small>{name}</small>
              <strong>{n}</strong>
            </div>
          </article>
        ))}
      </div>
      <article>
        <div className="row">
          <h2>
            <Activity />
            状态分布
          </h2>
          <small>
            {data.oldestUnknown
              ? "最早待核对时间 · " + fmt(data.oldestUnknown)
              : "暂无待核对记录"}
          </small>
        </div>
        {total ? (
          Object.entries(states)
            .sort((a, b) => b[1] - a[1])
            .map(([state, n]) => (
              <div key={state} className={"distribution " + theme(state)}>
                <span>{label(state)}</span>
                <progress value={n} max={total} />
                <b>{n}</b>
              </div>
            ))
        ) : (
          <Empty title="暂无运行数据" />
        )}
      </article>
    </>
  );
}
createRoot(document.getElementById("root")!).render(<App />);
