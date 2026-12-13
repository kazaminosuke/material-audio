#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Run only the local fixture queue. Do not expose the host's home, sound server,
# credentials or network to Swiftify. No recordings escape this private tmpfs.
set -euo pipefail
archive=
if [[ $# == 6 && $1 == --singing ]]; then
    [[ -f "$2" && ! -L "$2" ]] || exit 2
    archive=$(realpath -e -- "$2")
    shift 2
fi
if [[ $# != 4 ]]; then
    echo 'usage: check_lyricsqueue.sh [--singing TIFA_model.zip] bench_lyricsqueue swiftify-ai fixtures w2v-bert-lyrics.data' >&2
    exit 2
fi
bench=$(realpath "$1")
helper=$(realpath "$2")
fixtures=$(realpath "$3")
weight=$(realpath "$4")
[[ -x "$bench" && -x "$helper" && -f "$weight" ]]
bindings=()
if [[ -n "$archive" ]]; then
    worker="$(dirname "$helper")/swiftify-tifa"
    [[ -x "$worker" && -f "$worker" && ! -L "$worker" && ! -u "$worker" && ! -g "$worker" ]] || exit 2
    bindings+=(--ro-bind "$worker" /app/swiftify-tifa --ro-bind "$archive" /models/tifa-ja-st.zip)
fi
for i in 1 2 3; do
    for ext in wav lrc; do
        bindings+=(--ro-bind "$fixtures/$i.$ext" "/fixtures/$i.$ext")
    done
done
exec bwrap --unshare-all --die-with-parent --new-session \
    --ro-bind /usr /usr --ro-bind /etc/fonts /etc/fonts \
    --symlink usr/lib /lib --symlink usr/lib /lib64 --symlink usr/bin /bin \
    --dev /dev --proc /proc --size 536870912 --tmpfs /tmp \
    --dir /run --dir /home/qa --tmpfs /usr/share/dbus-1/services \
    --clearenv --setenv PATH /usr/bin --setenv HOME /home/qa --setenv LANG C.UTF-8 \
    --setenv XDG_RUNTIME_DIR /run/qa --setenv QT_QPA_PLATFORM offscreen \
    --setenv ALSA_CONFIG_PATH /tmp/asound.conf --setenv PULSE_SERVER unix:/run/qa/no-pulse \
    --setenv RAYON_NUM_THREADS 2 --setenv TOKIO_WORKER_THREADS 2 \
    --ro-bind "$bench" /app/bench_lyricsqueue --ro-bind "$helper" /app/swiftify-ai \
    --ro-bind "$weight" /models/w2v-bert-lyrics.data "${bindings[@]}" --chdir /tmp \
    sh -ec '
        umask 077
        mkdir /run/qa
        echo "qa:x:$(id -u):$(id -g)::/home/qa:/bin/sh" > /etc/passwd
        dbus-uuidgen --ensure=/etc/machine-id
        exec dbus-run-session -- python3 -I -u -
    ' <<'PY'
from array import array
from contextlib import contextmanager
from pathlib import Path
import subprocess as sp
import time
import wave

@contextmanager
def service(*args, output=sp.DEVNULL):
    proc = sp.Popen(args, stdout=output, stderr=sp.DEVNULL)
    try:
        yield proc
    finally:
        proc.terminate()
        try:
            proc.wait(3)
        except sp.TimeoutExpired:
            proc.kill()
            proc.wait()

Path("asound.conf").write_text(
    '</usr/share/alsa/alsa.conf>\npcm.!default { type pipewire playback_node "qa" }\n')
config = Path.home() / ".config/pipewire/pipewire.conf.d/qa.conf"
config.parent.mkdir(parents=True)
config.write_text("""context.objects = [
  { factory = adapter args = {
      factory.name = support.null-audio-sink node.name = qa
      media.class = Audio/Sink audio.position = [ FL FR ]
  } }
]""")
with service("pipewire"):
    for _ in range(100):
        if Path("/run/qa/pipewire-0").exists():
            break
        time.sleep(.05)
    else:
        raise SystemExit("No private PipeWire server")
    with service("wireplumber", "-p", "policy"):
        time.sleep(1)
        with Path("out.raw").open("wb") as output, service(
                "pw-record", "--target", "qa", "-P", "{ stream.capture.sink = true }",
                "--rate", "48000", "--format", "s16", "--channels", "2", "--raw", "-",
                output=output):
            args = ["/app/bench_lyricsqueue", "/fixtures", "/models"]
            singing = Path("/models/tifa-ja-st.zip").exists()
            if singing:
                args.append("--singing")
            with sp.Popen(args) as run:
                workers = set()
                while run.poll() is None:
                    if singing:
                        # Only descendants of this test process in the private
                        # PID namespace. A worker is reused inside one song.
                        for task in Path(f"/proc/{run.pid}/task").glob("*/children"):
                            try:
                                for helper in task.read_text().split():
                                    path = Path(f"/proc/{helper}/task/{helper}/children")
                                    for pid in path.read_text().split():
                                        if Path(f"/proc/{pid}/exe").readlink() == Path("/app/swiftify-tifa"):
                                            workers.add(pid)
                            except OSError:
                                pass  # processes can exit between snapshots
                    time.sleep(.04)
            if run.returncode not in (0, 1):
                raise SystemExit(run.returncode)
            if singing:
                print("Singing inference workers observed:", len(workers))
                if len(workers) != 3:
                    raise SystemExit("Expected one TIFA worker per fixture")
# Compare the interior of each expected playback interval against silence.
# This smoke test measures output, not timing accuracy or sample identity.
with Path("out.raw").open("rb") as recording:
    start = 0
    for i in range(1, 4):
        with wave.open(f"/fixtures/{i}.wav") as song:
            duration = song.getnframes() / song.getframerate()
        recording.seek(round((start + 1) * 48000) * 4)
        block = array('h', recording.read(round((duration - 2) * 48000) * 4))
        if not any(abs(sample) > 64 for sample in block):
            raise SystemExit(f"No audio during track {i}")
        print("Non-silent PCM in playback window", i)
        start += duration
raise SystemExit(run.returncode)
PY
