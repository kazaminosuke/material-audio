# Japanese singing boundary experiment: origins and rights

This is an **offline measurement tool**, not part of an installed Swiftify
build. It does not contain a checkpoint, songs, lyrics or reference labels.

* `model.rs` adapts the MFCC definition, state mapping, v2 checkpoint
  schema and two-pass scoring of [wavtechyukky/pyshiro at
  49851cd](https://github.com/wavtechyukky/pyshiro/tree/49851cd4701d300eaf310b274f7c3b3e594d3824)
  (`pyshiro/features.py`, `pyshiro/model.py`, `pyshiro/align.py`,
  `checkpoint/pyshiro-jp-v2_phonemap.json`). Credit: wavtechyukky and
  contributors, based on SHIRO/liblrhsmm by Kanru Hua. Changes by Swiftify
  contributors on 2026-12-13: Rust rather than Python, FFT reused from
  Swiftify, strict single-schema decoder, two rolling score rows,
  duration-free pass via sliding maximum and a band-limited second pass.
  [GNU GPL version 3](../../LICENSE), treated as GPL-3.0-only.
* The [checkpoint](https://github.com/wavtechyukky/pyshiro/blob/49851cd4701d300eaf310b274f7c3b3e594d3824/checkpoint/pyshiro-jp-v2.hsmm)
  is a separate input. The repository says GPLv3 but does not explicitly
  establish separate redistribution terms or training provenance for the
  custom v2 weights. Its v1 acknowledgements cannot be assumed to apply to
  v2. There is no automatic download, packaging, conversion or rehosting.
  The intunist model submodule and ENUNU table are not needed.
* [PJS v1.1](https://sites.google.com/site/shinnosuketakamichi/research-topics/pjs_corpus),
  Junya Koguchi and Shinnosuke Takamichi, and [manual v1
  relabels](https://github.com/UtaUtaUtau/pjs-manual-labels/tree/022d09bffeda9ca122d59a9e5ebfcedd98f5709a)
  by UtaUtaUtau are each CC BY-SA 4.0
  ([terms](https://creativecommons.org/licenses/by-sa/4.0/)). Audio is
  resampled to signed 16-bit mono 16 kHz for measurement. Only aggregate
  statistics should be published. Keep individual intervals, all dataset
  files and model weights outside the checkout.
