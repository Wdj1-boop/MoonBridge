# MoonBridge 交付与运行手册

**发布状态**　Windows x64 原生候选版已在隔离 PostgreSQL 和受控 HTTP 测试服务上运行。生产写入默认关闭。未连接客户生产环境。实际开放范围由 [发布验收矩阵](../docs/release-checks.md) 和客户签字记录决定。

项目入口是 apps/api、apps/worker、apps/console、backend、kernel、migrations 和 deploy。根目录 start.ps1 默认启动本地演示，固定使用 3210。根 Dockerfile 与 deploy/Dockerfile 保持一致，均包含 API、Worker、离线校验与迁移工具、独立控制台镜像及 remote-worker 目标。生产部署请按下文独立配置。单企业独立数据库和身份域，禁止多个租户共用一个库。既有数据、授权及审批必须按迁移手册处理，不会在部署时静默改写。

## 本地演示

使用下节列出的 Windows 编译环境，安装 PostgreSQL 17 服务端工具。启动器默认从 `%LOCALAPPDATA%\MoonBridge-dev\moon\bin` 或 PATH 查找 moon，默认从 `%LOCALAPPDATA%\MoonBridge-dev\pg\bin` 查找 PostgreSQL。若另行安装，可将 `MB_LOCAL_PG_BIN` 设为含 initdb.exe、pg_ctl.exe 和 libpq.dll 的目录。无需配置生产 PG 连接或 ERP 密钥。

在仓库根目录执行 `npm start`、`npm run dev` 或 `.\start.ps1`。首次启动将安装控制台依赖、编译、初始化仅监听 127.0.0.1 的独立数据库实例（55439）、执行迁移并启动 API 和 Worker。打开 [本地工作台](http://127.0.0.1:3210/)。日常使用固定端口 `3210`，动态端口只用于隔离验收。重复启动会复用运行中的服务。前台运行时按 Ctrl+C 关闭 API 和 Worker，数据库保留在后台。仅在没有其他测试使用该实例时，通过对应的 pg_ctl 执行 `pg_ctl -D "$env:LOCALAPPDATA\MoonBridge-dev\db" stop -m fast`。请保护本机目录中的 dbpass 和 local-key。

- `admin` 管理、`sales` 业务、`finance` 审批。仅本机演示密码为 `Demo@12345`，只适用于独立的 moonbridge_local 数据库。演示登录须同时启用测试模式、本地开关和回环地址。不要转发演示端口。演示模式启用时 API 启动会校验测试模式、回环 `PGHOST`、`moonbridge_local` 数据库、`MB_ORIGIN` 非空、三个 `MB_LOCAL_ADMIN`/`MB_LOCAL_SALES`/`MB_LOCAL_FINANCE` 令牌（互不相同的 32–512 字符可打印 ASCII）与 `MB_LOCAL_PASSWORD`（8–128 字符可打印 ASCII），非法或不完整配置以 `LOCAL_DEMO_CONFIGURATION` 失败关闭。
- 客户 C-102 在 2026-11 有 2 笔有效订单、1 笔出货、650.00 元已入账毛利。供应商 V-102 同月有 1 笔采购。演示数据来自合成样例。首次运行仅开放查询，管理员可在运行监控中开放模拟写入。发起人不得审批自己的变更。
- `npm run test:local` 使用独立临时目录、动态端口和一次性 PostgreSQL 实例执行 MoonBit 检查及完整浏览器验收，覆盖登录、权限、模型、查询、会话、扫描和响应式布局。日常 `3210` 服务及其数据库保持运行且不被测试修改，结束后自动停止临时数据库并清理临时文件。使用本机 Chrome 或设置 CHROME_PATH。


## 一、构建与验证

Windows 环境需 PowerShell 7、MoonBit 工具链、MSVC x64 和 Windows SDK、Node.js 24、PostgreSQL 17 x64 客户端及数据库。生产 API 和 Worker 为原生程序，不运行 Node.js。发行包不含第三方数据库和编译器。已验证的工具链为 moon 0.1.20261207、moonc 1.0.0-rc2+ca74ebe6d 和同版本 core。开发机本次隔离目录是 %LOCALAPPDATA%\MoonBridge-dev，未修改全局 PATH。

从仓库根目录执行，先用独立 PostgreSQL 测试实例，绝不能把集成测试指向真实业务库。测试连接要有建立临时数据库和角色权限。验证结束将清理本次创建的随机库与登录。恢复演练另建两个临时库，集群级 mb_runtime 无登录角色保留。

```powershell
$env:PGHOST='127.0.0.1'
$env:PGPORT='5432'
$env:PGUSER='postgres'
$env:MB_LIBPQ='C:\Program Files\PostgreSQL\17\bin\libpq.dll'
$env:CHROME_PATH='C:\Program Files\Google\Chrome\Application\chrome.exe'
# 由受保护的 PGPASSFILE 或进程环境提供测试数据库密码
./deploy/build.ps1 -Browser -OutputDirectory ./release-win
./deploy/rehearse.ps1
```

不带参数仅构建并运行 MoonBit 测试。-Verify 加 PostgreSQL 和双 Worker 验证，-Browser 还会运行浏览器验证。-OutputDirectory 必须为空缺路径。已构建的 Windows 包包含 api.exe、worker.exe、dist、migrations 和 deploy 文档。若需要单独构建，依次执行以下命令。

```powershell
moon check --target native --deny-warn
moon test --target wasm kernel catalog apps/core-demo
moon test --target native kernel backend catalog connector apps/core-demo apps/audit-verify apps/backup-drill apps/connector-sdk apps/definition-migrate
moon build --target native --release apps/api apps/worker apps/audit-verify apps/backup-drill apps/connector-sdk apps/definition-migrate
npm --prefix apps/console ci
npm --prefix apps/console run build
```

构建控制台时如需在非演示登录页显示企业单点登录入口，可在执行 `npm --prefix apps/console run build` 前设置 `VITE_SSO_LOGIN_URL`（完整登录地址，页面会自动追加当前 `redirect` 回跳参数）。该变量编译进静态产物，修改后需重新构建；Docker/Compose 构建将同名构建参数传给 `web` 阶段。未配置时非演示登录页仅保留“重新连接”入口。

## 二、数据库准备

1. 使用企业维护的 PostgreSQL，建立独立 UTF-8 数据库。启用加密备份、传输加密与访问控制。禁止业务用户直连。迁移在维护窗口由专用迁移管理员执行。003 需要管理角色权限。在共享集群先检查同名 mb_runtime 角色归属和权限。该角色不应拥有其他库的业务权限。
2. 用 psql 连接目标库，核对 current_database()、current_user 和服务地址，并在迁移前确认留有可恢复备份。统一迁移器会按 Bundle 节段顺序拆包，为每个逻辑版本开启独立事务执行、记录原始节段名与 SHA-256 摘要，并在失败时回滚当前事务后停止；同时检查编号连续性、历史摘要、目标数据库和最终表结构。无基线的既有数据库会拒绝自动接管，必须先由两名管理员核对后建立基线。

**禁止直接对 `migrations/baseline_bundle.sql` 执行 `psql -f`，也禁止用 `Get-ChildItem migrations/*.sql` 循环调用 `psql`。** Bundle 内包含多个带 `BEGIN`/`COMMIT` 的历史节段，绕过迁移器直接执行会重复运行非幂等对象变更且不写入 `public.moonbridge_migrations` 账本，导致后续启动报迁移账本不一致。

仓库内执行统一迁移器（在仓库根目录）：

```sh
MB_MIGRATE_EXPECT_DATABASE="$PGDATABASE" MB_MIGRATE_ALLOW_REMOTE=yes node apps/console/migrate.mjs
```

`deploy/build.ps1 -OutputDirectory <dir>` 生成的发布包已内置迁移器与 `migrations/baseline_bundle.sql`。在发布包中首次使用迁移器时安装其独立依赖，然后可在任意工作目录执行：

```powershell
npm --prefix deploy/migration ci --omit=dev --no-audit --no-fund
$env:MB_MIGRATE_EXPECT_DATABASE = $env:PGDATABASE
$env:MB_MIGRATE_ALLOW_REMOTE = 'yes'
node deploy/migration/migrate.mjs
```

3. 为生产服务创建独立 LOGIN，如 bridge_login。不要使用迁移管理员或超级用户运行服务。以交互式密码管理或企业密钥服务配置凭证，将 mb_runtime 角色授给登录用户（迁移器已完成表级授权）。此版本 API 与 Worker 共享一套运行权限，正式扩大范围前可再拆分。
4. 对照身份提供方的真实用户标识登记授权。单点登录使用代理返回的 X-Auth-Request-User 值，必须是稳定、不可重用的企业标识。OIDC 和 MCP 两种入口要映射到同一自然人，才能交接申请。所有授权都有到期时间。

```powershell
# 以下仅为运行角色授权与身份登记（非迁移脚本）
psql -X -v ON_ERROR_STOP=1 -c 'GRANT mb_runtime TO bridge_login'
psql -X -v subject=employee-100 -v department=east -v profile=sales -v days=30 -f deploy/enroll.sql
psql -X -v subject=employee-200 -v department=east -v profile=reviewer -v days=30 -f deploy/enroll.sql
psql -X -v subject=employee-100 -v department=east -v profile=sales -v client=erp-assistant -v agent=reader -v days=7 -f deploy/enroll.sql
```

示例标识必须替换为真实值。可选 profile 有 sales、procurement、reviewer、operator、auditor、designer、publisher。sales 包含客户经营查询和备注预检，若只需要查询，从三组范围移除写能力或在 denied 显式禁止。operator 可管理全实例写开关和处理本部门待核对记录，至少登记两名独立处理人。designer 可草拟和评审他人定义，publisher 可发布和停用。重复登记同一主体和客户端将替换 profile，版本递增使旧授权失效。

授权管理员通过受控迁移修改 bridge.bindings，须保留审批和审计。显式拒绝可以是整个能力，也可以用 sales.customer_month#posted_gross_profit 拒绝毛利。停用一条绑定不会自动停用其他应用。人员离职须同步停用该人员的全部委派。下例使用 psql 变量，执行前核对命中范围。

```sql
BEGIN;
WITH changed AS (
  UPDATE bridge.bindings SET active=false WHERE subject=:'subject' RETURNING id,epoch
)
INSERT INTO bridge.events(actor,ref,action,details)
 SELECT current_user,id::text,'identity.revoke',jsonb_build_object('epoch',epoch) FROM changed;
COMMIT;
```

## 三、配置变量

复制 deploy/.env.example 到受限的 deploy/.env 或由部署系统注入。配置文件不能进入归档、镜像或日志。包含 $、# 等字符的值按 Compose 规则安全引用。环境变量可被有宿主权限的用户读取，须限制运维权限并定期轮换。不要在聊天或命令行参数中填写生产秘密。

原生 API/Worker 对敏感配置同时支持 Docker/Kubernetes 的 `<NAME>_FILE` 秘密文件约定：设置 `<NAME>_FILE` 后从该文件读取秘密并去除末尾 CR/LF，环境变量保持原有语义且不做裁剪。同时设置非空 `<NAME>` 与 `<NAME>_FILE`、文件缺失/不可读、文件为空、包含 NUL 字节或超过 64 KiB 时按对应配置错误失败关闭；未配置时按原规则视为空值。适用变量：`MB_PROXY_SECRET`、`MB_INTROSPECT_SECRET`、`MB_OIDC_LOGIN_CLIENT_SECRET`、`MB_ERP_READ_TOKEN`、`MB_ERP_WRITE_TOKEN`、`MB_ERP_LOOKUP_TOKEN`、`MB_EVENTS_TOKEN`、`MB_MODEL_TOKEN`、`MB_MODEL_CONFIG_KEY`、`MB_REMOTE_WORKER_TOKEN`、`MB_ALERT_WEBHOOK_TOKEN`、`MB_OTLP_TOKEN`（以及下文 Vault 的 `MB_VAULT_TOKEN_FILE`、`MB_MODEL_CONFIG_KEY_WRAPPED_FILE`）。Compose 已为 `api` 与 `worker` 服务透传上述变量对应的 `<NAME>_FILE` 伴生变量（默认空值），`scripts/check-source.mjs` 会解析 Compose 校验每个服务不漏项并与 `.env.example` 保持一致；使用文件注入时只需将秘密文件只读挂载到容器内运行账号可读的路径，并在宿主机 `.env` 中把对应 `<NAME>_FILE` 设为该容器内路径。`remote-worker` Node 容器只接受直接 `MB_REMOTE_WORKER_TOKEN`，在 Compose 中使用令牌文件时仍需同时为该容器提供直接令牌或自定义挂载。启动前仍会按原规则校验长度与格式。
Vault KV v2 秘密引导：配置 `MB_VAULT_ADDR`（仅 HTTPS，拒绝 userinfo、查询串、片段以及回环、链路本地、保留地址；测试模式允许显式回环 HTTP 夹具）、`MB_VAULT_TOKEN`（或 `MB_VAULT_TOKEN_FILE`，至少 20 字符）、`MB_VAULT_SECRET_PATH` 后，API 与 Worker 在启动校验前从 `<MB_VAULT_MOUNT（默认 secret）>/data/<path>` 读取一次 KV v2 秘密对象（可选 `MB_VAULT_NAMESPACE` 与 `MB_VAULT_TIMEOUT_SECONDS`，默认 5 秒、范围 1–30），并仅注入白名单中的 12 个 `MB_*` 秘密变量（`MB_PROXY_SECRET`、`MB_INTROSPECT_SECRET`、`MB_OIDC_LOGIN_CLIENT_SECRET`、`MB_ERP_READ_TOKEN`/`MB_ERP_WRITE_TOKEN`/`MB_ERP_LOOKUP_TOKEN`、`MB_EVENTS_TOKEN`、`MB_MODEL_TOKEN`、`MB_MODEL_CONFIG_KEY`、`MB_REMOTE_WORKER_TOKEN`、`MB_ALERT_WEBHOOK_TOKEN`、`MB_OTLP_TOKEN`）。已在环境变量或 `*_FILE` 中显式提供的变量优先、不会被 Vault 覆盖，`MB_MODE`、`MB_ORIGIN`、`MB_LISTEN` 等运行开关不在白名单内、永不由秘密对象写入进程环境。配置非法、网络/超时/非 200、响应超过 256 KiB、JSON 或 KV v2 结构非法、白名单值非字符串/为空/含 NUL 或对象内没有任何白名单变量时，进程启动失败（`VAULT_CONFIG_INVALID`、`VAULT_UNAVAILABLE`、`VAULT_RESPONSE_INVALID`），不会部分应用；成功时仅记录 `vault.secrets.loaded` 的版本与计数，不记录密钥值。未配置 `MB_VAULT_ADDR` 但设置 Token/`_FILE`、`MB_VAULT_SECRET_PATH`、`MB_VAULT_NAMESPACE` 或非默认 `MB_VAULT_MOUNT`/`MB_VAULT_TIMEOUT_SECONDS` 时按 `VAULT_CONFIG_INVALID` 失败关闭（模板默认值 `secret`/`5` 仍有效），避免 KV 引导被静默跳过。该机制用于配置秘密托管，不替代数据库凭据加密密钥的 KMS/Transit 托管与轮换，也不覆盖 mTLS（见下段 Vault Transit 托管）。
Vault Transit 凭据加密密钥托管与轮换：数据库凭据（模型 API Key、中间件 Secret、服务凭据、远程扫描私钥）仍由 PostgreSQL `pgcrypto` 使用 `MB_MODEL_CONFIG_KEY` 加密，但该对称密钥可以由 Vault Transit 封装托管。配置 `MB_VAULT_ADDR`、`MB_VAULT_TOKEN`（或 `MB_VAULT_TOKEN_FILE`）、`MB_VAULT_TRANSIT_KEY`（密钥名 `[A-Za-z0-9_.-]`，1–64 字符）、可选 `MB_VAULT_TRANSIT_MOUNT`（默认 `transit`）、`MB_VAULT_NAMESPACE` 与 `MB_VAULT_TIMEOUT_SECONDS`，并通过 `MB_MODEL_CONFIG_KEY_WRAPPED`（或 `MB_MODEL_CONFIG_KEY_WRAPPED_FILE`）提供 `vault:vN:<base64>` 密文后，API 与 Worker 在启动校验前调用 Transit `decrypt` 解出密钥并注入 `MB_MODEL_CONFIG_KEY`；解出值必须为 32–128 个可打印 ASCII 字符；未启用 Transit 时显式 `MB_MODEL_CONFIG_KEY`（含 `_FILE`）同样在 API/Worker 启动与读取时校验该格式，生产模式缺失或任意模式配置非法以 `MODEL_CONFIG_KEY_REQUIRED` 失败关闭。显式 `MB_MODEL_CONFIG_KEY`（环境变量、`*_FILE` 或 KV v2 引导注入）与封装密钥互斥，同时配置会失败关闭；仅配置其中一项也失败（`KMS_CONFIG_INVALID`）。Transit 请求复用 Vault 的 HTTPS/地址策略与出站 DNS 校验及地址钉扎，响应上限 64 KiB，传输/超时/非 200 返回 `KMS_UNAVAILABLE`，畸形响应或非法密钥返回 `KMS_RESPONSE_INVALID`，任何失败都不会设置或部分覆盖 `MB_MODEL_CONFIG_KEY`；成功仅记录 `vault.transit.key.loaded` 的密文版本号，不记录密钥值。轮换分为 KEK 版本轮换与对称 DEK 轮换：① KEK 版本轮换：执行 `vault write -f transit/keys/<key>/rotate`；运行 `MB_VAULT_ADDR=... MB_VAULT_TOKEN=... MB_VAULT_TRANSIT_KEY=<key> MB_MODEL_CONFIG_KEY_WRAPPED='vault:vN:...' api vault-rewrap`（容器内执行 `/app/api vault-rewrap`），输出 `{"ok":true,"ciphertext":"vault:vM:...","fromVersion":N,"toVersion":M}`，失败时 `{"ok":false,"error":"CODE"}` 且退出码非 0；将新密文写入 `MB_MODEL_CONFIG_KEY_WRAPPED`（或其 `_FILE`/秘密管理配置）并重启 API/Worker。Transit 解密兼容旧版本密文，因此更新配置前可平滑回退。② 对称 DEK 轮换（数据库现存行）：先停止 API/Worker，避免旧密钥继续写入；以 `MB_MODEL_CONFIG_KEY`（或 `_FILE`/Vault Transit 引导解出的当前密钥）提供当前 DEK，以 `MB_MODEL_CONFIG_KEY_NEXT`（或 `MB_MODEL_CONFIG_KEY_NEXT_FILE`，32–128 个可打印 ASCII 字符）提供目标 DEK；先执行 `api credential-reencrypt --dry-run` 核对 `total` 与分表计数，再执行 `api credential-reencrypt`。命令在单事务内以 `SHARE ROW EXCLUSIVE` 锁定 `bridge.model_providers`、`bridge.model_configs`、`bridge.middleware_configs`、`bridge.service_catalog`、`bridge.remote_source_configs`，按 100 行分批用当前密钥解密并以目标密钥重加密，任一配置、解密或数据库错误均返回 `{"ok":false,"error":"CODE"}`、退出码非 0 并完整回滚；成功返回 `{"ok":true,"dryRun":false,"total":N,"tables":{...}}`，不输出密钥或明文。完成后将运行时 `MB_MODEL_CONFIG_KEY`（或经 Transit 重新封装的新 `MB_MODEL_CONFIG_KEY_WRAPPED`）切换为目标 DEK 并启动 API/Worker；重跑已退役的当前密钥会失败关闭且不改动任何行。仅启用 Transit 时可不配置 `MB_VAULT_SECRET_PATH`（KV v2 引导自动跳过；未配置 Transit 时缺少路径仍按 `VAULT_CONFIG_INVALID` 失败关闭）。该机制已覆盖单活动 DEK 的 KEK 版本轮换与数据库重加密；按租户独立密钥与 mTLS 仍需后续实施。

| 变量 | 用途与边界 |
|---|---|
| PGHOST、PGPORT、PGDATABASE、PGUSER、PGPASSWORD | libpq 使用的连接参数。远程库强制 PGSSLMODE=verify-full，PGSSLROOTCERT 指向可信 CA。Compose 的 PG_CA_FILE 为宿主机 CA 绝对路径 |
| MB_LIBPQ | Windows 中 libpq.dll 完整可信路径，配套依赖 DLL 保持在 PostgreSQL bin 目录。Linux 使用 libpq.so.5 |
| MB_MODE、MB_LISTEN、MB_HTTP_LOG | 生产设 production，默认仅 127.0.0.1:8321。Compose 内部端口不映射到公网。test 只允许回环 API，绝不在生产启用。`MB_LISTEN` 未配置默认 `127.0.0.1:8321`，须为规范化的 IP:端口字面量（IPv6 使用方括号），拒绝主机名、空白/控制字符、前导零、端口 0 与超过 65535，非法值使 API 启动失败 `LISTEN_CONFIGURATION_INVALID`；test 模式仅允许 `127.0.0.1:<port>`，否则 `TEST_LOOPBACK_ONLY`。`MB_HTTP_LOG=true` 时 API 在标准输出记录 HTTP 方法与路由路径（默认 false，不记录请求体与查询串）。`MB_HTTP_LOG` 仅接受 `true`/`false`（未设置或空白按 false），其他拼写使 API 启动失败 `HTTP_LOG_INVALID` |
| MB_SHUTDOWN_DRAIN_SECONDS、MB_SHUTDOWN_GRACE_SECONDS | API 收到 SIGTERM/SIGINT（Windows 控制台关闭事件）后的优雅停机窗口。进入停机后 `/ready` 返回 503 `draining`，现有请求在 drain 窗口内继续处理，窗口结束后新请求返回 503 `SHUTTING_DOWN`，监听器在在途请求清零或 grace 超时后关闭并记录 `api.shutdown` 事件；已在途的请求在 grace 内完成，不因信号被直接取消。drain 取 0–30 秒（生产默认 5，test 默认 0），grace 取 1–120 秒（默认 30），非法/越界值使 API 启动失败 `SHUTDOWN_CONFIG_INVALID`；两者之和须小于 Compose `stop_grace_period`（默认 45s）或编排平台终止等待时间 |
| MB_ORIGIN、MB_PROXY_SECRET | 外部 HTTPS 源，不带末尾斜线。API 启动校验精确源格式（拒绝路径、末尾斜线、查询串、片段、userinfo、回环/链路本地/元数据主机；测试模式仅额外允许显式端口回环 HTTP 夹具），非法值以 `ORIGIN_CONFIGURATION_INVALID` 失败关闭。代理共享秘密使用至少 32 字节的随机值编码为十六进制，仅代理和 API 持有；生产模式缺少或不足 32 字符、或任意模式配置了冲突/不可读/过短的秘密来源时，API 启动以 `PROXY_CONFIGURATION_REQUIRED` 失败关闭。禁止不可信输入进入 nginx 配置 |
| MB_PUBLIC_HOST | 不带协议和路径的公开主机名。nginx 拒绝其他 Host，MB_ORIGIN 必须与该主机及实际 HTTPS 端口一致 |
| MB_ISSUER、OIDC_CLIENT_ID、OIDC_CLIENT_SECRET、OIDC_COOKIE_SECRET、OIDC_EMAIL_DOMAIN | 企业身份源及 oauth2-proxy 注册配置。配置后的 MB_ISSUER 须为安全 HTTPS URL（无凭据、查询串、片段、回环/链路本地/元数据主机），否则 API 启动失败 `ISSUER_CONFIGURATION_INVALID`；未配置时 MCP 保持不可用。cookie 密钥用符合该代理要求的独立 32 字节随机密钥。回调路径 /oauth2/callback |
| MB_INTROSPECT_URL、MB_INTROSPECT_ID、MB_INTROSPECT_SECRET | MCP 的 HTTPS 令牌内省端点，使用独立客户端 Basic 凭证。需返回 active、iss、aud、exp、scope、sub、client_id；aud 包含外部源加 /mcp，scope 包含 moonbridge。API 启动时对已配置的内省端点做静态校验（MB_ISSUER 必须为 HTTPS，内省 URL 须通过出站地址策略，客户端 ID 非空且无控制字符，密钥至少 16 字符且无控制字符；变量与 `_FILE` 互斥），部分或不安全配置以 `OAUTH_CONFIG_INVALID` 失败关闭，未配置时生产 MCP 保持不可用并在请求时返回 `OAUTH_UNAVAILABLE` |
| MB_OIDC_JWKS_URL、MB_OIDC_ISSUER、MB_OIDC_AUDIENCE、MB_OIDC_SCOPE、MB_OIDC_CLIENT_CLAIM、MB_OIDC_SUBJECT_CLAIM、MB_OIDC_CACHE_SECONDS、MB_OIDC_STALE_IF_ERROR_SECONDS | 可选：配置 MB_OIDC_JWKS_URL 后，MCP 生产请求中形如 JWT 的 Bearer 令牌改为本地 RS256/JWKS 验证，不再依赖内省端点；不透明令牌在有 MB_INTROSPECT_URL 时仍走内省。JWKS 地址必须 HTTPS 且经出站 DNS 校验与地址钉扎；issuer 默认取 MB_ISSUER，也可用 `MB_OIDC_ISSUER` 覆盖但须为 HTTPS 且拒绝 userinfo、查询串、片段与回环/链路本地/云元数据主机（启动失败 `ISSUER_CONFIGURATION_INVALID`），audience 默认 MB_ORIGIN+/mcp，scope 默认 moonbridge。令牌需包含 iss、aud、exp、scope、sub、client_id（RFC 9068），并映射到唯一有效非控制台 Binding；签名无效、过期、未知 kid、弱密钥（<2048 位）与非 RS256 算法均失败关闭。缓存 30–3600 秒、失败宽限 900 秒默认且不得越界；即使未配置 MB_OIDC_JWKS_URL，audience/scope/claim/缓存调优变量的非法值也在 API 启动时以 `OAUTH_CONFIG_INVALID` 失败关闭（模板默认值保持有效） |
| MB_OIDC_AUTHORIZE_URL、MB_OIDC_TOKEN_URL、MB_OIDC_LOGIN_CLIENT_ID、MB_OIDC_LOGIN_CLIENT_SECRET、MB_OIDC_LOGIN_SCOPE、MB_OIDC_LOGIN_SUBJECT_CLAIM、MB_OIDC_LOGIN_POST_PATH、MB_OIDC_LOGIN_TTL_SECONDS、MB_OIDC_SESSION_TTL_SECONDS | 可选：原生 OIDC Authorization Code + PKCE 交互登录编排（`GET /api/v1/auth/oidc/login`、`GET /api/v1/auth/oidc/callback`、`POST /api/v1/auth/oidc/logout`）。需同时配置 MB_OIDC_ISSUER 与 MB_OIDC_JWKS_URL；授权、令牌与 JWKS 端点须 HTTPS 且拒绝 userinfo、查询串、片段、回环、链路本地与云元数据地址（test 模式允许显式端口回环 HTTP 夹具）。state 单次使用并以 HttpOnly SameSite=Lax Cookie 绑定浏览器，PKCE 使用 S256；回调经出站 DNS 校验与地址钉扎换取令牌，本地验证 RS256 ID Token 的 iss、aud/client、azp、exp/nbf/iat、nonce 与登录声明，仅当存在有效 console Binding 时签发哈希存储的不透明 HttpOnly 会话 Cookie；回调重定向仅允许同源绝对路径。缺失或不安全的配置（包括仅配置 `MB_OIDC_LOGIN_CLIENT_SECRET` 或其 `_FILE`）使 API 启动失败 `OAUTH_CONFIG_INVALID`，未配置时上述端点返回 `OAUTH_LOGIN_DISABLED`；仅保留作用域、回调路径与 TTL 等默认值不会启用登录。默认 Compose 仍由 oauth2-proxy 承担浏览器登录；启用原生登录时入口须允许 `/api/v1/auth/oidc/*` 公开访问、向 API 透传 `Cookie` 并由 `POST /api/v1/auth/oidc/logout` 退出，切换前在目标环境完成 IdP 验收 |
| MB_ERP_ID、MB_ERP_URL | 固定环境实例标识及 HTTPS 服务根路径。API 和 Worker 使用相同 ID。更换目标必须更换 ID，旧目标未决单查清前不要切换。Worker 在所有模式下校验自身 URL（生产仅 HTTPS，测试模式允许显式回环 HTTP 夹具，非法时 `ERP_HTTPS_REQUIRED`） |
| MB_ERP_READ_TOKEN、MB_ERP_WRITE_TOKEN、MB_ERP_LOOKUP_TOKEN | Worker 独占，至少 24 字符的独立凭证。按读取预检、条件写、只读流水分开。API 不配置 ERP 令牌；Worker 启动要求非本地演示模式具备 `MB_ERP_ID` 与合法读令牌（`ERP_NOT_CONFIGURED`），`verified` 写契约要求写/查证令牌均合法且三者互不相同（`SEPARATE_WRITE_KEYS_REQUIRED`），`manual` 模式下已配置的写/查证令牌来源同样校验（`ERP_CONFIGURATION_INVALID`） |
| MB_WRITE_CONTRACT | 默认 manual。仅当 ERP 通过 [契约测试](ERP.md) 后设 verified。数据库 writes 初始为 false，需运维人员再显式开启。仅接受 `manual`/`verified`（未设置或空白按 manual，允许首尾空白），大小写错误或其他拼写使 API 与 Worker 启动失败 `WRITE_CONTRACT_INVALID`，避免已启用 verified 的部署被静默降级或跳过 Worker 的独立写凭证校验 |
| MB_MODEL_ENABLED、MB_MODEL_URL、MB_MODEL_NAME、MB_MODEL_TOKEN、MB_MODEL_CONFIG_KEY | 模型默认关闭。管理员可在「模型配置」维护多个 OpenAI 兼容远程 API 或回环 Ollama，执行启停、连接测试、默认切换和非默认项删除，密钥分别加密存入 PostgreSQL且不回显；生产必须配置至少 32 字符的随机 MB_MODEL_CONFIG_KEY（32–128 个可打印 ASCII 字符），API/Worker 启动与每次读取凭据密钥时均校验，生产缺失或配置非法以 `MODEL_CONFIG_KEY_REQUIRED` 失败关闭。环境变量仅作为无页面配置时的回退：`MB_MODEL_ENABLED` 仅接受 `true`/`false`（未设置等同 false），启用时要求 `MB_MODEL_URL` 通过出站地址策略（远程 OpenAI 兼容端点须公网 HTTPS，回环 HTTP 仅作 Ollama）、`MB_MODEL_NAME` 非空且不超过 190 字符，远程端点令牌须为 24–4096 个无空白可打印 ASCII（回环 Ollama 可省略，可用 `MB_MODEL_TOKEN_FILE` 注入），任一缺失、畸形或 `MB_MODEL_TOKEN` 与 `_FILE` 冲突均在 API/Worker 启动时以 `MODEL_CONFIGURATION` 失败关闭，避免运行期逐请求报错；模型只接收近期会话、脱敏问题、权限内能力及知识，服务端重新校验计划，写操作仍只能预检 |
| MB_MODEL_COST_INPUT_MICROS_PER_MILLION、MB_MODEL_COST_OUTPUT_MICROS_PER_MILLION、MB_MODEL_MONTHLY_BUDGET_MICROS | 可选模型成本治理（微美元/百万 token；预算单位微美元，0 表示不限制）。成功模型调用按供应商返回的 usage 记录 token 与估算成本到 `bridge.model_usage`（缺失或畸形 usage 时按字符估算并标记 `estimated`，不保存提示词/回答/密钥）；达到月度预算 80% 产生 `MODEL_BUDGET_WARNING`，达到或超过预算产生 `MODEL_BUDGET_EXCEEDED` 并阻断新的模型调用（`MODEL_BUDGET_EXCEEDED`，调用方回退本地规划），`/api/v1/metrics` 返回 `modelMonthly*` 与 `modelCost`，OTLP 导出月度成本与 token 指标。非法配置使 API/Worker 启动失败 `COST_CONFIG_INVALID` |
| MB_OUTBOUND_MAX_CONCURRENCY、MB_OUTBOUND_FAILURE_THRESHOLD、MB_OUTBOUND_COOLDOWN_SECONDS、MB_OUTBOUND_RATE_LIMIT_PER_MINUTE、MB_OUTBOUND_SHARED_RATE_LIMIT、MB_OUTBOUND_SHARED_CIRCUIT、MB_OUTBOUND_SHARED_BULKHEAD、MB_OUTBOUND_BULKHEAD_LEASE_SECONDS | 出站 HTTP 依赖（ERP 连接器、通用接口服务、模型供应商、远程 Worker）按目标源站的并发舱壁、失败熔断与可选每分钟配额。并发默认 16（1–128），连续失败阈值默认 5（1–100），冷却默认 30 秒（1–3600），限流默认 0 关闭（0–100000），共享限流、共享熔断与共享舱壁默认 false（true/false/1/0），共享舱壁租约默认 300 秒（30–3600，应大于最长出站调用超时）。仅 5xx、超时与传输异常计入熔断，4xx 视为上游可达；熔断打开返回 `OUTBOUND_CIRCUIT_OPEN`（503）、并发饱和返回 `OUTBOUND_BULKHEAD_FULL`（503）且不计入熔断、配额超限返回 `OUTBOUND_RATE_LIMITED`（429）；非法配置使 API/Worker 启动失败 `OUTBOUND_CONFIG_INVALID`。默认舱壁与统计按实例保存；默认熔断状态按实例保存，启用 `MB_OUTBOUND_SHARED_CIRCUIT` 后熔断状态与单个半开探测租约经 `bridge.outbound_circuits`（迁移 037）跨实例共享，探测租约等于冷却时长、实例崩溃后可回收，本地舱壁/配额拒绝会释放未执行的探测租约，存储异常返回 `OUTBOUND_GUARD_UNAVAILABLE`（503）失败关闭，回写失败计入 `sharedWriteFailures`；启用 `MB_OUTBOUND_SHARED_RATE_LIMIT` 且配额大于 0 时，每分钟配额经 `bridge.outbound_rate_windows`（迁移 036）跨实例共享，存储异常同样失败关闭；启用 `MB_OUTBOUND_SHARED_BULKHEAD` 后并发槽位租约经 `bridge.outbound_bulkhead_slots`（迁移 038）跨实例共享，租约由 `MB_OUTBOUND_BULKHEAD_LEASE_SECONDS` 控制、实例崩溃后过期自动回收，后续配额拒绝或共享熔断探测被拒时释放已占用的槽位，存储异常返回 `OUTBOUND_GUARD_UNAVAILABLE`（503）失败关闭，槽位释放失败计入 `sharedWriteFailures`；Worker 定期清理过期窗口、过期舱壁租约与 24 小时未更新的熔断行。`/api/v1/metrics` 返回 `outboundGuard` 快照（含 `config.sharedRateLimit`、`config.sharedCircuit`、`config.sharedBulkhead`、`config.bulkheadLeaseMs`、`rejected.sharedUnavailable` 与 `sharedWriteFailures`） |
| MB_VAULT_TRANSIT_MOUNT、MB_VAULT_TRANSIT_KEY、MB_MODEL_CONFIG_KEY_WRAPPED | 可选 Vault Transit 封装凭据加密密钥。设置 `MB_VAULT_TRANSIT_KEY` 后，API/Worker 启动时用 `MB_MODEL_CONFIG_KEY_WRAPPED`（或 `_FILE`）的 `vault:vN:<base64>` 密文调用 Transit `decrypt` 注入 `MB_MODEL_CONFIG_KEY`，与显式明文密钥互斥，任一失败按 `KMS_CONFIG_INVALID`/`KMS_UNAVAILABLE`/`KMS_RESPONSE_INVALID` 失败关闭；`api vault-rewrap` 用于密钥版本轮换（不输出明文密钥），`api credential-reencrypt [--dry-run]` 用于对称 DEK 轮换并重加密数据库现存凭据行（需停止 API/Worker，目标密钥由 `MB_MODEL_CONFIG_KEY_NEXT`/`_FILE` 提供，失败单事务回滚且不输出密钥）。未配置 `MB_VAULT_TRANSIT_KEY` 时保留非默认 `MB_VAULT_TRANSIT_MOUNT` 会以 `KMS_CONFIG_INVALID` 失败关闭（模板默认 `transit` 保持有效） |
| MB_EVENTS_URL、MB_EVENTS_TOKEN | 可选 HTTPS 事件接收端（仅 Worker 使用），需 JSON 回传同一 eventId。URL 须通过出站 URL 策略（HTTPS，拒绝 userinfo、查询串/片段、回环、链路本地与云元数据地址；test 模式允许显式端口的回环 HTTP 夹具）；令牌至少 24 字符且须为无空白可打印 ASCII，可用 `MB_EVENTS_TOKEN_FILE` 注入秘密文件。Worker 启动时以与发送路径相同的规则校验，URL 非法、令牌非法、两者同时提供或只配令牌不配 URL 均以 `EVENTS_CONFIG_INVALID` 失败关闭，避免配置错误一直静默重试并把 outbox 事件耗尽成死信；两者都留空表示关闭，事件仍落库，需监控存储增长 |
| MB_REMOTE_WORKER_URL、MB_REMOTE_WORKER_TOKEN | 可选远程扫描 Worker（API 与 Worker 共用）。URL 允许 HTTPS（拒绝回环、链路本地、云元数据与 userinfo/查询串/片段）或仅指向内部 `http://remote-worker:3211` 与显式端口的回环地址；令牌须为 32–512 个无空白可打印 ASCII 字符，支持 `MB_REMOTE_WORKER_TOKEN_FILE` 秘密文件。remote-worker Node 进程启动前校验 `MB_REMOTE_WORKER_PORT`（未设置或为空默认 3211，否则须为 1–65535 的十进制整数）与直接提供的 `MB_REMOTE_WORKER_TOKEN`（32–512 个无空白可打印 ASCII 字符），非法配置在监听端口前非零退出。URL 与令牌都未配置时远程扫描保持关闭（调用时返回 `REMOTE_WORKER_CONFIGURATION`）；仅配置令牌而未配置 URL 时使用回环默认 `http://127.0.0.1:3211`；只配置 URL 不配置令牌、变量与 `_FILE` 同时设置、URL 或令牌非法均在 API/Worker 启动时以 `REMOTE_WORKER_CONFIGURATION` 失败关闭 |
| MB_TOOL_PROMOTE_CALLS | 临时动态工具进入独立人工审核所需的成功调用次数，默认 20，允许范围 1–100000；非法值使 API/Worker 启动失败 `TOOL_CONFIG_INVALID`。沙箱未通过、已驳回、已停用或契约漂移未重新验证的工具不能调用 |
| MB_WORKER_ID、MB_BUILD_VERSION | MB_WORKER_ID 为可选 Worker 稳定实例标识，用于心跳监控，副本之间必须不同，未配置或空白时自动生成；配置值须为 1–64 个无空白可打印 ASCII 字符，否则 API/Worker 启动失败 `WORKER_ID_INVALID`。MB_BUILD_VERSION 用于健康/就绪响应、Worker 心跳与 OTLP scope，未配置或空白按 `1.0.0`，配置值须为 1–64 个无空白可打印 ASCII 字符（允许首尾空白并规范化），否则启动失败 `BUILD_VERSION_INVALID` |
| MB_WORKER_HEARTBEAT_TTL_SECONDS | 可选 Worker 心跳保留窗口（秒，60–86400，默认 600；API 与 Worker 都读取）。心跳由独立后台协程每 5 秒写入（不受长任务执行阻塞），超过 15 秒未更新计为陈旧；超过保留窗口的心跳行由 Worker 每 30 秒清理，且不再计入 `/api/v1/metrics` 的 `workers`/`staleWorkers`，避免重启、崩溃或缩容后的旧实例永久触发 `STALE_WORKERS` 告警（迁移 046 为 `bridge.worker_heartbeats` 增加 `seen_at` 索引与运行时 `DELETE` 授权）。非法值使 Worker 启动与 `/api/v1/metrics` 以 `WORKER_HEARTBEAT_TTL_INVALID` 失败关闭 |
| MB_EXPECT_DATABASE、MB_AUDIT_ARCHIVE_DIR | 审计归档防误连校验和绝对归档目录。目录位于加密受控存储，执行 node deploy/audit-archive.mjs 后生成本地 JSONL、SHA-256 和数据库清单；离线校验、保留策略评估与到期清理使用发布包内的 audit-verify（Windows 为 audit-verify.exe），见下文“审计归档离线校验与保留清理” |
| MB_ALERT_WEBHOOK_URL、MB_ALERT_WEBHOOK_TOKEN | 可选外部告警 Webhook（仅 Worker 使用）。URL 须为 HTTPS 且拒绝 userinfo、查询串/片段、回环、链路本地与云元数据地址（test 模式允许显式端口的回环 HTTP 夹具）；Token 至少 24 字符并作为 Bearer 头发送。配置后 Worker 每 30 秒复算与 `/api/v1/metrics` 一致的告警，每个 firing 告警活动期仅发送一次，失败按 30/60/120/240/480 秒退避重试 5 次，解除后再次触发生成新的 `notificationId`。Worker 将不含地址与令牌的配置状态（configured/valid/reason）持久化在 `bridge.settings.alert_webhook`（迁移 042），供 API `/api/v1/metrics` 在环境分离部署下返回 `alertWebhook`；仅提供 Token/`_FILE` 而缺少 URL 时同样以 `ALERT_WEBHOOK_CONFIG_INVALID` 失败关闭，配置状态返回 `configured=false/valid=false/reason=URL_REQUIRED`；非法配置使 Worker 启动失败并返回 `ALERT_WEBHOOK_CONFIG_INVALID` |
| MB_OTLP_ENDPOINT、MB_OTLP_TOKEN、MB_OTLP_SERVICE_NAME、MB_OTLP_INTERVAL_SECONDS | 可选 OpenTelemetry OTLP/HTTP JSON 导出。`MB_OTLP_ENDPOINT` 为 HTTPS 基地址（可带 `/v1/traces` 等后缀，自动归一化），拒绝 userinfo、查询串/片段、回环、链路本地与云元数据地址（test 模式允许显式端口的回环 HTTP 夹具），并经出站 DNS 校验与地址钉扎；可选 Token 至少 24 字符并作为 Bearer 头发送；服务名默认 `moonbridge`，Worker 导出间隔默认 60 秒（5–3600）。API 将每个已完成 JSON 请求的 SERVER span（沿用 traceparent，UUID 路径段归一化为 `{id}`，5xx 标记 ERROR）导出至 `/v1/traces`，Worker 将运行指标与告警 gauge 导出至 `/v1/metrics`；仅提供 Token/`_FILE` 而缺少 `MB_OTLP_ENDPOINT`，或未启用导出时服务名非法，同样以 `OTLP_CONFIG_INVALID` 失败关闭；配置非法使进程启动失败并返回 `OTLP_CONFIG_INVALID` |

## 委派调用与自研工具边界

Worker 在每次 ERP、注册接口和动态工具调用前，按当前 Binding 签发最长 60 秒、限定 audience 和 scope 的随机委派令牌。下游必须验证 `X-MoonBridge-Delegation`，不能仅信任请求体中的 actor。参与方使用自己的服务 ID 和目录凭证调用 `POST /api/v1/delegation/introspect`，请求头为 `X-MoonBridge-Service-Id`、`X-MoonBridge-Service-Secret`，JSON 为 `{ "token": "...", "audience": "服务ID" }`。内省同时校验有效期、撤权、Binding epoch 和当前 scope。旧系统的 Authorization 服务凭证保持兼容，但不能替代最终用户委派校验，原始令牌不得写日志。下游参考拦截器位于 `examples/moonbridge-service-sdk/index.mjs`。

`/api/v1/token/exchange` 兼容自定义 JSON 和 RFC 8693 风格的 JSON/表单请求。标准调用使用 `grant_type`、`subject_token`、`subject_token_type`、`requested_token_type`、`audience`、`scope`；`subject_token` 必须与当前 Authorization 一致。`/api/v1/delegation/revoke` 可撤销当前身份签发的令牌。

AI 自研工具仅支持 `moonbridge-tool/v1` 数据型 DSL 的 `interface`、`project`、`limit` 指令。接口必须已发布且为只读，全部接口在首次网络调用前预检，运行中再次鉴权。沙箱最多 8 步、3 个接口、16 KiB 输入、64 KiB 输出和 100 行限制，Worker 另有超时；没有依赖安装或任意代码执行入口。归档工具可由创建人或拥有 publish 权限的管理员通过 `/api/v1/tools/suspend` 停用；接口升级后必须通过 `/api/v1/tools/revalidate` 重新验证并再次独立审核。

Genero SOAP 发布前必须在响应映射中确认 `operation`、`namespace`、`itemTag`、`departmentField` 和 `endpointVerified:true`。适配器支持有界嵌套条目和点路径部门校验；SOAP 与普通 JSON 均在返回前逐行复核部门。MTOM 按原始字节解析并限制 part、响应和附件大小，默认只返回元数据与 SHA-256。厂商私有压缩、加密、签名或流式大附件仍需专用适配器。

## 四、启动

**Windows 原生包**　把 dist 静态文件放在受控企业入口之后，配置独立服务账号，在两个独立前台会话或服务管理器分别运行 api.exe 和 worker.exe。两者分别注入上表中需要的变量。Windows 服务宿主须能管理普通命令行程序，配置自动重启与日志收集。Worker 可启动多个实例，不要把 API 进程当作 Worker。身份代理配置参考 nginx.conf.template，Windows 须替换容器内 DNS。只有反向代理可到达 API，必须移除客户端的身份头后重新注入经过验证的主体与共享秘密，POST 保留真实 Origin。不能让客户端接触共享秘密。

**Linux x86-64 容器候选配置**　使用源代码根目录的 deploy/Dockerfile 与 deploy/compose.yaml。依赖企业提供的外部 PostgreSQL、身份服务、ERP 适配和 TLS 入口。只将 127.0.0.1:8080 交给同机 HTTPS 入口。入口需验证 Host、保留 Origin、设置 Host、丢弃伪造转发头、禁用写入重试，限制连接与请求速率。不要直接公开 8321。跨主机内部通信须加密。以下流程在目标 Linux 环境执行，当前 Windows 机器没有容器引擎。

```sh
docker compose --env-file deploy/.env -f deploy/compose.yaml config --quiet
docker compose --env-file deploy/.env -f deploy/compose.yaml build --pull
docker compose --env-file deploy/.env -f deploy/compose.yaml up -d --scale worker=2
docker compose --env-file deploy/.env -f deploy/compose.yaml ps
docker compose --env-file deploy/.env -f deploy/compose.yaml exec api curl -fsS http://127.0.0.1:8321/ready
```

Compose 会将 `.env.example` 中 `api`/`worker` 使用的成本治理与出站保护变量（`MB_MODEL_COST_*`、`MB_MODEL_MONTHLY_BUDGET_MICROS`、`MB_OUTBOUND_*`）以及 `MB_HTTP_LOG` 透传到容器；多副本部署时在 `deploy/.env` 中设置 `MB_OUTBOUND_SHARED_RATE_LIMIT=true`、`MB_OUTBOUND_SHARED_CIRCUIT=true`、`MB_OUTBOUND_SHARED_BULKHEAD=true`（共享配额需同时配置大于 0 的 `MB_OUTBOUND_RATE_LIMIT_PER_MINUTE`）即可启用跨 API/Worker 实例的共享状态。`MB_WORKER_ID` 未配置时由 Worker 启动时自动生成，伸缩副本时不要统一固定为同一个值。

上线前使用企业可信制品仓库复核编译器、依赖和基础镜像来源，锁定镜像摘要，扫描运行镜像。先验证无权限身份被拒绝，再以两个不同人员身份走读写，并检查企业身份服务退出与撤权。MCP 受保护资源发现路径为 /.well-known/oauth-protected-resource/mcp，采用 [MCP 授权](https://modelcontextprotocol.io/specification/2025-11-25/basic/authorization)；令牌校验支持 [RFC 7662](https://www.rfc-editor.org/rfc/rfc7662) 内省或配置 MB_OIDC_JWKS_URL 后的本地 RS256/JWKS JWT 验证（RFC 9068 访问令牌），两者均失败关闭。工作台依赖 [oauth2-proxy 配置](https://oauth2-proxy.github.io/oauth2-proxy/configuration/overview/)，需确认真实代理返回的主体字段。尚未验证具体企业 IdP。

多部门用户使用独立 Binding。代理透传 `X-MoonBridge-Department`，后端只接受该主体已经授权的部门，控制台切换部门后重新加载。通用接口在生产环境先保存 pending 草稿，经过验证、另一人员复核和发布后才替换线上定义，复核期间旧定义继续执行。助手和编排规划由 Worker 异步执行，浏览器使用 planningRunId 恢复原任务。

OpenAPI 由 `deploy/openapi-routes.json` 与 `deploy/openapi.yaml` 共同维护，公开的 OIDC 登录路由与 MCP 元数据路由同时纳入 `deploy/route-coverage.mjs` 的代码路由覆盖校验；修改路由清单后执行 `node deploy/generate-openapi.mjs`，CI 使用 `--check` 防止漂移。

生产构建建议通过 `DEBIAN_IMAGE`、`NODE_IMAGE`、`NGINX_IMAGE` 和 `OAUTH2_PROXY_IMAGE` 指定企业批准的完整镜像摘要。未指定时使用开发标签，不能据此认为上游已锁定。Docker Hub 认证在本次环境不可达，未写入无法验证的摘要。MoonBit 工具包和 core 已在两个 Dockerfile 中固定 SHA-256，升级版本时必须同时复核并更新摘要。

## 五、监控和应急

- /health 用于进程检查，/ready 检查数据库，授权的 /api/v1/metrics 返回任务状态、未知单最早时间、死信、写入开关、队列与未决时长（`oldestQueuedAgeSeconds`、`oldestUnknownAgeSeconds`），并附带运行告警评估结果（`alerts`、`alertSummary`、`alertThresholds`）与告警投递状态（`alertDeliveries` 的 active/pending/delivered/exhausted 计数及 resolved24h/delivered24h/failed24h、lastAttemptAt、lastNotifiedAt），以及不返回地址或令牌的告警 Webhook 配置状态（`alertWebhook` 的 configured/valid/reason，由 Worker 持久化在 `bridge.settings.alert_webhook` 并由 API 读取，迁移 042）。监控数据库存储、队列延迟、最早未决时间和 Worker 存活。`workers` 与 `staleWorkers` 仅统计心跳保留窗口内的心跳行（`MB_WORKER_HEARTBEAT_TTL_SECONDS`，默认 600 秒），窗口外的心跳行由 Worker 清理，因此重启或缩容后的旧实例不会永久触发 `STALE_WORKERS` 告警。告警阈值通过 `MB_ALERT_*` 配置（默认：staleWorkers=1、outboxBacklog=100、deadLetters=1、unresolved=5、queueAgeSeconds=300、unknownAgeSeconds=900、auditArchiveFailures=1），任何非正整数或越界值都会以 `ALERT_CONFIG_INVALID` 失败关闭。模型成本治理在同一快照中返回 `modelCost`、`modelMonthlyCalls`、`modelMonthlyTotalTokens`、`modelMonthlyCostMicros` 与预算利用率，预算阈值随 `MB_MODEL_MONTHLY_BUDGET_MICROS` 生效。配置 `MB_ALERT_WEBHOOK_URL` 与 `MB_ALERT_WEBHOOK_TOKEN` 后 Worker 通过持久化表 `bridge.alert_deliveries`（迁移 033）向外部告警通道推送 `moonbridge-alert-notification/1` JSON，按告警活动期去重并带 `notificationId` 与有界重试；配置非法时 Worker 以 `ALERT_WEBHOOK_CONFIG_INVALID` 失败关闭。每次投递结果（notified/failed/exhausted/resolved/requeued）写入 `bridge.alert_delivery_history`（迁移 043，仅保存告警码、通知编号、事件、尝试次数与错误码，不保存地址、令牌或载荷正文；保留 30 天，Worker 每小时有界清理），`GET /api/v1/alerts/deliveries` 在明细之外返回 `history`（24 个 UTC 整点小时桶 `buckets`、汇总 `totals` 与 `(at,id)` 游标分页的 `recent`，默认每页 50 条、`limit` 1–200，响应带 `nextCursor`/`hasMore`/`recentLimit`），并接受可选查询参数 `code`、`event`（notified/failed/exhausted/resolved/requeued）、`before`（上一页游标）与 `limit` 筛选趋势、汇总与原始事件；非法、重复或未知参数返回 422 `ALERT_QUERY_INVALID`，响应 `filters` 回显实际筛选，`alert.delivery.view` 审计记录筛选与分页参数；`GET /api/v1/alerts/deliveries/export` 接受 `code`/`event` 筛选与可选的 `before`（上一批游标）与 `limit`（每批 1–5000，默认 5000），按筛选服务端分批导出全部历史事件 CSV（响应返回 `csv`/`rowCount`/`maxRows`/`limit`/`nextCursor`/`hasMore`/`truncated`/`retentionDays`/`filters`，CSV 带 UTF-8 BOM、RFC 4180 转义与表格公式注入中和；`hasMore` 为 true 时以 `nextCursor` 作为下一批 `before` 继续导出，`truncated` 仅在达到单批 5000 条上限且仍有更多数据时为 true），并记录 `alert.delivery.export` 审计（含筛选、游标、批次大小、条数与是否继续）。响应头 `traceparent` 按 W3C Trace Context 生成或沿用上游 trace-id，便于接入 OpenTelemetry 采集器；配置 `MB_OTLP_ENDPOINT` 后 API 与 Worker 分别向 `<endpoint>/v1/traces` 与 `<endpoint>/v1/metrics` 导出 OTLP/HTTP JSON（配置非法启动失败 `OTLP_CONFIG_INVALID`）。出站服务保护状态在同一快照中以 `outboundGuard` 返回（各目标的开路、半开探测、并发与拒绝计数及当前阈值配置）。运行日志输出事件名与追踪标识，数据库失败只打印 SQLSTATE。23505 表示唯一约束冲突，需结合业务事件判断是否重复提交。生产禁止输出原始 token、完整 ERP 响应或包含参数的数据库日志。
- 任务领取使用 75 秒租约、递增 fence 和行版本。普通外部操作设置 30 秒上限，知识、编排和模型规划上限为 60 秒，因此不会在租约内被另一 Worker 重复领取。写入失联后只查证。预检 10 分钟后失效，计划有效期 5 分钟且只能执行一次。若发生连接池或数据库瓶颈需压测后分进程扩容。
- 需要停写时先在运行监控关闭开关或由管理员执行 UPDATE bridge.settings SET writes=false,revision=revision+1。已发送的命令仍要查证。切勿直接删除未知单、变更命令号或用另一张申请替代未决命令。暂停时保持只读查证凭证有效。
- 事件发件箱按 eventId 去重，最多八次投递。未认领与超时工单按最近更新时间阈值 15 分钟、60 分钟产生事件。另行将死信、未决时长和归档失败接入企业告警。发件箱在 Worker 空闲时处理，持续高负载下要监控积压。
- 修复接收端后使用运维接口处置死信：`GET /api/v1/outbox?status=dead`（需要 console 身份与 `operate` 权限，支持 `status=dead|pending|delivered`、`before` 序号游标与 `limit` 1–200，默认 dead/50）核对事件与尝试次数，再以 `POST /api/v1/outbox/{eid}/retry`（空对象请求体与幂等键）重放单个已核实的死信；接口只重置 `dead=false`、`attempts=0`、`lease=null`、`due=now()`，保留事件本体并记录 `outbox.retry` 审计事件，已投递返回 `OUTBOX_ALREADY_DELIVERED`（409）、非死信返回 `OUTBOX_NOT_DEAD`（409）、不存在返回 404，读取记录 `outbox.view` 审计事件。重发事件不能用于重发 ERP 命令。证据归档与保留按客户审批的期限执行。没有独立归档时本地审计不能抵御数据库特权管理员篡改。
- 用 deploy/backup.ps1 -Destination 新文件路径生成逻辑备份并校验目录。正式备份还需企业配置 WAL 归档、异地加密和恢复点监控。恢复时先隔离 Worker，在新空库执行 pg_restore --single-transaction --exit-on-error --no-owner，恢复授权角色，先停写，再按 ERP 流水对比恢复点前后命令。无法核实的范围继续冻结。不要在执行进程运行时覆盖业务库。跨平台自动演练可使用发布包内的 `backup-drill`（见下文“备份恢复自动演练”），它只允许回环测试集群并自动清理临时数据库与备份文件。
- 发布失败时停写、停止新 Worker，回到上一个已验证的 API、Worker 和配套页面。检查数据库前后兼容性与未决流水，不能只回滚二进制就重新提交。旧版演示库与新库不能互相代替。

## 原生审计哈希链与在线完整性校验

`bridge.events` 保持追加写。Worker 在任务轮询中每秒（空闲轮询间隔 200ms，长任务期间顺延到任务轮次之间）从已提交但尚未封链的事件中按序号取最多 500 条，写入 `bridge.audit_chain_entries`（迁移 `039`）并推进 `bridge.audit_chain_state`。每条链记录把规范化事件字段与上一条 `entry_hash` 做 SHA-256 并形成从 1 连续编号的链；封链事务锁定状态行，多 Worker 不会分配重复链序号。归档流程不会删除源事件行。

`GET /api/v1/audit/integrity`（console 身份 + `audit` 权限）重放整条链并与当前 `bridge.events` 行逐条比较，每次调用记录 `audit.chain.verify` 审计事件。返回 `moonbridge-audit-chain-report/1`：`verify`（`PASS`/`FAIL`）、`entries`、`checked`、`events`、`unsealed`、`lastHash`、`error`、`failedChainSeq` 与 `complete`。封链后的行被修改或删除时返回 `FAIL`（`AUDIT_ENTRY_TAMPERED`、`AUDIT_EVENT_MISSING`、`AUDIT_CHAIN_PREVIOUS_HASH`、`AUDIT_CHAIN_STATE_*` 等）；`unsealed` 是尚未被 Worker 封链的尾部事件数，`complete` 要求没有未封链事件。响应不包含事件正文或凭据。

`GET /api/v1/audit/events`（console 身份 + `audit` 权限）支持按 `action`（动作前缀）、`actor`、`ref` 与 UTC 日期区间 `from`/`to`（`YYYY-MM-DD`，含首尾日期）筛选及 `before` 序号游标、`limit`（1–200，默认 50）分页并记录 `audit.view`；`GET /api/v1/audit/events/export` 接受同样的筛选（含 `from`/`to` 日期区间）与可选 `before` 游标、`limit`（1–5000，默认 5000），按事件序号降序分批返回带 UTF-8 BOM、RFC 4180 转义与表格公式注入中和的 CSV（`csv`/`rowCount`/`maxRows`/`limit`/`nextCursor`/`hasMore`/`truncated`/`filters`，`hasMore` 为 true 时以 `nextCursor` 作为下一批 `before` 继续），并记录 `audit.export` 审计事件（筛选、游标、批次大小、条数与是否继续）；非法、重复或未知查询参数返回 422 `AUDIT_QUERY_INVALID`。

> 本地链只能发现封链后的行级篡改或删除，无法阻止同时改写事件与链表的数据库特权管理员；生产仍需只写/异地归档与独立校验（见下节 `audit-verify`）。

## 审计归档离线校验与保留清理

`audit-verify` 是发布包内经 CI 构建与单测的原生离线工具，不连接数据库、不读取业务凭据，只处理归档目录与导出的清单/策略文件；任何不符预期的输入都以退出码 1 拒绝。

1. **导出清单**（只读查询，保留 `bridge.audit_archive_runs` 行以便回执持续匹配）：

```powershell
$sql = @"
select jsonb_build_object(
  'format','moonbridge-audit-archive-manifest/1',
  'database', current_database(),
  'exportedAt', to_char(now() at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"'),
  'runs', coalesce((
    select jsonb_agg(jsonb_build_object(
      'runId', id, 'status', status,
      'started', to_char(started at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
      'finished', case when finished is null then null else to_char(finished at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"') end,
      'firstSeq', first_seq, 'lastSeq', last_seq, 'itemCount', item_count,
      'digest', digest, 'artifact', artifact, 'pendingSeq', pending_seq
    ) order by started, id)
    from bridge.audit_archive_runs
  ), '[]'::jsonb)
)::text
"@
```

使用 `psql -At -c $sql > manifest.json` 导出单个 JSON 对象（工具只接受上述字段，未知字段会被拒绝）。

2. **离线校验**：`audit-verify verify manifest.json <归档目录>`。核对每个清单项的 `<runId>.jsonl`：文件必须为普通文件、内容 SHA-256 与 digest 一致、行数与 itemCount 一致、事件字段完整且 `seq`/`eid` 唯一；并按归档运行顺序重建序号链，要求每个前缀满足“已归档序号 ∪ pendingSeq = 1..lastSeq”。已清理运行以其 `purge-<runId>.json` 回执记录的序号集合参与链核验，同时要求对应归档文件已不存在。任一失败输出 `verify: FAIL` 并退出 1。

3. **保留策略**：策略文件为离线审批产物，字段严格限定：

```json
{
  "format": "moonbridge-audit-retention-policy/1",
  "retentionDays": 30,
  "approvedBy": "data-owner@example",
  "approvedAt": "2026-12-01T00:00:00Z",
  "legalHolds": [
    { "id": "H1", "reason": "litigation-2026", "runIds": ["<runId>"] },
    { "id": "H2", "reason": "audit", "from": "2026-11-01T00:00:00Z" }
  ]
}
```

`approvedBy`/`approvedAt` 必填，`retentionDays` 为 1–3650，每条法律保全必须由 `all: true`、`runIds` 或 `from`/`to` 时间窗限定，冲突或空约束会被拒绝。决策函数是确定性的：命中法律保全的保留（`LEGAL_HOLD`+保全 ID/原因）；`finished < now - retentionDays` 的到期（`EXPIRE`）；窗口内、空归档与已清理运行不复删。

4. **保留期评估与执行**：

```powershell
# 仅输出决策，不改文件
& .\audit-verify.exe retention-plan manifest.json policy.json D:\audit-archive --now 2027-01-01T00:00:00Z
# 默认仍为演练；显式 --apply 才删除到期归档
& .\audit-verify.exe purge manifest.json policy.json D:\audit-archive --now 2027-01-01T00:00:00Z
& .\audit-verify.exe purge manifest.json policy.json D:\audit-archive --now 2027-01-01T00:00:00Z --apply
```

`--apply` 前先完整重跑离线校验并对每个待删文件重新计算 SHA-256；随后将文件原子改名为临时名、独占创建写入 `purge-<runId>.json` 回执（含 runId、artifact、digest、itemCount、已归档 seqs、bytes、deletedAt、policyDigest、approvedBy、approvedAt）、再删除归档文件。写入回执失败会尽力恢复归档文件并报错退出；崩溃后若存在 `.tmp`/`.deleting` 残留，后续校验与清理都会失败关闭，需人工确认后恢复或清理。回执创建后同 runId 不会再次到期删除。

> 注意：归档目录必须由单写者串行运行 `deploy/audit-archive.mjs`，与工具假定的一致序号链匹配；本地摘要链与离线校验只能证明一致性与可审计性，不能抵御对归档存储有写权限的管理员篡改，生产仍需只写/异地存储与独立校验。源库 `bridge.events` 审计行不在本工具中删除，在线完整性验证继续覆盖它们。

## 备份恢复自动演练

`backup-drill` 是发布包内经 CI 构建与单测的跨平台原生演练工具（Windows 为 `backup-drill.exe`）。它只面向回环测试集群：要求 `PGHOST` 为 `127.0.0.1`、`localhost` 或 `::1`，拒绝其他任何主机；只会创建并在结束时删除两个随机命名的临时数据库（`mb_drill_<random>`、`mb_restore_<random>`），不会连接或修改既有数据库。运行需要 `psql`、`pg_dump`、`pg_restore` 与 `node` 在 `PATH` 上，以及对应测试库的创建/删除权限。

```powershell
$env:PGHOST='127.0.0.1'
$env:PGPORT='5432'
$env:PGUSER='postgres'
# 由受保护的 PGPASSFILE 或进程环境提供测试数据库密码
# 仓库内（根目录）：
.\_build\native\release\build\apps\backup-drill\backup-drill.exe --root . --migrate apps/console/migrate.mjs --enroll deploy/enroll.sql
# 发布包内（发布包根目录）：
.\backup-drill.exe --root . --migrate deploy/migration/migrate.mjs --enroll deploy/enroll.sql
# 或从仓库用 moon 直接运行：
moon run --target native apps/backup-drill -- --root .
```

每个步骤都有独立超时（`--step-timeout-seconds`，默认 600，范围 30–3600）。演练流程：创建两个临时库 → 对源库连续执行两次正式迁移并核对首次全量应用、第二次 0 应用（幂等） → 注册 reviewer 身份并开启写入 → `pg_dump --format=custom` 备份并核对 `PGDMP` 头、字节数与 SHA-256 → `pg_restore --list` 验证归档可读 → `--single-transaction --exit-on-error` 还原到第二个临时库并记录耗时 → 关闭写入并核对 `bridge.bindings=1`、`bridge.events=1`、`definitions>=5`、迁移台账条数等于本地逻辑迁移版本总数（含 Bundle 节段）且 `writes=false`。无论成功或失败都会尽力删除两个临时库及临时备份文件；清理失败同样使演练失败。

工具只向标准输出打印一行 JSON 报告（`moonbridge-backup-drill-report/1`），`verify` 为 `PASS` 且退出码 0 才表示备份恢复与清理均成功；失败时包含 `failedStep`、`errors` 与 `cleanup.errors`，错误摘要会去掉控制字符、截断并替换环境中的密码/令牌等已知秘密值，不输出 `PGPASSWORD` 等凭据。演练结果可作为变更或发布审批证据保存；真实生产备份仍必须使用企业加密备份、WAL 归档与异地存储并按计划执行。

## 定义迁移与离线契约兼容检查

`definition-migrate` 是发布包内经 CI 构建与单测的原生离线工具，不连接数据库、不读取业务凭据，只处理导出的定义 JSON 文件；导入与发布仍必须走现有的 `POST /api/v1/definitions` 草稿、校验、独立审核和发布流程（至少需要独立审核人，工具不会替人批准，也不会自动发布）。

1. **导出源与目标**：分别从源环境和目标环境调用 `GET /api/v1/definitions`（需要 `catalog` 权限），保存返回的 JSON 数组。工具只提取每个能力编码当前的 `PUBLISHED` 版本；同一编码存在多个 `PUBLISHED`、没有 `PUBLISHED`、定义编码非法或 `PUBLISHED` 规格不合法时均以退出码 1 拒绝。
2. **构建迁移包**：`definition-migrate bundle <source-export.json> <bundle.json>`，生成严格的 `moonbridge.definition-bundle/v1`（`format` 与 `definitions[].code/version/spec`，按编码确定性排序），并输出包含 `sourceDigest`/`bundleDigest` 的报告。输出文件已存在时拒绝覆盖。
3. **生成迁移计划**：`definition-migrate plan bundle.json target-export.json [--allow-breaking]`。工具复用与后端发布接口相同的规格校验和契约兼容分类：未发布的能力给出 `create`，规格一致的能力给出 `skip`，仅展示名变化的兼容升级给出 `upgrade`，其他破坏性变更（公式、时间字段、过滤条件、主键、来源、主体、副作用、指标增删或未知字段）默认给出 `blocked` 并使报告 `verify: FAIL`、退出码 1；只有显式传入 `--allow-breaking` 才会转为 `upgrade` 并在报告中保留 `breaking: true` 与完整兼容差异。逐项 `nextVersion` 基于目标环境该编码现有最大版本计算，计划顺序稳定可复核，目标环境独有的能力列在 `targetOnly` 中不删除。
4. **执行导入**：对计划中 `create`/`upgrade` 项的 `draftRequest` 调用现有发布接口创建草稿（`{"code":...,"action":"draft","spec":...}`），再按既有流程完成校验、独立审核和发布。迁移包与计划报告可保存为变更审批证据，不应包含任何凭据或业务数据。

## 连接器 SDK 离线契约校验

`connector-sdk` 是发布包内经 CI 构建与单测的原生离线工具，用同一契约规则校验或脚手架生成 `moonbridge.service-import/v1` 连接器/接口导入文档，不连接数据库、网络或模型，也不读取业务凭据。它复用 `catalog/` 的接口语义规划校验，并镜像后端导入与接口登记检查（服务字段、鉴权类型、接口数量与重复 id、方法/路径/动作/scope、requestSchema 结构、required 映射、响应部门字段、accessPolicy、编排步骤引用与 inputTemplate）。

```powershell
.\connector-sdk.exe validate .\service-import.json [--mode production|test]
.\connector-sdk.exe scaffold .\manifest.json .\service-import.json [--mode production|test]
```

- 工具只向标准输出打印一行 JSON 报告（`moonbridge-connector-sdk-report/1`），包含 `verify`（`PASS`/`FAIL`）、`sourceDigest`、服务/接口/编排摘要、`summary` 与带 `path`/`code`/`message` 的 `errors`/`warnings`；退出码 0 表示通过，1 表示存在阻断错误或输入非法。`scaffold` 额外返回 `manifestFormat` 与 `documentDigest`，成功时把完整导入文档写入第三个参数指定的文件（目标文件不得已存在，也不会把未通过校验的文档写入磁盘）。
- `scaffold` 接收紧凑清单 `moonbridge.connector-manifest/v1`：`service` 需要 `name`/`baseUrl`，可选 `authType`（默认 `none`）与 `description`（默认空）；`interfaces` 需要 `id`、`module`、`capability`、`name`、`method`、`path`、`action`，可选 `description`（默认空）、`scope`（默认 `<id>.<action>`）、`requestSchema`（默认闭合空对象 Schema）、`departmentField`（read 接口必须显式提供，不自动猜测）、`roles`（默认 `["employee"]`，仅 employee/manager 角色模板，不会自动授权给全体员工）与 `semantic`（写入 `responseMapping.semantic` 并复用 `catalog/` 校验）；可选 `orchestration` 缺少时生成名为 `<服务名>任务` 的空编排。生成文档会立即用与 `validate` 相同的规则校验，通过后才可用现有导入预览、复核与发布流程提交。
- 默认 `production` 模式要求服务 `baseUrl` 为不含账号密码、查询串或片段的 HTTPS 地址，并拒绝回环、链路本地与云元数据目标；`--mode test` 额外允许带显式端口的回环 HTTP 夹具。该静态校验是后端出站 DNS 解析与地址钉扎的前置检查，最终网络策略仍以后端执行为准。
- 结构问题使用与后端导入/接口登记一致的错误码（如 `IMPORT_SCHEMA_VERSION`、`SERVICE_URL_INVALID`、`SERVICE_AUTH_INVALID`、`IMPORT_INTERFACE_LIMIT`、`IMPORT_INTERFACE_DUPLICATE`、`METHOD_INVALID`、`INTERFACE_PATH_INVALID`、`ACTION_INVALID`、`IMPORT_SCOPE_INVALID`、`CONTRACT_INVALID`、`CONTRACT_REQUIRED_MAPPING`、`IMPORT_ROLE_INVALID`、`IMPORT_STEP_LIMIT`、`IMPORT_STEP_INVALID`、`UNEXPECTED_FIELDS` 与 `SEMANTIC_*`）；SDK 额外对未知引用、重复策略、缺失字段、无效 Schema 关键字与深度超过 12 层的请求 Schema 失败关闭。警告（如 `ADDITIONAL_PROPERTIES_IGNORED`、`EMPTY_ROLE_POLICY`、`INPUT_TEMPLATE_UNKNOWN_FIELD`、`INPUT_TEMPLATE_MISSING_REQUIRED`、`INPUT_TEMPLATE_TYPE_MISMATCH`）不阻断，但应在上传前修复。
- 工具不会自动创建或发布服务。校验通过后仍需在管理员控制台按现有导入预览、复核与发布流程提交，并遵守 mock/测试环境的真实接入验收要求。该 CLI 是连接器 SDK 的离线契约校验与脚手架生成部分，真实环境端到端迁移验收仍需在目标环境完成。

## 本次交付边界与恢复说明

- 官方 `remote-worker` 镜像默认不启用 SQL*Plus。`t100_metadata` 实时 Oracle 扫描只应在自定义安装并明确启用 SQL*Plus 的 Worker 中使用（`MB_T100_SQLPLUS_ENABLED=1`）；官方容器请使用元数据 JSON、WSDL 或 T100 适配器。连接参数和密码禁止换行及其他控制字符，错误摘要会脱敏。
- 迁移 SQL 与迁移台账在同一事务中提交。若历史部署在首次迁移阶段中断，可在明确确认数据库后使用 `MB_MIGRATE_REPAIR=1` 和匹配的 `MB_MIGRATE_EXPECT_DATABASE` 执行受控修复；远程数据库还必须显式设置 `MB_MIGRATE_ALLOW_REMOTE=yes`。
- 审计归档同时保存最大序号和未归档序号集合。乱序提交的事务会留在待归档集合中，后续运行继续补归档，不会因最大序号提前推进而静默丢失。
- `deploy/build.ps1` 先检查输出目录，再执行构建；发布文件先写入临时暂存目录，`SHA256SUMS.txt` 生成成功后才移动到正式目录。发布包包含 `api.exe`、`worker.exe`、`audit-verify.exe`、`definition-migrate.exe`、`backup-drill.exe`、`connector-sdk.exe` 与 `RELEASE-CHECKS.md`，不依赖实施过程记录。

## 报表中心运行与保留策略

报表相关逻辑迁移版本为 47～51（原 `047`～`051` 节段已合并保存在 `migrations/baseline_bundle.sql` 中，节段保留原始文件名与摘要；迁移账本的逻辑编号与条数不变）。报表通过 `report.generate` 后台任务执行，API 只返回运行编号，Worker 负责 Agent 数据获取、指标聚合、通知和保留清理。报表生成、模板、导出和通知接口继续使用现有身份、部门和幂等校验。

**迁移 Bundle 格式约定**　`migrations/baseline_bundle.sql` 以 `-- moonbridge:bundle ...`、`-- moonbridge:migration version=... name=... sha256=... lfsha256=...` 和 `-- moonbridge:end ...` 标记按原顺序保存逻辑版本 1～59 的 SQL 节段。`migrationFiles()` 会先做节段 `lfsha256` 完整性校验，再返回与原 59 个文件一致的逻辑清单；账本仍写入原节段名和摘要，已执行版本自动跳过。后续新迁移直接新增 `migrations/060_xxx.sql` 这类递增编号的独立文件，无需拆分历史 Bundle。`formatMigrationBundle` 可用于将一组逻辑迁移重新打包。当前 Bundle 为逻辑版本 1～59，其后接 `060_rag_vector_store.sql`、`061_report_export_object_storage.sql`、`062_personnel_management.sql` 等独立递增迁移，合计 62 个逻辑版本；打包发布与升级演练均通过 `deploy/migration/migrate.mjs` 执行，切勿用 `psql -f` 或 shell 循环直接执行目录内 SQL。


- `MB_REPORT_DATASET_TTL_SECONDS` 控制临时数据集保留时间，默认 3600 秒，允许 60–86400 秒；非法或越界值使 API/Worker 启动失败 `REPORT_DATASET_TTL_INVALID`，不再静默回退默认值。
- 过期数据集由 Worker 物理删除；导出 CSV、XLSX、PDF 内容同步清空，审计元数据保留。
- 定时与异常任务按接收人的当前 Binding 执行。`report_notifications` 保存站内通知，`report_subscription_overrides` 保存接收人退订状态，`report_schedule_states` 按 `(schedule_id,binding)` 保存每个接收人自己的异常比较基线；报表列表只返回当前查看者绑定的 `lastState`。
- 上线验收必须同时执行 `npm run test:report:ci`，覆盖 API、二进制导出、浏览器、权限和调度。该命令默认在一次性临时目录、动态端口和独立 PostgreSQL 实例中启动隔离服务，结束后停止临时数据库并清理文件，不接触日常 `3210`/`55439` 实例；设置 `MB_REPORT_BASE` 时改为针对已有实例执行，并可用 `MB_LOCAL_ROOT`/`MB_LOCAL_PG_PORT` 指定该实例的数据库清理目标。
- `deploy/openapi.yaml` 包含报表、模板、导出、调度和通知接口契约。

## 身份、角色与绑定生命周期加固（迁移 063）

- `bridge.bindings.base_scopes` 单独保存登记时的基础授权，`base_scopes_initialized` 区分“未初始化”和“明确为空的基础授权”，避免空基线吸收旧角色权限。console 绑定的 `person_scopes`、`client_scopes`、`agent_scopes` 统一按“基础授权 + 当前 `org_assignments` 角色闭包”重算，角色升级、降级和角色定义编辑不再只更新其中一个数组。 `deploy/enroll.sql` 同步写入登记基线；历史外部绑定首次同步即使有效权限不变也会固化基线，仅元数据初始化不递增 epoch；后续无变化同步不再更新绑定，降级不会把旧角色权限残留为基线。
- `bridge.apply_console_role_binding` 只从当前授权和角色表计算闭包，不接受调用方提交任意权限数组；`activate_console_binding` 只允许显式授权后的外部 console 身份恢复访问；`revoke_console_binding` 与 `personnel_sync_console_state` 只停用绑定，不放大权限。撤权主部门授权时同样停用绑定，旧 Bearer/OIDC 身份不再可用。
- 根管理员身份为 `system_admin(a)`（console 且 `subject='admin'`），不再与 `catalog` 业务配置权限混同。非根配置管理员只能管理普通账号，不能修改 `admin` 或其他高权限账号，不能授予 `catalog`，也不能编辑超出自身委派上限的角色。部门负责人仍只能管理本部门普通成员。
- 密码修改/重置会轮换登录 token，并在同一事务中删除该用户的 `oidc_sessions`。生产模式人员密码由企业 SSO 管理，控制台不再提供无效的生产密码设置和重置入口；本地演示保留 bcrypt 密码登录。
- `personnel.subject` 保留 IdP 原始大小写并支持常见 `sub` 格式，长度 2–128、以字母或数字开头、不能包含空格或控制字符；`lower(subject)` 唯一索引避免本地登录别名歧义。OIDC 原生登录与 MCP JWT 默认均使用 `sub`，Compose 增加 `OAUTH2_PROXY_OIDC_USER_ID_CLAIM=sub`，代理的 `X-Auth-Request-User` 与原生登录主体保持一致。
- 已有外部 console 绑定可通过“人员管理”纳管；非 console（MCP/Agent）同名绑定不再阻止人员创建。仅 active 且未过期的 `catalog` 绑定参与受保护账号判定，失效历史绑定不会永久锁定普通员工。
- 人员保存后绑定同步改为集合查询加状态收敛两次数据库往返。人员/角色目录的特权计算使用轻量字段，部门负责人目录查询继续在 SQL 中限定本部门，避免为页面展示拉取全部完整授权行。
- 新增 `apps/console/security-lifecycle-smoke.mjs`，由 `npm run test:personnel` 在隔离实例中执行，覆盖非根 `catalog` 提权拒绝、主部门撤权、SSO 角色升级/降级/角色编辑、首次无变化同步的登记基线、显式空基线与后续降级、OIDC 会话撤销、失效绑定、外部身份纳管及大小写敏感主体。
