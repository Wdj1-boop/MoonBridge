# MoonBridge Native

当前 1.0.0 的验收要求见 [发布验收矩阵](docs/design/06-release-checks.md)。生产部署使用 [运行手册](deploy/README.md)，本地演示固定使用 3210 端口。

[English](README.md) | 中文

## 启动新版工作台

在项目根目录运行 `npm start` 或 `.\start.ps1`，打开 [MoonBridge Native 本地演示](http://127.0.0.1:3210/)。页面顶部显示 **MoonBridge Native**。管理员 `admin`、业务员 `sales`、审批员 `finance` 的本地密码均为 `Demo@12345`。

默认进入 **AI 助手**并恢复最近会话，仅在没有任何会话时自动创建。连续追问和刷新页面都会保留同一会话及近期上下文，只有明确点击「新建会话」才会另开会话。业务员无需选择模型、知识库或固定业务能力，可以直接输入“查询中兴公司上月的订单、出货和毛利”。服务端按员工与 Agent 的有效权限交集筛选已发布能力和部门知识，执行只读计划，并返回实时指标与任务证据。R2 写操作只生成预检，必须由独立审批人复核，AI 不会直接提交。支持新建、切换和删除会话；删除会话不会删除审计证据。原「我的业务」固定能力页仍作为手动操作入口保留。

当前演示覆盖客户订单/出货/毛利、供应商采购查询及客户备注预检，并提供七个 Native 企业工作区：

- **接口编排**：按服务、模块和接口登记 GET/POST 契约、JSON Schema、Bearer 凭证与响应部门映射；参数由后端校验，写接口只返回预检，外部 HTTP 调用保留步骤证据。固定能力无法处理的问题会在当前 AI 会话中自动回退到通用接口编排，并回写共享状态。
- **知识库**：导入 TXT、Markdown、HTML、JSON、CSV、PDF、DOCX，默认执行智能混合切分（标题/段落/句子边界、长度约束和相邻块重叠），兼容旧固定长度与语义切分；可调用 bge-m3 等 OpenAI 兼容 Embedding，未配置时明确使用本地关键词向量，检索采用向量相关度与关键词精排。
- **Agent 协作**：注册编排、执行与汇总 Agent，按权限生成有序任务步骤，保存共享状态、每步输入输出与失败原因。
- **组织权限**：角色继承、显式拒绝、部门负责人有限授权，并同步刷新 Binding 的人员权限；客户端与 Agent 委托范围仍是不可突破的上限。
- **中间件**：集中配置 Embedding、Qdrant、Redis、MinIO、RabbitMQ、Nacos，加密保存秘密信息，支持启停、参数校验、HTTP 健康检查或 TCP 连接检查。
- **动态工具**：运行时缺乏匹配能力时，模型只能生成 `moonbridge-tool/v1` 受限 DSL，禁止 Shell、文件、任意 URL 和外部依赖。工具须先通过真实只读沙箱调用，临时调用达到阈值后由独立审核人归档至部门通用工具池。
- **双模报表**：管理员配置固定模板，或由模型根据权限内元数据生成动态结构。指标与明细区块共用受限查询计划，支持客户、财务、订单及已接入物料等维度，并保留来源接口或子任务证据。

接入其他系统仍需登记接口并验证连接器契约，Native 不是任意 URL 的无限制执行器。管理员可打开「模型配置」登记多个 OpenAI 兼容远程 API 或本地 Ollama 供应商，分别编辑密钥、启停、测试连接、切换唯一默认项，并删除非默认供应商；员工仍由后端自动选择默认模型，看不到模型选择器。地址支持服务根路径、`/v1` 或完整 `/chat/completions`；每个供应商的 API Key 都在 PostgreSQL 中独立加密保存，不会返回浏览器。生产环境使用 `MB_MODEL_CONFIG_KEY` 保护存储密钥，本地启动器自动生成机器级密钥。没有管理员配置时，仍可使用 `MB_MODEL_ENABLED`、`MB_MODEL_URL`、`MB_MODEL_NAME` 和 `MB_MODEL_TOKEN` 作为环境变量回退。

模型只接收问题、近期会话文本、权限内能力元数据和权限内知识，不接触 ERP 凭证或原始业务行。模型可以回答知识问题并规划后续工具调用。每条回答会明确标识使用「默认模型规划」还是「本地规则规划」。模型未配置或调用失败时使用有边界的本地规划器，所有计划仍会由服务端再次校验。

新版通过 MoonBit Native API 提供 React 页面，独立 Worker 执行任务，PostgreSQL 持久化。演示环境使用合成 ERP 数据，生产环境使用企业登录。首次安装请参阅[本地运行及生产部署](deploy/README.md)、[发布验收矩阵](docs/design/06-release-checks.md)及 [ERP 契约](deploy/ERP.md)。

业务调用统一由 MoonBit 服务客户端签发并注入 60 秒委派令牌。下游通过 `X-MoonBridge-Delegation` 接收，使用服务凭证调用 `/api/v1/delegation/introspect` 复核用户、部门、audience、scope 和 Binding epoch；原始令牌只存 SHA-256。Genero SOAP 使用经管理员确认的 operation、namespace、itemTag 和部门映射，未验证端点不会执行。详细契约见[委派、工具与报表](docs/architecture/delegation-tools-reports.zh-CN.md)。

---

# 旧版 MoonBridge Control 存档

以下说明仅对应 `apps/web` 原型，默认端口 3210。

可真实运行的老系统能力接入、权限治理与多 Agent 协作控制台。仓库同时保留原有 MoonBit P0 确定性安全内核，并新增完整 Web P1 应用。

## 立即启动

要求 **Node.js 22.13+（推荐 24）**。默认使用 SQLite 和本地中间件，无需外部服务。

```powershell
cd MoonBridge
.\start.ps1 -Mode legacy -WithTests
```

也可以使用：

```powershell
npm run start:legacy
```

打开 **http://127.0.0.1:3210**。如需可选的老系统演示接口，请在第二个终端运行 `.\start-legacy.ps1`（端口 9001）。

| 演示身份 | 用户名 | 密码 | 用途 |
|---|---|---|---|
| 系统管理员 | `admin` | `Demo@12345` | 权限、接口、Agent 和中间件配置 |
| 客户运营 | `sales` | `Demo@12345` | 本部门业务与 Agent 协作 |
| 财务结算 | `finance` | `Demo@12345` | 跨部门权限隔离验证 |

> 当前是 P1 全栈演示与二次开发基线，不是生产 GA。公开部署前请关闭 demoMode、替换默认身份并完成生产部署安全检查。

## 可直接演示的能力

- **真实业务闭环**：客户/资产信息新增、查询、修改、软删除、乐观版本、幂等写入和审计。
- **持久化任务执行**：queued 任务可跨进程恢复，Worker 通过原子领取、租约心跳和 fencing token 防止重复执行；执行中失联的任务转为 UNKNOWN，不自动重放。
- **写操作安全状态机**：内部及合同化 HTTP 写操作支持非执行 Dry Run，审批绑定参数哈希、记录版本、接口合同和身份版本；R2 单审批、R3 双审批且禁止自审，生产模式强制 R2/R3 先审批后写入。
- **对账与人工处理**：写操作中心支持预检、审批、提交和 UNKNOWN 只读对账；结果明确区分 SUCCEEDED、NOT_EXECUTED 和 MANUAL_REQUIRED。
- **契约化补偿**：新增可补偿删除、修改可恢复前值、软删除可恢复记录；补偿仍需独立预检与审批，后续版本冲突会阻止过期补偿。
- **明确租户边界**：完整多租户迁移前使用显式单租户生产模式，密码会话和 OIDC 身份都拒绝不支持的租户。
- **可靠事件与恢复**：事务型 outbox、稳定事件 ID、失败重试、只读任务步骤级恢复和运行指标。
- **通用语义编排**：在 `requestMapping.semantic` 中配置指标、关键词、依赖、计数与金额语义，无需修改规划器即可扩展新业务指标。
- **企业身份与证据完整性**：可选 OIDC RS256/JWKS 认证，审计事件顺序号、前序哈希、内容哈希及篡改验证 API。
- **权限可视化**：部门、人员、Agent 独立授权，实时权限求值器，行级数据范围。
- **Agent 严格访问控制**：`effective = user ∩ agent ∩ row scope`，Agent 不继承用户部门权限。
- **多 Agent 协作**：注册表、DAG、共享状态、工具调用、取消、结果汇总和证据下载。
- **老系统连接器**：内部 Repository 或受 allowlist 约束的 HTTP API，权限头下推与响应行级复核。
- **配置化中间件**：数据库、Redis、向量模型、Qdrant、MinIO、RabbitMQ、Nacos 的 provider、校验、初始化、回退与健康状态。管理员可在页面修改或删除 `config/app.local.json` 本地覆盖，敏感值不回显，变更经校验和审计后在重启时生效。
- **接口自动编码与编辑迁移**：新接口由后端按服务、模块、实体和动作自动生成唯一能力编码，冲突自动追加序号，编辑时保持稳定。
- **接口编辑与迁移**：可修改接口契约、启停状态、连接器以及所属服务和模块，能力编码保持不变，避免权限和 Agent 引用失效。
- **服务-模块-接口三级治理**：接口按所属服务和模块分类，提供服务树、模块筛选、服务/模块管理及导入目标分支选择；全部服务仅按服务分组，指定服务再按模块分组。
- **服务/模块双范围导入**：按服务导入可创建新服务并自动分模块，按模块导入可选择目标分支并勾选任意数量的接口，导入后跳转到真实目标分支。
- **多格式接口导入**：支持 OpenAPI/Swagger（JSON、YAML）、Postman、Apifox、Markdown、HTML 和 Word，提供解析预览、缺失类型补齐、重复策略和事务导入。
- **多模型供应商管理**：支持 OpenAI 兼容 API、Ollama、DeepSeek、Qwen、豆包和 Azure OpenAI，提供密钥加密、连接测试、模型发现、默认切换和 Agent 按供应商绑定模型。生产必须设置 MODEL_CONFIG_ENCRYPTION_KEY。
- **知识导入与 RAG**：支持 TXT、Markdown、HTML、DOCX、PDF、JSON、CSV；预览固定长度或基于向量的语义切分；后台执行向量化并校验模型与维度；写入 SQLite/Qdrant；通过独立精排或明确降级排序返回引用。
- **AI 会话与记忆**：通过统一运行链与 Agent 对话，查看检索证据和上下文快照；长会话自动压缩且原始消息不可变；重复实体进入带权限范围与 TTL 的记忆对象并在后续复用。
- **自动智能编排**：统一 AI 会话入口按任务自动选择权限内 Agent 和知识库，无需手动选择模型或知识库，内置 Skill、可选 MCP JSON-RPC 工具及能力不匹配提示。
- **工具生命周期治理**：接口型临时工具注册、按版本统计使用量、按配置阈值触发审批、管理员通过后升级为项目工具，并保留停用、废弃和升级记录。
- **工业组织权限体系**：集团/公司/部门/团队任意层级、跨部门任职、岗位与角色分离、继承与显式禁止、批量及临时授权、敏感审批、职责分离、自定义数据范围、有效权限查询和到期感知缓存。
- **前后端一致鉴权**：服务端驱动菜单与能力、路由守卫、操作级按钮、统一权限求值、审计与数据范围过滤，直接调用隐藏或跨部门接口同样返回拒绝。
- **基础信息分级可见**：管理员可管理全部业务与技术字典；部门负责人仅读取本部门业务与授权相关字典；普通成员只读取权限内业务类型和基础状态。`/api/base-data` 与 `/api/bootstrap` 使用同一套服务端过滤规则。
- **基础信息驱动**：管理员可维护业务类型、风险等级、接口动作、HTTP 方法、业务状态、Agent 角色、权限范围及运行标签；各页面下拉选项统一读取。
- **统一筛选与分页**：业务、知识、Agent、任务、工具、接口、模型、基础信息、集成能力等列表支持统一页码、固定每页 10 条、总数和筛选重置；主要数据源使用服务端分页，权限过滤先于分页。
- **成品管理台**：响应式页面、原生可访问弹窗、键盘焦点、加载/错误反馈、移动端布局。


## 跨系统自动集成演示

先启动 Web 服务，再在第二个终端启动真实示例 ERP：

```powershell
# 终端 1
npm run start:legacy
# 终端 2
.\start-legacy.ps1
```

使用 MoonBridge 管理员 `admin / Demo@12345` 登录，打开“服务认证”菜单，配置示例 ERP 账号 `admin / admin123`（仅本地演示），再进入“集成任务”执行：

> 帮我看下中兴公司客户在ERP系统中总共的下了多少订单，利润是多少，另外对应多少笔出货单

系统会从同一套“服务 → 模块 → 接口”目录生成 DAG：先定位客户并取得 `customerId`，再并行查询订单、出货和财务。当前示例返回 **3 笔订单、2 笔出货单、利润 34000.25 CNY**。AI 会话中输入相同任务也会进入同一执行链，并可查看关联证据。

- 请求参数由接口 JSON Schema 与 `requestMapping` 约束生成，响应通过 `responseMapping` 归一化；不兼容的特殊认证、嵌套结构或字段差异需要先配置适配映射。
- 用户凭证按人员隔离，密码和 Token 使用 AES-256-GCM 加密保存；秘密信息不会返回页面或进入模型上下文。生产必须更换 `MODEL_CONFIG_ENCRYPTION_KEY`。
- 每次调用同时校验用户、Agent、数据范围、接口状态和 HTTP origin allowlist；空结果、多结果、缺凭证、超时及部分失败均保留步骤证据。
- 金额使用整数分与 BigInt 汇总，不使用浮点累加。知识库只提供文档和业务语义，实时数字不会由知识库或模型估算。
- 配置远程 OpenAI 兼容模型后，模型可辅助提取任务语义和汇总；未配置或调用失败时回退到确定性规划与汇总，业务接口仍会真实执行。

主要 API：`GET /api/integration/catalog`、`POST /api/integration/plans:preview`、`POST /api/integration/runs`、`GET /api/integration/runs/:id/evidence`，以及 `PUT/GET/DELETE /api/integration/services/:serviceId/credential` 和 `POST .../credential/test`。

## Agent 执行器与模型

注册 Agent 时会同时保存三类配置：身份与部门、独立接口权限，以及执行器与模型。注册行为本身不会创建模型权重。

- **本地规则执行器（默认）**：`deterministic-dag`，不调用外部 LLM，按权限候选集进行确定性工具规划和结果汇总。
- **OpenAI 兼容模型**：配置 `agentModel.provider=openai-compatible` 后，注册页面会出现服务端配置的模型，用于自然语言工具规划和结果汇总。

自然语言任务会先按人员与 Agent 的交集权限生成候选工具，再交给所选执行器规划；实际调用仍由 Gateway 独立鉴权。更新或删除任务必须明确提供记录 ID，模型不可用时会按配置回退并在运行状态中记录。向量 embedding 模型与 Agent 对话模型是两套独立配置。

生产远程模型通过 `AGENT_MODEL_BASE_URL`、`AGENT_MODEL_API_KEY` 和 `AGENT_MODEL` 配置；完整示例见 `config/app.external.example.json`。后端会从 `/v1/models` 发现可用模型，可通过 `AGENT_MODELS` 设置逗号分隔的允许列表。如果供应商没有 models 端点，可设置 `agentModel.modelDiscovery=false`，直接使用配置的模型信息调用 chat/completions。

## 推荐演示顺序

1. 使用 `admin` 一键登录。
2. 在“概览与演示”点击 **Agent 越权删除拦截**，观察 `AGENT_PERMISSION_DENIED`，以及独立 Agent 回读确认记录未删除。
3. 点击 **多 Agent 业务闭环**，观察 writer → reader → auditor → coordinator 的真实 DAG。
4. 进入“权限策略”，使用默认求值条件查看人员允许、Agent 拒绝的最终 DENY。
5. 进入“业务信息”新增记录，再编辑和删除；到“审计中心”查看 requestId 与决策证据。
6. 切换 `sales` 或 `finance`，比较业务列表和有效权限差异。

## 配置

默认配置：[`config/app.json`](config/app.json)。初始化数据：[`config/bootstrap.json`](config/bootstrap.json)。外部组件示例：[`config/app.external.example.json`](config/app.external.example.json)。生产配置模板：[`config/app.production.example.json`](config/app.production.example.json)。

完整目标架构与验收路线见[生产化全量设计](docs/architecture/production-hardening.zh-CN.md)，部署检查见[生产运行手册](docs/architecture/production-runbook.zh-CN.md)。

生产模式可通过 `NODE_ENV=production` 或 `MOONBRIDGE_ENV=production` 启用。启动时会失败关闭以下危险配置：演示免密登录、默认或短加密密钥、外部主数据库回退本地 SQLite、非回环地址的明文 HTTP 模型/老系统地址。生产环境还必须通过 `MOONBRIDGE_BOOTSTRAP` 指定不包含 `Demo@12345` 默认密码的初始化数据。当前这些检查只是安全基线，不代表已经完成 OIDC、完整多租户和高可用验收。

```json
{
  "database": { "provider": "postgres", "fallback": "sqlite" },
  "cache": { "provider": "redis", "fallback": "memory" },
  "vectorStore": { "provider": "qdrant", "fallback": "sqlite" },
  "objectStore": { "provider": "minio", "fallback": "local" },
  "queue": { "provider": "rabbitmq", "fallback": "local" },
  "registry": { "provider": "nacos", "fallback": "static" }
}
```

使用环境变量提供连接参数与密钥：

```powershell
$env:MOONBRIDGE_CONFIG = 'D:\MoonBridge\config\app.external.example.json'
$env:DB_PASSWORD = '<secret>'
$env:REDIS_URL = 'redis://127.0.0.1:6379'
$env:MINIO_ACCESS_KEY = '<access-key>'
$env:MINIO_SECRET_KEY = '<secret-key>'
npm run start:legacy
```

外部驱动按需安装：

```powershell
npm install pg mysql2 redis minio amqplib
```

配置支持 `extends`、`${ENV_NAME:-default}`、校验、初始化、异常回退和统一关闭。页面只返回脱敏配置。

## 项目结构

- `apps/web/app.mjs`：依赖装配根，只负责创建服务、注入依赖以及 HTTP 启动/关闭。
- `apps/web/interfaces/`：接口层。`routes/api-router.mjs` 注册 HTTP 路由；`http/response.mjs` 处理请求体、响应、认证 Token 和分页辅助。
- `apps/web/domain/`：业务逻辑层，按职责分为 `identity/`（身份权限）、`interfaces/`（接口目录、Gateway、Schema）、`agents/`（Agent 注册与路由）、`conversations/`（会话上下文）、`knowledge/`（知识库/RAG）、`integrations/`（跨系统编排）、`tools/`（工具生命周期）、`configuration/`（运行配置）。
- `apps/web/models/`：模型调用层，包含模型供应商管理、Agent 模型选择、OpenAI 兼容 Agent 适配器以及本地/远程向量模型适配器。
- `apps/web/infrastructure/`：数据访问与外部调用层，包含 `persistence/`（数据库）、`connectors/`（老系统 HTTP）、`middleware/`（组件生命周期）、`vectors/`（向量持久化与检索）。
- `apps/web/config/`：配置加载与校验；`apps/web/common/`：通用工具；`apps/web/public/`：前端资源；`apps/web/tests/`：API 与浏览器验证。
- `apps/core-demo`：MoonBit P0 演示；`kernel`：MoonBit 安全内核；`config`：运行配置与初始化数据。

依赖方向为“接口路由 → 业务服务 → 模型/基础设施适配器”。HTTP 处理器不承载业务规则，模型适配器不处理 API 路由，旧目录不保留重复转发文件。

## 验证

```powershell
npm run check          # 前后端 JavaScript 语法
npm test               # 97 组 API / 组织岗位 / 内联编辑 / 权限继承 / 接入依赖 / 审批补偿 / RAG 测试
npm run test:browser   # 需服务已启动且本机安装 Chrome
npm run test:integration-browser # 自包含 Chrome 跨系统任务验收
npm run test:operations-browser # 自包含 Chrome 写操作预检、审批与提交验收
npm run test:organization-browser # 自包含 Chrome 组织、岗位与跨部门授权验收
npm run test:setup-browser      # 自包含 Chrome 接入依赖、锁定、解锁与进度验收
```

原有 MoonBit 内核：

```powershell
.\start.ps1 -Mode core -Target wasm -WithTests
# 或 moon test --target js / wasm / wasm-gc
```

## 生产边界

默认绑定 `127.0.0.1`，开启演示登录，使用本地 worker。正式开放用户前必须完成 OIDC、多租户隔离、KMS、Postgres 高可用、分布式 worker fencing、UNKNOWN 对账、审计保留、渗透测试、备份恢复和容量验收。外部 provider 的代码入口不等于外部集群已经通过部署验收。
