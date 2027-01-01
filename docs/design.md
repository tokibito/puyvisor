# puyvisor の設計

Debian と Ubuntu の VM を作り、ヘッドレスで常駐させる汎用の道具。ゲストの中で何を動かすかには関わらない。
Puy 0.4.0 の標準機能だけで書く。今あるのは Linux（x86_64）の QEMU 版、Windows の WSL2 版、両方で動く
VirtualBox 版、macOS の Virtualization.framework 版。

選んだ理由とほかの案は [DECISIONS.md](reports/DECISIONS.md) に書く。

## 前提（Linux）

- 読み書きできる `/dev/kvm`。TCG には切り替えず、使えなければエラーにする
- `qemu-system-x86_64`、`qemu-img`、OpenSSH の `ssh` と `ssh-keygen`
- root は要らない。ネットワークは QEMU の user モードを使い、ホストの設定を変えない

## コマンド

| コマンド | 働き |
| --- | --- |
| `puyvisor doctor` | 前提がそろっているか調べる |
| `puyvisor image list` | 使えるイメージと、取得済みかどうか |
| `puyvisor image pull ID` | 最新のイメージを取得して照合する |
| `puyvisor image remove ID` | 取得したイメージを消す |
| `puyvisor create NAME --image ID` | VM を作って起動し、初期設定が済むまで待つ |
| `puyvisor list` / `status NAME` | 一覧 / 1 つの状態 |
| `puyvisor status [NAME] --json` | プロキシ、VM、VM の中で待ち受けているポートと URL を、プログラム向けに出す |
| `puyvisor skill` | Claude Code 用の手順書を表示する。`--install` は `~/.claude/skills` に置く |
| `puyvisor start NAME` | 起動し、SSH でつながるまで待つ |
| `puyvisor up` | 今のフォルダの `puyvisor.toml` の VM を作り、起動し、初期設定する |
| `puyvisor provision [NAME]` | `copy` と `provision` をやり直す |
| `puyvisor down` / `destroy` | そのプロジェクトの VM を全部止める / 消す |
| `puyvisor stop NAME` | 電源ボタンを押し、ゲストが終わるのを待つ |
| `puyvisor kill NAME` | すぐに電源を切る |
| `puyvisor delete NAME` | VM とそのディスクを消す（動いていれば断る。`--force` は電源を切ってから消す） |
| `puyvisor ssh NAME [-- コマンド]` | ゲストに入る / ゲストでコマンドを動かす |
| `puyvisor publish NAME [アドレス:]ホスト:ゲスト...` | ゲストの TCP のポートをホストから使えるようにする（次の起動から） |
| `puyvisor unpublish NAME ホストのポート...` | それをやめる（次の起動から） |
| `puyvisor ssh-config` | VM につなぐ ssh の設定を表示する。`--install` は `~/.ssh/config` から読むようにする |
| `puyvisor proxy` | `http://[ポート.]NAME.localhost:8000/` をゲストの HTTP サーバーに振り分ける（終わらせるまで動く） |
| `puyvisor logs NAME` | ゲストのシリアルコンソールの記録 |
| `puyvisor run NAME` | VM を持つプロセスを前面で動かす（自動起動の設定から呼ぶ） |
| `puyvisor backend [NAME]` | VM を動かす仕組みを表示する / 選ぶ |
| `puyvisor autostart NAME` | systemd、launchd、タスク スケジューラの設定ファイルを出力する。登録はしない |

終了コードは、成功が 0、失敗が 1、使い方の誤りが 2。`ssh`、`up`、`provision` はゲストのコマンドの終了コードを返す。

## 常駐の作り: VM ごとに 1 つの保持プロセス

```
puyvisor start web ──起動──▶ puyvisor run web（保持プロセス）──子──▶ qemu-system-x86_64
puyvisor stop web ──control.sock──▶        │  └──qmp.sock──▶ QMP
systemd ─────────────同じ `run`─────────────┘
```

- 保持プロセスは VM を 1 つだけ持ち、VM が終わると自分も終わる。逆に保持プロセスが消えると VM も終わる。
  macOS では VM がプロセスと運命を共にするので、Linux でも QEMU を `KillOnParentExit` で起動してそろえる
- `start` は `run` を別のプロセスグループで起動する。標準入出力は `/dev/null` と `holder.log` につなぐ。
  端末を閉じたときの SIGHUP も無視する
- 同じ VM を二重に起動しないよう、`locks/vm-NAME.lock` を OS のファイルロックで持つ。
  プロセスが強制終了されても OS がロックを外すので、残骸の掃除は要らない
- CLI との会話は `control.sock`（UNIX ソケット、1 行 1 件の JSON）。`status`、`stop`、`kill` と、
  ゲストのポートへの転送を足す `forward`。
  古いソケットのファイルは、ロックを取った後に消してから待ち受ける
- `control.sock` は VM を起動する前に開く。起動中に受けた `stop` と `kill` は、起動した直後に行う
- 保持プロセスが答えなくなったら、`kill` は `holder.json` の番号と開始の印で本人を確かめて強制終了する。QEMU も一緒に終わる
- `vm.json` の書き換えは別の `locks/vm-NAME.config.lock` で守る。VM が動いている間も、公開するポートを変えられる
- 動いているかどうかはロックで決める。ロックが空いていれば停止中、ロックされていてソケットにつながらなければ
  「起動中か応答なし」。`delete` はロックを持ったまま消すので、使用中のディスクは消えない
- SIGTERM と SIGINT を受けたら、`stop` と同じ正常な停止を始め、90 秒で終わらなければ強制停止する
  （systemd の停止とホストのシャットダウンのため）。CLI の `stop` は待つのをやめるだけで、強制停止はしない

## 自動起動（systemd）

`autostart NAME` は、システムのユニット（`/etc/systemd/system/puyvisor-NAME.service`）を出力する。
登録に要る sudo のコマンドは標準エラーに出すだけで、実行しない。

- `User=` は今のユーザー。`SupplementaryGroups=kvm` も付ける（デスクトップでは、ログイン中だけ
  `/dev/kvm` を使えることがあるため）。`PUYVISOR_HOME` と実行ファイルは絶対パスで書く
- `KillMode=mixed`: 既定では SIGTERM が QEMU にも届き、ゲストの電源がいきなり切れる
- `TimeoutStopSec=120`: 保持プロセスの 90 秒より長くする
- `Type=notify`: VM が動き出してから起動済みになる。`Restart=on-failure`: 正常に止めたものは上げ直さない

## 自動起動（Windows）

`autostart NAME` は、タスク スケジューラの XML を出力する（`Puyvisor.Windows`）。サインインしたときに PowerShell の
`Start-Process` で保持プロセスを隠れたコンソールに起動し、タスクはすぐ終わる。`start` と同じ方法なので、保持プロセスはタスクの
外で動き続ける。

- ファイルは UTF-16 で書く。Windows が書き出す形で、`schtasks` が日本語のユーザー名を含むパスも読めるようにするため
- 既定ではバッテリーで動かず、電源を抜くと止められるので、どちらも切る

## 構成ファイル（`up`）

`Puyvisor.Project` が `puyvisor.toml` と `puyvisor.local.toml` を読み、`Puyvisor.Up` が VM を 1 台ずつ順に合わせる。

1. VM がなければ作る。あれば、同じプロジェクトのものか確かめ、CPU、メモリ、ポートを `vm.json` に書く
2. 止まっていれば起動し、使えるまで待つ
3. `provision` が済んでいなければ、`copy` のファイルを tar にして SSH で送り（`Puyvisor.Copies`）、`provision` を実行する。成功したら、
   ファイルの中身とコマンドのハッシュを `vm.json` に書く。済んでいてハッシュが違えば、知らせるだけにする
4. ゲストの起動の番号（`boot_id`）が、`run` が最後に成功したときと違えば、`run` を実行する

`down` と `destroy` は `puyvisor.toml` の中身を見ず、`vm.json` の `Project` がこのフォルダの VM を対象にする。ファイルから消した VM も
片付けられる。同じ VM への `up` と `provision` は、`locks/vm-NAME.up.lock` で 1 つずつにする。

## OS ごとの違い

`Puyvisor.Platform` の `IPlatform` に閉じ込める。

- `CheckHost`: 前提の確認
- `PrepareDisk`: コピーした配布イメージを、指定の大きさのディスクにする（macOS では raw に変える）
- `StartMachine`: VM を起動し、`IMachine` を返す
- `Forget`: VM のフォルダの外にあるもの（仮想化ソフトの登録、WSL の中のディスク）を片付ける。フォルダを消す前に呼ぶ
- `Autostart`: 自動起動の設定ファイル（systemd / launchd / タスク スケジューラ）の置き場所、中身、登録の手順

`IMachine` は `RequestStop`、`Kill`、`Exited`（終わりを待つ future）、`Forward`（ゲストのポートにホストから届く場所）、`SshEndpoint`（SSH の
ホストとポート）を持つ。macOS の拡張の
`TVzMachine` と同じ粒度にしてある。保持プロセス、イメージ、初期設定、CLI は OS を知らない。

どれを使うかは `Puyvisor.Host` が決める。既定は OS ごとに決まっていて、`puyvisor backend` で変えられる。選んだものは
`settings.json` に、VM ごとのものは `vm.json` に書く。

### VirtualBox

- `VBoxManage` で VM を登録し、`VBoxHeadless` を子プロセスで動かす。VM はそのプロセスの中で動くので、保持プロセスと
  一緒に終わる
- 起動のたびに登録し直す。設定の正は `vm.json` で、VirtualBox の側は写しにすぎない。相手は `virtualbox.id` の UUID で
  指定するので、同じ名前のほかの VM に触ることはない
- 前の `VBoxManage` のロックが少しの間残っていて、次の設定や起動が失敗することがある。そのエラーのときだけ、設定は
  10 秒、起動は 60 秒までやり直す
- ディスクは VDI、種の ISO は CD。どちらも SATA につなぐ。画面は誰も見ないが付ける
- 転送は NAT の `natpf1`。動いている VM にも足せる

### WSL2

```
puyvisor run web（Windows の保持プロセス）──子──▶ wsl.exe ──▶ run（シェルスクリプト）──子──▶ QEMU
        └──────────── wsl.exe の標準入出力が QMP、標準エラーがコンソール ────────────┘
```

- 専用のディストリビューション `puyvisor` を、ハッシュを固定した Alpine の最小イメージから作り、QEMU を `apk` で入れる。
  準備の中身を変えたら `SetupVersion` を上げる。済んだ版は、その中の `/etc/puyvisor` にある
- Windows のドライブと Windows のプログラムの実行は、ディストリビューションから使えないようにする。ファイルは `dd` の
  標準入力で渡す
- WSL は、使われていないディストリビューションを自動で終わらせる。`wsl.exe` が VM と同じだけ動くので、それは起きない
- 保持プロセスが消えると `wsl.exe` も消え、標準入力が閉じる。スクリプトはそれを見て QEMU に `quit` を送る。残ったものは
  次の起動の前に止める
- WSL のカーネルでは KVM がモジュールなので、使う前に `modprobe` する
- QEMU の転送は WSL の `127.0.0.1` で待ち受け、WSL がそれを Windows の `127.0.0.1` につなぐ。つながるまで 1 秒ほど
  かかるので、その場で足した転送は、つながるのを待ってから返す
- WSL が渡すのは `127.0.0.1` だけなので、ほかのアドレスに公開するポートは、保持プロセスが Windows の側で待ち受け、QEMU が
  転送する `127.0.0.1` の空いたポートに中継する（`Puyvisor.Relay`）
- ディスクは WSL の中の `/var/lib/puyvisor/ID/disk.img`。`ID` は `wsl.id` に書く

### macOS

- `puyvisor-vz`（`macos/vz/`、Objective-C）を子プロセスとして動かす。資格と署名が要るのはこれだけ。標準入力の `stop` と `kill` で
  操作し、標準入力が閉じると VM を止める。macOS の `KillOnParentExit` は強制終了に効かないので、これで補う
- ディスクは raw。穴のあるファイルなので、使った分しか場所を取らない。ホストのキャッシュを必ず使わせる。既定（自動）では、
  Linux のゲストが起動の途中で壊れることがあった
- ネットワークは NAT。ゲストの IP は、`/var/db/dhcpd_leases` か ARP の表を MAC アドレスで引いて知る。systemd の DHCP は
  既定では MAC アドレスを名乗らないので、cloud-init の `network-config` で名乗らせる。MAC アドレスは `vz.mac` に取っておく
- 保持プロセスが、SSH と公開するポートを `Puyvisor.Relay` で中継する。IP は接続のたびに調べるので、変わってもよい。
  ほかの仕組みと同じ `127.0.0.1` になり、`ssh_config` も変えずに済む。プロキシは IP に直接つなぐ
- 記録できるコンソールは virtio の `hvc0` だけで、配布イメージのカーネルはそこに書かない。cloud-init で GRUB の設定に
  `console=hvc0` を足すので、2 回目の起動からカーネルの記録が `logs` に出る（`hvc0` ができる前の、最初の部分は欠ける）
- macOS 15 以降は、許可のないプログラムが同じネットワークの機器につなぐのを「到達できない」として拒む。VM もその対象で、
  裏で動くプログラムでは許可を求める画面が出ないこともある。そのときは `/usr/bin/nc` を子プロセスにして通す

### Windows

- 権限のビットがないので、ユーザーのフォルダの権限に任せる
- 保持プロセスは PowerShell の `Start-Process` で隠れたコンソールに起動する。子として起動すると、端末のウィンドウを
  閉じたときに一緒に終わるため。標準エラーは誰も見ないので、`run --log` でファイルに書く
- `ssh` は `exec` できないので、子として動かして終了コードを返す

## 置き場所

`$PUYVISOR_HOME`、なければ `$XDG_DATA_HOME/puyvisor`、なければ `~/.local/share/puyvisor`
（Windows では `%LOCALAPPDATA%\puyvisor`）。権限は 0700。

```
images/ID.img, ID.json        照合済みのイメージと、そのハッシュ・取得元・日時
wsl/                          専用のディストリビューション（WSL2 のときだけ）
proxy.json, locks/proxy.lock  動いているプロキシのポート（ロックがかかっている間だけ有効）
settings.json                 選んだ仕組み（既定のままならない）
ssh_config                    全 VM への ssh の設定（VM の作成後の最初の起動、ポートの変更、削除で書き直す）
locks/                        ロック用の空ファイル（消さない）
vms/NAME/vm.json              CPU、メモリ、前回の SSH のポート、公開するポート、`up` のフォルダと済んだ `provision` など
vms/NAME/disk.img             ディスク（イメージとは独立。形式は OS ごとに決める）
vms/NAME/seed.iso             cloud-init の種
vms/NAME/id_ed25519, known_hosts   この VM 専用の SSH の鍵と、ゲストのホスト鍵
vms/NAME/console.log, holder.log, qemu.log   ゲストのコンソール、保持プロセス、QEMU の記録
vms/NAME/vz.mac, efi.vars, vz.log   MAC アドレス、EFI の変数、`puyvisor-vz` の記録（macOS のときだけ）
vms/NAME/wsl.id               WSL の中のディスクの番号（WSL2 のときだけ。`disk.img` はない）
vms/NAME/virtualbox.id, virtualbox.log, puyvisor-NAME/   VirtualBox での番号、記録、設定（VirtualBox のときだけ）
vms/NAME/control.sock, qmp.sock    動いている間だけあるソケット（パスは 107 バイトまでなので長さを確かめる）
```

## イメージの入手と検証

| ID | 取得元 | ハッシュ |
| --- | --- | --- |
| `debian-13`、`debian-12` | `cloud.debian.org` の `genericcloud` の `latest` | `SHA512SUMS`（SHA-512） |
| `ubuntu-26.04`、`ubuntu-24.04` | `cloud-images.ubuntu.com` の `release` | `SHA256SUMS`（SHA-256） |

1. HTTPS でハッシュの一覧を取り、目的のファイル名の行を探す。HTTP への転送には従わない
2. イメージを一時名に書きながらハッシュを計算する。一致したら改名し、違えば消してエラーにする
3. VM を作るときは、コピーしたディスクのハッシュを記録ともう一度比べる

信頼の根は配布元の HTTPS。一覧の GPG 署名は確かめない。

QEMU 以外で動かすときは、配布イメージ（qcow2）を `Puyvisor.Disk` で変換する。VirtualBox には VDI、
Virtualization.framework には raw を作る。外部のプログラムは使わず、広げる作業も一緒に済ませる。zlib 以外の圧縮、
暗号化、別のイメージに頼るものは断る。

## ゲストの初期設定

cloud-init の NoCloud。`user-data` と `meta-data` を入れた ISO 9660（ラベル `cidata`）を
Puy で書き、読み取り専用のディスクとしてつなぐ。

- ユーザー `puyvisor`（鍵だけでログイン、パスワードなしの sudo）、ホスト名、ディスクの拡張
- SSH のパスワード認証と root のログインは無効
- ゲストのホスト鍵はホスト側で作って渡す。初回から `StrictHostKeyChecking=yes` で相手を確かめられる
- 完了は SSH で `cloud-init status --wait` を実行して知る。0 は成功、2（軽い問題）は内容を示して成功、
  1 は失敗。ssh 自身の失敗（255）は、まだつながらないものとして期限まで繰り返す
- SSH は `127.0.0.1` のポートからゲストの 22 番へ転送する。外からは届かない。ポートは起動のたびに確かめ、
  前回のものがふさがっていれば別のものを選ぶ。相手はポートでなく `HostKeyAlias` で見分ける
- 公開するポートも同じく QEMU が転送する。SSH と違って別のポートには移れないので、ふさがっていれば起動をやめる
- QEMU の user モードでは、ゲストの `10.0.2.2` と、UDP の `255.255.255.255` がホストの `127.0.0.1` に届く。
  puyvisor はこれを断たない。IPv6 の同じ道は QEMU 側で無効にする
- ユーザーの `~/.ssh/config` と ssh-agent は使わない（`-F /dev/null`、`IdentitiesOnly=yes`）
- apt は dpkg のロックを 300 秒まで待つ（初回起動の自動更新とぶつかるため）

## リリース

`v*` のタグで `.github/workflows/release.yml` が動き、配布物を作って試し、GitHub のリリースとして公開する。

1. `puy.toml` の `version` と `AppVersion`（`src/Puyvisor.Common.pas`）を新しい版にして、main に入れる
2. Actions の `Release` を main で手動実行する。公開はせず、配布物を実行の結果に残す
3. `E2E with macOS` に、その実行の ID を `release_run` として渡し、macOS の配布物を実機で試す（arm64 だけ）
4. main に `v0.1.0` のようなタグを付けて push する。版とタグが違えば、何も作らずに止まる

| 配布物 | ビルドする場所 | 公開の前に自動で試すこと |
| --- | --- | --- |
| `puyvisor-linux-x64.tar.gz` | Linux | KVM で e2e |
| `puyvisor-windows-x64.zip` | Linux | WSL2 で e2e |
| `puyvisor-macos-arm64.tar.gz`、`puyvisor-macos-x64.tar.gz` | それぞれの CPU の macOS | 起動、`puyvisor-vz` の署名と資格 |

- どれも同じ名前のフォルダを 1 つ含み、実行ファイル、README、`LICENSES.txt`（`puy licenses` の出力）が入る。ほかに
  `SHA256SUMS` を並べる
- ファイル名に版を入れないので、`releases/latest/download/ファイル名` がいつも最新を指す
- `install.sh`（Linux と macOS）と `install.ps1`（Windows）は `releases/latest/download` から落とし、`SHA256SUMS` と比べてから
  `~/.local/bin`（Windows では `%USERPROFILE%\.local\bin`）に入れる。配布物の名前や中のフォルダを変えるときは、これらも直す。利用者は main のものを直接実行する（DECISIONS の 23、33）
- `v0.2.0-rc.1` のように `-` を含む版は、プレリリースになる
- Linux の arm64 版は作らない。Linux の仕組みが x86_64 の QEMU だけのため
- macOS は ad-hoc 署名、Windows は未署名で配る（DECISIONS の 21 と 22）
