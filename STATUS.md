# MoonBridge STATUS

> 当前阶段：**P0 开发验证 / 确定性安全内核（B1 分支）**。
> 本文与仓库代码不构成生产上线证明；**禁止宣称 GA、生产可用或已完成正式落地**。
> 依据：`MoonBridge-design.md` v1.0 第 12 章及附录 B。设计原文未修改。

## 1. 本轮已实现的可执行范围

本仓库现为一个可编译、可测试的 MoonBit P0 安全内核，而不是架构散文：

- **冻结契约（附录 B 第 1、2 项）**
  - `spec/envelope.schema.json`、`spec/response.schema.json`、`spec/capabilityset.schema.json`（JSON Schema 2020-12）。
  - `spec/error-codes.json`：逐字冻结 13 个统一错误码及调用方行为。
  - `spec/operation-states.json`：15 个操作状态、31 条允许迁移（含受 `resumeState` 守卫的取消恢复边）、终态与语义标记。
  - `spec/data-model.md`：Operation / Approval / Idempotency / Quota / Lease / Outbox / Audit / ManualSettlement 字段、唯一约束、事务边界、fencing 与 UNKNOWN 恢复算法。
- **协议与规范化（§3、§4）**
  - 严格 JSON 解析：重复键拒绝、非有限数字拒绝、严格 UTF-8 解码、请求大小 65536 B、嵌套深度 16、数组 256、对象 64 属性、字符串 8192 code units 上限。
  - RFC 8785 JCS 规范化、UTF-16 code-unit 键排序、`normalize_json` / `canonical_params_hash` 端口化；经 25 条有出处的公开向量及 200 例固定种子性质测试验证。
  - 可信 Envelope 解析：拒绝未知顶层字段（含客户端伪造 `context`）、校验 capability/contractVersion/deadline/traceparent，commit 模式强制携带 `dryRunId/expectedVersion/paramsHash`。
  - 13 个错误码统一响应；`retryable=false` 不被 SDK 覆盖，`UNKNOWN` 不作为失败。
- **身份、授权与止损（§5）**
  - 四级有效 scope 交集：`userScopes ∩ agentGrants ∩ capabilityScopes ∩ taskGrants`。
  - 注入式 `TrustedIdentity`；校验 token audience/expiry/jti 重放、用户/会话/Agent/任务在线状态、authEpoch、policyVersion。
  - 默认拒绝 `readableFields` 白名单投影（覆盖嵌套对象与数组），投影后叠加 Email/Last4/Redact 脱敏；未声明/不可写字段显式拒绝，不静默剥离。
  - 行策略以 `rowPolicyRef` 下推到 `HttpPort` 请求；`SpyHttpAdapter` 断言 Gateway 没有全量读取路径（`unfiltered_fetches == 0`）。
  - 四级写 kill switch（全局/租户/Agent/能力）与独立 `stop_new_dryrun`；已启动的在途跟踪和审计回放不被写开关掩盖。
- **写协调与一致性（§6）**
  - 15 状态强类型枚举与受守卫迁移；`UNKNOWN` 非失败、`MANUAL_REVIEW` 非终态、`COMPENSATED` 不抹除 `originalWriteObserved`。
  - 单次 `StorePort.commit_transaction` 原子检查/写入：状态与过期、在线授权复核、全字段 Approval 绑定（R2 单审批/R3 双人+终端用户确认纯规则）、风险、原子配额预留（rows、daily amount、rpm；`Reserved`/`Settled` 均占额度）、幂等占用、fenceToken 递增、审批消费、jti 消费、`COMMIT_STARTED` 审计与 outbox。
  - 同一幂等键同绑定返回同一 operation；同键不同参数/委托/合同/策略返回 `IDEMPOTENCY_CONFLICT`；完成后按当前 `readableFields` 重新投影。
  - 双副本 commit 竞争只有一个事务返回 `Committed`，第二个返回 `Existing`，业务写恰好 1 次。
  - 短租约恢复（`acquire_recovery_lease`/`validate_adapter_commit`/`reconcile_observation`）：旧 fence 调用与恢复租约本身的 Adapter commit 均被拒绝；支持租约过期后接管。
  - 超时/响应丢失/未知响应进入 `UNKNOWN`，不自动重发 commit、不自动补偿；对账 `Applied/Failed/NotExecuted/StillUnknown/ManualReview` 有确定迁移。
  - 取消保存 `resumeState`：预检前可 `CANCELLED`，在途只能恢复原状态并继续查询/对账；`CANCEL_REQUESTED` 不会把已发生副作用标成未执行。
  - 补偿只允许 `FAILED` 且有 `originalWriteObserved` 与已声明补偿能力；补偿 I/O 经 `HttpPort`，失败/超时进入未平账队列并返回 `COMPENSATION_FAILED`，绝不宣称已回滚；成功 `COMPENSATED` 仍保留原写已观察标记。
- **审计、事件与可追责（§8、§4.4）**
  - 追加式审计哈希链（注入 Hasher/Signer 端口）、周期签名检查点、篡改检测。
  - R2/R3 提交前审计不可用 fail-close 返回 `AUDIT_UNAVAILABLE`，上游调用 0 次。
  - 上游已写但结果审计不可用时保持 `UNKNOWN` 并返回 fail-close；审计恢复后经对账追加真实时间的 `COMMIT_OBSERVED`/`RECONCILIATION` 证据，不伪造历史。
  - `COMMIT_STARTED` 仅表示允许发起，`COMMIT_OBSERVED` 记录观察结果。
  - 审计回放 API 无 Adapter 参数，只读重建且断言不改变操作/outbox/Adapter 计数。
  - outbox 每操作递增序号；`EventInbox` 按 eventId 去重、乱序缓冲、顺序应用。
- **两条能力垂直切片（§3.1、§12.1 第 3 组）**
  - `order.query` (R0)：经 Gateway→`HttpPort`，下推行策略，返回经白名单投影和 Email 脱敏。
  - `order.refund.create` (R2)：`dryrun → 审批 → commit → 响应丢失进入 UNKNOWN → 状态查询 → fencing 租约对账 → SUCCEEDED → 幂等重放`，全部使用内存端口与 `SpyHttpAdapter`/故障注入双。

## 2. 本轮复跑证据

固定工具链：`F:\MoonBit365\Resources\seekmoon\toolchains\moonbit\windows-x64\bin`
（`moon 0.1.20261126 (ccd306a 2026-11-26)`；`moonc v1.0.0-rc1+3c0520448 (2026-11-26)`）。

| 命令 | 退出码 | 结果 |
|---|---:|---|
| `moon check --deny-warn` | 0 | 0 warnings / 0 errors |
| `moon test --target wasm` | 0 | `Total tests: 33, passed: 33, failed: 0.` |
| `moon test --target wasm`（第二次复跑） | 0 | `Total tests: 33, passed: 33, failed: 0.` |
| `moon test --target wasm-gc` | 0 | 33/33 通过 |
| `moon test --target js` | 0 | 33/33 通过 |
| `moon build --target wasm` | 0 | 成功（当前为 library package，不产出真实 HTTP 服务入口） |
| `moon build --target wasm-gc` | 0 | 成功 |
| `moon build --target js` | 0 | 成功 |
| `python <artifact_dir>/validate_specs.py` | 0 | 三个 JSON Schema 2020-12 合法；13 错误码/15 状态/31 迁移/恒等式及设计原文 SHA-256 全部通过 |

确定性来源：固定假时钟 `2026-12-16T09:00:00+08:00`（`1797382800000` ms）、`SeqIdGen`、固定种子 `DeterministicRng(0xC0FFEE)`、无测试时网络/数据库访问。JCS 向量来自 RFC 8785 Appendix B Table 1 与 cyberphone/json-canonicalization 固定提交 `32a48195b9b20fe67b1795e39e4509f14d860b45`（留存于 artifact 目录以审计）；完整向量内容已内嵌于 `jcs_wbtest.mbt`。

### 12.1 第 3 组 9 个故障场景覆盖映射

| 场景 | P0 内存端口测试证据 |
|---|---|
| 审批调包 | `approval swap...`：错误 approvalId 在 commit 事务被 `APPROVAL_MISMATCH` 拒绝，Adapter commit 0 次 |
| 预检后修改 | `post-dryrun modification`：参数/expectedVersion 变更在到达 Adapter 前被 `PRECONDITION_FAILED` 拒绝 |
| 双副本竞争 commit | `dual replica commit race...`：一个 `Committed`、一个 `Existing`，`COMMIT_STARTED` 1 条、业务写 1 次 |
| 重复与乱序事件 | `audit_events_wbtest.mbt`：EventInbox 去重 eventId、缓冲 seq2 后按 seq1/seq2 顺序应用，冲突序号失败关闭 |
| 超时 | `timeout before write...`：进入 UNKNOWN、不重发、不补偿；对账 NotExecuted 后失败并释放预留 |
| 响应丢失 | R2 垂直切片与 Adapter crash 测试：上游已写但 Gateway 收不到响应，保持 UNKNOWN，之后状态查询对账为 SUCCEEDED，业务写仍 1 次 |
| Adapter/Gateway 崩溃 | Gateway 崩溃：COMMITTING 后无 Adapter 调用，租约恢复查得 NotExecuted；Adapter 崩溃：已写后超时，UNKNOWN 经对账收敛 |
| 老系统已写但审计未写 | `old system written but audit unavailable...`：post-dispatch 审计不可用返回失败且状态 UNKNOWN，恢复后补齐 COMMIT_OBSERVED/RECONCILIATION，写仍 1 次 |
| 补偿失败 | `compensation adapter failure, timeout and success...` 与直接 Store 测试：失败/超时进入未平账队列、状态 COMPENSATION_FAILED、原写标记保留、额度未释放、绝不返回“已回滚” |

## 3. 明确未实现范围（按设计章节登记）

| 未实现/仅端口化项 | 设计章节 | 当前状态与禁止误读 |
|---|---|---|
| 真实 HTTP/HTTPS Adapter、条件提交、上游幂等映射、真实对账 | §1.3, §6.2–6.5, §7.2 | 仅 `SpyHttpAdapter` 内存双与故障注入；不可宣称接入任何老系统 |
| OIDC/OAuth 2.1 token exchange、DPoP/mTLS/SPIFFE、真实工作负载身份、IdP 撤权 | §1.3, §4.1, §5.1 | `TrustedIdentity` 由调用方注入；仅测试用在线状态/jti/audience/epoch 内存检查 |
| Postgres 持久化、事务隔离、迁移、乐观条件更新、备份恢复 | §2.1, §6.1, §9.3 | `InMemoryStore` 仅单进程确定性双；无持久化/多进程串行化/灾备 |
| 生产密码学（SHA-256/HMAC/JWS/JWE、KMS/HSM、WORM 对象锁） | §1.2, §4.2, §8.2 | 仅 `Hasher`/`Signer` 端口；`Fnv1a64Hasher` 与 `FakeSigner` **非密码学**，不得用于生产 |
| 完整 Unicode NFC | §4.2 | 仅 `NormalizerPort`；默认 `AsciiNfcNormalizer` 只接受 ASCII（非 ASCII 参数 fail-closed，含中文 reason），测试 `NfcMapNormalizer` 仅证明端口收敛；未内置完整 Unicode 数据表 |
| Policy Engine、动态风险升级、R3 交互式确认/审批控制台 | §5.3–5.4, §10.1 | 仅纯函数绑定规则；Gateway 默认拒绝 R3 自动化写（`AUTHZ_DENIED`），无策略包版本/模拟/审批 UI |
| 控制台 7 模块、RBAC、租户生命周期、支持门户 | §10.1–10.3 | 未实现 |
| Agent Runtime、LLM function schema 纯映射/Mock 发布、MCP 适配、恶意 Wasm/提示注入/SSRF 防护 | §1.2, §3.2, §7.1–7.2 | 未实现；Spy 仅用于受控垂直切片 |
| 真实只读数据库/分页/批量/导出、受限 Adapter 凭证隔离 | §3.1, §5.2, §9.2 | 仅 `order.query` 内存切片；无分页/批量 SDK 或真实数据访问 |
| OpenAPI/Proto、独立 SDK 包与跨语言兼容矩阵 | §4.2, 附录 B 第 1 项 | 已冻结 JSON Schema/错误码/状态机与 MoonBit 内 SDK 重试投影；未产 OpenAPI/Proto/外部 SDK |
| CloudEvents 传输、outbox relay、订阅消费者进程 | §4.4 | 仅纯 `EventInbox` 去重/乱序归并；无消息中间件/relay |
| OpenTelemetry、指标/告警/Dashboard/Runbook | §11 | 未实现 |
| 多副本容灾、备份恢复、2 倍峰值/长稳/容量/噪音邻居测试 | §9.1–9.3, §12.2 | 未执行；当前无性能数值结论 |
| 供应链 SBOM、制品签名、漏洞/许可证扫描 | §7.3, §12.2 | 未产报告 |
| 隐私数据清单、保留/删除、字段加密/HMAC 引用、证据导出 | §8.2–8.3, §12.2 | 未实现，仅最小化审计 payload |
| 第 12.2 节证据目录模板、控制台原型、完整时序图/Runbook/发布检查单 | §12.2, 附录 B 第 3–6 项 | 仅部分以可执行合同/测试体现；其余未产 |

## 4. 第 12.2 节 GA 证据缺口

以下 10 项均**未达到 GA 通过标准**；当前 P0 证据不能替代真实环境报告、负责人签字与日期。

| GA 准入项 | 当前 P0 已有 | 缺少的外部证据/输入 |
|---|---|---|
| 权限与委托 | 四级 scope 交集、跨租户/用户/Agent/重放/audience/伪造 context/字段/行拒绝测试 | 真实 IdP/OIDC/OAuth 2.1、mTLS/DPoP、跨租户渗透报告、真实撤权演练 |
| 写入一致性 | 内存事务、幂等、配额、fencing、9 类故障注入测试 | 真实 Postgres 条件更新、真实 Adapter/老系统条件提交与对账、并发压测/故障演练 |
| 审批与止损 | 全字段绑定、调包/预检修改/审批后撤权/四级 kill switch 测试 | 真实审批服务/职责分离/ R3 终端确认、在途停写与紧急处置演练 |
| 性能与容量 | 无性能声明 | 2 倍峰值、长稳、慢上游、突发流量、存储水位、容量模型与公开 SLO 报告 |
| 备份与容灾 | 无（内存存储） | Postgres/审计/Registry 备份恢复与故障域切换演练，RPO/RTO 证据，无自动重放证明 |
| 隐私与安全 | 默认拒绝投影、脱敏、最小审计 payload、输入边界 | 威胁建模、渗透测试、数据清单、保留/删除评审与法务确认 |
| 供应链 | 无 | SBOM、制品 digest/签名、漏洞与许可证扫描、Critical/High 处置记录 |
| 可运维性 | 确定性测试与故障注入 | Dashboard、告警、值班 Runbook、支持演练与可观测性接入 |
| 业务验收 | 无真实业务 | `order.query`/`order.refund.create` 真实 owner、财务对账、补偿演练书面确认 |
| 发布与回滚 | 无可部署服务 | N-1 兼容、迁移、回滚、灰度、自动暂停记录；不可重放写的验证 |

## 5. 已知 P0 局限与剩余风险

1. **密码学强度不足**：`Fnv1a64Hasher`/`FakeSigner` 明确是 port wiring 双，不是抗碰撞哈希/不可伪造签名；在替换为经审计的 Hasher/Signer 实现前，`paramsHash`、审计链和检查点不具备生产安全性。
2. **Unicode 覆盖不足**：默认 normalizer 仅接受 ASCII，非 ASCII 业务文本 fail-closed；需注入经向量验证的完整 NFC 实现后才能处理中文等多语言参数。
3. **内存存储非持久化**：进程崩溃即丢失 Operation/Idempotency/Quota/Outbox/Audit；`StorePort` 生产实现需以真实数据库事务/唯一约束复现 `spec/data-model.md` 的原子边界。
4. **Spy Adapter 非真实老系统**：无真实 HTTP、TLS、重定向/SSRF、DNS、认证、幂等头映射、上游错误清洗或对账数据源。
5. **租约恢复边界**：`PREPARING/APPROVED/COMMITTING/UNKNOWN` 均可取得带 fence 的租约以阻断旧实例；自动观察收敛仅实现 `COMMITTING/UNKNOWN`。预检前租约需到期续接或重新走授权提交/人工处置，R2/R3 生产恢复 Runbook 尚未形成。
6. **R3 自动化默认关闭**：绑定规则支持双人审批与终端用户确认，但 Gateway 未提供 R3 交互式确认通道，按 fail-closed 直接拒绝自动化调用。
7. **时间/数字精度**：RFC 3339 超过毫秒的小数位截断至毫秒（不四舍五入）；JCS 数值遵循 IEEE 754 Double/ECMAScript 序列化，超过 2^53 的通用大整数不保持精确十进制业务语义（本 P0 写金额受 `<= 5000000` 最小货币单位上限约束）。
8. **认证/策略不是生产实现**：`TrustedIdentity` 是注入边界；无密码学验签、无 OIDC Discovery/JWK 轮换、无策略引擎、无真实 DPoP/mTLS。
9. **规范覆盖范围**：JSON Schema 与 `operation-states.json` 是已执行契约，但 OpenAPI/Proto、跨语言 SDK、CloudEvents 线上传输、控制台与 GA 文档模板尚未交付。
10. **非正式落地结论**：本 STATUS 仅说明 P0 内核可复跑通过；任何“完整上线/GA”结论都必须等待上表外部输入和独立评审。

## 6. 下一阶段所需外部输入

- 真实身份与网络栈：OIDC/OAuth 2.1 测试 IdP、token exchange、DPoP/mTLS 证书、SPIFFE/SPIRE 或等效工作负载身份、KMS/HSM。
- 持久化与基础设施：Postgres 实例与迁移工具、隔离测试租户、真实对象存储/WORM、消息队列与 OpenTelemetry 后端。
- 真实业务与 Adapter：至少一个白名单业务系统的只读接入与 `order.refund.create` 对应能力契约/沙箱、幂等/条件提交/状态查询/补偿接口及对账数据。
- 完整 Unicode NFC 实现与向量包、经审计 SHA-256/HMAC/JWS 实现或 KMS SDK，以及供应链/渗透/压测/灾备执行环境。
- 第 12.2 节各证据项的 owner、环境、日期与例外批准记录。

## 7. 复跑方式

工具链不在默认 PATH 时，将工具链 `bin` 置于 PATH 后执行（或使用上表绝对路径）：

```powershell
moon check --deny-warn
moon test --target wasm
moon test --target wasm-gc
moon test --target js
moon build --target wasm
moon build --target wasm-gc
moon build --target js
python <artifact_dir>/validate_specs.py
```

本轮最终命令输出、退出码、两次复跑日志、JCS 向量与 RFC 8785 原文保存在任务 `artifact_dir`；`capability-probe.md` 与 `final-report.md` 记录探测事实和未实现项，不以测试绿灯替代 GA 证据。
