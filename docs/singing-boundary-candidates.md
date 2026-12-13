# 歌唱向け境界推定器の選定（2026-12-13）

目的は、既存歌詞を歌声と照合すること。研究元の数値と Swiftify の測定は別に扱う。10 ms 刻みのモデルでも時刻誤差が 10 ms 以内とは限らない。

## 何を試したか

- [BFA](https://github.com/Leskior/bfa) は日本語・英語を含む 7 言語の歌唱に対し、音素と単語の区間を推定する。音素列を事前に用意し、ContentVec、二つの時間窓のメル特徴、RMVPE の F0 などを使う。500 fps は出力の時間格子。作者の[評価記録](https://github.com/Leskior/bfa/blob/main/docs/handoff.md)は 206 発話、9,644 境界で中央値 4.95 ms、平均 23.12 ms、50 ms 基準の誤り率 10.8%。言語別・合成歌唱別・伴奏別の Swiftify 評価ではない。README は研究・学習用途に限定。GitHub の公開リリースには重みを確認できず、推論環境は Python 3.10 と CUDA 対応の PyTorch を推奨。直接移植・配布しない。リポジトリの最終 push は 26/08/17。
- [SOFA](https://github.com/qiuqiao/SOFA) は歌唱向けで、音素列・辞書・G2P と音声から境界を求める。MIT の実装は [ONNX 出力](https://github.com/qiuqiao/SOFA/blob/main/export_onnx.py)を持ち、ONNX Runtime の CPU・CUDA やネイティブ実装を検討できる。最終 push は 26/09/02。**重みは個別条件**。日本語 [Test2_Plus](https://github.com/Greenleaf2001/SOFA_Models/releases/tag/JPN_Test2_Plus) は非商用、53,426,904 B の ckpt。日本語 [akm_ja](https://github.com/qiuqiao/SOFA/discussions/49) は約 22 時間の学習音源で PJS を弱教師に含み、雑音と長い無音部分に課題。PJS をこのモデルの未知データとして扱えない。[英語 tgm v100](https://github.com/qiuqiao/SOFA/discussions/31) は公開利用とラベル付け後の音源ライブラリの商用利用を認めるが、重み再配布を一律に許すとは解釈しない。406,079,728 B の ckpt で、高音域・辞書の読み・母音後の r に課題。未検証の ckpt を実行する前提にはしない。
- [HubertFA](https://github.com/wolfgitpr/HubertFA/releases/tag/v0.0.7) は SOFA 系の歌唱用で、25/12 リリースに 256,589,553 B の ONNX 配布 ZIP がある。タイトルに英語もあるが、本文の記載は中国語と日本語ローマ字。辞書の存在を英語精度の証明には使わない。重み単体の利用条件を確認できないため採用保留。Swiftify の既存 Japanese HuBERT v4 とは別物。
- [TIFA](https://github.com/openvpi/TIFA/releases/tag/v1.0.0) は英語・日本語などの歌唱と発話、伴奏、雑音、残響を含む訓練を明示した約 40M パラメーターのモデル。26/09 に 1.0、[26/10 に 1.0.1](https://github.com/openvpi/TIFA/releases/tag/v1.0.1) で呼吸等の検出モデルを追加。推奨文脈は約 1 分まで。コードは MIT、モデルは CC BY-NC-SA 4.0。日本語・英語の両方の音素語彙があり、[独立した C++ 実験器](../tools/tifa-boundaries/README.md)を実装して比較した。2 つの ONNX グラフと語彙は合計 160,137,553 B。辞書とランタイムは別。CPU のみで実行し、GPU 推論・VRAM は未計測。CUDA 用プロバイダーの利用や [ggml ベース実装](https://github.com/KakaruHayate/tifa.cpp)は別の検証が必要。本体の Vulkan 対応は TIFA が実 GPU で動いたことを意味しない。

BFA・SOFA・HubertFA の Swiftify 上での時間・精度・RAM・VRAM は未計測。学習時の GPU 容量を推論時の必要量としては使わない。音声合成ソフトや音域ごとの優劣は、条件をそろえた実測のない組み合わせには外挿しない。

[独立した TIFA 補助ツールの 28 区間・PJS 音素診断の結果](history/tifa-native-2026-12-13.md)。重音テトでは平均誤差が小さくなった一方で最も大きなずれは悪化し、英語では 1 秒以上ずれたため、既定の同期処理には採用していない。

Echora の判断と FP32／INT8・補助ヘッドの結果は [Echora 実測](history/echora-kara-2026-12-13.md)、全候補の公平な比較は [匿名の歌唱境界実測](history/singing-boundaries-2026-12-13.md) を参照。
