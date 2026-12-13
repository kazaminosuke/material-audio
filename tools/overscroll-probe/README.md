# スクロール端の描画負荷とタッチ操作

Linux 用の独立した Qt Quick 試験。アプリ本体や利用者の音源は読み込まず、
200 曲分の架空の行を持つ 1080 × 680 の ListView に、本体と同じ
`qml/motion/OverscrollStretch.qml` を取り付ける。
`Appearance.reduceMotion` だけは試験用の値を使う。
操作は QTest から送り、実デスクトップ、入力デバイス、GPU、ネットワークに接続しない。

必要なものは C++20、pkg-config、Qt 6 Quick / Test、Bubblewrap、dbus-uuidgen。
Wayland 試験には Sway、Qt Wayland、Mesa lavapipe（`lvp_icd.json`）も使う。
実行例（1 回ずつ、他のビルドや計測を止めた状態で）:

```sh
bash tools/overscroll-probe/run.sh software
bash tools/overscroll-probe/run.sh wayland
```

- `none`: 効果を取り付けない StopAtBounds。
- `upstream`: ローカルの Git に [Swiftify #167 の実装](https://github.com/swiftify-org/swiftify/commit/70e387d5c19d7c252660a2735d48f55fb9e148b6) がある場合のみ、そのまま読み込む。取得のための通信はしない。フリックの反発を取りこぼす場合があるので、この値は観測のみ。
- `adapted`: 採用版。縦横ともに端での固定、引き伸ばし、解除、ホイール、両方向への強いフリック、端に届かない弱いフリック、連続操作、反発中の軽量化と再有効化を検査する。
- `reduced`: 同じ部品で動きを抑えた場合。拡大率が 1 のままか確認する。

`scroll` は約 16 ms ごとに 75 回位置を動かす。 `edge` は両端で交互に
4 回ドラッグし、各回の復帰待ちも含める。 `idle` は復帰後の 240 ms。
`peak` と `fling` は引っ張りと慣性移動で観測した最大拡大率。
`cpu_ms` は描画プロセス全体の CPU 時間、`cpu_pct` はその時間を経過時間で
割った百分率（1 コアを 100% とする）。フレームごとの時間は
`beforeRendering` から `afterRendering` までの経過時間で、FPS や GPU の完了時間ではない。
特に Vulkan ではコマンド記録の後にも描画処理が続く。描画回数と CPU 時間を
併せて比較すること。どちらも CPU 描画のため、実 GPU の負荷とは異なる。
