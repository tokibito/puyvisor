#!/bin/sh
# Installs puyvisor from the releases on GitHub, on Linux (x86_64) and macOS:
#
#     curl -fsSL https://raw.githubusercontent.com/tokibito/puyvisor/main/install.sh | sh
#
# Environment variables:
#   PUYVISOR_VERSION       the version to install, such as `0.1.0`; the latest by default
#   PUYVISOR_INSTALL_DIR   where to put the programs; `~/.local/bin` by default
#   PUYVISOR_ADD_TO_PATH   `1` adds that folder to PATH in the profile of your shell, `0` does not;
#                          asks by default
#   PUYVISOR_SILENT        `1` asks nothing, shows only errors, and adds the folder to PATH unless
#                          PUYVISOR_ADD_TO_PATH is `0`
#   PUYVISOR_RELEASES_URL  where to download from instead of GitHub, for tests
#
# Run it again to update. It needs no root. Where it cannot ask, as in CI, it leaves the profile
# alone unless one of these variables says otherwise.

set -eu

say() {
    [ "${PUYVISOR_SILENT:-}" = 1 ] || printf 'puyvisor-install: %s\n' "$1"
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

# The file that the user's shell reads in each new terminal
profile() {
    case "${SHELL:-}" in
        */zsh) echo "${ZDOTDIR:-$HOME}/.zshrc" ;;
        */fish) echo "${XDG_CONFIG_HOME:-$HOME/.config}/fish/conf.d/puyvisor.fish" ;;
        */bash)
            if [ "$(uname -s)" != Darwin ]; then
                echo "$HOME/.bashrc"
                return
            fi
            # Terminals on macOS start login shells, which read only the first of these that exists
            for file in .bash_profile .bash_login .profile; do
                if [ -f "$HOME/$file" ]; then
                    echo "$HOME/$file"
                    return
                fi
            done
            echo "$HOME/.bash_profile"
            ;;
        *) echo "$HOME/.profile" ;;
    esac
}

# Asks on the terminal, as the standard input may be this script. Fails for no, or if nobody can answer
ask() {
    [ -z "${CI:-}" ] || return 1
    (: < /dev/tty) 2>/dev/null || return 1
    printf 'puyvisor-install: %s [Y/n] ' "$1" > /dev/tty
    read -r answer < /dev/tty || return 1
    case $answer in
        '' | [Yy] | [Yy][Ee][Ss]) ;;
        *) return 1 ;;
    esac
}

# offer_path <folder>: adds it to PATH if the user agrees
offer_path() {
    file=$(profile)
    # shellcheck disable=SC2016  # $PATH is for the shell that reads the profile
    case $file in
        *.fish) line="set -gx PATH '$(printf '%s' "$1" | sed "s/[\\\\']/\\\\&/g")' \$PATH" ;;
        *) line="export PATH=\"$(printf '%s' "$1" | sed 's/[\\"$`]/\\&/g'):\$PATH\"" ;;
    esac
    if grep -qxF "$line" "$file" 2>/dev/null; then
        say "$1 is in PATH in new terminals, from $file. For this one, run:"
        show "$line"
        return
    fi

    add=${PUYVISOR_ADD_TO_PATH:-}
    if [ -z "$add" ]; then
        if [ "${PUYVISOR_SILENT:-}" = 1 ] || ask "add $1 to your PATH in $file?"; then add=1; fi
    fi
    if [ "$add" != 1 ]; then
        say "$1 is not in PATH; add this line to the profile of your shell, such as $file:"
        show "$line"
        return
    fi
    mkdir -p "$(dirname "$file")" || fail "installed puyvisor, but cannot write to $file"
    printf '\n# Added by the installer of puyvisor\n%s\n' "$line" >> "$file" ||
        fail "installed puyvisor, but cannot write to $file"
    # GitHub Actions starts each step with its own PATH, and takes additions from this file
    if [ -n "${GITHUB_PATH:-}" ]; then printf '%s\n' "$1" >> "$GITHUB_PATH"; fi
    # A script cannot change the PATH of the shell that started it
    say "added $1 to PATH in $file, for new terminals. For this one, run:"
    show "$line"
}

show() {
    [ "${PUYVISOR_SILENT:-}" = 1 ] || printf '\n    %s\n\n' "$1"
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
        *) offer_path "$bin" ;;
    esac
    say "next, check what this computer needs to run VMs: puyvisor doctor"
}

main
