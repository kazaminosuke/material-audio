// SPDX-License-Identifier: GPL-3.0-or-later

//! Private Linux bridge to the optional ONNX worker. Models and audio are
//! sent as data, never as executable paths, arguments or environment.
//!
//! `Pool` keeps at most one validated worker warm across sequential songs and
//! confirmation passes, bounded by an idle timeout, a resident-memory ceiling,
//! archive/thread identity validation, and one-shot crash recovery.
use super::Span;
use std::{
    fs::{self, File},
    io::{self, Read, Write},
    net::Shutdown,
    os::{
        fd::OwnedFd,
        unix::{
            fs::{MetadataExt, OpenOptionsExt},
            net::UnixStream,
            process::CommandExt,
        },
    },
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    thread,
    time::{Duration, Instant, SystemTime},
};

const ARCHIVE: u64 = 146_909_691;
const VERSION: u32 = 0x5449_4601;
const DEADLINE: Duration = Duration::from_secs(55);
const DEFAULT_IDLE: Duration = Duration::from_secs(45);
const DEFAULT_MAX_RSS_BYTES: u64 = 1400 * 1024 * 1024;
const GRACEFUL_EXIT_WAIT: Duration = Duration::from_millis(200);

fn invalid() -> io::Error {
    io::ErrorKind::InvalidData.into()
}

fn sibling(helper: &Path) -> io::Result<PathBuf> {
    let parent = helper.parent().ok_or_else(invalid)?;
    let path = parent.join("swiftify-tifa");
    let executable = fs::symlink_metadata(&path)?;
    let directory = fs::symlink_metadata(parent)?;
    let owner = helper.metadata()?.uid();
    if executable.uid() != owner
        || directory.uid() != owner
        || !directory.is_dir()
        || !executable.is_file()
        || executable.mode() & 0o6022 != 0
        || executable.mode() & 0o100 == 0
        || directory.mode() & 0o022 != 0
        || path.canonicalize()? != path
    {
        return Err(invalid());
    }
    Ok(path)
}

fn process_rss_bytes(pid: u32) -> Option<u64> {
    let statm = fs::read_to_string(format!("/proc/{pid}/statm")).ok()?;
    let resident_pages: u64 = statm.split_whitespace().nth(1)?.parse().ok()?;
    // SAFETY: sysconf(_SC_PAGESIZE) is a thread-safe POSIX query.
    let page_size = u64::try_from(unsafe { libc::sysconf(libc::_SC_PAGESIZE) }).ok()?;
    resident_pages.checked_mul(page_size)
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct ArchiveKey {
    path: PathBuf,
    size: u64,
    modified: Option<SystemTime>,
    dev: u64,
    ino: u64,
    threads: usize,
}

fn open_archive(archive: &Path, threads: usize) -> io::Result<(File, ArchiveKey)> {
    // Validate the opened descriptor itself. No symlink following or
    // indefinitely blocking on a substituted FIFO between checks.
    let model = File::options()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(archive)?;
    let info = model.metadata()?;
    if !info.is_file() || info.len() != ARCHIVE {
        return Err(invalid());
    }
    let key = ArchiveKey {
        path: archive.to_path_buf(),
        size: info.len(),
        modified: info.modified().ok(),
        dev: info.dev(),
        ino: info.ino(),
        threads: threads.clamp(1, 3),
    };
    Ok((model, key))
}

struct Worker {
    process: Child,
    channel: UnixStream,
    reaped: bool,
}

impl Worker {
    fn new_from_file(model: File, threads: usize) -> io::Result<Self> {
        let command = sibling(&std::env::current_exe()?.canonicalize()?)?;
        let (channel, peer) = UnixStream::pair()?;
        channel.set_read_timeout(Some(DEADLINE))?;
        channel.set_write_timeout(Some(DEADLINE))?;
        let mut cmd = Command::new(command);
        cmd.env_clear()
            // Set before exec: disabling ORT events after initialization is too late.
            .env("ORT_DISABLE_TELEMETRY", "1")
            .current_dir("/")
            .stdin(Stdio::from(OwnedFd::from(peer.try_clone()?)))
            .stdout(Stdio::from(OwnedFd::from(peer)))
            .stderr(Stdio::null());
        let parent = std::process::id();
        // SAFETY: only Linux syscalls before exec. If the helper was killed
        // between fork and prctl, abort before opening the runtime.
        unsafe {
            cmd.pre_exec(move || {
                if libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGKILL) != 0
                    || libc::getppid() as u32 != parent
                {
                    return Err(io::Error::from_raw_os_error(libc::EPIPE));
                }
                Ok(())
            });
        }
        let process = cmd.spawn()?;
        drop(cmd);
        let mut worker = Self {
            process,
            channel,
            reaped: false,
        };
        worker.send(VERSION)?;
        worker.send(threads.clamp(1, 3) as u32)?;
        if io::copy(&mut model.take(ARCHIVE), &mut worker.channel)? != ARCHIVE
            || worker.read()? != VERSION
        {
            return Err(invalid());
        }
        Ok(worker)
    }

    fn exited(&mut self) -> bool {
        if self.reaped {
            return true;
        }
        match self.process.try_wait() {
            Ok(Some(_)) => {
                self.reaped = true;
                true
            }
            Ok(None) => false,
            Err(_) => true,
        }
    }

    fn rss_bytes(&self) -> Option<u64> {
        process_rss_bytes(self.process.id())
    }

    fn shutdown(mut self) {
        if self.exited() {
            return;
        }
        let _ = self.channel.set_write_timeout(Some(GRACEFUL_EXIT_WAIT));
        let _ = self.send(0);
        let _ = self.channel.shutdown(Shutdown::Write);
        let deadline = Instant::now() + GRACEFUL_EXIT_WAIT;
        while Instant::now() < deadline {
            if self.exited() {
                return;
            }
            thread::sleep(Duration::from_millis(10));
        }
        let _ = self.process.kill();
        let _ = self.process.wait();
        self.reaped = true;
    }

    fn send(&mut self, n: u32) -> io::Result<()> {
        self.channel.write_all(&n.to_le_bytes())
    }

    fn read(&mut self) -> io::Result<u32> {
        let mut bytes = [0; 4];
        self.channel.read_exact(&mut bytes)?;
        Ok(u32::from_le_bytes(bytes))
    }

    fn infer(&mut self, audio: &[i16], phones: &[&str]) -> io::Result<Vec<Span>> {
        let names = serde_json::to_vec(phones)?;
        if names.len() > 16384
            || !(1..=512).contains(&phones.len())
            || !(1600..=480_000).contains(&audio.len())
            || audio.len() < phones.len() * 160
        {
            return Err(invalid());
        }
        self.send(names.len() as u32)?;
        self.send(audio.len() as u32)?;
        self.channel.write_all(&names)?;
        let mut buf = [0u8; 32 * 1024];
        for chunk in audio.chunks(buf.len() / 2) {
            for (dst, &sample) in buf.as_chunks_mut::<2>().0.iter_mut().zip(chunk) {
                *dst = sample.to_le_bytes();
            }
            self.channel.write_all(&buf[..chunk.len() * 2])?;
        }
        if self.read()? as usize != phones.len() {
            return Err(invalid());
        }
        let mut end = 0;
        let mut spans = Vec::with_capacity(phones.len());
        for _ in phones {
            let span = Span {
                start: self.read()?,
                end: self.read()?,
                mean: f32::from_bits(self.read()?),
            };
            if span.start < end
                || span.start >= span.end
                || span.end as usize > audio.len() / 16
                || !(-1.01..=1.01).contains(&span.mean)
            {
                return Err(invalid());
            }
            end = span.end;
            spans.push(span);
        }
        Ok(spans)
    }
}

impl Drop for Worker {
    fn drop(&mut self) {
        if self.reaped {
            return;
        }
        // Includes malformed frames, worker timeouts and a failed handshake.
        let _ = self.process.kill();
        let _ = self.process.wait();
        self.reaped = true;
    }
}

struct Cached {
    worker: Worker,
    key: ArchiveKey,
    last_used: Instant,
}

/// Keeps at most one validated `swiftify-tifa` child process warm across songs.
pub struct Pool {
    cached: Option<Cached>,
    max_idle: Duration,
    max_rss_bytes: u64,
    spawns: u64,
}

impl Default for Pool {
    fn default() -> Self {
        Self {
            cached: None,
            max_idle: DEFAULT_IDLE,
            max_rss_bytes: DEFAULT_MAX_RSS_BYTES,
            spawns: 0,
        }
    }
}

impl Drop for Pool {
    fn drop(&mut self) {
        self.clear();
    }
}

impl Pool {
    pub fn spawns(&self) -> u64 {
        self.spawns
    }

    pub fn clear(&mut self) {
        if let Some(cached) = self.cached.take() {
            cached.worker.shutdown();
        }
    }

    pub fn reap_if_stale(&mut self) {
        let stale = match self.cached.as_mut() {
            Some(cached) => {
                cached.worker.exited()
                    || cached.last_used.elapsed() >= self.max_idle
                    || cached
                        .worker
                        .rss_bytes()
                        .is_some_and(|rss| rss > self.max_rss_bytes)
            }
            None => false,
        };
        if stale {
            self.clear();
        }
    }

    pub fn finish_song(&mut self) {
        if let Some(cached) = self.cached.as_mut() {
            cached.last_used = Instant::now();
        }
        self.reap_if_stale();
    }

    pub(super) fn infer(
        &mut self,
        archive: &Path,
        threads: usize,
        audio: &[i16],
        phones: &[&str],
    ) -> io::Result<Vec<Span>> {
        let (model, key) = open_archive(archive, threads)?;
        let spawn_threads = key.threads;
        self.infer_with(key, audio, phones, move || {
            Worker::new_from_file(model, spawn_threads)
        })
    }

    fn infer_with<F>(
        &mut self,
        key: ArchiveKey,
        audio: &[i16],
        phones: &[&str],
        spawn: F,
    ) -> io::Result<Vec<Span>>
    where
        F: FnOnce() -> io::Result<Worker>,
    {
        self.reap_if_stale();
        if self.cached.as_ref().is_some_and(|cached| cached.key != key) {
            self.clear();
        }
        if let Some(cached) = self.cached.as_mut() {
            if let Ok(spans) = cached.worker.infer(audio, phones) {
                cached.last_used = Instant::now();
                return Ok(spans);
            }
            // Broken pipe, abnormal exit, or post-reply RSS retirement:
            // drop the dead worker and attempt exactly one fresh respawn.
            self.cached = None;
        }
        let mut worker = spawn()?;
        self.spawns += 1;
        let spans = worker.infer(audio, phones)?;
        self.cached = Some(Cached {
            worker,
            key,
            last_used: Instant::now(),
        });
        Ok(spans)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::{PermissionsExt, symlink};

    const MOCK_WORKER: &str = r#"
import json, os, signal, struct, sys, time

mode = sys.argv[1]
if mode == "hang":
    signal.signal(signal.SIGTERM, signal.SIG_IGN)

def read_exact(n):
    buf = bytearray()
    while len(buf) < n:
        chunk = os.read(0, n - len(buf))
        if not chunk:
            return None if not buf else (_ for _ in ()).throw(EOFError())
        buf.extend(chunk)
    return bytes(buf)

count = 0
while True:
    hdr = read_exact(4)
    if hdr is None:
        sys.exit(0)
    (length,) = struct.unpack("<I", hdr)
    if length == 0:
        if mode == "hang":
            time.sleep(30)
        sys.exit(0)
    (samples,) = struct.unpack("<I", read_exact(4))
    phones = json.loads(read_exact(length).decode())
    _pcm = read_exact(samples * 2)
    count += 1
    if mode == "crash_second" and count == 2:
        sys.exit(42)
    if mode == "always_crash":
        sys.exit(42)
    out = bytearray(struct.pack("<I", len(phones)))
    for i in range(len(phones)):
        out.extend(struct.pack("<IIf", i * 20, i * 20 + 20, 0.75))
    os.write(1, out)
"#;

    fn spawn_mock(mode: &str) -> io::Result<Worker> {
        let (channel, peer) = UnixStream::pair()?;
        channel.set_read_timeout(Some(Duration::from_secs(5)))?;
        channel.set_write_timeout(Some(Duration::from_secs(5)))?;
        let mut cmd = Command::new("python3");
        cmd.args(["-I", "-c", MOCK_WORKER, mode])
            .stdin(Stdio::from(OwnedFd::from(peer.try_clone()?)))
            .stdout(Stdio::from(OwnedFd::from(peer)))
            .stderr(Stdio::null());
        let process = cmd.spawn()?;
        Ok(Worker {
            process,
            channel,
            reaped: false,
        })
    }

    fn key(threads: usize, ino: u64) -> ArchiveKey {
        ArchiveKey {
            path: PathBuf::from("mock-tifa.zip"),
            size: ARCHIVE,
            modified: Some(SystemTime::UNIX_EPOCH),
            dev: 1,
            ino,
            threads,
        }
    }

    #[test]
    fn no_missing_sidecar_symlinks_or_writeable_path() {
        let folder = std::env::temp_dir()
            .canonicalize()
            .unwrap()
            .join(format!("swiftify-tifa-{}", std::process::id()));
        fs::create_dir(&folder).unwrap();
        let app = folder.join("swiftify-ai");
        let worker = folder.join("swiftify-tifa");
        File::create(&app).unwrap();
        assert!(sibling(&app).is_err());
        symlink(&app, &worker).unwrap();
        assert!(sibling(&app).is_err());
        fs::remove_file(&worker).unwrap();
        File::create(&worker).unwrap();
        for mode in [0o644, 0o777, 0o6755] {
            fs::set_permissions(&worker, fs::Permissions::from_mode(mode)).unwrap();
            assert!(sibling(&app).is_err());
        }
        fs::set_permissions(&folder, fs::Permissions::from_mode(0o700)).unwrap();
        fs::set_permissions(&worker, fs::Permissions::from_mode(0o755)).unwrap();
        assert_eq!(sibling(&app).unwrap(), worker);
        fs::set_permissions(&folder, fs::Permissions::from_mode(0o770)).unwrap();
        assert!(sibling(&app).is_err());
        fs::remove_file(worker).unwrap();
        fs::remove_file(app).unwrap();
        fs::remove_dir(folder).unwrap();
    }

    #[test]
    fn pool_reuses_warm_worker_across_multiple_requests() {
        let mut pool = Pool::default();
        let audio = vec![1000i16; 3200];
        for _ in 0..3 {
            let spans = pool
                .infer_with(key(2, 10), &audio, &["ja/a", "ja/i"], || spawn_mock("ok"))
                .unwrap();
            assert_eq!(spans.len(), 2);
            assert_eq!(spans[0].start, 0);
            assert_eq!(spans[1].end, 40);
            pool.finish_song();
        }
        assert_eq!(pool.spawns(), 1);
        pool.clear();
        assert!(pool.cached.is_none());
    }

    #[test]
    fn pool_recovers_with_one_shot_respawn_after_worker_crash() {
        let mut pool = Pool::default();
        let audio = vec![1000i16; 3200];
        // First request succeeds on crash_second worker; second request crashes it,
        // so Pool must transparently respawn once and succeed.
        let s1 = pool
            .infer_with(key(2, 10), &audio, &["ja/a"], || spawn_mock("crash_second"))
            .unwrap();
        assert_eq!(s1.len(), 1);
        assert_eq!(pool.spawns(), 1);

        let s2 = pool
            .infer_with(key(2, 10), &audio, &["ja/a", "ja/i"], || spawn_mock("ok"))
            .unwrap();
        assert_eq!(s2.len(), 2);
        assert_eq!(pool.spawns(), 2);

        // Persistently crashing fresh worker returns Err cleanly (no infinite retry).
        pool.clear();
        assert!(
            pool.infer_with(key(2, 10), &audio, &["ja/a"], || {
                spawn_mock("always_crash")
            })
            .is_err()
        );
        assert_eq!(pool.spawns(), 3);
        assert!(pool.cached.is_none());
    }

    #[test]
    fn pool_retires_worker_on_idle_timeout_rss_cap_and_key_change() {
        let audio = vec![1000i16; 3200];

        // 1. Idle timeout retires warm worker and respawns on next request
        let mut idle_pool = Pool::default();
        idle_pool.max_idle = Duration::from_millis(40);
        idle_pool
            .infer_with(key(2, 10), &audio, &["ja/a"], || spawn_mock("ok"))
            .unwrap();
        assert_eq!(idle_pool.spawns(), 1);
        thread::sleep(Duration::from_millis(60));
        idle_pool.reap_if_stale();
        assert!(idle_pool.cached.is_none());
        idle_pool
            .infer_with(key(2, 10), &audio, &["ja/a"], || spawn_mock("ok"))
            .unwrap();
        assert_eq!(idle_pool.spawns(), 2);

        // 2. RSS cap retires warm worker right after finish_song()
        let mut rss_pool = Pool::default();
        rss_pool.max_rss_bytes = 1;
        rss_pool
            .infer_with(key(2, 10), &audio, &["ja/a"], || spawn_mock("ok"))
            .unwrap();
        rss_pool.finish_song();
        assert!(rss_pool.cached.is_none());
        rss_pool
            .infer_with(key(2, 10), &audio, &["ja/a"], || spawn_mock("ok"))
            .unwrap();
        assert_eq!(rss_pool.spawns(), 2);

        // 3. Thread count or archive inode change retires warm worker
        let mut key_pool = Pool::default();
        key_pool
            .infer_with(key(2, 10), &audio, &["ja/a"], || spawn_mock("ok"))
            .unwrap();
        key_pool
            .infer_with(key(3, 10), &audio, &["ja/a"], || spawn_mock("ok"))
            .unwrap();
        key_pool
            .infer_with(key(3, 11), &audio, &["ja/a"], || spawn_mock("ok"))
            .unwrap();
        assert_eq!(key_pool.spawns(), 3);
    }

    #[test]
    fn pool_clear_kills_hung_worker_without_leaving_zombie() {
        let mut pool = Pool::default();
        let audio = vec![1000i16; 3200];
        pool.infer_with(key(2, 10), &audio, &["ja/a"], || spawn_mock("hang"))
            .unwrap();
        let pid = pool.cached.as_ref().unwrap().worker.process.id();
        pool.clear();
        assert!(pool.cached.is_none());
        // Process must be fully reaped (no live process and no zombie entry).
        // SAFETY: kill(pid, 0) checks existence without sending a signal.
        let alive = unsafe { libc::kill(pid as libc::pid_t, 0) };
        assert_eq!(alive, -1);
        assert_eq!(io::Error::last_os_error().raw_os_error(), Some(libc::ESRCH));
    }
}
