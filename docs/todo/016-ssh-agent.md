# SSH agent をゲストに転送できるようにする

- 種類: 機能
- 優先度: 中

ゲストから別のサーバー（顧客の環境など）に、ホストの ssh-agent の鍵で入りたい。秘密鍵をゲストに置かずに済む。

## わかっていること

OpenSSH で、同じオプションを使って試した（VM ではなく、ローカルの sshd が相手）。

- `puyvisor ssh` は `IdentityAgent=none` を渡している。これがあると、`-A` や `ForwardAgent=ソケットのパス` を足しても転送されない
- `IdentityAgent=none` を外して `-A` を付けると転送される。`IdentitiesOnly=yes` が残っていれば、VM へのログインに agent の鍵は
  使われない
- `ssh-config` の設定は `IdentityAgent` を書いていないので、`ssh -A puyvisor-NAME` なら今の版でも使えるはず

## 案

- `puyvisor ssh -A NAME`（`--forward-agent`）を足し、そのときだけ `IdentityAgent=none` の代わりに `ForwardAgent=yes` を渡す
- 既定では転送しない。つないでいる間、ゲストの root は agent の鍵を使えるので、使うときだけ明示してもらう。README にも書く
- agent が動いていない、または鍵がないときは、何をすればよいかを示す

## 確かめること

- [ ] Linux の実際の VM で、`puyvisor ssh -A` と `ssh -A puyvisor-NAME`
- [ ] Windows の OpenSSH の agent
- [ ] VS Code の Remote - SSH。利用者が `~/.ssh/config` に `ForwardAgent yes` を書けば足りるか

構成ファイル（002）に項目を足すかは、使ってみてから決める。
