# MoonBridge Control

[English](README.md) | 中文

可真实运行的老系统能力接入、权限治理与多 Agent 协作控制台。仓库同时保留原有 MoonBit P0 确定性安全内核，并新增完整 Web P1 应用。

## 立即启动

要求 **Node.js 22.13+（推荐 24）**。默认使用 SQLite 和本地中间件，无需外部服务。

```powershell
cd MoonBridge
.\start.ps1 -WithTests
```

也可以使用：

```powershell
npm start
```

打开 **http://127.0.0.1:3210**。

| 演示身份 | 用户名 | 密码 | 用途 |
|---|---|---|---|
| 系统管理员 | `admin` | `Demo@12345` | 权限、接口、Agent 和中间件配置 |
| 客户运营 | `sales` | `Demo@12345` | 本部门业务与 Agent 协作 |
| 财务结算 | `finance` | `Demo@12345` | 跨部门权限隔离验证 |

> 当前是 P1 全栈演示与二次开发基线，不是生产 GA。公开部署前请关闭 demoMode、替换默认身份并完成生产部署安全检查。

## 可直接演示的能力

- **真实业务闭环**：客户/资产信息新增、查询、修改、软删除、乐观版本、幂等写入和审计。
- **权限可视化**：部门、人员、Agent 独立授权，实时权限求值器，行级数据范围。
- **Agent 严格访问控制**：`effective = user ∩ agent ∩ row scope`，Agent 不继承用户部门权限。
- **多 Agent 协作**：注册表、DAG、共享状态、工具调用、取消、结果汇总和证据下载。
- **老系统连接器**：内部 Repository 或受 allowlist 约束的 HTTP API，权限头下推与响应行级复核。
- **配置化中间件**：数据库、Redis、向量模型、Qdrant、MinIO、RabbitMQ、Nacos 的 provider、校验、初始化、回退与健康状态。
- **接口编辑与迁移**：可修改接口契约、启停状态、连接器以及所属服务和模块，能力编码保持不变，避免权限和 Agent 引用失效。
- **服务-模块-接口三级治理**：接口按所属服务和模块分类，提供服务树、模块筛选、服务/模块管理及导入目标分支选择；全部服务仅按服务分组，指定服务再按模块分组。
- **服务/模块双范围导入**：按服务导入可创建新服务并自动分模块，按模块导入可选择目标分支并勾选任意数量的接口，导入后跳转到真实目标分支。
- **多格式接口导入**：支持 OpenAPI/Swagger（JSON、YAML）、Postman、Apifox、Markdown、HTML 和 Word，提供解析预览、缺失类型补齐、重复策略和事务导入。
- **多模型供应商管理**：支持 OpenAI 兼容 API、Ollama、DeepSeek、Qwen、豆包和 Azure OpenAI，提供密钥加密、连接测试、模型发现、默认切换和 Agent 按供应商绑定模型。生产必须设置 MODEL_CONFIG_ENCRYPTION_KEY。
- **知识导入与 RAG**：支持 TXT、Markdown、HTML、DOCX、PDF、JSON、CSV；预览固定长度或基于向量的语义切分；后台执行向量化并校验模型与维度；写入 SQLite/Qdrant；通过独立精排或明确降级排序返回引用。
- **AI 会话与记忆**：通过统一运行链与 Agent 对话，查看检索证据和上下文快照；长会话自动压缩且原始消息不可变；重复实体进入带权限范围与 TTL 的记忆对象并在后续复用。
- **工具生命周期治理**：接口型临时工具注册、按版本统计使用量、按配置阈值触发审批、管理员通过后升级为项目工具，并保留停用、废弃和升级记录。
- **基础信息驱动**：管理员可维护业务类型、风险等级、接口动作、HTTP 方法、业务状态、Agent 角色、权限范围及运行标签；各页面下拉选项统一读取。
- **统一组合筛选**：业务、权限、Agent、任务、接口、中间件和审计均支持关键词/类型/状态筛选、结果计数与一键重置。
- **成品管理台**：响应式页面、原生可访问弹窗、键盘焦点、加载/错误反馈、移动端布局。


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

默认配置：[`config/app.json`](config/app.json)。初始化数据：[`config/bootstrap.json`](config/bootstrap.json)。外部组件示例：[`config/app.external.example.json`](config/app.external.example.json)。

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
npm start
```

外部驱动按需安装：

```powershell
npm install pg mysql2 redis minio amqplib
```

配置支持 `extends`、`${ENV_NAME:-default}`、校验、初始化、异常回退和统一关闭。页面只返回脱敏配置。

## 验证

```powershell
npm run check          # 前后端 JavaScript 语法
npm test               # 9 组真实 API / 权限 / 多 Agent 集成测试
npm run test:browser   # 需服务已启动且本机安装 Chrome
```

原有 MoonBit 内核：

```powershell
.\start.ps1 -Mode core -Target wasm -WithTests
# 或 moon test --target js / wasm / wasm-gc
```

## 生产边界

默认绑定 `127.0.0.1`，开启演示登录，使用本地 worker。正式开放用户前必须完成 OIDC、多租户隔离、KMS、Postgres 高可用、分布式 worker fencing、UNKNOWN 对账、审计保留、渗透测试、备份恢复和容量验收。外部 provider 的代码入口不等于外部集群已经通过部署验收。
