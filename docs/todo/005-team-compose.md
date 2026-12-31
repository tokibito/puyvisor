# チームの `compose.yaml` が puybox で動くか洗い出す

- 種類: 確認（puybox）
- 優先度: 中

対象は [puybox](https://github.com/tokibito/puybox)。`./src:/app` のようなホストのフォルダは使えるようになった。`compose.yaml` の「ホスト」は
VM なので、手元の PC のファイルは見えない。ソースは VM の中に clone し、VS Code の Remote - SSH でつないで編集する。

- [ ] チームの `compose.yaml` で使っている項目を集め、対応していないものを洗い出す
- [ ] `volumes` の長い書き方、名前のないボリューム、`:cached` などのオプションが要るか決める（どれも今はエラーになる）
