// What Claude Code has to know to help with puyvisor
unit Puyvisor.Skill;

interface

const
  // The contents of a SKILL.md
  SkillText = '''
    ---
    name: puyvisor
    description: puyvisor の VM と、その中で動くアプリ（puybox のコンテナなど）の状態を調べ、開く URL や次にすることを案内する。VM の作成、起動、停止、SSH や VS Code での接続、ブラウザでの表示、「アプリが開けない」といった相談のときに使う。
    ---

    # puyvisor で VM とアプリを案内する

    puyvisor は、Linux の VM を作って動かすコマンド。VM の中のアプリは、`puyvisor proxy` を動かしている間、
    `http://VM の名前.localhost:8000/` で開ける。

    ## 最初に状態を調べる

    推測せず、必ずこれを実行してから答える。何も変えないので、いつ実行してもよい。

    ```
    puyvisor status --json
    ```

    | 項目 | 意味 |
    | --- | --- |
    | `proxy.running` | ブラウザ用のプロキシが動いているか |
    | `vms[].state` | `running`、`stopped`、`starting`、`stopping`、`busy`（応答なし） |
    | `vms[].listening[]` | VM の中で待ち受けているポート。`program` はそのプログラム |
    | `listening[].url` | ブラウザで開く URL。プロキシが動いているときだけある |
    | `listening[].reachable` | `false` なら VM の中の `127.0.0.1` だけで待ち受けていて、外から開けない |
    | `vms[].guestProblem` | VM は動いているが、中の様子がわからない理由 |
    | `vms[].sshHost` | `ssh` と VS Code で使う名前 |

    ## 状態に合わせて案内する

    | 状態 | 案内 |
    | --- | --- |
    | `url` がある | その URL を伝える。自分で組み立てない |
    | `listening` にアプリがあり、プロキシが止まっている | `puyvisor proxy` を別の端末で動かしてもらう（Ctrl+C まで動き続ける） |
    | `listening` が空 | アプリが起動していない。下の「puybox」を見る |
    | `reachable` が `false` | アプリを `0.0.0.0` で待ち受けるように直す |
    | `state` が `stopped` | `puyvisor start 名前` |
    | `state` が `busy` のまま | `puyvisor logs 名前 --holder` を見る |
    | VM がなく、フォルダに `puyvisor.toml` がある | そのフォルダで `puyvisor up` |
    | VM がない | `puyvisor create 名前 --image ubuntu-24.04`。初回はイメージの取得に数分かかる |
    | URL で 502 が出る | アプリがその番号で答えていない。`listening` と見比べる |
    | 作成や起動に失敗する | `puyvisor doctor` と `puyvisor logs 名前` |

    ## VM の中で作業する

    ```
    puyvisor ssh 名前 -- 'コマンド'
    ```

    VS Code でつなぐときは、最初の 1 回だけ `puyvisor ssh-config --install` を実行し、Remote - SSH で `sshHost` の
    名前を選んでもらう。これは `~/.ssh/config` に 1 行足すので、実行する前に確認する。

    ### puybox

    puybox は `compose.yaml` のコンテナを動かす道具で、VM の中で root で使う。`compose.yaml` のあるフォルダで実行する。

    ```
    puyvisor ssh 名前 -- 'cd フォルダ && sudo puybox ps --json'
    puyvisor ssh 名前 -- 'cd フォルダ && sudo puybox up -d'
    puyvisor ssh 名前 -- 'cd フォルダ && sudo puybox logs --tail 50'
    ```

    `ps --json` の `state` が `running` で、`health` が `healthy` か `null`（ヘルスチェックなし）なら動いている。`unhealthy` や
    `ended`（`exitCode` が終了コード）なら `logs` で理由を調べる。使い方の表示が出たら puybox が古いので、`--json` を外す。

    `compose.yaml` の `ports` は `"8080:80"` のように書く。`127.0.0.1:8080:80` では VM の外から開けない。
    1 つの VM で 8080 番以外を使っても、`status --json` の `url` にはその番号が入る。

    ## 気を付けること

    - `delete` と `destroy` はディスクごと消え、元に戻せない。`kill` は電源をいきなり切る。どれも、ユーザーが頼んだときだけ使う
    - `stop`、`down`、`start` も、動いているアプリを止める。先に確認する
    - `puyvisor proxy` は終わらないコマンドなので、自分で動かすならバックグラウンドで動かす

    ''';

implementation

end.
