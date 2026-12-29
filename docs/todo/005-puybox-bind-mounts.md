# puybox でホストのフォルダを使えるようにする

- 種類: 機能（puybox）
- 優先度: 中

対象は [puybox](https://github.com/tokibito/puybox)。`volumes` は名前付きだけに対応していて、`./src:/app` のような指定は
エラーになる。開発用の `compose.yaml` でよく使われるので、チームで使い始めるときの最初の壁になりそう。

- チームの `compose.yaml` で使っている項目を集め、対応していないものを洗い出す
- `./src:/app` の「ホスト」は VM のことになる。手元の PC のファイルを見せる方法（VS Code でつないで VM の中で編集する、など）も
  あわせて決める
