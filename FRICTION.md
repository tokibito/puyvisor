# FRICTION

Puy 0.4.0（linux-x64）で `puyvisor` を書いていて見つけた不具合、不足している API、書きにくい点。
まとめと欲しい API の一覧は [REPORT.md](REPORT.md) にある。形式は [puybox](https://github.com/tokibito/puybox) にそろえた。

- 種類: **不足** / **不具合** / **書きにくさ**
- 影響: 高（外部コマンドや大きな迂回が必要） / 中（迂回できるが手間か損失がある） / 低
- 再現コードはすべて 0.4.0 で動かした。`puy run ファイル` でそのまま試せる

| 番号 | 種類・影響 | 内容 |
| --- | --- | --- |
| F-01 | 不具合・中 | 主タスクがファイルを読み続けている途中で SIGTERM を受けると `finally` が動かない |
| F-02 | 不足・中 | `TCommandLine` にサブコマンドがない |
| F-03 | 書きにくさ・中 | 説明のないユニットが多い |
| F-04 | 不足・中 | OpenPGP の署名を確かめられない |
| F-05 | 書きにくさ・低 | 1 文字のリテラルが `Char` になり、後で `string` を入れられない |
| F-06 | 書きにくさ・低 | 使えないオプション名が、実行するまでわからない |
| F-07 | 不具合・低 | 動いている実行ファイルを `puy build` で置き換えられない |
| F-08 | 不足・低 | `TStdio.FromFile` で作るファイルの権限を選べない |
| F-09 | 不足・低 | OpenSSH の形式で鍵を書き出せない |
| F-10 | 不足・低 | 子プロセスを新しいセッションで起動できない（`setsid`） |

## F-01 不具合・中: 主タスクがファイルを読み続けている途中で SIGTERM を受けると `finally` が動かない

`puy help diff` には、最初の SIGTERM と Ctrl+C で `finally` が動くとある。`Sleep` の途中ならそのとおりだが、
主タスクで直接ファイルを読み続けていると取り消されず、既定の猶予の 3 秒が過ぎて `finally` なしで終わる。

```pascal
uses System.Classes, System.SysUtils;
var F := TFileStream.Create('/dev/zero', fmOpenRead); // 終わらない読み取りの代わり
var B: TBytes;
SetLength(B, 65536);
try
  while F.Read(B, Length(B)) > 0 do
  begin
  end;
finally
  WriteLn('finally');
end;
```

```console
$ puy run f01.pas & sleep 1; kill -TERM $!; wait
puy: terminated by SIGTERM (grace period of 3000 ms exceeded)
```

`THashSHA2.GetHashStringFromFile('/dev/zero')` でも同じ。どちらも `TTask.WithTimeout(20000, …)` で包むと、SIGTERM で
すぐに `finally` が動く。取り消す仕組みはあるのに、主タスクから直接読むときだけ効いていないように見える。

影響: 読み取りが 3 秒以内に終われば `finally` は動くので、速いディスクで数百 MB のイメージを照合する程度なら問題は出ない。
遅いディスクや数 GB のファイルでは、秘密鍵を含む作りかけのディレクトリが残りうる。
迂回: 子タスクで読む。または `TSignals.ShutdownGrace` を延ばす（中断はされず、読み終わるのを待つ）。
puyvisor は、残っても次の `create` と `delete` で消す（`src/Puyvisor.Vms.pas` の `Sweep`）。

## F-02 不足・中: `TCommandLine` にサブコマンドがない

`git commit` のような形を表せない。最初の引数を自分で振り分け、残りをコマンドごとのレコードで `TryParse` する。
すると使い方の表示がサブコマンドを知らないので、文字列の置き換えで直すことになる。全体のヘルプの一覧も手書きになる。

```pascal
uses Puy.CommandLine;
type
  TCreate = record
    [Positional] Name: string;
  end;
// `tool create --help` に当たるもの
WriteLn(TCommandLine.Help<TCreate>); // Usage: tool [OPTIONS] [NAME]  （`create` が出ない）
```

迂回: `src/Puyvisor.Cli.pas` の `Parse` と `Dispatch`。

欲しい形: コマンド名と、レコードの型、説明、処理の組を登録する口。せめて `Help` と `TryParse` にプログラム名を渡せるとよい。

## F-03 書きにくさ・中: 説明のないユニットが多い

`puy doc` に宣言だけが出る。今回使った中では次のとおり（`## ` の見出しの数）。

| 説明がある | 説明がない（0 件） |
| --- | --- |
| `Puy.Process` 120、`System.IOUtils` 75 | `Puy.CommandLine`、`Puy.Tasks`、`Puy.Net.Sockets`、`Puy.Signals`、`Puy.Service`、`Puy.Console`、`Puy.Crypto`、`Puy.OS`、`System.JSON`、`Puy.Json` |

動かして確かめるしかなかったこと:

- `TCommandLine`: `[Positional]` だけでは省略できる。必須にする `[Required]` は `Puy.Serialization` にあり、
  `Puy.CommandLine` の `puy doc` からは見つけられない。初めは自前の検査を書いた
- `TTask.Detached` の中の例外がどうなるか（警告が記録されるだけで、プログラムは続く）
- `TUnixListener`: `Close` でソケットのファイルが消える。強制終了の後は残り、次の `Listen` が失敗する
- `puy doc EInOutError` は「コンパイラーに組み込み」と出て、`ErrorCode` や種類（`ekNotFound` など）を調べられない
- `TTask` や `TSignals` のようにクラスメソッドしかない型にも `not reference counted: call Free` と出る
- よく出る `E0702`（型の不一致）は、`puy explain E0702` が `no explanation is available for E0702 yet` になる

## F-04 不足・中: OpenPGP の署名を確かめられない

Debian と Ubuntu は、ハッシュの一覧に OpenPGP の署名を付けて配っている。`Puy.Crypto` には Ed25519 や RSA の検証は
あるが、OpenPGP の鍵と署名の形式を読めない。

```pascal
uses Puy.OpenPgp; // そのようなユニットはない
```

影響: 信頼の根が配布元の HTTPS だけになる。迂回: なし（`gpg` を足すと、依存と鍵の管理が増えるので見送った）。

## F-05 書きにくさ・低: 1 文字のリテラルが `Char` になり、後で `string` を入れられない

```pascal
var When := '-';
When := 'yesterday';                      // E0702: expected `Char`, found `string`
for var Name in ['a', 'web-1'] do         // E0702: 最初の要素で配列の型が決まる
  WriteLn(Name);
```

迂回: `var When: string := '-'`。配列は `TArray<string>` の変数にする。
エラーの位置は代入した側なので、宣言に型を付ければよいという助言が付くと早く気付ける。

## F-06 書きにくさ・低: 使えないオプション名が、実行するまでわからない

`Version` という名前のフィールドは `--version` とぶつかる。`puy check` も `puy test` も通り、そのコマンドを初めて
実行したときに例外になる。

```pascal
uses Puy.CommandLine;
type
  TOptions = record
    Version: string;
  end;
WriteLn(TCommandLine.Parse<TOptions>(['--version', '1']).Version);
// ECommandLineDefinitionError: the name '--version' of `TOptions.Version` is kept for --version
```

迂回: `RunnerVersion` に改名。`puy check` で警告できるとよい。

## F-07 不具合・低: 動いている実行ファイルを `puy build` で置き換えられない

```console
$ puy build puyvisor -o dist/puyvisor     # dist/puyvisor が動いている
error[E2515]: cannot write `dist/puyvisor`: Text file busy (os error 26)
```

常駐するプログラムでは毎回起きる。一時名に書いて改名すれば、動いているものはそのままで置き換えられる。
迂回: 別名で作って `mv` する。

## F-08 不足・低: `TStdio.FromFile` で作るファイルの権限を選べない

ログを自分だけが読めるようにしたくても、umask のとおり（ここでは 664）になる。`TFile.CreateNew` には権限の引数がある。

```pascal
uses Puy.Process, System.IOUtils, System.SysUtils;
TCommand.Create('true').Stdout(TStdio.FromFile('out.log')).Status;
WriteLn(TFilePermission.fpGroupRead in TFile.GetPermissions('out.log')); // TRUE
```

迂回: 0700 のディレクトリの中に置く。先に `TFile.CreateNew` で作り、`Append` で開いてもよい。

## F-09 不足・低: OpenSSH の形式で鍵を書き出せない

`TSigningKey.Generate` で Ed25519 の鍵は作れるが、書き出せるのは PKCS#8（`BEGIN PRIVATE KEY`）だけ。
`authorized_keys` の行も、cloud-init に渡す秘密鍵も OpenSSH の形式なので、`ssh-keygen` を呼んでいる。

```pascal
uses Puy.Crypto, System.SysUtils;
var Pem := TSigningKey.Generate(TSignatureAlgorithm.saEd25519).ExportPem;
WriteLn(Pem.Split([#10])[0]); // -----BEGIN PRIVATE KEY-----
```

迂回: `src/Puyvisor.Ssh.pas` の `GenerateKey`。`ssh` はどのみち要るので、影響は低とした。

## F-10 不足・低: 子プロセスを新しいセッションで起動できない（`setsid`）

端末から切り離して動かし続けるプログラムは、普通 `setsid` で新しいセッションに移る。`TCommand` にあるのは
`NewProcessGroup` だけで、子は端末のセッションに残る。

```pascal
uses Puy.Process;
TCommand.Create('ps').Args(['-o', 'pid,pgid,sid,args']).NewProcessGroup.Status; // sid は親と同じ
```

迂回: `NewProcessGroup` で起動し、標準入出力を外し、`TSignals.Watch` で SIGHUP を受けて無視する。
bash の端末を閉じる試験では、これで動き続けた。

## 使ってみて問題がなかったもの

- `Puy.Process`: `KillOnParentExit` は親が SIGKILL で消えても QEMU を終わらせた。`TProcess.StartId` は PID の再利用を
  見分けられる。`CreateSelf` で自分自身を常駐プロセスとして起動でき、`Exec` で `ssh` に入れ替われる
- `TFileLock`: 強制終了でも残骸が出ず、二重起動と「使用中の VM の削除」をこれだけで防げた
- `Puy.Tasks`: 停止要求、シグナル、制御ソケット、子の終了待ちを、ロックなしの普通のコードで並べて書けた
- `TUnixListener` と `TUnixClient`: QMP と自前の制御の両方。無言のクライアントがいても詰まらない
- `Puy.Service`: `TService.Ready` が systemd の `Type=notify` でそのまま動いた
- `Puy.Net.HttpClient` と `System.Hash`: 600 MB の取得と SHA-256 / SHA-512。`sha256sum` などと一致
- `TFile.CreateNew` と `TDirectory.CreateNew`: 秘密鍵を、一瞬も他人に見せずに置ける
- `puy fmt`、`puy check`、エラーの `help`: Delphi との違いはほとんどコンパイラーの指摘で直せた
- 静的リンクの 1 ファイル（約 11 MB）: そのまま systemd のユニットから起動できた
