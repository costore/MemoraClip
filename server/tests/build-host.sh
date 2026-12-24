#!/bin/bash
# Compile the identical C client with NCS's Mbed TLS on the developer host.
set -euo pipefail
root=$(cd "$(dirname "$0")"/../.. && pwd)
: "${ZEPHYR_BASE:?Set ZEPHYR_BASE to the NCS v3.3.0 zephyr directory}"
src="$ZEPHYR_BASE/../modules/crypto/mbedtls"
out=${WORK:-"$root/build-host"}
flags="-I$src/include/library -DMBEDTLS_PLATFORM_MEMORY -DMBEDTLS_SSL_OUT_CONTENT_LEN=1280 -DMBEDTLS_SSL_IN_CONTENT_LEN=1280"
generator=()
if command -v ninja > /dev/null; then generator=(-G Ninja); fi
cmake -S "$src" -B "$out/mbedtls" "${generator[@]}" -DCMAKE_BUILD_TYPE=MinSizeRel \
    -DENABLE_TESTING=OFF -DENABLE_PROGRAMS=OFF -DMBEDTLS_FATAL_WARNINGS=OFF \
    -DCMAKE_C_FLAGS="$flags"
cmake --build "$out/mbedtls" -j 6
cd "$root"
cc $flags -Wall -Wextra -Werror -Os -I"$src/include" -Iapplications/clip/include \
   applications/clip/src/upload_dtls.c server/tests/probe.c \
   -L"$out/mbedtls/library" -lmbedtls -lmbedx509 -lmbedcrypto -o "$out/dtls-probe"
cc $flags -Wall -Wextra -Werror -Os -I"$src/include" -Iapplications/clip/include \
   applications/clip/src/upload_dtls.c applications/clip/src/upload_protocol.c server/tests/sample.c \
   -L"$out/mbedtls/library" -lmbedtls -lmbedx509 -lmbedcrypto -o "$out/dtls-sample"
cc $flags -Wall -Wextra -Werror -Os -I"$src/include" -Iapplications/clip/include \
   -Iapplications/clip/tests/host/posix \
   applications/clip/src/upload_dtls.c applications/clip/src/upload_protocol.c server/tests/live.c \
   -L"$out/mbedtls/library" -lmbedtls -lmbedx509 -lmbedcrypto -o "$out/dtls-live"
