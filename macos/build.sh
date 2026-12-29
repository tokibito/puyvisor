#!/bin/sh
# Builds puyvisor for this Mac, with the program next to it that runs the VMs, into dist/macos.
# Needs puy and the command line tools of Xcode
set -eu
cd "$(dirname "$0")/.."
mkdir -p dist/macos
"${PUY:-puy}" build puyvisor -o dist/macos/puyvisor
clang -O2 -Wall -Wextra -Wno-unused-parameter -fobjc-arc -mmacosx-version-min=13.0 \
  macos/vz/puyvisor-vz.m -framework Foundation -framework Virtualization -o dist/macos/puyvisor-vz
# Without the entitlement macOS refuses every VM. `-` is a signature for this Mac alone
codesign --force --sign "${SIGN_AS:--}" --entitlements macos/vz.entitlements dist/macos/puyvisor-vz
dist/macos/puyvisor-vz --check
