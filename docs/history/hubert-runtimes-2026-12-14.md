# Japanese HuBERT Q4: RTen と ONNX Runtime の予備比較（26/12/14）

**今の既定 RTen を維持する。** この短い比較で ORT の暖機後は少し速かったが、プロセス最大RSSは2.5倍以上。時間境界の精度が良くなった根拠はない。

| 2スレッド、Linux VM | 読込の中央値 | 初回推論の中央値 | 暖機後推論の中央値 | 最大RSSの中央値 |
|---|---:|---:|---:|---:|
| RTen 0.28.0（CPU、Rust Release） | 0.120 s | 1.073 s | 1.141 s | 214.6 MiB |
| ONNX Runtime 1.32.0（CPU EP、Python） | 0.331 s | 1.275 s | 0.991 s | 539.3 MiB |

同じ [Japanese HuBERT v4 Q4](https://huggingface.co/air-air/japanese-hubert-base-phoneme-ctc-v4-ONNX/tree/a36617c5fbf7cfde02caa067716961c03cf4d87e) を使用。SHA-256 は 0151f5bd899a86aab0d34c06dba74689e60a95e6dce0a6642b6c005b74aef630。[名古屋工業大学・HTS Working Groupの歌唱DB](https://hts.sp.nitech.ac.jp/) NIT SONG070 F001 003（CC BY 3.0）の冒頭10秒を48 kHzからSciPyのポリフェーズで16 kHzへ変換し、丸めたS16LEを使用。PCM SHA-256 は 856f7bba39473e0beb970f58c76f08dcea0d30541d1a6ea71b69085f24f49234。音声・重み・推論出力はこのリポジトリに含めない。

- いずれも PCM を 32768 で割った FP32 の [1,160000] を入力し、logits を [1,499,48] で取得。attention_mask がある場合は各実装の期待型で1を埋める。RTen は製品と同じ ModelOptions / RunOptions + 2スレッド、ORTはCPUExecutionProvider単独・intra=2・inter=1。各3プロセスを交互に測定し、各5回のうち最初と残り4回を分けた。読込はモデルバイト読込とセッション作成、推論はコンテキスト中のモデル実行のみ。ディスクキャッシュは消去していない。
- 音素のフレーム別 argmax は499/499一致、logits の平均絶対差 0.000045、最大 0.000823。これは同一モデルの実行結果の一致度で、歌詞・音素境界の精度評価ではない。1区間だけで、VMの共有負荷やPythonランタイムのRSSも含まれる。実曲全体・別歌声・GPUの性能に一般化しない。

## GPUバックエンド選定

- 既存の w2v-BERT は llama-cpp-sys-2 0.1.161 の ggml graph。Linux配布の最初の目標は汎用Vulkanを欠落なく届けること。過去のRTX 4060検証では初段のみVulkan、TIFAの補正はCPU。今回のVMには独立GPUがなく、ソフトウェアVulkanと実機は別。
- HuBERT・MMS の RTen と TIFA の ONNX Runtime worker は別経路。ONNX Runtime CUDAは [公式CUDA EP](https://onnxruntime.ai/docs/execution-providers/CUDA-ExecutionProvider.html)の対応CUDA/cuDNNが必要。ONNX Runtimeは [ノード単位の割当](https://onnxruntime.ai/docs/execution-providers/index.html)をするため、「CUDAが選べた」だけでは全処理がGPUとはいえない。特に量子化ONNXは実際のノード配置・転送時間・出力を確認してから別途採否を決める。
- 実機GPU上のONNX Runtime CUDA/TensorRT、移植したggmlグラフ、一般CPU向けRTenの差は今回実測していない。TIFAが動くためだけにCUDA依存を追加したり、HuBERT/MMSのCPU代替を除いたりしない。
