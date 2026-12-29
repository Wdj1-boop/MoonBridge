import { useEffect, useRef, useState } from "react";
import {
  Building2,
  ChevronLeft,
  ChevronRight,
  Eye,
  EyeOff,
  KeyRound,
  Pencil,
  Plus,
  Save,
  RefreshCw,
  Search,
  ShieldCheck,
  UserCheck,
  UserPlus,
  UserX,
  Users,
} from "lucide-react";
import { Empty, LoadingPanel, Modal } from "./elements";
import { departmentLabel, errorMessage, fmt, type Actor } from "./model";
import "./enterprise.css";

type Api = <T = any>(path: string, body?: unknown) => Promise<T>;

type PersonnelRow = {
  subject: string;
  displayName: string;
  department: string;
  status: string;
  roleId: string;
  roleName: string;
  assignmentCount: number;
  lastLogin: string;
  created: string;
  updated: string;
  privileged: boolean;
  canEdit: boolean;
  canDisable: boolean;
};

type RoleOption = { id: string; name: string; level: number };

type PersonnelListResponse = {
  items: PersonnelRow[];
  total: number;
  page: number;
  pageSize: number;
  pageCount: number;
  summary: { total: number; active: number; disabled: number; departments: number };
  departments: string[];
  assignableRoles: RoleOption[];
  scope: string;
  selfSubject: string;
};

type PersonnelEditor = {
  subject: string;
  displayName: string;
  department: string;
  deptCustom: boolean;
  roleId: string;
  password: string;
  confirmPassword: string;
  status: string;
  showPassword: boolean;
};

type PasswordEditor = {
  row: PersonnelRow;
  password: string;
  confirmPassword: string;
  showPassword: boolean;
};

const isStrongPassword = (value: string) =>
  value.length >= 8 && value.length <= 128 && /[A-Za-z]/.test(value) && /[0-9]/.test(value);

const PERSONNEL_PAGE_SIZES = [10, 20, 50];
const DEPT_CUSTOM_VALUE = "__custom_dept__";

export function PersonnelPanel({
  api,
  me,
  createSignal = 0,
  onChanged,
  onTotalChange,
  confirmAction,
  demo,
}: {
  api: Api;
  me: Actor;
  createSignal?: number;
  onChanged?: () => void;
  onTotalChange?: (total: number) => void;
  confirmAction: (title: string, message: string, action: () => Promise<void>) => void;
  demo: boolean;
}) {
  const [data, setData] = useState<PersonnelListResponse>();
  const [qInput, setQInput] = useState("");
  const [q, setQ] = useState("");
  const [department, setDepartment] = useState("");
  const [status, setStatus] = useState("");
  const [roleId, setRoleId] = useState("");
  const [page, setPage] = useState(1);
  const [pageSize, setPageSize] = useState(10);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");
  const [busy, setBusy] = useState(false);
  const [editor, setEditor] = useState<PersonnelEditor>();
  const [editing, setEditing] = useState(false);
  const [editRoleLabel, setEditRoleLabel] = useState("");
  const [formError, setFormError] = useState("");
  const [passwordEditor, setPasswordEditor] = useState<PasswordEditor>();
  const [passwordError, setPasswordError] = useState("");
  const reqSeq = useRef(0);
  const onTotalRef = useRef(onTotalChange);
  onTotalRef.current = onTotalChange;

  const load = async (): Promise<PersonnelListResponse | undefined> => {
    const seq = ++reqSeq.current;
    setLoading(true);
    setError("");
    try {
      const params = new URLSearchParams();
      if (q) params.set("q", q);
      if (department) params.set("department", department);
      if (status) params.set("status", status);
      if (roleId) params.set("roleId", roleId);
      params.set("page", String(page));
      params.set("pageSize", String(pageSize));
      const result = await api<PersonnelListResponse>(`org/personnel?${params.toString()}`);
      if (seq !== reqSeq.current) return;
      setData(result);
      if (result.page !== page) setPage(result.page);
      onTotalRef.current?.(Number(result.summary?.total ?? result.total));
      return result;
    } catch (reason) {
      if (seq !== reqSeq.current) return;
      setError(errorMessage(reason));
      return undefined;
    } finally {
      if (seq === reqSeq.current) setLoading(false);
    }
  };

  useEffect(() => { void load(); }, [q, department, status, roleId, page, pageSize]);

  const roleChoices = ((): RoleOption[] => {
    const base = [...(data?.assignableRoles || [])];
    if (editor && editing && editor.roleId && !base.some(r => r.id === editor.roleId)) {
      base.unshift({ id: editor.roleId, name: editRoleLabel || "当前角色", level: 0 });
    }
    return base;
  })();

  const openCreate = async () => {
    if (busy) return;
    const opts = data || await load().catch(() => undefined);
    if (!opts) {
      setError("人员选项尚未加载完成，请稍后重试");
      return;
    }
    const depts = opts.departments?.length ? opts.departments : [me.department];
    const defaultDept = depts.includes(me.department) ? me.department : (depts[0] || me.department);
    const roles = opts.assignableRoles || [];
    const defaultRole = roles.find(r => r.id === "role-employee")?.id || roles[0]?.id || "";
    setFormError("");
    setEditing(false);
    setEditRoleLabel("");
    setEditor({
      subject: "",
      displayName: "",
      department: defaultDept,
      deptCustom: false,
      roleId: defaultRole,
      password: "",
      confirmPassword: "",
      status: "active",
      showPassword: false,
    });
  };

  useEffect(() => {
    if (createSignal > 0) void openCreate();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [createSignal]);

  const openEdit = (row: PersonnelRow) => {
    setFormError("");
    setEditing(true);
    setEditRoleLabel(row.roleName);
    setEditor({
      subject: row.subject,
      displayName: row.displayName,
      department: row.department,
      deptCustom: !(data?.departments || []).includes(row.department),
      roleId: row.roleId,
      password: "",
      confirmPassword: "",
      status: row.status,
      showPassword: false,
    });
  };

  const submitEditor = async () => {
    if (!editor || busy) return;
    setFormError("");
    const subject = editor.subject.trim();
    const displayName = editor.displayName.trim();
    const dept = editor.department.trim();
    if (!editing && !/^[A-Za-z0-9][^\s\u0000-\u001f\u007f]{1,127}$/.test(subject)) {
      setFormError("登录账号需为 2～128 位，以字母或数字开头，且不能包含空格或控制字符");
      return;
    }
    if (!displayName) { setFormError("请填写人员姓名"); return; }
    if (!dept) { setFormError("请选择或输入所属部门"); return; }
    if (!editor.roleId) { setFormError("请为该人员选择角色"); return; }
    if (demo && !editing && !isStrongPassword(editor.password)) {
      setFormError("登录密码需为 8～128 位，且同时包含字母和数字");
      return;
    }
    if (demo && editing && editor.password && !isStrongPassword(editor.password)) {
      setFormError("新密码需为 8～128 位，且同时包含字母和数字（留空则不修改密码）");
      return;
    }
    if (demo && editor.password !== editor.confirmPassword) {
      setFormError("两次输入的密码不一致，请重新确认");
      return;
    }
    setBusy(true);
    try {
      await api("org/personnel/save", {
        subject,
        displayName,
        department: dept,
        roleId: editor.roleId,
        password: demo ? editor.password : "",
        status: editor.status,
      });
      setEditor(undefined);
      setNotice(editing ? `已保存 ${displayName} 的人员信息` : (demo ? `已新增人员 ${displayName}，现在即可使用账号与密码登录` : `已新增人员 ${displayName}，请确保其企业 SSO 主体标识与登录账号一致`));
      await load();
      onChanged?.();
    } catch (reason) {
      setFormError(errorMessage(reason));
    } finally {
      setBusy(false);
    }
  };

  const submitPasswordReset = async () => {
    if (!passwordEditor || busy) return;
    setPasswordError("");
    const { row, password, confirmPassword } = passwordEditor;
    if (!isStrongPassword(password)) {
      setPasswordError("新密码需为 8～128 位，且同时包含字母和数字");
      return;
    }
    if (password !== confirmPassword) {
      setPasswordError("两次输入的新密码不一致");
      return;
    }
    setBusy(true);
    try {
      await api("org/personnel/save", {
        subject: row.subject,
        displayName: row.displayName,
        department: row.department,
        roleId: row.roleId,
        password,
        status: row.status,
      });
      setPasswordEditor(undefined);
      setNotice(`已重置 ${row.displayName} 的登录密码，原登录会话已同步失效`);
      await load();
      onChanged?.();
    } catch (reason) {
      setPasswordError(errorMessage(reason));
    } finally {
      setBusy(false);
    }
  };

  const changeStatus = (row: PersonnelRow) => {
    const nextStatus = row.status === "active" ? "disabled" : "active";
    confirmAction(
      nextStatus === "disabled" ? "停用人员账号" : "启用人员账号",
      nextStatus === "disabled"
        ? `停用后，${row.displayName} 将立即无法登录，已有会话立即失效；历史业务与审计记录保留。`
        : `启用后，${row.displayName} 可重新登录并恢复原有授权范围内的权限。`,
      async () => {
        await api("org/personnel/save", {
          subject: row.subject,
          displayName: row.displayName,
          department: row.department,
          roleId: row.roleId,
          password: "",
          status: nextStatus,
        });
        await load();
        onChanged?.();
      },
    );
  };

  const resetFilters = () => {
    setQInput("");
    setQ("");
    setDepartment("");
    setStatus("");
    setRoleId("");
    setPage(1);
  };

  const summary = data?.summary || { total: 0, active: 0, disabled: 0, departments: 0 };
  const items = data?.items || [];
  const departments = data?.departments || [];
  const isFullScope = data ? data.scope === "all" : me.rights.includes("catalog");
  const filterRoles = data?.assignableRoles || [];
  const totalPages = data?.pageCount || 1;

  useEffect(() => {
    if (!notice) return;
    const timer = window.setTimeout(() => setNotice(""), 5000);
    return () => window.clearTimeout(timer);
  }, [notice]);

  const currentPage = data?.page ?? page;

  return <div className="personnel-panel">
    <div className="model-security-note"><ShieldCheck /><span>
      {data?.scope === "all"
        ? "系统管理员可跨部门新增与管理人员、调整角色与重置密码；内置主管理员与本人账号有防停用保护。"
        : "部门负责人仅能管理本部门成员，且只能授予自身权限范围内的角色；管理员与高权限账号由系统保护，不显示修改入口。"}
    </span></div>
    <div className="feedback-region" aria-live="polite">
      {notice && <p role="status" className="enterprise-notice">{notice}</p>}
      {error && <p role="alert" className="enterprise-error"><span>{error}</span></p>}
    </div>

    <div className="personnel-summary-grid" aria-label="人员统计概览">
      <div className="personnel-summary-card"><span className="personnel-summary-icon"><Users /></span><div><small>可管理人员</small><strong>{summary.total}</strong></div></div>
      <div className="personnel-summary-card"><span className="personnel-summary-icon mint"><UserCheck /></span><div><small>启用中</small><strong>{summary.active}</strong></div></div>
      <div className="personnel-summary-card"><span className="personnel-summary-icon muted"><UserX /></span><div><small>已停用</small><strong>{summary.disabled}</strong></div></div>
      <div className="personnel-summary-card"><span className="personnel-summary-icon blue"><Building2 /></span><div><small>覆盖部门</small><strong>{summary.departments}</strong></div></div>
    </div>

    <section className="personnel-filter-card" aria-label="人员筛选">
      <form className="personnel-filter-bar" onSubmit={event => { event.preventDefault(); setPage(1); setQ(qInput.trim()); }}>
        <label className="personnel-search-field"><Search /><input aria-label="搜索人员" placeholder="搜索姓名或登录账号…" value={qInput} onChange={event => setQInput(event.target.value)} /></label>
        {!isFullScope ? (
          <select aria-label="按部门筛选" value={me.department} disabled title="仅可管理本部门"><option value={me.department}>{departmentLabel(me.department)}</option></select>
        ) : (
          <select aria-label="按部门筛选" value={department} onChange={event => { setDepartment(event.target.value); setPage(1); }}>
            <option value="">全部部门</option>
            {departments.map(d => <option key={d} value={d}>{departmentLabel(d)}</option>)}
          </select>
        )}
        <select aria-label="按状态筛选" value={status} onChange={event => { setStatus(event.target.value); setPage(1); }}>
          <option value="">全部状态</option>
          <option value="active">启用中</option>
          <option value="disabled">已停用</option>
        </select>
        <select aria-label="按角色筛选" value={roleId} onChange={event => { setRoleId(event.target.value); setPage(1); }}>
          <option value="">全部角色</option>
          {filterRoles.map(r => <option key={r.id} value={r.id}>{r.name}</option>)}
        </select>
        <div className="personnel-filter-actions">
          <button type="submit">查询</button>
          <button type="button" onClick={resetFilters}><RefreshCw />重置</button>
          <button type="button" className="primary personnel-create-btn" onClick={() => { void openCreate(); }}><UserPlus />新增人员</button>
        </div>
      </form>
    </section>

    <section className="personnel-table-card" aria-label="人员列表">
      <div className="personnel-table-head"><div><strong>人员列表</strong><span>共 {data?.total ?? 0} 人 · 停用账号会立即终止其登录会话</span></div></div>
      <div className={"personnel-table-window" + (loading && items.length ? " is-refreshing" : "")}>
        {loading && !items.length && <LoadingPanel text="正在加载人员列表…" />}
        {!loading && !items.length && !error && <Empty title="没有符合条件的人员">可调整上方筛选条件，或点击“新增人员”创建新的成员账号。</Empty>}
        {!!items.length && <div className="personnel-table-scroll"><table className="personnel-table">
          <thead><tr><th scope="col">人员</th><th scope="col">所属部门</th><th scope="col">角色与授权</th><th scope="col">状态</th><th scope="col">最近登录</th><th scope="col">操作</th></tr></thead>
          <tbody>{items.map(row => <tr key={row.subject}>
            <td><div className="personnel-identity"><span className="personnel-avatar">{(row.displayName || row.subject)[0]}</span><div><strong>{row.displayName}</strong><small>@{row.subject}</small></div></div></td>
            <td><span className="personnel-dept-name">{departmentLabel(row.department)}</span></td>
            <td><div className="personnel-role-cell"><span className="personnel-role-badge">{row.roleName || "未分配角色"}</span>{row.assignmentCount > 1 && <small>另有 {row.assignmentCount - 1} 个部门授权</small>}</div></td>
            <td><span className={"badge " + (row.status === "active" ? "green" : "grey")}>{row.status === "active" ? "启用中" : "已停用"}</span></td>
            <td><span className="personnel-last-login">{row.lastLogin ? fmt(row.lastLogin) : "尚未登录"}</span></td>
            <td>{row.canEdit || row.canDisable ? <div className="personnel-row-actions">
              {row.canEdit && <button type="button" onClick={() => openEdit(row)}><Pencil />编辑</button>}
              {demo && row.canEdit && <button type="button" onClick={() => { setPasswordError(""); setPasswordEditor({ row, password: "", confirmPassword: "", showPassword: false }); }}><KeyRound />重置密码</button>}
              {row.canDisable && <button type="button" className={row.status === "active" ? "danger" : ""} onClick={() => changeStatus(row)}>{row.status === "active" ? <><UserX />停用</> : <><UserCheck />启用</>}</button>}
            </div> : <span className="personnel-protected-label"><ShieldCheck />{row.privileged ? "受保护账号" : "仅可查看"}</span>}</td>
          </tr>)}</tbody>
        </table></div>}
      </div>
      <div className="run-pagination personnel-pagination" aria-label="人员分页">
        <label className="personnel-page-size">每页<select aria-label="每页人数" value={pageSize} onChange={event => { setPageSize(Number(event.target.value)); setPage(1); }}>{PERSONNEL_PAGE_SIZES.map(size => <option key={size} value={size}>{size}</option>)}</select>人</label>
        <button type="button" disabled={loading || currentPage <= 1} onClick={() => setPage(p => Math.max(1, p - 1))}><ChevronLeft />上一页</button>
        <span>第 {currentPage} / {totalPages} 页 · 共 {data?.total ?? 0} 人</span>
        <button type="button" disabled={loading || currentPage >= totalPages} onClick={() => setPage(p => p + 1)}>下一页<ChevronRight /></button>
      </div>
    </section>

    {editor && <Modal title={editing ? "编辑人员" : "新增人员"} close={() => { if (!busy) setEditor(undefined); }}>
      <form className="enterprise-form personnel-form" onSubmit={event => { event.preventDefault(); void submitEditor(); }}>
        <div className="form-grid">
          <label>姓名<input aria-label="姓名" required maxLength={60} placeholder="如：张伟" value={editor.displayName} onChange={event => setEditor({ ...editor, displayName: event.target.value })} /></label>
          <label>登录账号<input aria-label="登录账号" required maxLength={128} placeholder="如：zhangwei 或 auth0|user-id" disabled={editing} value={editor.subject} onChange={event => setEditor({ ...editor, subject: event.target.value })} /><small className="permission-help">{editing ? "登录账号为唯一标识，创建后不可修改" : "与企业 SSO subject 保持一致，支持邮箱、竖线等常见标识，区分大小写"}</small></label>
        </div>
        <div className="form-grid">
          <label>所属部门
            <div className="personnel-dept-field">
              <select aria-label="所属部门" value={editor.deptCustom ? DEPT_CUSTOM_VALUE : editor.department} disabled={!isFullScope} onChange={event => {
                const value = event.target.value;
                if (value === DEPT_CUSTOM_VALUE) setEditor({ ...editor, deptCustom: true, department: "" });
                else setEditor({ ...editor, deptCustom: false, department: value });
              }}>
                {Array.from(new Set([...(departments.length ? departments : [me.department]), ...(editor.deptCustom ? [] : [editor.department])])).map(d => <option key={d} value={d}>{departmentLabel(d)}</option>)}
                {isFullScope && <option value={DEPT_CUSTOM_VALUE}>自定义部门…</option>}
              </select>
              {editor.deptCustom && isFullScope && <input aria-label="自定义部门标识" maxLength={60} placeholder="输入部门名称或标识，如：售后一部" value={editor.department} onChange={event => setEditor({ ...editor, department: event.target.value })} />}
            </div>
            {!isFullScope && <small className="permission-help">部门负责人仅可在本部门创建和管理人员</small>}
          </label>
          <label>角色<select aria-label="角色" value={editor.roleId} onChange={event => setEditor({ ...editor, roleId: event.target.value })}><option value="">请选择角色</option>{roleChoices.map(role => <option key={role.id} value={role.id}>{role.name}</option>)}</select><small className="permission-help">{isFullScope ? "授予该人员在本部门的主角色" : "仅列出你当前有权委派的业务角色"}</small></label>
        </div>
        {!editing && demo && (
          <div className="form-grid">
              <label>登录密码<div className="password-field"><input aria-label="登录密码" type={editor.showPassword ? "text" : "password"} required placeholder="8～128 位，含字母和数字" autoComplete="new-password" value={editor.password} onChange={event => setEditor({ ...editor, password: event.target.value })} /><button type="button" aria-label={editor.showPassword ? "隐藏密码" : "显示密码"} onClick={() => setEditor({ ...editor, showPassword: !editor.showPassword })}>{editor.showPassword ? <EyeOff /> : <Eye />}</button></div></label>
              <label>确认密码<div className="password-field"><input aria-label="确认密码" type={editor.showPassword ? "text" : "password"} required placeholder="再次输入登录密码" autoComplete="new-password" value={editor.confirmPassword} onChange={event => setEditor({ ...editor, confirmPassword: event.target.value })} /><button type="button" aria-label={editor.showPassword ? "隐藏密码" : "显示密码"} onClick={() => setEditor({ ...editor, showPassword: !editor.showPassword })}>{editor.showPassword ? <EyeOff /> : <Eye />}</button></div></label>
          </div>
        )}
        {!editing && !demo && (
          <div className="model-security-note"><ShieldCheck /><span>生产环境通过企业 SSO 登录，无需在 MoonBridge 中设置密码；登录账号必须与 IdP 的主体标识完全一致。</span></div>
        )}
        {editing && demo && (
          <div className="personnel-password-box">
            <div className="personnel-password-box-head"><strong>修改登录密码（选填）</strong><small>留空保持原密码；填写后原登录会话将失效</small></div>
            <div className="form-grid">
              <label>新密码<div className="password-field"><input aria-label="新密码" type={editor.showPassword ? "text" : "password"} placeholder="留空则不修改" autoComplete="new-password" value={editor.password} onChange={event => setEditor({ ...editor, password: event.target.value })} /><button type="button" aria-label={editor.showPassword ? "隐藏密码" : "显示密码"} onClick={() => setEditor({ ...editor, showPassword: !editor.showPassword })}>{editor.showPassword ? <EyeOff /> : <Eye />}</button></div></label>
              <label>确认新密码<div className="password-field"><input aria-label="确认新密码" type={editor.showPassword ? "text" : "password"} required placeholder="再次输入新密码" autoComplete="new-password" value={editor.confirmPassword} onChange={event => setEditor({ ...editor, confirmPassword: event.target.value })} /><button type="button" aria-label={editor.showPassword ? "隐藏密码" : "显示密码"} onClick={() => setEditor({ ...editor, showPassword: !editor.showPassword })}>{editor.showPassword ? <EyeOff /> : <Eye />}</button></div></label>
            </div>
          </div>
        )}
        {editing && !demo && (
          <div className="model-security-note"><ShieldCheck /><span>生产环境密码由企业 SSO 管理，请在身份提供方中重置；MoonBridge 不保存生产登录密码。</span></div>
        )}
        <label className="check"><input type="checkbox" checked={editor.status === "active"} disabled={editing && editor.subject === (data?.selfSubject || me.name)} onChange={event => setEditor({ ...editor, status: event.target.checked ? "active" : "disabled" })} />启用该人员账号{editing && editor.subject === (data?.selfSubject || me.name) && <small className="permission-help">（不能停用本人当前账号）</small>}</label>
        {formError && <p role="alert" className="enterprise-error form-error">{formError}</p>}
        <div className="actions end"><button type="button" disabled={busy} onClick={() => setEditor(undefined)}>取消</button><button type="submit" className="primary" disabled={busy}>{editing ? <Save /> : <Plus />}{busy ? "保存中…" : editing ? "保存修改" : "创建人员"}</button></div>
      </form>
    </Modal>}

    {passwordEditor && <Modal title={`重置密码 · ${passwordEditor.row.displayName}`} close={() => { if (!busy) setPasswordEditor(undefined); }}>
      <form className="enterprise-form" onSubmit={event => { event.preventDefault(); void submitPasswordReset(); }}>
        <div className="model-security-note"><ShieldCheck /><span>账号 @{passwordEditor.row.subject}（{departmentLabel(passwordEditor.row.department)}）。重置后旧密码立即失效，现有登录会话同步终止。</span></div>
        <label>新登录密码<div className="password-field"><input aria-label="新登录密码" type={passwordEditor.showPassword ? "text" : "password"} required placeholder="8～128 位，含字母和数字" autoComplete="new-password" value={passwordEditor.password} onChange={event => setPasswordEditor({ ...passwordEditor, password: event.target.value })} /><button type="button" aria-label={passwordEditor.showPassword ? "隐藏密码" : "显示密码"} onClick={() => setPasswordEditor({ ...passwordEditor, showPassword: !passwordEditor.showPassword })}>{passwordEditor.showPassword ? <EyeOff /> : <Eye />}</button></div></label>
        <label>确认新密码<div className="password-field"><input aria-label="确认新密码" type={passwordEditor.showPassword ? "text" : "password"} required placeholder="再次输入新密码" autoComplete="new-password" value={passwordEditor.confirmPassword} onChange={event => setPasswordEditor({ ...passwordEditor, confirmPassword: event.target.value })} /><button type="button" aria-label={passwordEditor.showPassword ? "隐藏密码" : "显示密码"} onClick={() => setPasswordEditor({ ...passwordEditor, showPassword: !passwordEditor.showPassword })}>{passwordEditor.showPassword ? <EyeOff /> : <Eye />}</button></div></label>
        {passwordError && <p role="alert" className="enterprise-error form-error">{passwordError}</p>}
        <div className="actions end"><button type="button" disabled={busy} onClick={() => setPasswordEditor(undefined)}>取消</button><button type="submit" className="primary" disabled={busy}><KeyRound />{busy ? "重置中…" : "确认重置密码"}</button></div>
      </form>
    </Modal>}
  </div>;
}
