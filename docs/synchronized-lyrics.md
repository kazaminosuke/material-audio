# Synchronized lyrics

For a local recording, Swiftify first checks for lyrics kept with Lyrics Tools
for that file URL. It then looks in the same directory for an edited `.swiftify.ttml` sidecar, then a matching
`.lrc`, then a matching `.ttml`. For example, use `Track.lrc` alongside
`Track.flac`. Without any of those, lyrics among the file's own tags are used:
timed ones straight away, and plain ones when no other source has any.
The LRC parser accepts a UTF-8 BOM, multiple timestamps per
line and signed `[offset:]` metadata. Enhanced LRC and timed TTML can supply
word cues. Plain lyrics retain their untimed reading view.

Both lyric views let you scroll through the full text. Timed lyrics follow the
current line, pause following while you browse and resume after browsing or a seek.
Settings offers a karaoke sweep or whole-line highlighting. The sweep uses the
start and end of each timed glyph run and continues on the next wrapped row.
Cues with line timing remain highlighted by line. The local Qt path uses the native clock, including its
presentation estimate when the output backend can supply one. A lyric-line
seek uses the same timing correction as highlighting.

Timing corrections are saved per track in milliseconds. Positive values
display a lyric later. The controls adjust in 25 ms steps and reset the
current track to 0 ms. The track URI is hashed for storage. Moving a local
file to a different URI gives it a different correction. Tracks without a
per-track setting use the saved global delay.

Local timed-lyric edits are written to a separate `.swiftify.ttml` sidecar.
The original LRC or TTML file remains available alongside that sidecar. Regular
TTML resolves `begin`, `end` and `dur` relative to their parent, including clock,
frame and tick units. Apple Music's `itunes` profile and existing Swiftify edits
also support their authored absolute spans. A document with collapsed timings can
still be read as plain text. A backing vocal marked `ttm:role="x-bg"` is shown
in smaller type beneath its line and swept on its own word timing, without the
parentheses that only set it apart inside the line. When `ttm:agent` names
more than one singer, lines led by a singer other than the first declared
person are set from the far side; a `group` agent is never set apart. Edited
sidecars keep both. LyricsPlus word timing derived from Apple Music keeps its
backing vocals and duet singers the same way. Both views show ♪ for instrumental intros, breaks
and outros in timed lyrics, regardless of source. Where no end is given, Swiftify
estimates it from the words and the pace of the song. It does not add cues to
untimed lyrics or save inferred cues as part of an edit.

External lookups can read song and artist credits from music video titles and
creditless anime opening or ending titles. TV edits, live recordings and
covers need matching version metadata and a closely matching duration from
an external source for timed lyrics. Captions identified by the playing video's
ID keep their own timing. When the original work can be confirmed, its lyrics
may be shown under **Original version (unsynced)**.

Enabled sources enter the lookup in the configured order. Additional sources
start while the first requests are pending, and the lookup closes when further
results cannot improve the selected match. The playback cache evicts
least-recently used lyrics within an 8 MiB estimated storage budget.

Lyrics Tools, in the song's menu and beside the lyrics, can time lyrics to the
recording, translate them, show how they are read and correct their spelling.
### Preparing lyrics ahead

**Settings → Lyrics → Prepare lyrics** controls a lookahead of zero to three
distinct playable songs. The existing one-song external lookup is the default;
it still requires external sources to be enabled. The optional automatic timing
mode can prepare native YouTube Music and local lyrics without enabling external
sources. The local-file option and external provider list still apply. The
window follows shuffle and queue changes and stops on pause, single-track repeat,
an A–B loop or the configured last song of a sleep timer. Queued lookups
run one at a time. With automatic timing enabled, if playback has started
but the current lookup is still pending after 1.5 s, the queued songs may
proceed. The provisional current source is not aligned until it settles.
Provider replies use the normal lyrics cache. Changing the queue cancels obsolete work.

Automatic **model selection** is separate from automatic **preparation**.
When enabled it considers each song independently, including queued songs
and requests started by hand. If no installed model supports the lyrics,
duration and device, Swiftify leaves that song alone, does not fetch the audio
for inference and never downloads a model or substitutes the manual choice.
Other eligible songs can still be prepared. Returning to manual selection
restores the preferred model. Model and effective device are part of the cache
key; CPU-only models do not trigger GPU admission checks.

Automatic timing is off by default. It needs an installed timing model and may
fetch **additional audio** from YouTube Music. Inference runs locally and no
audio is saved. “Untimed only” leaves existing timings alone. “Also line timings”
allows corrections to line-synced text. “Also word timings” also corrects
lyrics timed by the word: each line moves by what was heard and its words move
with it, keeping their own spacing. Neither touches backing vocals, duets, lyrics of a different recording, saved edits or a
manually offset song. A candidate needs plausible time bounds, distinct
starts and acoustic support for at least three quarters of the lines. The source
times are not treated as the truth: the helper (`ai/src/gate.rs`) moves each
line by what was heard of it, through one of three paths. Most lines agree on
one offset (global), lines agree with their neighbours as when the source
drifts (local), or, when the source times have nothing to do with the song,
every line was heard clearly and in order (resync). A line found within 250 ms
of where it is expected stays there. A move over 1.5 s needs a clearly heard
line and at most a quarter of the lines may make one. Lines pressed together, a
step between parts of the song (another version), faint singing and lines out
of order are refused. These are rejection rules, not an accuracy guarantee;
the thresholds come from a simulation (`experiments/session-2026-12-14/gate`),
not from measurements on real audio. While the automatic task runs, or if it
cannot safely apply a result, the source lyrics remain visible without a message.
Accepted results appear automatically for playback; they do not overwrite lyrics
on disk. Changing the per-song delay manually restores the original lyrics
and saves the delay; resetting it lets automatic timing reuse the cached
result. Only an explicitly requested manual correction offers **Keep** and
**Discard**.

With **Also line timings** and a lookahead of **2**, there is no need to
press the manual timing button. **Automatic timing status** in Settings → Lyrics
or Settings → AI lists the current song and the next two eligible songs. It
distinguishes waiting, fetching lyrics or audio, AI alignment, ready, shown,
and the reason for a skip or failure. A prepared result is used as soon as playback and the matching source are
ready, without another model request. Completed results survive song changes
in the running app. A running inference that remains
ahead can bridge the brief player transition (at most one second without a
confirmed window); source, model, device and duration are checked again.
Other unfinished work is cancelled.

One background alignment runs at a time. The current song and interactive
requests come first. Up to twelve **successful** results are reused in memory
by song, source content, selected model and device, subject to checks against
the actual playback duration. Rejections and failures are tracked separately
for the active window. A recognizable temporary YouTube Music network or 5xx
failure fetching lyrics or audio, or an unexpectedly stopped helper,
allows one delayed retry. Other eligible songs can proceed first. A refusal,
rate limit or low-confidence result does not trigger an automatic retry.
An unresponsive audio request (90 s) or model (120 s without progress)
yields the slot and shares the same one-retry budget. No automatic edit is persisted.

On Linux, high one-minute load or less than 4 GiB of available
RAM delays inference. On GPUs exposing DRM utilization or VRAM counters,
75% utilization or less than 2 GiB free VRAM does the same. Drivers without
these counters use the host limits and single-job cap only. Admission is checked
before reading audio, not continuously during inference.

#### Offline end-to-end check (Linux)

Build the optional `bench_lyricsqueue` target with tests enabled. Supply a
private directory of three licensed clips (`1.wav`, `2.wav`, `3.wav`, mono
16 kHz PCM16 WAV with a 44-byte header) with matching line-only `.lrc` files.
Use clips longer than two seconds, with non-silent interiors. Allow the first
clip enough time for three inferences. Use known lyrics with a small deliberate
line offset, e.g. +350 ms, so that a correction is expected. Do not commit
the fixtures. Use the matching w2v-BERT lyrics weights and helper:

```sh
bash tests/check_lyricsqueue.sh BUILD/tests/bench_lyricsqueue /path/to/swiftify-ai \
    /path/to/fixtures /path/to/w2v-bert-lyrics.data
```

For the optional Japanese singing test, use three Japanese fixtures, keep
the trusted worker next to the helper and provide a separately obtained
[model archive](tifa-singing.md) under its non-commercial terms:

```sh
bash tests/check_lyricsqueue.sh --singing /path/to/TIFA_model.zip \
    BUILD/tests/bench_lyricsqueue /path/to/swiftify-ai /path/to/fixtures /path/to/w2v-bert-lyrics.data
```

This also checks the runtime handshake, archive digest, per-song routing,
three actual worker processes and absence of failed or retried attempts.
It does not prove every proposed row was accepted: use the paired benchmark
for line, word and matching boundary accuracy.

The runner needs Bubblewrap, Python, D-Bus, PipeWire, WirePlumber (policy
profile), pw-record and the ALSA PipeWire plugin. It uses a private home,
network namespace, sound server and null sink. It requires two previews
prepared ahead, three previews shown over unmodified line-only sources, three
inferences total, and non-silent output in each playback window. It fails if
either queued preview is absent at the first sample past 100 ms of playback.
This checks the native playback, helper and preview path, not live services,
audio device fidelity, or alignment accuracy. The companion AI tests cover
streaming responses, transient failures and a switch during audio retrieval
using test doubles.

See [AI features](ai-features.md).

The search page also looks through the lyrics kept on the computer, and plays
a song from the line that was found. What it looks through is gathered when
something is searched for, without asking any service.

When checking synchronization, cover pause, seek in both directions, tempo
changes and audio-device recovery. The [CachyOS trial guide](cachyos-trial.md)
lists the hardware checks.
