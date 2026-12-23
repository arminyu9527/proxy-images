#!/bin/sh
set -eu
umask 077
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/common/lib.sh"

LOG_LEVEL="${LOG_LEVEL:-warn}"
REALITY_PORT="${REALITY_PORT:-443}"
HY2_PORT="${HY2_PORT:-443}"
REALITY_SNI="${REALITY_SNI:-www.cloudflare.com}"

check_regex LOG_LEVEL '^(trace|debug|info|warn|error|fatal|panic)$'
check_port REALITY_PORT
check_port HY2_PORT
check_regex REALITY_SNI '^[A-Za-z0-9.-]+$'

init_state
sh "$ROOT/common/gen-cert.sh"

reality_keypair() {
  out=$(sing-box generate reality-keypair) || return 1
  p=$(printf '%s\n' "$out" | awk '/PrivateKey/ {print $2}')
  u=$(printf '%s\n' "$out" | awk '/PublicKey/ {print $2}')
  [ -n "$p" ] && [ -n "$u" ] || return 1
  printf '%s/%s' "$p" "$u"
}

ensure UUID cat /proc/sys/kernel/random/uuid
ensure SHORT_ID openssl rand -hex 8
ensure HY2_PASSWORD openssl rand -hex 16
if [ -n "${REALITY_PRIVATE_KEY:-}" ] || [ -n "${REALITY_PUBLIC_KEY:-}" ]; then
  [ -n "${REALITY_PRIVATE_KEY:-}" ] && [ -n "${REALITY_PUBLIC_KEY:-}" ] ||
    die "REALITY_PRIVATE_KEY and REALITY_PUBLIC_KEY must be set together"
else
  ensure REALITY_KEYPAIR reality_keypair
  REALITY_PRIVATE_KEY=${REALITY_KEYPAIR%/*}
  REALITY_PUBLIC_KEY=${REALITY_KEYPAIR#*/}
fi

check_regex UUID '^[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}$'
check_regex SHORT_ID '^([0-9A-Fa-f]{2}){1,8}$'
check_regex HY2_PASSWORD '^[A-Za-z0-9._~-]+$'
check_regex REALITY_PRIVATE_KEY '^[A-Za-z0-9_-]{43}$'
check_regex REALITY_PUBLIC_KEY '^[A-Za-z0-9_-]{43}$'

jq -n \
  --arg level "$LOG_LEVEL" --arg listen "$LISTEN_ADDR" \
  --argjson rport "$REALITY_PORT" --argjson hport "$HY2_PORT" \
  --arg uuid "$UUID" --arg sni "$REALITY_SNI" \
  --arg priv "$REALITY_PRIVATE_KEY" --arg sid "$SHORT_ID" \
  --arg pw "$HY2_PASSWORD" --arg crt "$CERT_FILE" --arg key "$KEY_FILE" '
{
  log: {level: $level, timestamp: true},
  inbounds: [
    {
      type: "vless", tag: "vless-reality", listen: $listen, listen_port: $rport,
      users: [{uuid: $uuid, flow: "xtls-rprx-vision"}],
      tls: {
        enabled: true, server_name: $sni,
        reality: {enabled: true, handshake: {server: $sni, server_port: 443}, private_key: $priv, short_id: [$sid]}
      }
    },
    {
      type: "hysteria2", tag: "hy2", listen: $listen, listen_port: $hport,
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
  echo "=== reality-hy2 ==="
  echo "certificate sha256 (pinned by the links below): $CERT_SHA256"
  print_hint
  echo
  echo "VLESS + Vision + Reality (tcp/$REALITY_PORT):"
  echo "vless://$UUID@$SERVER_ADDR:$REALITY_PORT?encryption=none&flow=xtls-rprx-vision&security=reality&sni=$REALITY_SNI&fp=chrome&pbk=$REALITY_PUBLIC_KEY&sid=$SHORT_ID&type=tcp#reality-vision"
  echo
  echo "Hysteria2 (udp/$HY2_PORT):"
  echo "hysteria2://$HY2_PASSWORD@$SERVER_ADDR:$HY2_PORT/?insecure=1&pinSHA256=$CERT_SHA256&sni=$CERT_CN#hy2"
} | tee "$DATA_DIR/links.txt"

exec sing-box run -c "$CONFIG_FILE"
