#!/usr/bin/env bash
# Tests install.sh with a made-up release on disk. Needs neither the network nor a build
set -euo pipefail
cd "$(dirname "$0")/.."

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export PUYVISOR_RELEASES_URL="file://$work/releases"
export PUYVISOR_INSTALL_DIR="$work/my bin"
unset PUYVISOR_VERSION

fail() {
  echo "FAILED: $1" >&2
  cat "$work/log" >&2
  exit 1
}

# release <folder> <version>
release() {
  local out="$work/releases/$1" target
  mkdir -p "$out"
  for target in linux-x64 macos-arm64 macos-x64; do
    mkdir -p "$work/puyvisor-$target"
    printf '#!/bin/sh\necho "puyvisor %s"\n' "$2" > "$work/puyvisor-$target/puyvisor"
    cp "$work/puyvisor-$target/puyvisor" "$work/puyvisor-$target/puyvisor-vz"
    tar -czf "$out/puyvisor-$target.tar.gz" -C "$work" "puyvisor-$target"
  done
  if command -v sha256sum >/dev/null; then
    (cd "$out" && sha256sum puyvisor-* > SHA256SUMS)
  else
    (cd "$out" && shasum -a 256 puyvisor-* > SHA256SUMS)
  fi
}

# Through a pipe, as users run it
install() { sh < install.sh > "$work/log" 2>&1; }
installed() { [ "$("$PUYVISOR_INSTALL_DIR/puyvisor" version)" = "puyvisor $1" ]; }

release latest/download 2.0.0
release download/v1.0.0 1.0.0

PUYVISOR_VERSION=1.0.0 install || fail 'install a version'
installed 1.0.0 || fail 'the version asked for is installed'
grep -qF "export PATH=\"$PUYVISOR_INSTALL_DIR:\$PATH\"" "$work/log" || fail 'show how to change PATH'

PATH="$PUYVISOR_INSTALL_DIR:$PATH" install || fail 'update to the latest'
installed 2.0.0 || fail 'the latest version is installed'
if grep -q 'export PATH' "$work/log"; then fail 'say nothing of PATH when it is right'; fi
if [ "$(uname -s)" = Darwin ]; then
  [ -x "$PUYVISOR_INSTALL_DIR/puyvisor-vz" ] || fail 'puyvisor-vz is installed on macOS'
fi

release latest/download 3.0.0
for archive in "$work"/releases/latest/download/*.tar.gz; do echo broken >> "$archive"; done
if install; then fail 'refuse a wrong hash'; fi
grep -q 'nothing was installed' "$work/log" || fail 'say that the hash is wrong'
installed 2.0.0 || fail 'keep the old version after a wrong hash'

if PUYVISOR_VERSION=9.9.9 install; then fail 'refuse a version that does not exist'; fi
installed 2.0.0 || fail 'keep the old version after a failed download'

echo 'install.sh: all passed'
