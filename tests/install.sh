#!/usr/bin/env bash
# Tests install.sh with a made-up release on disk. Needs neither the network nor a build
set -euo pipefail
cd "$(dirname "$0")/.."

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export PUYVISOR_RELEASES_URL="file://$work/releases"
export PUYVISOR_INSTALL_DIR="$work/my bin"
unset PUYVISOR_VERSION PUYVISOR_SILENT ZDOTDIR XDG_CONFIG_HOME
export PUYVISOR_ADD_TO_PATH=0
export HOME="$work/home" SHELL=/bin/zsh GITHUB_PATH="$work/github-path"
mkdir "$HOME"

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

# From here on, PATH in the profile
unset PUYVISOR_VERSION
release latest/download 2.0.0
rc="$HOME/.zshrc"
line="export PATH=\"$PUYVISOR_INSTALL_DIR:\$PATH\""
unset PUYVISOR_ADD_TO_PATH
CI=true install || fail 'do not wait for an answer in CI'
[ ! -e "$rc" ] || fail 'leave the profile alone in CI'

PUYVISOR_SILENT=1 PUYVISOR_ADD_TO_PATH=0 install || fail 'install silently without PATH'
[ ! -e "$rc" ] || fail 'leave the profile alone when told to'
printf 'made up' > "$rc"
PUYVISOR_SILENT=1 install || fail 'install silently'
[ ! -s "$work/log" ] || fail 'print nothing when silent'
[ "$(head -n 1 "$rc")" = 'made up' ] || fail 'keep the profile as it is'
[ "$(cat "$GITHUB_PATH")" = "$PUYVISOR_INSTALL_DIR" ] || fail 'add the folder for the next steps'
PUYVISOR_SILENT=1 install || fail 'install silently again'
[ "$(grep -cxF "$line" "$rc")" = 1 ] || fail 'add the folder only once'

# answer <text>: runs the installer in a terminal of its own, and types the text and Enter
answer() {
  env -u CI python3 - "$1" > "$work/log" 2>&1 <<'PYTHON'
import os, pty, sys
pid, fd = pty.fork()
if pid == 0:
    os.execvp('sh', ['sh', '-c', 'cat install.sh | sh'])
output, asked = b'', False
while True:
    try:
        data = os.read(fd, 4096)
    except OSError:
        break
    if not data:
        break
    output += data
    if not asked and b'[Y/n]' in output:
        asked = True
        os.write(fd, sys.argv[1].encode() + b'\n')
print(output.decode())
sys.exit(0 if asked and os.waitpid(pid, 0)[1] == 0 else 1)
PYTHON
}
rm "$rc"
answer n || fail 'ask, and take no for an answer'
[ ! -e "$rc" ] || fail 'leave the profile alone after no'
answer '' || fail 'ask, and take Enter for yes'
grep -qxF "$line" "$rc" || fail 'add the folder after yes'

# Each shell finds the program with what is written for it, whatever is in the name of the folder
export PUYVISOR_INSTALL_DIR="$work/it's \$HOME \"\`x\\y"
for shell in bash zsh fish dash; do
  command -v "$shell" > /dev/null || continue
  rm -rf "$HOME"
  mkdir "$HOME"
  SHELL="/bin/$shell" PUYVISOR_SILENT=1 install || fail "install for $shell"
  file=$(find "$HOME" -type f)
  # shellcheck disable=SC2016  # $1 is for the shell under test
  if [ "$shell" = fish ]; then
    found=$(fish --no-config -c 'source $argv[1]; puyvisor version' "$file")
  else
    found=$("$shell" -c '. "$1"; puyvisor version' "$shell" "$file")
  fi
  [ "$found" = 'puyvisor 2.0.0' ] || fail "$shell finds the program through $file"
done

echo 'install.sh: all passed'
