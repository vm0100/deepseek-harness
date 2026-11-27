#!/bin/sh
set -eu

BIN="/opt/deepseek-harness/node_modules/@deepseek-ai/dsh/lib/bin.js"

if [ "$#" -eq 0 ]; then
  set -- web
fi

case "$1" in
  sh|bash|/bin/sh|/bin/bash)
    exec "$@"
    ;;
esac

mkdir -p "${DSH_HOME:-/data/dsh}" "${DSH_AGENTS_HOME:-/data/agents}"

resolve_container_ipv4() {
  if [ -n "${DSH_WEB_HOST:-}" ]; then
    printf '%s' "$DSH_WEB_HOST"
    return
  fi
  for ip in $(hostname -i 2>/dev/null || true); do
    case "$ip" in
      127.*|*:*)
        continue
        ;;
      *)
        printf '%s' "$ip"
        return
        ;;
    esac
  done
  node -e "const os=require('node:os');for(const ifs of Object.values(os.networkInterfaces())){for(const i of ifs||[]){if(i.family==='IPv4'&&!i.internal){process.stdout.write(i.address);process.exit(0)}}}process.stdout.write('127.0.0.1')"
}

if [ "$1" = "web" ]; then
  shift
  has_host=0
  has_port=0
  has_no_open=0
  has_public_url=0
  is_inspect=0
  expect_host=0
  expect_port=0
  effective_host=""
  effective_port=""

  for arg in "$@"; do
    if [ "$expect_host" -eq 1 ]; then
      effective_host="$arg"
      expect_host=0
      continue
    fi
    if [ "$expect_port" -eq 1 ]; then
      effective_port="$arg"
      expect_port=0
      continue
    fi
    case "$arg" in
      -h|--help|--dump-config|--dump-config-schema|--dump-default-config)
        is_inspect=1
        ;;
      --host) has_host=1; expect_host=1 ;;
      --host=*) has_host=1; effective_host="${arg#--host=}" ;;
      --port) has_port=1; expect_port=1 ;;
      --port=*) has_port=1; effective_port="${arg#--port=}" ;;
      --no-open) has_no_open=1 ;;
      --public-url|--public-url=*) has_public_url=1 ;;
    esac
  done

  if [ "$is_inspect" -eq 1 ]; then
    exec node "$BIN" web "$@"
  fi

  if [ "$has_host" -eq 0 ]; then
    bind_host="$(resolve_container_ipv4)"
    effective_host="$bind_host"
    set -- "$@" --host "$bind_host"
  fi

  if [ "$has_port" -eq 0 ]; then
    effective_port="${DSH_WEB_PORT:-3080}"
    set -- "$@" --port "$effective_port"
  fi

  if [ "$has_no_open" -eq 0 ]; then
    set -- "$@" --no-open
  fi

  if [ "$has_public_url" -eq 0 ] && [ -n "${DSH_PUBLIC_URL:-}" ]; then
    set -- "$@" --public-url "$DSH_PUBLIC_URL"
  fi

  if [ -n "${DSH_TRUSTED_HOSTS:-}" ]; then
    OLD_IFS="$IFS"
    set -f
    IFS=","
    for trusted_host in $(printf '%s' "$DSH_TRUSTED_HOSTS" | tr ' \t\n' ',,,'); do
      if [ -n "$trusted_host" ]; then
        set -- "$@" --trusted-host "$trusted_host"
      fi
    done
    set +f
    IFS="$OLD_IFS"
  fi

  if [ -n "$effective_host" ] && [ -n "$effective_port" ]; then
    printf '%s %s\n' "$effective_host" "$effective_port" > /tmp/dsh-web-listen
  fi

  exec node "$BIN" web "$@"
fi

exec node "$BIN" "$@"
