# puyvisor の設計

Debian と Ubuntu の VM をヘッドレスで常駐させ、その中で GitHub Actions の runner を動かす。
Puy 0.4.0 の標準機能だけで書く。今あるのは Linux（x86_64）版で、Windows（Hyper-V）と
macOS（Virtualization.framework）は、同じインターフェースの裏に後から足す。

選んだ理由とほかの案は [decisions.md](decisions.md) に書く。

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
| `puyvisor start NAME` | 起動し、SSH でつながるまで待つ |
| `puyvisor stop NAME` | 電源ボタンを押し、ゲストが終わるのを待つ |
| `puyvisor kill NAME` | すぐに電源を切る |
| `puyvisor delete NAME` | VM とそのディスクを消す（動いていれば断る。`--force` は電源を切ってから消す） |
| `puyvisor ssh NAME [-- コマンド]` | ゲストに入る / ゲストでコマンドを動かす |
| `puyvisor logs NAME` | ゲストのシリアルコンソールの記録 |
| `puyvisor run NAME` | VM を持つプロセスを前面で動かす（自動起動の設定から呼ぶ） |
| `puyvisor autostart NAME` | systemd の設定ファイルを出力する。登録はしない |
| `puyvisor runner install NAME` | ゲストに runner を入れる |
| `puyvisor runner register NAME --url URL` | 標準入力の登録トークンで登録し、サービスとして動かす |

終了コードは、成功が 0、失敗が 1、使い方の誤りが 2。`ssh` はゲストのコマンドの終了コードを返す。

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
- CLI との会話は `control.sock`（UNIX ソケット、1 行 1 件の JSON）。`status`、`stop`、`kill` の 3 つ。
  古いソケットのファイルは、ロックを取った後に消してから待ち受ける
- `control.sock` は VM を起動する前に開く。起動中に受けた `stop` と `kill` は、起動した直後に行う
- 保持プロセスが答えなくなったら、`kill` は `holder.json` の番号と開始の印で本人を確かめて強制終了する。QEMU も一緒に終わる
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

## OS ごとの違い

`Puyvisor.Platform` の `IPlatform` に閉じ込める。

- `CheckHost`: 前提の確認
- `PrepareDisk`: コピーした配布イメージを、指定の大きさのディスクにする（macOS では raw に変える）
- `StartMachine`: VM を起動し、`IMachine` を返す
- `Autostart`: 自動起動の設定ファイル（systemd / launchd / タスク スケジューラ）の置き場所、中身、登録の手順

`IMachine` は `RequestStop`、`Kill`、`Exited`（終わりを待つ future）、`SshEndpoint`（SSH の
ホストとポート）を持つ。macOS の拡張の
`TVzMachine` と同じ粒度にしてある。保持プロセス、イメージ、初期設定、runner、CLI は OS を知らない。

## 置き場所

`$PUYVISOR_HOME`、なければ `$XDG_DATA_HOME/puyvisor`、なければ `~/.local/share/puyvisor`。権限は 0700。

```
images/ID.img, ID.json        照合済みのイメージと、そのハッシュ・取得元・日時
runner/                       照合済みの runner のアーカイブ
locks/                        ロック用の空ファイル（消さない）
vms/NAME/vm.json              CPU、メモリ、前回の SSH のポートなど
vms/NAME/disk.img             ディスク（イメージとは独立。形式は OS ごとに決める）
vms/NAME/seed.iso             cloud-init の種
vms/NAME/id_ed25519, known_hosts   この VM 専用の SSH の鍵と、ゲストのホスト鍵
vms/NAME/console.log, holder.log, qemu.log   ゲストのコンソール、保持プロセス、QEMU の記録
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
- ユーザーの `~/.ssh/config` と ssh-agent は使わない（`-F /dev/null`、`IdentitiesOnly=yes`）
- apt は dpkg のロックを 300 秒まで待つ（初回起動の自動更新とぶつかるため）

## runner

`install` と `register` に分ける。`install` の後は、登録トークンを渡せば動く。

`install`: GitHub の API から最新版（または `--runner-version`）のファイル名と SHA-256 を得て、ホストで取得と照合をし、
SSH でゲストの root だけが書ける場所へ送り、`/opt/actions-runner` に展開する。専用ユーザー `runner` を作り、依存パッケージを入れる。
`runner` に sudo は与えない（要るなら `--sudo`）。
QEMU の user モードではゲストの `10.0.2.2` と、UDP の `255.255.255.255` がホストの `127.0.0.1` に届くので、
`runner` からの通信を nftables で断つ。systemd のユニットはここで有効にし、`.runner`（登録済みの印）があるときだけ動く。

`register`: 登録トークンの通り道は次のとおり。

1. 標準入力から 1 行読む。端末なら画面に出さない。コマンドラインの引数と環境変数では受け取らない
2. SSH の標準入力でゲストのスクリプトに渡す。引数、ファイル、記録には書かない
3. スクリプトは `runner` に切り替わった後で標準入力から読み、環境変数 `ACTIONS_RUNNER_INPUT_TOKEN` で
   `config.sh` に渡す。`ps` や sudo の記録には出ず、読めるのは `runner` と root だけ
4. 登録と同じ 1 回の SSH で、`install` で置いた systemd のユニットを動かす。付属の `svc.sh` は使わない

puyvisor はトークンを作らず、GitHub の認証情報も受け取らない。
