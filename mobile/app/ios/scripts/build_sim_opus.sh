#!/bin/bash
# opus_flutter_ios 3.0.1 ships an Intel-only Simulator slice. Rebuild the
# same ABI for the simulator from this app's existing portable Opus sources.
# Device builds continue using the plugin's signed device framework.
set -euo pipefail
src="$PODS_ROOT/../../third_party/opus_flutter_android/android/libopus"
template="$PODS_ROOT/../.symlinks/plugins/opus_flutter_ios/ios/opus.xcframework/ios-x86_64-simulator/opus.framework"
out="$PODS_XCFRAMEWORKS_BUILD_DIR/opus_flutter_ios/opus.framework"
mkdir -p "$out"
rsync -a --exclude=opus --exclude=_CodeSignature "$template/" "$out/"
cd "$src"
archs=()
for arch in $ARCHS; do archs+=(-arch "$arch"); done
# Upstream makefiles list the architecture-independent and float sources.
# Do not include the fixed-point, x86 dispatch or Android assembly variants.
sources=()
while read -r source; do sources+=("$source"); done < <(
  awk '/^[A-Z_0-9]+ =/ { in_list=($1 ~ /^(OPUS|SILK|CELT)_SOURCES(_FLOAT)?$/) }
       in_list && $1 ~ /\.c$/ { print $1 }' opus_sources.mk silk_sources.mk celt_sources.mk
)
xcrun --sdk iphonesimulator clang -dynamiclib "${archs[@]}" -isysroot "$SDKROOT" \
  -mios-simulator-version-min=15.0 -O2 -DOPUS_BUILD -DVAR_ARRAYS -DHAVE_LRINT -DHAVE_LRINTF \
  -I. -Iinclude -Isilk -Isilk/float -Icelt "${sources[@]}" \
  -install_name @rpath/opus.framework/opus -o "$out/opus"
