# 歌唱の音素境界を TIFA で測る（Linux 比較用）

[製品の日本語歌唱モード](../../docs/tifa-singing.md)とは異なり、こちらは既存の短い歌詞と音声から開始・終了位置を独立に測り、候補がいつ有利か確かめるためのネイティブ実験器。文字起こしはしない。[候補を絞った根拠](../../docs/singing-boundary-candidates.md)

## 重みと配布条件

[openvpi/TIFA 1.0-ST](https://github.com/openvpi/TIFA/releases/tag/v1.0.0) は**コードが MIT、モデルが [CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/)**。GPL のアプリの一部として重みを配布しない。非営利の対象となる用途で、条件を確認して利用者が別途用意する。モデルのクレジットと変更・再配布に伴う義務はリンク先を参照。音源・歌詞・辞書・データセットの条件は別。検証資料や評価結果を Git に追加する場合は、使用した音声・歌詞・プライベートなファイル名・個人情報を除く。

次の **2 ファイル**をリポジトリ外の空の作業フォルダーに保存する。自動ダウンロードは行わない。

- [openvpi 公式 PyTorch 配布](https://github.com/openvpi/TIFA/releases/download/v1.0.0/TIFA-1.0-ST.zip) → `tifa-source.zip`。公式の語彙・英語辞書と、検算用の元の重み。
- [TextGrid2oto v0.1.1 の ONNX 変換版](https://github.com/xiaobaijunya/TextGrid2oto/releases/download/v0.1.1/TIFA_model.zip) → `tifa-export.zip`。公式リリースそのものではない。使用するのは指定の二つの ONNX グラフ、語彙、仮名の対応表。下流版のソース実行や再配布はしない。

`verify.py` は両 ZIP のサイズと GitHub の SHA-256 に一致することを確認する。公式 `model.pt` は ZIP として開いて番号付きの生データだけを読み、pickle や配布元コードを実行しない。検証したモデルの 523 個のストレージのうち 407 個は完全一致、116 個は FP32 行列の転置で完全一致。語彙ファイルも一致した。これは**重み**の確認であり、グラフ全体や変換前後の出力が同じという証明ではない。今回の検証では自前の量子化・変換をしていない。

## 再現手順

Linux（little endian）上で Swiftify のビルドとは別に実行する。CMake、C++20、Qt 6 Core、pkg-config で見つかる libonnxruntime・libswresample・libavutil が必要。最初の重み検算には Python 3.11 以上と onnx・numpy、比較用の Python アダプターには FFmpeg と bubblewrap が必要。ネイティブの `--lyrics` で推論するときには Python、モデル取得用のネットワーク、別のプログラムを必要としない。推論カーネルは製品のオプションの補助プログラムと共用するため、ビルドにはリポジトリの `ai/tifa/` も必要。

```sh
# リポジトリ直下から。LAB は上記フォルダーの絶対パスに置き換える。
LAB=/path/to/private-model-folder
python3 -I -B tools/tifa-boundaries/verify.py "$LAB"
cmake -S tools/tifa-boundaries -B "$LAB/build" -DCMAKE_BUILD_TYPE=Release
cmake --build "$LAB/build" --parallel 1
ctest --test-dir "$LAB/build" --output-on-failure
PROBE="$LAB/build/tifa-boundaries"
"$PROBE" --check "$LAB"
```

`--check` はローカルに用意した辞書 2 個、語彙、グラフ 2 個のサイズと SHA-256 を調べる。失敗時は標準エラーに `missing-file:ja.tsv` などの原因を表示し、非ゼロで終了する。利用者のディレクトリー名や歌詞を含まない。検証済みの辞書と ONNX の内容をそのままメモリーから使用し、任意のモデルパスやコマンドは標準入力から受け付けない。

### ネイティブの歌詞入力

1 回の起動で 1 区間を処理する。標準入力は UTF-8 JSON 1 行（改行を含め 16 KiB 以下、キーは `lines` と `samples` のみ）、続いて 16 kHz モノラル S16LE のバイト列と EOF。たとえば、手元の 3 秒の PCM とそれに対応する短い歌詞なら：

```sh
{ printf '%s\n' '{"lines":["ねこ","hello"],"samples":48000}'; cat clip.s16; } | "$PROBE" --lyrics "$LAB"
```

`samples` はバイト数ではなく PCM のサンプル数。足りない場合も余分な場合も受け付けない。ひらがな・カタカナの辞書読みと英語の辞書語のみ。成功すると JSON を 1 行返す。モデル名、重みのライセンス、変換版の提供元、グラフのハッシュ、実行デバイス、ピーク RSS、順序通りの音素区間 `spans`、各行の `start` と `end`、行内の `words` と `morae` を含む。時刻は区間の先頭を 0 とした ms、`at` と `length` は元の行の UTF-16 単位。歌詞自体・ファイル名は含めない。比較用の `heard: true` は固定した経路が得られたことだけを示す。確信度や表示用の末尾延長は付けない。

Swiftify の `swiftify-ai` プロトコルを置き換えるものではない。プレーヤーの設定、再生履歴、キャッシュには触れない。

### 比較用のアダプター

```sh
(cd tools/tifa-boundaries && python3 -B -m unittest test_compare.py)
python3 -I -B tools/tifa-boundaries/compare.py "$LAB" "$PROBE" /path/to/cases.json --check-native
```

`--check-native` を付けると同じ PCM とテキストで C++ 単独の経路も動かし、行・語・モーラの全時刻を比較する。不一致や未処理があれば非ゼロで終了する。この追加照合の時間は計測に含めない。

`cases.json` は `[{"pcm":"sample.s16","lines":[{"text":"ねこ"},{"text":"hello"}]}]` 形式。PCM は同じフォルダーにある 16 kHz モノラル符号付き 16 bit little endian。正解の時刻や音素は読み取らない。許容範囲は 0.1〜30 秒、1〜512 音素。漢字の読み推定、英語の未知語推定、複数発音候補からの選択はこのテストには含めない。表記はひらがなと英語の辞書語に限る。未対応の文字を勝手に省略して強制照合しない。英単語は辞書の発音で照合し、日本語の長音は直前のモーラに含める。空白なしの仮名列は連続する一語とし、単語分割の違う正解とは直接比較しない。

入力を FFmpeg で 48 kHz へ変換し、サンプル数が元の 3 倍であることを確認。ネットワーク、ホーム、実 GPU を隔離した子プロセスに既知の音素列と音声を渡す。重みは読み込んだバイト列のまま SHA-256 を検証して使用する。[公開入出力仕様](https://github.com/openvpi/TIFA/blob/v1.0.1/ONNX.md)に合わせた独立実装で、10 ms フレーム上の類似度と休止を使い、順序を保って全音素を最低 1 フレームずつ割り当てる。出力は UTF-16 単位の位置と長さ、開始・終了時刻（ms）。末尾だけ 10 ms 未満のゼロ埋めを行い、出力は元の音源長で打ち切る。CPU 3 スレッド、各回コールド起動。実行時間・RTF は子の起動から終了までで、辞書準備と再サンプリングは含めない。ピーク RSS は子自身の `getrusage`（KiB）。

C++ 単体で再現する場合は 1 クリップごとに、固定したモデルのフォルダーを引数に指定する。標準入力に `{"phones":["ja/n","ja/e"],"samples":48000}` のような JSON 1 行と 48 kHz のモノラル S16LE を送信し、EOF を送る。元の PCM に対応した音素であることを送信側が担保する。歌唱していない区間や歌詞と声が合わない区間でも経路が成立し得るため、出力の有無や `heard` は正確さを保証しない。低信頼区間を自動で上書きしない。

### 既知の音素列に対する独立評価

[PJS コーパス 1.1](https://sites.google.com/site/shinnosuketakamichi/research-topics/pjs_corpus)の歌唱 ZIP と [UtaUtaUtau の手動再ラベル v1](https://github.com/UtaUtaUtau/pjs-manual-labels/tree/022d09bffeda9ca122d59a9e5ebfcedd98f5709a/v1) の[スナップショット](https://github.com/UtaUtaUtau/pjs-manual-labels/archive/022d09bffeda9ca122d59a9e5ebfcedd98f5709a.zip)をリポジトリ外に用意する。どちらも CC BY-SA 4.0。両アーカイブはハッシュを固定してあり、別バージョンは拒否する。

```sh
python3 -B -S tools/tifa-boundaries/pjs.py "$LAB" "$PROBE" /path/to/PJS.zip /path/to/pjslabel.zip
```

HTK ラベルから無音 `pau` を除き、`N` は保持、`I/O/U` は小文字にする。時刻は照合後の採点だけに使う。48 kHz モノラル 24 bit から下位 8 bit を除き、無音や長さを変えず入力する。30 秒の上限を越える 1 区間は切り詰めず、除外数に含める。開始・終了の絶対誤差（最近順位法）、実行時間、ピーク RSS の集計のみを出力する。**読みが分かっている条件**で、通常の歌詞入力からの評価とは別。TIFA の公開学習データの一覧に PJS はないが、非公開の学習部分との重複は検証できない。
