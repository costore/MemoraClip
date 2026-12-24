#!/usr/bin/env bash
# Reboot after each operation. Uses the same PSA implementation as build-host.sh.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${ZEPHYR_BASE:?Set the NCS v3.3.0 zephyr directory}"
src="$ZEPHYR_BASE/../modules/crypto/mbedtls"
lib=${WORK:-"$PWD/../../build-host"}/mbedtls/library
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
build_storage_test() {
  "${CC:-cc}" -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined \
    -fno-omit-frame-pointer -DMBEDTLS_PLATFORM_MEMORY -Itests/host/posix \
    -Iinclude -I"$src/include" -I"$src/include/library" \
    -DCONFIG_CLIP_REQUIRE_HUK="$2" tests/host/upload_store_test.c \
    src/upload_config.c -L"$lib" -lmbedcrypto -o "$out/$1"
}
build_storage_test store 0
build_storage_test strict 1
cd "$out"
./strict require-huk
./store fail-migration
test ! -e upload.v1
./store one
cp upload.v1 previous
for failure in short sync rename; do
  ./store "$failure"
  cmp upload.v1 previous
  ./store one
done
rc=0
./store powercut || rc=$?
test "$rc" = 73 && test -s upload.v1.tmp || exit 1
cmp upload.v1 previous
./store one
./store save
./store five
cp upload.v1 five-original
./store old-size
cp upload.v1 previous-version
./store fail-migration
cmp upload.v1 previous-version
./store save-name
./store check-name
cp five-original upload.v1
./store legacy-radio
cp upload.v1 old-mode
./store fail-migration
cmp upload.v1 old-mode
./store station
cp upload.v1 migrated
./store station
cmp upload.v1 migrated
cp five-original upload.v1
./store invalid-radio
./store corrupt
cp five-original upload.v1
./store wrong-device
./strict require-huk
mv upload.local private-key
./store corrupt
test ! -e upload.local
mv private-key upload.local
cp upload.v1 original
python3 - <<'PY'
from pathlib import Path
p = Path('upload.v1')
data = bytearray(p.read_bytes())
data[-1] ^= 1
p.write_bytes(data)
PY
./store corrupt
printf 'x' >>upload.v1
./store corrupt
cp original upload.v1
./store five
echo "PASS PSA sealed storage, migration, restart, fault injection, corruption and HUK requirement"
