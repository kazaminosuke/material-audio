// SPDX-License-Identifier: GPL-3.0-or-later

//! Private Linux bridge to the optional ONNX worker. Models and audio are
//! sent as data, never as executable paths, arguments or environment.
use super::Span;
use std::{
    fs::{self, File},
    io::{self, Read, Write},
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
    time::Duration,
};

const ARCHIVE: u64 = 146_909_691;
const VERSION: u32 = 0x5449_4601;
const DEADLINE: Duration = Duration::from_secs(55);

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

pub(super) struct Worker {
    process: Child,
    channel: UnixStream,
}

impl Worker {
    pub(super) fn new(archive: &Path, threads: usize) -> io::Result<Self> {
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
        let mut worker = Self { process, channel };
        worker.send(VERSION)?;
        worker.send(threads.clamp(1, 3) as u32)?;
        if io::copy(&mut model.take(ARCHIVE), &mut worker.channel)? != ARCHIVE
            || worker.read()? != VERSION
        {
            return Err(invalid());
        }
        Ok(worker)
    }

    fn send(&mut self, n: u32) -> io::Result<()> {
        self.channel.write_all(&n.to_le_bytes())
    }

    fn read(&mut self) -> io::Result<u32> {
        let mut bytes = [0; 4];
        self.channel.read_exact(&mut bytes)?;
        Ok(u32::from_le_bytes(bytes))
    }

    pub(super) fn infer(&mut self, audio: &[i16], phones: &[&str]) -> io::Result<Vec<Span>> {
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
        // Includes malformed frames, worker timeouts and a failed handshake.
        let _ = self.process.kill();
        let _ = self.process.wait();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::{PermissionsExt, symlink};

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
}
