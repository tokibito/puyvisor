# 課題

1 項目 1 ファイル。名前は `番号-短い英語.md`。新しい番号は、これまでの最大に 1 を足す（消した番号は使い回さない）。

終わったら、その PR の中でファイルと下の行を消す。理由を残したい決定は `docs/reports/DECISIONS.md` に書く。

| 番号 | 課題 | 種類 | 優先度 |
| --- | --- | --- | --- |
| [001](001-release.md) | 最初のリリースを出す | 機能 | 高 |
| [002](002-project-file.md) | 構成ファイルと `up` / `down` / `provision` | 機能 | 中 |
| [003](003-windows-autostart.md) | Windows の自動起動 | 機能 | 中 |
| [004](004-puybox-json.md) | puybox に `ps --json` を足す | 機能（puybox） | 低 |
| [005](005-puybox-bind-mounts.md) | puybox でホストのフォルダを使えるようにする | 機能（puybox） | 中 |
| [006](006-verify-windows-home.md) | Windows 11 Home と VirtualBox で確かめる | 確認 | 高 |
| [007](007-verify-wsl2.md) | チームの PC と WSL2 で確かめる | 確認 | 中 |
| [008](008-verify-apple-silicon.md) | Apple Silicon の Mac で確かめる | 確認 | 高 |
| [009](009-verify-vscode.md) | VS Code からの接続を確かめる | 確認 | 高 |
| [010](010-verify-skill.md) | Claude Code が手順書どおりに案内するか確かめる | 確認 | 中 |
| [012](012-wsl2-publish-lan.md) | WSL2 で LAN にポートを公開する | 機能 | 低 |
| [013](013-macos-console.md) | macOS で起動の記録を `logs` に出す | 改善 | 低 |
| [014](014-ssh-while-booting.md) | 起動途中の VM への `ssh` が、何も言わずに失敗することがある | 不具合 | 低 |
| [015](015-old-documents.md) | 古くなった文書と下調べを整理する | 開発 | 低 |
| [016](016-ssh-agent.md) | SSH agent をゲストに転送できるようにする | 機能 | 中 |
