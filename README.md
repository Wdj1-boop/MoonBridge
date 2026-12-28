# MoonBridge

[中文](README.zh-CN.md) | **English**

> A permission-bound enterprise AI execution and integration platform built with MoonBit, React, and PostgreSQL.

MoonBridge gives employees one AI assistant for company questions and business tasks. The server selects the configured default model and automatically chooses only the interfaces, tools, Agents, and knowledge bases that the current user is allowed to use. Administrators configure service contracts, credentials, models, organization permissions, and runtime components without exposing those choices to employees.

The API and Worker are MoonBit native applications, the console is React, and PostgreSQL is the system of record. The repository contains one product and one application entry point.

## Highlights

| Area | What is included |
| --- | --- |
| Report center | A dedicated workspace with natural-language KPI, trend, ranking, pie, and detail reports; personal/department/system templates, comparisons, drilldown, CSV/XLSX/Chinese PDF exports, scheduled and anomaly tasks, in-app notifications, and unsubscribe controls. Reports use authorized Agents only, and template sharing never expands data permissions. |
| AI assistant | Automatic conversation creation and continuity, streaming responses, deletable conversations, context compression, reusable session memory, structured intent recognition, low-confidence clarification, multi-intent subtasks, answerability checks, and answer feedback. Employees do not select models, tools, or knowledge bases manually. |
| Cross-system orchestration | Service → module → interface catalogs, GET/POST contracts, JSON Schema argument validation, response mappings, credentials, and multi-step read-only task plans. |
| Knowledge and RAG | TXT, Markdown, HTML, JSON, CSV, PDF, and DOCX import; fixed, semantic, and hybrid chunking; OpenAI-compatible embeddings; vector plus keyword retrieval and reranking. |
| Delegation and service calls | Short-lived opaque user delegation, audience/scope/epoch checks, revocation, downstream introspection, and automatic MoonBit service-client header propagation. |
| Dynamic tools | Model-generated `moonbridge-tool/v1` data-only DSL, bounded read-only sandbox execution, independent approval for frequently used tools, suspension, and contract-drift revalidation. |
| Multi-Agent collaboration | Coordinator, executor, and summarizer registration, ordered steps, shared state, per-step input/output, and permission-bounded execution. Task orchestration provides a flow directory beside independent canvases, merges Agent call/callback relations within each flow, and opens node details in an anchored popover while remaining synchronized with step state. |
| Organization and RBAC | Custom roles, inheritance, explicit denies, department-scoped delegation, Agent permission ceilings, and server-side authorization. System administrators have full business permissions by default. |
| Model providers | Multiple OpenAI-compatible remote APIs and local Ollama providers, model discovery, connection tests, encrypted credentials, enable/disable controls, and one default provider. |
| Integration and scanning | OpenAPI/document import, remote Git/Docker project scanning, generated service contracts, and read-only T100/ERP metadata adapters. Manual document import remains available as a fallback. |
| Middleware | Configuration and health checks for Embedding, Qdrant, Redis, MinIO, RabbitMQ, and Nacos, with lifecycle state and redacted secrets. |
| Operations and audit | Approval workflows, idempotent commands, transactional outbox, Worker recovery, alerts, audit pagination, and an online audit hash-chain integrity check. |
| User feedback | Actionable Chinese messages, role-aware next steps, sanitized diagnostics, trace IDs, and consistent retry states without exposing secrets or raw stacks. |

## Execution model

```text
Employee question
      │
      ▼
Identity + department + role + Agent permission intersection
      │
      ▼
Structured IntentFrame → confidence and permission validation → response routing
      │
      ├── Direct answer / focused clarification / capability guidance
      ├── Authorized knowledge retrieval → reranking → answerability checks → cited context
      ├── Authorized service/module/interface selection → schema-valid arguments
      └── Authorized Skills, MCP tools, and registered capabilities
      │
      ▼
Read-only execution → normalized results → evidence → AI answer
      │
      └── R2/R3 writes → preview → independent approval → controlled commit → reconciliation
```

## Delegated service calls and dynamic tools

Every ERP, registered-interface, SOAP, and dynamic-tool business call uses the MoonBit service client to issue a 60-second opaque delegation token bound to the current Binding, audience, scopes, and authorization epoch. PostgreSQL stores only its SHA-256 hash. Downstream services validate `X-MoonBridge-Delegation` through `POST /api/v1/delegation/introspect`; the reference interceptor is in `examples/moonbridge-service-sdk/index.mjs`. `POST /api/v1/token/exchange` supports both the concise JSON contract and RFC 8693-style JSON or form requests, and token revocation takes effect on the next introspection.

When no authorized capability matches a task, the model can propose only the restricted `moonbridge-tool/v1` DSL. It cannot execute shell commands, access files, install dependencies, or call arbitrary URLs. A real bounded read-only sandbox run is required before temporary use. Frequently used tools enter an independent human-review flow before joining the shared tool pool. Owners or authorized administrators can suspend tools; interface contract drift requires another sandbox run and, for archived tools, another independent approval.

`POST /mcp` `tools/list` and `tools/call` share one permission directory with the built-in capabilities, and archived (`PROJECT_ACTIVE`) tools appear as `tool_<uuid>`. Every listing and call revalidates the contract hash, read-only status of every dependent interface, the caller's scope ceiling, and the closed `requestSchema`, so revoked grants or drifted contracts remove the tool from the directory. Tool calls reuse the existing `dynamic.tool` execution path, usage accounting, and audit events; generation, review, suspension, and revalidation stay console-only.

Genero SOAP supports reviewed flat or bounded nested rows, dot-path department checks, XML escaping, and MTOM binary attachments with size limits and SHA-256 evidence. All outbound calls retain the repository's DNS pinning and outbound protection. Reports continue to use the dedicated report center below; there is no second report-template API.

## Report center and Agent report capabilities

The report center is the visualization layer for authorized Agents. Administrators use the structured editor under **Task Orchestration → Agent Management → Edit Agent** to configure entities, source interfaces, metrics, dimensions, filters, owner/department fields, default data scope, export, and scheduling. Full JSON remains available for advanced configurations.

Employees can ask for monthly order trends and customer rankings. The default model proposes a `ReportSpec`, while the server revalidates every Agent, metric, dimension, field, data scope, and forbidden expression. Deterministic planning remains available when the model is unavailable. System templates require explicit grants, and template sharing never transfers Agent or data permissions.

The template library provides both **AI generation** and **manual design**. Conversational creation reuses the same planner and includes progress, cancellation, failure recovery, draft revisions, real-data previews, regeneration, edit-then-apply, and direct apply. Model failures explicitly fall back to controlled rule-based drafts without discarding the previous draft.

Detail columns are selected and deduplicated by the server-side template planner from authorized Agent fields, and values always come from source interfaces. The frontend no longer substitutes fields locally with regex rules; unavailable business objects, metrics, or permissions return explicit capability and owner guidance instead of silent field substitution.

Natural-language instructions control the complete `ReportSpec`: add, remove, or replace metrics, adjust dimensions and filters, and update KPI, line, area, bar, pie, and table views consistently. Templates can also append multiple views with different metrics and dimensions, plus YOY and MOM comparison cards, instead of being limited to their initial layout.

- Personal, department, and system templates with version history.
- Real CSV, XLSX OpenXML, and Chinese PDF downloads with permission rechecks.
- Scheduled and anomaly tasks run under each recipient's current Binding, with in-app notifications, read state, and unsubscribe.
- Expired datasets and export payloads are physically removed by the Worker.
- Runs, templates, exports, and schedules use database filtering, counting, and pagination.

### Unified template planning and server-side draft lifecycle

- Conversational generation and regeneration run as persisted server-side `report_template_drafts` jobs on the Worker. The frontend no longer rewrites model `ReportSpec` values with local regular expressions.
- The model receives `baseSpec` and authorized field metadata in structured context fields, separate from user text. Deterministic rule fallback runs on the server and is explicitly labelled.
- Cancellation is persisted and also cancels linked jobs/previews. Workers re-check cancellation after model planning before queuing a preview.
- Applying a draft requires a `COMPLETED` preview and an unchanged core `ReportSpec`. Reapplying returns the same template; duplicate active names in the same scope and `PARTIAL` previews are rejected for direct apply.
- Raw detail rows contain business fields only; KPI and grouped metrics are stored separately. Multi-source results are exposed through per-source `detailDatasets` with current field visibility applied.
- CSV, XLSX, and PDF tabs only switch real-file previews. Downloads use a separate format selector and button, reuse unexpired artifacts for preview, and emit separate preview audit events.
- Local startup bootstraps the pinned MoonBit toolchain and writes `build-manifest.json` under the active target directory with Git commit, source content digest, Native binary hashes, and frontend asset hashes. Skipping compilation (`MB_LOCAL_SKIP_BUILD=1`) verifies commit, source digest, and every artifact hash, including uncommitted source changes; `/health` reports build identity. XLSX archives are verified by a real ZIP reader in tests.
- Report test suites refuse to write to a shared demo database unless explicitly opted in. The GitHub Native workflow runs full `test:report:ci` acceptance in a temporary database.
- MinIO object storage is integrated into report exports: once an enabled MinIO component is configured (bucket, Access Key ID, Secret Access Key; Test Connection performs a real SigV4-signed bucket HEAD check and rejects 403), the export workspace offers a Storage Location selector (auto / database / specific MinIO). Exports are generated immediately and offloaded asynchronously by the Worker (auto-creating buckets); database content is cleared only after confirmed PUT while still unexpired. Downloads and archived previews re-check ownership and source-run permissions before hydration and verify SHA-256; non-owners never trigger object reads. Repeated upload failures fall back to the retained database copy, and expired objects are deleted asynchronously from MinIO. Isolated acceptance: `npm run test:report:minio` (mock MinIO independently verifies SigV4 with Node crypto).

- Knowledge vector models and vector store execution loop: document import supports chunking mode (hybrid/semantic/fixed), embedding model choice (e.g. bge-m3 or local vectors), and vector store selection (built-in PostgreSQL, configured Qdrant, or auto with fallback). Qdrant collections are auto-created per vector dimension with batched point upserts and real vector search; store outages fall back to built-in vectors without losing searchability. Explicit embedding model failures fail visibly instead of silently writing fake vectors; revoked documents stop matching immediately and Worker coroutines clean external points asynchronously. Multi-model documents remain retrievable, verified by isolated `npm run test:rag:vector`.


MoonBridge is **not an unrestricted arbitrary-URL executor**. External systems must have a registered interface and a verified connector contract. Write operations are disabled by default in the local demo; previews never imply that an external change has been committed.

## Quick start

### Validated local environment

- Windows x64 with PowerShell 7
- Node.js 22.13 or newer; Node.js 24 is recommended
- MoonBit toolchain
- PostgreSQL 17 server tools, including `initdb`, `pg_ctl`, and `libpq`
- MSVC x64 build tools and Windows SDK for native compilation
- Chrome for optional browser acceptance tests

The launcher looks for MoonBit in `%LOCALAPPDATA%\MoonBridge-dev\moon` or `PATH`, and PostgreSQL in `%LOCALAPPDATA%\MoonBridge-dev\pg\bin`. Set `MOON_HOME` and `MB_LOCAL_PG_BIN` when using different locations.

```powershell
git clone https://github.com/Wdj1-boop/MoonBridge.git
cd MoonBridge
npm ci
npm --prefix apps/console ci

# Optional: non-default tool locations
# $env:MOON_HOME = 'C:\path\to\moonbit'
# $env:MB_LOCAL_PG_BIN = 'C:\Program Files\PostgreSQL\17\bin'

npm start
```

You can also run `.\start.ps1` or `npm run dev`. The first start compiles the Native API and Worker, builds the console, initializes an isolated PostgreSQL cluster, applies all migrations, and loads synthetic demo data.

Open **http://127.0.0.1:3210/**.

| Account | Intended demo role | Password |
| --- | --- | --- |
| `admin` | System administrator | `Demo@12345` |
| `sales` | Sales employee | `Demo@12345` |
| `finance` | Finance reviewer | `Demo@12345` |

These credentials are only for the loopback demo database. Never expose the demo port or reuse these credentials in production.

### Local services

| Port | Service |
| --- | --- |
| `3210` | React console and Native API |
| `3211` | Remote Worker |
| `3212` | Read-only T100 adapter |
| `55439` | Isolated local PostgreSQL instance |

All local listeners use `127.0.0.1`. Press `Ctrl+C` to stop the application processes. The local database remains available for the next start.

## Five-minute demo

1. Sign in as `admin` and open **Setup guide** to inspect environment, base data, interface, credential, and verification readiness.
2. Open **Model providers** to register an OpenAI-compatible API or Ollama, discover models, test the connection, and select the default. Without an external provider, the local deterministic planner remains available and is clearly identified.
3. Open **Services & interfaces** and browse the service → module → interface hierarchy. Inspect request schemas, scopes, response mappings, and credentials.
4. Import a document in **Knowledge**, choose an embedding provider, preview chunking, and build the searchable knowledge index.
5. Review roles and department grants in **Organization & permissions**.
6. Open **AI assistant** and ask: `Show customer C-102's orders, shipments, and gross profit for 2026-11.` The synthetic demo contains **2 valid orders, 1 shipment, and 650.00 in posted gross profit**. Supplier `V-102` has one purchase in the same month.
7. Inspect the returned evidence and execution details. If simulated writes are enabled by an administrator, create a customer-note preview and use a different reviewer account to approve it; self-approval is rejected.

## Model configuration

The console is the recommended way to manage providers. For a local process-level bootstrap, the launcher also accepts:

```powershell
$env:MB_MODEL_ENABLED = 'true'
$env:MB_MODEL_URL = 'https://model.example.com/v1/chat/completions'
$env:MB_MODEL_NAME = '<model-name>'
$env:MB_MODEL_TOKEN = '<api-key>'
npm start
```

Remote model endpoints must use HTTPS; HTTP is accepted only for loopback development. Provider forms accept a service root, `/v1`, or a full `/chat/completions` URL where supported. Employees always use the backend-selected default and never see API keys.

## Connecting business systems

Each callable interface should define:

- Service identity and base URL, module, interface name, method, and path.
- Request JSON Schema, required fields, response mapping, and permission scope.
- Authentication method and user-authorized credentials where required.
- Read-only or write risk level, preview/commit contract, and verification status.

The Agent derives candidate arguments from the task and interface contract, validates them on the server, and executes only interfaces inside the effective permission set. Missing schemas, credentials, permissions, or verified contracts produce explicit errors instead of guessed requests.

Knowledge retrieval follows the same boundary: the backend selects knowledge bases from the user's role, department, and knowledge permissions. Unauthorized knowledge is removed before retrieval and is not sent to a model.

## Configuration and secrets

Production configuration is environment-based. See [`deploy/.env.example`](deploy/.env.example) for PostgreSQL, OIDC, model, remote Worker, Vault, alert, OpenTelemetry, outbound protection, and audit settings. Supported secrets can be supplied through protected `<NAME>_FILE` mounts; Vault KV v2 and Transit bootstrap options are also available.


Never commit populated `.env` files, local machine configuration, database files, API keys, passwords, private keys, or production scan results.

## Verification

```powershell
# Static JavaScript and shared permission-vector checks
npm run check

# Disposable application environment: build, migrations, API, Workers, and browser acceptance
npm run test:local

# Delegation, dynamic-tool, SOAP/MTOM and downstream authorization acceptance
npm run test:advanced

# Migration and QA regression entry point
npm run test:console

# Migration manifest unit tests
npm test
```

`npm run test:local` uses temporary directories, dynamic ports, and a disposable PostgreSQL instance. It does not modify the everyday port-3210 demo database. Set `CHROME_PATH` if Chrome is not auto-detected.

For a manual MoonBit build:

```powershell
moon check --target native --deny-warn
moon test --target native kernel backend catalog connector apps/core-demo apps/audit-verify apps/backup-drill apps/connector-sdk apps/definition-migrate
moon build --release --target native apps/api apps/worker apps/audit-verify apps/backup-drill apps/connector-sdk apps/definition-migrate
npm --prefix apps/console run build
```

## Production deployment

The root `Dockerfile` and `deploy/Dockerfile` provide API, Worker, console, offline tools, and remote-worker targets. The production API and Worker are native executables; Node.js is used for the remote Worker and build tooling, not as the API runtime.

1. Read the [delivery and operations runbook](deploy/README.md) and [production hardening guide](docs/operations.md).
2. Create a protected environment file from `deploy/.env.example` and configure PostgreSQL, HTTPS/OIDC, independent secrets, remote Worker, and audit retention.
3. Validate the Compose configuration before starting services:

```powershell
docker compose --env-file deploy/.env -f deploy/compose.yaml config
docker compose --env-file deploy/.env -f deploy/compose.yaml up --build -d
```

Use one enterprise identity domain and one isolated database per deployment. Production rollout still requires environment-specific acceptance: OIDC verification, tenant isolation, KMS/Vault, PostgreSQL high availability, distributed Worker fencing, UNKNOWN-operation reconciliation, independent audit archival, backup/restore drills, penetration testing, and capacity testing. Source-level controls do not prove that an external cluster or connector is production-ready.

## Project structure

```text
apps/
  api/                 Native HTTP API entry point
  worker/              Native background Worker entry point
  console/             React console, local launcher, migrations, and acceptance tests
  remote-worker/       Node.js remote scan and read-only ERP adapter service
  audit-verify/        Offline audit archive verification
  backup-drill/        Disposable backup/restore rehearsal
  connector-sdk/       Connector contract verification
  definition-migrate/  Definition migration and compatibility checks
  core-demo/           Small MoonBit kernel demonstration
backend/               Native HTTP, AI, RAG, integration, IAM, security, and operations logic
kernel/                Authorization, execution state machine, audit, protocol, and safety kernel
catalog/               Capability catalog and query DAG validation
connector/             Connector scaffolding and contract validation
migrations/            Ordered PostgreSQL schema migrations
deploy/                Compose, container files, OpenAPI, backup, and production runbooks
docs/                  Architecture and design references
examples/              Synthetic integration and T100 examples
scripts/               Source and permission-vector checks
```

## Documentation and license

- [Delivery and operations runbook](deploy/README.md)
- [OpenAPI specification](deploy/openapi.yaml)
- [ERP connector contract](deploy/ERP.md)
- [Architecture and design index](docs/README.md)
- [Release acceptance matrix](docs/release-checks.md)

Licensed under [Apache License 2.0](LICENSE).
