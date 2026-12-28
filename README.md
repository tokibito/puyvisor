# puyvisor

Debian と Ubuntu の VM をヘッドレスで動かし続け、その中で GitHub Actions の runner を動かすためのコマンドです。
[Puy](https://github.com/puy-lang/puy)（Object Pascal の処理系）の標準機能だけで書いています。

今動くのは Linux（x86_64）だけです。Windows（Hyper-V）と macOS（Virtualization.framework）は予定で、
`macos/` はその下調べです。

## 要るもの

- `/dev/kvm` を読み書きできる Linux（KVM なしでは動きません）
- QEMU と OpenSSH のクライアント

```console
$ sudo apt install qemu-system-x86 qemu-utils openssh-client   # Debian、Ubuntu の場合
$ sudo usermod -aG kvm "$USER"                                 # /dev/kvm を使えないとき。ログインし直す
```

## 入れ方

Puy 0.4.0 で実行ファイルを作ります。

```console
$ curl -fsSL https://github.com/puy-lang/puy/releases/latest/download/install.sh | PUY_VERSION=0.4.0 sh
$ puy build puyvisor -o dist/puyvisor
$ install -D dist/puyvisor ~/.local/bin/puyvisor
$ puyvisor doctor
```

## VM を使う

```console
$ puyvisor create ci --image debian-13 --cpus 4 --memory 8192 --disk 40
$ puyvisor list
$ puyvisor ssh ci
$ puyvisor ssh ci -- 'uname -a; df -h /'
$ puyvisor stop ci
$ puyvisor start ci
```

- `create` は、イメージの取得と照合、VM の作成、起動、cloud-init の完了までを行います。
  既定は 2 CPU、メモリ 2048 MiB、ディスク 20 GiB です
- VM は端末を閉じても動き続けます。ただし `start` や `create` で起動した VM は、ホストを停止するとゲストの電源が
  いきなり切れます。先に `stop` で止めるか、下の「自動起動」を使ってください（自動起動の VM は正常に止まります）
- `stop` は電源ボタンを押し、ゲストが終わるのを待ちます。終わらないときは `kill` で電源を切ります
- `delete` は VM をディスクごと消します。動いている VM は断り、`--force` を付けると電源を切ってから消します
- ゲストのユーザーは `puyvisor`（パスワードなしの sudo）です。ログインの鍵は VM ごとに自動で作ります。
  自分の鍵でも入りたいときは `create` に `--ssh-key ~/.ssh/id_ed25519.pub` を付けます
- SSH はホストの `127.0.0.1` だけで待ち受けます。ポートは `list` に出ます
- うまく起動しないときは `puyvisor logs ci`（ゲストのコンソール）と `puyvisor logs ci --holder` を見ます

### イメージ

```console
$ puyvisor image list
$ puyvisor image pull debian-13     # 最新のものに取り直す
$ puyvisor image remove debian-13
```

`debian-13`、`debian-12`、`ubuntu-26.04`、`ubuntu-24.04` を使えます。Debian は SHA-512、Ubuntu は SHA-256 を
配布元の一覧と照合します（一覧の GPG 署名は確かめません）。取り直しても、作った VM は変わりません。

## GitHub Actions の runner

```console
$ puyvisor runner install ci
$ puyvisor runner register ci --url https://github.com/OWNER/REPOSITORY
Registration token (not shown):
```

- `install` は最新の runner を取得して SHA-256 を照合し、ゲストに入れます
- 登録トークンは、リポジトリか組織の Settings → Actions → Runners → New self-hosted runner に出ます
  （1 時間で切れます）。`gh` があれば、画面に出さずに渡せます

  ```console
  $ gh api -X POST repos/OWNER/REPOSITORY/actions/runners/registration-token --jq .token |
      puyvisor runner register ci --url https://github.com/OWNER/REPOSITORY
  ```

- トークンは標準入力でだけ受け取り、コマンドライン、ファイル、ログには書きません
- 登録すると、runner はゲストの systemd のサービス `actions-runner` として動き、ゲストの再起動後も動きます。
  様子は `puyvisor ssh ci -- systemctl status actions-runner` で見ます
- ラベルは `--labels gpu,big`、名前は `--runner-name`、同名の runner の置き換えは `--replace` です
- 登録をやり直すときは `puyvisor runner install ci --force` で入れ直してから、もう一度 `register` します
- VM を消しても、`--force` で入れ直しても、GitHub の側の登録は残ります。GitHub の Runners の画面で消してください

### 安全のために

- **公開リポジトリで self-hosted runner を使うと、フォークからの PR がこの VM の中でコードを動かせます。**
  GitHub も勧めていません。非公開のリポジトリで使ってください
- VM は使い捨てではないので、ジョブが残したものは次のジョブからも見えます
- ジョブは sudo のないユーザー `runner` で動きます。`install --sudo` で sudo を許せますが、下の制限も外せるようになります
- ジョブからホストの `127.0.0.1` への通信は断ちます。ホストの LAN 側のアドレスや、同じ LAN の機器へは届きます

## 自動起動

```console
$ puyvisor autostart ci -o puyvisor-ci.service
```

systemd の設定ファイルを出力し、登録のコマンドを表示します。登録はしません。実行ファイルとデータの場所が
書き込まれるので、`~/.local/bin` などに置いたものから実行してください。登録する前に `puyvisor stop ci` で止めます。

登録した後も `list`、`stop`、`ssh` などはそのまま使えます。`puyvisor start` で起動した VM は systemd の管理の外で動くので、
起動には `sudo systemctl start puyvisor-ci` を使ってください。応答しない VM を `puyvisor kill` で止めると、systemd が
異常終了とみなして起動し直すことがあります。そのときは `sudo systemctl stop puyvisor-ci` で止めます。

やめるとき、VM を消す前には、登録を外します。

```console
$ sudo systemctl disable --now puyvisor-ci
$ sudo rm /etc/systemd/system/puyvisor-ci.service
$ sudo systemctl daemon-reload
```

## 置き場所

`~/.local/share/puyvisor`（`XDG_DATA_HOME` に従います）。`PUYVISOR_HOME` で変えられます。VM の秘密鍵も入るので、
自分だけが読める権限にしてあります。

## 開発

```console
$ puy test            # 単体テスト
$ puy fmt --check
$ tests/e2e.sh        # KVM で本物の VM を動かす。実行のたびに新しい置き場所を使い、最後に消す
```

e2e は、`PUYVISOR_E2E_IMAGES=~/.local/share/puyvisor/images` を付けると、取得済みのイメージを使います。
VM が動いている間は `dist/puyvisor` を上書きできないので、別名で作って `mv` してください。

設計は [docs/design.md](docs/design.md)、決めたことの理由は [docs/decisions.md](docs/decisions.md) にあります。
Puy を使って見つけた不具合と足りない機能は [FRICTION.md](FRICTION.md)、評価は [REPORT.md](REPORT.md) にまとめました。
