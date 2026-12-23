#!/bin/sh
set -eu
umask 077
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/common/lib.sh"

LOG_LEVEL="${LOG_LEVEL:-warning}"
XHTTP_PORT="${XHTTP_PORT:-8443}"

check_regex LOG_LEVEL '^(debug|info|warning|error|none)$'
check_port XHTTP_PORT

init_state
sh "$ROOT/common/gen-cert.sh"

new_path() { printf '/%s' "$(openssl rand -hex 8)"; }

ensure UUID cat /proc/sys/kernel/random/uuid
ensure XHTTP_PATH new_path

check_regex UUID '^[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}$'
check_regex XHTTP_PATH '^/[A-Za-z0-9._~/-]*$'

jq -n \
  --arg level "$LOG_LEVEL" --arg listen "$LISTEN_ADDR" --argjson port "$XHTTP_PORT" \
  --arg uuid "$UUID" --arg path "$XHTTP_PATH" \
  --arg crt "$CERT_FILE" --arg key "$KEY_FILE" '
{
  log: {loglevel: $level},
  inbounds: [{
    tag: "vless-xhttp", listen: $listen, port: $port, protocol: "vless",
    settings: {clients: [{id: $uuid}], decryption: "none"},
    streamSettings: {
      network: "xhttp", security: "tls",
      tlsSettings: {alpn: ["h2", "http/1.1"], certificates: [{certificateFile: $crt, keyFile: $key}]},
      xhttpSettings: {path: $path, mode: "auto"}
    }
  }],
  outbounds: [{tag: "direct", protocol: "freedom"}]
}' > "$CONFIG_FILE"

xray run -test -c "$CONFIG_FILE" >/dev/null

CERT_SHA256=$(cert_sha256)
[ -n "$CERT_SHA256" ] || die "cannot read certificate fingerprint"
PATH_ENC=$(printf '%s' "$XHTTP_PATH" | sed 's|/|%2F|g')
{
  echo "=== xhttp-tls ==="
  echo "certificate sha256 (pinned by the link below): $CERT_SHA256"
  print_hint
  echo
  echo "VLESS + XHTTP + TLS (tcp/$XHTTP_PORT):"
  echo "vless://$UUID@$SERVER_ADDR:$XHTTP_PORT?encryption=none&security=tls&sni=$CERT_CN&alpn=h2&fp=chrome&pcs=$CERT_SHA256&type=xhttp&path=$PATH_ENC&mode=auto#xhttp-tls"
} | tee "$DATA_DIR/links.txt"

exec xray run -c "$CONFIG_FILE"
