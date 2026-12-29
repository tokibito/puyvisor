# puyvisor

Debian と Ubuntu の VM を作り、画面なしで動かすコマンド。[Puy](https://github.com/puy-lang/puy)（Object Pascal の処理系）で書く。
VM の中で [puybox](https://github.com/tokibito/puybox) のコンテナを動かし、VS Code でつなぎ、ホストのブラウザで見る、という
使い方を主に想定する。ただし VM の用途は問わず、puybox 専用の機能は入れない。

## どこに何があるか

| 場所 | 内容 |
| --- | --- |
| `README.md` | 使い方。ふるまいを変えたら直す |
| `docs/design.md` | 今の作り |
| `docs/decisions.md` | 決めたことと理由。変える前に読み、新しい決定は最後に番号を足して書く |
| `docs/todo/` | 課題。1 項目 1 ファイル。終わったらその PR で消す |
| `FRICTION.md` | Puy の不具合と足りないところ |
| `macos/vz/`、`macos/build.sh` | macOS の補助プログラムとビルド。`macos/` のほかのものは下調べの記録で、使っていない |

コードは `src/Puyvisor.*.pas`。おおまかな流れは次のとおり。

- `Cli`（コマンド）→ `Vms`（VM のフォルダと状態）→ `Holder`（VM 1 台を持つ常駐プロセス `puyvisor run`）→ `IPlatform` / `IMachine`
- `Platform` のインターフェースの実装が `Linux`（QEMU）、`Wsl`、`VirtualBox`、`Mac`。どれも「子プロセス 1 つが VM 1 台」で、保持
  プロセスが消えると VM も終わる。選ぶのは `Host`
- OS による違いは、できるだけこの 4 つに閉じ込める。ほかで要るときは `Common` の `OnWindows` と `OnMacOS` を使う

## コマンド

Puy は 0.4.0 に固定（`puy.toml`）。入れ方は README にある。

```bash
puy fmt                                         # 整形
puy test                                        # 単体テスト
puy build puyvisor -o dist/puyvisor             # Linux。--target windows-x64、macos-arm64 なども通る
macos/build.sh                                  # Mac の上でだけ
tests/e2e.sh                                    # 本物の VM。Linux では KVM と QEMU が要る
PUYVISOR_E2E_BACKEND=virtualbox tests/e2e.sh    # 別の仕組みで
```

- **push の前に `puy build` も実行する。** `puy test` は、テストが使わないユニットをコンパイルしない
- コンパイルが通っても、VM を動かす部分は本物で確かめるまで「動く」と言わない。これまでの不具合の多くは、本物で初めて見つかった
- PR では GitHub Actions が、Linux と Windows と macOS の単体テスト、Linux の e2e（KVM）を行う。Windows と macOS の VM は
  動かさない。手動のワークフローを、`Wsl` を変えたら `E2E with WSL2`（`e2e-wsl2.yml`）、`Mac` か `macos/vz` を変えたら
  `E2E with macOS`（`e2e-macos.yml`）、そのブランチで動かす。`VirtualBox` を変えたら、一時的なジョブか実機で確かめる
  （`docs/todo/016-ci-virtualbox.md`）
- `E2E with macOS` は所有者の Mac（self-hosted runner、Apple Silicon）で動く。ジョブの後もファイルが残る機械なので、ホームには
  何も残さない。ほかの仕事（UTM の VM、ほかの CI）も動いていてメモリに余裕がないので、VM は 1 台ずつ動かし、自分のもの以外は止めない。公開リポジトリなので、`pull_request` で始まるジョブをこの runner で動かさない
- 公開リポジトリなので、GitHub の標準の runner は無料で使える。名前に `-large` の付くものは有料

## Puy の注意

- Delphi や Free Pascal と同じではない。API は記憶で書かず、`puy doc <ユニットか名前>`、`puy help diff <語>`、
  `puy explain <エラー番号>` で確かめる
- OS を見分ける条件コンパイルはない。実行時に `TOSVersion` で見る
- ファイルの権限のビットは Windows で例外になる。作るときは `Common` の `CreatePrivateFile` などを使う
- `KillOnParentExit` は、macOS では親の強制終了に効かない

## 書き方

- 文書と PR の本文は日本語。コードのコメント、画面に出す文、コミットのメッセージは英語
- コメントは、コードを見てもわからない理由だけを書く
- ユーザーに見せる失敗は `EPuyvisor` で投げ、次に何をすればよいかまで書く
- ゲストやほかのプログラムから来た文字は、`PlainText` を通してから画面に出す
- README に書く動作は、確かめたものだけにする。確かめていないことは PR に「未確認」と書く

## 安全のための約束

- 自分で作った VM だけに触る。VirtualBox は UUID で指定し、WSL は専用のディストリビューション `puyvisor` だけを使う
- 待ち受けの既定は `127.0.0.1`。LAN に開くのは、ユーザーがアドレスを書いたときだけ
- ユーザーの設定（`~/.ssh/config`、systemd、launchd など）は、頼まれたときだけ変えるか、手順を表示するだけにする
- 所有者の Windows の PC は Vagrant を使っている。WSL を有効にさせず、`puyvisor backend virtualbox` を使う
