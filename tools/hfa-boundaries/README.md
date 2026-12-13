# HubertFA 歌唱境界の測定（オフライン・開発者向け）

[wolfgitpr/HubertFA v0.0.7](https://github.com/wolfgitpr/HubertFA/releases/tag/v0.0.7) の歌唱用 ONNX と、Swiftify 側で独自に実装した C++20 の探索を組み合わせる。アプリの Japanese HuBERT v4、SingAlign、上流の Python 探索器とは別。文字起こし・自動ダウンロード・アカウントへのアクセスはしない。Swiftify 本体とモデル配布一覧に追加しない。

[上流コード](https://github.com/wolfgitpr/HubertFA/blob/v0.0.7/LICENSE)は Apache-2.0。[推論の案内](https://github.com/wolfgitpr/HubertFA/blob/v0.0.7/README.MD)と歌唱用モデルの公開は確認したが、配布 ZIP 内には重み単独の使用・改変・再配布条件がない。コードと重みを同じ条件とみなさない。利用者自身が用途・条件を確かめたローカルの検証用ファイルに限る。再配布は行わない。

## 再現手順

Linux、Qt 6 Core、CMake、pkg-config、libonnxruntime が必要。上の配布ページから `1218_hfa_model_new_dict.zip` をリポジトリ外の新しい非公開作業ディレクトリに保存する。ZIP の SHA-256 は GitHub API の公開値。展開後の 2 ファイルは読み込んだバイト列を C++ 側でもサイズと SHA-256 で検証する。

```sh
# Swiftify のルートで、LAB は絶対パス
LAB=/path/to/private-directory
(
    set -eu
    umask 077
    cd "$LAB"
    echo '48bd6dbcc293e47cc6cbcc556baf575e3d91d61d0ac88ddeccd6098f8f346fa2  1218_hfa_model_new_dict.zip' | sha256sum -c
    unzip -p 1218_hfa_model_new_dict.zip 1218_hfa_model_new_dict/model.onnx > hfa.onnx
    unzip -p 1218_hfa_model_new_dict.zip 1218_hfa_model_new_dict/vocab.json > hfa-vocab.json
)
cmake -S tools/hfa-boundaries -B "$LAB/build" -DCMAKE_BUILD_TYPE=Release
cmake --build "$LAB/build" --parallel 1
ctest --test-dir "$LAB/build" --output-on-failure
(cd tools/hfa-boundaries && python3 -B -m unittest test_evaluate)
```

`hfa-boundaries [--repeat] MODEL_DIRECTORY` は標準入力で、1 行の JSON（改行込み 32 KiB 以下）、続いて **44.1 kHz、モノラル、S16LE** の PCM と EOF を受け取る。例：`{"samples":44100,"phones":["ja/k","ja/a"]}`。時刻・正解ラベル・パスは受け取らない。日本語・英語の既知の非休止音素のみ。音声長 0.1～300 秒、1～2,048 音素、1 音素あたり 10 ms 以上が必要。これらはこの実験器のメモリー・時間制約で、モデルの上限ではない。未対応の音素や無音、余分・不足のある音声は失敗とする。

- CPU 3 スレッド、逐次実行。波形を 12 秒ずつ区切り、左右に最長 2 秒の文脈を加えて推論。中央の音素・境界ロジットを 10 ms 間隔の曲全体の時系列に戻す。最後の 1 ms 以上の端数はゼロで補い、1 ms 未満の端数は切り捨てる。
- 指定音素の順序を固定し、前後・音素間の無音だけを省略可能にする。各フレームで現在のクラスのロジット、状態遷移時に境界ロジットを足して、曲を通じて合計が最大になる経路を選ぶ。音素の途中にタイル端が来ても、そこで強制的に切らない。音声と歌詞が異なっても経路は成立し得る。推定された経路は確信度や精度の証明ではない。
- 出力 `spans` は各入力音素に 1 組の [開始, 終了]（ms）。`cold_s` は入力の読み込み、照合、モデルのロード、推論、探索まで。プロセス生成や終了処理は除外。CPU 時間は `cpu_s`、子の最大 RSS は `peak_kib`。オプション `--repeat` は同じセッションで再推論し、全境界が一致したときのみ `warm_s` を返す。

### 歌詞テキストからの比較

Python 3.11 以上、ffmpeg、bubblewrap と [TIFA 比較用の辞書 ZIP 2 点](../tifa-boundaries/README.md) を使用。辞書・素材はそれぞれ別条件。TIFA の重みは読み込まない。

```sh
python3 -IB tools/hfa-boundaries/evaluate.py "$LAB" "$LAB/build/hfa-boundaries" \
    /path/to/tifa-dictionaries /path/to/manifest.json --repeat
```

マニフェストは `[{"pcm":"a.s16","lines":[{"text":"か"}]}]`。同じディレクトリの 16 kHz モノラル S16LE と各行の文字列のみを使用する。辞書を引く単位は 1 行（各 512 音素まで）、探索は曲全体。平仮名と既知英単語を受け付け、未知の読みを黙って飛ばさない。ネットワーク、個人ホーム、GPU のない隔離環境で推論する。出力は元の UTF-16 位置による行・語・モーラと測定値で、歌詞やファイル名を含まない。推定時刻も公開せず、集計のみを報告する。推論器が返す所要時間には辞書変換・再サンプリングは含まない。
