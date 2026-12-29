# Windows の自動起動

- 種類: 機能
- 優先度: 中

`autostart` は Linux（systemd）と macOS（launchd）だけで使える。`Puyvisor.Wsl` と `Puyvisor.VirtualBox` は
「まだ使えない」というエラーを返す。

## やること

- タスク スケジューラの XML を出力し、登録のコマンド（`schtasks /create /xml`）を案内する。登録はしない（ほかの OS と同じ）
- サインインしたときに `puyvisor run NAME --log ...` を隠れたウィンドウで起動する
- サインアウトや Windows の終了のときに、ゲストが正常に止まるか調べる。今は、先に `stop` するよう README に書いている
- VirtualBox は Linux でも選べるので、systemd のユニットを出せるかも確かめる
