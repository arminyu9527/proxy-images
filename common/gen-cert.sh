#!/bin/sh
# Create a generic self-signed certificate (ECDSA P-256) unless one already exists.
# Env: CERT_DIR (default /data/cert), CERT_CN (default cn.bing.com), CERT_SAN (extra SANs, e.g. "DNS:a.com,IP:1.2.3.4"), CERT_DAYS (default 3650).
set -eu
umask 077
. "$(dirname "$0")/lib.sh"

check_regex CERT_CN '^[A-Za-z0-9.-]+$'
check_regex CERT_DAYS '^[0-9]+$'
if [ -n "${CERT_SAN:-}" ]; then
  check_regex CERT_SAN '^(DNS|IP):[A-Za-z0-9.:*-]+(,(DNS|IP):[A-Za-z0-9.:*-]+)*$'
fi

mkdir -p "$CERT_DIR"
# Fast path before taking the lock: an existing (or user-supplied, possibly read-only) pair needs no lock file.
if [ -s "$CERT_FILE" ] && [ -s "$KEY_FILE" ]; then
  exit 0
fi
(
  flock 9
  if [ -s "$CERT_FILE" ] && [ -s "$KEY_FILE" ]; then
    exit 0
  fi
  san="DNS:$CERT_CN,DNS:localhost,IP:127.0.0.1"
  if [ -n "${CERT_SAN:-}" ]; then
    san="$san,$CERT_SAN"
  fi
  tmp=$(mktemp -d "$CERT_DIR/.gen.XXXXXX")
  trap 'rm -rf "$tmp"' EXIT
  if ! out=$(openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -sha256 \
    -days "$CERT_DAYS" -subj "/CN=$CERT_CN" \
    -addext "subjectAltName=$san" \
    -addext "basicConstraints=critical,CA:FALSE" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=serverAuth" \
    -keyout "$tmp/server.key" -out "$tmp/server.crt" 2>&1); then
    echo "$out" >&2
    die "cannot generate certificate"
  fi
  chmod 600 "$tmp/server.key"
  chmod 644 "$tmp/server.crt"
  mv "$tmp/server.key" "$KEY_FILE"
  mv "$tmp/server.crt" "$CERT_FILE"
  echo "generated self-signed certificate: $CERT_FILE" >&2
) 9>"$CERT_DIR/.lock"
