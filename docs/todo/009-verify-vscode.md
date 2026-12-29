# VS Code からの接続を確かめる

- 種類: 確認
- 優先度: 高

`ssh-config` の設定で `ssh puyvisor-NAME` がつながることは、3 つの OS で確認済み。VS Code そのものでは試していない。

- [ ] `puyvisor ssh-config --install` の後、Remote - SSH の一覧に `puyvisor-NAME` が出る（`Include` をたどるか）
- [ ] つないで、フォルダを開き、端末を使える
- [ ] VM を起動し直して SSH のポートが変わっても、そのままつながる
- [ ] Windows と macOS でも同じ
