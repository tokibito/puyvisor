# 古くなった文書と下調べを整理する

- 種類: 開発
- 優先度: 低

- `docs/reports/REPORT.md` は、Linux だけだったころの行数や「拡張も外部のコードも使っていない」という説明のまま。3 つの OS に対応した今の
  内容に直す
- `docs/reports/FRICTION.md` に、その後で見つけた Puy の足りないところを足す。例: Windows で、端末を閉じても残る子プロセスを起動できない
  （PowerShell の `Start-Process` で回避）。macOS の `KillOnParentExit` が強制終了に効かない
- `macos/ext`、`macos/bin`、`macos/guest`、`check-macos.sh` は下調べの記録で、今は使っていない。残すか消すか決める
  （消しても git の履歴には残る）
