# チームの PC と WSL2 で確かめる

- 種類: 確認
- 優先度: 中

GitHub の Windows（AMD の CPU、WSL 3.0.5）では、KVM も含めて確認済み。

- [ ] Windows 11 の実機で動く（Home も）
- [ ] Intel の CPU で、WSL の中の KVM が動く（`kvm_intel` を読み込むところ。`Puyvisor.Wsl` の `KvmProblem`）
- [ ] Docker Desktop と同時に使える。メモリが足りるか、`wsl --shutdown` の影響も見る
- [ ] PC のスリープから戻った後も、VM につながる
- [ ] 社内ネットワークで、Alpine の `apk add` が通る。プロキシが要るなら、渡し方を考える
- [ ] VirtualBox 方式と速さを比べる
- [ ] `publish 0.0.0.0:8080:80` で、ほかの機器からつながる。隠れたプロセスでも、ファイアウォールの許可を求める画面が出るか
- [ ] `autostart` のタスクで、サインインした後に VM が動く

006 も終わっていれば、主な項目が済んだところで README の Windows から experimental を外す（DECISIONS の 25）。
