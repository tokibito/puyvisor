# 構成ファイルと `up` / `down` / `provision`

- 種類: 機能
- 優先度: 中

Vagrantfile のように、VM の構成をファイルに書いて `puyvisor up` で再現できるようにする。今は VM を作り直すたびに同じ
オプションを打ち、アプリを入れて起動するところまで手で行う。チームでは、`git clone` して `puyvisor up` で済むことを目指す。

## 案

```toml
[vms.vm1]
image = "ubuntu-24.04"
memory = 2048
ports = ["5432:5432"]                          # HTTP はプロキシで見られるので、ほかの用途だけ
copy = ["./provision:provision"]
provision = "cd provision && sudo ./setup.sh"  # 初回だけ
run = "cd app && sudo puybox up -d"            # 起動のたびに
```

| コマンド | 働き |
| --- | --- |
| `up` | なければ作り、止まっていれば起動し、`provision`（まだなら）と `run` まで行う。何度実行しても同じ結果になる |
| `provision [NAME]` | `copy` と `provision` をやり直す |
| `down` | 全部止める |
| `destroy` | 全部消す |

## `provision`

puyvisor は、ファイルを送ってコマンドを実行するだけにする（`docs/reports/DECISIONS.md` の 27）。

- SSH でゲストのユーザーとして実行し、出力と終了コードをそのまま伝える。root が要るところは `sudo` と書く
- 成功したら `vm.json` に記録する。ディスクと一緒に消えるので、ずれない
- 失敗したら記録せず、`up` も失敗にして `run` へ進まない。次の `up` でやり直すので、中身は何度実行してもよいように書いてもらう

## 個人ごとの設定

メモリやディスクの大きさは PC によって変えたい。共有する `puyvisor.toml` の値を、git に入れない `puyvisor.local.toml` で
上書きできるようにする。

## 決めること

- ファイル名と形式（`puyvisor.toml` を想定。Puy の `Puy.Serialization` は TOML を読める）
- VM の名前。プロジェクトごとに名前がぶつからないようにするか
- `puyvisor.local.toml` で上書きできる項目の範囲と、配列の扱い（置き換えるか、足すか）
- `provision` の内容が変わったときに、`up` で知らせるか

puybox 専用の項目は作らない（`docs/reports/DECISIONS.md` の 12）。README に、puybox を入れて起動する例を載せる。
