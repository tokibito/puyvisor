# Apple Silicon の Mac で確かめる

- 種類: 確認
- 優先度: 高

ビルド、VM の作成（`ubuntu-24.04` と `debian-13`）、`stop`、`start`、`proxy` は、実機（macOS 27.2）の「E2E with macOS」で通る。
残りは次のとおり。

- [ ] `autostart` が動く
- [ ] 「ローカルネットワーク」の許可を求める画面が出るか。許可したときと拒んだときの両方で動く
- [ ] VM の中で puybox の arm64 版が動く

終わったら、README の macOS から experimental を外し、Intel の Mac だけに残す（DECISIONS の 25）。
