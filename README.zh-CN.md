# MoonBridge

**中文** | [English](README.md)

> 基于 MoonBit、React 与 PostgreSQL 构建的企业级 AI 可信执行与业务集成平台。

MoonBridge 为公司员工提供统一的 AI 助手入口。员工只需提出问题或下发任务，服务端便会使用已配置的默认模型，在当前用户权限范围内自动选择接口、工具、Agent 和知识库，完成检索、跨系统查询、任务编排与结果汇总。管理员负责维护服务契约、认证信息、模型、组织权限和运行组件，普通员工无需理解或手动选择这些技术配置。

API 与 Worker 是 MoonBit 原生程序，控制台使用 React，PostgreSQL 是核心持久化数据库。仓库只保留一套产品和一个应用入口。

## 核心能力

| 能力域 | 当前实现 |
| --- | --- |
| 报表中心 | 独立报表工作台，支持自然语言生成 KPI、趋势、排名、饼图和明细表；个人/部门/系统模板、历史对比、明细钻取、CSV/XLSX/中文 PDF 导出、定时与异常任务、站内通知及退订。报表只通过权限内 Agent 获取数据，模板分享不扩大数据权限。 |
| AI 助手 | 自动创建与延续会话、流式响应、删除会话、上下文压缩、高频信息缓存、结构化意图识别、低置信度澄清、多意图子任务、证据充分性评估与回答反馈。员工无需手动选择模型、工具或知识库。 |
| 跨系统接口编排 | 服务 → 模块 → 接口三级目录，GET/POST 契约、JSON Schema 参数校验、响应映射、服务认证和多步骤只读任务计划。 |
| 知识库与 RAG | 支持 TXT、Markdown、HTML、JSON、CSV、PDF、DOCX；固定、语义和混合切分；兼容 OpenAI 协议的向量模型；向量与关键词混合检索及精排。 |
| Token 委派与服务调用 | 短时效不透明用户委派令牌，audience/scope/epoch 校验、撤销、下游内省，以及 MoonBit 服务调用端自动注入委派头。 |
| 动态工具 | 大模型仅生成 `moonbridge-tool/v1` 数据型 DSL，经过有界只读沙箱真实执行；高频工具需独立人工审核归档，支持停用和契约漂移后重新验证。 |
| 多 Agent 协作 | 协调、执行、汇总 Agent 注册，有序步骤、共享状态、逐步输入输出记录和权限约束执行。任务编排通过左侧图编排目录切换独立流程，在右侧画布内合并 Agent 调用/回调关系，节点详情以节点旁悬浮卡片展示，并与步骤状态实时一致。 |
| 组织与 RBAC | 自定义角色、角色继承、显式拒绝、部门授权范围、Agent 权限上限和服务端强制校验。系统管理员默认拥有全部业务权限。 |
| 模型供应商 | 支持多个 OpenAI 兼容远程 API 和本地 Ollama，可拉取模型、测试连接、加密保存凭证、启停供应商并设置唯一默认项。 |
| 项目接入与扫描 | 支持 OpenAPI/文档导入、远程 Git/Docker 项目扫描、服务契约生成，以及只读 T100/ERP 元数据适配；保留手工文档导入作为兜底。 |
| 基础组件 | 支持 Embedding、Qdrant、Redis、MinIO、RabbitMQ、Nacos 的配置、生命周期状态和健康检查，敏感信息脱敏展示。 |
| 运行与审计 | 审批流、幂等命令、事务型发件箱、Worker 恢复、运行告警、审计分页和在线审计哈希链完整性校验。 |
| 用户提示 | 提供可执行的中文处理建议，按角色提示负责人，诊断信息脱敏并保留追踪编号，避免泄露密钥或原始堆栈。 |

## 执行链路

```text
员工问题或任务
      │
      ▼
用户身份 + 部门 + 角色 + Agent 权限交集
      │
      ▼
结构化 IntentFrame → 置信度与权限校验 → 响应路由
      │
      ├── 直接回答 / 单点澄清 / 权限与能力提示
      ├── 权限内知识库检索 → 精排 → 证据充分性评估 → 引用上下文
      ├── 权限内服务/模块/接口选择 → 按 Schema 生成并校验参数
      └── 权限内 Skill、MCP 工具和已注册能力
      │
      ▼
只读执行 → 结果规范化 → 子任务状态与证据留存 → AI 汇总回答
      │
      └── R2/R3 写操作 → 预览 → 独立审批 → 受控提交 → 结果查证
```

## Token 委派与动态工具

每次 ERP、注册接口、SOAP 和动态工具业务调用均由 MoonBit 服务调用端签发并注入最长 60 秒的不透明委派令牌，绑定当前 Binding、audience、scope 和授权 epoch，数据库只保存 SHA-256 哈希。下游通过 `POST /api/v1/delegation/introspect` 校验 `X-MoonBridge-Delegation`，参考拦截器位于 `examples/moonbridge-service-sdk/index.mjs`。`POST /api/v1/token/exchange` 同时支持简洁 JSON 合约与 RFC 8693 风格的 JSON/表单请求；撤销在下一次内省时立即生效。`mbd_` 委派令牌只能作为下游 audience 凭证，不得再次作为交换主体凭证，JSON 与表单二次交换均返回 `403 DELEGATION_CHAIN_DENIED`，防止链式 audience 跳转。

当权限内没有匹配能力时，大模型只能提议受限的 `moonbridge-tool/v1` DSL，不能执行 Shell、访问文件、安装依赖或调用任意 URL。真实有界只读沙箱执行通过后才能临时使用；达到调用频率阈值的工具必须经过独立人工审核才能进入共享工具池。创建人或授权管理员可停用工具；接口契约变化后必须重新沙箱验证，已归档工具还需再次独立审核。

`POST /mcp` 的 `tools/list` 与 `tools/call` 与内置能力共用同一份权限目录，已归档（`PROJECT_ACTIVE`）动态工具以 `tool_<uuid>` 名称出现在运行时目录中。每次列出和调用都会重新校验契约哈希、依赖接口只读状态、当前 scope 上限和闭合 `requestSchema`，因此授权撤销或契约漂移会把工具移出目录。工具调用复用既有 `dynamic.tool` 执行链路、用量统计和审计事件；生成、审核、停用和重新验证仍仅限控制台治理接口。

Genero SOAP 支持审核后的平面或有界嵌套条目、点路径部门校验、XML 转义和 MTOM 二进制附件，并限制附件大小、保留 SHA-256 证据。所有新增出站调用仍使用主分支已有的 DNS 钉扎与出站防护。报表统一使用下述报表中心，不再引入第二套报表模板接口。

## 报表中心与 Agent 报表能力

“报表中心”是已授权 Agent 的可视化消费层。管理员在 **任务编排 → Agent 管理 → 编辑 Agent** 中通过结构化编辑器配置报表能力：业务对象、来源接口、指标、维度、筛选、人员/部门归属字段、默认数据范围以及导出和调度开关。高级场景仍可编辑完整 JSON。

员工输入“统计我今年每月开了多少单，按客户排名”即可生成报表；默认模型负责生成 `ReportSpec`，服务端再次执行 Agent、指标、维度、字段、数据范围和 SQL/脚本白名单校验，模型不可用时回退到确定性规划。用户可保存个人模板，部门负责人可管理本部门模板，管理员可发布系统模板。系统模板必须显式授权，模板分享不会传递 Agent 或数据权限。

模板库同时提供“AI 生成”和“手动设计”两种入口。对话生成复用同一报表规划器，支持生成进度、停止、失败恢复、草案版本、真实数据预览、重新生成、编辑后应用和直接应用；模型请求失败时会明确标记规则兜底结果，旧草案不会因重新生成失败而丢失。

明细表字段由服务端模板规划器按授权字段目录选择并去重，实际值仍由来源接口返回，不由 AI 编造或用本地规则静默替换字段；业务对象、指标或权限不满足时会明确说明缺少的能力与处理负责人。

对话指令可控制整份 `ReportSpec`：新增、删除或替换指标，调整维度与筛选，联动修改 KPI、折线图、面积图、柱状图、饼图和明细表。模板也可追加多个不同指标和维度的视图，以及同比、环比分析卡片，不再局限于初始视图组合。

- 支持个人、部门、系统三级模板和版本记录。
- 支持 CSV、XLSX OpenXML 和中文 PDF；导出前重新校验权限。
- 定时和异常任务按接收人的当前 Binding 执行，支持站内通知、已读和退订。
- 数据集与导出文件按保留期进行物理清理。
- 运行记录、模板、导出和任务列表使用数据库筛选、计数与分页。

### 统一模板规划与服务端草案生命周期

- 对话生成与重新生成统一由服务端 `report_template_drafts` 和 Worker 任务执行，前端不再用本地正则二次改写模型生成的 `ReportSpec`。
- 模型上下文通过独立字段接收当前 `baseSpec` 和授权字段目录，用户文本与能力元数据严格分离；规则兜底也在后端执行并明确标记。
- 停止生成会持久化 `CANCELLED` 并取消关联任务与预览；Worker 在模型返回后再次检查取消状态，已取消任务不会继续创建预览运行。
- 直接应用由服务端核对预览为 `COMPLETED` 且核心 Spec 未变化，重复应用返回同一模板；同名有效模板会被拒绝，部分成功预览不能直接应用。
- 明细行只包含业务字段，KPI 与分组指标独立保存；多来源数据通过 `detailDatasets` 分来源展示并重新应用当前字段权限。
- CSV、XLSX、PDF 标签只切换真实文件预览，下载使用独立的格式选择和下载按钮；预览复用未过期文件并单独记录 `report.export.preview` 审计事件。
- 本地启动会引导固定版本 MoonBit 工具链并在当前构建目录生成 `build-manifest.json`，记录 Git 提交、源码内容摘要、Native 二进制哈希与前端资源哈希；跳过重编译（`MB_LOCAL_SKIP_BUILD=1`）必须同时满足提交、源码内容摘要和所有产物哈希一致（含未提交源码变更）。`/health` 同时暴露构建提交信息。XLSX 压缩包已纳入真实 ZIP 读取器校验。
- 报表测试默认要求隔离数据库，禁止无确认地写入日常 3210 演示库；GitHub Native 工作流已接入完整 `test:report:ci`。
- MinIO 对象存储真实接入报表导出：基础组件中启用 MinIO（填存储桶、Access Key ID、Secret Access Key，“测试连接”做真实 SigV4 签名的桶 HEAD 校验，不匿名放行 403）后，报表导出预览工具栏提供“存储位置”（自动优先对象存储 / 内置存储 / 指定 MinIO）。导出立即生成可用文件，Worker 后台异步转存 MinIO（自动建桶），仅在 PUT 成功且导出未过期时才清空数据库正文；下载与已归档预览在请求预检阶段按当前用户归属与来源权限复核后从 MinIO 读取并校验 SHA-256，非属主不触发对象读取；连续上传失败自动回退数据库副本保留内容，过期导出对象异步从 MinIO 删除。独立隔离验收：`npm run test:report:minio`（内置 Node `crypto` 独立验签的 Mock MinIO）。

- 知识库向量模型与向量库真实闭环：导入文档可选切分方式（智能混合/语义/固定长度）、向量模型（如 bge-m3 或本地向量）和向量库（内置 PostgreSQL、已配置 Qdrant 或自动优先）；Qdrant 自动按维度建集合、分批写入点位并提供真实向量检索，向量库异常时自动回退内置存储且文档仍可检索。显式选择的向量模型失败会明确报错（不静默换假向量），撤销文档立即不可检索并由 Worker 异步清理向量库点位。支持多向量模型文档并存检索与一键隔离验收 `npm run test:rag:vector`。


MoonBridge **不是任意 URL 执行器**。外部系统必须先注册接口并验证连接器契约。本地演示默认关闭写操作；生成预览不代表外部系统已经发生变更。

## 本地启动

### 已验证环境

- Windows x64 与 PowerShell 7
- Node.js 22.13 或更高版本，推荐 Node.js 24
- MoonBit 工具链
- PostgreSQL 17 服务端工具，包括 `initdb`、`pg_ctl` 和 `libpq`
- 用于原生编译的 MSVC x64 生成工具与 Windows SDK
- 可选：用于浏览器验收的 Chrome

启动器默认从 `%LOCALAPPDATA%\MoonBridge-dev\moon` 或 `PATH` 查找 MoonBit，从 `%LOCALAPPDATA%\MoonBridge-dev\pg\bin` 查找 PostgreSQL。安装位置不同时，请设置 `MOON_HOME` 和 `MB_LOCAL_PG_BIN`。

```powershell
git clone https://github.com/Wdj1-boop/MoonBridge.git
cd MoonBridge
npm ci
npm --prefix apps/console ci

# 可选：工具不在默认位置时设置
# $env:MOON_HOME = 'C:\path\to\moonbit'
# $env:MB_LOCAL_PG_BIN = 'C:\Program Files\PostgreSQL\17\bin'

npm start
```

也可以执行 `.\start.ps1` 或 `npm run dev`。首次启动会编译 Native API 与 Worker、构建控制台、初始化隔离 PostgreSQL 实例、执行全部迁移并写入合成演示数据。

打开 **http://127.0.0.1:3210/**。

| 账号 | 演示身份 | 密码 |
| --- | --- | --- |
| `admin` | 系统管理员 | `Demo@12345` |
| `sales` | 销售业务员 | `Demo@12345` |
| `finance` | 财务审批人员 | `Demo@12345` |

以上账号仅用于回环地址上的本地演示数据库。禁止将演示端口暴露到外部网络，也不得在生产环境复用这些凭据。

### 本地服务端口

| 端口 | 服务 |
| --- | --- |
| `3210` | React 控制台与 Native API |
| `3211` | Remote Worker |
| `3212` | 只读 T100 适配器 |
| `55439` | 隔离的本地 PostgreSQL 实例 |

本地监听地址均为 `127.0.0.1`。按 `Ctrl+C` 可停止应用进程，数据库会保留供下次启动使用。

## 五分钟演示流程

1. 使用 `admin` 登录，打开 **接入向导**，查看运行环境、基础信息、接口、认证和集成验证的就绪状态。
2. 打开 **模型服务**，添加 OpenAI 兼容 API 或 Ollama，拉取模型、测试连接并设置默认供应商。未配置外部模型时，系统可继续使用明确标识的本地确定性规划器。
3. 打开 **服务与接口**，按服务 → 模块 → 接口查看目录，检查请求 Schema、权限范围、响应映射和认证配置。
4. 在 **知识库** 导入文档，选择向量模型，预览切分结果并建立可检索的知识索引。
5. 在 **组织与授权** 检查角色、部门和人员授权。
6. 打开 **AI 助手**，输入：`查询客户 C-102 在 2026-11 的订单、出货和毛利`。合成演示数据应返回 **2 笔有效订单、1 笔出货、650.00 元已入账毛利**；供应商 `V-102` 同月有 1 笔采购。
7. 查看回答中的证据与执行详情。管理员开放模拟写入后，可创建客户备注变更预览，再使用其他审批账号处理；系统会拒绝发起人审批自己的变更。

## 模型配置

推荐通过控制台管理模型供应商。本地启动器也支持通过进程环境进行初始配置：

```powershell
$env:MB_MODEL_ENABLED = 'true'
$env:MB_MODEL_URL = 'https://model.example.com/v1/chat/completions'
$env:MB_MODEL_NAME = '<model-name>'
$env:MB_MODEL_TOKEN = '<api-key>'
npm start
```

远程模型地址必须使用 HTTPS，HTTP 仅允许用于回环开发环境。供应商表单在相应适配器支持时可填写服务根地址、`/v1` 或完整的 `/chat/completions` 地址。员工始终使用后端选择的默认模型，不会看到 API Key。

## 接入业务系统

每个允许 Agent 调用的接口应明确配置：

- 服务标识、基础地址、模块、接口名称、HTTP 方法和路径。
- 请求 JSON Schema、必填字段、响应映射和权限范围。
- 认证方式，以及需要时由用户授权的个人账号凭证。
- 只读或写入风险等级、预览/提交契约和验证状态。

Agent 根据任务内容和接口文档生成候选参数，服务端再次校验后，只执行当前有效权限范围内的接口。缺少 Schema、认证、权限或已验证契约时，系统会返回明确错误，而不是猜测请求并直接调用。

知识检索遵循相同边界：后端根据用户角色、部门和知识库权限自动选择检索范围，无权限的知识在检索前即被排除，也不会被发送给模型。

意图分类模型只生成候选 `IntentFrame`，服务端会校验意图类型、置信度、子任务数量和权限内能力，再决定直接回答、知识检索、业务接口、混合任务、多步骤编排或澄清。知识召回得分不再等同于可回答性：系统综合相关性、覆盖率、一致性、新鲜度、权限完整性和来源质量，证据不足或冲突时明确提示缺口。管理员可在“模型服务 → 意图与响应策略”调整阈值、限制最多 3 个子任务并运行确定性回归评测。

## 配置与秘密管理

生产配置以环境变量为主。完整项见 [`deploy/.env.example`](deploy/.env.example)，覆盖 PostgreSQL、OIDC、模型、Remote Worker、Vault、告警、OpenTelemetry、出站保护和审计设置。受支持的秘密可通过受保护的 `<NAME>_FILE` 文件挂载提供，也支持 Vault KV v2 与 Transit 引导配置。


禁止提交已填写的 `.env`、本机私有配置、数据库文件、API Key、密码、私钥或生产扫描结果。

## 验证命令

```powershell
# JavaScript 静态检查与共享权限向量检查
npm run check

# 一次性应用环境：构建、迁移、API、双 Worker 与浏览器验收
npm run test:local

# 委派、动态工具、SOAP/MTOM 与下游授权专项验收
npm run test:advanced

# 报表 API、浏览器与模型规划隔离验收
node apps/console/report-ci.mjs

# 迁移与 QA 回归入口
npm run test:console

# 迁移清单单元测试
npm test
```

`npm run test:local` 使用临时目录、动态端口和一次性 PostgreSQL 实例，不会修改日常 3210 演示数据库。无法自动发现 Chrome 时，请设置 `CHROME_PATH`。`report-ci` 默认通过用户级 `MoonBridge-dev/report-ci-build` 执行增量构建，不再仅凭旧产物是否存在就跳过构建；同机验收使用 `report-ci-build.lock` 串行保护共享产物，可通过 `MB_REPORT_BUILD_CACHE` 改写缓存位置。仅在调用方已确保原生程序和控制台均为当前源码构建时，才设置 `MB_LOCAL_SKIP_BUILD=1` 跳过构建。

手工构建 MoonBit 原生程序可执行：

```powershell
moon check --target native --deny-warn
moon test --target native kernel backend catalog connector apps/core-demo apps/audit-verify apps/backup-drill apps/connector-sdk apps/definition-migrate
moon build --release --target native apps/api apps/worker apps/audit-verify apps/backup-drill apps/connector-sdk apps/definition-migrate
npm --prefix apps/console run build
```

## 生产部署

根目录 `Dockerfile` 与 `deploy/Dockerfile` 提供 API、Worker、控制台、离线工具和 remote-worker 构建目标。生产 API 与 Worker 是原生可执行程序；Node.js 用于 Remote Worker 和构建工具，不作为 API 的运行时。

1. 阅读 [交付与运行手册](deploy/README.md) 和 [生产化加固指南](docs/operations.md)。
2. 根据 `deploy/.env.example` 创建受保护的环境文件，配置 PostgreSQL、HTTPS/OIDC、独立秘密、Remote Worker 和审计保留策略。
3. 启动前先校验 Compose 配置：

```powershell
docker compose --env-file deploy/.env -f deploy/compose.yaml config
docker compose --env-file deploy/.env -f deploy/compose.yaml up --build -d
```

每套部署应使用独立的企业身份域和隔离数据库。正式上线仍必须完成环境相关验收：OIDC 验证、租户隔离、KMS/Vault、PostgreSQL 高可用、分布式 Worker fencing、UNKNOWN 操作查证、独立审计归档、备份恢复演练、渗透测试和容量测试。代码中具备控制项，不等于外部集群或连接器已经通过生产验收。

## 项目结构

```text
apps/
  api/                 Native HTTP API 入口
  worker/              Native 后台 Worker 入口
  console/             React 控制台、本地启动器、迁移与验收测试
  remote-worker/       Node.js 远程扫描与只读 ERP 适配服务
  audit-verify/        离线审计归档校验
  backup-drill/        一次性备份恢复演练
  connector-sdk/       连接器契约校验
  definition-migrate/  定义迁移与兼容性检查
  core-demo/           MoonBit 内核小型演示
backend/               Native HTTP、AI、RAG、集成、IAM、安全与运维逻辑
kernel/                授权、执行状态机、审计、协议与安全内核
catalog/               能力目录与查询 DAG 校验
connector/             连接器脚手架与契约校验
migrations/            有序 PostgreSQL 数据库迁移
deploy/                Compose、容器、OpenAPI、备份与生产运行手册
docs/                  架构和设计参考资料
examples/              合成集成与 T100 示例
scripts/               源码与权限向量检查
```

## 文档与许可证

- [交付与运行手册](deploy/README.md)
- [OpenAPI 接口规范](deploy/openapi.yaml)
- [ERP 连接器契约](deploy/ERP.md)
- [架构与设计文档索引](docs/README.md)
- [发布验收矩阵](docs/release-checks.md)

基于 [Apache License 2.0](LICENSE) 开源。
