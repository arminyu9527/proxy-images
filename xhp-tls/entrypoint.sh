#!/bin/sh
set -eu
umask 077
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/common/lib.sh"

LOG_LEVEL="${LOG_LEVEL:-warning}"
XHTTP_PORT="${XHTTP_PORT:-8443}"
PUBLIC_PORT="${PUBLIC_PORT:-443}"
PUBLIC_TLS="${PUBLIC_TLS:-1}"

check_regex LOG_LEVEL '^(debug|info|warning|error|none)$'
check_port XHTTP_PORT
check_port PUBLIC_PORT
check_regex PUBLIC_TLS '^[01]$'

init_state

new_path() { printf '/%s' "$(openssl rand -hex 8)"; }

ensure UUID cat /proc/sys/kernel/random/uuid
ensure XHTTP_PATH new_path

check_regex UUID '^[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}$'
check_regex XHTTP_PATH '^/[A-Za-z0-9._~/-]*$'

jq -n \
  --arg level "$LOG_LEVEL" --arg listen "$LISTEN_ADDR" --argjson port "$XHTTP_PORT" \
  --arg uuid "$UUID" --arg path "$XHTTP_PATH" '
{
  log: {loglevel: $level},
  inbounds: [{
    tag: "vless-xhttp", listen: $listen, port: $port, protocol: "vless",
    settings: {clients: [{id: $uuid}], decryption: "none"},
    streamSettings: {
      network: "xhttp", security: "none",
      xhttpSettings: {path: $path, mode: "auto"}
    }
  }],
  outbounds: [{tag: "direct", protocol: "freedom"}]
}' > "$CONFIG_FILE"

xray run -test -c "$CONFIG_FILE" >/dev/null

PATH_ENC=$(printf '%s' "$XHTTP_PATH" | sed 's|/|%2F|g')
if [ "$PUBLIC_TLS" = 1 ]; then
  SEC="security=tls&sni=$SERVER_ADDR&alpn=h2&fp=chrome"
else
  SEC="security=none"
fi
{
  echo "=== xhp-tls ==="
  print_hint
  echo "VLESS + XHTTP over plain HTTP on tcp/$XHTTP_PORT (no TLS here; terminate TLS in front of it):"
  echo
  echo "vless://$UUID@$SERVER_ADDR:$PUBLIC_PORT?encryption=none&$SEC&type=xhttp&host=$SERVER_ADDR&path=$PATH_ENC&mode=auto#xhttp-tls"
} | tee "$DATA_DIR/links.txt"

exec xray run -c "$CONFIG_FILE"
