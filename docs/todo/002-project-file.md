# 構成ファイルと `up` / `down`

- 種類: 機能
- 優先度: 中

Vagrantfile のように、VM の構成をファイルに書いて `puyvisor up` で再現できるようにする。今は VM を作り直すたびに同じ
オプションを打ち、アプリを入れて起動するところまで手で行う。

## 案

```toml
[vms.vm1]
image = "ubuntu-24.04"
memory = 2048
ports = ["5432:5432"]                  # HTTP はプロキシで見られるので、ほかの用途だけ
copy = ["./app1:app"]
provision = "setup.sh"                 # 初回だけ、root で
run = "cd app && sudo puybox up -d"    # 起動のたびに
```

| コマンド | 働き |
| --- | --- |
| `up` | なければ作り、止まっていれば起動し、`run` まで行う。何度実行しても同じ結果になる |
| `down` | 全部止める |
| `destroy` | 全部消す |

## 決めること

- ファイル名と形式（`puyvisor.toml` を想定。Puy の `Puy.Serialization` は TOML を読める）
- VM の名前。プロジェクトごとに名前がぶつからないようにするか
- `provision` を終えたことをどこに記録するか

puybox 専用の項目は作らない（`docs/reports/DECISIONS.md` の 12）。README に、puybox を入れて起動する例を載せる。
