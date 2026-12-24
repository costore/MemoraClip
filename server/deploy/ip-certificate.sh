#!/bin/bash
# One foreground issuance or renewal on claude_host. No keys are copied back.
set -euo pipefail
umask 077
cd "$(dirname "$0")"
usage() { echo 'Usage: ip-certificate.sh --staging|--live [--domain clip.example.org] [--agree-tos]' >&2; exit 2; }
case ${1:-} in
    --staging|--live) mode=$1; shift ;;
    *) usage ;;
esac
consent=
domain=
while (( $# )); do
    case "$1" in
        --agree-tos) [[ -z $consent ]] || usage; consent=$1; shift ;;
        --domain)
            [[ -z $domain && $# -ge 2 ]] || usage
            # Only a canonical host label sequence is passed to the SSH shell.
            [[ $2 =~ ^[a-z0-9][a-z0-9.-]*[.][a-z][a-z0-9-]*$ && ${#2} -le 253 ]] || usage
            domain="--domain $2"
            shift 2 ;;
        *) usage ;;
    esac
done
remote() { ssh -T -o BatchMode=yes -o ConnectTimeout=10 claude_host "$@"; }
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
export COPYFILE_DISABLE=1
# The Python client stays outside the container. Install only its pinned
# wheels and the issuance code, never the repository or deployment secrets.
files=(ip_certificate.py acme_proof.py configure_mcp.py requirements-acme.txt)
version=$(shasum -a 256 "${files[@]}" | shasum -a 256 | cut -c1-20)
[[ $version =~ ^[0-9a-f]{20}$ ]]
entry=client-$version
ready=$(remote "set -eu
    cd \"\$HOME/server\"
    test -f .clip-instance && test -f data/clip.sqlite && test ! -L private && test ! -L private/acme || exit 2
    python3 -c 'import sys,platform; assert sys.version_info[:2]==(3,12) and platform.machine()==\"x86_64\" and sys.platform==\"linux\"'
    if test -f private/acme/$entry/ip_certificate.py; then echo yes; else echo no; fi")
if [[ $ready == no ]]; then
    mkdir "$scratch/client"
    uv pip install --target "$scratch/client" --python-version 3.12 --python-platform x86_64-manylinux_2_35 \
        --only-binary=:all: --default-index https://pypi.org/simple -r requirements-acme.txt
    cp "${files[@]}" "$scratch/client/"
    tar -czf "$scratch/client.tgz" -C "$scratch/client" .
    digest=$(shasum -a 256 "$scratch/client.tgz" | awk '{print $1}')
    remote "set -eu
        umask 077
        cd \"\$HOME/server/private\"
        mkdir -p acme
        cd acme
        stage=\$(mktemp -d .stage.XXXXXXXX)
        trap 'rm -rf -- \"\$stage\"' EXIT
        cat > \"\$stage/client.tgz\"
        echo '$digest  '\$stage/client.tgz | sha256sum --status -c -
        mkdir \"\$stage/client\"
        tar -xzf \"\$stage/client.tgz\" -C \"\$stage/client\"
        python3 -B -s \"\$stage/client/ip_certificate.py\" --help >/dev/null
        mv -T \"\$stage/client\" $entry" < "$scratch/client.tgz"
else
    [[ $ready == yes ]]
fi
remote "cd \"\$HOME/server/private/acme\" && exec python3 -B -s $entry/ip_certificate.py $mode $domain $consent"
