# CLAUDE.md

puyvisor is a command that creates Debian and Ubuntu VMs and runs them without a screen, written in Object Pascal (Puy). The main
use in mind is to run [puybox](https://github.com/tokibito/puybox) containers in a VM, connect with VS Code, and view them in the
browser of the host. Still, a VM may be used for anything, so do not add features only for puybox.

## Commands

Puy is fixed at 0.4.0 in `puy.toml` (see the README for installing it).

```
puy fmt                                         # format; CI runs `puy fmt --check`
puy test                                        # unit tests
puy build puyvisor -o dist/puyvisor             # Linux; also --target windows-x64, macos-arm64 and others
tests/install.sh                                # install.sh, with a made-up release
powershell -File tests/install.ps1              # the same for install.ps1, on Windows
macos/build.sh                                  # only on a Mac
tests/e2e.sh                                    # real VMs; needs KVM and QEMU on Linux
PUYVISOR_E2E_BACKEND=virtualbox tests/e2e.sh    # with another backend
```

- **Run `puy build` as well before a push.** `puy test` does not compile units that no test uses.
- Do not say that code which runs VMs "works" because it compiles. Try it with a real VM first; most bugs so far showed up only
  there.

## Layout

- `src/Puyvisor.*.pas`: the code. `Cli` (commands) → `Vms` (folders and state of the VMs) → `Holder` (`puyvisor run`, the process
  that stays and holds one VM) → `IPlatform` / `IMachine`.
- `Linux` (QEMU), `Wsl`, `VirtualBox` and `Mac` implement the interfaces of `Platform`; `Host` chooses one. In each of them, one
  child process is one VM, and the VM ends when its holder is gone.
- Keep differences between systems inside these four units where possible. Elsewhere, use `OnWindows` and `OnMacOS` of `Common`.
- `macos/vz/`, `macos/build.sh`: the helper program for macOS and the build. Except for the `vz.entitlements` it is signed with,
  the rest of `macos/` is a record of early experiments and not used.
- `install.sh` (Linux and macOS), `install.ps1` (Windows): install the latest release. Users run them straight from `main`, so a
  merge publishes them at once.
- `docs/design.md`: how it is built now. `docs/todo/`: open tasks, one file each.
- `docs/reports/`: decisions, problems of Puy, and the assessment of Puy.

## CI

- Pull requests run the unit tests on Linux, Windows and macOS, and the e2e tests on Linux (KVM). They run no VMs on Windows and
  macOS, except when they change how a release is built: then `Release` also runs VMs with WSL2. After changing one of these,
  start its workflow by hand on the branch. A pull request that changes only `*.md` runs nothing, and a new push cancels the runs
  for the one before it:

  | Changed | Workflow |
  | --- | --- |
  | `Wsl` | `E2E with WSL2` |
  | `VirtualBox` | `E2E with VirtualBox` |
  | `Mac`, `macos/vz` | `E2E with macOS` |

- A tag `v*` starts `Release`, which publishes the archives at once. Push one only when the owner has asked for that release.
- `E2E with VirtualBox` runs on the owner's work PC and `E2E with macOS` on the owner's Mac, both self-hosted runners. **Never let
  `push` or `pull_request` start them.** Their logs are public, so print no user names or the like, and leave nothing behind after
  a job.
- That Mac also does other work (VMs of UTM, other CI) and has little memory to spare. Run one VM at a time, and stop nothing
  that is not yours.
- The repository is public, so the standard runners of GitHub are free. Those with `-large` in the name cost money.

## Notes on Puy

- Puy is not the same as Delphi or Free Pascal. Do not write APIs from memory; check with `puy doc <unit or name>`,
  `puy help diff <word>` and `puy explain <error code>`.
- There is no conditional compilation by system. Check `TOSVersion` at run time.
- Permission bits of files raise an exception on Windows. Create files with `CreatePrivateFile` and the like of `Common`.
- On macOS, `KillOnParentExit` does not work when the parent is killed by force.

## Rules

- Touch only VMs that puyvisor made. Name VirtualBox VMs by UUID, and use only the WSL distribution `puyvisor`.
- Listen on `127.0.0.1` by default. Open a port to the LAN only when the user has written an address.
- Change the user's settings (`~/.ssh/config`, systemd, launchd and so on) only when asked to; otherwise just print the steps.
- The owner's Windows PC uses Vagrant. Do not have WSL enabled there; use `puyvisor backend virtualbox`.
- Raise `EPuyvisor` for failures that the user sees, and say what to do next.
- Pass text from guests and other programs through `PlainText` before showing it.
- Comments give only reasons that the code does not show.

## Documents

- The README, this file, code comments, messages of the program and commit messages are in English. The documents in `docs/`,
  `macos/NOTES.md` and the descriptions of pull requests are in Japanese.
- Update the README when behavior changes. Write only what has been confirmed there, and mark the rest as 「未確認」 in the pull
  request.
- Read `docs/reports/DECISIONS.md` before changing how something works. Add new decisions at the end with the next number.
- Record problems of Puy in `docs/reports/FRICTION.md` (`F-nn`) with code to reproduce them.
- When a task in `docs/todo/` is done, delete its file, and its line in `docs/todo/README.md`, in the same pull request.
