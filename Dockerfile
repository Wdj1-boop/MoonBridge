ARG DEBIAN_IMAGE=debian:bookworm-slim
ARG NODE_IMAGE=node:24-alpine
ARG NGINX_IMAGE=nginx:stable-alpine
ARG REMOTE_NODE_IMAGE=node:24-bookworm-slim
FROM ${DEBIAN_IMAGE} AS compiler
ARG MOON_VERSION=1.0.0-rc2%2Bca74ebe6d
ARG MOON_ARCHIVE_SHA256=bfc70b6806cc3f4bee8a15ef5ead4b74f152982801168cee663de4cc77d2d4ca
ARG MOON_CORE_SHA256=34512ac4ba2847b4c372424dd068baf82a862a7c103bedac259f5b977cff8b64
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl gcc libc6-dev make && rm -rf /var/lib/apt/lists/*
ENV MOON_HOME=/opt/moon PATH=/opt/moon/bin:$PATH
RUN mkdir -p "$MOON_HOME/lib" && curl -fsSL --retry 3 "https://cli.moonbitlang.com/binaries/${MOON_VERSION}/moonbit-linux-x86_64.tar.gz" -o /tmp/mb.tar.gz && echo "$MOON_ARCHIVE_SHA256  /tmp/mb.tar.gz" | sha256sum -c - && tar -xzf /tmp/mb.tar.gz -C "$MOON_HOME" && chmod +x /opt/moon/bin/* /opt/moon/bin/internal/tcc && curl -fsSL --retry 3 "https://cli.moonbitlang.com/cores/core-${MOON_VERSION}.tar.gz" -o /tmp/core.tar.gz && echo "$MOON_CORE_SHA256  /tmp/core.tar.gz" | sha256sum -c - && tar -xzf /tmp/core.tar.gz -C "$MOON_HOME/lib" && moon -C /opt/moon/lib/core bundle --warn-list -a --target native
WORKDIR /src
COPY moon.mod moon.pkg ./
COPY kernel/ kernel/
COPY catalog/ catalog/
COPY connector/ connector/
COPY backend/ backend/
COPY apps/api/ apps/api/
COPY apps/worker/ apps/worker/
COPY apps/audit-verify/ apps/audit-verify/
COPY apps/definition-migrate/ apps/definition-migrate/
COPY apps/backup-drill/ apps/backup-drill/
COPY apps/connector-sdk/ apps/connector-sdk/
RUN moon check --target native --deny-warn && moon test --target native kernel backend && moon test --target native catalog apps/definition-migrate && moon test --target native connector apps/connector-sdk && moon test --target native apps/audit-verify apps/backup-drill && moon build --release --target native apps/api apps/worker apps/audit-verify apps/definition-migrate apps/backup-drill apps/connector-sdk && mkdir /out && for target in api worker audit-verify definition-migrate backup-drill connector-sdk; do cp _build/native/release/build/apps/$target/$target.exe /out/$target; done
FROM ${DEBIAN_IMAGE} AS runtime
RUN apt-get update && apt-get install -y --no-install-recommends libpq5 ca-certificates curl && rm -rf /var/lib/apt/lists/*
COPY --from=compiler /out/ /app/
ENV MB_LISTEN=0.0.0.0:8321 MB_BUILD_VERSION=1.0.0
USER 65532:65532
EXPOSE 8321
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 CMD curl -fsS http://127.0.0.1:8321/ready || exit 1
CMD ["/app/api"]
FROM ${NODE_IMAGE} AS webbuild
ARG VITE_SSO_LOGIN_URL
WORKDIR /ui
COPY apps/console/package*.json ./
RUN npm ci --no-audit
COPY apps/console/ ./
RUN npm run build
FROM ${NGINX_IMAGE} AS web
COPY --from=webbuild /ui/dist/ /usr/share/nginx/html/
COPY deploy/nginx.conf.template /etc/nginx/templates/default.conf.template
FROM ${REMOTE_NODE_IMAGE} AS remote-worker
RUN apt-get update && apt-get install -y --no-install-recommends git openssh-client ca-certificates && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY package*.json ./
RUN npm ci --omit=dev --no-audit --no-fund
COPY apps/remote-worker/ ./apps/remote-worker/
ENV MB_REMOTE_WORKER_PORT=3211 MB_REMOTE_ALLOW_LOCAL=0 MB_T100_SQLPLUS_ENABLED=0
USER node
EXPOSE 3211
CMD ["node","apps/remote-worker/index.mjs"]
