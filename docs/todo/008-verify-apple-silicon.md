# Apple Silicon の Mac で確かめる

- 種類: 確認
- 優先度: 高

ビルドと単体テストは GitHub の Apple Silicon で通る。VM の起動は Intel の Mac でしか確かめていない（GitHub の Apple Silicon は
VM の中なので、VM を動かせない）。

- [ ] `macos/build.sh` の最後に `ok` と出る
- [ ] `create web --image ubuntu-24.04` と `--image debian-13` で VM ができる（arm64 のイメージ）
- [ ] `stop`、`start`、`proxy`、`autostart` が動く
- [ ] 「ローカルネットワーク」の許可を求める画面が出るか。許可したときと拒んだときの両方で動く
- [ ] VM の中で puybox の arm64 版が動く
