// SPDX-License-Identifier: GPL-3.0-or-later

//! What is kept on the device, on the disk: one directory with the songs'
//! audio as the service sent it, their covers and their lyrics, and an index
//! of them. A file gets its name once it is whole, and the index names a song
//! only after its files are there, so a crash leaves nothing half kept.

use std::{
    collections::{HashMap, HashSet},
    fs::{self, File, TryLockError},
    io::{self, Write},
    path::{Path, PathBuf},
    time::Duration,
};

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::youtube::{StreamFormat, is_video_id};

const VERSION: u32 = 1;
const INDEX: &str = "index.json";
const BACKUP: &str = "index.bak";
const LOCK: &str = "lock";
const AUDIO: &str = "audio";
const ARTWORK: &str = "artwork";
const LYRICS: &str = "lyrics";
/// what is still being written; never named by the index
const PART: &str = "part";
const MAX_INDEX: u64 = 128 * 1024 * 1024;

/// A song as the front end asked for it to be kept.
#[derive(Clone, Debug, Default, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase", default)]
pub(crate) struct Track {
    pub(crate) id: String,
    pub(crate) title: String,
    pub(crate) artist: String,
    pub(crate) album: String,
    pub(crate) duration_ms: u64,
    pub(crate) podcast: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) artwork_url: Option<String>,
    /// the front end's own description of it, given back as it came
    pub(crate) song: Value,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Audio {
    pub(crate) file: String,
    pub(crate) bytes: u64,
    pub(crate) itag: u64,
    pub(crate) duration_ms: u64,
    pub(crate) bitrate: u64,
    pub(crate) sample_rate: u64,
    pub(crate) channels: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) loudness_db: Option<f32>,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Kept {
    pub(crate) file: String,
    pub(crate) bytes: u64,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub(crate) struct KeptLyrics {
    pub(crate) file: String,
    pub(crate) bytes: u64,
    pub(crate) timed: bool,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Entry {
    #[serde(flatten)]
    pub(crate) track: Track,
    /// kept by hand, and never taken away to make room
    pub(crate) pinned: bool,
    pub(crate) saved_at: u64,
    pub(crate) audio: Audio,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) artwork: Option<Kept>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) lyrics: Option<KeptLyrics>,
    /// every source of lyrics gave its answer, even if that was none
    #[serde(default)]
    pub(crate) lyrics_settled: bool,
}

impl Entry {
    pub(crate) fn bytes(&self) -> u64 {
        self.audio.bytes
            + self.artwork.as_ref().map_or(0, |kept| kept.bytes)
            + self.lyrics.as_ref().map_or(0, |kept| kept.bytes)
    }

    pub(crate) fn format(&self) -> StreamFormat {
        let m4a = self.audio.file.ends_with(".m4a");
        StreamFormat {
            itag: self.audio.itag,
            codec: if m4a { "AAC" } else { "Opus" },
            container: if m4a { "MP4" } else { "WebM" },
            bitrate: self.audio.bitrate,
            sample_rate: self.audio.sample_rate,
            channels: self.audio.channels,
            artwork_url: None,
            loudness_db: self.audio.loudness_db,
            offline: true,
        }
    }
}

/// Lyrics as they came from their source, for the front end to read as it
/// reads those that just arrived.
#[derive(Clone, Debug, Default, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase", default)]
pub(crate) struct Lyrics {
    pub(crate) reply: String,
    /// from one of the external sources, whose replies are shaped differently
    pub(crate) external: bool,
    pub(crate) duration_ms: u64,
}

impl Lyrics {
    /// None where the reply holds no lyrics, else whether they are timed.
    pub(crate) fn timed(&self) -> Option<bool> {
        let reply: Value = serde_json::from_str(&self.reply).ok()?;
        let text = |key: &str| reply[key].as_str().is_some_and(|text| !text.trim().is_empty());
        if self.external {
            if text("syncedLyrics") {
                return Some(true);
            }
            return text("plainLyrics").then_some(false);
        }
        reply["lines"]
            .as_array()?
            .iter()
            .any(|line| line["text"].as_str().is_some_and(|text| !text.trim().is_empty()))
            .then(|| reply["timed"] == true)
    }
}

/// The index as it is written.
#[derive(Clone, Debug, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", default)]
pub(crate) struct Index {
    pub(crate) version: u32,
    pub(crate) entries: Vec<Entry>,
    /// asked for by hand and not kept yet: taken up again at the next start
    pub(crate) pending: Vec<Track>,
    /// of those, what is paused
    pub(crate) paused: HashSet<String>,
    /// when a song kept by itself was taken away by hand, in ms since 1970:
    /// it is kept again only once it was heard after that
    pub(crate) dismissed: HashMap<String, u64>,
    pub(crate) smart_cleared_at: u64,
}

pub(crate) struct Store {
    root: PathBuf,
    /// held for as long as the store is open: two apps never share one
    _lock: File,
}

#[derive(Debug, PartialEq)]
pub(crate) enum OpenError {
    /// another process has it open
    Busy,
    /// written by a later version, which this one must not undo
    Newer,
    Io(io::ErrorKind),
}

impl From<io::Error> for OpenError {
    fn from(error: io::Error) -> Self {
        Self::Io(error.kind())
    }
}

impl Store {
    /// Opens the store at `root`, making it if there is none, and clears away
    /// what an interrupted download left.
    pub(crate) fn open(root: &Path) -> Result<(Self, Index), OpenError> {
        for directory in [AUDIO, ARTWORK, LYRICS] {
            fs::create_dir_all(root.join(directory))?;
        }
        let lock = File::options()
            .create(true)
            .truncate(false)
            .write(true)
            .open(root.join(LOCK))?;
        // a core just closed may take a moment to let go of it
        let mut tries = 0;
        loop {
            match lock.try_lock() {
                Ok(()) => break,
                Err(TryLockError::WouldBlock) if tries < 20 => {
                    tries += 1;
                    std::thread::sleep(Duration::from_millis(100));
                }
                Err(TryLockError::WouldBlock) => return Err(OpenError::Busy),
                // some file systems have no locks; one instance runs anyway
                Err(TryLockError::Error(_)) => break,
            }
        }
        let store = Self { root: root.to_owned(), _lock: lock };
        let mut index = store.read_index()?;
        store.clean(&mut index);
        Ok((store, index))
    }

    fn read_index(&self) -> Result<Index, OpenError> {
        let read = |name: &str| -> Result<Option<Index>, OpenError> {
            let path = self.root.join(name);
            match fs::metadata(&path) {
                Ok(found) if found.len() > MAX_INDEX => return Ok(None),
                Ok(_) => {}
                Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(None),
                Err(error) => return Err(error.into()),
            }
            let bytes = fs::read(&path)?;
            let Ok(value) = serde_json::from_slice::<Value>(&bytes) else {
                return Ok(None);
            };
            if value["version"].as_u64().is_some_and(|version| version > u64::from(VERSION)) {
                return Err(OpenError::Newer);
            }
            Ok(serde_json::from_value(value).ok())
        };
        if let Some(index) = read(INDEX)? {
            let _ = fs::copy(self.root.join(INDEX), self.root.join(BACKUP));
            return Ok(index);
        }
        Ok(read(BACKUP)?.unwrap_or_default())
    }

    /// Leaves out songs whose audio is not there whole, and deletes files of
    /// the store that no song has: what a download or a deletion left behind.
    fn clean(&self, index: &mut Index) {
        let mut seen = HashSet::new();
        index.entries.retain_mut(|entry| {
            let id = entry.track.id.as_str();
            let whole = |directory: &str, file: &str, bytes: u64| {
                stem(file) == Some(id)
                    && fs::symlink_metadata(self.root.join(directory).join(file))
                        .is_ok_and(|found| found.is_file() && found.len() == bytes)
            };
            if !seen.insert(entry.track.id.clone()) || !whole(AUDIO, &entry.audio.file, entry.audio.bytes) {
                return false;
            }
            if entry.artwork.as_ref().is_some_and(|kept| !whole(ARTWORK, &kept.file, kept.bytes)) {
                entry.artwork = None;
            }
            if entry.lyrics.as_ref().is_some_and(|kept| !whole(LYRICS, &kept.file, kept.bytes)) {
                entry.lyrics = None;
                entry.lyrics_settled = false;
            }
            true
        });
        index.pending.retain(|track| is_video_id(&track.id) && !seen.contains(&track.id));
        let named = |directory: &str| -> HashSet<&str> {
            index
                .entries
                .iter()
                .filter_map(|entry| match directory {
                    AUDIO => Some(entry.audio.file.as_str()),
                    ARTWORK => entry.artwork.as_ref().map(|kept| kept.file.as_str()),
                    _ => entry.lyrics.as_ref().map(|kept| kept.file.as_str()),
                })
                .collect()
        };
        for directory in [AUDIO, ARTWORK, LYRICS] {
            let named = named(directory);
            let Ok(files) = fs::read_dir(self.root.join(directory)) else { continue };
            for file in files.flatten() {
                let name = file.file_name();
                // only what this store could have written
                if name.to_str().is_some_and(|name| stem(name).is_some() && !named.contains(name)) {
                    let _ = fs::remove_file(file.path());
                }
            }
        }
    }

    pub(crate) fn save_index(&self, index: &Index) -> io::Result<()> {
        let mut written = index.clone();
        written.version = VERSION;
        self.write_whole(&self.root.join(INDEX), &serde_json::to_vec(&written)?)
    }

    fn write_whole(&self, path: &Path, bytes: &[u8]) -> io::Result<()> {
        let mut file = tempfile::Builder::new().prefix(".new").tempfile_in(&self.root)?;
        file.write_all(bytes)?;
        file.as_file().sync_all()?;
        file.persist(path).map_err(|error| error.error)?;
        Ok(())
    }

    pub(crate) fn audio_path(&self, entry: &Entry) -> PathBuf {
        self.root.join(AUDIO).join(&entry.audio.file)
    }

    pub(crate) fn artwork_path(&self, entry: &Entry) -> Option<PathBuf> {
        Some(self.root.join(ARTWORK).join(&entry.artwork.as_ref()?.file))
    }

    /// Where the audio of a song is written while it is fetched.
    pub(crate) fn part_path(&self, id: &str) -> PathBuf {
        self.root.join(AUDIO).join(format!("{id}.{PART}"))
    }

    pub(crate) fn drop_part(&self, id: &str) {
        let _ = fs::remove_file(self.part_path(id));
    }

    /// The part is whole: it becomes the song's audio.
    pub(crate) fn finish_audio(&self, id: &str, extension: &str) -> io::Result<String> {
        let part = self.part_path(id);
        // a handle that can write: Windows flushes no other
        File::options().write(true).open(&part)?.sync_all()?;
        let name = format!("{id}.{extension}");
        fs::rename(part, self.root.join(AUDIO).join(&name))?;
        Ok(name)
    }

    pub(crate) fn keep_artwork(&self, id: &str, image: &[u8]) -> io::Result<Kept> {
        let file = format!("{id}.{}", image_extension(image));
        self.write_whole(&self.root.join(ARTWORK).join(&file), image)?;
        Ok(Kept { file, bytes: image.len() as u64 })
    }

    pub(crate) fn keep_lyrics(&self, id: &str, lyrics: &Lyrics, timed: bool) -> io::Result<KeptLyrics> {
        let bytes = serde_json::to_vec(lyrics)?;
        let file = format!("{id}.json");
        self.write_whole(&self.root.join(LYRICS).join(&file), &bytes)?;
        Ok(KeptLyrics { file, bytes: bytes.len() as u64, timed })
    }

    pub(crate) fn lyrics(&self, entry: &Entry) -> Option<Lyrics> {
        let kept = entry.lyrics.as_ref()?;
        serde_json::from_slice(&fs::read(self.root.join(LYRICS).join(&kept.file)).ok()?).ok()
    }

    /// Deletes a song's files; the audio stays when `playing`, whose decoder
    /// opens it again to seek.
    pub(crate) fn delete(&self, entry: &Entry, playing: bool) {
        if !playing {
            let _ = fs::remove_file(self.audio_path(entry));
        }
        if let Some(path) = self.artwork_path(entry) {
            let _ = fs::remove_file(path);
        }
        if let Some(kept) = &entry.lyrics {
            let _ = fs::remove_file(self.root.join(LYRICS).join(&kept.file));
        }
    }
}

/// The song a file of the store belongs to; None for any other file.
fn stem(name: &str) -> Option<&str> {
    let (id, extension) = name.split_once('.')?;
    (is_video_id(id) && matches!(extension, "webm" | "m4a" | PART | "jpg" | "png" | "webp" | "json")).then_some(id)
}

fn image_extension(image: &[u8]) -> &'static str {
    match image {
        [0x89, b'P', b'N', b'G', ..] => "png",
        [b'R', b'I', b'F', b'F', _, _, _, _, b'W', b'E', b'B', b'P', ..] => "webp",
        _ => "jpg",
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use serde_json::json;

    pub(crate) fn track(id: &str) -> Track {
        Track { id: id.into(), title: format!("Song {id}"), artist: "Artist".into(), duration_ms: 200_000, ..Track::default() }
    }

    /// a song with `bytes` of audio, in the store
    pub(crate) fn kept(store: &Store, id: &str, bytes: usize, pinned: bool) -> Entry {
        fs::write(store.part_path(id), vec![7; bytes]).unwrap();
        Entry {
            track: track(id),
            pinned,
            saved_at: 1,
            audio: Audio {
                file: store.finish_audio(id, "webm").unwrap(), bytes: bytes as u64, itag: 251, duration_ms: 200_000,
                bitrate: 128_000, sample_rate: 48_000, channels: 2, loudness_db: Some(3.0),
            },
            artwork: Some(store.keep_artwork(id, b"\x89PNG art").unwrap()),
            lyrics: None,
            lyrics_settled: false,
        }
    }

    #[test]
    fn the_index_survives_a_restart_and_leftovers_do_not() {
        let directory = tempfile::tempdir().unwrap();
        let root = directory.path().join("offline");
        let (store, mut index) = Store::open(&root).unwrap();
        assert!(index.entries.is_empty());
        assert_eq!(Store::open(&root).err(), Some(OpenError::Busy));

        let mut entry = kept(&store, "aaaaaaaaaaa", 40, true);
        let lyrics = Lyrics {
            reply: json!({"timed": true, "lines": [{"text": "la", "startMs": 1}]}).to_string(),
            external: false,
            duration_ms: 200_000,
        };
        entry.lyrics = Some(store.keep_lyrics("aaaaaaaaaaa", &lyrics, true).unwrap());
        index.entries.push(entry.clone());
        // cut short, gone, and never indexed
        index.entries.push(kept(&store, "bbbbbbbbbbb", 40, false));
        index.entries.push(kept(&store, "ccccccccccc", 40, false));
        kept(&store, "ddddddddddd", 40, false);
        index.pending = vec![track("aaaaaaaaaaa"), track("eeeeeeeeeee"), track("../../escape")];
        store.save_index(&index).unwrap();
        fs::write(root.join("audio/bbbbbbbbbbb.webm"), [7; 12]).unwrap();
        fs::remove_file(root.join("audio/ccccccccccc.webm")).unwrap();
        fs::write(store.part_path("eeeeeeeeeee"), [1; 5]).unwrap();
        // not the store's: left alone
        fs::write(root.join("audio/notes.txt"), "mine").unwrap();
        drop(store);

        let (store, index) = Store::open(&root).unwrap();
        assert_eq!(index.entries, [entry.clone()]);
        assert_eq!(store.lyrics(&entry), Some(lyrics));
        assert_eq!(entry.bytes(), 40 + 8 + entry.lyrics.as_ref().unwrap().bytes);
        assert_eq!(index.pending, [track("eeeeeeeeeee")]);
        let mut files: Vec<_> = fs::read_dir(root.join("audio")).unwrap()
            .map(|file| file.unwrap().file_name().into_string().unwrap()).collect();
        files.sort();
        assert_eq!(files, ["aaaaaaaaaaa.webm", "notes.txt"]);
        assert_eq!(fs::read_dir(root.join("artwork")).unwrap().count(), 1);
    }

    #[test]
    fn a_damaged_index_falls_back_and_a_newer_one_is_not_touched() {
        let directory = tempfile::tempdir().unwrap();
        let (store, mut index) = Store::open(directory.path()).unwrap();
        index.entries.push(kept(&store, "aaaaaaaaaaa", 40, true));
        store.save_index(&index).unwrap();
        drop(store);
        drop(Store::open(directory.path()).unwrap());
        fs::write(directory.path().join(INDEX), "{\"version\":1,\"entr").unwrap();
        let (store, index) = Store::open(directory.path()).unwrap();
        assert_eq!(index.entries.len(), 1);
        drop(store);

        fs::write(directory.path().join(INDEX), "{\"version\":2}").unwrap();
        assert_eq!(Store::open(directory.path()).err(), Some(OpenError::Newer));
        assert!(directory.path().join("audio/aaaaaaaaaaa.webm").is_file());
    }

    #[test]
    fn replies_tell_whether_they_hold_timed_lyrics() {
        let lyrics = |external, reply: Value| Lyrics { reply: reply.to_string(), external, duration_ms: 0 }.timed();
        assert_eq!(lyrics(false, json!({"timed": true, "lines": [{"text": "a"}]})), Some(true));
        assert_eq!(lyrics(false, json!({"timed": false, "lines": [{"text": "a"}]})), Some(false));
        assert_eq!(lyrics(false, json!({"timed": false, "lines": []})), None);
        assert_eq!(lyrics(true, json!({"syncedLyrics": "[00:01.00] a"})), Some(true));
        assert_eq!(lyrics(true, json!({"syncedLyrics": null, "plainLyrics": "a"})), Some(false));
        assert_eq!(lyrics(true, json!({"syncedLyrics": null, "plainLyrics": null})), None);
        assert_eq!(lyrics(true, json!({})), None);
    }
}
