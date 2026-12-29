# Shared helpers (POSIX sh). Sourced, never executed directly.

DATA_DIR="${DATA_DIR:-/data}"
STATE_FILE="$DATA_DIR/state.env"
CONFIG_FILE="$DATA_DIR/config.json"
CERT_DIR="${CERT_DIR:-$DATA_DIR/cert}"
CERT_FILE="$CERT_DIR/server.crt"
KEY_FILE="$CERT_DIR/server.key"
CERT_CN="${CERT_CN:-cn.bing.com}"
CERT_DAYS="${CERT_DAYS:-3650}"
LISTEN_ADDR="${LISTEN_ADDR:-::}"
if [ -z "${SERVER_ADDR:-}" ]; then
  SERVER_ADDR=YOUR_SERVER_IP
  SERVER_ADDR_HINT=1
else
  SERVER_ADDR_HINT=0
fi

die() { echo "error: $*" >&2; exit 1; }

# check_regex NAME ERE -- the value of variable NAME must match ERE.
check_regex() {
  eval "_v=\${$1}"
  printf '%s\n' "$_v" | grep -Eq "$2" || die "$1 has an invalid value: $_v"
}

check_port() {
  check_regex "$1" '^[1-9][0-9]{0,4}$'
  eval "_v=\${$1}"
  [ "$_v" -le 65535 ] || die "$1 must be between 1 and 65535: $_v"
}

init_state() {
  mkdir -p "$DATA_DIR"
  touch "$STATE_FILE"
}

# ensure NAME CMD [ARG...] -- sets and exports NAME.
# Precedence: environment, then $STATE_FILE, then stdout of CMD (generated once, appended to $STATE_FILE).
ensure() {
  _name=$1; shift
  eval "_val=\${$_name:-}"
  if [ -z "$_val" ]; then
    _val=$(sed -n "s/^$_name=//p" "$STATE_FILE" | tail -n 1)
  fi
  if [ -z "$_val" ]; then
    _val=$("$@") || die "cannot generate $_name"
    [ -n "$_val" ] || die "cannot generate $_name"
    printf '%s=%s\n' "$_name" "$_val" >> "$STATE_FILE"
  fi
  export "$_name=$_val"
}

# SHA-256 of the leaf certificate: lowercase hex, no colons (Xray `pcs` / Hysteria2 `pinSHA256`).
cert_sha256() {
  openssl x509 -in "$CERT_FILE" -noout -fingerprint -sha256 | cut -d= -f2 | tr -d ':' | tr 'A-F' 'a-f'
}

print_hint() {
  if [ "$SERVER_ADDR_HINT" = 1 ]; then
    echo "NOTE: SERVER_ADDR is not set; replace YOUR_SERVER_IP in the links with this server's address."
  fi
}
