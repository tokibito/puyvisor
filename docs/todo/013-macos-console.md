# macOS で起動の記録を `logs` に出す

- 種類: 改善
- 優先度: 低

macOS では、`logs` にログインの画面しか出ない。配布イメージのカーネルは `ttyS0` や `ttyAMA0` に書き、Virtualization.framework には
virtio のコンソール（`hvc0`）しかないため。起動に失敗したときに調べにくい。

- cloud-init でカーネルのオプションに `console=hvc0` を足すと、2 回目の起動からは出る。GRUB の設定を変えることになるので、
  そこまでするか決める
