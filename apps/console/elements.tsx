import { useRef, useEffect, useState, type ReactNode, type KeyboardEvent as ReactKeyboardEvent } from "react";
import {
  ArrowRight,
  ShieldCheck,
  UserRound,
  KeyRound,
  Eye,
  EyeOff,
  BriefcaseBusiness,
  ClipboardCheck,
  LoaderCircle,
  AlertCircle,
  LogOut,
  PanelLeft,
  Building2,
  ChartNoAxesCombined,
  LayoutDashboard,
  Boxes,
  Shield,
  ChevronRight,
  RefreshCw,
  X,
  Inbox,
  TriangleAlert,
  CheckCircle2,
  Code2,
  ChevronDown,
  MessageSquareText,
  BrainCircuit,
  BookOpen,
  Bot,
  Network,
  Database,
  ListChecks,
  History,
} from "lucide-react";
import { Brand, Bridge } from "./Brand";
import { actorLabel, departmentLabel, type DepartmentIdentity } from "./model";
import { navGroups } from "./navigation";

export function navigateTabs(event: ReactKeyboardEvent<HTMLElement>) {
  if (!["ArrowLeft", "ArrowRight", "Home", "End"].includes(event.key) || !(event.target instanceof HTMLButtonElement)) return;
  const tabs = Array.from(event.currentTarget.querySelectorAll<HTMLButtonElement>('[role="tab"]')).filter(tab => !tab.disabled);
  const current = tabs.indexOf(event.target);
  if (current < 0 || !tabs.length) return;
  event.preventDefault();
  const index = event.key === "Home" ? 0 : event.key === "End" ? tabs.length - 1 : (current + (event.key === "ArrowRight" ? 1 : -1) + tabs.length) % tabs.length;
  tabs[index].focus();
  tabs[index].click();
}

export function ErrorText({ children }: { children: ReactNode }) {
  return (
    <div role="alert" className="warning">
      <AlertCircle />
      {children}
    </div>
  );
}
const roles = [
  { id: "admin", role: "管理员", icon: ShieldCheck },
  { id: "sales", role: "业务员", icon: BriefcaseBusiness },
  { id: "finance", role: "审批员", icon: ClipboardCheck },
];
type AuthProps = {
  demo: boolean;
  busy: boolean;
  error: string;
  onLogin: (username: string, password: string) => void;
  onToken: (key: string) => void;
};
export function SignIn({ demo, busy, error, onLogin, onToken }: AuthProps) {
  const [shown, show] = useState(false),
    [user, setUser] = useState("admin"),
    [password, setPassword] = useState("");
  const [key, setKey] = useState("");
  const submitRef = useRef<HTMLButtonElement>(null);
  const ssoBase = String(import.meta.env.VITE_SSO_LOGIN_URL || "").trim();
  const ssoHref = ssoBase
    ? (() => {
        try {
          const url = new URL(ssoBase, location.origin);
          if (url.protocol !== "http:" && url.protocol !== "https:") return "";
          if (!url.searchParams.has("redirect")) url.searchParams.set("redirect", location.pathname + location.search);
          return url.toString();
        } catch {
          return "";
        }
      })()
    : "";
  return (
    <main className="signin">
      <section className="vista">
        <Brand />
        <div className="intro">
          <div className="overline">
            <span /> 企业业务工作台
          </div>
          <h1>
            连接业务系统
            <br />
            <em>让每一步有据可查</em>
          </h1>
          <p>从跨系统查询、变更审批到证据核验，在同一处完成。</p>
        </div>
        <Bridge />
      </section>
      <section className="entry">
        <article className="login">
          <div className="row">
            <h2>登录工作台</h2>
            {demo && <span className="badge green">本地演示</span>}
          </div>
          <p>
            {demo
              ? "使用演示账号登录，体验完整业务流程"
              : "请从企业单点登录入口访问工作台"}
          </p>
          {demo ? (
            <form
              onSubmit={(e) => {
                e.preventDefault();
                onLogin(user, password);
              }}
            >
              <fieldset disabled={busy}>
                <label>
                  账号
                  <span className="inside">
                    <UserRound />
                    <input
                      value={user}
                      onChange={(e) => setUser(e.target.value)}
                      name="username"
                      placeholder="请输入账号"
                      autoComplete="username"
                      maxLength={32}
                      required
                    />
                  </span>
                </label>
                <div>
                  <label htmlFor="password">密码</label>
                  <span className="inside">
                    <KeyRound />
                    <input
                      id="password"
                      value={password}
                      onChange={(e) => setPassword(e.target.value)}
                      type={shown ? "text" : "password"}
                      name="password"
                      autoComplete="current-password"
                      maxLength={128}
                      required
                      placeholder="请输入密码"
                    />
                    <button
                      className="icon ghost"
                      type="button"
                      aria-label={shown ? "隐藏密码" : "显示密码"}
                      onClick={() => show(!shown)}
                    >
                      {shown ? <EyeOff /> : <Eye />}
                    </button>
                  </span>
                </div>
                {error && <ErrorText>{error}</ErrorText>}
                <button ref={submitRef} type="submit" className="primary enter">
                  {busy ? (
                    <>
                      <LoaderCircle className="spin" />
                      登录中…
                    </>
                  ) : (
                    <>
                      登录工作台
                      <ArrowRight />
                    </>
                  )}
                </button>
                <div className="divider">选择角色快速填入</div>
                <div className="roles">
                  {roles.map(({ id, role, icon: Icon }) => (
                    <button
                      type="button"
                      key={id}
                      aria-label={`填入${role}演示账号 ${id}`}
                      onClick={() => {
                        setUser(id);
                        setPassword("Demo@12345");
                        requestAnimationFrame(() => submitRef.current?.focus());
                      }}
                      aria-pressed={user === id}
                    >
                      <Icon />
                      <b>{role}</b>
                      <small>{id}</small>
                    </button>
                  ))}
                </div>
                <small className="passwordHint">
                  演示密码 <code>Demo@12345</code>
                </small>
              </fieldset>
            </form>
          ) : (
            <>
              {error && <ErrorText>{error}</ErrorText>}
              {ssoHref && (
                <a className="primary enter sso-entry" href={ssoHref} rel="noreferrer">
                  前往统一身份认证登录 <ArrowRight />
                </a>
              )}
              <button className={ssoHref ? "" : "primary"} onClick={() => location.reload()}>
                <RefreshCw />
                重新连接
              </button>
              {import.meta.env.DEV && (
                <form
                  onSubmit={(e) => {
                    e.preventDefault();
                    onToken(key);
                  }}
                >
                  <label>
                    本地测试令牌
                    <input
                      type="password"
                      value={key}
                      onChange={(e) => setKey(e.target.value)}
                    />
                  </label>
                  <button disabled={busy}>连接测试服务</button>
                </form>
              )}
            </>
          )}
        </article>
        <small className="secure">
          <ShieldCheck />
          {demo ? "仅使用本地 ERP 样例数据" : "使用企业统一身份认证"}
        </small>
      </section>
    </main>
  );
}
const modalSnapshot = (root: ParentNode) =>
  Array.from(root.querySelectorAll<HTMLInputElement | HTMLSelectElement | HTMLTextAreaElement>("form input, form select, form textarea"))
    .filter((element) => !(element instanceof HTMLInputElement && element.type === "hidden"))
    .map((element) => {
      const key = element.name || element.id || element.tagName;
      if (element instanceof HTMLInputElement) {
        return `${key}:${element.type === "checkbox" || element.type === "radio" ? String(element.checked) : element.value}`;
      }
      return `${key}:${element.value}`;
    })
    .join("|");

const editedFields = new Set<HTMLElement>();
let unsavedTrackingInstalled = false;

export function trackUnsavedEdits() {
  if (unsavedTrackingInstalled || typeof document === "undefined") return () => {};
  unsavedTrackingInstalled = true;
  const mark = (event: Event) => {
    const target = event.target;
    if (!(target instanceof HTMLElement)) return;
    if (target.closest("dialog")) return;
    if (target.matches("input,select,textarea") && !(target instanceof HTMLInputElement && target.type === "hidden")) {
      editedFields.add(target);
    }
  };
  const clear = (event: Event) => {
    const form = event.target;
    if (!(form instanceof HTMLFormElement)) return;
    for (const field of Array.from(editedFields)) {
      if (form.contains(field)) editedFields.delete(field);
    }
  };
  document.addEventListener("input", mark, true);
  document.addEventListener("change", mark, true);
  document.addEventListener("submit", clear, true);
  return () => {
    document.removeEventListener("input", mark, true);
    document.removeEventListener("change", mark, true);
    document.removeEventListener("submit", clear, true);
    editedFields.clear();
    unsavedTrackingInstalled = false;
  };
}

export function openFormHasUnsavedChanges() {
  for (const dialog of Array.from(document.querySelectorAll<HTMLDialogElement>("dialog[open]"))) {
    if (!dialog.querySelector("form")) continue;
    if (modalSnapshot(dialog) !== (dialog.dataset.initialSnapshot ?? "")) return true;
  }
  for (const field of Array.from(editedFields)) {
    if (!field.isConnected || field.closest("dialog")) {
      editedFields.delete(field);
      continue;
    }
    return true;
  }
  return false;
}

export function Modal({
  title,
  close,
  children,
  side = false,
  closeLabel = "关闭弹窗",
}: {
  title: string;
  close: () => void;
  children: ReactNode;
  side?: boolean;
  closeLabel?: string;
}) {
  const ref = useRef<HTMLDialogElement>(null);
  const [pendingClose, setPendingClose] = useState(false);
  const continueRef = useRef<HTMLButtonElement>(null);
  const pendingFocus = useRef<HTMLElement | null>(null);
  const dirty = () => {
    const dialog = ref.current;
    return !!dialog && !!dialog.querySelector("form") && modalSnapshot(dialog) !== (dialog.dataset.initialSnapshot ?? "");
  };
  const rememberFocus = () => {
    const dialog = ref.current;
    pendingFocus.current = document.activeElement instanceof HTMLElement && document.activeElement !== dialog ? document.activeElement : dialog;
  };
  const requestClose = () => {
    if (dirty()) {
      rememberFocus();
      setPendingClose(true);
      return;
    }
    close();
  };
  useEffect(() => {
    const d = ref.current!;
    const previous = document.activeElement instanceof HTMLElement ? document.activeElement : null;
    d.showModal();
    d.dataset.initialSnapshot = modalSnapshot(d);
    const target = d.querySelector<HTMLElement>(
      "input:not([type=hidden]):not([hidden]):not([disabled]),select:not([hidden]):not([disabled]),textarea:not([hidden]):not([disabled])",
    );
    target?.focus({ preventScroll: true });
    return () => {
      d.close();
      if (previous?.isConnected) previous.focus({ preventScroll: true });
    };
  }, []);
  useEffect(() => {
    if (pendingClose) {
      continueRef.current?.focus({ preventScroll: true });
      return;
    }
    const previous = pendingFocus.current;
    pendingFocus.current = null;
    if (!previous) return;
    const dialog = ref.current;
    if (dialog && previous.isConnected && previous !== dialog && dialog.contains(previous)) {
      previous.focus({ preventScroll: true });
      return;
    }
    dialog?.querySelector<HTMLElement>(
      "form input:not([type=hidden]):not([hidden]):not([disabled]), form select:not([disabled]), form textarea:not([disabled]), input:not([type=hidden]):not([hidden]):not([disabled])",
    )?.focus({ preventScroll: true });
  }, [pendingClose]);
  return (
    <dialog
      ref={ref}
      aria-label={title}
      className={side ? "drawer" : ""}
      onCancel={(e) => {
        e.preventDefault();
        if (pendingClose) {
          setPendingClose(false);
          return;
        }
        requestClose();
      }}
      onClick={(e) => {
        if (e.target === ref.current) {
          if (pendingClose) return;
          requestClose();
        }
      }}
      onClickCapture={(event) => {
        const button = (event.target as HTMLElement).closest("button");
        if (button?.textContent?.trim() !== "取消" && !button?.hasAttribute("data-modal-cancel")) return;
        if (pendingClose || dirty()) {
          event.preventDefault();
          event.stopPropagation();
          if (!pendingClose) {
            rememberFocus();
            setPendingClose(true);
          }
        }
      }}
    >
      <div className="modalContent">
        <div className="row">
          <h2>{title}</h2>
          <button className="icon ghost" aria-label={closeLabel} onClick={requestClose}>
            <X />
          </button>
        </div>
        {children}
        {pendingClose && (
          <div className="unsaved-confirm-backdrop">
            <div className="modalConfirm" role="alertdialog" aria-modal="true" aria-labelledby="modal-confirm-title">
              <h3 id="modal-confirm-title">放弃未保存的修改？</h3>
              <p>当前表单有未保存内容，关闭后将无法恢复。</p>
              <div className="actions end">
                <button ref={continueRef} type="button" onClick={() => setPendingClose(false)}>
                  继续编辑
                </button>
                <button
                  type="button"
                  className="danger"
                  onClick={() => {
                    setPendingClose(false);
                    close();
                  }}
                >
                  放弃修改
                </button>
              </div>
            </div>
          </div>
        )}
      </div>
    </dialog>
  );
}
export type Confirmation = {
  title: string;
  message: string;
  danger?: boolean;
  confirmLabel?: string;
  resolve: (decision: boolean) => void;
};
export function Confirm({
  data,
  finish,
}: {
  data: Confirmation;
  finish: (b: boolean) => void;
}) {
  const title = data.title.replace(/^(确认|确定)/, "").trim() || data.title;
  const primaryLabel = data.confirmLabel || (title.startsWith("删除") ? "删除" : title);
  return (
    <Modal title={title} close={() => finish(false)}>
      <p className="confirmText">
        <TriangleAlert />
        {data.message}
      </p>
      <div className="actions end">
        <button type="button" onClick={() => finish(false)}>取消</button>
        <button
          type="button"
          className={data.danger ? "danger" : "primary"}
          onClick={() => finish(true)}
        >
          {primaryLabel}
        </button>
      </div>
    </Modal>
  );
}

export function LoadingPanel({ text = "正在加载…" }: { text?: string }) {
  return <div className="loading-panel" role="status">
    <div className="loading-panel-lines" aria-hidden="true"><span /><span /><span /></div>
    <small>{text}</small>
  </div>;
}

export function Empty({
  title,
  children,
  actions,
}: {
  title: string;
  children?: ReactNode;
  actions?: ReactNode;
}) {
  return (
    <div className="empty">
      <Inbox />
      <b>{title}</b>
      {children && <small>{children}</small>}
      {actions && <div className="empty-actions">{actions}</div>}
    </div>
  );
}
export function PanelError({
  title = "加载失败",
  message,
  detail,
  onRetry,
}: {
  title?: string;
  message: string;
  detail?: string;
  onRetry?: () => void;
}) {
  const [copied, setCopied] = useState(false);
  const copy = async () => {
    try {
      await navigator.clipboard.writeText([message, detail].filter(Boolean).join("\n"));
      setCopied(true);
      setTimeout(() => setCopied(false), 1800);
    } catch {
      // 剪贴板不可用时保留页面上的诊断文本供手动复制
    }
  };
  return (
    <div className="panel-error" role="alert">
      <AlertCircle />
      <div className="panel-error-copy">
        <strong>{title}</strong>
        <p>{message}</p>
        {detail && <small>{detail}</small>}
      </div>
      <div className="actions">
        {onRetry && <button type="button" className="primary" onClick={onRetry}>立即重试</button>}
        {detail && <button type="button" onClick={() => void copy()}>{copied ? "已复制" : "复制诊断信息"}</button>}
      </div>
    </div>
  );
}
export function PanelWarning({
  message,
  detail,
  onRetry,
}: {
  message: string;
  detail?: string;
  onRetry?: () => void;
}) {
  return (
    <div className="panel-warning" role="status">
      <TriangleAlert />
      <div>
        <strong>{message}</strong>
        {detail && <small>{detail}</small>}
      </div>
      {onRetry && <button type="button" onClick={onRetry}>重新加载</button>}
    </div>
  );
}
const icons: Record<string, typeof Shield> = {
  "AI 助手": MessageSquareText,
  "报表中心": ChartNoAxesCombined,
  接入向导: ListChecks,
  业务办理: LayoutDashboard,
  审批与异常: ClipboardCheck,
  运行监控: ChartNoAxesCombined,
  审计中心: History,
  授权诊断: Shield,
  能力契约: Boxes,
  模型服务: BrainCircuit,
  服务与接口: Network,
  知识库: BookOpen,
  "任务编排": Bot,
  "动态工具": Code2,
  组织与授权: Building2,
  基础组件: Database,
};

const summaries: Record<string, string> = {
  "AI 助手": "通过自然语言查询知识并执行权限内任务。",
  "报表中心": "用自然语言生成、保存、复用和导出权限内报表。",
  接入向导: "按依赖顺序完成身份、组织、系统连接与执行验证。",
  业务办理: "选择业务能力，核对条件后发起查询或变更。",
  审批与异常: "核对变更差异、处理审批和需要人工确认的任务。",
  运行监控: "查看任务状态、事件投递和写入开关。",
  审计中心: "按动作、账号和资源检索审计事件并核对操作轨迹。",
  授权诊断: "核验人员、客户端和代理共同拥有的权限。",
  能力契约: "查看业务定义，管理草稿、审核和发布。",
  模型服务: "配置员工 AI 助手统一使用的远程或本地默认模型。",
  服务与接口: "按服务和模块登记接口契约，执行权限内调用与任务编排。",
  知识库: "导入文档、切分向量化并检索权限内知识。",
  "任务编排": "注册 Agent，自动规划任务并共享执行状态。",
  "动态工具": "生成受限工具 DSL，验证只读沙箱并审核归档。",
  组织与授权: "配置可继承角色、显式拒绝和部门人员授权。",
  基础组件: "配置向量模型、数据库、缓存、对象存储和消息组件。",
};
type FrameProps = {
  name: string;
  displayName?: string;
  department: string;
  departments?: DepartmentIdentity[];
  onDepartmentChange?: (department: string) => void;
  writes: boolean;
  demo: boolean;
  tab: string;
  tabs: string[];
  pending: number;
  busy: boolean;
  go: (tab: string) => void;
  logout: () => void;
  children: ReactNode;
};
function IdentityMenu({
  name,
  displayName,
  department,
  departments,
  onDepartmentChange,
  demo,
  logout,
  writes,
}: Pick<
  FrameProps,
  "name" | "displayName" | "department" | "departments" | "onDepartmentChange" | "demo" | "logout" | "writes"
>) {
  const labelName = displayName?.trim() || actorLabel(name);
  const [open, setOpen] = useState(false);
  const root = useRef<HTMLDivElement>(null);
  const triggerRef = useRef<HTMLButtonElement>(null);
  const fallbackRole = demo
    ? roles.find((item) => item.id === name)?.role || "企业账号"
    : "企业账号";
  const identities = departments?.length
    ? departments
    : [{ id: department, name: departmentLabel(department), role: fallbackRole }];
  const current = identities.find((item) => item.id === department);
  const currentRole = current?.role || fallbackRole;
  useEffect(() => {
    if (!open) return;
    const pointer = (event: PointerEvent) => {
      if (!root.current?.contains(event.target as Node)) setOpen(false);
    };
    const keyboard = (event: KeyboardEvent) => {
      if (event.key === "Escape") {
        event.preventDefault();
        setOpen(false);
        triggerRef.current?.focus({ preventScroll: true });
      }
    };
    document.addEventListener("pointerdown", pointer);
    document.addEventListener("keydown", keyboard);
    return () => {
      document.removeEventListener("pointerdown", pointer);
      document.removeEventListener("keydown", keyboard);
    };
  }, [open]);
  return (
    <div
      className="identity-menu"
      ref={root}
      onBlur={(event) => {
        const next = event.relatedTarget;
        if (next instanceof Node && !event.currentTarget.contains(next)) setOpen(false);
      }}
    >
      <button
        ref={triggerRef}
        type="button"
        className="identity-trigger"
        aria-label={`当前身份：${labelName}，${currentRole}，${departmentLabel(department)}`}
        aria-expanded={open}
        aria-controls="identity-popover"
        onClick={() => setOpen((value) => !value)}
      >
        <span className="identity-avatar">{labelName[0]}</span>
        <span className="identity-trigger-copy">
          <strong>{labelName}</strong>
          <small>{departmentLabel(department)} · {currentRole}</small>
        </span>
        <ChevronDown className={open ? "open" : ""} />
      </button>
      {open && (
        <div
          id="identity-popover"
          className="identity-popover"
          role="group"
          aria-label="账号与身份"
          onKeyDown={(event) => {
            if (!["ArrowDown", "ArrowUp", "Home", "End"].includes(event.key)) return;
            const items = Array.from(event.currentTarget.querySelectorAll<HTMLElement>("button:not([disabled])"));
            const index = items.indexOf(document.activeElement as HTMLElement);
            if (index < 0) return;
            event.preventDefault();
            const next = event.key === "Home" ? 0 : event.key === "End" ? items.length - 1 : (index + (event.key === "ArrowDown" ? 1 : -1) + items.length) % items.length;
            items[next]?.focus();
          }}
        >
          <div className="identity-profile">
            <span className="identity-avatar">{labelName[0]}</span>
            <div>
              <strong>{labelName}</strong>
              <small>@{name} · 已验证账号</small>
            </div>
          </div>
          <div className="identity-section-label">
            <span>切换我的身份</span>
            <small>{identities.length} 个可用</small>
          </div>
          <div className="identity-options">
            {identities.map((identity) => {
              const active = identity.id === department;
              return (
                <button
                  type="button"
                  aria-pressed={active}
                  className={active ? "active" : ""}
                  key={identity.id}
                  onClick={() => {
                    setOpen(false);
                    if (!active) onDepartmentChange?.(identity.id);
                  }}
                >
                  <span className="identity-option-icon"><Building2 /></span>
                  <span>
                    <strong>{departmentLabel(identity.id)}</strong>
                    <small>{identity.role || fallbackRole}</small>
                  </span>
                  {active ? <CheckCircle2 className="identity-check" /> : <ChevronRight />}
                </button>
              );
            })}
          </div>
          <div className={"identity-write-state" + (writes ? " writes" : "")}>
            <ShieldCheck />
            <span>{writes ? "写入已开放" : "只读模式"}</span>
            <small>{writes ? "写操作仍需预检、审批与版本校验" : "当前身份不会修改业务系统"}</small>
          </div>
          <p className="identity-security-note">
            <ShieldCheck /> 权限、菜单与会话将随身份安全切换
          </p>
          {demo && (
            <>
              <div className="identity-divider" />
              <button type="button" className="identity-logout" onClick={logout}>
                <LogOut /> 退出登录
              </button>
            </>
          )}
        </div>
      )}
    </div>
  );
}
export function Frame({
  name,
  displayName,
  department,
  departments = [],
  onDepartmentChange,
  writes,
  demo,
  tab,
  tabs,
  pending,
  busy,
  go,
  logout,
  children,
}: FrameProps) {
  const [menu, setMenu] = useState(false);
  const nav = (
    <>
      <div className="tenant">
        <Building2 />
        <div>
          <small>当前部门</small>
          <b title={department}>{departmentLabel(department)}</b>
        </div>
      </div>
      <nav aria-label="主导航">
        {navGroups.map(group => (
          <div key={group.title}>
            <div className="navLabel">{group.title}</div>
            {group.items
              .filter(t => tabs.includes(t))
              .map((t) => {
                const Icon = icons[t];
                return (
                  <button
                    aria-current={tab === t ? "page" : undefined}
                    key={t}
                    onClick={() => {
                      setMenu(false);
                      if (t !== tab) {
                        go(t);
                        window.scrollTo({ top: 0 });
                      }
                    }}
                  >
                    <Icon />
                    {t}
                    {t === "审批与异常" && pending > 0 && (
                      <span>{pending}</span>
                    )}
                  </button>
                );
              })}
          </div>
        ))}
      </nav>
    </>
  );
  return (
    <div className="layout">
      <a className="skip-link" href="#work">
        跳转到主内容
      </a>
      <aside>
        <Brand />
        {nav}
      </aside>
      {menu && (
        <Modal title="工作台导航" side close={() => setMenu(false)} closeLabel="关闭导航">
          {nav}
        </Modal>
      )}
      <div className="workspace">
        <header className="bar">
          <div className="crumb">
            <button
              className="icon ghost menu"
              aria-label="展开导航"
              onClick={() => setMenu(true)}
            >
              <PanelLeft />
            </button>
            {tab === "AI 助手" ? (
              <b>企业工作台</b>
            ) : (
              <button type="button" className="crumb-home" onClick={() => go("AI 助手")}>
                企业工作台
              </button>
            )}
          </div>
          <div className="actions">
            {demo && <small className="demoFlag">演示环境</small>}
            <span className={"badge " + (writes ? "amber" : "blue")}>
              {writes ? "写入已开放" : "只读模式"}
            </span>
            <button
              className="ghost refresh-data"
              title="刷新数据"
              aria-label="刷新数据"
              onClick={() => go(tab)}
            >
              <RefreshCw className={busy ? "spin" : ""} />
              <span className="refresh-text">刷新数据</span>
            </button>
            <IdentityMenu
        displayName={displayName}
              name={name}
              department={department}
              departments={departments}
              onDepartmentChange={onDepartmentChange}
              demo={demo}
              logout={logout}
              writes={writes}
            />
          </div>
          {busy && (
            <div role="progressbar" aria-label="加载中" className="progress" />
          )}
        </header>
        <main id="work" tabIndex={-1}>
          <div className="pageTitle">
            <h1>{tab}</h1>
            <p>{summaries[tab]}</p>
          </div>
          {children}
        </main>
      </div>
    </div>
  );
}
export function Toast({
  text,
  error,
  detail,
  close,
}: {
  text: string;
  error: boolean;
  detail?: string;
  close: () => void;
}) {
  const [showDetail, setShowDetail] = useState(false);
  const copy = async () => {
    try {
      await navigator.clipboard.writeText([text, detail].filter(Boolean).join("\n"));
    } catch {
      // 剪贴板不可用时用户可展开详情手动复制
    }
  };
  return (
    <div
      role={error ? "alert" : "status"}
      className={"toast " + (error ? "bad" : "")}
    >
      {error ? <AlertCircle /> : <CheckCircle2 />}
      <div className="toast-copy">
        <span>{text}</span>
        {error && detail && showDetail && <small>{detail}</small>}
      </div>
      {error && detail && (
        <button type="button" className="ghost" onClick={() => setShowDetail(v => !v)}>
          {showDetail ? "收起" : "详情"}
        </button>
      )}
      {error && detail && (
        <button type="button" className="ghost" onClick={() => void copy()}>
          复制诊断
        </button>
      )}
      <button type="button" className="icon ghost" aria-label="关闭提示" onClick={close}>
        <X />
      </button>
    </div>
  );
}
export function Raw({
  value,
  label = "原始数据",
}: {
  value: string;
  label?: string;
}) {
  return (
    <details className="raw">
      <summary>
        {label}
        <ChevronDown />
      </summary>
      <pre>{value}</pre>
    </details>
  );
}
