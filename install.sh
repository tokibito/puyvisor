#!/bin/sh
# Installs puyvisor from the releases on GitHub, on Linux (x86_64) and macOS:
#
#     curl -fsSL https://raw.githubusercontent.com/tokibito/puyvisor/main/install.sh | sh
#
# Environment variables:
#   PUYVISOR_VERSION       the version to install, such as `0.1.0`; the latest by default
#   PUYVISOR_INSTALL_DIR   where to put the programs; `~/.local/bin` by default
#   PUYVISOR_RELEASES_URL  where to download from instead of GitHub, for tests
#
# Run it again to update. It needs no root, and changes nothing outside that folder.

set -eu

say() {
    printf 'puyvisor-install: %s\n' "$1"
}

fail() {
    printf 'puyvisor-install: error: %s\n' "$1" >&2
    exit 1
}

detect_target() {
    os=$(uname -s)
    arch=$(uname -m)
    # A shell under Rosetta reports x86_64 on Apple Silicon
    if [ "$os" = Darwin ] && [ "$(sysctl -n hw.optional.arm64 2>/dev/null || true)" = 1 ]; then
        arch=arm64
    fi
    case "$os/$arch" in
        Linux/x86_64) echo linux-x64 ;;
        Darwin/arm64) echo macos-arm64 ;;
        Darwin/x86_64) echo macos-x64 ;;
        MINGW* | MSYS* | CYGWIN*)
            fail "this script does not support Windows; see https://github.com/tokibito/puyvisor#windows-experimental" ;;
        *) fail "there is no release for $os on $arch" ;;
    esac
}

fetch() {
    curl -fsSL --retry 3 -o "$2" "$1" || fail "cannot download $1"
}

sha256() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1"
    else
        shasum -a 256 "$1"
    fi | cut -d ' ' -f 1
}

# In a function, so that a download of this script that is cut off runs nothing
main() {
    target=$(detect_target)
    command -v curl >/dev/null 2>&1 || fail "curl is needed; install it and try again"
    url=${PUYVISOR_RELEASES_URL:-https://github.com/tokibito/puyvisor/releases}
    if [ -n "${PUYVISOR_VERSION:-}" ]; then
        url=$url/download/v${PUYVISOR_VERSION#v}
    else
        url=$url/latest/download
    fi
    bin=${PUYVISOR_INSTALL_DIR:-$HOME/.local/bin}
    name=puyvisor-$target
    archive=$name.tar.gz

    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    trap 'exit 1' INT TERM

    say "downloading $url/$archive"
    fetch "$url/SHA256SUMS" "$tmp/SHA256SUMS"
    fetch "$url/$archive" "$tmp/$archive"
    want=$(awk -v name="$archive" '$2 == name { print $1 }' "$tmp/SHA256SUMS")
    [ -n "$want" ] || fail "SHA256SUMS of the release does not list $archive"
    got=$(sha256 "$tmp/$archive")
    [ "$got" = "$want" ] || fail "the SHA-256 of $archive is '$got' instead of '$want'; nothing was installed, try again"
    tar -xzf "$tmp/$archive" -C "$tmp" || fail "cannot unpack $archive"

    case $target in
        # puyvisor looks for puyvisor-vz in its own folder
        macos-*) programs='puyvisor-vz puyvisor' ;;
        *) programs=puyvisor ;;
    esac
    mkdir -p "$bin" || fail "cannot create $bin"
    bin=$(cd "$bin" && pwd)
    for program in $programs; do
        # A program that runs a VM cannot be overwritten, but it can be replaced
        cp "$tmp/$name/$program" "$bin/.$program.new" || fail "cannot write to $bin"
        chmod 755 "$bin/.$program.new"
        mv -f "$bin/.$program.new" "$bin/$program" || fail "cannot write to $bin"
    done
    version=$("$bin/puyvisor" version) || fail "installed $bin/puyvisor, but it does not run on this computer"
    say "installed $version in $bin"

    case ":$PATH:" in
        *":$bin:"*) ;;
        *)
            say "$bin is not in PATH; add this line to the profile of your shell, such as ~/.profile or ~/.zprofile:"
            # shellcheck disable=SC2016  # $PATH is for the shell that reads the profile
            printf '\n    export PATH="%s:$PATH"\n\n' "$bin"
            ;;
    esac
    say "next, check what this computer needs to run VMs: puyvisor doctor"
}

main
