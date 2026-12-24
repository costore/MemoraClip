#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
lib=../../lib/speexdsp/speexdsp

# Match the firmware's fixed-point KISS FFT and Zephyr allocation hooks.
# Fixed-point Speex uses wrapping arithmetic and shifts of negative samples.
cat >"$out/hooks.h" <<'EOF'
#include <zephyr/kernel.h>
void *k_malloc(size_t size);
void k_free(void *ptr);
EOF
flags=(-std=gnu11 -O2 -fno-omit-frame-pointer -fsanitize=address,undefined -fno-sanitize-recover=all
       -Itests/host/posix -Iinclude -I"$lib/include" -I"$lib/libspeexdsp"
       -include "$out/hooks.h" -DOS_SUPPORT_CUSTOM -DUSE_KISS_FFT=1 -DEXPORT=
       -DRANDOM_PREFIX=speex -DFIXED_POINT=0 -DFLOAT=1 -DDISABLE_FLOAT_API=0)
for unit in preprocess filterbank fftwrap mdf scal kiss_fft kiss_fftr smallft; do
    "${CC:-cc}" "${flags[@]}" -fwrapv -fno-sanitize=shift-base \
        -c "$lib/libspeexdsp/$unit.c" -o "$out/$unit.o"
done
"${CC:-cc}" "${flags[@]}" -Wall -Wextra -Werror tests/host/denoise_test.c \
    -DCONFIG_SPEEXDSP=1 tests/host/audio_pcm_test.c src/audio_{denoise,pcm}.c \
    "$out"/*.o -lm -o "$out/denoise"
"$out/denoise"
