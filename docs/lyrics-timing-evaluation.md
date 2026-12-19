# 歌詞同期モデルを曲ごとに比較する

追加評価の手順は[歌唱境界の比較手順と指標](lyrics-boundary-evaluation.md)を参照。

同じ音声と歌詞を各モデルに渡す。新規生成と既存時刻の補正を別々に試す。評価に使う開始時刻は推論に渡さない。絶対誤差を測るときは、評価後に正解との中央値を差し引かない。音声と歌詞を含む評価データ、重み、個人用プロファイルは Git に追加しない。

[2026-12-13 の CPU 実測](history/lyrics-timing-cpu-2026-12-13.md)では、配布ラベル付きの日本語歌唱と、TTML との一致を見た 4 曲の短い実曲区間を別々に集計した。

[英語の手動ラベル、2モデルの行頭一致、声の分離の追加実測](history/lyrics-expanded-cpu-2026-12-13.md)では、実際の英語歌唱での外れ値と、同じ行だけを比べた結果も記録した。事前に用意した分離音源の比較方法は[原音と歌声のペア試験](lyrics-stem-comparison.md)を参照。

[日本語 XLSR の追加実測](history/lyrics-xlsr-cpu-2026-12-13.md)では、同じ日本語歌唱で行頭が合っても、単語ごとに見ると評価が変わった。

## モデルと比較対象

| 候補 | 判断根拠 |
| --- | --- |
| [w2v-BERT 2.0 Music Lyrics](https://huggingface.co/mrfakename/w2v-bert-2.0-music-lyrics-ctc) | 伴奏つきの歌唱向け。921 ラベル、歌声の有無も出力。従来の既定モデルと Vulkan 経路を維持。 |
| [Japanese HuBERT v4](https://huggingface.co/mikasa0231/japanese-hubert-base-phoneme-ctc-v4-onnx) | [prj-beatrice 版](https://huggingface.co/prj-beatrice/japanese-hubert-base-phoneme-ctc-v4)の音素認識モデルを ONNX 化（MatMul INT8）。16 kHz、入力の平均・分散の正規化なし、48 ラベル。日本語の読みと音素を照合する。 |
| [MMS 300M](https://huggingface.co/romara-labs/mms-300m-1130-forced-aligner-ONNX) | 発話向け。31 ラベル。区間ごとに正規化して照合する。汎用の多言語ローマ字化機能ではなく、日本語の発音とラテン文字を扱う。非営利利用で明示的に選んだ場合のみ。 |
| [MusicBeatSP](https://github.com/Kdroidwin/MusicBeatSP/tree/cad0f8ce503b194fe64426c7b28bc84e91f1e8d7/app/src/main/java/com/music/bitchord/data/lyrics) | `CtcModelStore.kt` は MMS FP32（1.26 GB）を別途取得し SHA-256 を照合。`CtcForcedLyricsAligner.kt` は 20 秒窓に前後 2 秒の文脈。今回の Swiftify は旧版の Q8 と 12 秒窓・前後 1 秒、現行の補正処理を組み合わせる。コードの移植はない。 |
| [Qwen3-ForcedAligner-0.6B](https://huggingface.co/Qwen/Qwen3-ForcedAligner-0.6B) | Apache-2.0、日本語を含む 11 言語で最長 5 分の音声。日本語歌唱の誤差は ASR の認識率からは判断できない。別のランタイム・モデル形式が必要で、今回の比較実行には含めない。 |
| [SOFA](https://github.com/qiuqiao/SOFA)、[NextFire MMS Karaoke](https://huggingface.co/NextFire/mms-300m-ForcedAligner-karaoke-ja-Latn) | 歌唱向け。SOFA のコードは MIT だが、日本語対応の辞書・重みは別の確認が必要。NextFire は日本語ローマ字向けで CC BY-NC-SA 4.0。性能と採用条件は未確定。 |
| [Echora Kara](https://huggingface.co/hcxlabs/echora-kara-300m) | 伴奏込みで学習され、言語別の発音正規化と専用のテキスト処理が必要。重みは CC BY-NC 4.0、コードは AGPL-3.0。日本語の公表検証は一部の聴感比較にとどまる。 |
| [ytm-lyrics-aligner](https://huggingface.co/redbaty/ytm-lyrics-aligner) | MIT。現行の w2v-BERT と同じ学習済み重みの別形式・量子化であり、精度の独立した候補には数えない。 |
| [WhisperX](https://github.com/m-bain/whisperX)、[whisper.cpp](https://github.com/ggml-org/whisper.cpp) | ASR による文字列と既知歌詞の照合が別に必要。音声認識・歌唱向けモデルのその他の候補と過去の測定は[旧比較](history/lyrics-alignment-models-2026-11.md)に記載。 |

モデルにより、同じ「信頼度」でも確率の意味が異なる。自動選択・再試行・一部区間の再処理・複数結果の統合・曲ごとの学習には、評価に使わなかった別の曲での確認が必要。人が選んだモデルの設定は保持するが、高い信頼度だけを理由に同期済みの歌詞を書き換えない。

## 再現手順

利用権を持つ音源から 16 kHz・モノラル・符号つき 16 ビット little endian の PCM を作る。時刻はクリップ先頭を 0 ms とする。正解の出所（人手による境界、別サービスの TTML など）、言語・歌唱条件、分離の有無をローカルで管理する。事前に分離した音声と通常の音声は別のケースにする。

```json
[
  {
    "pcm": "sample.s16",
    "lines": [
      {"text": "あお", "start_ms": 1000, "known_ms": 1300,
       "words": [{"at": 0, "start_ms": 1000}, {"at": 1, "start_ms": 1400}]}
    ]
  }
]
```

`at` は行の先頭からの UTF-16 単位の位置。`known_ms` は補正前の時刻。全行にあれば補正も実行する。参照と同じ時刻を意図的にずらした試験は、別ソースを補正した評価と分ける。

```sh
python3 -B tests/test_benchmark_lyrics.py
python3 -B tools/benchmark_lyrics.py ./build/swiftify-ai /path/to/manifest.json \
  --model w2v-bert-lyrics=/path/to/model.onnx.data \
  --model hubert-ja=/path/to/phoneme_ctc.onnx --threads 1
```

英語 Wav2Vec2 Base 960h と日本語 XLSR は製品から削除した。以前の数値を再現する場合は、下記の旧ワーカーと同じ入力を使用する。MMS は利用条件を満たす場合に限り、`--model mms-300m=/path/to/model.q8.onnx` を追加する。

既定は CPU のみで、試行ごとに新しいプロセスを起動する。`--paired --device cpu --device nvidia` で、原音と分離済みの歌声をデバイス別に比較できる。NVIDIA での測定対象は w2v-BERT のみ。RTen を使う HuBERT と MMSは CPU 専用であり、GPU 指定時の `cpu-only-model` は計測結果ではない。JSON Lines の各行は 1 ケース・1 モデル・1 処理・1 入力・1 デバイス。音声、曲名、ファイル名、歌詞は出力しない。

- `line` と `word` は、開始時刻の絶対誤差の平均・中央値・P95（最近順位）・最大および 200 / 500 / 1,000 ms 超の件数。`bias_ms` のみ符号つき中央値。単語は先頭位置が対応したものだけで集計する。先頭の語も含め、対応数と総数を併記する。分割の違う語の時刻を近い時刻で代用しない。
- `status` は成功、補正の棄却、処理失敗を区別する。失敗を誤差 0 と数えない。`unheard` はじかに聴き取れなかった行。`confidence_ge_085` と `confidence_lt_085` で、それ以外の行を信頼度別に比較する。補正では 100 ms を超えて改善した行・悪化した行も数える。
- `seconds` は起動・読み込み・処理・終了までの経過時間。OS のファイルキャッシュは消去しない。`peak_rss_kib` は Linux で 25 ms ごとに確認したワーカー自身の VmHWM。取得不可なら null。GPU の速度、VRAM、消費電力を推定で埋めない。

## アプリで曲ごとにモデルを選ぶ

初期設定は手動。自動に切り替えても、手動で選んだモデルは保存される。次の曲の歌詞を先に処理する設定とは独立している。候補はダウンロード済みの w2v-BERT と日本語 HuBERT のみ。自動選択のためにダウンロードを開始したり、MMS を選んだりすることはない。

- 歌われる行の文字で判断する。かなを含み、ほかの言語の文字が混じらず、言語タグも矛盾しないときだけ日本語 HuBERT を候補にする。漢字だけの歌詞や日英混在の歌詞には w2v-BERT を使う。対応を判断できない文字体系、歌詞のない曲、使えるモデルがない曲では自動処理を見送る。
- 原則として歌唱用の w2v-BERT を優先する。最短は HuBERT が 1,000 ms、w2v-BERT が 1,015 ms（25 ms 窓 × 100 枚、間隔 10 ms）。上限はともに 15 分。実際の音声の長さはヘルパーでも確認する。
- CPU を明示し、どちらも使える場合に限り、w2v-BERT のスコア用配列の概算（20 ms ごとに 921 種類 × 4 バイト）が 64 MiB を超えると、48 種類の HuBERT を優先する。これは配列一つに対する目安で、モデル全体のメモリ量や速度、認識精度の実測値ではない。実行する装置が自動なら w2v-BERT の CPU／GPU 選択はヘルパーに任せる。GPU を明示したときは CPU 専用モデルを自動選択しない。

これは入力と消費資源を基にした選び方で、精度が最高のモデルを曲ごとに予測するものではない。モデル間で生の信頼度を比較せず、歌唱の種類や伴奏の有無も推測しない。実際の出力が不確かな場合、選択しただけで既存の時刻を書き換えることはない。
