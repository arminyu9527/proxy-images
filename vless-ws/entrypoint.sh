#!/bin/sh
set -eu
umask 077
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/common/lib.sh"

LOG_LEVEL="${LOG_LEVEL:-warning}"
PORT="${PORT:-8080}"
XRAY_PORT="${XRAY_PORT:-10000}"
CLOUDFLARED="${CLOUDFLARED:-off}"
PUBLIC_PORT="${PUBLIC_PORT:-443}"
PUBLIC_TLS="${PUBLIC_TLS:-1}"
WWW_DIR="$ROOT/vless-ws/www"
CADDYFILE="$DATA_DIR/Caddyfile"
CF_LOG=/tmp/cloudflared.log

check_regex LOG_LEVEL '^(debug|info|warning|error|none)$'
check_port PORT
check_port XRAY_PORT
[ "$PORT" != "$XRAY_PORT" ] || die "PORT and XRAY_PORT must differ: $PORT"
check_regex CLOUDFLARED '^(off|token|quick)$'
check_port PUBLIC_PORT
check_regex PUBLIC_TLS '^[01]$'
if [ "$CLOUDFLARED" = token ] && [ -z "${CF_TUNNEL_TOKEN:-}" ]; then
  die "CLOUDFLARED=token requires CF_TUNNEL_TOKEN"
fi

init_state

new_path() { printf '/%s' "$(openssl rand -hex 8)"; }

ensure UUID cat /proc/sys/kernel/random/uuid
ensure WS_PATH new_path

check_regex UUID '^[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}$'
check_regex WS_PATH '^/[A-Za-z0-9._~-][A-Za-z0-9._~/-]*$'

jq -n \
  --arg level "$LOG_LEVEL" --argjson port "$XRAY_PORT" \
  --arg uuid "$UUID" --arg path "$WS_PATH" '
{
  log: {loglevel: $level},
  inbounds: [{
    tag: "vless-ws", listen: "127.0.0.1", port: $port, protocol: "vless",
    settings: {clients: [{id: $uuid}], decryption: "none"},
    streamSettings: {network: "ws", security: "none", wsSettings: {path: $path}}
  }],
  outbounds: [{tag: "direct", protocol: "freedom"}]
}' > "$CONFIG_FILE"

cat > "$CADDYFILE" <<EOF
{
	admin off
	auto_https off
	persist_config off
	log {
		level WARN
	}
	servers {
		protocols h1
	}
}
:$PORT {
	handle $WS_PATH {
		reverse_proxy 127.0.0.1:$XRAY_PORT {
			header_up -X-Forwarded-For
		}
	}
	handle {
		root * $WWW_DIR
		file_server
	}
}
EOF

xray run -test -c "$CONFIG_FILE" >/dev/null 2>&1 || { xray run -test -c "$CONFIG_FILE" >&2; die "invalid Xray config"; }
out=$(caddy validate --config "$CADDYFILE" --adapter caddyfile 2>&1) || { echo "$out" >&2; die "invalid Caddyfile"; }

procs=""
start() {
  _name=$1; shift
  "$@" &
  procs="$procs $_name:$!"
}
stop() {
  trap - INT TERM
  for _p in $procs; do kill "${_p#*:}" 2>/dev/null || true; done
  wait 2>/dev/null || true
}
trap 'stop; exit 0' INT TERM

start xray xray run -c "$CONFIG_FILE"
start caddy caddy run --config "$CADDYFILE" --adapter caddyfile
case "$CLOUDFLARED" in
  token) TUNNEL_TOKEN=$CF_TUNNEL_TOKEN start cloudflared cloudflared tunnel --no-autoupdate run ;;
  quick)
    : > "$CF_LOG"
    start cloudflared cloudflared tunnel --no-autoupdate --url "http://127.0.0.1:$PORT" --logfile "$CF_LOG"
    ;;
esac

PATH_ENC=$(printf '%s' "$WS_PATH" | sed 's|/|%2F|g')
make_link() { # host port tls(0|1)
  if [ "$3" = 1 ]; then
    _sec="security=tls&sni=$1&alpn=http%2F1.1&fp=chrome"
  else
    _sec="security=none"
  fi
  echo "vless://$UUID@$1:$2?encryption=none&$_sec&type=ws&host=$1&path=$PATH_ENC#vless-ws"
}

if [ "$CLOUDFLARED" = quick ]; then
  QUICK_HOST=""
  _i=0
  while [ "$_i" -lt 60 ] && [ -z "$QUICK_HOST" ]; do
    QUICK_HOST=$(grep -Eo 'https://[a-z0-9-]+\.trycloudflare\.com' "$CF_LOG" | grep -v '//api\.' | head -n 1 | sed 's|^https://||' || true)
    [ -n "$QUICK_HOST" ] || { sleep 1; _i=$((_i + 1)); }
  done
  [ -n "$QUICK_HOST" ] || { stop; die "cloudflared quick tunnel URL not found after 60s"; }
fi

{
  echo "=== vless-ws ==="
  echo "HTTP listener: tcp/$PORT (static page on /, VLESS+WS on $WS_PATH)"
  if [ "$CLOUDFLARED" = quick ]; then
    echo "cloudflared quick tunnel: https://$QUICK_HOST (changes on every restart)"
    echo
    make_link "$QUICK_HOST" 443 1
  else
    print_hint
    echo
    make_link "$SERVER_ADDR" "$PUBLIC_PORT" "$PUBLIC_TLS"
  fi
} | tee "$DATA_DIR/links.txt"

# alive PID -- true while PID exists and is not a zombie. Polling /proc instead of `wait -n`:
# busybox ash's `wait -n` never returns for a child that exited before it was called.
alive() {
  read -r _a _b _st _rest 2>/dev/null < "/proc/$1/stat" || return 1
  [ "$_st" != Z ]
}
while :; do
  for _p in $procs; do
    alive "${_p#*:}" || { echo "error: ${_p%:*} exited; shutting down" >&2; stop; exit 1; }
  done
  sleep 1 & wait $!
done
