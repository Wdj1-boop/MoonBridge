import { useRef, useEffect, useState, type ReactNode } from "react";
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
  ChevronDown,
} from "lucide-react";
import { Brand, Bridge } from "./Brand";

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
                <button className="primary enter">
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
                      onClick={() => {
                        setUser(id);
                        setPassword("Demo@12345");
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
              <button className="primary" onClick={() => location.reload()}>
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
export function Modal({
  title,
  close,
  children,
  side = false,
}: {
  title: string;
  close: () => void;
  children: ReactNode;
  side?: boolean;
}) {
  const ref = useRef<HTMLDialogElement>(null);
  useEffect(() => {
    const d = ref.current!;
    d.showModal();
    return () => d.close();
  }, []);
  return (
    <dialog
      ref={ref}
      aria-label={title}
      className={side ? "drawer" : ""}
      onCancel={(e) => {
        e.preventDefault();
        close();
      }}
      onClick={(e) => {
        if (e.target === ref.current) close();
      }}
    >
      <div className="modalContent">
        <div className="row">
          <h2>{title}</h2>
          <button className="icon ghost" aria-label="关闭弹窗" onClick={close}>
            <X />
          </button>
        </div>
        {children}
      </div>
    </dialog>
  );
}
export type Confirmation = {
  title: string;
  message: string;
  danger?: boolean;
  resolve: (decision: boolean) => void;
};
export function Confirm({
  data,
  finish,
}: {
  data: Confirmation;
  finish: (b: boolean) => void;
}) {
  return (
    <Modal title={data.title} close={() => finish(false)}>
      <p className="confirmText">
        <TriangleAlert />
        {data.message}
      </p>
      <div className="actions end">
        <button onClick={() => finish(false)}>返回</button>
        <button
          className={data.danger ? "danger" : "primary"}
          onClick={() => finish(true)}
        >
          确认{data.title}
        </button>
      </div>
    </Modal>
  );
}

export function Empty({
  title,
  children,
}: {
  title: string;
  children?: ReactNode;
}) {
  return (
    <div className="empty">
      <Inbox />
      <b>{title}</b>
      {children && <small>{children}</small>}
    </div>
  );
}
const icons: Record<string, typeof Shield> = {
  我的业务: LayoutDashboard,
  审批与处理: ClipboardCheck,
  运行监控: ChartNoAxesCombined,
  访问治理: Shield,
  能力管理: Boxes,
};
const summaries: Record<string, string> = {
  我的业务: "选择业务能力，核对条件后发起查询或变更。",
  审批与处理: "核对变更差异、处理审批和需要人工确认的任务。",
  运行监控: "查看任务状态、事件投递和写入开关。",
  访问治理: "核验人员、客户端和代理共同拥有的权限。",
  能力管理: "查看业务定义，管理草稿、审核和发布。",
};
type FrameProps = {
  name: string;
  department: string;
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
export function Frame({
  name,
  department,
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
          <b>{department}</b>
        </div>
      </div>
      <nav aria-label="主导航">
        {["业务工作区", "配置与治理"].map((title, i) => (
          <div key={title}>
            <div className="navLabel">{title}</div>
            {tabs
              .filter((_, k) => (i ? k >= 2 : k < 2))
              .map((t) => {
                const Icon = icons[t];
                return (
                  <button
                    aria-current={tab === t ? "page" : undefined}
                    key={t}
                    disabled={busy}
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
                    {t === "审批与处理" && pending > 0 && (
                      <span>{pending}</span>
                    )}
                  </button>
                );
              })}
          </div>
        ))}
      </nav>
      <div className="account">
        <b>{name[0]?.toUpperCase()}</b>
        <div>
          <strong>{name}</strong>
          <small>
            {demo ? roles.find((r) => r.id === name)?.role : "企业账号"}
          </small>
        </div>
        {demo && (
          <button
            className="icon ghost"
            onClick={logout}
            aria-label="退出登录"
            title="退出登录"
          >
            <LogOut />
          </button>
        )}
      </div>
    </>
  );
  return (
    <div className="layout">
      <aside>
        <Brand />
        {nav}
      </aside>
      {menu && (
        <Modal title="工作台导航" side close={() => setMenu(false)}>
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
            <span>企业工作台</span>
            <ChevronRight />
            <b>{tab}</b>
          </div>
          <div className="actions">
            {demo && <small className="demoFlag">Native · 本地演示</small>}
            <span className={"badge " + (writes ? "amber" : "blue")}>
              {writes ? "写入已开放" : "只读模式"}
            </span>
            <button
              className="icon ghost"
              title="刷新"
              aria-label="刷新"
              onClick={() => go(tab)}
              disabled={busy}
            >
              <RefreshCw className={busy ? "spin" : ""} />
            </button>
          </div>
          {busy && (
            <div role="progressbar" aria-label="加载中" className="progress" />
          )}
        </header>
        <main id="work">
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
  close,
}: {
  text: string;
  error: boolean;
  close: () => void;
}) {
  return (
    <div
      role={error ? "alert" : "status"}
      className={"toast " + (error ? "bad" : "")}
    >
      {error ? <AlertCircle /> : <CheckCircle2 />}
      <span>{text}</span>
      <button className="icon ghost" aria-label="关闭提示" onClick={close}>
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
