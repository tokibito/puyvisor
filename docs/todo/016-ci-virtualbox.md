# Windows の VirtualBox の e2e を手動で動かす

- 種類: 開発
- 優先度: 中

WSL2 には手動のワークフロー（`.github/workflows/e2e-wsl2.yml`）がある。VirtualBox にも、独立した手動のワークフローを作りたいが、
GitHub の Windows では VM が安定して動かない。`tests/e2e.sh` は Windows の VirtualBox にも対応済みで、Debian 13 では最後まで
通ったことがある。

わかっていること（2026-12-29、`windows-latest`、VirtualBox 7.2.24、ハイパーバイザーは Windows のもの（NEM））:

- 起動の途中で止まることがある。止まる場所は、カーネルの初期化中やドライバーの読み込み中など、一定しない。Ubuntu 24.04 で多く、
  Debian 13 でも起きる。1 台だけでも起きる
- `VERR_NEM_VM_CREATE_FAILED` で、VM を 1 台も作れない runner もある
- VirtualBox は `choco install virtualbox` で入る

次に試すこと:

- [ ] CPU を 1 個にする、`--paravirtprovider` を変える、で安定するか比べる
- [ ] 実機（WSL なしの Windows）では起きないことを確かめる（[006](006-verify-windows-home.md)）
- [ ] 安定しなければ、VirtualBox は Linux の runner か実機で確かめることにする
