#!/bin/bash
# Isolated macOS LAN test. TLS control stays on loopback.
set -euo pipefail
umask 077
: "${CLIP_TEST_PRIVATE:?directory produced by create-test-keys.py}"
: "${CLIP_LAN_BINARY:?path of the native server executable}"
ip=$(ipconfig getifaddr "${CLIP_LAN_IFACE:-en0}")
python3 - "$ip" <<'PY'
from ipaddress import IPv4Address, IPv4Network
import sys
ip = IPv4Address(sys.argv[1])
if not any(ip in IPv4Network(n) for n in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")):
    sys.exit("LAN test requires a private IPv4 address")
PY
export CLIP_SERVER_IPV4="$ip" CLIP_UDP_BIND="$ip" CLIP_UDP_PORT=4443
export CLIP_TLS_LISTEN=127.0.0.1:19443 CLIP_GRANT_TTL="${CLIP_GRANT_TTL:-8760h}"
# Do not share an encrypted credential store across target addresses.
base="$CLIP_TEST_PRIVATE/lan/$ip"
mkdir -p "$base/data"
export CLIP_DATA_DIR="$base/data" CLIP_MASTER_FILE="$base/master"
if [[ ! -e "$CLIP_MASTER_FILE" ]]; then
  [[ -z "$(ls -A "$CLIP_DATA_DIR")" ]] || { echo "Existing store has no key" >&2; exit 1; }
  key=$(mktemp "$base/.master.XXXXXX")
  trap 'rm -f "$key"' EXIT
  openssl rand 32 > "$key"
  ln "$key" "$CLIP_MASTER_FILE"
  rm -f "$key"
  trap - EXIT
fi
export CLIP_CERT_FILE="$CLIP_TEST_PRIVATE/api/tunnel.pem" CLIP_TLS_KEY_FILE="$CLIP_TEST_PRIVATE/api/tunnel.key"
echo "Local control tls://$CLIP_TLS_LISTEN and DTLS $CLIP_UDP_BIND:$CLIP_UDP_PORT"
exec "$CLIP_LAN_BINARY"
