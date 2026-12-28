#!/bin/sh
# Builds ext/vz.puyext with the system's C compiler alone. The puy to use: $PUY, or that of PATH
set -eu
cd "$(dirname "$0")"
PUY=${PUY:-puy}
# The runtime compares the declarations with this hash (64-bit FNV-1a)
python3 - <<'P'
h = 0xcbf29ce484222325
for b in open('units/Puyvisor.Vz.pas', 'rb').read():
    h = ((h ^ b) * 0x100000001b3) & 0xffffffffffffffff
open('fingerprint.h', 'w').write('#define UNIT_FINGERPRINT UINT64_C(0x%016x)\n' % h)
P
case "$(uname)" in
Darwin)
  F="-O2 -Wall -mmacosx-version-min=13.0 -Iinclude"
  clang $F -c glue.c -o glue.o
  clang $F -fobjc-arc -fblocks -c vz.m -o vz.o
  clang -dynamiclib -mmacosx-version-min=13.0 glue.o vz.o -framework Foundation \
    -framework Virtualization -o libvz.dylib
  L=libvz.dylib ;;
*) cc -O2 -Wall -fPIC -shared -Iinclude glue.c fake.c -lpthread -o libvz.so; L=libvz.so ;;
esac
"$PUY" extensions pack $L --name vz --version 0.1.0 --units units -o vz.puyext
# puy.lock has the SHA-256 of the last build
rm -f ../puy.lock
