# puybox に `ps --json` を足す

- 種類: 機能（puybox）
- 優先度: 低

対象は [puybox](https://github.com/tokibito/puybox)。`ps` は表しか出さないので、Claude への案内で、サービス名やヘルスチェックの
結果を確実に読めない。

- puybox に `ps --json` を足す
- できたら、puyvisor の手順書（`src/Puyvisor.Skill.pas`）の `puybox ps` を置き換える

puyvisor の `status --json` に puybox の状態は入れない（`docs/reports/DECISIONS.md` の 17）。
