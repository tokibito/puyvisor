# puyvisor

A command that creates Debian and Ubuntu VMs and keeps them running without a screen, written in Object Pascal with
[Puy](https://github.com/puy-lang/puy). Use the VMs as you would any Linux machine: for development and testing, for services
that run all the time, or as CI runners.

> [!NOTE]
> Linux (x86_64) is the main platform. Support for Windows (x64) and macOS (13 or later) is experimental.

## Features

- Creates a VM with one command: downloads the image, checks its hash, and waits until the first setup is done
- Keeps VMs running after you close the terminal, and can start them with the system (Linux and macOS)
- Connects with SSH using keys made for each VM, also from VS Code
- Opens web servers in a VM by name, such as `http://web.localhost:8000/`
- Needs neither root nor changes to the network of the host on Linux
- Reports its state as JSON, and comes with a skill for Claude Code

## How it works

Each VM has its own kernel and operating system; it is not a container. The virtualization itself is left to software that
exists for each system, called a backend here. puyvisor creates, starts, stops and connects to the VMs.

| Host | Default backend | Alternative |
| --- | --- | --- |
| Linux | `qemu` (QEMU with KVM) | `virtualbox` |
| Windows | `wsl2` (QEMU with KVM inside WSL2) | `virtualbox` |
| macOS | `vz` (Virtualization.framework) | none |

puyvisor never emulates a CPU in software. Without hardware virtualization it stops with an error, and a guest for another
kind of CPU, such as arm64 on x86_64, does not run.

## Requirements

**Linux**: read and write access to `/dev/kvm`, QEMU, and the OpenSSH client. On Debian and Ubuntu:

```
sudo apt install qemu-system-x86 qemu-utils openssh-client
sudo usermod -aG kvm "$USER"      # if you may not use /dev/kvm; then log in again
```

**Windows**: WSL2 on Windows 11, or VirtualBox 7 or later. See [Windows](#windows-experimental).

**macOS**: nothing else to run VMs. See [macOS](#macos-experimental).

## Installation

One line installs the latest [release](https://github.com/tokibito/puyvisor/releases). Run it again to update.

**Linux and macOS**:

```
curl -fsSL https://raw.githubusercontent.com/tokibito/puyvisor/main/install.sh | sh
```

**Windows**, in PowerShell:

```
irm https://raw.githubusercontent.com/tokibito/puyvisor/main/install.ps1 | iex
```

Then check whether this computer has what is needed:

```
puyvisor doctor
```

- The scripts ([install.sh](install.sh), [install.ps1](install.ps1)) check the hash of the download. They need neither root nor
  an administrator.
- The program goes to `~/.local/bin`, and on Windows to `%USERPROFILE%\.local\bin`. If that folder is not in `PATH`, the
  script asks whether to add it, on Linux and macOS in the profile of your shell, such as `~/.bashrc` or `~/.zshrc`. There, open
  a new terminal afterwards, or run the line it prints.
- The environment variables `PUYVISOR_VERSION` (such as `0.1.0`) and `PUYVISOR_INSTALL_DIR` choose another version or folder. On
  Linux and macOS, set them for `sh`: `curl ... | PUYVISOR_VERSION=0.1.0 sh`.
- For scripts and CI, set `PUYVISOR_SILENT` to `1` (`curl ... | PUYVISOR_SILENT=1 sh`, or `$env:PUYVISOR_SILENT = '1'` before the
  line for Windows). The script then asks nothing, prints only errors, and adds the folder to `PATH`, also for the next steps of
  GitHub Actions. With `PUYVISOR_ADD_TO_PATH` set to `0` it leaves `PATH` alone.
- Earlier versions of the script for Windows used `%LOCALAPPDATA%\Programs\puyvisor`. If you have that folder, delete
  it after the update, as the old program in it may run instead
  of the new one. Stop its VMs before, and register `autostart` again if you use it.

### Installing by hand

Download the archive for your computer and `SHA256SUMS` from the
[latest release](https://github.com/tokibito/puyvisor/releases/latest), compare the hash, and put the program in a folder in
`PATH`. For Linux:

```
curl -fLO https://github.com/tokibito/puyvisor/releases/latest/download/puyvisor-linux-x64.tar.gz
curl -fLO https://github.com/tokibito/puyvisor/releases/latest/download/SHA256SUMS
sha256sum -c --ignore-missing SHA256SUMS
tar xzf puyvisor-linux-x64.tar.gz
install -D puyvisor-linux-x64/puyvisor ~/.local/bin/puyvisor
```

On macOS, the archive has two programs, `puyvisor` and `puyvisor-vz`. Put both in the same folder.

### Building from source

Install Puy 0.4.0 and build. This is for Linux:

```
curl -fsSL https://github.com/puy-lang/puy/releases/download/v0.4.0/install.sh | PUY_VERSION=0.4.0 sh
export PATH="$HOME/.puy/bin:$PATH"
puy build puyvisor -o dist/puyvisor
install -D dist/puyvisor ~/.local/bin/puyvisor
```

For Windows, run `puy build puyvisor --target windows-x64`, which also works on Linux. For macOS, run `macos/build.sh` on a Mac
with Puy and the command line tools of Xcode; it writes both programs to `dist/macos`.

## Usage

```
puyvisor create web --image debian-13 --cpus 4 --memory 8192 --disk 40
puyvisor list
puyvisor ssh web
puyvisor ssh web -- 'uname -a; df -h /'
puyvisor ssh web -- sudo bash -s < setup.sh      # run a local script as root in the guest
puyvisor stop web
puyvisor start web
```

- `create` uses 2 CPUs, 2048 MiB of memory and a disk of 20 GiB unless you say otherwise.
- **A VM started with `create` or `start` loses its power abruptly when the host shuts down.** Run `stop` first, or use
  [autostart](#starting-with-the-system) on Linux, which stops the guest properly.
- `stop` presses the power button and waits for the guest to finish. If it does not, `kill` cuts the power.
- `delete` removes the VM with its disk. It refuses a running VM; `--force` cuts the power first.
- The user in the guest is `puyvisor`, who can use sudo without a password. To log in with a key of your own too, add
  `--ssh-key ~/.ssh/id_ed25519.pub` to `create`.
- SSH listens only on `127.0.0.1` of the host. `list` shows the port.
- If a VM does not start, look at `puyvisor logs web` (the console of the guest) and `puyvisor logs web --holder`.

### Images

```
puyvisor image list
puyvisor image pull debian-13        # get the latest one again
puyvisor image remove debian-13
```

The images are `debian-13`, `debian-12`, `ubuntu-26.04` and `ubuntu-24.04`. Each is compared with the list of hashes of its
distributor (SHA-512 for Debian, SHA-256 for Ubuntu), but the GPG signature of the list is not checked. Pulling an image
again does not change existing VMs.

### Publishing ports

A TCP port of the guest can be reached through a port of the host, written as `[ADDRESS:]HOST:GUEST`:

```
puyvisor create web --publish 8080:80 --publish 8443:443
puyvisor publish web 8000:8000       # add one later
puyvisor unpublish web 8443          # remove one by the port of the host
puyvisor status web                  # show the published ports
```

- `publish` and `unpublish` take effect the next time the VM starts. Run `stop` and then `start`; a reboot inside the guest
  is not enough.
- Without an address, the port listens on `127.0.0.1`, for this computer only. `0.0.0.0:8080:80` opens it to other devices on
  the LAN as well.
- The server in the guest must listen on `0.0.0.0` or similar, not only on the guest's `127.0.0.1`.
- The VM does not start if a port of the host is already in use. Ports below 1024 usually need root.

### Describing VMs in a file

Write the VMs of a project to `puyvisor.toml`, and `puyvisor up` in that folder makes them, starts them and sets them up. With the
file in the repository, `git clone` and `puyvisor up` are enough for everybody in a team.

```toml
[vms.web]
image = "ubuntu-24.04"
cpus = 2
memory = 2048                                  # MiB
disk = 20                                      # GiB
ports = ["5432:5432"]                          # as for `publish`; not needed for `puyvisor proxy`
copy = ["./provision:provision"]               # HOST:GUEST
provision = "cd provision && sudo ./setup.sh"  # once
run = "cd app && ./start.sh"                   # after each start of the guest; has to return
```

Everything but the line `[vms.NAME]` can be left out.

```
puyvisor up                          # make and start the VMs, and set them up; can be repeated
puyvisor provision [web]             # copy the files and run `provision` again
puyvisor down                        # stop the VMs
puyvisor destroy                     # delete the VMs with their disks; --force if they run
```

- `provision` and `run` go to the shell of the user `puyvisor` in its home directory; write `sudo` for root. Their output is
  shown, and when one fails, `up` ends with its exit code. The next `up` tries it again, so write them such that they can be
  repeated. In a text of several lines, start with `set -e` to stop at the first error.
- `copy` puts the contents of a folder into a folder of the guest, or one file at a path. Files that you have deleted since stay
  in the guest. Files that need root go to the home directory first; let `provision` install them.
- When `provision` or a copied file has changed since, `up` tells you, but does not run `provision` again by itself.
- `up` also takes over new values of `cpus`, `memory` and `ports`, for the next start of the VM. A new `image` or `disk` needs a new
  VM.
- What only you want different, such as less memory, goes to `puyvisor.local.toml` with the same layout. Its items take the place of
  those in `puyvisor.toml`, lists as a whole. Add it to `.gitignore`.
- The names are those of all VMs on the computer, so `up` refuses a name that a VM outside this folder has.

With [puybox](#running-containers-with-puybox), for example, copy its executable and the `compose.yaml`, and start the containers with
`run`:

```toml
[vms.box]
image = "ubuntu-24.04"
copy = ["./puybox:bin/puybox", "./compose.yaml:app/compose.yaml"]
provision = """
set -e
sudo apt-get update
sudo apt-get install -y iproute2 nftables
sudo install bin/puybox /usr/local/bin/puybox
"""
run = "cd app && sudo puybox up -d"
```

### Opening web servers by name

```
puyvisor proxy                       # runs until Ctrl+C; --port changes the port it listens on
```

While it runs, `http://web.localhost:8000/` opens the HTTP server on port 8080 of the VM `web`. For another port, put the
number in front, as in `http://3000.web.localhost:8000/`. `http://localhost:8000/` lists the VMs.

- There is no need to publish ports or restart the VM. A server can be opened as soon as it runs in the guest.
- Chrome, Edge and Firefox need no setup, since they treat names that end in `.localhost` as this computer.
- `--guest-port` changes the port used when the URL names none.
- WebSocket works. HTTPS and connections from other computers do not. Only one proxy can run at a time.
- The server must listen on `0.0.0.0` or similar. If it restricts host names, allow names like `web.localhost`.

### Using your SSH keys in a guest

```
puyvisor ssh -A web                  # or --forward-agent
```

With `-A`, `ssh` and `git` in the guest can use the keys in the SSH agent of the host, for example to reach another server. The
keys themselves are not copied. Start `ssh-agent` and add your key with `ssh-add` first, in the same terminal.

- While you are connected, root in the guest can use the keys as well. Use `-A` only with VMs you trust.
- On Windows, Git Bash and PowerShell use different agents. puyvisor uses the one that `ssh-add` uses in the same terminal.

### Connecting from VS Code

```
puyvisor ssh-config --install        # only once
```

With the Remote - SSH extension, choose "Connect to Host" and pick the VM, named like `puyvisor-web`. The same name works with
`ssh puyvisor-web` and `scp`.

- This adds one `Include` line at the top of `~/.ssh/config`. Remove the line to undo it. Without `--install`, the command only
  prints the settings.
- The settings follow when VMs are made or deleted, or when their SSH port changes. A VM that has never started is not
  listed.
- Start the VM with `puyvisor start` before you connect.

### Using it with Claude Code and other programs

```
puyvisor skill --install             # writes the skill to ~/.claude/skills/puyvisor
```

With this skill (written in Japanese), you can ask [Claude Code](https://claude.com/claude-code) on the same computer something
like "Where can I see the app?". It looks up the state of the VMs and answers with the URL or the next step. Run the command
again after updating puyvisor.

Other programs can read the same state from `puyvisor status --json`, including the ports in use inside the VMs and their URLs:

```json
{ "proxy": { "running": true, "port": 8000, "url": "http://localhost:8000/" },
  "vms": [ { "name": "web", "state": "running", "sshHost": "puyvisor-web",
             "listening": [ { "port": 8080, "program": "puybox", "reachable": true,
                              "url": "http://web.localhost:8000/" } ] } ] }
```

### Running containers with puybox

[puybox](https://github.com/tokibito/puybox) runs the containers of a `compose.yaml` without Docker. It runs as root and
recommends a disposable VM, which puyvisor can provide. This example reaches a container that has `ports: ["8080:80"]`; `puybox`
is its executable for Linux x64.

```
puyvisor create box --image ubuntu-24.04 --publish 8080:8080
puyvisor ssh box -- 'sudo apt-get update && sudo apt-get install -y iproute2 nftables'
puyvisor ssh box -- 'sudo install /dev/stdin /usr/local/bin/puybox' < puybox
tar c compose.yaml | puyvisor ssh box -- 'mkdir -p app && tar x -C app'
puyvisor ssh box -- 'cd app && sudo puybox up -d'
curl http://127.0.0.1:8080/
```

With `puyvisor proxy` you can leave out `--publish` and open `http://box.localhost:8000/`. Do not write an address in `ports`, as
in `127.0.0.1:8080:80`, or the container can be reached only from inside the guest.

## Security of the network

Guests reach the outside through NAT. From the outside, a guest can be reached only by SSH from the host, through published
ports, and through `puyvisor proxy`. On macOS, the host and the other VMs can also reach it directly by its IP address.

> [!WARNING]
> **A guest can reach the host and the LAN.** With QEMU on Linux, `10.0.2.2` in the guest leads even to services that listen
> only on `127.0.0.1` of the host. With the other backends those cannot be reached. Before you run code you do not trust, block
> this, for example with a firewall in the guest. Note that root in the guest can remove such a firewall.

## Backends

```
puyvisor backend                     # list the backends; `*` marks the current one
puyvisor backend virtualbox          # choose the one for new VMs
```

A VM keeps the backend it was made with, whatever you choose later.

### WSL2

- Needs Windows 11; Home works too. If WSL is missing, run `wsl --install --no-distribution` in PowerShell as administrator
  and restart Windows.
- puyvisor makes a WSL distribution of its own, named `puyvisor` (Alpine Linux), with the first VM. It does not use or change
  your other distributions.
- **Enabling WSL can make VirtualBox slower.** Choose `virtualbox` on a PC that uses Vagrant or similar.
- `wsl --shutdown` also cuts the power of running VMs.
- The VMs share the memory limit of WSL, which is half of the PC by default.
- To remove everything, delete all VMs and run `wsl --unregister puyvisor`.

### VirtualBox

- puyvisor touches only the VMs it made, never those of Vagrant or others.
- The VMs appear in the VirtualBox window with names like `puyvisor-web`. Do not change them there, since puyvisor sets them up
  again at each start.
- `autostart` works on Windows only, not yet with VirtualBox on Linux.

### Windows (experimental)

[Install it](#installation), and in a new terminal:

```
puyvisor backend virtualbox          # only to use VirtualBox instead of WSL2
puyvisor doctor
puyvisor create web --image ubuntu-24.04
puyvisor ssh web
```

- `puyvisor.exe` is not signed, so Windows may warn about an unknown publisher. If you got it from the releases here and its
  hash is right (`Get-FileHash puyvisor-windows-x64.zip`), choose "More info" and then "Run anyway".
- VMs keep running after you close the terminal. Run `puyvisor stop` before you sign out or shut down Windows.

### macOS (experimental)

[Install it](#installation), and then:

```
puyvisor doctor
puyvisor create web --image ubuntu-24.04
puyvisor ssh web
```

- Tried on Apple Silicon. The program for an Intel Mac has not been tried with a VM yet.
- There are two programs, `puyvisor` and `puyvisor-vz`. Always keep them in the same folder. `puyvisor-vz` runs the VMs and is
  signed with the entitlement for virtualization.
- The signature is ad hoc, without a Developer ID or notarization. The programs also run on another Mac, but macOS may block
  them there if they were downloaded with a browser, so use the script or `curl`. When you build, `SIGN_AS` sets another identity.
- On Apple Silicon, the VMs are arm64, and so are the containers in them. Container images need an arm64 version.
- A guest reaches services of the host through an address such as `192.168.64.1`, unless they listen only on `127.0.0.1`.
- macOS may ask for access to the local network. puyvisor also works without it, through the `nc` of macOS, but more slowly.
- At the first start of a VM, `logs` shows only the login screen. The messages of the kernel come from the second start on,
  without the very first ones, and not at all for VMs made with puyvisor 0.1.0.

## Starting with the system

`autostart` writes a service file, or a task for Windows, and prints the commands that register it. It does not register anything itself. The file
contains the paths of the executable and the data, so run it from where puyvisor is installed, such as `~/.local/bin`. Stop the
VM with `puyvisor stop web` before you register it.

**Linux** (systemd):

```
puyvisor autostart web -o puyvisor-web.service
```

- `list`, `stop`, `ssh` and the others work as before, but start the VM with `sudo systemctl start puyvisor-web`. A VM started
  with `puyvisor start` runs outside systemd.
- After `puyvisor kill`, systemd may take it for a crash and start the VM again. Then stop it with
  `sudo systemctl stop puyvisor-web`.

Remove the service when you no longer need it, and before you delete the VM:

```
sudo systemctl disable --now puyvisor-web
sudo rm /etc/systemd/system/puyvisor-web.service
sudo systemctl daemon-reload
```

**macOS** (launchd): the VM starts when you log in. To remove it, run `launchctl bootout gui/$(id -u)/puyvisor.web` and delete the
file in `~/Library/LaunchAgents`.

**Windows** (Task Scheduler): the VM starts when you sign in. In PowerShell:

```
puyvisor autostart web -o puyvisor-web.xml
```

- The task only starts the VM. `list`, `stop`, `start` and the others work as before.
- It does not stop the guest when you sign out or shut down Windows. Run `puyvisor stop` first.
- To remove it, run `schtasks /delete /tn puyvisor-web`.

## Files

Everything is in `~/.local/share/puyvisor` (or under `XDG_DATA_HOME`), and on Windows in `%LOCALAPPDATA%\puyvisor`. Set
`PUYVISOR_HOME` to use another place. It holds the private keys of the VMs, so on Linux and macOS only you can read it.

## Development

```
puy fmt --check
puy test                             # unit tests
puy build puyvisor -o dist/puyvisor
tests/install.sh                     # install.sh, with a made-up release
powershell -File tests/install.ps1   # install.ps1, on Windows
tests/e2e.sh                         # real VMs, in a new data folder that is deleted at the end
```

- The end-to-end tests also run on macOS, and in Git Bash on Windows with WSL2 or VirtualBox. On GitHub Actions, start "E2E with
  WSL2", "E2E with VirtualBox" or "E2E with macOS" by hand.
- A tag such as `v0.1.0`, equal to the version in `puy.toml` and `AppVersion`, builds the archives for Linux, Windows and macOS,
  tests those for Linux and Windows with real VMs, and publishes them as a release.
- `PUYVISOR_E2E_IMAGES=~/.local/share/puyvisor/images tests/e2e.sh` uses the images you already have.
- `dist/puyvisor` cannot be overwritten while it runs a VM. Build under another name and `mv` it.

The other documents are in Japanese:

| Document | Contents |
| --- | --- |
| [design.md](docs/design.md) | How puyvisor is built |
| [todo](docs/todo/README.md) | Open tasks |
| [DECISIONS.md](docs/reports/DECISIONS.md) | Decisions and their reasons |
| [FRICTION.md](docs/reports/FRICTION.md) | Bugs, gaps and rough edges of Puy, with code to reproduce them |
| [REPORT.md](docs/reports/REPORT.md) | An assessment of Puy, from when only Linux was supported |

## License

[MIT](LICENSE)
