#!/bin/bash
# Runs real VMs on KVM, or on $PUYVISOR_E2E_BACKEND, one for each image at the same time. Uses a
# new data directory, with only the downloaded images taken from $PUYVISOR_E2E_IMAGES if that is
# set, and deletes it. Also runs on macOS and in the Git Bash of Windows.
# With $PUYVISOR_E2E_ROOT, the data directories are made there, and those that runs which were cut
# short have left there are deleted first, with their VMs. `--clean` does only that.
# With $PUYVISOR_E2E_ONE_BY_ONE there is only one VM at a time, for a computer that is short of memory.
# $PUYVISOR_E2E_PROGRAM is a program to test instead of a new build, relative to the repository.
# With $PUYVISOR_E2E_AGENT_SERVICE, forwards the agent service of Windows, too, which has to run and gets
# a key for a moment.
# With $PUYVISOR_E2E_LAN, opens a port to the LAN for a while. With $PUYVISOR_E2E_AUTOSTART, registers a
# task of Windows for a while. Both only for computers that are thrown away.
# Usage: tests/e2e.sh [IMAGE... | --clean]
set -eu
cd "$(dirname "$0")/.."
mkdir -p dist
windows=
program=dist/puyvisor-e2e
default=qemu
case $(uname -s) in
  MINGW* | MSYS*)
    windows=1
    program=$program.exe
    default=wsl2
    # Commands for a guest are not paths to translate
    export MSYS_NO_PATHCONV=1 WSL_UTF8=1
    # The ssh of Windows, as outside of Git Bash
    PATH=$(cygpath -u "$SYSTEMROOT")/System32/OpenSSH:$PATH
    ;;
  Darwin)
    # Next to its helper. Not in dist/macos, from where VMs may be running
    program=dist/macos-e2e/puyvisor
    default=vz
    ;;
esac
if [ -n "${PUYVISOR_E2E_PROGRAM:-}" ]; then
  program=$PUYVISOR_E2E_PROGRAM
elif [ "$default" = vz ]; then
  macos/build.sh dist/macos-e2e
else
  puy build puyvisor -o "$program" >/dev/null
fi
P=$PWD/$program
export PUYVISOR_HOME
root=${PUYVISOR_E2E_ROOT:-}
[ -z "$windows" ] || [ -z "$root" ] || root=$(cygpath -m "$root")
show_logs() {
  find "$PUYVISOR_HOME/vms" -name '*.log' 2>/dev/null | while read -r log; do
    echo "--- $log"
    tail -n 40 "$log"
  done
}
delete_home() {
  left=
  for n in $("$P" list | tail -n +2 | cut -d" " -f1); do "$P" delete --force "$n" || left="$left $n"; done
  # Only a distribution that this run made has its disk here
  if [ -z "$left" ] && [ -d "$PUYVISOR_HOME/wsl/disk" ]; then wsl --unregister puyvisor >/dev/null || left=' the distribution'; fi
  if [ -z "$left" ]; then rm -rf "$PUYVISOR_HOME"; else echo "could not delete$left in $PUYVISOR_HOME" >&2; return 1; fi
}
cleanup() {
  [ $? = 0 ] || show_logs
  [ -z "${proxy_pid:-}" ] || kill "$proxy_pid" 2>/dev/null || true
  delete_home || true
}
if [ -n "$root" ]; then
  mkdir -p "$root"
  for PUYVISOR_HOME in "$root"/.puyvisor-e2e.*; do
    [ ! -d "$PUYVISOR_HOME" ] || { echo "deleting $PUYVISOR_HOME"; delete_home; }
  done
fi
[ "${1:-}" != --clean ] || exit 0
PUYVISOR_HOME=$(mktemp -d "${root:-$HOME}/.puyvisor-e2e.XXXXXX")
[ -z "$windows" ] || PUYVISOR_HOME=$(cygpath -m "$PUYVISOR_HOME")
trap cleanup EXIT
[ -z "${PUYVISOR_E2E_BACKEND:-}" ] || "$P" backend "$PUYVISOR_E2E_BACKEND" >/dev/null
backend=${PUYVISOR_E2E_BACKEND:-$default}
if [ -n "${PUYVISOR_E2E_IMAGES:-}" ]; then
  mkdir -m 700 "$PUYVISOR_HOME/images"
  cp "$PUYVISOR_E2E_IMAGES"/*.img "$PUYVISOR_E2E_IMAGES"/*.json "$PUYVISOR_HOME/images/"
fi

expect() { # DESCRIPTION EXPECTED ACTUAL
  if [ "$2" = "$3" ]; then echo "ok    $vm: $1"; else echo "FAIL  $vm: $1: expected '$2', got '$3'"; exit 1; fi
}
# The server may need a moment to start
fetch() { curl -s --noproxy '*' --retry 20 --retry-delay 1 --retry-all-errors --max-time 10 "http://${2:-127.0.0.1}:$1/"; }
state() { "$P" status "$vm" | tr -d '\r' | sed -n 's/^state: *//p'; }
# How many machines of the hypervisor run for the VM. Fails when it cannot tell
machines() {
  case $backend in
    virtualbox)
      manage=VBoxManage
      [ -z "$windows" ] || manage=$(cygpath -u "$PROGRAMFILES")/Oracle/VirtualBox/VBoxManage.exe
      found=$("$manage" list runningvms) || return
      echo "$found" | grep -c "^\"puyvisor-$vm\"" || true
      ;;
    wsl2)
      found=$(wsl -d puyvisor --cd / --exec ps -o args) || return
      echo "$found" | grep -c "^qemu-system-x86_64 -name $vm " || true
      ;;
    # The pgrep of macOS cannot count
    vz) pgrep -f "puyvisor-vz .*$PUYVISOR_HOME/vms/$vm/" | wc -l | tr -d ' ' ;;
    *) pgrep -fc "^qemu-system-x86_64 -name $vm " || true ;;
  esac
}
# Some need a moment to notice that the holder is gone
machines_left() {
  for _ in $(seq 15); do
    count=$(machines) || return
    [ "$count" != 0 ] || break
    sleep 1
  done
  echo "$count"
}
kill_holder() {
  holder=$("$P" status "$vm" | tr -d '\r' | sed -n 's/^holder: *process //p')
  if [ -n "$windows" ]; then taskkill /F /PID "$holder" >/dev/null; else kill -9 "$holder"; fi
}

# Whether the guest sees the key in an agent: `forwarded git -A`, where `git` is any agent started
# with `ssh-agent`, and `service` the one of Windows
forwarded() (
  set -eu
  agent=$1; shift
  folder=$(mktemp -d)
  key=$folder/key
  if [ "$agent" = service ]; then
    key=$(cygpath -m "$key")
    trap 'ssh-add -q -d "$key" 2>/dev/null; rm -rf "$folder"' EXIT
  else
    # Only the ssh of Git Bash can reach the agent of Git Bash
    [ -z "$windows" ] || PATH=/usr/bin:$PATH
    eval "$(ssh-agent)" >/dev/null
    trap 'ssh-agent -k >/dev/null; rm -rf "$folder"' EXIT
  fi
  ssh-keygen -q -t ed25519 -N '' -C "agent-$vm" -f "$key"
  ssh-add -q "$key"
  seen=$("$P" ssh "$@" "$vm" -- 'ssh-add -L 2>&1 || true')
  case $seen in *"agent-$vm"*) echo yes ;; *) echo no ;; esac
)

lan_address() {
  powershell -NoProfile -Command '(Get-NetIPConfiguration | Where-Object IPv4DefaultGateway)[0].IPv4Address[0].IPAddress' | tr -d '\r'
}

# The task of Windows starts the stopped VM, which outlives it. Stops the VM again
check_task() {
  "$P" autostart "$vm" -o "$PUYVISOR_HOME/$vm.xml" 2>/dev/null
  schtasks /create /tn "puyvisor-$vm" /xml "$PUYVISOR_HOME/$vm.xml" >/dev/null
  schtasks /run /tn "puyvisor-$vm" >/dev/null
  for _ in $(seq 60); do
    [ "$(state)" != running ] || break
    sleep 1
  done
  sleep 5
  schtasks /query /tn "puyvisor-$vm" /v /fo list | grep -i 'result\|^status' || true
  schtasks /delete /tn "puyvisor-$vm" /f >/dev/null
  expect 'is started by a task' running "$(state)"
  "$P" stop "$vm" >/dev/null
}

# The VM of a puyvisor.toml
check_project() (
  set -eu
  vm=e2e-project
  mkdir -p "$PUYVISOR_HOME/project/setup"
  cd "$PUYVISOR_HOME/project"
  cat > puyvisor.toml <<END
[vms.$vm]
image = "$1"
memory = 4096
disk = 8
copy = ["./setup:setup", "one.txt:in/two.txt"]
provision = "cd setup && ./setup.sh"
run = "echo run >> ~/log"
END
  printf '[vms.%s]\nmemory = 1024\n' "$vm" > puyvisor.local.toml
  echo copied > one.txt
  printf '#!/bin/sh\necho setup >> ~/log\nexit 3\n' > setup/setup.sh
  chmod +x setup/setup.sh
  expect 'passes the exit code of provision on' 3 "$("$P" up >/dev/null 2>&1 || echo $?)"
  expect 'does not run after that' setup "$("$P" ssh "$vm" -- cat log)"
  printf '#!/bin/sh\necho setup >> ~/log\n' > setup/setup.sh
  "$P" up >/dev/null
  "$P" up >/dev/null
  expect 'provisions again, and then no more' 'setup setup run' "$("$P" ssh "$vm" -- 'echo $(cat log)')"
  expect 'copies a file' copied "$("$P" ssh "$vm" -- cat in/two.txt)"
  expect 'uses the local file' 1024 "$("$P" status "$vm" | tr -d '\r' | sed -n 's/.* \([0-9]*\) MiB memory.*/\1/p')"
  "$P" down >/dev/null
  expect 'goes down' stopped "$(state)"
  echo '# changed' >> setup/setup.sh
  expect 'tells of a change' 1 "$("$P" up 2>&1 >/dev/null | grep -c 'has changed since')"
  expect 'runs at each start' 'setup setup run run' "$("$P" ssh "$vm" -- 'echo $(cat log)')"
  "$P" provision "$vm" >/dev/null
  expect 'provisions when asked to' 'setup setup run run setup' "$("$P" ssh "$vm" -- 'echo $(cat log)')"
  expect 'is not destroyed while it runs' refused "$("$P" destroy 2>/dev/null || echo refused)"
  "$P" destroy --force >/dev/null
  expect 'is destroyed' gone "$("$P" status "$vm" 2>/dev/null || echo gone)"
)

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
  expect 'forwards the agent when asked to' yes "$(forwarded git -A)"
  expect 'forwards no agent otherwise' no "$(forwarded git)"
  if [ -n "${PUYVISOR_E2E_AGENT_SERVICE:-}" ]; then
    expect 'forwards the agent of Windows' yes "$(forwarded service -A)"
  fi
  serve='mkdir -p www && echo served > www/index.html && sudo systemd-run -q python3 -m http.server -d ~/www 8000'
  "$P" ssh "$vm" -- "$serve"
  expect 'publishes a port' served "$(fetch "$port")"
  "$P" unpublish "$vm" "$port" >/dev/null 2>&1
  "$P" publish "$vm" "${PUYVISOR_E2E_LAN:+0.0.0.0:}$((port + 1)):8000" >/dev/null 2>&1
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
  [ -z "${PUYVISOR_E2E_LAN:-}" ] || expect 'publishes to the LAN' served "$(fetch "$((port + 1))" "$(lan_address)")"
  expect 'shows the messages of the kernel' yes "$("$P" logs "$vm" | grep -q 'Linux version' && echo yes || echo no)"
  expect 'publishes the old port no more' refused "$(curl -s --noproxy '*' "http://127.0.0.1:$port/" || echo refused)"
  expect 'is one machine' 1 "$(machines)"
  kill_holder
  sleep 1
  expect 'ends with its holder' stopped "$(state)"
  expect 'leaves no machine' 0 "$(machines_left)"
  [ -z "${PUYVISOR_E2E_AUTOSTART:-}" ] || check_task
  "$P" start --no-wait "$vm" >/dev/null
  "$P" kill "$vm" >/dev/null
  expect 'is killed' stopped "$(state)"
  "$P" delete "$vm" >/dev/null
  expect 'leaves the configuration of ssh' 0 "$(grep -c "^Host puyvisor-$vm\$" "$PUYVISOR_HOME/ssh_config" || true)"
  expect 'is deleted' gone "$("$P" status "$vm" 2>/dev/null || echo gone)"
)

[ $# -gt 0 ] || set -- debian-13 ubuntu-24.04
jobs=()
result=0
proxy=${PUYVISOR_E2E_PROXY_PORT:-18100}
"$P" proxy --port "$proxy" 2>/dev/null & proxy_pid=$!
port=${PUYVISOR_E2E_PORT:-18000}
for image in "$@"; do
  check "$image" "$port" & job=$!
  if [ -n "${PUYVISOR_E2E_ONE_BY_ONE:-}" ]; then wait "$job" || result=1; else jobs+=("$job"); fi
  port=$((port + 2))
done
if [ -n "${PUYVISOR_E2E_ONE_BY_ONE:-}" ]; then
  check_project "$1" || result=1
else
  check_project "$1" & jobs+=("$!")
fi
# bash 3 of macOS takes an empty array for an unset one
for job in ${jobs[@]+"${jobs[@]}"}; do wait "$job" || result=1; done
exit $result
