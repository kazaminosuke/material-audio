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
an A–B loop or the configured last song of a sleep timer. Lookups run one at a
time after the current source has settled. Provider replies use the normal
lyrics cache. Changing the queue cancels obsolete work.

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
allows anchored corrections to line-synced text, but not existing word cues,
backing vocals, duets, lyrics of a different recording, saved edits or a
manually offset current song. A candidate needs plausible time bounds, distinct
starts and acoustic support for at least three quarters of the lines; corrections
also need agreement with the source times. These are conservative rejection
rules, not an accuracy guarantee. The result is only a preview: **Keep** saves
it; **Discard** restores the source and does not reapply it in this play.

One background job runs at a time. The current song and interactive requests
come first. Up to twelve results, including rejected attempts, are reused in
memory by song, source content and selected model. There is no persistent
automatic edit. On Linux, high one-minute load or less than 4 GiB of available
RAM delays inference. On GPUs exposing DRM utilization or VRAM counters,
75% utilization or less than 2 GiB free VRAM does the same. Drivers without
these counters use the host limits and single-job cap only. Admission is checked
before reading audio, not continuously during inference.

See [AI features](ai-features.md).

The search page also looks through the lyrics kept on the computer, and plays
a song from the line that was found. What it looks through is gathered when
something is searched for, without asking any service.

When checking synchronization, cover pause, seek in both directions, tempo
changes and audio-device recovery. The [CachyOS trial guide](cachyos-trial.md)
lists the hardware checks.
