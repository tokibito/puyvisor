# Windows と macOS の e2e を必要なときに動かす

- 種類: 開発
- 優先度: 中

PR ごとのテストで本物の VM を動かすのは Linux だけ。Windows と macOS は、#13、#14、#16 で一時的なジョブを足しては消した。
手元でも PR でも、変更が Windows と macOS の VM を壊したことに気付けない。

- 手動（`workflow_dispatch`）で動くワークフローにする。一時的なジョブの中身は PR #13、#14、#16 の途中のコミットに残っている（PR の画面の Commits で見られる）
- `tests/e2e.sh` を Windows（Git Bash）と macOS でも動くように直せるとよい。`pgrep` や待ち受けのポートの扱いが違う
- macOS は `macos-15-intel` を使い、`--cpus 1` にする。非公開リポジトリでは 1 分が 10 分に数えられるので、毎回は動かさない。
  名前に `-large` の付くものは有料
- Windows の VirtualBox は `choco install virtualbox` で入る。WSL2 は最初から使える
