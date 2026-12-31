# Linux の VirtualBox の VM を自動起動する

- 種類: 機能
- 優先度: 低

`autostart` は、Linux で VirtualBox を選んだ VM ではエラーになる。systemd のユニットは QEMU のものをほぼ使えるはずだが、実機で
試していない。

- `KillMode=mixed` では、停止の最後に `VBoxSVC` も強制終了される。利用者のほかの VM と共有しているプロセスなので、
  `KillMode=process` にする必要がありそう
- `SupplementaryGroups=kvm` は要らない
