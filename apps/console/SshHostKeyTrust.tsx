import { useEffect, useMemo, useRef, useState } from "react";
import { AlertTriangle, Check, KeyRound, LoaderCircle, RefreshCw, ShieldCheck } from "lucide-react";
import { errorMessage } from "./model";
import "./remote-host-key.css";

type Api = <T = any>(path: string, body?: unknown) => Promise<T>;

export function SshHostKeyTrust({ editor, api, busy, onChange, onError, onNotice, onLoadingChange }: {
  editor: any;
  api: Api;
  busy: string;
  onChange: (patch: { knownHosts: string }) => void;
  onError: (message: string) => void;
  onNotice: (message: string) => void;
  onLoadingChange: (loading: boolean) => void;
}) {
  const [candidate, setCandidate] = useState<any>();
  const candidateRef = useRef<HTMLDivElement>(null);
  const [loading, setLoading] = useState(false);
  const targetKey = useMemo(() => JSON.stringify([editor.sourceType, editor.host, editor.port, editor.repository]), [editor.sourceType, editor.host, editor.port, editor.repository]);
  useEffect(() => setCandidate(undefined), [targetKey]);
  useEffect(() => onLoadingChange(loading), [loading]);
  useEffect(() => { if (candidate) candidateRef.current?.scrollIntoView({ behavior: "smooth", block: "center" }); }, [candidate]);
  if (!["git_ssh", "sftp"].includes(editor.sourceType)) return null;
  const configured = !!editor.knownHosts?.trim();
  const discover = async () => {
    if (loading || busy) return;
    if (editor.sourceType === "sftp" && !editor.host?.trim()) { onError("请先填写 SSH 主机，再获取主机指纹"); return; }
    if (editor.sourceType === "git_ssh" && !editor.repository?.trim()) { onError("请先填写 Git SSH 仓库，再获取主机指纹"); return; }
    setLoading(true); onError(""); onNotice("");
    try {
      const result = await api("integration/remote-sources/host-key", { sourceType: editor.sourceType, host: editor.host || "", port: Number(editor.port) || 22, repository: editor.repository || "" });
      setCandidate(result);
    } catch (cause) {
      onError(errorMessage(cause));
    } finally { setLoading(false); }
  };
  const trust = () => {
    if (!candidate) return;
    onChange({ knownHosts: candidate.knownHosts });
    onNotice("已信任服务器指纹，请点击“保存配置”使其生效");
    setCandidate(undefined);
  };
  return <section className="host-key-trust" aria-label="服务器主机指纹">
    <div className="host-key-trust-head"><span><ShieldCheck /></span><div><strong>服务器身份校验</strong><small>与 Xshell 一样，首次获取并确认指纹，后续自动验证。</small></div>{configured && <em><Check />已配置</em>}</div>
    {configured && !candidate && <div className="host-key-saved"><div><strong>主机指纹已保存</strong><small>连接时将自动核对服务器身份，无需再次填写。</small></div><button type="button" disabled={loading || !!busy} onClick={() => void discover()}><RefreshCw />重新获取</button></div>}
    {!configured && !candidate && <div className="host-key-discover"><div><strong>首次连接需要确认服务器指纹</strong><small>无需手动编辑 known_hosts，获取后与服务器管理员核对即可。</small></div><button type="button" className="primary" disabled={loading || !!busy} onClick={() => void discover()}>{loading ? <LoaderCircle className="spin" /> : <KeyRound />}{loading ? "正在获取…" : "获取主机指纹"}</button></div>}
    {candidate && <div ref={candidateRef} className="host-key-candidate" role="status">
      <div className="host-key-candidate-title"><KeyRound /><div><strong>发现服务器主机密钥</strong><small>请与服务器管理员核对指纹后，再决定是否信任。</small></div></div>
      <dl><div><dt>服务器</dt><dd>{candidate.host}:{candidate.port}</dd></div><div><dt>密钥类型</dt><dd>{candidate.keyType}</dd></div><div><dt>SHA256 指纹</dt><dd><code>{candidate.fingerprint}</code></dd></div>{candidate.keyCount > 1 && <div><dt>密钥数量</dt><dd>{candidate.keyCount} 个，保存后全部自动校验</dd></div>}</dl>
      {configured && candidate.knownHosts.trim() !== editor.knownHosts.trim() && <p className="host-key-change-warning"><AlertTriangle />获取到的内容与当前保存值不同，请确认服务器是否重装或更换过密钥。</p>}
      <div className="actions end"><button type="button" disabled={loading || !!busy} onClick={() => setCandidate(undefined)}>取消</button><button type="button" disabled={loading || !!busy} onClick={() => void discover()}><RefreshCw />重新获取</button><button type="button" className="primary" disabled={!!busy} onClick={trust}><Check />核对无误，信任此主机</button></div>
    </div>}
    <details className="host-key-advanced"><summary>高级：手动导入 known_hosts（可选）</summary><textarea aria-label="手动导入 known_hosts" value={editor.knownHosts || ""} onChange={event => onChange({ knownHosts: event.target.value })} placeholder="通常无需填写。仅当已有核对过的 known_hosts 文件时粘贴内容。" /><small>主机公钥不是账号密码；保存后仍启用 StrictHostKeyChecking。</small></details>
  </section>;
}
