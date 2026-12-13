# 同期モデルの追加調査（2026-12-13）

> 廃止済みのモデルの記録。実装と設定はコミット `63dd6fa` 時点のもの。現行版には両モデルを含めない。

対象は**既知の歌詞を録音の時刻に合わせる処理のみ**。音源だけからの歌詞の書き起こし、Whisper 系と WavLM 系の製品への導入は対象外。以下は過去の調査結果も含む。強制アライメントでは 16 kHz モノラルの波形を CTC の各ラベルの確からしさに変換し、歌詞に対応する経路を求める。話し声で学習したモデルが、伴奏や重なる歌声に強いとは限らない。対象曲に正解時刻がある場合の評価は[同期モデル比較](../lyrics-timing-evaluation.md)に従う。

## 試験的に追加する英語モデル

- [Facebook の元モデル](https://huggingface.co/facebook/wav2vec2-base-960h/tree/22aad52d435eb6dbaf354bdad9b0da84ce7d6156) は LibriSpeech の英語音声で調整した Wav2Vec2 Base 960h。2022-11-14 更新。歌唱向けの追加学習はない。
- [Xenova の ONNX 変換版](https://huggingface.co/Xenova/wav2vec2-base-960h/tree/a19f851b3d42865797e410752b4c570c871e4825) は 2025-08-18 更新。対象は [onnx/model_q4.onnx](https://huggingface.co/Xenova/wav2vec2-base-960h/blob/a19f851b3d42865797e410752b4c570c871e4825/onnx/model_q4.onnx)、89,834,049 バイト。公開 LFS メタデータの SHA-256 は `337db946188e4b3d0b4a2641dc30727a4792f70aeb1750f65a20fae471f9f217`。利用者が選んだときだけ取得し、ファイルの大きさとハッシュが一致して初めて導入する。
- 元モデルは [Apache-2.0](https://www.apache.org/licenses/LICENSE-2.0)。商用利用を排除していないが、再配布にはライセンスや必要な通知の保持、改変の明示などの条件がある。変換版のカードは元モデルを示すが、変換後の重みに独自のライセンス表記はない。アプリには重みを同梱せず、配布許諾が確認済みだとは扱わない。
- 入力は [正規化した 16 kHz PCM](https://huggingface.co/Xenova/wav2vec2-base-960h/blob/a19f851b3d42865797e410752b4c570c871e4825/preprocessor_config.json)、出力は 20 ms ごとに [32 ラベル](https://huggingface.co/Xenova/wav2vec2-base-960h/blob/a19f851b3d42865797e410752b4c570c871e4825/vocab.json)。0 は空白、4 は単語の区切り。英字とアポストロフィを UTF-16 位置に対応させる。RTen の CPU 経路を使い、Vulkan 対応や GPU の削減効果は主張しない。音源を送信せず、ほかのモデルを置き換えない。
- 手動選択専用。歌唱では行の開始が数秒ずれる場合があり、英語曲でほかのモデルより高精度とは限らない。ほかのモデルとの信頼度の直接比較や自動選択はしない。英語以外の歌詞や英語で読みが複数ある数字には対応しない。既存の時刻の有無と伴奏の有無を分けて検証する。

## 試験的に追加する日本語モデル

- [Jonatas Grosman の元モデル](https://huggingface.co/jonatasgrosman/wav2vec2-large-xlsr-53-japanese/tree/cf031e020336460d15a417eba710bbc5bb43be9a)（2022-12-14）と [Loom の ONNX 変換版](https://huggingface.co/LooNuH/loom-wav2vec2-ja-onnx/tree/5ed6b2a8f57420cfca2d3b8f0cd0869bb300af9c)（2026-11-04）はいずれも Apache-2.0。歌唱専用の追加学習はしていない。元の `vocab.json` と変換版はバイト単位で一致し、SHA-256 は `9ffedf9c2da2617b01c4227a4db875d2dfd4e8c31fb9a13182d03c3280679ffe`。本体には並べ替えた語彙とライセンスのみを追加し、重みは含めない。
- [model_int8.onnx](https://huggingface.co/LooNuH/loom-wav2vec2-ja-onnx/blob/5ed6b2a8f57420cfca2d3b8f0cd0869bb300af9c/model_int8.onnx) は 357,436,007 バイト、LFS の SHA-256 は `001e8e2b2189f1c837d54717492e8a652d69a3c302914928ff19c2e89978f3de`。手動でのみ選択する。正規化はグラフ内で行うため 16 kHz モノラルの波形をそのまま渡し、出力 `log_probs` を 20 ms 間隔の 2,341 ラベルとして扱う。
- 辞書で区切った単語の表記と照合する。語彙内のかな・漢字が対象で、未知の漢字、英数字、かなと分かれた濁点・半濁点が混じる場合は結果を出さない。すべての日本語曲で使えるわけではない。混在する曲には別のモデルを選ぶ。
- CPU 専用。9 分を上限とし、超過時は曲の途中で切らずに断る。全フレームのスコアだけで 9 分では約 241 MiB（27,001 × 2,341 × 4 バイトの予約上限）。計算前に積と 256 MiB の上限を確認する。**プロセス全体の上限ではない**。別に重み、読み込み、各窓の推論、音声、アライメント経路などのメモリを消費する。時間やメモリが厳しい場合は HuBERT などを使う。

## ほかの候補と制約

日付は公開リポジトリの更新日で、保守の継続や精度の保証ではない。既存の CPU 用ランタイムに合わない場合は、重みをリストに並べるだけで対応済みとはしない。

| 候補 | ライセンスと更新状況 | 実装上の判定 |
| --- | --- | --- |
| [OpenAI Whisper](https://github.com/openai/whisper)（tiny ～ large、turbo）・[whisper.cpp](https://github.com/ggml-org/whisper.cpp) | 公式コードと公式配布の重みは MIT。リポジトリ更新は順に 2026-08-31、2026-12-11。変換済み重みの条件は別途照合 | 導入対象外。日本語・英語の新規文字起こし向け。CPU や CUDA に対応できるが、CTC と異なるエンコーダーとデコーダーが必要。既存の ggml との共存、別のメモリ上限、歌唱の誤認識評価が先。 |
| [WhisperX](https://github.com/m-bain/whisperX) | 実装 BSD-2-Clause、2026-11-21。音響モデルや話者分離モデルは別条件 | 導入対象外。音声認識と各言語の強制アライメントを分ける方式。Python と複数モデルを前提にした実装は本体へ直接組み込まない。 |
| [日本語 HuBERT v4](https://huggingface.co/air-air/japanese-hubert-base-phoneme-ctc-v4-ONNX)・[MMS 300M](https://huggingface.co/romara-labs/mms-300m-1130-forced-aligner-ONNX) | Apache-2.0（2026-10-23）、CC BY-NC 4.0（2026-04-24） | 既存の音素・ローマ字 CTC。CPU 対応。MMS は非営利利用に限り、手動選択のみ。 |
| [Microsoft WavLM Base+](https://huggingface.co/microsoft/wavlm-base-plus) | モデルカードに個別のライセンス指定なし、2021-12-22 | 導入対象外。事前学習済みの特徴抽出器。文字を返す CTC ヘッドと対応する語彙がない。音声認識用に調整された派生モデルの条件を別に確認する必要がある。 |
| [Qwen3 ForcedAligner 0.6B](https://huggingface.co/Qwen/Qwen3-ForcedAligner-0.6B) | Apache-2.0、2026-01-30 | 日本語・英語を含む多言語向け。専用のプロセッサーと時刻出力を持ち、CTC の波形入力とは互換性がない。 |
| [Echora Kara 300M](https://huggingface.co/hcxlabs/echora-kara-300m) | CC BY-NC 4.0、2026-11-19 | 歌唱向け CTC として有力。公式配布に現行ランタイム向けの単体 ONNX がなく、商用利用の対象にもできない。無条件の自動取得はしない。 |
