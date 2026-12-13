# Phonsa Japanese: isolated singing-alignment experiment

This is an **offline evaluation tool**, not a player dependency, model installer or transcription feature. It always requires existing lyrics (a Japanese kana score, or the same score plus its known phone sequence). There is no decoder in the converted graph. No audio, reference labels, weights, ONNX, downloaded source or model outputs belong in this repository.

## Provenance and scope

- **Hsuan-Yu Yeh**, [Phonsa Japanese weights via Lonian](https://huggingface.co/Lonian/Phonsa/tree/c7bde8ad89d011333fab8e6046f3dda43be535b9/Japanese_pretrained_model_Phonsa), [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Changes: FP32 numeric storages only, no decoder or training data, portable ONNX audio encoder + single-example phoneme alignment head. The Mandarin weights use a different inventory and are not interchangeable. No pitch/separation checkpoint is used.
- [YatingMusic/Phonsa](https://github.com/YatingMusic/Phonsa/tree/8c6abaa82a77a71738698bce745243121484654a), Copyright (c) 2026 Hsuan-Yu, Yeh, [MIT](LICENSE.reference). Adaptations dated 2026-12-13: fixed tensor layout, independently implemented graph and reference, vectorized constrained decoder, bounded local CV reading and measurement. The experiment does not import the upstream package or its transcriber. The local CV reader is not the official MeCab pipeline.
- Background: [Lee et al., MPEcho, 2026](https://arxiv.org/abs/2607.26698), [Phonsa demo](https://phonsa-research.github.io/phonsa-demo/), [Whisper encoder and features](https://github.com/openai/whisper). The reference is an independent execution of the published architecture with the release's tensor values, **not** a claim of bitwise agreement with the upstream CLI.

## Reproduce

In a disposable, offline environment use Python 3.14, NumPy 2.5.5 and ONNX 1.23.2. CPU inference also needs ONNX Runtime 1.32.0. Only the parity check uses PyTorch 2.15.0 and librosa 1.0.1. Keep scratch output outside the checkout; allow ~4.4 GB for the downloaded checkpoint and conversion and several GB free RAM. Use trusted local inputs and only the ONNX graph you generated. Do not supply another checkpoint, arbitrary ONNX graphs or Python model code.

1. Obtain `Japanese_pretrained_model_Phonsa/best_model.pt` at the pinned revision above separately. Required size: 3,072,764,407 bytes; SHA-256: `888f76e58ac8a1466f3969bf04b7c99e4d09feaf26bb5176a1e69103f07959dd`.
2. Prepare an offline [Swiftify boundary manifest](../benchmark_boundaries.py). The file is a JSON array of objects with `pcm` (sibling, 16 kHz mono signed 16-bit little-endian .s16), and `lines` (text, start_ms, end_ms). Optional `words` and `morae` contain UTF-16 at/length and start_ms/end_ms; optional `phones` use index/phone and start_ms/end_ms. Reference times are read **only** by the scorer. The default input is the kana text alone. `--oracle` explicitly supplies the sequence of known phones; report this separately.
3. Run from this directory, with `$LAB` pointing to your own scratch folder. Limit CPU concurrency externally; use one command at a time.

```sh
export OMP_NUM_THREADS=3 MKL_NUM_THREADS=3 OPENBLAS_NUM_THREADS=1 NUMBA_NUM_THREADS=1
python -B test_align.py
python -B convert.py "$LAB/best_model.pt" "$LAB/export"
python -B evaluate.py "$LAB/export/align.onnx" "$LAB/cases.json" 0
python -B evaluate.py "$LAB/export/align.onnx" "$LAB/phones.json" 0 --oracle
python -B parity.py "$LAB/best_model.pt" "$LAB/export/align.onnx" "$LAB/cases.json" 0
```

The converter hashes the checkpoint before opening the ZIP. Only exact numeric, stored FP32 tensor entries of the expected byte lengths are streamed (1 MiB buffer). It never deserializes pickle, a Python object, or a downloaded configuration. Keep `weights.bin` alongside `align.onnx`. An existing destination is not reused. The evaluator emits JSON Lines with session load time, then per-index coverage, errors, inference CPU/wall time, RTF and peak process RSS (KiB on Linux); it does not emit texts or absolute times. Reuse one session by specifying multiple case indices.

## Semantics and limits

- Inputs are normalized 16 kHz audio; 80-band log-mel features cover the full clip. The encoder sees non-overlapping 30 s padded blocks and returns 20 ms steps. A single global monotonic path spans all blocks. This does **not** recover context lost at a block seam.
- The released alignment layer passes tensors of shape `[1, frames, 1024]` to sequence-first attention. For exactly one example, the attention axis has length one. Thus the value projection survives, while positional codes from the 500-frame chunks (250 stride) can be averaged before the affine maps, but **not** after Mish. The reference uses actual unfused, overlapping four-head attention. A new upstream layout or multi-item batch invalidates this simplification.
- Reserved output 39 separates identical adjacent phones; output 40 gives silence (bias +1). Silence may intervene **between**, not inside, phone groups. Breath transcription and word-level postprocessing are not implemented. Forced paths are not confidence or an independent detection of singing. Deliberate exclusions include unsupported language/reading, impossible paths, >600 s or >32 million DP cells. These are local safety bounds, not Phonsa model limits.
- Never use PJS as held-out evidence: the published Japanese training list includes 001–075 and development includes 076–100. A separate labeler does not make the audio unseen. Use outside recordings and disclose whether a score, known phones or unmodified lyrics were supplied.
