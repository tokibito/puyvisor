# SSH agent の転送を、残りの環境で確かめる

- 種類: 確認
- 優先度: 中

`puyvisor ssh -A NAME` で、ゲストから別のサーバー（顧客の環境など）に、ホストの agent の鍵で入れる。

Windows には agent が 2 種類ある。Microsoft の OpenSSH のサービスと、Git Bash で `ssh-agent` を起動したもの。互いには使えない。
puyvisor は `ssh` も `ssh-add` も `PATH` から探すので、その端末で `ssh-add` が使うほうにつながる。どちらかに固定すると、もう一方を
使う人の鍵が見えなくなる。e2e は両方を試す（サービスのほうは `E2E with WSL2` だけ）。

- [ ] 利用者の PC の PowerShell と Git Bash で、顧客の環境のような別のサーバーに入れるか
- [ ] macOS（`E2E with macOS`）
- [ ] VS Code の Remote - SSH。利用者が `~/.ssh/config` に `ForwardAgent yes` を書けば足りるか
