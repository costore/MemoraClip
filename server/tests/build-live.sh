#!/usr/bin/env bash
# Use the same fixed-point codec sources as the nRF5340 build.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
out=${WORK:-"$root/build-host"}
mkdir -p "$out"
cd "$root/lib/opus/opus"
files=()
while read -r f; do files+=("$f"); done < <(
  awk '/^[A-Z_0-9]+ =/ { list=($1 ~ /^(OPUS_SOURCES|SILK_SOURCES|SILK_SOURCES_FIXED|CELT_SOURCES)$/) }
       list && $1 ~ /\.c$/ { print $1 }' opus_sources.mk silk_sources.mk celt_sources.mk
)
"${CC:-cc}" -O2 -DOPUS_BUILD -DVAR_ARRAYS -DFIXED_POINT -DDISABLE_FLOAT_API \
  -I. -Iinclude -Isilk -Isilk/fixed -Icelt "${files[@]}" \
  "$root/server/tests/live_opus.c" -lm -o "$out/live-opus"
"$out/live-opus" | "$out/live-opus" --decode | tail -1
