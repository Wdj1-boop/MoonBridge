# MoonBridge Native

[中文](README.zh-CN.md) | English

## Run the Native console

Run `npm start` or `.\start.ps1` in the repository root. Open [MoonBridge Native](http://127.0.0.1:3210/). Local demo accounts `admin`, `sales` and `finance` share the password `Demo@12345`.

The default **AI assistant** resumes the latest conversation, or creates one only when none exists. Follow-up questions and page reloads keep the same conversation and recent context; only the explicit **New conversation** button starts another. Employees can ask “Show Zhongxing's orders, shipments and gross profit for last month” without selecting a model, knowledge base or business capability. The server derives the effective user/Agent permissions, selects only authorized published capabilities and department-scoped knowledge, executes read-only plans, and returns live metrics with evidence. R2 writes only create a preview for independent approval; the AI never commits them. Conversations can be deleted while task evidence remains available for audit. The previous **My Business** page remains available as a manual fallback.

The demo includes customer order/shipment/gross-profit queries, supplier procurement queries and customer-note previews, plus seven Native enterprise workspaces:

- **Interface orchestration**: register service/module/interface GET and POST contracts, JSON Schema, bearer credentials, and department response mappings. The backend validates every argument, write contracts return previews only, and every external HTTP step leaves evidence. When a fixed capability cannot handle a question, the current AI conversation falls back to generic interface orchestration and writes shared state back to the same conversation.
- **Knowledge & RAG**: import TXT, Markdown, HTML, JSON, CSV, PDF, and DOCX; use hybrid chunking with structural boundaries, bounded chunk sizes, and overlapping context (legacy fixed and semantic modes remain compatible); call bge-m3 or another OpenAI-compatible embedding provider, with an explicitly labeled local keyword-vector fallback and vector-plus-keyword reranking.
- **Multi-Agent collaboration**: register coordinator, executor, and summarizer Agents, generate ordered permission-bounded steps, and persist shared state, per-step I/O, and failures.
- **Organization & RBAC**: role inheritance, explicit denies, department-scoped delegation, and Binding refresh. Client and Agent delegations remain hard upper bounds.
- **Middleware**: configure Embedding, Qdrant, Redis, MinIO, RabbitMQ, and Nacos with encrypted secrets, enable/disable lifecycle state, parameter validation, HTTP health checks, or TCP connection checks.
- **Dynamic tools**: when no matching capability exists, the model may emit only the `moonbridge-tool/v1` restricted DSL—no shell, files, arbitrary URLs, or external dependencies. A real read-only sandbox call is mandatory. Frequent temporary tools require independent human approval before joining the department-wide pool.
- **Dual-mode reports**: administrators define fixed templates, or the model generates a dynamic structure from authorized metadata. Metric and table sections share a constrained query planner, support customer/finance/order and connected material dimensions, and retain source-interface or child-run evidence.

Other systems still require a registered interface and a verified connector contract; Native is not an unrestricted arbitrary-URL executor. Administrators can open **Model configuration** to register multiple OpenAI-compatible remote APIs or local Ollama providers, edit credentials, enable or disable providers, test connections, switch the unique default, and delete non-default providers. Employees continue to use the backend-selected default without seeing a model selector. Base URLs may be the service root, `/v1`, or a full `/chat/completions` endpoint. Each provider's API key is encrypted in PostgreSQL and never returned to the browser. `MB_MODEL_CONFIG_KEY` protects stored credentials in production; the local supervisor generates a machine-local key. Environment variables `MB_MODEL_ENABLED`, `MB_MODEL_URL`, `MB_MODEL_NAME` and `MB_MODEL_TOKEN` remain a fallback when no administrator configuration exists.

The model receives the question, recent conversation text, authorized capability metadata and permission-scoped knowledge—never ERP credentials or raw business rows. It can answer knowledge questions and plan subsequent tool calls. Messages identify whether the default model or the bounded local planner was used. If the model is disabled or fails, the local planner is used and every plan is validated again by the server.

The MoonBit Native API serves React locally. A separate Native worker processes jobs in PostgreSQL, including registered interfaces and document indexing. The local ERP uses synthetic records. Production uses enterprise authentication and a draft, independent review and publish flow for generic interfaces. See the [setup and deployment guide](deploy/README.md), [release checklist](docs/design/06-release-checks.md) and [ERP contract](deploy/ERP.md).

The MoonBit service client issues and injects a 60-second delegation token for every business call. Participating services receive `X-MoonBridge-Delegation` and verify subject, department, audience, scopes and Binding epoch through `/api/v1/delegation/introspect`; only SHA-256 hashes are persisted. Genero SOAP requires reviewed operation, namespace, item tag and department mappings, and unverified endpoints fail closed. See [Delegation, tools and reports](docs/architecture/delegation-tools-reports.zh-CN.md).

---

# Archived MoonBridge Control prototype

The instructions below apply only to the legacy `apps/web` server on port 3210.

MoonBridge Control is a runnable legacy-system capability gateway, authorization console, and multi-Agent orchestration workspace. The repository includes the original MoonBit P0 deterministic safety kernel and a complete Web P1 application.

## Quick Start

Requirements: **Node.js 22.13+ (Node.js 24 recommended)**. The default setup uses SQLite and local middleware, so no external services are required.

```powershell
cd MoonBridge
.\start.ps1 -Mode legacy -WithTests
```

You can also run:

```bash
npm run start:legacy
```

Open **http://127.0.0.1:3210**. To enable the optional legacy demo API, run `.\start-legacy.ps1` in a second terminal (port 9001).

| Demo identity | Username | Password | Purpose |
|---|---|---|---|
| System administrator | `admin` | `Demo@12345` | Configure permissions, interfaces, Agents, and middleware |
| Customer operations | `sales` | `Demo@12345` | Exercise department-scoped business and Agent workflows |
| Finance operations | `finance` | `Demo@12345` | Verify cross-department access isolation |

> This is a P1 full-stack demo and a foundation for further development, not a production GA release. Before exposing it to other users, disable demo mode, replace the default identities, and complete a production security review.

## Included Capabilities

- **Real business workflows**: create, query, update, soft-delete, optimistic versioning, idempotent writes, and audit trails for customer and asset records.
- **Durable task execution**: queued runs recover across processes through atomic claims, lease heartbeats, and fencing tokens; expired in-flight runs become UNKNOWN rather than replaying automatically.
- **Write-operation safety**: internal and contracted HTTP writes support non-executing dry runs with approvals bound to parameter hashes, record versions, interface contracts, and identity versions. R2 requires one approval, R3 requires two distinct approvers, and production rejects direct R2/R3 writes.
- **Reconciliation workbench**: preview, approve, commit, and reconcile UNKNOWN operations with distinct SUCCEEDED, NOT_EXECUTED, and MANUAL_REQUIRED outcomes.
- **Contract-bound compensation**: compensate creates with deletion, restore previous values after updates, and restore soft-deleted records through fresh Dry Run and approval workflows; stale compensation is rejected.
- **Explicit tenant boundary**: production uses an explicit single-tenant mode until full tenant migration is available, rejecting unsupported identities in both password sessions and OIDC.
- **Reliable events and recovery**: transactional outbox with stable event IDs, retries, read-only step recovery, and operational metrics.
- **Semantic orchestration**: configure metrics, keywords, dependencies, count and money semantics in `requestMapping.semantic` without changing planner code.
- **Enterprise identity and evidence integrity**: optional OIDC RS256/JWKS authentication and sequence/previous/content hash verification for audit events.
- **Visual authorization**: independent department, user, and Agent grants, a real-time permission evaluator, and row-level scopes.
- **Strict Agent access control**: `effective = user ∩ agent ∩ row scope`; Agents never inherit department permissions from users.
- **Multi-Agent orchestration**: registry, DAG plans, shared state, tool invocation, cancellation, result aggregation, and evidence download.
- **Legacy-system connectors**: internal Repository APIs or allowlisted HTTP APIs with authorization headers and row-level response validation.
- **Configurable middleware**: provider selection, validation, initialization, fallback, and health checks for databases, Redis, embedding models, Qdrant, MinIO, RabbitMQ, and Nacos. Administrators can edit or delete ignored `config/app.local.json` overrides; secrets remain redacted and validated changes take effect after restart with audit records.
- **Automatic capability codes**: the backend generates unique codes from service, module, entity, and action metadata, appends a sequence on conflicts, and preserves codes during editing.
- **Interface editing and reassignment**: update contracts, status, connectors, services, and modules while keeping capability codes stable for permissions and Agent references.
- **Service → Module → Interface hierarchy**: organize capabilities by service and module with a service tree, module-scoped filtering, service/module management, and import target branches. All-services mode groups only by service, while a selected service is grouped by module.
- **Service and module import scopes**: create a new service with automatic module assignment, or select a target module and import any subset of endpoints, with navigation to the actual target branch.
- **Multi-format interface import**: import OpenAPI/Swagger (JSON/YAML), Postman, Apifox, Markdown, HTML, and Word with parsing previews, missing type creation, duplicate strategies, and transactional commits.
- **Model provider management**: OpenAI-compatible APIs, Ollama, DeepSeek, Qwen, Doubao, and Azure OpenAI with encrypted keys, connection tests, model discovery, default routing, and per-Agent provider/model binding. Set MODEL_CONFIG_ENCRYPTION_KEY in production.
- **Knowledge ingestion and RAG**: import TXT, Markdown, HTML, DOCX, PDF, JSON, and CSV; preview fixed-length or embedding-based semantic chunks; run asynchronous ingestion with model/dimension validation; store knowledge vectors in SQLite or Qdrant; and test HTTP or fallback reranking with citations.
- **AI conversations and memory**: chat with Agents through a unified run workflow, inspect retrieval evidence and context snapshots, compress long histories without deleting source messages, and reuse repeated entities through permission-scoped, expiring memory objects.
- **Automatic orchestration**: a unified AI session entry routes each task to an authorized Agent and matching knowledge bases without manual model or knowledge selection, with built-in skills, optional MCP JSON-RPC tools, and capability-mismatch explanations.
- **Tool lifecycle governance**: register interface-backed temporary tools, track versioned usage, trigger approval from configurable thresholds, promote tools to a project pool after administrator approval, and preserve suspension, deprecation, and upgrade history.
- **Industrial organization authorization**: arbitrary group/company/department/team hierarchies, cross-department memberships, position/role separation, inheritance and explicit denies, batch and temporary grants, sensitive-change approval, separation of duties, custom data scopes, effective-permission queries, and expiry-aware caches.
- **Role-aware UI and API enforcement**: server-driven menus and capabilities, route guards, operation-level buttons, centralized authorization, scoped audit/data filtering, and direct-API denial for hidden or cross-department actions.
- **Role-scoped base data**: administrators manage all dictionaries, department managers receive business and delegation dictionaries, and members receive only authorized business types and basic states. `/api/base-data` and `/api/bootstrap` apply the same server-side visibility rules.
- **Base-data driven options**: administrators manage business types, risk levels, interface actions, HTTP methods, record states, Agent roles, permission scopes, and runtime labels, with all page dropdowns populated from the same source.
- **Unified filtering and pagination**: consistent page controls, a fixed 10-item page size, totals, and reset behavior across business, knowledge, Agents, runs, tools, interfaces, models, base data, and integration catalogs. Primary data sources use server-side pagination after authorization filtering.
- **Production-style console**: responsive pages, accessible native dialogs, keyboard focus management, loading and error feedback, and mobile layouts.

## Cross-System Integration Demo

Start the Web application and the real demo ERP in separate terminals:

```powershell
# Terminal 1
npm run start:legacy
# Terminal 2
.\start-legacy.ps1
```

Sign in to MoonBridge as `admin / Demo@12345`, open **Service Authentication**, configure the demo ERP credential `admin / admin123` (local demo only), and then open **Integration Tasks** to run:

> 帮我看下中兴公司客户在ERP系统中总共的下了多少订单，利润是多少，另外对应多少笔出货单

MoonBridge builds a DAG from the same **Service → Module → Interface** catalog: it resolves the customer and `customerId`, then queries orders, shipments, and finance in parallel. The demo returns **3 orders, 2 shipments, and 34000.25 CNY profit**. The same task in AI Conversation uses the identical execution path and links its evidence.

- JSON Schema and `requestMapping` constrain generated parameters; `responseMapping` normalizes responses. Special authentication, nested payloads, and vendor-specific fields require an explicit adapter mapping rather than a claim of universal compatibility.
- Credentials are user-owned. Passwords and tokens are encrypted with AES-256-GCM and are never returned to the browser or added to model context. Replace `MODEL_CONFIG_ENCRYPTION_KEY` in production.
- Every call checks user, Agent, row scope, interface status, and the HTTP origin allowlist. Empty/ambiguous results, missing credentials, timeouts, and partial failures produce explicit step evidence.
- Monetary totals use integer cents and BigInt, never floating-point accumulation. Knowledge bases provide semantics, not real-time business figures.
- A configured OpenAI-compatible model can assist goal extraction and summarization. Deterministic planning and summaries remain available as a fallback; remote model failure never replaces real API results with invented numbers.

Key APIs: `GET /api/integration/catalog`, `POST /api/integration/plans:preview`, `POST /api/integration/runs`, `GET /api/integration/runs/:id/evidence`, `PUT/GET/DELETE /api/integration/services/:serviceId/credential`, and `POST .../credential/test`.

## Agent Executors and Models

Agent registration stores three distinct concerns: identity and department, independent tool permissions, and executor/model configuration. Registering an Agent does not create model weights.

- **Local deterministic executor (default)**: `deterministic-dag`; no external LLM is called. Tool planning and summaries are deterministic and constrained by the permission candidate set.
- **OpenAI-compatible model**: after setting `agentModel.provider=openai-compatible`, the configured server-side model appears in the registration dialog and can be used for natural-language tool planning and result summaries.

Natural-language tasks first reduce the tool catalog to the intersection of user and Agent permissions. The selected executor then creates a plan, but the Gateway independently authorizes the actual call. Update and delete tasks must include an explicit record ID. Model fallback is recorded in run state. Embedding models and Agent chat models are separate configurations.

Configure production models with `AGENT_MODEL_BASE_URL`, `AGENT_MODEL_API_KEY`, and `AGENT_MODEL`; see `config/app.external.example.json`. The backend discovers models through `/v1/models`, with an optional comma-separated `AGENT_MODELS` allowlist. For providers without a models endpoint, set `agentModel.modelDiscovery=false` to use the configured model information directly with chat/completions.

## Suggested Demo Flow

1. Sign in with the `admin` demo identity.
2. On the overview page, run **Agent unauthorized delete prevention** and observe `AGENT_PERMISSION_DENIED` while an independent Agent confirms that the original record remains unchanged.
3. Run the **multi-Agent business workflow** to observe the writer → reader → auditor → coordinator DAG.
4. Open **Permission Policies** and evaluate the default case: the user is allowed, the Agent is denied, and the final decision is DENY.
5. Create, edit, and delete a business record, then inspect its request ID and authorization evidence in the Audit Center.
6. Switch between `sales` and `finance` to compare visible records and effective permissions.

## Configuration

Default configuration: [`config/app.json`](config/app.json). Bootstrap data: [`config/bootstrap.json`](config/bootstrap.json). External middleware example: [`config/app.external.example.json`](config/app.external.example.json). Production configuration template: [`config/app.production.example.json`](config/app.production.example.json).

See the [production hardening design](docs/architecture/production-hardening.zh-CN.md) and [production runbook](docs/architecture/production-runbook.zh-CN.md) (Chinese).

Set `NODE_ENV=production` or `MOONBRIDGE_ENV=production` to enable fail-closed startup checks for demo authentication, default/short encryption keys, external-database fallback to local SQLite, and cleartext non-loopback model or legacy-system URLs. Production also requires `MOONBRIDGE_BOOTSTRAP` to reference bootstrap data without the `Demo@12345` default password. These checks are a security baseline, not a substitute for OIDC, full tenant isolation, or production high-availability acceptance.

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

Provide connection parameters and secrets through environment variables:

```powershell
$env:MOONBRIDGE_CONFIG = 'D:\MoonBridge\config\app.external.example.json'
$env:DB_PASSWORD = '<secret>'
$env:REDIS_URL = 'redis://127.0.0.1:6379'
$env:MINIO_ACCESS_KEY = '<access-key>'
$env:MINIO_SECRET_KEY = '<secret-key>'
npm run start:legacy
```

Install optional external drivers only when needed:

```bash
npm install pg mysql2 redis minio amqplib
```

Configuration supports `extends`, `${ENV_NAME:-default}` interpolation, validation, initialization, fallback, and coordinated shutdown. The console only returns redacted configuration values.

## Project Layout

- `apps/web/app.mjs`: composition root; creates services, wires dependencies, and owns HTTP startup/shutdown only.
- `apps/web/interfaces/`: API layer. `routes/api-router.mjs` registers HTTP endpoints; `http/response.mjs` handles request bodies, responses, authentication tokens, and pagination helpers.
- `apps/web/domain/`: business layer, split into `identity/`, `interfaces/`, `agents/`, `conversations/`, `knowledge/`, `integrations/`, `tools/`, and `configuration/` by business responsibility.
- `apps/web/models/`: model layer. Contains provider management, Agent model selection, OpenAI-compatible Agent adapters, and local/remote vector-model adapters.
- `apps/web/infrastructure/`: data-access and external-call layer. Contains `persistence/` (SQLite/PostgreSQL/MySQL store), `connectors/` (legacy HTTP), `middleware/` (component lifecycle), and `vectors/` (vector persistence/search).
- `apps/web/config/`: configuration loading and validation; `apps/web/common/`: shared utilities; `apps/web/public/`: browser resources; `apps/web/tests/`: API and browser verification.
- `apps/core-demo`: runnable MoonBit P0 demonstration.
- `kernel`: MoonBit safety kernel, white-box tests, and machine-readable contracts.
- `config`: runtime configuration and bootstrap data.

Dependency direction is API routes → domain services → model/infrastructure adapters. Business rules do not belong in HTTP handlers, model adapters do not own API routes, and no legacy forwarding copies are retained.

## Verification

```bash
npm run check          # JavaScript syntax checks
npm test               # 97 API, organization, inline editing, role inheritance, onboarding, Worker, OIDC, audit, and RAG tests
npm run test:browser   # requires a running Web service and local Chrome
npm run test:integration-browser # self-contained Chrome integration workflow
npm run test:operations-browser # self-contained Chrome Dry Run, approval and Commit workflow
npm run test:organization-browser # self-contained Chrome organization, position and grant workflow
npm run test:setup-browser      # self-contained Chrome setup dependencies, locking and progress workflow
```

MoonBit kernel:

```powershell
.\start.ps1 -Mode core -Target wasm -WithTests
# Or: moon test --target js / wasm / wasm-gc
```

## Production Boundary

The default server binds to `127.0.0.1`, enables demo sign-in, and uses a local worker. Before a production rollout, you must implement or validate OIDC, tenant isolation, KMS, PostgreSQL high availability, distributed worker fencing, UNKNOWN-operation reconciliation, audit retention, penetration testing, backup and recovery, and capacity acceptance. Provider implementations in the source tree do not prove that an external cluster has passed deployment acceptance.
