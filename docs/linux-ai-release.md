# Linux 配布版の AI 実行環境

**AI のビルド設定、実行時に見つかるデバイス、実際に演算したデバイスは別の情報。**
描画に Vulkan を使えても、歌詞同期が GPU で動くとは限らない。

## 何を同梱するか

| 経路 | Linux x86_64 の配布構成 |
| --- | --- |
| w2v-BERT・翻訳 | `swiftify-ai`。Rust の [llama-cpp-2](https://docs.rs/llama-cpp-2/0.1.161/) と [llama-cpp-sys-2](https://docs.rs/llama-cpp-sys-2/0.1.161/) は 0.1.161。後者が含む ggml 0.26.0 の CPU・Vulkan をビルド。システムの llama.cpp には依存しない。 |
| Japanese HuBERT・MMS | 同じヘルパー内の [RTen](https://docs.rs/rten/0.28.0/) と rten-tensor 0.28.0。CPU。 |
| TIFA 1.0-ST | 初段は w2v-BERT。境界補正は別プロセス `swiftify-tifa` の [ONNX Runtime 1.32.0](https://github.com/microsoft/onnxruntime/releases/tag/v1.32.0) CPU 版。CUDA、cuDNN、TensorRT は同梱しない。 |

26/12/14 の調査時点で Rust の上記 4 クレートはそれぞれの安定版と一致した。
別配布の llama.cpp のリリース番号を Rust バインディングの番号と比較したものではない。
[CPU バックエンドの比較](history/hubert-runtimes-2026-12-14.md)も参照。

- [Linux ビルド](../tools/build-linux-tarball.sh)は Spotify の有無に関係なく AI、Vulkan、TIFA を必須にする。通常の CMake は依存関係がそろわない環境向けの構成も維持する。
- 配布版のビルド基準は **Ubuntu 24.04、Qt 6.12.1、Clang 18、GCC 12 の標準ライブラリ**。Ubuntu 22.04 の標準リポジトリには glslc がなく、FFmpeg 4.4 は必要な API を備えない。旧環境での配布バイナリーの互換性は保証しない。実際の要求 GLIBC シンボルとホスト依存ライブラリは同梱の `share/licenses/swiftify/runtime-dependencies.txt` または配布の `*.dependencies.txt` で確認する。
- `libvulkan.so.1` はホスト側のローダー。**CPU だけで使う場合も配布版では必要**。Vulkan デバイスや NVIDIA GPU 自体は必須ではない。GPU 用 ICD は各環境のドライバーを使い、パッケージでは置き換えない。
- [CPU SDK](https://github.com/microsoft/onnxruntime/releases/download/v1.32.0/onnxruntime-linux-x64-1.32.0.tgz) の SHA-256 は `bb169b7e374731730d2ae406fb39de7be4b315f413a9132efe896261c31bb503`。TIFA 用ライブラリは `lib/swiftify/tifa-runtime/` に分離し、Qt は配布版のものを共有する。実行時に `LD_LIBRARY_PATH` や Python は不要。SDK の MIT ライセンス、第三者表記、プライバシー文書を収録する。
- [ORT 公式ビルドの 1DS](https://github.com/microsoft/onnxruntime/blob/v1.32.0/docs/Privacy.md) は初期化前に `ORT_DISABLE_TELEMETRY=1` で無効にする。Rust の起動処理と Qt の機能確認の両方で子プロセスにだけ設定し、直接実行時にもワーカー内で初期化前に設定する。ユーザーや OS の環境変数は変更しない。
- [TIFA の重みと利用条件](tifa-singing.md)は SDK とは別。非商用の重みをアプリや CI に同梱せず、利用者が条件を確認して個別に取得する。

## 展開後の検証

以下はリポジトリ直下で実行する。展開先は自分が所有するディレクトリを指定する。

```bash
root=/path/to/extracted/swiftify-0.26.2-linux-x86_64-local
bash tools/linux-ai-runtime.sh verify "$root"
printf '%s\n' '{"id":1,"job":"about"}' | "$root/lib/swiftify/swiftify-ai"
```

最初の検査では実行権限、モデル非同梱、ELF 依存先、TIFA のプロトコル、
実際の ORT 演算とリサンプリング、Vulkan ICD がない状態での CPU 演算を確認する。
`about` の GPU 一覧だけでは推論速度や精度は分からない。

```bash
# 利用可能なハードウェアの Vulkan0 を明示して加算グラフを実行。CPU への代替なし。
"$root/lib/swiftify/swiftify-ai" --probe-vulkan

# CI 相当。Mesa lavapipe がある検証環境でのみ使用する。
icd=(/usr/share/vulkan/icd.d/lvp_icd*.json)
bash tools/linux-ai-runtime.sh verify "$root" "${icd[0]}"
```

後者は検査用プロセスだけにソフトウェア ICD を指定する。通常再生で
llvmpipe を物理 GPU として扱わない。どちらも 32 要素の加算グラフであり、
モデルの全演算が GPU に載った証明や実曲の速度・精度評価ではない。

```bash
# テスト専用: Linux、libseccomp.so.2、Python 3.11 以上
python3 -I -B tests/check_tifa_offline.py "$root/lib/swiftify/swiftify-tifa"
# 既に取得済みの所定のアーカイブがある場合のみ
python3 -I -B tests/check_tifa_offline.py "$root/lib/swiftify/swiftify-tifa" \
    --model /path/to/TIFA_model.zip
```

この検査はテスト用の子プロセスでネットワーク用システムコールを禁止し、
対照としてソケット作成の試行が停止されることを確かめる。モデル指定時は、
継承したローカルソケットを介して検証済みアーカイブと 3 種類のテスト信号を渡し、
音素境界の個数、順序、範囲を調べる。実曲での同期精度を評価するものではない。
CI ではモデルを渡さず、重みを必要としない演算とプロトコルだけを調べる。
