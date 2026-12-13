# 日本語の合成歌唱・人声のオフライン境界試験

**プレーヤーや配布物に追加するモデルではない。** 決めてある日本語の読みを音声に合わせる。書き起こし、歌詞検索、モデルの自動取得、ユーザーのデータベースへの接続はしない。実験用の重み、音声、区間ごとの結果は配布しない。公開するのは集計のみ。

## 入力の用意

空の、リポジトリ外の試験用ディレクトリーを `LAB` とする。各ファイルは下記の配布元から個別に入手し、配布元の規約と対象用途を確認する。読み込み時に SHA-256 を照合。脚注のライセンスは他のファイルに適用しない。Python 3.12、NumPy 2.3.5、SciPy 1.17.0、ONNX 1.23.2、ONNX Runtime CPU 1.32.0、Linux のネイティブ `swiftify-tifa` を使用。

|ファイル|出典・条件|
|---|---|
|UTAU.zip|[Vocal: CHiAKi (UTAU)、CV v1.2](https://huggingface.co/chiakic/chiaki-utau/tree/b3b47d629b9e8b034d987823a5e16a67021393cb)。単独音の WAV をローカルで配置。UTAU 本体の実行ではない。声庫の単体再配布なし。|
|DiffSinger.zip|[Vocal: CHiAKi (DiffSinger) v1.8.1](https://huggingface.co/chiakic/chiaki-diffsinger/tree/507f6be1e8275c59522da86e8727a561b207a5e9) の Chiaki.zip。[利用規約](https://chiaki.ch/en/character/chiaki)と同梱 terms.txt を参照。配布状態の音響グラフ、付属話者設定、ボコーダーで合成のみ。学習、重みの変更・移植なし。|
|nit.tar.bz2|[HTS Working Group 配布の NIT SONG070 F001](https://hts.sp.nitech.ac.jp/archives/2.3/HTS-demo_NIT-SONG070-F001.tar.bz2)、© 2004–2015 名古屋工業大学 Department of Computer Science、data/COPYING は [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/)。48 kHz 原音を 16 kHz に変換し、休止・読み単位で分割。同梱 mono ラベルを使う。|
|model_onnx.zip|[Xiantaidu/RomajiASR v1.0.0](https://github.com/Xiantaidu/RomajiASR/releases/tag/v1.0.0) 日本語歌唱。リポジトリは Apache-2.0、重み固有の再配布条件は分けて扱う。作者の配布した ONNX と語彙だけを参照し、同梱スクリプトは実行しない。|
|hubert-ja.onnx|[Japanese HuBERT v4](https://huggingface.co/air-air/japanese-hubert-base-phoneme-ctc-v4-ONNX/tree/a36617c5fbf7cfde02caa067716961c03cf4d87e)、onnx/model_q4.onnx、Apache-2.0。|
|mms.onnx|[MMS 300M](https://huggingface.co/romara-labs/mms-300m-1130-forced-aligner-ONNX/tree/f515b917cf1f4f14d12a4768940cd8b4eb3e2119)、model.q8.onnx、CC BY-NC 4.0。|
|w2v/model.onnx と w2v/model.onnx.data|[w2v-BERT 2.0 Music Lyrics ONNX](https://huggingface.co/aurare/w2v-bert-music-lyrics-ctc-onnx/tree/879db78f2d69dc92763a2d5e033c15695c29da2b)、MIT。|
|tifa-export.zip|[TIFA 1.0-ST の準備・変換版検算](../tifa-boundaries/README.md)。モデルは CC BY-NC-SA 4.0。製品の `swiftify-tifa` に未展開で渡す。|

## 試験順

Linux の外部通信・個人ホーム・GPU を遮断した検証環境で、全ファイルを準備してから、リポジトリ直下で実行する。試験ログには区間別時刻があるので公開しない。既存の試験フォルダーを再利用せず、同一レンダーを全モデルに渡すこと。計時比較では別モデルを同時実行しない。

```sh
export LAB=/path/to/private-folder
export WORKER=/path/to/swiftify-tifa
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 ORT_DISABLE_TELEMETRY=1
umask 077
D=tools/singing-probe
(cd "$D" && python3 -B -m unittest test_probe)
for src in cv human ds; do
    python3 -B "$D/fixtures.py" "$LAB" "$src" || exit 1
done
for model in romaji hubert mms w2v tifa; do
    python3 -B "$D/probe.py" "$LAB" "$model" --worker "$WORKER" > "$LAB/$model-panel.log" || exit 1
done
python3 -B "$D/score.py" "$LAB" "$LAB"/*-panel.log > "$LAB/aggregate.csv"
```

## 何を測っているか

- 合成は新規の、歌詞の意味を持たない 36 拍の音節練習 16 種。乱数シードは 20261214 から連番。1 組 8 条件を 2 回、同じ譜面を 2 方式で合成。通常、高速、高音、低音、同程度の RMS の伴奏、31 ms 遅れの擬似ハモリ、飽和＋120 ms エコー、約 3 秒の休止。擬似ハモリは 50 ms ごとに位相を戻す簡易的な移調で、別歌手による歌唱ではない。低音・高音はノートまたは相対ピッチ指定で、実測音域ではない。
- CV は時間・ピッチを変えたサンプルの配置範囲が参照。DiffSinger は 44.1 kHz、512 サンプル刻み、20 ステップ、手指定の音素長とビブラート付き F0。声庫付属の音響モデルと NSF-HiFiGAN を直接実行。OpenUtau の自動パラメーター推定を再現した試験ではない。参照は**入力譜面**で、人が聞いて付けた境界ではない。音響出力のずれも誤差に入る。合成に乱数が含まれるので、環境をまたぐ波形の完全一致を前提にしない。
- 人声は 31 録音を 30 秒以下の 83 区間に分割し、推論前に各録音から最短の連続区間を一つ採用。時刻参照はコーパス付属の独立したラベル。休止・息継ぎ・無音を除外、残る読みを母音と撥音・促音で区切る。休止に沿った分割や最短区間の採用は長尺の難易度を下げ得る。学習データとの非重複や全ラベルの人手検査は保証できない。
- 読みが既知の条件。モデルは同一 16 kHz mono S16LE と同じ読みのみ受け取る。推論には参照時刻、行・語の区切り、休止ラベル、別モデルの時刻を使わない。合成の `group` は 3 拍一組であり実単語ではない。人声の `line` は休止単位、単語境界なし。音素は独立した音素位置がある DiffSinger と NIT に対し、音素を直接出せる HuBERT、TIFA のみを採点。
- CTC の 4 系統は 20 ms 間隔の同じ Viterbi 経路制約で、空白と、指定されたラベルだけを許す。RomajiASR は元の最終 ArgMax の直前の FP16 スコアをメモリー上の追加出力に指定し、毎回 ID 出力と照合。重みは変更せず、モデルを書き戻さない。HuBERT は音素、MMS はローマ字、w2v-BERT は仮名。w2v-BERT は 80 バンド・2 フレーム結合と、語彙表にない仮名の近似（ゅ→ゆ、ぴ→ひ、ぺ→へ、ぞ→そ、ぷ→ふ）。製品の発音候補探索、声量スコア、表示用の余白は使わない。TIFA は製品の単独ワーカーに同じ読みの音素を渡すが、製品の第 1 パスと棄却規則は使わない。
- 終了は CTC では最後の非空白フレームの直後であり、長母音の音響終端とは異なる。TIFA は専用境界を返す。モデル本体の順位やプレーヤーの表示差ではなく、この処理経路の比較。比較ツールは PCM の SHA-256 と区間集合の一致を要求し、失敗を全試行数に残したまま、参加全モデルが成功した区間だけを同じ分母で採点する。
- 時刻は ms、P95 は最近順位法、ge 欄は閾値以上の件数。load は整合性確認、セッション準備、必要ならグラフ処理込み。first は同じ先頭音源の初回推論。warm は残りの異なる音源を順に処理した中央値。RTF は推論・復号秒数÷音声秒数の中央値。モデル読み込み時間を除く。ピーク RSS は Python の準備も含むプロセス全体、TIFA のみ子プロセス。GPU 時間・VRAM と混同しない。

## 追加試験

同じ音源とログを使う。再試行や区間変更の結果で最初の失敗数を書き換えない。

```sh
(cd "$D" && python3 -B -m unittest test_probe test_recheck)
for model in romaji hubert mms w2v; do
    python3 -B "$D/recheck.py" "$LAB" --ctc-log "$LAB/$model-panel.log"
done
python3 -B "$D/recheck.py" "$LAB" --worker "$WORKER"
python3 -B "$D/recheck.py" "$LAB" --worker "$WORKER" --stems
python3 -B "$D/probe.py" "$LAB" tifa --worker "$WORKER" --all-human > "$LAB/tifa-full.log"
python3 -B "$D/score.py" "$LAB" "$LAB/tifa-full.log"
```

- `--ctc-log` は各 CTC の合成前半（CV・DiffSinger 各 8 例）でモーラ開始の符号付きずれの中央値を 20 ms 刻みに丸める。後半と人声で一律に差し引いた絶対誤差を比較する。製品の時刻を変更せず、冒頭や末尾のクリップ、行の整合性は検査しない。事後の探索であり、未観測の歌手に対する保証ではない。
- `--worker` は TIFA 単独の長い無音の調査。10 ms 窓の RMS が最大の 1% 未満の区間が途中に 2 秒以上、一つだけあり、推定と行区切りがちょうど 1 モーラずれたとき、両側に 300 ms ずつ余白を残して再推論する。元の長い休止の 4 例に加えて、通常・高速・高音・低音の 16 例に 2.5 秒の休止を挿入する。行間に休止がある場合と、同じ行の最後のモーラの直前に休止がある反例を対にする。
- `--stems` は独唱 16 例に伴奏を加えた音と、元の独唱を比較する。理想的に分離できた場合の参考。分離器の推論や分離に伴う劣化は含まない。
- `--all-human` は NIT の全区間で再評価する。試験パネルにあった区間も含む。無音区切りと読みを既知とするため、曲単位で全区間が完走してもプレーヤーの自動補正成功率とは異なる。
- CSV の `load_s`、`first_s`、`peak_mib` は実行全体で一度だけ求めた値で各行に繰り返し表示。`--count` は部分試験用なので全体集計には使わない。
- `python3 -B "$D/disagreement.py" "$LAB"` は w2v-BERT と TIFA のみが全例成功したログを要求する。行の先頭が 250 ms 超か、どれかのモーラ開始が 400 ms 超ずれるか、行内で TIFA が 2,000 ms 超の空白を作れば、その行の全開始点を w2v-BERT に戻す。製品の判定の一部を切り出した反実仮想であり、製品の精度試験ではない。
