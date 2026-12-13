# 日本語の合成歌唱に時刻を付ける：候補の再調査（26/12/14）

**モデルの数より、苦手な曲を誤って補正しないことを優先する。** 既知の読みを強制照合できる候補、漢字の読みを選ぶ候補、既存の推論器を軽量化する候補を分けた。モデル間で単に時刻が一致しても、正解とは限らない。[再現用のコードと配布元](../../tools/singing-probe/README.md)

## 今回試した経路

- [Xiantaidu/RomajiASR v1.0.0](https://github.com/Xiantaidu/RomajiASR/releases/tag/v1.0.0)。[前回](singing-alternatives-2026-12-13.md)はフレームごとの尤度が得られるか分からず見送った。配布物を検査すると、ONNX の出力自体は最尤 ID 列のみだが、最後の ArgMax に入る直前に 161 クラスのスコアがあった。既定の出力を残し、そのスコアだけをメモリー内で参照するようにした。**文字起こしは行わない**。各 20 ms のスコアから指定された日本語の読みを通る経路だけを求めた。全成功例で ID 列と同じ ArgMax が得られた。これは別セッションの未変更グラフとのテンソル比較ではない。FP16 グラフ 189,312,907 B、語彙別。重み固有の再配布条件は ZIP では確認できず、配布・自動取得には使わない。
- [TIFA 1.0-ST](https://github.com/openvpi/TIFA/releases/tag/v1.0.0)。配布候補の `swiftify-tifa` を実行。公式の重みとの照合は 523 ストレージ中 407 が一致、116 が FP32 転置後に一致。これと文字認識モデル側の共通 CTC 位置推定を独立参照で比較した。モデルは CC BY-NC-SA 4.0 なので利用者が別に用意する。製品の先読みや自動選択ではなく、読みを固定したワーカー単独試験。
- [kashi-g2p v1.1.0](https://github.com/Xiantaidu/kashi-g2p/releases/tag/v1.1.0)。楽曲テキストの漢字と仮名の対応候補を文脈で選ぶ。音響モデルの代わりにはならない。更新版は PyOpenJTalk を使わない。推論グラフ 130,943,595 B、辞書 10,875,916 B（圧縮）。[ライセンス](https://github.com/Xiantaidu/kashi-g2p/blob/v1.1.0/THIRD_PARTY_NOTICES.md)はコード・重みが Apache-2.0、辞書が CC BY-SA 4.0 と別。v1.1.0 の添付資産はグラフと辞書のみ。作者の [Vocal2Midi 用アダプター](https://github.com/Xiantaidu/Vocal2Midi/blob/a83789da0f79e1a5998cca87d13e0a35de69fb0a/inference/kashi_g2p_ja/g2p_onnx_runtime.py)も別途確認。

## 再調査したものと見送った理由

公開リポジトリと配布元を照合した時点の判断。前回の表の数値を今回の実測には流用しない。

|候補|今回の判断|
|---|---|
|[TIFA v1.0.1](https://github.com/openvpi/TIFA/releases/tag/v1.0.1)・[tifa.cpp v0.2.0](https://github.com/KakaruHayate/tifa.cpp/releases/tag/v0.2.0)|前者は呼吸などのイベントを加える VED、後者は既知の音素列を受け取るエンジンであり、独自の日本語の読みや新しい音響重みではない。[旧比較](tifa-ggml-2026-12-13.md)では Q4 の軽量化と境界変化が両方出た。Vulkan のビルド成功だけで推論精度や速度は決めず、今回はネイティブ ONNX を対照にした。|
|[g2pflow 0.5.0](https://github.com/openvpi/g2pflow/releases/tag/v0.5.0)|12/09 に既定辞書が UniDic CWJ 2025.12 に変わり、MeCab・kashi の辞書を共有できる。自動取得と辞書差による読みの変化がある。以前の 0.3.1＋UniDic Lite の結果と混ぜず、製品の既存辞書も変えない。|
|[Phonsa](https://huggingface.co/Lonian/Phonsa/tree/c7bde8ad89d011333fab8e6046f3dda43be535b9)|11/30 の重みは[前回](phonsa-2026-12-13.md)と同じ。歌唱用だが Whisper medium 派生で今回の製品対象外。CC BY 4.0 表示は、個々の訓練データの無条件な再利用許可ではない。|
|[HubertFA v0.0.7](https://github.com/wolfgitpr/HubertFA/releases/tag/v0.0.7)|公開最新は 25/12/30 の歌唱モデル。日本語 HuBERT v4 とは別。[前回の試験](singing-alternatives-2026-12-13.md)を覆す新しい配布重み、または重み固有の再配布許諾を確認できず。|
|[Echora Kara](https://huggingface.co/hcxlabs/echora-kara-300m/tree/cc20890f098cb4f289eabf4c9124635828dfd421)・[Echora MMS](https://huggingface.co/hcX02/echora-mms-300m-multilingual-lyrics-forced-aligner/tree/701595f1be1125cce835d4e32fd432358ea8ed9f)|どちらも[前回](echora-kara-2026-12-13.md)と同じリビジョン。Kara の主旋律用 CTC 以外の処理も製品に載せるには、重みの非商用条件と補助ヘッドの検証が必要。MMS 版は個人非商用に限られ再配布不可。Swiftify の既存 MMS 300M とは別。|
|[SOFA v1.0.3](https://github.com/qiuqiao/SOFA/releases/tag/v1.0.3)・[日本語 Test2_Plus](https://github.com/Greenleaf2001/SOFA_Models/releases/tag/JPN_Test2_Plus)|公式の速度改善・評価指標更新と第三者の日本語重みは別。日本語版の新しい検証済み ONNX と再配布可能な重みの組み合わせは確認できず、未検証のチェックポイントは実行しない。|
|[Leskior/BFA](https://github.com/Leskior/bfa/releases)|公開リリース 0 件。7 言語と高い時間分解能は魅力だが、今回使える重みを特定できなかった。日本語発話向け MBFA を代用品として扱わない。|
|[pyshiro v2](https://github.com/wavtechyukky/pyshiro)|最終 push は 07/19。軽量な HSMM。既存の[試験実装](../../tools/pyshiro/README.md)の重みは合成歌唱で不安定。権利と改善の両方を確認できないため、既定にはしない。|
|[Yohane 2026.12.0](https://github.com/Japan7/yohane/releases/tag/2026.12.0)|12/04 の主な更新は torchcodec と Python、CLI の依存更新。ボーカル分離と日本語の音節分割は参考になるが、新規の日本語合成歌唱モデルではない。|

[Huang・Benetos、ISMIR 2025](https://ismir2025program.ismir.net/lbd_412.html)では分離方法によって性能が異なった。純粋な歌声・伴奏付き・分離モデルによる推定ステムは別の条件として扱う。[SynthGT](https://huggingface.co/datasets/Silasimo/SynthGT/blob/main/README.md) は合成独唱 4,900 件を公開するが英語が対象。件数を増やすために日本語の評価へ混ぜない。初音ミク、重音テト Synthesizer V、CeVIO AI など各製品の成績は、適切な利用条件・独立の参照ラベルをそろえた音源がない限り推定しない。

## 漢字の読みだけを切り離した試験

[自作の短文 30 個と意図した読み](../../tools/singing-probe/reading-prompts.txt)を用意した。kashi-g2p v1.1.0 の推定と平仮名にそろえて比較すると、**3 周とも 25/30 文が全文一致**。これは 90 件の独立試料ではない。たとえば「人気のない道」「空の箱」「四月一日」はそれぞれ「にんき」「そら」「わたぬき」を選択した。「行き先」「故郷の歌」は別の一般的な読みも可能。5 文すべてを誤読とは数えられず、歌い手が選ぶ読みを文字だけから一意には決められない。

- 上記アダプターの `G2POnnxRuntime(model_dir=..., prefer_dml=False)` を 1 回作り、各行の第 1 列に `hira(model.predict(text)["reading"])` を適用し、第 2 列と比較。CPU 1 スレッドの ORT 1.32.0 でグラフをバイト列から開き、辞書を同じディレクトリーに配置。先に検証してから通信を禁止した VM で読み込んだ。
- 準備 7.71 秒、初回 102 ms、残り 89 回の中央値 47.2 ms、プロセスの最大 RSS 1,107 MiB。並行作業がある VM の 1 回の測定。音声タイミングの改善量ではない。
- SHA-256（アダプター／辞書／グラフ）順に `4bffe3454e9f54a9f496d77b72fc2a573fc7414b2a56f1b78456f03e45c59f72`、`dc2f0c9985cefc1e1bf06ce8720afb08d14f2b1c478c57f91b026adfe0eb591b`、`ba29430093a884ab1cc734839730c496d61e97e41f11e03884005aafcb4a9525`。
- 語彙の追加候補としては有望。ただし、既存の読みの探索をこれだけで置換する根拠はない。特に手動の読み指定を上書きしない。製品での判断には音声証拠も使える複数の読み候補を、現行の辞書と同じ楽曲で比較する必要がある。
