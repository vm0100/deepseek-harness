#!/bin/sh
set -eu

BIN="/opt/deepseek-harness/apps/cli/lib/bin.js"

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
  printf '%s' "127.0.0.1"
}

if [ "$1" = "web" ]; then
  shift
  has_host=0
  has_port=0
  has_no_open=0
  has_public_url=0

  for arg in "$@"; do
    case "$arg" in
      --host|--host=*) has_host=1 ;;
      --port|--port=*) has_port=1 ;;
      --no-open) has_no_open=1 ;;
      --public-url|--public-url=*) has_public_url=1 ;;
    esac
  done

  user_count="$#"

  if [ "$has_host" -eq 0 ]; then
    bind_host="$(resolve_container_ipv4)"
    set -- "$@" --host "$bind_host"
  fi

  if [ "$has_port" -eq 0 ]; then
    set -- "$@" --port "${DSH_WEB_PORT:-3080}"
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

  if [ "$user_count" -gt 0 ]; then
    i=0
    while [ "$i" -lt "$user_count" ]; do
      first="$1"
      shift
      set -- "$@" "$first"
      i=$((i + 1))
    done
  fi

  exec node "$BIN" web "$@"
fi

exec node "$BIN" "$@"
