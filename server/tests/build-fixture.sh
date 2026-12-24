#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")"/../.. && pwd)
out=${WORK:-"$root/build-host"}
mkdir -p "$out"
cd "$root/mobile/app/third_party/opus_flutter_android/android/libopus"
files=()
while read -r f; do files+=("$f"); done < <(
  awk '/^[A-Z_0-9]+ =/ { list=($1 ~ /^(OPUS|SILK|CELT)_SOURCES(_FLOAT)?$/) }
       list && $1 ~ /\.c$/ { print $1 }' opus_sources.mk silk_sources.mk celt_sources.mk
)
cc -O2 -DOPUS_BUILD -DVAR_ARRAYS -DHAVE_LRINT -DHAVE_LRINTF \
   -I. -Iinclude -Isilk -Isilk/float -Icelt "${files[@]}" \
   "$root/server/tests/opus-fixture.c" -lm -o "$out/opus-fixture"
