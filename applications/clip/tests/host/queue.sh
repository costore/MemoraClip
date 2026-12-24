#!/usr/bin/env bash
# Build the unmodified upload worker, AT handlers, queue and DTLS code.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${ZEPHYR_BASE:?Set ZEPHYR_BASE and run server/tests/build-host.sh first}"
src="$ZEPHYR_BASE/../modules/crypto/mbedtls"
out=${WORK:-"$PWD/../../build-host"}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
app="$PWD"
flags=()
relay=("$app/src/upload_relay.c")
PYTHONPATH=tests/host python3 - <<'PY' > "$tmp/catalog.inc"
from pathlib import Path
from catalog import storage_reader
print(storage_reader(Path("src/storage.c").read_text()))
PY
if [[ -n "${CLIP_QUEUE_SNAPSHOT:-}" ]]; then
    # Replay the installed build with today's test harness. Do not edit the
    # installed snapshot to make it fit newer diagnostic fields.
    app=$(cd "$CLIP_QUEUE_SNAPSHOT/applications/clip" && pwd)
    (cd "$app/../.." && shasum -a 256 -c "$out/recovery/source-1.1.0.sha256" >/dev/null)
    relay=()
    flags=(-DQUEUE_TEST_110 -Wno-error=unused-variable)
    echo 'Verified 1.1.0 snapshot for host queue test'
fi
"${CC:-cc}" -std=gnu11 -Wall -Wextra -Werror -Wno-unused-parameter -Wno-sign-compare \
   ${flags[@]+"${flags[@]}"} \
   -fno-omit-frame-pointer -fsanitize=address,undefined -DMBEDTLS_PLATFORM_MEMORY \
   -DMBEDTLS_SSL_OUT_CONTENT_LEN=1280 -DMBEDTLS_SSL_IN_CONTENT_LEN=1280 \
   -I"$tmp" -Itests/host/posix -I"$app/include" -I"$src/include" -I"$src/include/library" \
   -include tests/host/posix/clip.h -DCONFIG_CLIP_UPLOAD_PAYLOAD=1120 \
   -DCONFIG_CLIP_UPLOAD_WINDOW=16 -DCONFIG_CLIP_UPLOAD_INTERVAL_US=200 \
   "$app"/src/{transfer,upload_control,upload_config,upload_store,upload_protocol,upload_dtls}.c \
   ${relay[@]+"${relay[@]}"} tests/host/queue_test.c \
   -L"$out/mbedtls/library" -lmbedtls -lmbedx509 -lmbedcrypto -o "$tmp/queue"
python3 ../../server/tests/queue_integration.py "$tmp/queue" "$@"
