// SPDX-License-Identifier: GPL-3.0-or-later
// Lyric timing on the device itself: the PC helper's Japanese HuBERT and
// MMS paths (ai/src), linked into the core by its `lyric-timing` feature.
#ifndef SWIFTIFY_TIMING_H
#define SWIFTIFY_TIMING_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// The work on one song. It keeps the model and the dictionary between runs;
/// freeing it gives their memory back.
typedef struct SwiftifyTiming SwiftifyTiming;

SwiftifyTiming *swiftify_timing_new(void);

/// Listens to `count` samples of 16 kHz mono sound and blocks until done, so
/// call it off the main thread. `request` is JSON:
/// - Timing (default or `"job":"timing"`): `model` (a path), `modelId`
///   ("hubert-ja", also when left out, or "mms-300m"), `lines`, `known`
///   (each line's start in ms, or left out) and `threads`.
/// - Readings (`"job":"readings"`, `samples` may be NULL and `count` 0): `lines`.
/// - Spelling (`"job":"spelling"`, `samples` may be NULL and `count` 0): `lines`.
/// On success `*ok` is true and the answer is that of the helper's matching
/// job; otherwise it is the reason: "cancelled", "too-short", "too-long",
/// "no-words", "too-many-words" or one that starts with "model". Free it with
/// swiftify_string_free. `progress` is called on this thread with 0 to 1.
char *swiftify_timing_run(const SwiftifyTiming *timing, const char *request, const int16_t *samples, size_t count,
                          void (*progress)(void *context, float value), void *context, bool *ok);

/// Ends the run under way soon, and every later one at once. From any thread.
void swiftify_timing_cancel(const SwiftifyTiming *timing);

/// Not while something runs on it.
void swiftify_timing_free(SwiftifyTiming *timing);

#ifdef __cplusplus
}
#endif

#endif
