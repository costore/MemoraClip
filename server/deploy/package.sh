#!/bin/bash
# Usage: package.sh path/to/server empty-directory
set -euo pipefail
image=$2
mkdir -p "$image/rootfs"
install -m 0555 "$1" "$image/rootfs/server"
install -D -m 0444 /etc/ssl/certs/ca-certificates.crt "$image/rootfs/etc/ssl/certs/ca-certificates.crt"
for notice in /usr/share/doc/libcurl4*/copyright; do
    if [[ -f $notice ]]; then
        install -D -m 0444 "$notice" "$image/rootfs/usr/share/doc/clip/libcurl-copyright"
        break
    fi
done
install -D -m 0444 "$(dirname "$0")/../THIRD_PARTY_NOTICES.txt" \
    "$image/rootfs/usr/share/doc/clip/THIRD_PARTY_NOTICES.txt"
libs=$(ldd "$1")
if grep -q 'not found' <<< "$libs"; then exit 1; fi
while read -r lib; do
    cp -L --parents "$lib" "$image/rootfs/"
done < <(awk '{for(i=1;i<=NF;i++)if($i~/^\//)print $i}' <<< "$libs")
chmod -R a+rX "$image/rootfs"
