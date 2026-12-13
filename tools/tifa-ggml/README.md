# TIFA 1.0 / 1.0-ST のネイティブ比較（Linux）

[openvpi の公開重み](https://github.com/openvpi/TIFA/releases/tag/v1.0.0)を、外部の
[tifa.cpp 0.2.0](https://github.com/KakaruHayate/tifa.cpp/tree/923c125bee88195868ace0364dbfa99ac5ee52fb)
と ggml 0.19.0 で評価する。Swiftify の既定バックエンドを変更せず、[前回の ONNX 版](../tifa-boundaries/README.md)
と同じ音声・辞書・採点方法で比較できる。文字起こしは行わない。

## ライセンスと版の違い

- TIFA 本家のコードは MIT。**TIFA 1.0 / 1.0-ST の重みは [CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/)**。
  非営利で利用できる条件を確認して利用者が別途用意する。変換物の著作者・出典・変更内容は GGUF に記録する。
  重みや変換物を GPL の Swiftify の一部として配布しない。音声・辞書・歌詞の条件は別。
- 1.0-ST のみ AP（吸気）、EP（呼気）、GS（声門閉鎖）のタグに対応する。
  [公式 v1.0.1](https://github.com/openvpi/TIFA/releases/tag/v1.0.1) は VED-2026.10 と
  2 段階処理を追加するリリース。新しいアライメント用重みの公開ではない。
- tifa.cpp は MPL-2.0。依存する [ggml、pocketfft、dr_libs の条件](https://github.com/KakaruHayate/tifa.cpp/blob/923c125bee88195868ace0364dbfa99ac5ee52fb/THIRD_PARTY_NOTICES.md)
  にも従う。これらは外部のソースから別途ビルドし、ここにソースやビルド済みバイナリーを同梱しない。
  0.2.0 は既知の音素列を受け取る推論エンジンで、文字からの読み推定や VED は含まない。
- 公式が案内する文脈は**約 1 分**であり、それを超えると不安定になり得る。30 秒・512 音素は前回の
  比較ツールのガード。ここではメモリー使用量を抑えるため、**1 推論窓**の上限を 36 秒・768 音素とした。
  これは推奨する窓幅でも全曲の上限でもない。曲単位の分割・統合と区別する。

## 変換

64 bit little-endian Linux、Python 3.14、NumPy 2.5.5、PyYAML 6.0.4、
[gguf 0.19.0](https://pypi.org/project/gguf/0.19.0/)（wheel SHA-256:
`70bcd10edfe697fb2dad6e40af2234b9d8ece9a41a99761405121ebda1c3c1cd`）で検証。
モデルのリリース ZIP と作業フォルダーはすべて Git 管理外に置く。以下はリポジトリのルートから実行する。
`LAB` は検証用の絶対パスに置き換える。

```sh
LAB=/path/to/private-lab
python3 -IB tools/tifa-ggml/convert.py "$LAB/TIFA-1.0-ST.zip" TIFA-1.0-ST "$LAB/models"
python3 -IB tools/tifa-ggml/convert.py "$LAB/TIFA-1.0.zip" TIFA-1.0 "$LAB/models"
```

`--dtype F32` などで必要なものだけを選択できる。ZIP のバイト数・SHA-256 を固定し、523 個すべての
連続した FP32 ストレージの形状と実長を確認する。両版で共通の既知のレイアウトのみ受け付け、
`pickletools.genops` で名前、ストレージ番号、形状のリテラルを読む。
`torch.load`、unpickle、配布元の変換スクリプト、モデルに含まれるコードは実行しない。

比較は **2 次元行列だけ**を変換する固定条件。全 523 テンソルのうち 406 個（畳み込み、バイアス、正規化など）は
常に F32。F16 は残りの 117 個を半精度化、Q8_0 / Q4_0 は 116 個を量子化し、32 の倍数でない入力幅の
1 個を F16 とする。全演算の精度を落とす方式ではない。外部配布 GGUF と同じバイト列とは限らず、
別の変換レシピや変更されたファイルはプローブで拒否する。再実行時に既存の出力を上書きしない。

## ネイティブプローブのビルド

CMake、Ninja、C++20、Qt 6 Core、pkg-config、Git を用意する。以下の `$LAB/tifa.cpp` は上記固定版の
空の検証用チェックアウト。プロジェクト本体・ユーザーの既存のチェックアウトは変更しない。ggml 0.19.0 の
[ソース](https://github.com/ggml-org/ggml/archive/refs/tags/v0.19.0.tar.gz)
（SHA-256: `cfb6512adda2853e6500a7c5b23f326987cb4c723e9f8f93c6c5a7e7e4861648`）を
`$LAB/ggml-0.19.0` に展開しておく。`pocketfft` は `32424d2067c2e8043dc646a4e49754b2b40cc549`、
`dr_libs` は `243e26ffa08a24dc8ae2e7a8c57123d9e504690c`。
`TIFA_GGML_THREADS` だけではメル計算のスレッド数は抑えられず、Ninja の並列度だけでは
シェーダー生成器の内部並列度を抑えられない。以下はこの検証用コピーだけを対象にした制限。

```sh
T="$LAB/tifa.cpp"
G="$LAB/ggml-0.19.0"
test "$(git -C "$T" rev-parse HEAD)" = 923c125bee88195868ace0364dbfa99ac5ee52fb || exit 1
sed -i 's/std::min<unsigned>(hw, 8u)/std::min<unsigned>(hw, 3u)/' "$T/src/mel.cpp"
sed -i 's/std::min(16u, std::thread::hardware_concurrency())/std::min(1u, std::thread::hardware_concurrency())/' \
  "$G/src/ggml-vulkan/vulkan-shaders/vulkan-shaders-gen.cpp"
export CMAKE_BUILD_PARALLEL_LEVEL=1
B="$LAB/build-cpu"
cmake -S "$T" -B "$B" -G Ninja -DCMAKE_BUILD_TYPE=Release -DGGML_CCACHE=OFF \
  -DFETCHCONTENT_SOURCE_DIR_GGML="$G" -DTIFA_GGML_VULKAN=OFF
cmake --build "$B" --parallel 3
c++ -std=c++20 -fPIC -O2 -Wall -Wextra -Werror -I"$T/include" tools/tifa-ggml/probe.cpp \
  -o "$B/bin/tifa-ggml-probe" "$B/lib/libtifa_ggml.a" -L"$B/bin" -Wl,-rpath,'$ORIGIN' \
  -lggml -lggml-cpu -lggml-base $(pkg-config --cflags --libs Qt6Core)
```

Vulkan 用には Vulkan-Headers、SPIRV-Headers、Vulkan ローダー、glslc が必要。
`B="$LAB/build-vulkan"`、`-DTIFA_GGML_VULKAN=ON` とし、リンク時に `-lggml-vulkan` を加える。
ネットワークを隔離してビルドする場合は、上記の 2 つの追加ライブラリーも事前に用意して
`-DFETCHCONTENT_FULLY_DISCONNECTED=ON`、`-DFETCHCONTENT_SOURCE_DIR_POCKETFFT=...`、
`-DFETCHCONTENT_SOURCE_DIR_DR_LIBS=...` を渡す。Vulkan SDK が私有ディレクトリにある場合は
`-DCMAKE_PREFIX_PATH=...` も指定する。ビルドや重い検証の同時実行は避ける。

## 入出力

`tifa-ggml-probe cpu /path/to/TIFA-1.0-ST-F32.gguf` はロード直前に重みの名前・長さ・SHA-256 を照合し、
検証したバイト列だけを Linux の書き込み禁止 memfd からロードする。任意のパス・テキスト・コマンドは
標準入力から受けない。1 起動あたり 1～256 リクエスト。リクエストは次の 2 部からなる。

1. `{"phones":["ja/k","ja/a"],"samples":48000}` のような 1 行の JSON（改行込み 16 KiB まで）。
2. **48 kHz mono S16LE** の PCM（0.1～36 秒、`samples` × 2 バイト）。複数送る場合、PCM の直後に次の JSON を続ける。

各リクエストについて `spans`（開始・終了 ms）、`skipped`、診断値、モデルのハッシュ、所要時間、
プロセスのピーク RSS を 1 行ずつ出力する。開始と終了が同じ音素はスキップであり、埋め合わせない。
有限値や順序の検査だけでは正しさは保証できない。完全無音でも時刻が返る場合がある。
バックエンドは明示指定し、GPU 要求時に CPU 推論へ暗黙に切り替えない。
正常終了・件数・順序をすべて確認してから結果を使う。

## オフライン採点

追加要件は FFmpeg、bubblewrap、GNU time。[以前の辞書 ZIP・評価データ](../tifa-boundaries/README.md)を使用。
`--manifest` に与える PCM は **16 kHz S16LE**。以前と同じ FFmpeg 設定で再サンプリングし、
読みの辞書から音素を求める。文字入力側は比較のため前回の仮名・英語辞書・512 音素制限を維持する。
`--pjs` は元の 48 kHz PJS と人手の正解音素列を使用し、正解時刻は採点にのみ使う。両者の数値は合算しない。

```sh
(cd tools/tifa-ggml && python3 -B -m unittest test_measure.py)
PROBE="$LAB/build-cpu/bin/tifa-ggml-probe"
MODEL="$LAB/models/TIFA-1.0-ST-F32.gguf"
python3 -IB tools/tifa-ggml/measure.py "$PROBE" "$MODEL" --batch 7 --dictionaries "$LAB/dictionaries" \
  --manifest "$LAB/cases/teto.json" "$LAB/cases/manifest.json" "$LAB/cases/pjs.json"
python3 -IB tools/tifa-ggml/measure.py "$PROBE" "$MODEL" --batch 6 \
  --pjs "$LAB/PJS.zip" "$LAB/pjslabel.zip" --indices 6 14 18 24 34 36 45 49 51 63 22
```

`--lock` で既存の共通ロックファイルを指定可能。`--device lavapipe` は Vulkan ビルドでソフトウェア
ICD を明示的に指定する。実 GPU・ネットワーク・ユーザーのホームは公開しない。
リクエストごとにプローブの入出力を検査し、時間、ピーク RSS、開始・終了の絶対誤差と欠測率を集計する。
文字入力ではスキップを含む行を丸ごと欠測扱いとし、音素入力では当該音素だけを欠測扱いとする。
プロセス異常終了や応答数の不一致時には集計を打ち切る。入力音声・歌詞・ラベル・変換後のモデルを公開しない。
