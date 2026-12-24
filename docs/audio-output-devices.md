# Native audio output devices

The standalone engine can enumerate CPAL output handles and open a chosen
one. `switch_output(None)` opens the current system default again. An active
track is reopened at the last estimated listening position, or at its
submitted position when the old backend lacks that estimate. A paused track
stays paused. Switching invalidates the old clock revision. Explicit mute
keeps the chosen volume and advances the media clock while emitting silence.

A backend can reject a second open of an exclusive device. For a healthy old
stream, the player retains its control state if opening the replacement fails
and resumes it if the new source cannot be prepared after pausing. When the
old device is disconnected the caller can retry with another output. The
underlying OS may still buffer old audio. The engine does not yet automatically
retry a failed device, persist a device choice, or expose these controls in Qt.

The Linux ALSA null-device test covers reopening a paused Opus track,
position and generation, and volume and mute preservation. Physical
WASAPI/ALSA/PipeWire device selection and disconnect timing are unverified.

## Qt desktop recovery

The Qt local file route also forwards CPAL stream and command failures to
the existing Qt recovery state. A lost sink does not report natural end of
track. The app waits for an explicit resume before rebuilding the output.
The standalone device selector is still separate from the Qt controls.

The local renderer gates PCM consumption on the paused and lost states.
Callbacks arriving while a pause command is still pending cannot consume
a fresh seek target. The regression test drives that callback edge directly.

## Experimental iPad speaker

For pairing and setup see the [receiver guide](../receiver/README.md).
This is a single, opt-in, Wi-Fi receiver, not a system audio device or a
system loopback. The Qt singleton only attaches when Spotify is inactive.
The PC's Rust output must remain available as the playback clock. By
default there is no listener, discovery, address enumeration for this
feature, saved invitation, background process, firewall change, or added
audio latency. Choosing a private IPv4 endpoint starts in **Both** mode.
**iPad** mutes PC after the tap, including on disconnect or core restart;
the queue continues advancing. **PC** ends pairing. A disconnected receiver
does not revoke a code; return to PC to revoke it.

### Why a native receiver?

- [Snapcast](https://github.com/snapcast/snapcast) supports FLAC, clocked
  clients and an [iPad client](https://apps.apple.com/jp/app/snapcast-client/id1552559653).
  It would add Snapserver, endpoint and certificate management. The
  [authenticated WSS setup](https://github.com/snapcast/snapcast/blob/develop/doc/configuration.md)
  requires client certificate provisioning; the iPad app's support for
  that workflow was not established. We did not test Snapcast hardware.
- A Safari/WebRTC page avoids a receiver install. Mandatory [WebRTC audio
  codecs](https://www.rfc-editor.org/rfc/rfc7874#section-3) do not guarantee
  lossless stereo. A PCM data channel would still need scheduling, authenticated
  signalling and playout. The cross-platform [GStreamer webrtcbin](https://gstreamer.freedesktop.org/documentation/webrtc/index.html)
  supplies transport pieces but adds a runtime. Neither approach establishes
  background or locked-screen behavior for this browser page.
- [SendspinKit](https://github.com/Sendspin/SendspinKit) supports paired-only
  Apple clients. The reviewed [Rust implementation](https://github.com/Sendspin/sendspin-rs)
  documents unpaired access and did not provide the needed paired sender.
  [SonoBus](https://sonobus.net/sonobus_userguide.html) documents unencrypted
  transport. No third-party audio protocol implementation was copied here.

### Timing, bounds and security

The Rust tap is post-DSP, post-crossfade and post-master-volume. The PC
callback adds a 160 ms presentation lead to the engine clock (also used by
lyrics) and delays local PCM by that much. Per-output gains are relative to
master volume. The iPad deadline is that same presentation timestamp plus
a user trim (±80 ms). No new SS01 fields or telemetry are required.

The native receiver uses the lowest RTT of eight authenticated samples for
the clock offset. The median-to-minimum RTT spread, PCM interarrival variation,
the current [I/O buffer duration](https://developer.apple.com/documentation/avfaudio/avaudiosession/iobufferduration)
and a near-empty render queue inform a bounded 24–96 ms scheduling reserve.
A reserve is a target, not extra time added to the media clock. A burst's
last packet must not increase the advance for the next burst: improvements
must persist for 300 ms. Audio route changes clear the playout estimator;
a new connection also clears the network samples. The route estimate is
the maximum, *not the sum*, of session, hardware and
[downstream pipeline latency](https://developer.apple.com/documentation/avfaudio/avaudionode/outputpresentationlatency).

The receiver samples the paired host time and [player frame position](https://developer.apple.com/documentation/avfaudio/avaudioplayernode/playertime%28fornodetime%3A%29)
roughly every 120 ms. Stale, backwards, wrong-rate and invalid observations
are ignored. Deadlines use total frames from the anchor rather than rounded
packet durations. For small realignments beyond an 18 ms tolerance, a fresh
playhead allows keeping the queue: schedule a frame-timed gap if early, or
skip a block if late. This can still be audible. The receiver does not
time-stretch or modify PCM. Large gaps and stale playheads may require a
restart. Sufficient latency on a wireless route can exceed all available
lead. The displayed residual is uncompensated reported latency, **not** a
microphone measurement, hardware guarantee or measured PC-to-iPad skew.
Hardware drift, asymmetric Wi-Fi delay and device latency remain possible.
This is not sample-locked across devices. Changing routes can cause a gap;
non-crossfaded tracks incur a fresh lead. Explicit stop/seek discards stale
blocks; normal end waits for the scheduled tail, not an acknowledgement from
a physical speaker. Audio already handed to hardware cannot be recalled.

Stereo float32 PCM is transported without lossy coding or sample quantization
(3.072 Mbit/s payload at 48 kHz). Device resampling and the player's own
effects can still change output. No socket operations or encryption run in
the callback. The fixed 48-block producer queue carries up to 512 frames
per block. A blocked peer loses blocks, not the PC clock. TCP stalls can
still be audible; after loss the receiver rejoins live, never from a backlog.

While a pairing is saved, the app also listens on the port after its own
(24864 by default) for what the iPad app asks of this PC: the YouTube Music
sign-in and lyric timing. A request is shown only once the iPad has proved
that it holds the invitation key, and nothing is given without an answer
here. It can be turned off in Settings; see [the iPad app](ipad-app.md).

A new pairing listens on the selected private IPv4 address and TCP 24863
by default. A validated 1024–65535 port preference survives restarts. No
audio listener opens at launch. A busy port fails without fallback. Resuming a
saved pairing explicitly requests its original endpoint, including older
ephemeral ports; pairing again issues a new random key. Only the port
preference goes into settings. Never forward this service through a router.
mDNS/Bonjour could simplify DHCP address changes, but unauthenticated
advertisements cannot identify the paired desktop. This version neither
broadcasts identifiers or credentials nor changes the firewall. The
wire format is specific to this paired app. A fresh random 128-bit invitation
is shown only on request. Both sides use fresh 16-byte nonces per connection.
The sender challenges with SS01 plus its nonce. A receiver proves the shared
key with HMAC-SHA256 over the ping label, challenge, client nonce and strictly
increasing clock sample. A separate audio label and both nonces derive an
AES-256-GCM key. Each clock, PCM or flush record is authenticated with an
implicit increasing sequence. The app accepts clock echoes only for outstanding
requests. The receiver has bounded retries; the server times out inactive
peers. There is no forward secrecy, device identity or external protocol
audit. Anyone with the invitation can act as a peer until it is revoked;
use only a trusted LAN. No filenames, lyrics, service credentials or listening
history go into the stream or the source archive.

### Install the iPad receiver

Use the [Japanese receiver setup guide](../receiver/README.md#sidestoreでインストール推奨)
to download the device IPA from GitHub Actions and sign it locally with SideStore.
The desktop release and its pairing protocol are unchanged; neither Playgrounds
nor an Xcode installation is required for the SideStore route.

### Reproduce the checks

Run these separately from other builds. The Rust tests only use synthetic
PCM and loopback networking; the Swift clock tests need Foundation but no
Apple-only framework.

```sh
(cd spotify-core && cargo test -j 1 --release --locked --no-default-features --features capi lan_speaker -- --test-threads=1)
swiftc -j 1 receiver/Clock.swift receiver/ClockTests.swift -o /tmp/swiftify-clock-tests
/tmp/swiftify-clock-tests
python3 receiver/package-source.py /tmp/Swiftify-iPad-source.zip
python3 -B receiver/test_package_ipa.py
```

The 48 kHz transport check compares two consecutive 12,000-frame stereo tones
against the original PCM on both routes. It uses synthetic callback times,
real render queues and a real encrypted loopback connection. The clock test
covers jitter, stalls, batch arrivals, route resets, expiry, frame rounding,
render drift and flush. See [the timing experiments](history/receiver-clock-2026-12-14.md).
Neither test exercises iPad hardware. A separate Apple SDK simulator build can check the Xcode
target's API usage; it cannot validate signing, Playgrounds import, Wi-Fi,
lock/background playback or acoustic synchronization.
