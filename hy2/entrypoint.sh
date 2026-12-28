#!/bin/sh
set -eu
umask 077
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/common/lib.sh"

LOG_LEVEL="${LOG_LEVEL:-warn}"
HY2_PORT="${HY2_PORT:-443}"

check_regex LOG_LEVEL '^(trace|debug|info|warn|error|fatal|panic)$'
check_port HY2_PORT

init_state
sh "$ROOT/common/gen-cert.sh"

ensure HY2_PASSWORD openssl rand -hex 16
check_regex HY2_PASSWORD '^[A-Za-z0-9._~-]+$'

jq -n \
  --arg level "$LOG_LEVEL" --arg listen "$LISTEN_ADDR" --argjson port "$HY2_PORT" \
  --arg pw "$HY2_PASSWORD" --arg crt "$CERT_FILE" --arg key "$KEY_FILE" '
{
  log: {level: $level, timestamp: true},
  inbounds: [
    {
      type: "hysteria2", tag: "hy2", listen: $listen, listen_port: $port,
      users: [{password: $pw}],
      tls: {enabled: true, alpn: ["h3"], certificate_path: $crt, key_path: $key}
    }
  ],
  outbounds: [{type: "direct", tag: "direct"}],
  route: {
    rules: [{action: "resolve"}, {ip_is_private: true, action: "reject"}],
    final: "direct"
  }
}' > "$CONFIG_FILE"

sing-box check -c "$CONFIG_FILE"

CERT_SHA256=$(cert_sha256)
[ -n "$CERT_SHA256" ] || die "cannot read certificate fingerprint"
{
  echo "=== hy2 ==="
  print_hint
  echo "Hysteria2 (udp/$HY2_PORT), self-signed certificate; the link makes clients skip verification (insecure=1):"
  echo "hysteria2://$HY2_PASSWORD@$SERVER_ADDR:$HY2_PORT/?insecure=1&sni=$CERT_CN#hy2"
  echo
  echo "certificate sha256 (append &pinSHA256=<this> to the link to pin the certificate): $CERT_SHA256"
} | tee "$DATA_DIR/links.txt"

exec sing-box run -c "$CONFIG_FILE"
