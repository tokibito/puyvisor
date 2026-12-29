# puyvisor の土台と、Puy で確かめたこと

Puy 0.4.0 で 2026-12-28 に確かめた。macOS は 27.2（Apple Silicon の実機）、Windows は 11 Pro x64、Linux は x64。

> puyvisor の macOS 版は `vz/` の補助プログラムを使う（`docs/reports/DECISIONS.md` の 18）。`ext/`、`bin/`、`guest/` は下調べの記録で、
> 今は使っていない。

## 中身

- `ext/`: Virtualization.framework を使う拡張。`vz.m`（Objective-C）、`glue.c`（Puy との接続）、`units/Puyvisor.Vz.pas`（宣言）、`fake.c`（Mac 以外で接続部を試す偽の VM）、`include/`（Puy の C のヘッダとそのライセンス）
- `bin/check.pas`、`check-macos.sh`: 拡張をビルドし、署名して実機で通す。`guest/` は 3 秒後に自分で電源を切る極小のゲスト
- `vz.entitlements`: 要る資格。`vz-dlv.entitlements` は Hardened Runtime 用

**最初に Mac で `./check-macos.sh` を回す。** `vz.m` の停止要求の部分は、最後の修正の後に実機でコンパイルしていない。`machines not freed: 0` で終われば成功。

## Puy の調べ方

- Object Pascal だが Delphi・FPC と同じではない。`puy help diff <語>`（Delphi との差）、`puy doc <ユニットか名前>`、`puy explain <コード>`、`puy check <ファイル>` で確かめる。記憶で API を書かない
- 非同期は `TTask.Future`（待つ）と `TTask.Detached`（待たない）。`TTask.Run` はない。タスクの中の `Sleep` はほかのタスクを止めない
- `{$IFDEF MACOS}` や `MSWINDOWS` は常に偽。`--define USE_VZ` を渡し、`uses Puyvisor.Vz` を `{$IFDEF USE_VZ}` で囲む。`uses` しなければ、ほかの OS 向けに拡張のライブラリは要らない
- FFI はない。OS の API を直接使うなら、C / C++ / Objective-C の拡張を書く

## 拡張

- C の ABI は試験版。Puy の版を固定し、上げたら拡張をビルドし直す
- 別スレッド（GCD のキューなど）から Pascal は呼べない。`PuyCompletion` で待っているタスクを起こす。出来事は拡張の行列に積み、タスクが `WaitEvent` を繰り返して受け取る。同じ VM を待てるのは 1 つのタスクだけ
- 失敗は `EVzError`。`TVzMachine` の最後の参照を手放すと、VM は強制停止される

## macOS

- VM は動かしているプロセスと一緒に終わる。常駐にはそのプロセスを動かし続ける必要がある
- `puy build` のたびに `codesign --force --sign - --entitlements vz.entitlements <実行ファイル>` で署名し直す。`puy run` で試すなら、`puy` の写しに同じ署名をする
- `puy build --compress` は使えない（資格が失われる）
- Hardened Runtime で拡張を同梱すると起動しない。`vz-dlv.entitlements` で署名すると動く。Developer ID と公証は未確認
- 確かめた操作: EFI と Linux カーネルの起動、停止要求の受け付け、強制停止、状態の通知、ゲスト自身の電源オフの通知。停止要求でゲストが実際に止まるかは未確認
- 未確認の注意: ディスクは raw だけを受けるはず。Ubuntu の cloud image は qcow2 なので、変換の手段が要る

## Linux（QEMU を子プロセスで動かす。拡張は不要）

- QMP: `TUnixClient.Connect(パス, タイムアウト)` を `TStreamReader` で包んで `ReadLine`、送信は `WriteText(JSON + #10, TEncoding.UTF8)`。最初に `qmp_capabilities` を送る。応答の前に `event` の行が挟まるので読み分ける
- `/dev/kvm` の権限: `TFileStream.Create('/dev/kvm', fmOpenReadWrite)` で開いて閉じ、`EFOpenError` の文面で見分ける。KVM 付きの QEMU 自体は未確認

## Windows（powershell.exe を子プロセスで動かす。拡張は不要）

- スクリプトの頭に `[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)`。ないとコードページ 932 で日本語が化ける
- スクリプトは UTF-16LE の Base64 にして `-EncodedCommand` で渡す
- 管理者の判定は標準機能にない。PowerShell の `IsInRole(Administrator)` と、Hyper-V Administrators（`S-1-5-32-578`）を見る

## 共通の部品

- 子プロセス（`Puy.Process`）: `TCommand.Create(…).Args([…]).NewProcessGroup.Spawn`。既定で親の終了後も動き続ける。残すなら標準入出力は `TStdio.Null` か `FromFile` にする。`setsid` に当たる指定はない
- シグナル（`Puy.Signals`）: `TSignals.Watch([TSignal.sigInt, TSignal.sigTerm]).Receive`。Windows の子への `Terminate` は `Ctrl+Break` で、コンソールを共有する子にしか届かない
- ダウンロード（`Puy.Net.HttpClient`）: `THTTPClient.OpenStream` の `ContentStream` を少しずつ読み、ファイルと `THashSHA2.Update` に渡す。途中で切れると例外、4xx と 5xx は例外にならない。一時名で保存し、ハッシュを照合してから改名する
- ハッシュ（`System.Hash`）: `THashSHA2` の既定は SHA-256。Debian は `TSHA2Version.SHA512` を指定する
- バイト列（`Puy.Bytes`）: `WriteCardinal(Data, Offset, Value, TByteOrder.BigEndian)` など。ISO 9660 の両エンディアンの欄は 2 回書く
