#!/bin/bash
# --upgrade resets test data. --service-only keeps the current database and media.
# Build on claude_host from a narrow source archive. Never send the workspace,
# test credentials, recordings or CA key to the Docker build context.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${CLIP_TEST_PRIVATE:?private directory created by create-test-keys.py}"
: "${CLIP_SERVER_IPV4:?public IPv4}"
bind=${CLIP_TEST_BIND:?host IPv4 interface}
udp=${CLIP_UDP_PORT:-443}
tcp=${CLIP_TLS_PORT:-443}
limit=${CLIP_MAX_DEVICES:-100}
ttl=${CLIP_GRANT_TTL:-8760h}
mode=${1:---service-only}
case "$mode" in
    --check|--init|--upgrade|--service-only) ;;
    *) echo "Usage: publish-test.sh [--check | --service-only | --upgrade | --init [release]]" >&2; exit 2;;
esac
[[ $# -le 1 || ($# -eq 2 && $mode == --init) ]] || exit 2
[[ ${CLIP_ENABLE_RENEWAL:-0} == 0 || (${CLIP_ENABLE_RENEWAL:-0} == 1 && $mode == --service-only) ]] || exit 2
[[ $bind =~ ^[0-9.]+$ && $CLIP_SERVER_IPV4 =~ ^[0-9.]+$ ]]
[[ $udp =~ ^[1-9][0-9]{0,4}$ && $tcp =~ ^[1-9][0-9]{0,4}$ ]]
[[ $limit =~ ^[1-9][0-9]{0,9}$ ]] && (( 10#$limit <= 2147483647 )) || exit 2
[[ $ttl =~ ^[1-9][0-9]{0,7}[smh]$ ]] || exit 2
origin=tls://$CLIP_SERVER_IPV4
if [[ $tcp != 443 ]]; then origin="$origin:$tcp"; fi
remote() { ssh -o BatchMode=yes -T claude_host "$@"; }
ports() {
    remote python3 - "$bind" "$udp" "$bind" "$tcp" "$@" < server/deploy/check-ports.py
}
health() {
    ports --live
    local public
    public=$(remote 'sed -n "s|^CLIP_MCP_ORIGIN=https://|tls://|p" "$HOME/server/.env"')
    if [[ -n $public ]]; then
        python3 server/deploy/check-ready.py "$public" --target-id "$CLIP_SERVER_IPV4"
    else
        python3 server/deploy/check-ready.py "$origin" "$CLIP_TEST_PRIVATE/api/test-ca.pem"
    fi
    remote python3 - --check < server/deploy/configure_mcp.py
}
case "$mode" in
    --check) health; exit ;;
    --service-only) echo 'Service only: retain database, phone links, recordings and firmware'; ports --live ;;
    --upgrade) echo 'Clean test release: reset previous database and recordings on activation'; ports --live ;;
    --init) ports ;;
esac
umask 077
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/deps"
if [[ ${CLIP_ENABLE_RENEWAL:-0} == 1 ]]; then
    touch "$tmp/enable-renewal"
fi
export COPYFILE_DISABLE=1
for name in libhv-1.3.4 json-3.12.0 qr-1.8.0; do
    if [[ -n ${CLIP_ARCHIVES:-} ]]; then
        cp "$CLIP_ARCHIVES/$name.tar.gz" "$tmp/deps/"
    else
        case "$name" in libhv-*) var=hv_url;; qr-*) var=qr_url;; *) var=json_url;; esac
        url=$(awk -v key="set($var" '$1==key {sub(/\)$/,"",$2); print $2}' server/CMakeLists.txt)
        curl --proto '=https' --fail --location --silent --show-error --retry 3 \
            "$url" -o "$tmp/deps/$name.tar.gz"
    fi
done
if [[ -n ${2:-} ]]; then
    python3 server/deploy/publish_firmware.py "$2" --stage "$tmp/firmware"
else
    mkdir "$tmp/firmware"
fi
(
    cd "$CLIP_TEST_PRIVATE/api"
    shasum -a 256 master server.pem server.key test-ca.pem > "$tmp/key-check"
    if [[ $mode == --init ]]; then
        mkdir -p "$tmp/private/api"
        cp master server.pem server.key test-ca.pem "$tmp/private/api/"
    fi
)
# All values interpolated by the remote shell have been syntax-checked.
printf 'CLIP_SERVER_IPV4=%s\nCLIP_TEST_BIND=%s\nCLIP_UDP_PORT=%s\nCLIP_TLS_PORT=%s\nCLIP_MAX_DEVICES=%s\nCLIP_GRANT_TTL=%s\n' \
    "$CLIP_SERVER_IPV4" "$bind" "$udp" "$tcp" "$limit" "$ttl" > "$tmp/settings"
tar -czf "$tmp/source.tgz" server/CMakeLists.txt server/THIRD_PARTY_NOTICES.txt server/*/*.cc server/*/*.h \
    server/tests/test_wire.py server/tests/test_renewal.py server/tests/mcp_wire.py server/deploy/{*.sh,*.py,Dockerfile.runtime,compose.yaml} \
    lib/opus/opus
tar -czf "$tmp.tgz" -C "$tmp" .
mv "$tmp.tgz" "$tmp/release.tgz"
sha=$(shasum -a 256 "$tmp/release.tgz" | awk '{print $1}')
remote "set -eu
umask 077
dir=\$(mktemp -d \"\$HOME/.tls-release.XXXXXXXX\")
trap 'rm -rf -- \"\$dir\"' EXIT
cd \"\$dir\"
cat > release.tgz
echo '$sha  release.tgz' | sha256sum -c -
tar -xzf release.tgz
tar -xzf source.tgz
bash server/deploy/release.sh $mode" < "$tmp/release.tgz"
health
