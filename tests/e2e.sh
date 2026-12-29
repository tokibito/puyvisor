#!/bin/bash
# Runs real VMs on KVM, or on $PUYVISOR_E2E_BACKEND, one for each image at the same time. Uses a
# new data directory, with only the downloaded images taken from $PUYVISOR_E2E_IMAGES if that is
# set, and deletes it.
# Usage: tests/e2e.sh [IMAGE...]
set -eu
cd "$(dirname "$0")/.."
mkdir -p dist
puy build puyvisor -o dist/puyvisor-e2e >/dev/null
P=$PWD/dist/puyvisor-e2e
export PUYVISOR_HOME
PUYVISOR_HOME=$(mktemp -d "$HOME/.puyvisor-e2e.XXXXXX")
cleanup() {
  [ -z "${proxy_pid:-}" ] || kill "$proxy_pid" 2>/dev/null || true
  left=
  for n in $("$P" list | tail -n +2 | cut -d" " -f1); do "$P" delete --force "$n" || left="$left $n"; done
  if [ -z "$left" ]; then rm -rf "$PUYVISOR_HOME"; else echo "could not delete$left in $PUYVISOR_HOME" >&2; fi
}
trap cleanup EXIT
[ -z "${PUYVISOR_E2E_BACKEND:-}" ] || "$P" backend "$PUYVISOR_E2E_BACKEND" >/dev/null
if [ -n "${PUYVISOR_E2E_IMAGES:-}" ]; then
  mkdir -m 700 "$PUYVISOR_HOME/images"
  cp "$PUYVISOR_E2E_IMAGES"/*.img "$PUYVISOR_E2E_IMAGES"/*.json "$PUYVISOR_HOME/images/"
fi

expect() { # DESCRIPTION EXPECTED ACTUAL
  if [ "$2" = "$3" ]; then echo "ok    $vm: $1"; else echo "FAIL  $vm: $1: expected '$2', got '$3'"; exit 1; fi
}
# The server may need a moment to start
fetch() { curl -s --noproxy '*' --retry 20 --retry-delay 1 --retry-all-errors --max-time 10 "http://${2:-127.0.0.1}:$1/"; }
state() { "$P" status "$vm" | sed -n 's/^state: *//p'; }

check() (
  set -eu
  vm=e2e-$(echo "$1" | tr -d .)
  port=$2
  "$P" create "$vm" --image "$1" --memory 1024 --disk 8 --publish "$port:8000" >/dev/null
  expect 'runs after create' running "$(state)"
  expect 'cloud-init is done' 'status: done' "$("$P" ssh "$vm" -- cloud-init status)"
  expect 'has its name' "$vm" "$("$P" ssh "$vm" -- hostname)"
  expect 'passes the exit code on' 7 "$("$P" ssh "$vm" -- exit 7 || echo $?)"
  expect 'passes the standard input on' given "$(echo 'echo given' | "$P" ssh "$vm" -- bash -s)"
  expect 'is reached with the configuration of ssh' "$vm" "$(ssh -F "$PUYVISOR_HOME/ssh_config" "puyvisor-$vm" hostname)"
  serve='mkdir -p www && echo served > www/index.html && sudo systemd-run -q python3 -m http.server -d ~/www 8000'
  "$P" ssh "$vm" -- "$serve"
  expect 'publishes a port' served "$(fetch "$port")"
  "$P" unpublish "$vm" "$port" >/dev/null 2>&1
  "$P" publish "$vm" "$((port + 1)):8000" >/dev/null 2>&1
  expect 'is reached by name' served "$(fetch "$proxy" "8000.$vm.localhost")"
  expect 'reports what listens' "http://8000.$vm.localhost:$proxy/" "$("$P" status "$vm" --json | sed -n 's/.*"url": "\(.*8000[.].*\)".*/\1/p')"
  expect 'changes ports only at the next start' served "$(fetch "$port")"
  "$P" ssh "$vm" -- 'echo kept > file; sync'
  expect 'is not deleted while it runs' refused "$("$P" delete "$vm" 2>/dev/null || echo refused)"
  "$P" stop "$vm" >/dev/null
  expect 'stops' stopped "$(state)"
  "$P" start "$vm" >/dev/null
  expect 'keeps its disk' kept "$("$P" ssh "$vm" -- cat file)"
  "$P" ssh "$vm" -- "$serve"
  expect 'publishes the new port' served "$(fetch "$((port + 1))")"
  expect 'publishes the old port no more' refused "$(curl -s --noproxy '*' "http://127.0.0.1:$port/" || echo refused)"
  holder=$("$P" status "$vm" | sed -n 's/^holder: *process //p')
  kill -9 "$holder"
  sleep 1
  expect 'ends with its holder' stopped "$(state)"
  expect 'leaves no QEMU' 0 "$(pgrep -fc "^qemu-system-x86_64 -name $vm " || true)"
  "$P" start --no-wait "$vm" >/dev/null
  "$P" kill "$vm" >/dev/null
  expect 'is killed' stopped "$(state)"
  "$P" delete "$vm" >/dev/null
  expect 'leaves the configuration of ssh' 0 "$(grep -c "^Host puyvisor-$vm\$" "$PUYVISOR_HOME/ssh_config" || true)"
  expect 'is deleted' gone "$("$P" status "$vm" 2>/dev/null || echo gone)"
)

[ $# -gt 0 ] || set -- debian-13 ubuntu-24.04
jobs=()
proxy=${PUYVISOR_E2E_PROXY_PORT:-18100}
"$P" proxy --port "$proxy" 2>/dev/null & proxy_pid=$!
port=${PUYVISOR_E2E_PORT:-18000}
for image in "$@"; do check "$image" "$port" & jobs+=($!); port=$((port + 2)); done
result=0
for job in "${jobs[@]}"; do wait "$job" || result=1; done
exit $result
