# 伴奏あり／分離後の歌詞同期を比べる

[時刻評価の手順](lyrics-timing-evaluation.md)を拡張し、同じ区間・同じ歌詞・同じ正解で
入力波形と推論先だけを切り替える。**分離済みの音源を用意する必要がある**。
この試験は分離モデルの実行、モデルの取得、サービスへの送信を行わない。
再生時の [カラオケ処理](../spotify-core/src/karaoke.rs)は中央成分を減らす DSP で、
歌声だけを抽出する学習済みモデルではない。

## 手順

同じ録音から作った 16 kHz・モノラル・符号付き 16 bit little endian の raw PCM を使う。
権利を確認済みのローカルデータだけを使い、音源、歌詞、マニフェスト、重みはコミットしない。

```json
[
  {
    "pcm": "mix.s16",
    "vocals": "vocals.s16",
    "vocal_delay_samples": 0,
    "lines": [
      {"text": "あお", "start_ms": 300, "words": [{"at": 0, "start_ms": 300}]}
    ]
  }
]
```

```sh
python3 -B tests/test_benchmark_lyrics.py
python3 -B tests/test_paired_lyrics.py
python3 -B tools/benchmark_lyrics.py ./build/swiftify-ai /path/to/pairs.json \
  --paired --threads 1 --model w2v-bert-lyrics=/path/to/model.onnx.data \
  --model hubert-ja=/path/to/phoneme_ctc.onnx --device cpu --device nvidia
```

既定は CPU のみ。各試行は別プロセスで直列実行する。`--paired` なしの従来形式も使える。
評価時刻でずれを最適化しない。分離処理が先頭に追加した**既知の遅延**だけを
`vocal_delay_samples`（0〜16,000 サンプル）で指定する。補正後の長さの差はリサンプル
丸めに相当する末尾1サンプル（0.0625 ms）まで許し、長い側を短い側に合わせる。
それ以上の差、負の遅延、奇数バイトは拒否する。先頭の欠損や末尾の切れは元の録音から
再生成する。出力の `lead_trim_samples`、`tail_trim_samples`、`samples` で照合できる。

- `case`、`mode`、`model`、`requested_device` が同じ `mixture` と `vocals` を対にする。
  `identical_pcm` が true の条件は経路確認用であり、分離の効果には数えない。
- `residual_lag_samples` は録音全域から固定シードで抽出した512点について、
  ±256サンプル（±16 ms）内で正規化相関の絶対値が最大の位置。正なら分離後が遅い。
  `residual_abs_corr` はその絶対値で、無音など判定不能時は null。
  伴奏・残響・周期性で誤るため、同期済みである証明には使わず、波形も動かさない。
- `seconds` は起動・モデル読み込み・処理・終了を含む経過時間。
  `cpu_seconds` は直列実行中の子プロセスの user + system 時間。分離、デバイスの事前確認、
  波形照合は含まない。`peak_rss_kib` と `peak_vram_kib` は Linux で約25 ms間隔の採取。
  VRAM は対象プロセスの [DRM fdinfo](https://docs.kernel.org/gpu/drm-usage-stats.html)
  に NVIDIA の単一クライアントの `drm-resident-vram` が出た場合だけ記録する。
  非対応ドライバー、複数クライアント、取得失敗は null。システム全体の使用量から推定しない。
  短いピークは見逃し得る。失敗・拒否・欠測を誤差ゼロとみなさない。
- 品質には行と単語の絶対誤差、単語対応率、未検出、既存時刻を悪化させた数を併記する。
  独立した正解がない場合、別の歌詞サービスとのずれは**一致度**であり聴感の正解ではない。

## 実行先の確認

[現行ヘルパー](../ai/src/main.rs)の `vulkan` 機能は llama.cpp / ggml 用。
w2v-BERT は ggml の CPU または Vulkan、HuBERT と MMS は [RTen](https://github.com/robertknight/rten)
の CPU 専用。この2つの NVIDIA 試行は `cpu-only-model` としてスキップする。

w2v-BERT の NVIDIA 試行は `nvidia-smi` によるドライバー応答、ヘルパーの `about` で
[選択される先頭デバイス](../ai/src/cards.rs)が NVIDIA のディスクリート GPU であること、
空き容量が [自動選択閾値](../ai/src/ear.rs)の 2,200 MiB を超えることを事前に確認する。
実行時は `auto` ではなく `gpu` を指定し、読み込み後の進捗に報告されたカードが異なる、
または確認できなければ `device-mismatch` として誤差集計から外す。
`actual_device=nvidia-vulkan` はこのヘルパーの Vulkan バックエンド選択を表す。
CUDA 実行や全処理の GPU 実行を意味しない。

別途 ONNX の CTC を NVIDIA に載せる候補は
[ONNX Runtime CUDA EP](https://onnxruntime.ai/docs/execution-providers/CUDA-ExecutionProvider.html)。
同じ重み・前処理・語彙を維持して [プロファイル](https://onnxruntime.ai/docs/api/python/api_summary.html)
で演算ごとの実行先を確認する必要がある。プロバイダーが列挙できても未対応の量子化演算などが
CPU に戻り得る。現行版には導入していない。分離側の PyTorch CUDA とも別経路である。

## 分離・参照データの候補（2026-12-13）

- [KimberleyJSN Mel-Band RoFormer](https://huggingface.co/KimberleyJSN/melbandroformer)
  は配布元のモデルカードが MIT。[重みの公開 SHA-256](https://huggingface.co/KimberleyJSN/melbandroformer/blob/main/MelBandRoformer.ckpt)
  は `87201f4d31afb5bc79993230fc49446918425574db48c01c405e44f365c7559e`。
  既存実験の重みとの同一性は未確認。ローカルの既存30組は全て分離側が1サンプル長かった。
  既存の分離処理は 16 kHz mono から 44.1 kHz の2chに複製し、分離後に 16 kHz へ戻す方式。
  原録音のステレオ情報を維持した条件とは区別する。
- [Demucs](https://github.com/facebookresearch/demucs) は MIT、旧公式リポジトリは
  アーカイブ済みで[作者のフォーク](https://github.com/adefossez/demucs)も保守限定。
  コードの表示だけを各学習済み重みの再配布許諾とはみなさない。
- [UVR](https://github.com/Anjok07/ultimatevocalremovergui#license) と
  [audio-separator](https://github.com/nomadkaraoke/python-audio-separator#license-) は
  コードが MIT。ネットワーク、重み、追加依存の条件は個別に確認する。
  モデル自動取得やリモート API をこの評価には使わない。
- 人手の英語単語境界の候補は [JamendoLyrics](https://huggingface.co/datasets/jamendolyrics/jamendolyrics)。
  行時刻は手作業の単語境界からの派生。[LICENSE](https://huggingface.co/datasets/jamendolyrics/jamendolyrics/blob/main/LICENSE)
  の MIT は `lyrics` と `mp3` を含まず、この2つは曲別 `LicenseType` の CC 条件に従う。
  参照用の独立した注釈候補であって、各モデルの訓練データと重複しない保証はない。

今回の追加試験は合成波形と模擬ワーカーによる。NVIDIA 実機での速度・VRAM、
分離処理そのものの費用、英語データでの精度をこれらの結果からは判断できない。
