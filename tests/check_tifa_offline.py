#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Check a Linux worker offline. A previously downloaded model is optional.

No network, downloads, songs, or user profile needed. Test-only libseccomp2
makes an attempted network operation fatal even in a linked library.
"""
import argparse
import ctypes
import hashlib
import json
import math
from pathlib import Path
import resource
import signal
import socket
import struct
import subprocess
import sys
import tempfile


def restrict_child():
    # Only called by subprocess in this single-threaded test. The filter is
    # inherited across exec and does not affect Swiftify, the shell or the OS.
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    lib = ctypes.CDLL("libseccomp.so.2")
    lib.seccomp_init.argtypes = [ctypes.c_uint32]
    lib.seccomp_init.restype = ctypes.c_void_p
    lib.seccomp_syscall_resolve_name.argtypes = [ctypes.c_char_p]
    lib.seccomp_rule_add.argtypes = [ctypes.c_void_p, ctypes.c_uint32, ctypes.c_int, ctypes.c_uint]
    lib.seccomp_load.argtypes = [ctypes.c_void_p]
    allow, kill_process = 0x7FFF0000, 0x80000000
    ctx = lib.seccomp_init(allow)
    if not ctx:
        raise RuntimeError("seccomp init")
    for name in (b"socket", b"connect", b"sendmsg", b"sendto", b"sendmmsg", b"io_uring_setup"):
        nr = lib.seccomp_syscall_resolve_name(name)
        if nr < 0 or lib.seccomp_rule_add(ctx, kill_process, nr, 0):
            raise RuntimeError("seccomp rule")
    if lib.seccomp_load(ctx):
        raise RuntimeError("seccomp load")


def handshake(peer, model):
    def read_exact(size):
        parts = bytearray()
        while len(parts) < size:
            chunk = peer.recv(size - len(parts))
            if not chunk:
                raise RuntimeError("early worker EOF")
            parts.extend(chunk)
        return parts

    peer.settimeout(55)
    peer.sendall(struct.pack("<II", 0x54494601, 1))
    with model.open("rb") as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest() != (
            "0081418f92cf4229bb77e3dcba36ea593c721c05f769701811d56a33e763ef15"
        ):
            raise ValueError("unexpected TIFA archive")
        stream.seek(0)
        while data := stream.read(65536):
            peer.sendall(data)
    assert struct.unpack("<I", read_exact(4))[0] == 0x54494601
    return read_exact


def run_clip(peer, read_exact, count, custom_phones=None):
    phones = custom_phones if custom_phones is not None else ["ja/a", "ja/i", "ja/u"][:count]
    labels = json.dumps(phones).encode()
    samples = 8000 * len(phones)
    step = 2 * math.pi * (210 + len(phones) * 50) / 16000
    pcm = struct.pack(f"<{samples}h", *(int(18000 * math.sin(step * t)) for t in range(samples)))
    peer.sendall(struct.pack("<II", len(labels), samples) + labels + pcm)
    assert struct.unpack("<I", read_exact(4))[0] == len(phones)
    previous = 0
    for _ in range(len(phones)):
        begin, end, confidence = struct.unpack("<IIf", read_exact(12))
        assert previous <= begin < end <= samples // 16 and -1.01 <= confidence <= 1.01
        previous = end


def exchange(peer, model):
    read_exact = handshake(peer, model)
    for count in (1, 2, 3):
        run_clip(peer, read_exact, count)
    # Verify mixed Japanese + CMUDict English phones under seccomp.
    run_clip(peer, read_exact, 4, ["ja/a", "en/hh", "en/ah", "en/l", "en/ow"])
    peer.sendall(struct.pack("<I", 0))


def check_bounded_exit(worker, model, options, extra_env):
    env = dict(options["env"])
    env.update(extra_env)
    bounded = dict(options, env=env)
    peer, child = socket.socketpair()
    with peer, child, subprocess.Popen([worker], stdin=child, stdout=child, **bounded) as proc:
        child.close()
        try:
            read_exact = handshake(peer, model)
            run_clip(peer, read_exact, 1)
            # Do not send the 0 sentinel: worker must exit cleanly on its own bound.
            assert proc.wait(timeout=5) == 0 and not proc.stderr.read()
        finally:
            if proc.poll() is None:
                proc.kill()


def check(worker, model, home):
    env = {"ORT_DISABLE_TELEMETRY": "1", "HOME": home}
    options = dict(cwd="/", env=env, preexec_fn=restrict_child, stderr=subprocess.PIPE)
    # Verify the test boundary itself. No destination is opened or supplied.
    control = subprocess.run([sys.executable, "-I", "-c", "import socket; socket.socket()"],
                             timeout=10, **options)
    assert control.returncode == -signal.SIGSYS, control.returncode
    for flag in ("--capabilities", "--self-test"):
        probe = subprocess.run([worker, flag], timeout=30, check=True, stdout=subprocess.PIPE, **options)
        assert probe.stdout.startswith(b"swiftify-tifa/1 cpu") and not probe.stderr
        print(probe.stdout.decode().strip())
    if model:
        # The real bridge uses read/write on an inherited local socketpair.
        peer, child = socket.socketpair()
        with peer, child, subprocess.Popen([worker], stdin=child, stdout=child, **options) as proc:
            child.close()
            try:
                exchange(peer, model)
                assert proc.wait(timeout=10) == 0 and not proc.stderr.read()
            finally:
                if proc.poll() is None:
                    proc.kill()
        check_bounded_exit(worker, model, options, {"SWIFTIFY_TIFA_IDLE_MS": "300"})
        check_bounded_exit(worker, model, options, {"SWIFTIFY_TIFA_MAX_RSS_MIB": "1"})
        print("Four synthetic clips (including mixed ja/en phones), eleven ordered intervals, plus idle/RSS bounded clean exits; not an alignment accuracy benchmark.")
    assert not list(Path(home).iterdir()), "worker persisted profile data"
    print("Offline filter control, worker termination and clean temporary profile: OK")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("worker", type=Path)
    parser.add_argument("--model", type=Path, help="existing pinned release archive, never downloaded here")
    args = parser.parse_args()
    if not __debug__:
        parser.error("assertions are required")
    with tempfile.TemporaryDirectory() as directory:
        check(args.worker.resolve(strict=True), args.model, directory)
