# リリースを自動で作る

- 種類: 機能
- 優先度: 高

タグを付けると、3 つの OS の実行ファイルが GitHub のリリースに並ぶようにする。今は Puy を入れてビルドしないと使えず、
チームに試してもらいにくい。

## やること

- `v*` のタグで動く GitHub Actions を足す。puybox の `.github/workflows/release.yml` が参考になる
- Linux x64、Windows x64、macOS arm64 と x64 を zip か tar.gz にする。macOS は `puyvisor` と `puyvisor-vz` の 2 つを必ず一緒に入れる
- `puy licenses --with-text --include-toolchain` が書く著作権表示を同梱する（`puy build` が配布時に求めている）
- `AppVersion`（`src/Puyvisor.Common.pas`）と `puy.toml` の版が、タグと合っているか確かめる
- README の「Installation」を、ダウンロードする手順に書き換える

## 決めること

- Windows の署名。ないと SmartScreen の警告が出る。まずは警告の越え方を README に書くだけでよいか
- macOS の署名と公証。Developer ID がないと、ほかの Mac ではそのまま動かない。`macos/build.sh` は `SIGN_AS` を受け取る
- リポジトリが非公開の間、チームへどう渡すか

## 終わりの条件

Puy のない PC で、リリースからダウンロードして VM を作れる。
