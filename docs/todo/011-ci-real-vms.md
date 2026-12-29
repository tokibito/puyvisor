# macOS の e2e を必要なときに動かす

- 種類: 開発
- 優先度: 中

本物の VM を動かすテストは、Linux では PR ごとに、Windows では手動のワークフロー（`e2e-windows.yml`）で動く。macOS にはまだない。
#16 では一時的なジョブを足しては消した。手元でも PR でも、変更が macOS の VM を壊したことに気付けない。

- `e2e-windows.yml` と同じように、手動（`workflow_dispatch`）で動くワークフローにする。一時的なジョブの中身は PR #16 の途中の
  コミットに残っている（PR の画面の Commits で見られる）
- `tests/e2e.sh` を macOS でも動くように直せるとよい。`machines`（残った VM を数えるところ）などが macOS に対応していない
- `macos-15-intel` を使い、`--cpus 1` にする。非公開リポジトリでは 1 分が 10 分に数えられるので、毎回は動かさない。
  名前に `-large` の付くものは有料
