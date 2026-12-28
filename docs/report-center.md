# MoonBridge Agent 报表中心与模板体系设计方案

> 文档状态：实施候选方案
> 适用版本：当前单一 MoonBridge 应用
> 技术底座：MoonBit Native API/Worker、React、PostgreSQL
> 核心原则：管理员创建 Agent，组织授权决定可用范围，领导仅向下委派自己已拥有的 Agent，报表引擎不得绕过 Agent 和权限体系直接访问接口。

---

## 1. 文档目的

当前 MoonBridge 已具备 AI 会话、意图识别、权限内 RAG、接口编排、多 Agent 执行、组织授权、写操作预检、审批和审计证据等能力，但业务用户缺少正式的数据分析与报表消费入口。

本方案新增独立导航“报表中心”，使用户可以：

1. 用一句自然语言描述希望查看的报表。
2. 由 AI 在当前用户权限范围内选择 Agent 并获取数据。
3. 在页面中生成 KPI、趋势图、排名图和明细表。
4. 保存生成结果，持续刷新数据。
5. 选择已有报表模板，或新增、修改、复制、删除自己的模板。
6. 在权限允许时使用部门模板和系统模板。
7. 查看数据来源、统计口径、生成时间、执行状态和证据。
8. 按当前权限导出报表，而不是沿用过期权限或模板创建人的权限。

本方案同时修正“业务语义”和“角色工作包”的产品位置：

- 业务语义是管理员创建的 Agent 的能力描述，不另起一套脱离 Agent 的语义平台。
- 角色工作包是管理员可配置、可授权的 Agent 模板，不是平台绕过组织权限统一提供的固定能力。
- 主动报表和异常处理只能复用现有 Agent 与组织授权，不得形成新的越权通道。

---

## 2. 产品主线与不可变约束

### 2.1 产品主线

```text
管理员创建具有业务能力的 Agent
        │
        ▼
管理员为 Agent 配置接口、业务语义、指标和权限
        │
        ▼
组织授权决定员工可使用的 Agent
        │
        ▼
领导仅将自己已经拥有的特定 Agent 委派给下级
        │
        ▼
员工通过 AI 会话或报表中心使用已授权 Agent
        │
        ▼
AI 生成报表定义，Agent 返回权限内数据
        │
        ▼
报表中心展示、保存、复用、导出并留存证据
```

### 2.2 不可变约束

1. 报表引擎不得绕过 Agent 直接调用 ERP、CRM 或其他底层接口。
2. 报表模板只描述分析方式，不传递 Agent 权限或数据权限。
3. AI 不得自行扩大用户、部门、领导或 Agent 的权限。
4. “我的数据”必须由服务端根据当前身份过滤，不能依赖模型承诺。
5. 领导只能委派自己已经拥有且允许继续委派的 Agent。
6. 用户只能通过报表看到当前有效权限内的数据和字段。
7. 模型不得生成 SQL、任意 URL、HTML、JavaScript 或未登记的执行表达式。
8. 历史报表必须保留当时模板、权限、指标口径和执行版本。
9. 无权限时提示用户联系对应部门负责人，不引导普通用户修改模型、接口或系统配置。
10. 写操作仍沿用预检、独立审批和受控提交流程，报表中心不得成为写入捷径。

---

## 3. 建设目标与非目标

### 3.1 建设目标

- 为业务用户提供正式、可复用、可验证的报表工作台。
- 将 Agent 从“任务执行能力”扩展为“权限内数据与分析能力”。
- 降低用户制作日常经营报表的门槛。
- 提高模板复用率、报表生成成功率和业务结果一致性。
- 保持组织授权、数据权限、审计证据和历史可追溯性。

### 3.2 第一阶段非目标

- 不建设独立 BI 产品或任意 SQL 编辑器。
- 不支持用户上传任意数据集后直接查询生产数据。
- 不允许普通用户选择底层接口、模型、知识库或连接参数。
- 不建设脱离 Agent 的全企业指标治理中心。
- 不由平台替管理员自动创建并授予所有用户一套固定 Agent。
- 不在第一阶段实现复杂数据透视、自由公式编辑和大型图表市场。
- 不让 AI 直接返回 HTML 或图表脚本作为页面执行内容。

---

## 4. 用户角色与权限边界

### 4.1 系统管理员

可以：

- 创建和配置任意业务 Agent。
- 配置 Agent 的报表语义、指标、维度和筛选能力。
- 创建、修改和发布系统报表模板。
- 调整 Agent 与模板的授权范围。
- 查看系统范围内的生成记录和执行证据。

限制：

- 所有生成和导出仍记录身份、权限快照和证据。
- 不因为管理员身份省略数据正确性校验。

### 4.2 部门负责人

可以：

- 使用本人已获授权的 Agent。
- 将本人已拥有且允许继续委派的 Agent 授予本部门下级。
- 创建和管理本部门报表模板。
- 查看本部门模板的使用情况。
- 在本人数据权限允许时查看本部门或下级数据。

不可以：

- 委派本人没有的 Agent。
- 修改其他部门或管理员权限。
- 通过部门模板扩大下级的数据范围。
- 查看未授权的其他部门数据。

### 4.3 普通员工

可以：

- 使用本人获得授权的 Agent。
- 生成和保存个人报表。
- 创建、修改、复制和删除个人模板。
- 使用有权限的部门模板和系统模板。
- 将部门或系统模板复制为个人模板。
- 查看本人模板生成记录。

默认限制：

- 默认只能查看本人数据。
- 不能修改其他用户的个人模板。
- 不能直接发布部门模板，只能提交发布申请；审核通过后模板归属本部门，仅部门负责人、管理员或显式授权用户可以编辑、停用、归档、删除和管理授权。
- 不能通过修改页面参数、ReportSpec 或导出请求绕过权限。

### 4.4 权限判定公式

每次生成、刷新、查看数据集和导出时重新计算：

```text
有效报表权限 =
当前用户权限
∩ 当前部门权限
∩ 领导委派权限
∩ Agent 自身权限
∩ Agent 报表使用权限
∩ 指标与字段权限
∩ 记录/行级数据权限
∩ 当前有效策略版本
```

任何一项无法确认时默认拒绝。

---

## 5. 报表中心信息架构

导航栏新增独立入口：**报表中心**。

入口仅负责页面可见性，不代表数据授权。后端仍对每个接口独立校验。

报表中心包含四个标签：

1. 报表工作台
2. 我的报表
3. 模板管理
4. 生成与导出记录

### 5.1 报表工作台

#### 页面布局

```text
┌──────────────────────────────────────────────────────────────────┐
│ 报表中心                              新建报表  新建模板  导出   │
├───────────────┬──────────────────────────────────┬───────────────┤
│ 模板栏         │ 报表需求区                        │ 配置栏         │
│               │                                  │               │
│ 我的模板       │ “统计我今年每月开了多少单，        │ 指标           │
│ 部门模板       │  按客户排名，并展示月度趋势”       │ 维度           │
│ 系统模板       │                                  │ 筛选条件       │
│               │ [生成报表]                        │ 图表类型       │
│ 搜索模板       ├──────────────────────────────────┤ 数据范围       │
│ 类型筛选       │ KPI：订单量 / 金额 / 毛利          │               │
│               │                                  │               │
│               │ 趋势图 / 排名图 / 明细表            │               │
│               │                                  │               │
│               │ 来源 Agent / 口径 / 时间 / 证据     │               │
└───────────────┴──────────────────────────────────┴───────────────┘
```

#### 核心交互

- 自然语言生成报表。
- 选择模板生成报表。
- 修改指标、维度、筛选和图表类型。
- 查看空结果、部分成功、权限不足和失败原因。
- 查看明细、数据来源和执行证据。
- 保存为我的报表。
- 另存为个人模板。
- 复制当前配置形成新版本。
- 导出当前结果。

配置栏只展示当前用户可用的选项，不暴露无权限 Agent 和指标。

### 5.2 我的报表

保存用户收藏或持续使用的报表实例。

支持：

- 名称、业务类型、创建时间和状态筛选。
- 固定分页。
- 刷新最新数据。
- 查看历史生成记录。
- 修改筛选条件。
- 另存为模板。
- 删除本人报表。
- 导出当前数据。

报表实例与模板必须区分：

- **报表实例**：某次生成结果或可持续刷新的数据视图。
- **报表模板**：可重复使用的指标、维度、筛选、Agent 绑定和展示定义。

### 5.3 模板管理

模板分为：

| 类型 | 创建人 | 默认可见范围 | 发布规则 |
|---|---|---|---|
| 个人模板 | 普通用户或负责人 | 仅创建者 | 创建即可使用 |
| 部门模板 | 有权限的部门负责人 | 本部门获授权用户 | 负责人发布 |
| 系统模板 | 系统管理员 | 按授权范围 | 管理员发布 |
| 待审模板 | 普通员工提交 | 创建者与审核者 | 审核通过后转为部门模板 |

支持操作：

- 新建个人模板。
- 修改、复制、删除自己的模板。
- 使用部门或系统模板。
- 复制部门/系统模板为个人模板。
- 提交部门发布申请。
- 查看模板版本和变更记录。

### 5.4 生成与导出记录

展示：

- 报表名称和模板版本。
- 当前状态。
- 使用的 Agent。
- 数据范围摘要。
- 生成时间、完成时间和耗时。
- 导出文件和过期时间。
- 失败原因和下一步建议。
- 执行证据入口。

第一阶段不强制加入定时订阅，后续可在同一记录体系上扩展。

---

## 6. Agent 报表能力描述

管理员创建或编辑 Agent 时，可增加 `reportCapability` 配置。

### 6.1 配置内容

| 配置 | 说明 | 示例 |
|---|---|---|
| `enabled` | 是否允许用于报表 | true |
| `entities` | 可分析的业务对象 | 订单、客户、出货单 |
| `metrics` | 可提供的指标 | 订单数量、订单金额、毛利 |
| `dimensions` | 可分析维度 | 月份、客户、员工 |
| `filters` | 可筛选字段 | 时间、状态、客户 |
| `defaultDataScope` | 默认数据范围 | 本人 |
| `allowedDataScopes` | 可申请的数据范围 | 本人、本人及下级、本部门 |
| `exportAllowed` | 是否允许导出 | true |
| `scheduleAllowed` | 是否允许后续定时任务 | false |
| `sourceExecution` | 数据执行能力引用 | 已登记 Agent 能力 |

### 6.2 指标描述

每个指标至少包含：

- `code`：稳定标识。
- `label`：用户可读名称。
- `description`：业务含义。
- `unit`：笔、元、百分比等。
- `currency`：可选币种。
- `timeField`：统计时间字段。
- `formulaVersion`：指标口径版本。
- `aggregation`：COUNT、SUM、AVG、MAX、MIN、DISTINCT_COUNT。
- `sourceAgentCapability`：指标来源能力。
- `permissionScope`：指标权限。
- `exportable`：是否允许导出。

第一阶段不开放用户自定义公式。指标口径由管理员或有权限的业务负责人配置，避免用户通过自由公式绕过权限。

### 6.3 维度描述

每个维度至少包含：

- `code`
- `label`
- `dataType`
- `allowedValuesSource`：可选，来源说明文本（最长 200 字符）或允许值字符串数组（最多 100 项、每项非空且最长 120 字符）
- `permissionScope`
- `defaultSort`
- `groupable`
- `drilldownAllowed`

`groupable: false` 的维度不能作为分组轴：ReportSpec 解析会以 `422 REPORT_DIMENSION_NOT_GROUPABLE` 拒绝，规则与模型规划器也不会把它选入 `dimensions` 或趋势、排行图轴；它仍可作为明细表字段使用。能力筛选声明的 `operators` 同时约束规则规划器生成的时间范围（`BETWEEN`）、客户/供应商（`EQ`）与状态（`IN`）筛选，未声明对应运算符时规划器不生成该筛选。

---

## 7. 自然语言生成报表流程

以用户输入为例：

> “看一下我今年每个月开了多少单，按客户排名，展示趋势图和明细表。”

### 7.1 意图识别

新增意图类型：

- `REPORT_GENERATE`
- `REPORT_TEMPLATE_CREATE`
- `REPORT_TEMPLATE_EDIT`
- `REPORT_EXPORT`
- `REPORT_DATA_DRILLDOWN`

生成结构化报表意图：

- 业务对象：订单。
- 指标：订单数量。
- 时间：本年度，按月分组。
- 维度：月份、客户。
- 展示：趋势图、客户排名、明细表。
- 数据主体：当前用户。

### 7.2 Agent 匹配

后端使用当前有效权限筛选 Agent：

1. 当前用户是否拥有该 Agent。
2. 是否允许用于报表。
3. 是否包含订单实体。
4. 是否提供订单数量指标。
5. 是否支持月份和客户维度。
6. 是否满足当前数据范围。

匹配结果：

- 唯一匹配：继续生成。
- 多个匹配：按业务适配度、管理员优先级和权限范围选择，必要时提出一个澄清问题。
- 无匹配：提示缺少对应 Agent，并建议联系部门负责人。
- 有 Agent 但缺少指标：明确缺少哪项报表能力，不返回空数据冒充成功。

### 7.3 数据范围强制解析

“我”必须由服务端解析：

```json
{
  "subjectType": "EMPLOYEE",
  "subjectId": "{{currentUser}}",
  "department": "{{currentDepartment}}",
  "rowPolicy": "CURRENT_USER_ONLY"
}
```

禁止模型将该范围改为其他员工。

当用户询问“本部门”或“我的下级”时：

- 服务端重新检查部门数据权限。
- 领导只能使用已授权的下级人员集合。
- 无权限时拒绝扩大范围，并说明当前可用范围。

### 7.4 Agent 执行

报表执行器调用现有 Agent 执行门面，复用：

- Agent 注册与权限。
- 接口契约与 JSON Schema。
- 查询 DAG 和多步骤执行。
- 连接器和认证。
- 出站保护。
- 执行证据和错误语义。

报表模块不得直接拼接底层接口请求。

### 7.5 数据规范化

Agent 输出转换为 `ReportDataset`：

- 统一字段名和类型。
- 指标单位和币种。
- 维度值。
- 明细数据。
- 数据时间。
- 来源执行编号。
- 空结果与部分错误。
- 数据权限摘要。

### 7.6 ReportSpec 生成与校验

AI 可以建议 ReportSpec，但服务端必须检查：

- Agent 是否有效且获授权。
- 指标和维度是否属于 Agent 报表能力。
- 筛选字段是否允许。
- 数据范围是否合法。
- 图表类型是否受支持。
- 数据量是否超过限制。
- 是否包含 SQL、URL、HTML、脚本或未知表达式。

校验失败不得执行。

### 7.7 页面渲染

示例结果：

- 本年度开单总量 KPI。
- 月度开单趋势折线图。
- 客户开单量排名柱状图。
- 订单明细表。
- 数据来源、筛选条件、统计口径、生成时间和证据编号。

用户可保存为“我的月度开单分析”个人模板。

---

## 8. ReportSpec 逻辑结构

以下为逻辑示例，不代表允许客户端任意提交执行：

```json
{
  "schemaVersion": "moonbridge.report/v1",
  "name": "我的月度开单分析",
  "agentBindings": [
    {
      "agentId": "sales-order-analysis",
      "capability": "order.report",
      "version": 3
    }
  ],
  "dataScope": {
    "type": "CURRENT_USER"
  },
  "filters": [
    {
      "field": "orderedAt",
      "operator": "BETWEEN",
      "value": ["{{currentYearStart}}", "{{currentYearEnd}}"]
    }
  ],
  "metrics": [
    {
      "code": "order_count",
      "aggregation": "COUNT"
    }
  ],
  "dimensions": ["order_month", "customer"],
  "visualizations": [
    {
      "type": "KPI",
      "metrics": ["order_count"]
    },
    {
      "type": "LINE",
      "x": "order_month",
      "y": ["order_count"]
    },
    {
      "type": "BAR",
      "x": "customer",
      "y": ["order_count"],
      "limit": 10
    },
    {
      "type": "TABLE",
      "columns": ["orderId", "customer", "orderedAt", "order_count"]
    }
  ]
}
```

### 8.1 禁止内容

ReportSpec 不得包含：

- SQL 或数据库连接信息。
- 原始 API 地址。
- JavaScript、HTML、CSS 或事件处理器。
- 任意文件路径。
- 未登记的函数或表达式。
- 未授权 Agent、指标、字段或数据范围。
- 由客户端指定的权限快照。

---

## 9. 报表模板数据模型

### 9.1 `bridge.report_templates`

| 字段 | 说明 |
|---|---|
| `id` | UUID 主键 |
| `name` | 模板名称 |
| `description` | 使用说明 |
| `owner_type` | PERSONAL、DEPARTMENT、SYSTEM |
| `owner_id` | 个人或部门所有者 |
| `department` | 所属部门 |
| `spec` | ReportSpec |
| `status` | DRAFT、PENDING_REVIEW、ACTIVE、DISABLED、ARCHIVED |
| `version` | 模板版本 |
| `rev` | 乐观锁版本 |
| `created_by` | 创建人 |
| `reviewed_by` | 审核人，可为空 |
| `created_at` | 创建时间 |
| `updated_at` | 更新时间 |

历史 `ReportRun` 保存模板版本和完整 Spec 快照，模板后续修改不得改变历史结果。

### 9.2 `bridge.report_runs`

| 字段 | 说明 |
|---|---|
| `id` | UUID 主键 |
| `template_id` | 可为空，AI 临时生成时为空 |
| `template_version` | 模板版本 |
| `requested_by` | 当前用户 |
| `department` | 当前部门 |
| `question` | 原始自然语言，可为空 |
| `resolved_spec` | 服务端校验后的 Spec |
| `data_scope_snapshot` | 数据范围快照 |
| `policy_snapshot` | 权限版本快照 |
| `agent_execution_ids` | Agent 执行编号集合 |
| `dataset_id` | 数据集引用 |
| `state` | 生成状态 |
| `error_code` | 稳定错误码 |
| `created_at` | 创建时间 |
| `completed_at` | 完成时间 |

### 9.3 `bridge.report_datasets`

| 字段 | 说明 |
|---|---|
| `id` | UUID 主键 |
| `schema` | 字段和类型定义 |
| `rows` | 受控结果集或受控存储引用 |
| `total_rows` | 总行数 |
| `unit_metadata` | 单位、币种和口径 |
| `source_executions` | 来源 Agent 执行信息 |
| `data_as_of` | 数据截止时间 |
| `sensitivity` | 数据密级 |
| `expires_at` | 数据集过期时间 |
| `created_at` | 创建时间 |

### 9.4 `bridge.report_template_grants`

仅控制模板本身的查看、使用、复制、编辑和发布，不授予 Agent 或数据权限。

| 字段 | 说明 |
|---|---|
| `template_id` | 模板引用 |
| `subject_type` | USER、ROLE、DEPARTMENT |
| `subject_id` | 授权对象 |
| `department` | 部门范围 |
| `actions` | VIEW、USE、COPY、EDIT、PUBLISH |
| `granted_by` | 授权人 |
| `created_at` | 创建时间 |

Agent 和数据权限继续复用现有 Binding、OrgAssignment、Agent scopes、行列权限和显式拒绝，不建立第二套数据授权体系。

### 9.5 `bridge.report_exports`

保存：

- 导出人和部门。
- 对应的 ReportRun。
- 导出时权限快照。
- 文件类型。
- 文件状态。
- 文件引用。
- 行数。
- 过期时间。
- 错误码。

---

## 10. 动态变量与服务端解析

模板支持受控变量：

| 变量 | 服务端含义 |
|---|---|
| `{{currentUser}}` | 当前自然人 |
| `{{currentDepartment}}` | 当前有效部门 |
| `{{authorizedSubordinates}}` | 当前负责人获授权的下级集合 |
| `{{currentYear}}` | 当前年度 |
| `{{currentYearStart}}` | 当前年度开始时间 |
| `{{currentYearEnd}}` | 当前年度结束时间（下一年度起始，供 `BETWEEN` 上界使用） |
| `{{currentMonth}}` | 当前月份（`YYYY-MM`） |
| `{{currentDate}}` | 当前日期（`YYYY-MM-DD`） |
| `{{currentMonthStart}}` / `{{currentMonthEnd}}` | 当前自然月起始与结束边界（结束边界为下月起始，供 `BETWEEN` 上界使用） |
| `{{nextMonthStart}}` | 下月起始时间 |
| `{{previousMonthStart}}` | 上月起始时间（与 `{{currentMonthStart}}` 组成上月 `BETWEEN` 范围） |
| `{{previousYearStart}}` / `{{previousYearEnd}}` | 上一年度起止边界（结束边界为今年起始） |

规则：

- 变量只能由服务端解析；白名单校验、模型规划器提示词与变量解析器使用同一变量清单，未列入白名单的变量在校验阶段拒绝。
- 客户端不能直接提交解析后的人员集合来改变权限。
- 数据集缓存键必须包含用户、部门、权限版本和变量解析结果。
- 部门或下级关系变化后，旧缓存立即失效。

---

## 11. 后端模块划分

### 11.1 新增模块

| 模块 | 职责 |
|---|---|
| `backend/report.mbt` | 报表生成、执行、查询和状态管理 |
| `backend/report_spec.mbt` | ReportSpec 解析、白名单校验和版本兼容 |
| `backend/report_template.mbt` | 模板 CRUD、复制、发布和授权 |
| `backend/report_planner.mbt` | 报表意图与 Agent 匹配，不直接执行接口 |
| `backend/report_dataset.mbt` | Agent 结果规范化、分页和数据集过期 |
| `backend/report_export.mbt` | 导出、二次权限校验和文件过期 |
| `backend/report_view.mbt` | 返回面向页面的安全报表视图 |
| 迁移版本 046（`migrations/baseline_bundle.sql`） | 报表相关表、索引和权限 |

### 11.2 修改模块

| 模块 | 修改内容 |
|---|---|
| `backend/assistant_intent.mbt` | 增加报表意图和响应路由 |
| `backend/routes.mbt` | 增加报表读写路由 |
| `backend/server.mbt` | 增加异步报表生成特殊路由 |
| `backend/integration.mbt` | 提供仅通过 Agent 的报表执行门面 |
| `backend/org_middleware.mbt` | 复用并补充模板范围校验，不复制数据权限 |
| `apps/console/navigation.ts` | 增加报表中心入口和权限控制 |
| `apps/console/main.tsx` | 接入报表中心，不增加员工技术配置负担 |

### 11.3 前端新增模块

| 文件 | 职责 |
|---|---|
| `apps/console/ReportCenter.tsx` | 页面标签和整体布局 |
| `apps/console/ReportDesigner.tsx` | 自然语言与可视化配置 |
| `apps/console/ReportViewer.tsx` | KPI、图表、表格和证据展示 |
| `apps/console/ReportTemplateList.tsx` | 模板筛选、复制、编辑和发布 |
| `apps/console/ReportHistory.tsx` | 生成与导出记录 |
| `apps/console/report.ts` | 类型、状态映射和 API 模型 |
| `apps/console/report.css` | 报表布局和响应式样式 |

第一阶段图表优先使用可访问的原生 SVG/React 组件，覆盖 KPI、表格、柱状图和折线图，避免为简单图表额外引入大型依赖。

---

## 12. 接口设计

所有写操作沿用现有 `Idempotency-Key` 约定；修改模板、模板授权增删、保存报表与定时/异常任务的更新/删除均使用 `If-Match` 防止并发覆盖（缺少版本头返回 `428 IF_MATCH_REQUIRED`，版本不一致返回 `412 REVISION_CHANGED`，创建新报表、新任务或新模板无需版本头）。模板授权增删与模板内容/状态修改共享模板 `rev`，授权写入成功时 `rev` 递增；删除操作在同一事务内锁定目标行并核对版本、权限与引用关系后执行。

### 12.1 报表能力目录

`GET /api/v1/reports/catalog`

返回当前用户可用的：

- Agent 报表能力。
- 指标和维度。
- 筛选字段。
- 数据范围。
- 图表类型。
- 模板列表摘要。

不返回无权限 Agent 和底层秘密。

### 12.2 自然语言生成

`POST /api/v1/reports/assistant:generate`

请求：

```json
{
  "question": "统计我今年每月开了多少单，按客户排名",
  "templateId": "",
  "conversationId": ""
}
```

处理：

- 分析意图。
- 匹配 Agent。
- 生成并校验 ReportSpec。
- 创建 ReportRun。
- 返回异步执行标识。

响应：`202`，包含 `runId`、初始状态和权限内报表摘要。

### 12.3 模板预览与执行

`POST /api/v1/reports/preview`

用于模板或调整后的 Spec 预览。服务端重新校验，不信任客户端权限字段。

`POST /api/v1/reports/runs`

用于按模板生成正式报表。返回 `202`，不得通过重复点击生成重复执行。

### 12.4 查询执行结果

`GET /api/v1/reports/runs/{id}`

返回状态、ReportSpec、分页数据集、错误和证据。

`GET /api/v1/reports/runs/{id}/dataset?page=1&pageSize=100`

数据集分页必须固定窗口大小，禁止一次返回无界数据。

### 12.5 模板管理

- `GET /api/v1/report-templates`
- `GET /api/v1/report-templates/{id}`
- `POST /api/v1/report-templates/save`
- `POST /api/v1/report-templates/delete`
- `POST /api/v1/report-templates/copy`
- `POST /api/v1/report-templates/publish`
- `POST /api/v1/report-templates/review`

### 12.6 我的报表

- `GET /api/v1/reports`
- `POST /api/v1/reports/save`
- `POST /api/v1/reports/delete`
- `POST /api/v1/reports/refresh`

### 12.7 导出

`POST /api/v1/reports/runs/{id}/export`

导出时重新计算权限，不复用模板创建者权限。

`GET /api/v1/report-exports/{id}`

查询导出状态和受控下载地址。

---

## 13. 状态模型

### 13.1 报表生成状态

```text
DRAFT
  → VALIDATING
  → QUEUED
  → RUNNING
  → COMPLETED
```

分支状态：

- `NEEDS_INPUT`：缺少时间、指标或唯一 Agent 等关键条件。
- `PARTIAL`：部分 Agent 成功，页面明确展示缺失部分。
- `PERMISSION_DENIED`：无 Agent、指标或数据权限。
- `FAILED`：执行失败，保留稳定错误码。
- `EXPIRED`：数据集已过期，可重新生成。
- `CANCELLED`：用户或管理员取消，不继续执行。

取消与完成并发时只有处于可取消状态（`QUEUED`/`RUNNING`/`DRAFT`/`VALIDATING`）的运行会被写入 `CANCELLED`；Worker 执行期的终态失败迁移与 `report.run.permission_denied`/`report.run.failed` 审计事件在同一事务内提交，成功完成的 `report.run.complete` 事件与数据集写入、`COMPLETED`/`PARTIAL` 终态写回在同一事务内提交，任一步失败整体回滚，不会留下“运行已完成/失败但审计事件缺失”的半成品，跳过完成事件仅作最佳努力记录而不影响关联任务状态，迟到的取消请求对已完成或已进入其他终态的运行返回 `409 REPORT_RUN_STATE_CONFLICT` 且不覆盖终态与数据集；按运行路径与在请求体中传运行编号的两种取消入口（`POST /api/v1/reports/runs/{id}/cancel` 与 `POST /api/v1/reports/cancel`）行为一致：请求事务开启前均先只读解析身份并对调用人自己的运行同步关联任务终态，且取消语句自身带有关联任务非终态守卫，任务已失效/过期/取消/失败时不会把运行改写为 `CANCELLED`；运行详情、数据集分页、下钻、运行对比与导出创建在确认调用人归属后同步任务取消/失效/失败状态，且同步仅作用于活动运行，避免陈旧任务行降级已完成结果。同步成功后重新读取运行行，详情响应与证据区的 `state`/`errorCode`/`errorMessage`/`completedAt` 均反映同步后的持久化终态，而非同步前的排队快照；数据集分页、下钻、对比或导出遇到已同步的终态或过期运行时就绪校验以持久化原因为准，分别返回 `409 REPORT_EXECUTION_FAILED`/`REPORT_CANCELLED`/`REPORT_PERMISSION_CHANGED`/`REPORT_EXPIRED`，非所有者读取不会触发跨用户状态写入（请求事务前的终态同步同样先做只读身份解析，仅当调用人即该运行请求人且同部门时才持久化；列表批量同步只更新调用人自己的运行，审计员读取他人运行只返回持久化快照）；运行对比的 `baseRunId` 基准运行与当前运行共用同一事务前已提交同步目标集合，对比因基准运行未就绪或过期返回 409 时基准运行的任务终态与过期状态仍被保留，不再随请求事务回滚。报表运行列表（`GET /api/v1/reports/runs`）与保存报表列表（`GET /api/v1/reports`）的 `lastRun` 摘要同样在查询前对调用人自己名下的活动运行批量同步关联任务终态，避免任务已失败、取消或失效时列表仍停留在排队快照直到进入详情或导出。此外，运行列表（`GET /api/v1/reports/runs`）与保存报表列表的 `lastRun` 摘要的状态按“最新数据集已过期即有效 `EXPIRED`”计算并筛选运行状态，分页计数与返回项、运行详情和导出列表口径一致，维护清理前不再显示陈旧的 `COMPLETED`/`PARTIAL` 状态或因筛选 `EXPIRED` 漏掉已过期运行。对 `QUEUED`/`RUNNING` 运行，有效状态还会投影关联任务的终态（`INVALIDATED`/`EXPIRED`→`PERMISSION_DENIED`、`CANCELLED`→`CANCELLED`、`FAILED`→`FAILED`）：运行列表、状态筛选与管理员质量指标直接按该有效状态只读统计；保存报表 `lastRun` 摘要在所有者批量终态同步后得到同一终态；审计员读取他人运行详情时通过只读投影得到相同的终态、稳定错误码与中文错误消息而不写入他人行。

### 13.2 模板状态

- `DRAFT`：草稿。
- `PENDING_REVIEW`：等待部门负责人审核。
- `ACTIVE`：可使用。
- `DISABLED`：停用但保留历史。
- `ARCHIVED`：归档，不再允许新生成。

仅 `ACTIVE` 模板可用于生成、预览、保存报告与复制；显式模板授权和管理员身份不免除该状态门禁。模板状态转换受显式状态机约束：`DRAFT`/`DISABLED`/`PENDING_REVIEW` 可发布为 `ACTIVE`，`ACTIVE` 可停用为 `DISABLED`；`ARCHIVED` 为终态，不可重新启用、发布、停用或再次归档；`PENDING_REVIEW` 不得直接启用绕过审核，非法转换返回 `409 REPORT_TEMPLATE_STATE_CONFLICT`。定时任务在每次触发前同样校验绑定模板当前状态，模板停用、归档、待审核或缺失时记录 skipped 事件且不生成新运行。定时任务保存时冻结当时的模板版本、名称与 `spec` 快照（迁移 `050`），触发时以该快照生成运行元数据，不再把旧 `spec` 与模板更新后的版本号混用；需要采用模板新版本时应重新保存任务。保存报表同样在保存时冻结当时的模板版本、名称与 `spec` 快照（迁移 `051`），刷新时复用保存的版本与名称，模板改名或升级后不会把旧 `spec` 与新版本号/新名称混在一起；历史行缺失名称或版本为 0 时回退当前 `ACTIVE` 模板元数据。模板详情仍可向有 `VIEW` 权限的用户展示版本与授权记录，模板列表与目录摘要仅向具备 `VIEW` 动作的调用人返回完整 `spec`，仅有 `USE` 授权的调用人收到摘要元数据与 `canUse` 而 `spec` 为空，与详情端点的 `VIEW` 门禁一致；退订/恢复订阅必须显式传入布尔 `enabled`，缺失或非布尔值返回 `422 REPORT_SUBSCRIPTION_INVALID`，不再被静默当作退订，停用或归档模板保留历史运行快照。保存报表与定时任务引用 `reportId` 时沿用其模板绑定：未传 `templateId` 继承绑定并在运行/定时创建时同样校验模板 `ACTIVE` 与 `USE` 权限，显式传入不同模板返回 `422 REPORT_TEMPLATE_MISMATCH`；再次保存保存报表会重新校验并重新冻结绑定模板的版本与名称，未绑定模板时不接受客户端提供的 `templateVersion`。编辑已有定时任务同样保留其冻结的模板绑定：未传 `templateId` 时继承原绑定，省略或留空 `reportId` 时继承既有保存报表引用并继续带入其模板门禁，显式传入不同模板、或引用的保存报表与原任务模板绑定冲突时返回 `422 REPORT_TEMPLATE_MISMATCH`；编辑或启停既有任务时保留的原 `reportId` 保存报表引用按任务所有者解析（部门负责人无需拥有该保存报表即可编辑/启停），新指定或更换保存报表仍要求调用人拥有且畸形 `reportId` 返回 `404 REPORT_NOT_FOUND`，合并后的绑定模板仍需处于 `ACTIVE` 且调用人具备 `USE` 权限，避免通过重新保存任务静默解绑模板并绕过模板停用、归档或撤权门禁。定时任务触发时按每个接收人当前身份复核绑定模板的 `USE` 权限与 `ACTIVE` 状态，无权限接收人记录 `report.schedule.skipped`（`TEMPLATE_FORBIDDEN`）且不创建运行或通知；统一运行创建入口 `report_queue_run` 与 Worker 执行期也会再次校验模板状态与使用权限，模板在排队后被停用、归档或撤权时运行失败关闭为 `PERMISSION_DENIED`，不写入数据集。个人模板经审核转为部门模板后，历史提交人仅保留同部门 `USE` 权限，不再继承编辑、发布、停用、归档、删除或授权管理权；这些操作仅限部门负责人、管理员或显式授权。`PENDING_REVIEW` 与 `ARCHIVED` 模板内容冻结不可编辑（尝试修改返回 `409 REPORT_TEMPLATE_STATE_CONFLICT`），审核人批准的即提交时版本；模板内容更新要求 `If-Match` 匹配当前 `rev`（缺失 428、不匹配 412），并在 SQL 条件更新中同时校验修订号与内容未冻结，`submit`/`publish`/`enable`/`disable`/`archive` 及审核决定按观察到的状态条件更新，并发竞争未命中返回 `409 REPORT_TEMPLATE_STATE_CONFLICT`，保证 `ARCHIVED` 终态不被迟到转换覆盖且并发审核只写入一条版本记录；模板删除、模板授权增删及保存报表/定时任务删除同样要求与当前 `rev` 一致的 `If-Match`（缺失 428、不匹配 412），授权增删与删除在模板/任务行锁事务内完成并递增模板 `rev`，删除同时复核权限、引用约束与版本，避免陈旧页面删除或覆盖并发修改后的对象；系统模板仅管理员可编辑与发布，显式 `EDIT`/`PUBLISH` 授权不能提权。被保存报表或定时任务引用的模板禁止删除（`409 REPORT_TEMPLATE_IN_USE`，迁移 `052` 以 `ON DELETE RESTRICT` 固化），避免删除模板清空绑定后绕过 `ACTIVE`/`USE` 门禁；并发删除模板与新建保存报表/定时任务引用触发外键约束冲突（SQLSTATE `23503`）时映射为 `409 CONFLICT` 前端可重试的冲突响应，不再误报 `503 STORE_UNAVAILABLE`。报表目录、运行详情、数据集分页、对比与模板版本读取仅限交互式控制台会话，MCP/Agent 令牌不可读取历史报表数据集。定时任务的下次触发时间按业务时区 `Asia/Shanghai` 的 `hour` 与 `dayOfWeek`（0=周日）/`dayOfMonth`（1–28）对齐计算，保存或启用任务时取严格晚于当前时间的下一个周期，触发后在事务内原子推进到下一周期，不再按创建时间加固定间隔。

### 13.3 部分成功规则

- 至少一个核心指标成功，可展示部分报表。
- 页面必须标明缺失指标和失败 Agent。
- 不得将部分数据展示为完整公司结论。
- 导出文件同样包含部分成功说明。

---

## 14. 缓存、分页与性能约束

### 14.1 缓存键

```text
用户 + 部门 + Agent 版本 + 模板版本 + 筛选条件
+ 数据范围 + 权限版本 + 指标口径版本 + 数据版本
```

任何权限、组织、模板或数据版本变化都必须使旧缓存失效。

### 14.2 默认限制

- 图表分类点：默认最多 100 个。
- 页面明细：固定分页，每页默认 100 行。
- 分页参数：`page`/`pageSize` 非法或极端值时不得产生负数偏移或 Int32 溢出，越界页返回空列表且 `pageCount` 保持正确；`pageSize` 按各端点上限收敛。
- 预览数据集：默认最多 500 行。
- 大数据导出：异步执行，第一阶段最多 50,000 行，可配置更小上限。
- 超时：沿用 Agent 与连接器限制，报表层不得无限等待。
- 多 Agent 并发：受现有并发舱壁和权限策略约束。

### 14.3 数据集保留

- 临时 AI 报表数据默认短期保留。
- 我的报表保存定义，刷新时重新获取数据。
- 导出文件设置过期时间。
- 历史证据保留策略与现有审计策略一致。

---

## 15. 导出与安全要求

### 15.1 导出规则

- 第一阶段支持 CSV；后续再增加 XLSX/PDF。
- 导出前重新校验 Agent、指标、字段和行级权限。
- 历史数据集在详情、分页、钻取、导出创建与导出下载时都按当前授权字段重新裁剪；迁移前未记录导出列清单的旧导出在源数据集已被清理或缺失时同样拒绝下载（无法证明列仍全部授权时失败关闭）。能力字段撤权后，旧数据集的额外列不再返回或导出，已有导出若包含未授权列会拒绝下载。受限查看者（仅可查看生成记录与证据）不返回历史数据集字段键，且无论运行状态、是否已生成数据集或是否过期，非所有者的运行详情 `spec`/`resolvedSpec` 一律只返回安全元数据；敏感字段名不会进入解析后的字段白名单；保存报表列表的 `lastRun` 摘要仅在运行 `requested_by` 与 `department` 均与保存报表一致时返回，陈旧或被篡改的 `last_run_id` 不跨身份暴露运行摘要。
- 导出详情读取（`GET /api/v1/report-exports/{id}`）在向所有者返回受控下载地址与元数据前，与下载路径复用同一源运行权限复核（运行归属、Agent/能力导出授权、数据范围快照与导出列/历史数据集字段边界），撤权或范围收窄以 `403 REPORT_SCOPE_CHANGED`/`REPORT_EXPORT_DENIED` 失败关闭；同部门审计员仍可读取受限元数据用于查证。
- 导出内容必须与页面当前数据范围一致。
- 导出文件包含统计口径、生成时间和部分成功说明。
- CSV 防止公式注入。
- 文件使用受控地址和过期时间，不生成永久公开链接。

### 15.2 前端安全

- 图表只能由受控 ReportSpec 和数据集渲染。
- 不渲染模型返回的 HTML 或脚本。
- 所有文本按普通字符串显示。
- 错误信息不包含账号、密码、API Key、连接串或原始堆栈。
- 无权限数据不得进入浏览器缓存和页面状态。

---

## 16. 典型场景

### 16.1 普通员工查看自己的开单报表

输入：

> “统计我今年每个月开了多少单，按客户排名。”

系统行为：

- 强制当前员工过滤。
- 选择本人已授权订单 Agent。
- 生成月度趋势和客户排名。
- 可保存为个人模板。
- 不可修改为员工 ID 查询他人。

### 16.2 普通员工查看自己开了哪些单子

输入：

> “列出我本月开的所有有效订单，按开单时间倒序。”

系统行为：

- 返回订单明细表。
- 只展示当前用户可读取字段。
- 支持固定分页和条件筛选。
- 导出时再次校验字段权限。

### 16.3 领导查看下级订单

输入：

> “汇总我的下级本月订单量，按人员对比。”

系统行为：

- 使用当前领导已获授权的下级集合。
- 选择领导已拥有且允许用于部门分析的 Agent。
- 按人员生成对比图。
- 未授权下级不出现在结果中。

### 16.4 财务报告

输入：

> “生成上月已入账毛利报表，按客户展示。”

系统行为：

- 校验用户是否拥有财务 Agent 和毛利指标权限。
- 使用指标口径版本和入账时间。
- 展示币种、统计口径和数据截止时间。
- 无财务权限时提示联系对应负责人，不返回模糊估算值。

### 16.5 使用部门模板

用户选择“部门月度经营分析”模板：

- 模板提供分析方式。
- 系统根据当前用户重新计算 Agent 和数据范围。
- 普通员工可能只看到本人数据。
- 负责人可能看到授权下级数据。
- 无毛利权限的用户看不到毛利列，而不是获得模板创建人的权限。

---

## 17. 错误与空状态设计

| 场景 | 页面表现 | 下一步建议 |
|---|---|---|
| 没有可用 Agent | 说明缺少报表能力 | 联系部门负责人授权 |
| 有 Agent 但缺少指标 | 显示缺少的指标能力 | 联系负责人调整 Agent 报表能力 |
| 数据范围不足 | 显示当前可用范围 | 改为本人范围或申请授权 |
| 条件不完整 | 提出一个关键问题 | 补充时间、对象或指标 |
| 空结果 | 显示筛选条件和空状态 | 调整时间或筛选条件 |
| 部分成功 | 展示成功部分和缺失部分 | 重试失败 Agent 或稍后导出 |
| 数据过期 | 提示结果已过期 | 一键重新生成 |
| 导出失败 | 保留报表数据 | 重试导出，不重复生成数据集 |

禁止用空白页面、无条件“本次模型服务未能返回有效任务计划”或技术堆栈代替可执行建议。

---

## 18. 验收标准

### 18.1 功能验收

- 用户可通过一句话生成 KPI、趋势图、排名图和明细表。
- 用户可使用现有模板生成报表。
- 用户可新增、修改、复制和删除个人模板。
- 部门负责人可管理部门模板。
- 管理员可管理系统模板。
- 我的报表可刷新、查看历史和删除。
- 生成与导出记录可追踪。
- 页面在空结果、部分成功和失败时均有明确状态。

### 18.2 权限验收

- 普通员工只能查看本人数据。
- 领导只能查看已授权下级数据。
- 领导不能委派自己没有的 Agent。
- 部门模板不会扩大员工数据范围。
- 系统模板不会绕过指标或字段权限。
- 修改请求中的 Agent、人员、部门或数据范围不能越权。
- 导出不能绕过权限。
- 撤权后刷新、历史数据集和导出地址均不可继续获取敏感数据；数据范围较生成时收窄（下级集合减少、部门或身份变化）时，历史数据集、钻取、导出创建与下载一律以 `403 REPORT_SCOPE_CHANGED` 失败关闭，需按当前权限重新生成。
- 部门范围（`CURRENT_DEPARTMENT`）报表要求来源行带有可验证且与当前部门一致的部门字段；缺字段、空值或 `null` 的行不会被当作本部门数据放行，来源整体缺少部门字段时以 `502 REPORT_SCOPE_MISMATCH` 停止展示。
- 模板显式授权按 `ROLE` 生效时与组织角色状态保持一致：被分配角色已停用则其模板授权不生效，角色继承链中已停用角色自身的授权同样不生效，仅继承链上的有效角色参与可见性与动作判定；创建或修改角色授权时拒绝停用或不存在的角色。
- 模板列表与 AI 模板目录的个人模板可见性仅对当前用户本人的 `owner_type='PERSONAL'` 记录生效，历史 `created_by`/`owner_id` 不能把已转为部门模板的跨部门元数据继续暴露给原创建人；模板版本端点先校验交互式控制台会话再读取模板行，避免非交互式调用人依据 404/403 差异探测模板是否存在。
- 报表运行详情在所有者当前权限被撤销（`accessDenied`）时与受限查看者一致，仅返回安全 spec 元数据，不下发历史 `metrics`/`dimensions`/`filters`/`visualizations` 等字段键；所有者权限仍有效时返回完整 `resolvedSpec`。

### 18.3 数据正确性验收

- 报表数值与来源 Agent 返回结果一致。
- 多 Agent 报表的明细行只投影主指标所属 Agent、接口与实体来源的指标和字段：其他来源的指标不得在主来源行上计算，其他 Agent 声明的字段不得解锁主来源未声明的行字段；同来源的多个指标仍可一起投影。同一 Agent 下多个实体或接口来源的实体字段、负责人/部门字段与筛选 `sourceFields` 同样只取主指标来源实体，其他实体的字段和映射不得解锁主来源行字段；来自其他 Agent 或实体的维度也不得在主来源明细行上读取或投影未由该来源声明的字段。
- 报表运行对比（`GET /api/v1/reports/runs/{id}/compare`）中，基准运行缺失指标、当前运行缺失指标或任一侧指标值非数值时，该指标必须标记为不可用（`available:false` 与 `BASE_METRIC_MISSING`/`BASE_METRIC_INVALID`/`CURRENT_METRIC_MISSING`），基准值、变化值与变化率按空值返回，不得以 0 代替缺失基准参与计算。
- 筛选值按值域比较：ISO 日期/时间（含 `YYYY-MM-DD` 边界与 UTC/`+08:00` 偏移换算）按时间线比较，ERP 十进制字符串与 JSON 数字按数值比较，其余文本按普通字典序比较；不得因字符串长度优先比较把 2025 年行纳入 2026-11 起的筛选、把 `"900.00"` 判为大于 `1000`，或让 `"b"` 排在 `"aa"` 之前。
- `{{ currentMonthStart }}` 等带空白的已校验时间变量与 `{{ authorizedSubordinates }}` 必须与无空白写法解析一致；未登记或畸形占位符保留原文而不是静默替换。
- 能力声明中的指标字段/时间字段/表达式与行过滤字段、维度与筛选的 `sourceField`/`sourceFields` 不得引用敏感字段名（如 password/secret/token/api_key/credential），保存校验返回 `422 REPORT_AGENT_CAPABILITY_INVALID`，历史配置在取值与筛选匹配时同样失败关闭，不把敏感值投影到指标、维度或明细列。
- 指标显示单位、币种和统计口径。
- 同一模板在不同权限用户下返回各自权限内结果。
- 历史 ReportRun 不受模板后续修改影响。
- 部分成功结果不得标记为完整结果。
- 导出记录按有效状态（含到期转换）筛选与分页时，列表条目数与 `total` 使用同一状态定义，不因先分页后过滤产生偏移。
- 管理员运行质量指标（`GET /api/v1/reports/metrics`）按有效运行状态聚合：最新数据集已过期的 `COMPLETED`/`PARTIAL` 运行计入 `expiredRuns`，不再计入 `completedRuns`/`partialRuns`，成功率与运行列表、详情、导出列表口径一致，维护清理前后数值稳定；关联任务已终态但运行仍停留在 `QUEUED`/`RUNNING` 时，列表筛选与计数、详情、`lastRun` 摘要与指标同样按任务终态对应的有效状态统计，不因审计员只读访问而滞后。
- 已取消或已进入其他终态的报表运行不会被后完成的 Worker 结果覆盖，也不会写入孤儿数据集或发送定时通知。
- 定时或异常任务运行完成后的通知与异常检测副作用在同一事务内提交并锁定任务行：`report_schedule_after_run` 把“定时报表已生成/发现报表异常”站内通知、`report.notification.created` 与 `report.anomaly.detected`/`report.anomaly.alert` 事件以及按运行绑定更新的异常历史基线一起提交，任一步写入失败时整体回滚，任务行锁串行化同一任务的并发完成回调；运行本身仍保持已提交的 `COMPLETED`/`PARTIAL` 终态，后续失败只记录日志，不会再出现“告警通知已生成但基线未更新”导致后续重复告警或“基线超前但通知缺失”。`apps/console/report-smoke.mjs` 注入基线 upsert 失败并断言运行保持 `COMPLETED` 而通知、异常/通知事件与基线行全部回滚且不残留半成品。
- 定时与异常任务触发或执行失败（排队前拒绝、权限拒绝、模板失效、来源执行失败或汇总失败）时，为对应接收人生成一条“未完成”站内通知，正文包含中文失败原因，`payload` 保留 `scheduleId`/`runId`/`status=FAILED`/`errorCode`/`errorMessage`，同一运行按 `(run_id, recipient, kind)` 去重；通知写入失败不影响运行失败状态落库。
- 定时与异常任务失败通知的站内通知行与 `report.notification.created` 审计事件在同一事务内提交：任一步写入失败整体回滚，不留下“通知已落库但事件缺失”的半成品；`(run_id, recipient, kind)` 去重命中时不再重复记录通知事件，重复或重试回调保持幂等；通知写入失败仍不影响已提交的失败运行状态。
- 排队前失败而落库的终态运行保留真实触发来源（`TEMPLATE`/`ASSISTANT`/`PREVIEW`/`SCHEDULE`）与定时任务 `scheduleId`，定时任务失败运行可在该任务的历史运行中追溯，不再误记为手动 `USER` 运行。
- 规则规划器生成的排行图 `x` 轴必须属于 `ReportSpec.dimensions`：问题明确匹配的非月份维度（如业务员、供应商、客户）优先于默认客户维度；问题未给出可排行维度（例如只给出趋势维度或未指定维度）时，回退到 Agent 的客户/业务员/供应商维度并补入声明维度列表，不得生成无法通过 `report_validate_spec_shape` 或按错误维度排行的 ReportSpec。
- 保存报表更新必须携带与当前 `rev` 一致的 `If-Match` 版本头，缺失或过期时拒绝写入，更新成功后 `rev` 递增，避免并发编辑静默覆盖较新内容。
- 定时与异常任务更新同样必须携带与当前 `rev` 一致的 `If-Match` 版本头，缺失返回 428、版本不一致返回 412，更新成功后 `rev` 递增；创建新任务无需版本头。
- 定时与异常任务局部更新在省略字段时继承已有配置而非回落创建默认值：`kind`/`cadence` 留空、`hour`/`dayOfWeek`/`dayOfMonth`/`recipients`/`enabled`/`anomaly` 缺省均保留原任务值，显式传入 `0`/`false`/`[]`/`null` 仍生效；未更换保存报表引用或未绑定保存报表的任务省略 `spec` 时同样继承已有 `spec`，重新绑定到另一份保存报表且省略 `spec` 时改用新保存报表冻结的 `spec` 快照（显式 `spec` 仍优先），避免仅改名称或启停时静默重置周期、接收人、异常规则或重新启用已停用任务，也避免旧定义被关联到新报表，创建任务仍使用原默认值。
- 定时与异常任务保存的 JSON 字段严格按类型校验：`enabled` 必须是布尔值，`hour`/`dayOfWeek`/`dayOfMonth` 必须是范围内的整数，`recipients` 必须是字符串数组，`kind`/`cadence`/`templateId`/`reportId` 必须是文本，`spec` 仅接受对象或 `null`，`anomaly` 仅接受对象或 `null` 且 `severity` 必须是文本；非法类型返回 `422 REPORT_SPEC_INVALID`，不再被 `s()`/`n()`/`flag()` 静默转换或回落到继承值，局部更新省略字段时的继承语义保持不变。
- 报表与模板写入接口的请求文本字段严格按类型校验：`id`（及其别名 `reportId`/`templateId`/`runId`/`scheduleId`/`notificationId`）、`description`、`businessType`、`ownerType`、`changeNote`、`subjectType`、`department`、`fileType`、`note`、`action`、`decision`、`question`、`templateId` 必须是 JSON 字符串，模板授权的 `actions` 不得包含非字符串元素；非法类型返回 `422 REPORT_SPEC_INVALID`，模板内容与生命周期接口返回 `422 REPORT_TEMPLATE_INVALID`，`null` 仍表示未传入。非字符串 `id` 不再被静默当作空串而使保存接口落入创建分支重复新建记录，非字符串文本字段不再被静默丢弃或替换为默认值。
- 按接收人保存的异常历史基线仅在任务类型、冻结模板/`spec` 或异常规则（指标、比较器、阈值、级别）变化时清空并重新观察；仅修改任务名称、接收人、执行周期/时间或启用状态等元数据时保留既有基线，避免正常运维操作让下一周期无法进行阈值或环比判断。
- 模板删除/授权增删、保存报表删除与定时任务删除必须携带与当前 `rev` 一致的 `If-Match` 版本头，缺失返回 428、版本不一致返回 412；模板授权增删与删除在事务内锁定模板行并复核版本与权限，授权变更递增模板 `rev`，删除在持有行锁时复核引用约束，避免并发授权覆盖与陈旧页面误删。
- 创建或修改定时/异常任务显式传入 `recipients` 时，每个接收人必须是当前部门内存在有效控制台（`client='console'`、无 Agent、未过期、启用）绑定的账号，否则返回 `422 REPORT_SCHEDULE_RECIPIENT_INVALID`，避免拼写错误或跨部门用户名在每次触发时被静默跳过；局部更新省略 `recipients` 时保留既有列表，不因接收人后续离职或停用而阻断任务改名、停用或删除。
- 历史运行永久保留生成时的模板编号证据：删除模板不得清空 `report_runs.template_id`（迁移 `053` 移除外键，保存报表与定时任务引用仍由 `ON DELETE RESTRICT` 保护，已删除模板的执行期门禁继续失败关闭）；模板被停用、归档或调用人 `USE` 授权被撤销后，绑定该模板的既有任务仍可修改名称/接收人/周期或停用，仅新建、更换模板绑定、重写冻结 `spec` 或从停用重新启用时要求模板 `ACTIVE` 且调用人具备 `USE`。
- 报表列表关键字按字面匹配：用户输入中的 `%`、`_` 与反斜杠均转义后参与 LIKE，尾部反斜杠不再导致数据库模式错误（`report_keyword_pattern`）；查询串超过 1024 字符时列表接口显式返回 `414 QUERY_TOO_LONG`，不再静默丢弃分页与筛选条件（`report_query_checked`）；导出下载按有效状态返回 `410 REPORT_EXPORT_EXPIRED`、`409 REPORT_EXPORT_NOT_READY` 或 `409 REPORT_EXPORT_FAILED`，不把待生成或失败的导出误报为过期；`once` 幂等重放遇到已删除资源时返回 `404 NOT_FOUND`，不再回放陈旧成功响应。
- 审计员或同部门非所有者读取他人过期运行详情/导出记录时只返回计算的 `EXPIRED` 视图状态，不持久化写入他人行；所有者读路径（详情、数据集分页、下钻、对比（含 `baseRunId` 基准运行）、导出创建/查看）在请求事务前以独立已提交事务持久化过期转换与关联任务终态同步，随后因 `409 REPORT_EXPIRED`/`409 REPORT_EXECUTION_FAILED` 等回滚请求事务时仍保留同步结果；导出下载在返回 `410 REPORT_EXPORT_EXPIRED` 前同样以独立已提交事务按所有者限定把 `READY` 且已过期的导出标为 `EXPIRED`，回滚请求事务不撤销该状态；运行与导出的更新语句分别按 `COMPLETED`/`PARTIAL`、最新数据集过期条件与 `file_status='READY'`、`expires_at` 过期及 `requested_by`/`department` 所有者条件守卫，Worker 过期清理继续兜底。
- 导出详情与导出列表的受限元数据分支不向非所有者暴露下载地址：同部门审计员可见文件名、行数、状态、策略快照等受限元数据，但 `downloadUrl` 与 `fileRef` 返回空字符串且 `canDownload` 为 `false`，与仅所有者可下载的权限门禁保持一致；所有者的 `canDownload` 仅在有效状态为 `READY` 时为 `true`，过期待下载或未就绪导出不提示可下载；控制台按 `downloadUrl` 为空禁用下载按钮，不再让审计员拿到必然 `403` 的下载地址。
- 导出列表对所有者同样按源运行当前权限复核：`report_export_list` 对所有者名下有效状态为 `READY` 的导出行复用 `report_export_source_context`（运行归属、Agent/能力导出授权、数据范围快照与导出列/历史数据集字段边界），撤权或字段越界时不再返回 `downloadUrl`/`fileRef` 与 `canDownload=true`，改为仅展示受限元数据并标记 `sourceAccessDenied=true`；同一次列表请求按运行与导出列缓存复核结果避免重复查询，非 `READY` 导出与审计员受限分支无需触发复核。

- 保存报表与定时任务的 spec 来源保持一致：定时任务保存请求显式提供 `spec` 时优先采用；未提供且引用保存报表时采用该保存报表冻结的 `spec` 快照（优先于绑定模板的当前 `spec`），仅在无保存报表或保存报表无 `spec` 时回退到绑定模板 `spec`；模板版本/名称仅在与所存 `spec` 对应的冻结快照仍匹配时沿用，否则刷新为当前模板元数据，避免定时任务执行的定义与记录的模板版本错配。
- 报表运行记录的模板版本/名称与实际执行的 `spec` 一致：引用保存报表时仅当运行 `spec` 仍等于保存报表冻结 `spec` 才沿用其冻结模板快照；显式或合并后不同的 `spec` 刷新为当前模板版本/名称，旧行缺失字段按字段回退，避免运行定义与模板版本错配。
- 定时任务重新绑定保存报表时保持定义与模板快照一致：更新任务将 `reportId` 切换到另一份保存报表且省略 `spec` 时采用新保存报表冻结的 `spec` 快照（而非沿用旧任务 `spec`），显式 `spec` 仍优先；模板版本/名称在冻结 `spec` 与新保存报表快照匹配时沿用该报表的模板版本/名称（缺失字段按字段回退），仅在绑定与 `spec` 均未变化时保留任务自身快照，其余显式改写刷新为当前模板元数据。
- 定时任务触发的运行与排队前拒绝产生的终态失败运行保留任务冻结的保存报表关联 `reportId`，不额外要求接收人拥有归属任务所有者或管理员的保存报表；显式请求级保存报表关联仍优先，非法历史关联被忽略而不阻断调度或损坏 UUID 写入。保存报表的 `last_run_id` 指针只在运行请求人正是该保存报表所有者且同部门时更新（覆盖手动生成、刷新以及定时任务中所有者作为接收人的运行），其他接收人的定时运行只保留 `reportId` 来源关联而不替换所有者最近运行，保存报表列表的 `lastRun` 摘要继续按所有者与部门归属过滤；旧版定时任务缺失模板版本或名称快照时按字段回退当前模板元数据。

- 报表数值格式化与聚合排序保持精度：`report_format_number` 的定点缩放改用 `Int64`（`report_round_int` 同步返回 `Int64`），金额类 KPI 超过约 2147 万不再被截断为 `21474836.47`，定时异常基线按 6 位小数持久化时超过约 2147 的值不再被写成错误快照，同环比百分比同步保留完整数量级；聚合明细行按第一维度 `defaultSort` 排序使用码点字典序（`report_aggregate_sort_compare` 复用 `report_compare_text`），不再按 shortlex 将 `"b"` 排在 `"aa"` 前。
- 定时任务重新绑定保存报表时即使冻结 `spec` 与旧任务相同，也采用新保存报表冻结的模板版本/名称；只有在保存报表引用与 `spec` 均未变化时才保留任务自身快照，避免新绑定与旧模板快照错配。
- 模板复制与授权管理遵循同一权限边界：仅有 `COPY` 而无 `VIEW` 的显式授权不得复制模板或获得 `spec`；复制源模板在行锁下读取，`sourceVersion` 与复制内容同修订；非系统管理员只能删除本部门范围内的模板授权，不能删除跨部门或全局授权；模板列表与 AI 模板目录对显式授权（用户/部门/角色闭包）使用同一可见性规则。
- 定时与异常任务的列表、创建、修改与删除统一只允许任务所属部门的部门负责人（`catalog`/`org.manage`）或系统管理员操作：仅作为历史创建人的普通员工在管理角色撤销后不再能读取、改名、停用或删除任务，列表对无管理权限调用人返回空页且不泄露任务配置，避免列表/删除与保存的权限判定不一致。
- 报表运行冻结产生它的定时任务定义：调度器在触发运行及排队前拒绝的终态失败运行中保存 `kind`/`name`/模板/`spec`/`anomaly` 快照，完成与失败副作用（站内通知、异常检测、接收人基线）使用该快照；任务在运行在途期间修改基线相关定义时，旧运行不得以过期规则写入告警/通知/基线，仅元数据修改保留既有基线；无模板绑定的保存报表/任务/运行统一将遗留模板版本/名称规范化为 `0`/空字符串。保存报表被定时任务引用时删除返回 `409 REPORT_IN_USE`，任务引用的保存报表外键使用 `ON DELETE RESTRICT`（迁移 `058`）。
- 聚合与明细投影遵循同一跨实体/跨 Agent 字段隔离：维度源字段统一经主来源实体/接口映射解析，`sourceFields` 仅映射其他实体或接口的维度不得回退到未限定 `sourceField`；其他 Agent 或同 Agent 其他实体的维度在聚合分组中固定为空值，不再读取主来源行中未声明的同名字段，`aggregatedRows` 与明细行使用一致白名单。
- 指标、维度、筛选及明细/导出字段白名单统一以当前调用人已授权的解析结果为准：未通过 `permissionScope` 或 `metric_allowed` 的能力描述符不得把其 `field`/`sourceField`/`sourceFields` 放入 `allowedFields` 或明细投影白名单；筛选匹配与运行时字段检查仅解析主来源实体/接口映射，未映射时失败关闭而不是回退到公开字段名或匹配全部行；多 Agent 声明同名字段时按所属 Agent 独立保存与解析，不再以首个同名筛选定义覆盖其他 Agent 的权限门禁。

- 钻取与分页请求严格类型校验：`reports/runs/{id}/drilldown` 的 `dimension`/`value`/`metric` 必须是 JSON 字符串，`filters` 仅接受对象或 `null`，`page`/`pageSize` 必须是整数（字符串、布尔、数组、对象、小数与超出 Int32 范围均拒绝），`null` 与缺省沿用默认值；列表与数据集分页查询参数 `page`/`pageSize` 只接受 1–10 位十进制正整数，空值、非数字、0/负数、小数与溢出值一律返回 `422 REPORT_SPEC_INVALID`，不再静默回落默认页或把非字符串钻取值折叠为空串。
- 保存与草稿字段严格类型校验：`reports/save` 的 `spec` 仅接受对象或 `null`、`filters` 仅接受对象或 `null`、`templateVersion` 必须是整数、`name` 必须是非空字符串；`reports/preview` 与 `reports/runs` 的 `spec`/`filters`/`dataScope` 仅接受对象或 `null`，`metrics`/`dimensions`/`visualizations` 仅接受数组或 `null`，`name` 必须是字符串；`reports/refresh` 的 `filters`、模板授权与通知订阅的必填文本字段同样按严格 JSON 类型校验，非法类型一律返回 `422`，不再把非对象定义静默替换为模板定义或空筛选对象。
- 模板列表（`GET /api/v1/report-templates`）的可见性 OR 分支整体分组后再应用 `ownerType`/`status`/`keyword` 过滤，分页与总数使用同一作用域；列表查询 SQL 括号配平且可正常执行，筛选对本人、管理员、部门负责人和显式授权各可见性分支均生效。
- ReportSpec 与 Agent 报表能力嵌套字段严格类型校验：新增共享解析器 `report_spec_text`/`report_spec_required_text`/`report_spec_optional_int`，`report_validate_spec_shape` 对 `schemaVersion`/`name`/`description`/`agentBindings`（`agentId`/`capability`/`version`）/`dataScope.type`、筛选 `field`/`operator`、指标 `code`/`aggregation`、图表 `type`/`x`/`y`/`limit`/`pageSize`/`title` 与对比 `metric`/`type` 拒绝错误 JSON 类型，可选字段缺省或 `null` 仍按空值处理；`report_validate_agent_capability` 对 `defaultDataScope`/`ownerField`/`departmentField`/`sourceExecution` 文本字段、实体与指标描述、表达式/行过滤、维度与筛选的 `permissionScope`/`sourceField`/`transform`/`operators`/`operator`/`operation` 等执行严格校验，非字符串或非整数（含小数 `limit`/`pageSize`/`version`）返回 `422 REPORT_SPEC_INVALID` 或 `REPORT_AGENT_CAPABILITY_INVALID`，不再通过 `s()`/`required()`/`n_from_json()` 静默折叠为空串、默认数据范围或截断整数；特别修复非字符串 `permissionScope` 退化为空作用域导致维度/筛选字段权限门禁失效，以及非字符串指标 `field` 被清空后静默按 0 计算口径的问题。

- 定时任务日期与服务能力允许值输入校验：定时字段先校验 Int32 数值范围再转换，超出范围/小数/非数值仍返回 `422 REPORT_SPEC_INVALID`；显式 `dayOfMonth: 0` 不再静默改写为 `1`，按 `1–28` 范围返回 `422 REPORT_SPEC_INVALID`（省略该字段的局部更新对历史遗留 `day_of_month=0` 行仍归一化为 1）；Agent 报表能力维度 `allowedValuesSource` 仅接受 `null`、最长 200 字符文本或最多 100 个非空字符串（每项最长 120 字符）数组，非字符串元素或错误类型返回 `422 REPORT_AGENT_CAPABILITY_INVALID`，文本禁止内容沿用 `REPORT_SPEC_FORBIDDEN`。
- 多 Agent 同名字段权限隔离：筛选定义按 `agentId + field` 分别登记与查询，解析时对每个被选定指标所属 Agent 校验运算符与 `permissionScope`，执行时只使用当前来源 Agent 的描述符，不再由低权限同名筛选定义覆盖其他 Agent 的字段门禁；每个 Agent 独立维护已授权字段清单并挂载到已解析指标，明细投影按主来源 Agent 清单求交，历史数据集可见字段与导出列对多指标来源取授权字段交集，避免同名放行字段把另一 Agent 拒绝的字段带出明细、历史数据或导出。

- 多 Agent 同名指标/维度编码与历史畸形权限范围失败关闭：解析阶段选中的指标与维度编码在所有绑定 Agent 的能力描述中必须唯一，重复声明返回 `422 REPORT_SPEC_INVALID`，不再由首个绑定 Agent 的定义遮蔽其他 Agent 的 `permissionScope`、`groupable`/`drilldownAllowed` 门禁或来源映射；读取历史能力配置时权限范围按严格 JSON 类型解析，可选描述符缺省/`null`/空串仍表示无额外范围，非字符串的维度/筛选 `permissionScope` 失败关闭，指标 `permissionScope` 必须为非空字符串，不再通过 `s()` 折叠为空作用域后放行。

- 报表目录与规则规划器权限范围失败关闭：能力维度与筛选在目录/规划器过滤中复用 `report_descriptor_scope_allowed`，非字符串历史畸形 `permissionScope` 不再经 `s()` 折叠为空串后进入可见目录；指标目录要求非空字符串 `permissionScope` 且通过 `allowed` 与 `metric_allowed` 校验，系统管理员也不会看到解析阶段必然拒绝的畸形指标。
- ReportSpec KPI 指标引用白名单：`report_validate_spec_shape` 要求 KPI 可视化的每个指标编码均属于同一 ReportSpec 已选 `metrics` 列表，未知或未选择的指标编码以 `422 REPORT_SPEC_INVALID` 拒绝，与折线/柱状图 `y` 轴指标必须属于已选指标的校验保持一致，避免保存或执行后出现空 KPI 卡片或隐式越过指标白名单。
- 筛选值形态与指标/维度编码互斥：ReportSpec 筛选与能力指标 `rowFilter` 的值必须与操作符形态一致——`BETWEEN` 为恰好两个标量元素的数组、`IN` 为标量数组（保留 `{{ authorizedSubordinates }}` 动态变量字符串，解析后允许为空数组）、`EQ`/`NE`/`GTE`/`LTE`/`GT`/`LT`/`CONTAINS` 为标量；数组用于标量操作符会按空文本比较导致 `CONTAINS` 恒真或范围比较放行全部行，现在保存/解析阶段以 `422 REPORT_SPEC_INVALID`/`REPORT_AGENT_CAPABILITY_INVALID` 拒绝，执行期 `report_filter_matches` 对历史遗留的不匹配形态返回不匹配。能力声明与 ReportSpec 均拒绝指标/维度同码：聚合结果行与明细投影共享字段命名空间，同码会使指标值覆盖维度列或使投影二义，能力保存返回 `422 REPORT_AGENT_CAPABILITY_INVALID`，spec 返回 `422 REPORT_SPEC_INVALID`。

### 18.4 体验验收

- 高频报表从输入到结果不超过三个主要步骤。
- 普通员工无需选择模型、接口、知识库或底层参数。
- 所有主要列表支持筛选和固定分页。
- 列表与数据集分页使用安全偏移：极端 `page`（如 `2147483647`）返回 200 空页而非 500 或回卷到首页。
- 移动端无横向溢出，核心生成与查看流程可用。
- 生成状态、失败原因和下一步操作可见。
- 图表和表格具备键盘可访问性与文本替代信息。

### 18.5 自动化测试

至少覆盖：

- ReportSpec 白名单和未知字段拒绝。
- 自然语言报表意图。
- Agent 唯一匹配、多匹配和无匹配。
- 本人、下级、部门和跨部门数据范围。
- 个人、部门和系统模板权限。
- 模板版本与历史快照。
- 空结果、部分成功和数据过期。
- 导出二次权限校验和 CSV 注入。
- 导出列表有效状态筛选与分页一致性。
- 报表取消与 Worker 完成竞态守卫。
- 生成接口幂等与并发点击。
- 浏览器端完整生成、编辑、复制、刷新和删除流程。

---

## 19. 分阶段实施计划

### 阶段一：个人报表基础闭环

实现：

- 报表中心独立导航。
- Agent 报表能力描述。
- 自然语言生成 ReportSpec。
- 权限内 Agent 执行。
- KPI、表格、柱状图、折线图。
- 我的报表。
- 个人模板 CRUD 和复制。
- 固定分页和本人数据范围。

验收：

- “我的订单、我的开单、我的月度分析”完整可用。
- 普通员工不能查看他人数据。
- 生成和模板接口具备幂等和权限校验。

### 阶段二：组织模板与财务分析

实现：

- 部门模板和系统模板。
- 部门及授权下级分析。
- 财务指标、币种、时间和口径展示。
- 模板发布审核。
- CSV 导出和证据入口。

验收：

- 领导只能使用并委派自己已拥有的 Agent。
- 模板分享不扩大任何数据权限。
- 财务结果与来源数据一致。

### 阶段三：主动报表与异常工作包

实现：

- 管理员配置定时报表和异常检查 Agent。
- 订单、出货、利润和对账异常。
- 报表订阅和通知。
- 高频报表转化为部门工作包。

验收：

- 主动任务严格使用接收人的权限。
- 无统一越权查询或共享敏感结果。
- 主动任务具有触发原因、执行证据和退订机制。

### 阶段四：分析能力增强

按需实现：

- XLSX/PDF 导出。
- 明细钻取。
- 更多图表类型。
- 受控同比、环比。
- 数据集版本对比。
- 高频模板推荐。

前提：

- 不开放任意 SQL 和自由脚本。
- 不牺牲权限、数据正确性和可解释性。

---

## 20. 核心指标

产品效果不以聊天次数或模型调用量衡量，建议跟踪：

- 报表生成成功率。
- 权限内报表能力覆盖率。
- 报表结果业务正确率。
- 个人模板复用率。
- 部门模板复用人数。
- 用户制作报表平均耗时。
- 报表生成 P50/P95 时延。
- 部分成功和失败原因分布。
- 导出成功率。
- 权限拒绝和越权拦截次数。
- 每个成功报表的平均模型与执行成本。

---

## 21. 最终产品边界

报表中心不是独立 BI，也不是另起一套数据权限系统，而是：

> **已授权 Agent 能力的可视化消费层。**

职责分工保持为：

- 管理员：创建 Agent、配置能力和系统模板。
- 部门负责人：在本人权限内进行组织授权、向下委派和部门模板管理。
- 普通员工：使用已授权 Agent，生成报表并维护个人模板。
- AI：将自然语言转换为受控报表定义。
- Agent：获取当前用户权限内的数据。
- 报表中心：展示、保存、复用、导出和追踪结果。

该边界同时满足项目初衷和报表需求，避免为了新增报表能力而破坏现有 Agent 权限模型。

---

## 22. 对话式模板生成（已实现）

模板库保留手动设计，并新增“AI 生成”入口。两种模式共享 `ReportSpec`、真实数据预览、模板保存和权限校验，不建立第二套模板协议。

### 22.1 核心模块

| 模块 | 职责 |
| --- | --- |
| `apps/console/TemplateConversation.tsx` | 需求对话、生成阶段、草案版本、停止、重新生成和应用操作 |
| `apps/console/VisualReportTemplateEditor.tsx` | 草案手动微调、可视化配置和高级 JSON 兜底 |
| `apps/console/ReportCenter.tsx` | 异步任务状态、草案版本、规则兜底、保存并应用 |
| `apps/console/ReportViewer.tsx` | 草案真实 KPI、图表、明细和空数据版式 |

### 22.2 执行链路

```text
用户描述模板需求
→ reports/assistant:generate 调用现有模型规划器
→ 服务端重新校验 Agent、指标、维度、筛选和数据范围
→ 异步 ReportRun 生成真实预览
→ 草案直接应用 / 编辑后应用 / 重新生成
→ report-templates/save 保存
→ reports/runs 应用模板
```

模型请求失败时使用 `reports/preview` 的确定性规划作为降级路径，并在界面明确标记。停止生成会中止前端等待，已创建的 ReportRun 通过现有取消接口停止；停止或失败均不自动保存模板，且旧草案继续可编辑和应用。

### 22.3 验收覆盖

`report-browser-smoke.mjs` 已覆盖：模型失败后的规则兜底、v1/v2 草案、停止生成、双路径失败、旧草案恢复、编辑后应用、直接应用、未保存确认和移动端预览。移动端使用“需求对话 / 模板预览”页签，生成成功后自动进入预览。

### 22.4 明细字段与权限边界

模板 Agent 在服务端 Worker 中执行规划，授权字段目录通过独立结构化字段传入模型上下文，不再由前端正则改写模型输出。明细列与业务行分离：

- 明细 `TABLE` 的列仅从当前草案 `baseSpec` 保留项或 Agent 授权字段中选择；前端本地字段替代逻辑已移除。
- 原始明细行只包含来源接口返回的业务字段，不混入 `order_count` 等聚合指标；分组指标与 KPI 独立保存。
- 多 Agent / 多接口结果通过 `detailDatasets` 分来源返回，前端按来源展示独立明细区块，并在读取时重新按当前字段权限过滤。
- 真实单元格值由来源接口返回，不由 AI 编造；核心指标、维度、数据范围或权限缺失仍按权限与参数规则拒绝。

### 22.5 全模板控制与服务端草案生命周期

自然语言调整统一由服务端规划器处理（`backend/report_planner.mbt` + `backend/report_template_draft.mbt`），前端原 `templateSpecAI.ts` 已删除：

- `POST /api/v1/report-template-drafts` 持久化草案并投递 Worker 任务；`GET /{id}` 查询草案与预览状态，`GET` 列表支持真实服务端分页和有效状态筛选。
- `POST /{id}/cancel` 持久化 `CANCELLED` 并取消关联资源任务与预览；Worker 在模型返回后再次检查取消状态，已取消任务不会创建预览。
- `POST /{id}/apply` 仅用于“直接应用”：要求预览为 `COMPLETED`、非 `PARTIAL`、核心 Spec 与草案一致；行锁与 `template_id` 保证并发重复应用幂等。同名有效模板返回 `REPORT_TEMPLATE_NAME_EXISTS`。
- “编辑后应用”沿用原有手动编辑器路径：先经 `report-templates/save` 做完整权限与结构校验，再排队生成正式报表。
- 模型不可用时由后端确定性规则按分句意图调整指标、维度和图表，未提及的配置保持不变，并明确返回 `plannerMode=rules` 供前端提示。
- CSV、XLSX、PDF 标签页只切换真实导出文件预览；下载按钮独立。预览优先复用未过期导出文件并单独记录 `report.export.preview` 审计事件；下载已预览文件时直接下载同一 `exportId` 对应的产物。
- 本地跳过重编译依赖 `build-manifest.json` 校验源码内容摘要和二进制/前端产物哈希，防止旧二进制误启动。测试统一通过 `npm run test:report:ci` 在隔离数据库执行。

### 22.6 报表导出 MinIO 对象存储与生命周期

- **入口与配置**：在“基础组件/中间件”中新增 `minio` 类型组件：`url` 为 S3/MinIO Endpoint，`model`（或扩展设置 `bucket`）为存储桶名称（自动规范化为小写合法桶名，默认 `moonbridge`），`username` 为 Access Key ID，`secret` 为 Secret Access Key（加密落库），`settings.region` 可选（默认 `us-east-1`）。`POST /api/v1/middleware/test` 对 MinIO 执行 SigV4 签名的 `HEAD /<bucket>`：200 表示桶与密钥均有效，404 表示密钥有效、桶将在首次导出自动创建，403/5xx/超时判为不健康，健康检查本身不建桶。
- **接口契约**：
  - `GET /api/v1/report-storage-options`（登录的 console 用户可读）返回 `{ backends: [{ id, label }] }`：`auto`、`database` 与各已启用 MinIO 配置 ID，标签只展示桶名等业务信息，不拼接 IP/端口。
  - `POST /api/v1/reports/runs/{id}/export` 与 `POST /api/v1/reports/runs/{id}/export-preview` 请求体新增可选 `storageBackend`（缺省/`auto` 为自动优先，`database` 强制内置存储，也可传具体 MinIO 配置 ID）。非法或未启用配置返回 422 `REPORT_EXPORT_STORAGE_INVALID`。
  - 导出视图与下载返回 `storageBackend`、`objectSyncStatus` 等状态字段；下载响应的 `csv` / `contentBase64` 与二进制写出契约保持不变。
- **异步转存与回退（迁移 `061_report_export_object_storage.sql`）**：导出创建时先将文件正文写入 `report_exports.content` 并标记 `object_sync_status`（`local` 或 `pending`），保证立即可预览下载。Worker 独立协程（每 2 秒）执行：为待转存记录确保桶存在并 PUT 对象（对象键 `exports/<department>/<runId>/<exportId>.<ext>`）；仅在 PUT 成功且条件更新确认记录仍 `READY`、未过期且 `content<>''` 时，原子写入 `object_sha256`、`object_size_bytes` 并清空 `content`。并发过期时补偿删除刚上传的对象。上传失败按 `pending -> retry` 重试，第 4 次失败置为 `fallback` 并永久保留数据库副本，不影响下载；超过 24MB 的导出文件为保证预检缓存与下载稳定性，不转存并保留内置存储（标记 `local`）。
- **受控读取与完整性**：下载 `/api/v1/report-exports/{id}/download` 和复用预览在打开请求事务前（预请求段）依次校验用户归属、有效未过期状态、来源报表当前行列权限，再从 MinIO GET 对象并核对大小与 SHA-256，每次拉取前先驱逐该导出旧缓存，校验通过才写入有界短期内存缓存（TTL 120 秒、最多 8 条且不超过 128MB），因此外部对象被篡改或配置失效时绝不会回退到旧缓存字节；事务内序列化只读该缓存。缓存未命中时按失败原因返回 503 `REPORT_EXPORT_STORAGE_UNAVAILABLE`（对象存储不可用/配置停用）或 502 `REPORT_EXPORT_STORAGE_CORRUPT`（SHA-256/长度不一致，拒绝交付被篡改文件），绝不静默返回空文件。预览复用 SQL 与预检候选 SQL 共用同一选择器，避免预热错文件；缓存竞争未命中时预览自动回退新建导出而非报错。非属主访问在读取 MinIO 之前即被拒绝。
- **生命周期清理**：到期或被标记 `EXPIRED` 的 MinIO 导出由 Worker 异步 DELETE 外部对象并标记 `object_sync_status='deleted'`，外部对象随配置删除无法定位时标记 `cleanup_skipped` 并提示按桶生命周期策略清理；过期导出下载仍返回 410 `REPORT_EXPORT_EXPIRED`。
- **验收**：`npm run test:report:minio` 在独立临时数据库与进程内运行，Mock MinIO 用 Node `crypto` 独立重算 SigV4 签名与 payload 哈希，覆盖基线兼容、错误密钥健康检查拦截、三格式转存清空数据库、下载字节逐字节一致、MinIO 归档预览复用、非属主零对象读取、同长度篡改拒绝与恢复、过期物理删除、连续 503 回退保留数据库副本；该脚本已接入 CI 工作流。

---

相关导航：[返回文档索引](README.md) · [系统架构](architecture.md) · [交付方案](delivery.md)
