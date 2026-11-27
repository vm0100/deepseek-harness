FROM node:24-bookworm-slim AS builder

ENV CI=true \
    ELECTRON_SKIP_BINARY_DOWNLOAD=1 \
    PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1 \
    DSH_TELEMETRY_DISABLED=1 \
    PNPM_HOME=/pnpm \
    PATH=/pnpm:$PATH

RUN apt-get update && apt-get install -y --no-install-recommends \
      build-essential \
      ca-certificates \
      git \
      musl-tools \
      python3 \
    && rm -rf /var/lib/apt/lists/* \
    && npm install -g pnpm@11.28.5

WORKDIR /opt/deepseek-harness

COPY . .

RUN --mount=type=cache,id=dsh-pnpm-store,target=/root/.local/share/pnpm/store \
    pnpm install --frozen-lockfile \
    && pnpm run build:artifacts \
    && pnpm --filter @deepseek-ai/node-addon-system-workspace run build:native \
    && pnpm prune --prod \
    && rm -rf \
      .git \
      .github \
      .agents \
      .claude \
      docs \
      website \
      benchmarks \
      snapshots \
      python \
      apps/desktop \
      apps/desktop-host \
      apps/desktop-publisher \
      apps/plugin-market-generator \
      native/system/.release \
    && find packages apps vendor native -type d -name tests -prune -exec rm -rf {} + \
    && find . -type f -name '*.tsbuildinfo' -delete \
    && find node_modules -xtype l -delete \
    && DSH_HOME=/tmp/dsh-smoke node apps/cli/lib/bin.js --version \
    && DSH_HOME=/tmp/dsh-smoke node apps/cli/lib/bin.js web --help >/dev/null \
    && rm -rf /tmp/dsh-smoke

FROM node:24-bookworm-slim AS runtime

ENV NODE_ENV=production \
    DSH_HOME=/data/dsh \
    DSH_AGENTS_HOME=/data/agents \
    DSH_WEB_PORT=3080 \
    DSH_WEB_HOST= \
    DSH_PUBLIC_URL= \
    DSH_TRUSTED_HOSTS= \
    PNPM_HOME=/pnpm \
    PATH=/pnpm:$PATH

RUN apt-get update && apt-get install -y --no-install-recommends \
      bash \
      ca-certificates \
      curl \
      git \
      openssh-client \
      python3 \
      ripgrep \
      tini \
    && rm -rf /var/lib/apt/lists/* \
    && npm install -g pnpm@11.28.5 \
    && mkdir -p /data/dsh /data/agents /workspace

COPY --from=builder /opt/deepseek-harness /opt/deepseek-harness
COPY docker/entrypoint.sh /usr/local/bin/dsh-entrypoint.sh

RUN chmod +x /opt/deepseek-harness/apps/cli/lib/bin.js /usr/local/bin/dsh-entrypoint.sh \
    && ln -s /opt/deepseek-harness/apps/cli/lib/bin.js /usr/local/bin/dsh

WORKDIR /workspace

EXPOSE 3080

HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
  CMD node -e "const net=require('node:net'),os=require('node:os');let h=process.env.DSH_WEB_HOST;if(!h){for(const ifs of Object.values(os.networkInterfaces())){for(const i of ifs||[]){if(i.family==='IPv4'&&!i.internal){h=i.address;break}}if(h)break}}const s=net.createConnection({host:h||'127.0.0.1',port:Number(process.env.DSH_WEB_PORT||3080)});s.setTimeout(3000);s.on('connect',()=>{s.end();process.exit(0)});s.on('error',()=>process.exit(1));s.on('timeout',()=>{s.destroy();process.exit(1)})"

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/dsh-entrypoint.sh"]
CMD ["web"]
