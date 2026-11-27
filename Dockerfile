# syntax=docker/dockerfile:1
ARG NODE_IMAGE=node:24.22.3-bookworm-slim
ARG PNPM_VERSION=11.28.5

FROM --platform=$BUILDPLATFORM ${NODE_IMAGE} AS manifests

WORKDIR /src
COPY . .

RUN mkdir -p /manifests \
    && find . -maxdepth 5 -type f -name package.json \
      -not -path './node_modules/*' \
      -not -path './*/node_modules/*' \
      -not -path '*/tests/*' \
      -not -path '*/fixtures/*' \
      -exec cp --parents -t /manifests {} + \
    && cp --parents \
      pnpm-lock.yaml \
      pnpm-workspace.yaml \
      scripts/install-lefthook.mjs \
      packages/subprocess/subprocess-local/scripts/ensure-spawn-helper.mjs \
      /manifests \
    && cp -R patches /manifests/patches \
    && find /manifests -depth -exec touch -d '@0' {} +

FROM ${NODE_IMAGE} AS builder

ARG TARGETARCH
ARG APT_MIRROR=

ENV CI=true \
    ELECTRON_SKIP_BINARY_DOWNLOAD=1 \
    PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1 \
    DSH_TELEMETRY_DISABLED=1 \
    PNPM_HOME=/pnpm \
    PATH=/pnpm:$PATH

RUN --mount=type=cache,id=dsh-builder-apt-cache-${TARGETARCH},target=/var/cache/apt,sharing=locked \
    --mount=type=cache,id=dsh-builder-apt-lists-${TARGETARCH},target=/var/lib/apt/lists,sharing=locked \
    rm -f /etc/apt/apt.conf.d/docker-clean \
    && if [ -n "${APT_MIRROR}" ]; then \
      for f in /etc/apt/sources.list /etc/apt/sources.list.d/debian.sources; do \
        [ -f "$f" ] && sed -i "s|deb.debian.org|${APT_MIRROR}|g; s|security.debian.org|${APT_MIRROR}|g" "$f"; \
      done; \
    fi \
    && apt-get update && apt-get install -y --no-install-recommends \
      build-essential \
      ca-certificates \
      git \
      musl-tools \
      python3

ARG PNPM_VERSION
ARG NPM_REGISTRY=

RUN --mount=type=cache,id=dsh-npm-cache,target=/root/.npm \
    npm install -g ${NPM_REGISTRY:+--registry="${NPM_REGISTRY}"} "pnpm@${PNPM_VERSION}"

WORKDIR /src

COPY --from=manifests /manifests/ ./

RUN --mount=type=cache,id=dsh-pnpm-store,target=/pnpm/store \
    pnpm install --frozen-lockfile ${NPM_REGISTRY:+--config.registry="${NPM_REGISTRY}"}

COPY . .

ARG DSH_CLIENT_COMMIT_HASH=0000000

RUN DSH_CLIENT_COMMIT_HASH="${DSH_CLIENT_COMMIT_HASH}" pnpm run build:artifacts \
    && pnpm --filter @deepseek-ai/node-addon-system-workspace run build:native

RUN --mount=type=cache,id=dsh-pnpm-store,target=/pnpm/store \
    pnpm --filter dsh-python-runtime-closure deploy --prod --prefer-offline \
      ${NPM_REGISTRY:+--config.registry="${NPM_REGISTRY}"} \
      --config.allow-unused-patches=true \
      --config.node-linker=hoisted \
      --config.pnpmfile=/src/scripts/python-runtime-deploy.pnpmfile.mjs \
      --config.link-workspace-packages=true \
      --config.hoist-workspace-packages=false \
      /opt/deepseek-harness \
    && node --input-type=module -e "import { deduplicateStagedWorkspacePackages, materializeStagedLinks } from './scripts/build-exe-for-python-sdk-staging.ts'; import { verifyStagedDependencies } from './scripts/executable-packaging.ts'; await materializeStagedLinks('/opt/deepseek-harness'); await deduplicateStagedWorkspacePackages('/opt/deepseek-harness', '/opt/deepseek-harness'); await verifyStagedDependencies('/opt/deepseek-harness');" \
    && find /opt/deepseek-harness -not -path '*/assets/*' -type f \( -name '*.map' -o -name '*.d.ts' -o -name '*.d.mts' -o -name '*.d.cts' -o -name '*.tsbuildinfo' \) -delete \
    && find /opt/deepseek-harness/node_modules -not -path '*/assets/*' -not -path '/opt/deepseek-harness/node_modules/@deepseek-ai/*' -type f \( -name 'README*.md' -o -name 'CHANGELOG*.md' -o -name 'HISTORY*.md' \) -delete \
    && find /opt/deepseek-harness/node_modules/@deepseek-ai -not -path '*/assets/*' -type f \( -name 'CHANGELOG*.md' -o -name 'HISTORY*.md' -o -name 'README.i18n.yaml' \) -delete \
    && find /opt/deepseek-harness/node_modules/@deepseek-ai -maxdepth 2 -type d -name tests -prune -exec rm -rf {} + \
    && find /opt/deepseek-harness/node_modules/@deepseek-ai -path '*/src/*' -type f \( -name '*.ts' -o -name '*.tsx' \) -delete \
    && rm -rf /opt/deepseek-harness/tests /opt/deepseek-harness/node_modules/.modules.yaml /opt/deepseek-harness/node_modules/.pnpm-workspace-state-v1.json \
    && if [ -d /opt/deepseek-harness/src ]; then find /opt/deepseek-harness/src -type f \( -name '*.ts' -o -name '*.tsx' \) -delete; fi \
    && node --input-type=module -e "import { readdirSync, rmSync } from 'node:fs'; import { createRequire } from 'node:module'; import { dirname, join } from 'node:path'; const target = process.platform + '-' + process.arch; const prunePty = (dir) => { for (const entry of readdirSync(dir, { withFileTypes: true })) { if (!entry.isDirectory()) continue; const full = join(dir, entry.name); if (entry.name === 'node-pty') { rmSync(join(full, 'third_party', 'conpty'), { recursive: true, force: true }); try { for (const sub of readdirSync(join(full, 'prebuilds'), { withFileTypes: true })) { if (!sub.isDirectory()) continue; const subDir = join(full, 'prebuilds', sub.name); if (sub.name !== target) rmSync(subDir, { recursive: true, force: true }); else for (const f of readdirSync(subDir)) if (f.endsWith('.pdb')) rmSync(join(subDir, f), { force: true }); } } catch {} } else if (entry.name === 'node_modules' || entry.name.startsWith('@')) { prunePty(full); } else { try { prunePty(join(full, 'node_modules')); } catch {} } } }; prunePty('/opt/deepseek-harness/node_modules'); const dshReq = createRequire('/opt/deepseek-harness/node_modules/@deepseek-ai/dsh/package.json'); const webReq = createRequire(dshReq.resolve('@deepseek-ai/dsh-web-app/package.json')); const webDist = join(dirname(webReq.resolve('@deepseek-ai/dsh-web-frontend/package.json')), 'dist'); rmSync(join(webDist, 'preview.html'), { force: true }); rmSync(join(webDist, 'preview'), { recursive: true, force: true });"

FROM ${NODE_IMAGE} AS runtime

ARG TARGETARCH
ARG APT_MIRROR=

ENV NODE_ENV=production \
    DSH_HOME=/data/dsh \
    DSH_AGENTS_HOME=/data/agents \
    DSH_WEB_PORT=3080 \
    PNPM_HOME=/pnpm \
    PATH=/pnpm:$PATH

RUN --mount=type=cache,id=dsh-runtime-apt-cache-${TARGETARCH},target=/var/cache/apt,sharing=locked \
    --mount=type=cache,id=dsh-runtime-apt-lists-${TARGETARCH},target=/var/lib/apt/lists,sharing=locked \
    rm -f /etc/apt/apt.conf.d/docker-clean \
    && if [ -n "${APT_MIRROR}" ]; then \
      for f in /etc/apt/sources.list /etc/apt/sources.list.d/debian.sources; do \
        [ -f "$f" ] && sed -i "s|deb.debian.org|${APT_MIRROR}|g; s|security.debian.org|${APT_MIRROR}|g" "$f"; \
      done; \
    fi \
    && apt-get update && apt-get install -y --no-install-recommends \
      bash \
      ca-certificates \
      curl \
      git \
      openssh-client \
      python3 \
      tini \
    && mkdir -p /pnpm /data/dsh /data/agents /workspace

COPY --from=builder /usr/local/lib/node_modules/pnpm /usr/local/lib/node_modules/pnpm
COPY --from=builder /opt/deepseek-harness /opt/deepseek-harness
COPY docker/entrypoint.sh /usr/local/bin/dsh-entrypoint.sh

RUN node -e "const fs=require('node:fs'),p=require('node:path'),m=require('/usr/local/lib/node_modules/pnpm/package.json');const b=typeof m.bin==='string'?m.bin:m.bin.pnpm;const t=p.resolve('/usr/local/lib/node_modules/pnpm',b);fs.chmodSync(t,0o755);fs.rmSync('/usr/local/bin/pnpm',{force:true});fs.symlinkSync(t,'/usr/local/bin/pnpm')" \
    && chmod +x /opt/deepseek-harness/node_modules/@deepseek-ai/dsh/lib/bin.js /usr/local/bin/dsh-entrypoint.sh \
    && ln -sf /opt/deepseek-harness/node_modules/@deepseek-ai/dsh/lib/bin.js /usr/local/bin/dsh \
    && mkdir -p /tmp/dsh-smoke/home /tmp/dsh-smoke/agents \
    && pnpm --version >/dev/null \
    && DSH_HOME=/tmp/dsh-smoke/home DSH_AGENTS_HOME=/tmp/dsh-smoke/agents dsh --version \
    && DSH_HOME=/tmp/dsh-smoke/home DSH_AGENTS_HOME=/tmp/dsh-smoke/agents dsh web --help >/dev/null \
    && DSH_HOME=/tmp/dsh-smoke/home DSH_AGENTS_HOME=/tmp/dsh-smoke/agents dsh web --dump-config >/dev/null \
    && DSH_HOME=/tmp/dsh-smoke/home DSH_AGENTS_HOME=/tmp/dsh-smoke/agents /usr/local/bin/dsh-entrypoint.sh web --help >/dev/null \
    && node --input-type=module -e "import { closeSync, existsSync, openSync } from 'node:fs'; import { createRequire } from 'node:module'; import { dirname, join } from 'node:path'; const dshReq = createRequire('/opt/deepseek-harness/node_modules/@deepseek-ai/dsh/package.json'); const webReq = createRequire(dshReq.resolve('@deepseek-ai/dsh-web-app/package.json')); if (!existsSync(join(dirname(webReq.resolve('@deepseek-ai/dsh-web-frontend/package.json')), 'dist', 'index.html'))) throw new Error('missing web dist'); const baseReq = createRequire(dshReq.resolve('@deepseek-ai/dsh-base/package.json')); const sandboxReq = createRequire(baseReq.resolve('@deepseek-ai/dsh-sandbox-local/package.json')); const { launcherPath } = await import(sandboxReq.resolve('@deepseek-ai/node-addon-system/landlock-run')); if (!existsSync(launcherPath())) throw new Error('missing landlock-run'); const { tryLockExclusive } = await import(sandboxReq.resolve('@deepseek-ai/node-addon-system/flock')); const fd = openSync('/tmp/dsh-smoke/lock', 'w'); try { await tryLockExclusive(fd); } finally { closeSync(fd); }" \
    && rm -rf /tmp/dsh-smoke

WORKDIR /workspace

EXPOSE 3080

HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
  CMD node -e "const fs=require('node:fs'),net=require('node:net'),os=require('node:os');let h=process.env.DSH_WEB_HOST,p=Number(process.env.DSH_WEB_PORT||3080);try{const [rh,rp]=fs.readFileSync('/tmp/dsh-web-listen','utf8').trim().split(/\s+/);if(rh)h=rh;if(rp)p=Number(rp)}catch{}if(!h){for(const ifs of Object.values(os.networkInterfaces())){for(const i of ifs||[]){if(i.family==='IPv4'&&!i.internal){h=i.address;break}}if(h)break}}const s=net.createConnection({host:h||'127.0.0.1',port:p});s.setTimeout(3000);s.on('connect',()=>{s.end();process.exit(0)});s.on('error',()=>process.exit(1));s.on('timeout',()=>{s.destroy();process.exit(1)})"

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/dsh-entrypoint.sh"]
CMD ["web"]
