# MoonBridge Control

[中文](README.zh-CN.md) | English

MoonBridge Control is a runnable legacy-system capability gateway, authorization console, and multi-Agent orchestration workspace. The repository includes the original MoonBit P0 deterministic safety kernel and a complete Web P1 application.

## Quick Start

Requirements: **Node.js 22.13+ (Node.js 24 recommended)**. The default setup uses SQLite and local middleware, so no external services are required.

```powershell
cd MoonBridge
.\start.ps1 -WithTests
```

You can also run:

```bash
npm start
```

Open **http://127.0.0.1:3210**.

| Demo identity | Username | Password | Purpose |
|---|---|---|---|
| System administrator | `admin` | `Demo@12345` | Configure permissions, interfaces, Agents, and middleware |
| Customer operations | `sales` | `Demo@12345` | Exercise department-scoped business and Agent workflows |
| Finance operations | `finance` | `Demo@12345` | Verify cross-department access isolation |

> This is a P1 full-stack demo and a foundation for further development, not a production GA release. Before exposing it to other users, disable demo mode, replace the default identities, and complete a production security review.

## Included Capabilities

- **Real business workflows**: create, query, update, soft-delete, optimistic versioning, idempotent writes, and audit trails for customer and asset records.
- **Visual authorization**: independent department, user, and Agent grants, a real-time permission evaluator, and row-level scopes.
- **Strict Agent access control**: `effective = user ∩ agent ∩ row scope`; Agents never inherit department permissions from users.
- **Multi-Agent orchestration**: registry, DAG plans, shared state, tool invocation, cancellation, result aggregation, and evidence download.
- **Legacy-system connectors**: internal Repository APIs or allowlisted HTTP APIs with authorization headers and row-level response validation.
- **Configurable middleware**: provider selection, validation, initialization, fallback, and health checks for databases, Redis, embedding models, Qdrant, MinIO, RabbitMQ, and Nacos.
- **Interface editing and reassignment**: update contracts, status, connectors, services, and modules while keeping capability codes stable for permissions and Agent references.
- **Service → Module → Interface hierarchy**: organize capabilities by service and module with a service tree, module-scoped filtering, service/module management, and import target branches. All-services mode groups only by service, while a selected service is grouped by module.
- **Service and module import scopes**: create a new service with automatic module assignment, or select a target module and import any subset of endpoints, with navigation to the actual target branch.
- **Multi-format interface import**: import OpenAPI/Swagger (JSON/YAML), Postman, Apifox, Markdown, HTML, and Word with parsing previews, missing type creation, duplicate strategies, and transactional commits.
- **Model provider management**: OpenAI-compatible APIs, Ollama, DeepSeek, Qwen, Doubao, and Azure OpenAI with encrypted keys, connection tests, model discovery, default routing, and per-Agent provider/model binding. Set MODEL_CONFIG_ENCRYPTION_KEY in production.
- **Knowledge ingestion and RAG**: import TXT, Markdown, HTML, DOCX, PDF, JSON, and CSV; preview fixed-length or embedding-based semantic chunks; run asynchronous ingestion with model/dimension validation; store knowledge vectors in SQLite or Qdrant; and test HTTP or fallback reranking with citations.
- **AI conversations and memory**: chat with Agents through a unified run workflow, inspect retrieval evidence and context snapshots, compress long histories without deleting source messages, and reuse repeated entities through permission-scoped, expiring memory objects.
- **Tool lifecycle governance**: register interface-backed temporary tools, track versioned usage, trigger approval from configurable thresholds, promote tools to a project pool after administrator approval, and preserve suspension, deprecation, and upgrade history.
- **Base-data driven options**: administrators manage business types, risk levels, interface actions, HTTP methods, record states, Agent roles, permission scopes, and runtime labels, with all page dropdowns populated from the same source.
- **Unified filtering**: keyword, type, and status filters with result counts and one-click reset across business, permissions, Agents, runs, interfaces, middleware, and audit views.
- **Production-style console**: responsive pages, accessible native dialogs, keyboard focus management, loading and error feedback, and mobile layouts.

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

Default configuration: [`config/app.json`](config/app.json). Bootstrap data: [`config/bootstrap.json`](config/bootstrap.json). External middleware example: [`config/app.external.example.json`](config/app.external.example.json).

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
npm start
```

Install optional external drivers only when needed:

```bash
npm install pg mysql2 redis minio amqplib
```

Configuration supports `extends`, `${ENV_NAME:-default}` interpolation, validation, initialization, fallback, and coordinated shutdown. The console only returns redacted configuration values.

## Project Layout

- `apps/web`: Web application, domain modules, infrastructure adapters, browser resources, and tests.
- `apps/core-demo`: runnable MoonBit P0 demonstration.
- `kernel`: MoonBit safety kernel, white-box tests, and machine-readable contracts.
- `config`: runtime configuration and bootstrap data.

## Verification

```bash
npm run check          # JavaScript syntax checks
npm test               # 9 API, authorization, and multi-Agent integration tests
npm run test:browser   # requires a running Web service and local Chrome
```

MoonBit kernel:

```powershell
.\start.ps1 -Mode core -Target wasm -WithTests
# Or: moon test --target js / wasm / wasm-gc
```

## Production Boundary

The default server binds to `127.0.0.1`, enables demo sign-in, and uses a local worker. Before a production rollout, you must implement or validate OIDC, tenant isolation, KMS, PostgreSQL high availability, distributed worker fencing, UNKNOWN-operation reconciliation, audit retention, penetration testing, backup and recovery, and capacity acceptance. Provider implementations in the source tree do not prove that an external cluster has passed deployment acceptance.
