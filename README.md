# puyvisor

Debian と Ubuntu の VM を作り、ヘッドレスで動かし続けるためのコマンドです。VM の用途は問いません。
開発や検証の環境、常駐するサービス、CI の runner など、ふつうの Linux としてお使いください。
[Puy](https://github.com/puy-lang/puy)（Object Pascal の処理系）の標準機能だけで書いています。

今動くのは Linux（x86_64）と、試験中の Windows（x64。WSL2 か VirtualBox を使います）、macOS（13 以降。
Virtualization.framework を使います）です。

## 仮想化の仕組み

VirtualBox のような手元の VM を、画面なしで、コマンドだけで扱うための道具です。コンテナではなく、VM ごとに独立した
カーネルと OS が動きます。仮想化そのものは OS の機能に任せ、puyvisor は VM の作成、起動、停止、SSH での接続を受け持ちます。

| 対象 | 仕組み |
| --- | --- |
| CPU とメモリ | KVM。CPU の支援機能（Intel VT-x、AMD-V）を使う完全仮想化で、ゲストの OS に手を加えずに動かします |
| ディスクとネットワーク | QEMU の virtio デバイス。仮想環境専用のドライバーを使う準仮想化で、ドライバーはゲストの OS に入っています |

CPU のエミュレーション（命令をソフトウェアで真似る方式。QEMU の TCG など）は使いません。そのため、KVM がなければ
エラーになり、ホストと違う種類の CPU 向けの OS（x86_64 の上の arm64 など）は動きません。

## 要るもの

- `/dev/kvm` を読み書きできる Linux（KVM なしでは動きません）
- QEMU と OpenSSH のクライアント

```console
$ sudo apt install qemu-system-x86 qemu-utils openssh-client   # Debian、Ubuntu の場合
$ sudo usermod -aG kvm "$USER"                                 # /dev/kvm を使えないとき。ログインし直す
```

Windows では、代わりに WSL2（Windows 11）か VirtualBox 7 以降を使います。OpenSSH は Windows に付いています。詳しくは
「[Windows で使う](#windows-で使う試験中)」にあります。

macOS では、追加で入れるものはありません。詳しくは「[macOS で使う](#macos-で使う試験中)」にあります。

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
$ puyvisor create web --image debian-13 --cpus 4 --memory 8192 --disk 40
$ puyvisor list
$ puyvisor ssh web
$ puyvisor ssh web -- 'uname -a; df -h /'
$ puyvisor ssh web -- sudo bash -s < setup.sh       # 手元のスクリプトをゲストの root で動かす
$ puyvisor stop web
$ puyvisor start web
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
- うまく起動しないときは `puyvisor logs web`（ゲストのコンソール）と `puyvisor logs web --holder` を見ます

### イメージ

```console
$ puyvisor image list
$ puyvisor image pull debian-13     # 最新のものに取り直す
$ puyvisor image remove debian-13
```

`debian-13`、`debian-12`、`ubuntu-26.04`、`ubuntu-24.04` を使えます。Debian は SHA-512、Ubuntu は SHA-256 を
配布元の一覧と照合します（一覧の GPG 署名は確かめません）。取り直しても、作った VM は変わりません。

### ネットワーク

- ゲストから外へは NAT でつながります。外からゲストへ届くのは、ホストの `127.0.0.1` からの SSH と、下の方法で
  公開したポート、`puyvisor proxy` を通した HTTP だけです
- **ゲストからは、`10.0.2.2` を通してホストの `127.0.0.1` で待ち受けるサービスに届きます。** ホストの LAN 側の
  アドレスや、同じ LAN の機器にも届きます。信頼できないコードを動かすときは、ゲストの中のファイアウォールなどで
  断ってください（ゲストの root は、それを外せます）

ゲストの TCP のポートは、ホストのポートを通して公開できます。書き方は `[アドレス:]ホストのポート:ゲストのポート` です。

```console
$ puyvisor create web --publish 8080:80 --publish 8443:443
$ puyvisor publish web 8000:8000       # 後から足す
$ puyvisor unpublish web 8443          # ホストのポートを指定してやめる
$ puyvisor status web                  # 公開しているポートを見る
```

- `publish` と `unpublish` は、VM を次に起動したときから効きます。動いている VM は `stop` してから `start` してください
  （ゲストの中での再起動では変わりません）
- アドレスを省くと `127.0.0.1` で待ち受け、ホストの中からだけつなげます。`0.0.0.0:8080:80` のように書くと、
  同じ LAN のほかの機器からもつなげます
- ゲストのサーバーは、ゲストの `127.0.0.1` だけでなく、`0.0.0.0` などで待ち受けている必要があります
- ホストのポートがふさがっていると、VM は起動しません。1023 以下のポートは、ふつう root でないと使えません

### ブラウザで名前を使って開く

```console
$ puyvisor proxy          # Ctrl+C で終わる。待ち受けるポートは --port で変えられる
```

動いている間、`http://VM の名前.localhost:8000/` で、その VM の 8080 番の HTTP サーバーを開けます。ほかのポートは
`http://3000.web.localhost:8000/` のように名前の前に書きます。`http://localhost:8000/` は VM の一覧です。

- ポートの公開も、VM の起動し直しも要りません。VM の中でサーバーを起動すれば、すぐに開けます
- ブラウザの設定は要りません。`.localhost` で終わる名前は、Chrome、Edge、Firefox が自分のコンピューターとみなします
- ポートを書かないときのゲストのポートは `--guest-port` で変えられます
- 同時に動かせるプロキシは 1 つです
- WebSocket も通ります。HTTPS と、ほかのコンピューターからの接続には使えません
- ゲストのサーバーは `0.0.0.0` などで待ち受けている必要があります。名前を制限するサーバーでは、`web.localhost` のような
  名前を許可してください

### VS Code でつなぐ

```console
$ puyvisor ssh-config --install     # 最初の 1 回だけ
```

VS Code に拡張機能の Remote - SSH を入れて「ホストに接続する」を選ぶと、`puyvisor-web` のような名前で VM が出ます。
ふつうの `ssh puyvisor-web` や `scp` でも同じ名前を使えます。

- `~/.ssh/config` の先頭に、puyvisor が書く設定を読む 1 行（`Include`）を足します。やめるときはその行を消してください
- VM を作ったり消したり、SSH のポートが変わったりすると、設定は自動で変わります。一度も起動していない VM は出ません
- `--install` を付けなければ、設定を表示するだけです
- つなぐ前に、VM を `puyvisor start` で起動しておいてください

### Claude に案内してもらう

```console
$ puyvisor skill --install      # ~/.claude/skills/puyvisor に手順書を置く
```

[Claude Code](https://claude.com/claude-code) に「アプリはどこで見られる？」のように聞くと、VM とアプリの状態を調べて、開く URL や
次にすることを答えます。puyvisor を動かしているコンピューターで Claude Code を使ってください。puyvisor を新しくしたら、
もう一度実行すると手順書も新しくなります。

状態は `puyvisor status --json` で、ほかのプログラムからも読めます。VM の中で待ち受けているポートと、それをブラウザで
開く URL も入ります。

```json
{ "proxy": { "running": true, "port": 8000, "url": "http://localhost:8000/" },
  "vms": [ { "name": "web", "state": "running", "sshHost": "puyvisor-web",
             "listening": [ { "port": 8080, "program": "puybox", "reachable": true,
                              "url": "http://web.localhost:8000/" } ] } ] }
```

### コンテナを動かす（puybox）

[puybox](https://github.com/tokibito/puybox) は、`compose.yaml` のコンテナを Docker なしで動かす道具です。root で動き、
使い捨ての仮想マシンの中で使うことを勧めているので、puyvisor の VM と組み合わせられます。`compose.yaml` で
`ports: ["8080:80"]` としたコンテナに、ホストからつなぐ例です。`puyvisor proxy` を使うなら `--publish` は要らず、
`http://box.localhost:8000/` で開けます。

```console
$ puyvisor create box --image ubuntu-24.04 --publish 8080:8080
$ puyvisor ssh box -- 'sudo apt-get update && sudo apt-get install -y iproute2 nftables'
$ puyvisor ssh box -- 'sudo install /dev/stdin /usr/local/bin/puybox' < puybox   # Linux x64 の実行ファイル
$ tar c compose.yaml | puyvisor ssh box -- 'mkdir -p app && tar x -C app'
$ puyvisor ssh box -- 'cd app && sudo puybox up -d'
$ curl http://127.0.0.1:8080/
```

`compose.yaml` の `ports` に `127.0.0.1:8080:80` のようにアドレスを書くと、ゲストの中からしかつなげません。

## VM を動かす仕組みを選ぶ

```console
$ puyvisor backend                  # 選べるものを表示する。`*` が今のもの
$ puyvisor backend virtualbox       # これから作る VM に使うものを選ぶ
```

| OS | 既定 | ほかに選べるもの |
| --- | --- | --- |
| Linux | `qemu`（KVM） | `virtualbox` |
| Windows | `wsl2` | `virtualbox` |
| macOS | `vz`（Virtualization.framework） | なし |

VM は、作ったときのもので動き続けます。後から選び直しても、前に作った VM は変わりません。

### WSL2

- WSL の中に `puyvisor` という専用のディストリビューション（Alpine Linux）を作り、その中の QEMU と KVM で VM を動かします。
  最初の VM を作るときに自動で用意します。Ubuntu など、ほかのディストリビューションは使わず、変更もしません
- Windows 11 が要ります。Home でも使えます。WSL がなければ、管理者の PowerShell で
  `wsl --install --no-distribution` を実行し、Windows を再起動してください
- `wsl --shutdown` は、動いている VM の電源もいきなり切ります
- メモリは WSL 全体の上限（既定は PC の半分）の中で分け合います
- ポートの公開は `127.0.0.1` だけです。ゲストからは Windows の `127.0.0.1` に届きません
- WSL を有効にすると、VirtualBox が遅くなることがあります。Vagrant などを使う PC では `virtualbox` を選んでください
- `autostart` はまだ使えません
- やめるときは、VM をすべて消してから `wsl --unregister puyvisor` を実行します

### VirtualBox

- puyvisor が作った VM だけを操作します。Vagrant など、ほかで作った VM には触りません
- VM は `puyvisor-web` のような名前で VirtualBox の画面にも出ます。画面からは変更しないでください（起動のたびに
  puyvisor の設定で作り直します）
- ゲストからホストの `127.0.0.1` には届きません（QEMU では届きます）
- `autostart` はまだ使えません

### Windows で使う（試験中）

```console
> puyvisor backend virtualbox        # VirtualBox を使うときだけ
> puyvisor doctor
> puyvisor create web --image ubuntu-24.04
> puyvisor ssh web
```

- `puyvisor.exe` は、Linux でも `puy build puyvisor --target windows-x64` で作れます
- VM は端末を閉じても動き続けます。サインアウトや Windows の終了の前には `puyvisor stop` で止めてください
- データの置き場所は `%LOCALAPPDATA%\puyvisor` です

### macOS で使う（試験中）

```console
$ macos/build.sh                    # Puy と、Xcode のコマンドラインツールが要る
$ dist/macos/puyvisor doctor
$ dist/macos/puyvisor create web --image ubuntu-24.04
```

- `puyvisor` と `puyvisor-vz` の 2 つができます。別の場所に置くときは、必ず同じフォルダに入れてください。`puyvisor-vz` は VM を
  動かす補助プログラムで、仮想化を使う資格を付けて署名してあります
- Apple Silicon の Mac では、VM もその中のコンテナも arm64 です。コンテナのイメージにも arm64 版が要ります
- VM は自分の IP アドレスを持ち、ホストとほかの VM から直接届きます。`ssh`、`proxy`、`publish` の使い方はほかの OS と同じです
- ゲストからは、`192.168.64.1` などを通してホストのサービスに届きます。`127.0.0.1` だけで待ち受けるものには届きません
- 「ローカルネットワーク」の許可を求められることがあります。拒んでも、macOS に付いている `nc` を通してつながりますが、
  許可したほうが速く動きます
- `logs` には、カーネルの起動の記録は出ません。ログインの画面だけが出ます
- 作った Mac 以外で使うには、Developer ID での署名（`SIGN_AS`）と公証が要ります

## 自動起動

```console
$ puyvisor autostart web -o puyvisor-web.service
```

systemd の設定ファイルを出力し、登録のコマンドを表示します。登録はしません。実行ファイルとデータの場所が
書き込まれるので、`~/.local/bin` などに置いたものから実行してください。登録する前に `puyvisor stop web` で止めます。

登録した後も `list`、`stop`、`ssh` などはそのまま使えます。`puyvisor start` で起動した VM は systemd の管理の外で動くので、
起動には `sudo systemctl start puyvisor-web` を使ってください。応答しない VM を `puyvisor kill` で止めると、systemd が
異常終了とみなして起動し直すことがあります。そのときは `sudo systemctl stop puyvisor-web` で止めます。

macOS では launchd の設定ファイルを出力します。ログインしたときに起動します。やめるときは
`launchctl bootout gui/$(id -u)/puyvisor.web` を実行し、`~/Library/LaunchAgents` のファイルを消します。

Linux でやめるとき、VM を消す前には、登録を外します。

```console
$ sudo systemctl disable --now puyvisor-web
$ sudo rm /etc/systemd/system/puyvisor-web.service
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

e2e は、Windows の Git Bash でも WSL2 と VirtualBox で、macOS でも Virtualization.framework で動きます。GitHub Actions では
「E2E with WSL2」「E2E with VirtualBox」「E2E with macOS」を手動で実行します。

e2e は、`PUYVISOR_E2E_IMAGES=~/.local/share/puyvisor/images` を付けると、取得済みのイメージを使います。
VM が動いている間は `dist/puyvisor` を上書きできないので、別名で作って `mv` してください。

設計は [docs/design.md](docs/design.md)、決めたことの理由は [docs/decisions.md](docs/decisions.md) にあります。
残っている課題は [docs/todo](docs/todo/README.md) にあります。
Puy を使って見つけた不具合と足りない機能は [FRICTION.md](FRICTION.md)、評価は [REPORT.md](REPORT.md) にまとめました。
