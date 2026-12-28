#!/bin/bash
# Builds the extension and the check program, signs it, and runs it on a Mac (Apple silicon)
set -u
cd "$(dirname "$0")" || exit 1
PUY=${PUY:-puy}
ext/build.sh || exit 1
[ -f disk.img ] || mkfile -n 64m disk.img
if [ ! -f linux-kernel ]; then
  # If Debian removed this version, take another one and its hash from .../images/SHA256SUMS
  curl -sSfL -o linux-kernel https://deb.debian.org/debian/dists/bookworm/main/installer-arm64/20230607+deb12u15/images/netboot/debian-installer/arm64/linux
fi
echo "84b9c190bb4589c4a9527e3191fec051f9f115e88f0a3e8afae96ba0dfb4dfef  linux-kernel" | shasum -a 256 -c || exit 1
"$PUY" build check -o out/check || exit 1
codesign --force --sign - --entitlements vz.entitlements out/check || exit 1
out/check
