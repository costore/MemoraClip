#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${ZEPHYR_BASE:?Set ZEPHYR_BASE to the NCS v3.3.0 zephyr directory}"
src="$ZEPHYR_BASE/../modules/crypto/mbedtls"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror -pthread -O2 -fno-omit-frame-pointer \
    -fsanitize="${CLIP_SANITIZER:-address,undefined}" -Itests/host/posix -Iinclude \
    -I"$src/include" -I"$src/include/library" tests/host/live_capture_test.c -o "$out/live"
"$out/live"
