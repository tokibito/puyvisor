# Windows 11 Home と VirtualBox で確かめる

- 種類: 確認
- 優先度: 高

対象の PC: Windows 11 Home、VirtualBox 7.1.6、Vagrant を使用中。GitHub の Windows（Home ではない版）と VirtualBox 7.2.24 では
確認済み。

**この PC では、最初に必ず `puyvisor backend virtualbox` を実行する。** 既定の `wsl2` は、WSL を有効にする必要があり、Vagrant の
VM が遅くなることがある。

- [ ] `doctor` がすべて ok になる
- [ ] `create web --image ubuntu-24.04` で VM ができ、`ssh web` で入れる
- [ ] PowerShell のウィンドウを閉じて開き直しても、`list` が `running` のまま
- [ ] `stop` と `start` の後もつながる
- [ ] VM の中で puybox を動かし、`proxy` を通してブラウザで見られる
- [ ] Vagrant の VM に影響がない
- [ ] `autostart` のタスクを、管理者でない PowerShell から登録できる。サインインし直すと VM が動き、ウィンドウが残らない
- [ ] サインアウトや Windows の終了のときに、ゲストが正常に止まるか（止まらない見込みで、README には先に `stop` と書いている）

007 の主な項目も終わっていれば、README の Windows から experimental を外す（DECISIONS の 25）。
