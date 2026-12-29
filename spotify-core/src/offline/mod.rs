// SPDX-License-Identifier: GPL-3.0-or-later

//! Songs kept on the device: those asked for by hand, which stay until they
//! are taken away by hand, and those heard again and again, which come and go
//! by themselves within a limit. A song is its audio as the service sent it,
//! its cover, and its lyrics or captions; what is kept plays with no network.
//!
//! The front end says what to keep, what was heard, and whether the network
//! may be used (`request`); what goes on is told by `watch`.

pub(crate) mod fetch;
mod smart;
pub(crate) mod store;

use std::{
    collections::{HashMap, HashSet},
    fs::File,
    io::{self, Seek, SeekFrom, Write},
    path::{Path, PathBuf},
    sync::{Arc, Mutex, MutexGuard, PoisonError},
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

use serde::Deserialize;
use serde_json::{Value, json};
use tokio::sync::{Notify, oneshot, watch};

use crate::youtube::{StreamFormat, is_video_id};
use fetch::{LyricSources, Source, Stream};
use smart::{Candidate, DEFAULT_LIMIT, Held, Preset, make_room, plan};
use store::{Audio, Entry, Index, Kept, Lyrics, OpenError, Store, Track};

/// how many songs are fetched at once: one by hand beside one more
pub(crate) const WORKERS: usize = 2;
/// between two songs, so that a long list does not look like an attack
pub(crate) const PACE: Duration = Duration::from_millis(1_500);
/// asked for at once of a song's audio
const CHUNK: u64 = 512 * 1024;
const MOST_ATTEMPTS: u32 = 5;
const MOST_REFUSALS: u32 = 3;
/// songs waiting to be kept by themselves; more follow as these are done
const MOST_SMART_JOBS: usize = 25;
/// for a cover and lyrics beside the audio, in a guess of a song's size
const EXTRAS_BYTES: u64 = 200_000;
/// at most this often the front end is told how far a download has come
const TELL: Duration = Duration::from_millis(300);

/// Why a song was not kept, in the words the front end knows it by.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Failure {
    Network,
    /// the service wants no more requests for now
    Refused,
    Unavailable,
    Storage,
    /// it would take the place of songs worth more
    NoRoom,
    Broken,
    /// paused, cancelled, or no longer allowed on this network
    Stopped,
}

impl Failure {
    fn word(self) -> &'static str {
        match self {
            Self::Network => "network",
            Self::Refused => "refused",
            Self::Unavailable => "unavailable",
            Self::Storage => "storage",
            Self::NoRoom => "room",
            Self::Broken => "failed",
            Self::Stopped => "stopped",
        }
    }
}

impl From<io::Error> for Failure {
    /// of the disk; what the network did is told apart where it is read
    fn from(error: io::Error) -> Self {
        eprintln!("spotify-core: could not write what is kept offline: {}", error.kind());
        Self::Storage
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
enum Kind {
    /// asked for by hand
    Pinned,
    /// a cover or lyrics missing from a song that is kept
    Mend,
    /// heard often
    Smart,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum JobState {
    Waiting,
    Running,
    Paused,
    Failed(Failure),
}

/// Audio fetched so far, to go on from when the same stream is offered again.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Partial {
    itag: u64,
    length: u64,
    written: u64,
}

struct Job {
    serial: u64,
    track: Track,
    kind: Kind,
    state: JobState,
    score: f64,
    partial: Option<Partial>,
    attempts: u32,
    not_before: Option<Instant>,
    stop: watch::Sender<bool>,
}

/// What a worker took on.
struct Work {
    serial: u64,
    track: Track,
    ladder: &'static [u64],
    partial: Option<Partial>,
    sources: LyricSources,
    needs_audio: bool,
    needs_artwork: bool,
    needs_lyrics: bool,
    stop: watch::Receiver<bool>,
}

enum Next {
    Work(Box<Work>),
    At(Instant),
    Nothing,
}

#[derive(Clone, Debug, Deserialize)]
#[serde(rename_all = "camelCase", default)]
struct Config {
    preset: u64,
    podcasts_small: bool,
    smart: bool,
    smart_liked: bool,
    smart_limit: u64,
    /// the network there is may be used for this
    network: bool,
    #[serde(flatten)]
    lyrics: LyricSources,
}

impl Default for Config {
    fn default() -> Self {
        Self {
            preset: 0,
            podcasts_small: false,
            smart: false,
            smart_liked: false,
            smart_limit: DEFAULT_LIMIT,
            network: false,
            lyrics: LyricSources::default(),
        }
    }
}

impl Config {
    fn preset_for(&self, track: &Track) -> Preset {
        if track.podcast && self.podcasts_small { Preset::Small } else { Preset::from_code(self.preset) }
    }
}

#[derive(Default)]
struct State {
    store: Option<Arc<Store>>,
    problem: &'static str,
    entries: HashMap<String, Entry>,
    jobs: Vec<Job>,
    serial: u64,
    configured: bool,
    config: Config,
    candidates: HashMap<String, Candidate>,
    dismissed: HashMap<String, u64>,
    smart_cleared_at: u64,
    /// not tried again by themselves before something changes
    given_up: HashSet<String>,
    mended: HashSet<String>,
    /// changes along with the songs or the jobs, not with their progress
    list_revision: u64,
    held_back_until: Option<Instant>,
    refusals: u32,
    /// the song last given out to be played, whose file must stay
    playing: Option<String>,
    /// files taken away while they played
    leftover: Vec<(String, PathBuf)>,
}

#[derive(Default)]
pub(crate) struct Offline {
    state: Mutex<State>,
    /// one index is written after the other
    writing: Mutex<()>,
    /// ends with the last request made so far
    last_turn: Mutex<Option<oneshot::Receiver<()>>>,
    revision: watch::Sender<u64>,
    wake: Notify,
}

/// A place in the order in which requests are carried out, taken as each is
/// made: two workers may start them the other way round.
pub(crate) struct Turn {
    before: Option<oneshot::Receiver<()>>,
    _after: oneshot::Sender<()>,
}

impl Turn {
    /// Waits until every request made earlier is done.
    pub(crate) async fn come(mut self) -> Self {
        if let Some(before) = self.before.take() {
            // answered by dropping the other end
            let _ = before.await;
        }
        self
    }
}

fn now_ms() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |time| time.as_millis() as u64)
}

impl State {
    fn job(&mut self, serial: u64) -> Option<&mut Job> {
        self.jobs.iter_mut().find(|job| job.serial == serial)
    }

    fn add_job(&mut self, track: Track, kind: Kind, score: f64) {
        self.serial += 1;
        self.jobs.push(Job {
            serial: self.serial,
            track,
            kind,
            state: JobState::Waiting,
            score,
            partial: None,
            attempts: 0,
            not_before: None,
            stop: watch::Sender::new(false),
        });
    }

    /// Takes jobs out, and what they had fetched.
    fn drop_jobs(&mut self, unwanted: impl Fn(&Job) -> bool) {
        let store = self.store.clone();
        self.jobs.retain(|job| {
            if !unwanted(job) {
                return true;
            }
            job.stop.send_replace(true);
            if let Some(store) = &store {
                store.drop_part(&job.track.id);
            }
            false
        });
    }

    fn score_of(&self, id: &str, now: u64) -> f64 {
        self.candidates.get(id).map_or(0.0, |candidate| candidate.score(now))
    }

    fn held(&self, now: u64) -> Vec<Held> {
        self.entries
            .values()
            .filter(|entry| !entry.pinned)
            .map(|entry| Held {
                id: entry.track.id.clone(),
                bytes: entry.bytes(),
                score: self.score_of(&entry.track.id, now),
            })
            .collect()
    }

    fn remove_entry(&mut self, id: &str) -> bool {
        let (Some(entry), Some(store)) = (self.entries.remove(id), self.store.clone()) else {
            return false;
        };
        let playing = self.playing.as_deref() == Some(id);
        if playing {
            self.leftover.push((id.to_owned(), store.audio_path(&entry)));
        }
        store.delete(&entry, playing);
        true
    }

    /// Meets the limit, and works out what to fetch next without being asked.
    fn replan(&mut self) {
        // without the limit that was set, too much might go
        if self.store.is_none() || !self.configured {
            return;
        }
        let now = now_ms();
        let limit = self.config.smart_limit;
        for id in make_room(&self.held(now), limit, 0, f64::INFINITY).unwrap_or_default() {
            self.remove_entry(&id);
        }
        let mut chosen: Vec<(Track, f64)> = Vec::new();
        if self.config.smart {
            let taken: HashSet<&str> =
                self.jobs.iter().filter(|job| job.kind == Kind::Pinned).map(|job| job.track.id.as_str()).collect();
            let wanted = |candidate: &Candidate| {
                let id = candidate.track.id.as_str();
                let since = self.dismissed.get(id).copied().unwrap_or(0).max(self.smart_cleared_at);
                candidate.is_wanted(self.config.smart_liked)
                    && !self.entries.contains_key(id)
                    && !taken.contains(id)
                    && !self.given_up.contains(id)
                    && (since == 0 || candidate.last_played_at > since)
            };
            let size = |candidate: &Candidate| {
                self.config.preset_for(&candidate.track).estimate(candidate.track.duration_ms) + EXTRAS_BYTES
            };
            chosen = plan(&self.candidates, &self.held(now), limit, now, size, wanted)
                .into_iter()
                .take(MOST_SMART_JOBS)
                .map(|candidate| (candidate.track.clone(), candidate.score(now)))
                .collect();
        }
        let ids: HashSet<String> = chosen.iter().map(|(track, _)| track.id.clone()).collect();
        self.drop_jobs(|job| {
            job.kind == Kind::Smart && !ids.contains(&job.track.id)
                // one under way is finished, unless none are wanted at all
                && (job.state != JobState::Running || ids.is_empty())
        });
        for (track, score) in chosen {
            match self.jobs.iter_mut().find(|job| job.track.id == track.id) {
                Some(job) => job.score = score,
                None => self.add_job(track, Kind::Smart, score),
            }
        }
    }

    /// Looks for the covers and lyrics that could not be had with the audio,
    /// once for as long as the app runs.
    fn mend(&mut self) {
        let missing: Vec<Track> = self
            .entries
            .values()
            .filter(|entry| {
                (!entry.lyrics_settled || (entry.artwork.is_none() && entry.track.artwork_url.is_some()))
                    && !self.mended.contains(&entry.track.id)
                    && !self.jobs.iter().any(|job| job.track.id == entry.track.id)
            })
            .map(|entry| entry.track.clone())
            .collect();
        for track in missing {
            self.mended.insert(track.id.clone());
            self.add_job(track, Kind::Mend, 0.0);
        }
    }

    fn take(&mut self) -> Next {
        if self.store.is_none() || !self.config.network {
            return Next::Nothing;
        }
        let now = Instant::now();
        if let Some(until) = self.held_back_until.filter(|until| *until > now) {
            return Next::At(until);
        }
        let quiet = !self.jobs.iter().any(|job| job.state == JobState::Running && job.kind != Kind::Pinned);
        let eligible = |job: &&mut Job| job.state == JobState::Waiting && (job.kind == Kind::Pinned || quiet);
        let mut later: Option<Instant> = None;
        let mut best: Option<&mut Job> = None;
        for job in self.jobs.iter_mut().filter(eligible) {
            if let Some(at) = job.not_before.filter(|at| *at > now) {
                later = Some(later.map_or(at, |other| other.min(at)));
                continue;
            }
            let ahead = best.as_ref().is_none_or(|best| {
                (job.kind, -job.score, job.serial) < (best.kind, -best.score, best.serial)
            });
            if ahead {
                best = Some(job);
            }
        }
        let Some(job) = best else {
            return later.map_or(Next::Nothing, Next::At);
        };
        let entry = self.entries.get(&job.track.id);
        let stop;
        (job.stop, stop) = watch::channel(false);
        job.state = JobState::Running;
        Next::Work(Box::new(Work {
            serial: job.serial,
            track: job.track.clone(),
            ladder: self.config.preset_for(&job.track).ladder(),
            partial: job.partial,
            sources: self.config.lyrics.clone(),
            needs_audio: entry.is_none(),
            needs_artwork: entry.is_none_or(|entry| entry.artwork.is_none()),
            needs_lyrics: entry.is_none_or(|entry| !entry.lyrics_settled),
            stop,
        }))
    }

    /// Lyrics never make way for poorer ones.
    fn keep_lyrics(&mut self, id: &str, lyrics: Option<&Lyrics>, settled: bool) -> io::Result<bool> {
        let (Some(entry), Some(store)) = (self.entries.get_mut(id), &self.store) else {
            return Ok(false);
        };
        let mut changed = settled && !entry.lyrics_settled;
        entry.lyrics_settled |= settled;
        if let Some((lyrics, timed)) = lyrics.and_then(|lyrics| Some((lyrics, lyrics.timed()?)))
            && (timed || !entry.lyrics.as_ref().is_some_and(|kept| kept.timed))
        {
            entry.lyrics = Some(store.keep_lyrics(id, lyrics, timed)?);
            changed = true;
        }
        Ok(changed)
    }

    fn index(&self) -> Index {
        let pinned = || self.jobs.iter().filter(|job| job.kind == Kind::Pinned);
        Index {
            entries: self.entries.values().cloned().collect(),
            pending: pinned().map(|job| job.track.clone()).collect(),
            paused: pinned().filter(|job| job.state == JobState::Paused).map(|job| job.track.id.clone()).collect(),
            dismissed: self.dismissed.clone(),
            smart_cleared_at: self.smart_cleared_at,
            ..Index::default()
        }
    }
}

impl Offline {
    fn state(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn tell(&self) {
        self.revision.send_modify(|revision| *revision += 1);
    }

    pub(crate) fn turn(&self) -> Turn {
        let (after, done) = oneshot::channel();
        let before = self.last_turn.lock().unwrap_or_else(PoisonError::into_inner).replace(done);
        Turn { before, _after: after }
    }

    /// The songs or the jobs changed: written down, told, and worked on.
    fn changed(&self) -> Result<(), Failure> {
        self.state().list_revision += 1;
        self.tell();
        self.wake.notify_waiters();
        let _writing = self.writing.lock().unwrap_or_else(PoisonError::into_inner);
        let (store, index) = {
            let state = self.state();
            (state.store.clone(), state.index())
        };
        if let Some(store) = store {
            store.save_index(&index)?;
        }
        Ok(())
    }

    /// Uses the directory `root` from now on. Blocks on the disk.
    pub(crate) fn open(&self, root: &Path) -> Result<(), &'static str> {
        let opened = Store::open(root);
        let mut state = self.state();
        let result = match opened {
            Ok((store, index)) => {
                state.store = Some(Arc::new(store));
                state.problem = "";
                state.entries = index.entries.into_iter().map(|entry| (entry.track.id.clone(), entry)).collect();
                state.dismissed = index.dismissed;
                state.smart_cleared_at = index.smart_cleared_at;
                for track in index.pending {
                    let paused = index.paused.contains(&track.id);
                    state.add_job(track, Kind::Pinned, 0.0);
                    if paused && let Some(job) = state.jobs.last_mut() {
                        job.state = JobState::Paused;
                    }
                }
                if state.configured {
                    state.replan();
                    if state.config.network {
                        state.mend();
                    }
                }
                Ok(())
            }
            Err(error) => {
                state.problem = match error {
                    OpenError::Busy => "busy",
                    OpenError::Newer => "newer",
                    OpenError::Io(_) => "storage",
                };
                Err(state.problem)
            }
        };
        drop(state);
        let _ = self.changed();
        result
    }

    /// Where a song's audio is and what it is, if it is kept.
    pub(crate) fn saved_audio(&self, id: &str) -> Option<(PathBuf, u64, StreamFormat)> {
        let state = self.state();
        let entry = state.entries.get(id)?;
        let path = state.store.as_ref()?.audio_path(entry);
        let whole = std::fs::metadata(&path).is_ok_and(|found| found.len() == entry.audio.bytes);
        whole.then(|| (path, entry.audio.duration_ms, entry.format()))
    }

    /// The same for the song that plays from now on, whose file then stays
    /// until another does. None for one that is not kept (any more).
    pub(crate) fn play(&self, id: &str) -> Option<(PathBuf, u64, StreamFormat)> {
        let found = self.saved_audio(id);
        let mut state = self.state();
        state.playing = found.is_some().then(|| id.to_owned());
        let (stay, gone) = std::mem::take(&mut state.leftover).into_iter().partition(|(left, _)| left == id);
        state.leftover = stay;
        for (_, path) in gone {
            let _ = std::fs::remove_file(path);
        }
        let lost = found.is_none() && state.entries.contains_key(id);
        drop(state);
        if lost {
            self.distrust(id);
        }
        found
    }

    /// The song's file is gone or cannot be played: it is fetched again if it
    /// was asked for, and forgotten otherwise.
    pub(crate) fn distrust(&self, id: &str) {
        let mut state = self.state();
        let Some(entry) = state.entries.get(id) else { return };
        let (track, pinned) = (entry.track.clone(), entry.pinned);
        state.playing = None;
        state.remove_entry(id);
        if pinned && !state.jobs.iter().any(|job| job.track.id == id) {
            state.add_job(track, Kind::Pinned, 0.0);
        }
        drop(state);
        let _ = self.changed();
    }

    /// Carries out one request of the front end's. Blocks on the disk; those
    /// that change something have to come in the order they were made in.
    pub(crate) fn request(&self, body: &Value) -> Result<Value, &'static str> {
        const INVALID: &str = "invalid";
        fn read<T: serde::de::DeserializeOwned>(value: &Value) -> Result<T, &'static str> {
            T::deserialize(value).map_err(|_| INVALID)
        }
        let ids = || -> Result<Option<HashSet<String>>, &'static str> {
            if body["ids"].is_null() { Ok(None) } else { read(&body["ids"]).map(Some) }
        };
        let some_ids = || ids()?.ok_or(INVALID);
        match body["operation"].as_str().ok_or(INVALID)? {
            "status" => return Ok(self.status()),
            "list" => return Ok(self.list()),
            "lyrics" => return Ok(self.lyrics(body["id"].as_str().ok_or(INVALID)?)),
            "keepLyrics" => return self.keep_lyrics(body["id"].as_str().ok_or(INVALID)?, &read(&body["lyrics"])?),
            "configure" => self.configure(read(&body["config"])?),
            "heard" => self.heard(read(&body["songs"])?),
            _ if self.state().store.is_none() => return Err("closed"),
            "save" => self.save(read(&body["songs"])?),
            "pause" => self.pause(ids()?.as_ref()),
            "resume" => self.resume(ids()?.as_ref()),
            "cancel" => self.cancel(ids()?.as_ref()),
            "remove" => self.remove(&some_ids()?),
            "clearSmart" => self.clear(false),
            "clearAll" => self.clear(true),
            _ => return Err(INVALID),
        }
        self.changed().map_err(Failure::word)?;
        Ok(json!({}))
    }

    fn configure(&self, config: Config) {
        let mut state = self.state();
        let before = std::mem::replace(&mut state.config, config);
        let first = !std::mem::replace(&mut state.configured, true);
        if !first && state.config.smart && !before.smart {
            // turned on again: a new start, with nothing held against a song
            state.dismissed.clear();
            state.smart_cleared_at = 0;
        }
        if state.config.preset != before.preset
            || state.config.smart_limit != before.smart_limit
            || (state.config.network && !before.network)
        {
            state.given_up.clear();
        }
        if !state.config.network {
            for job in state.jobs.iter_mut().filter(|job| job.state == JobState::Running) {
                job.stop.send_replace(true);
                job.state = JobState::Waiting;
            }
        } else if !before.network {
            // what failed for want of a network is tried on this one
            for job in &mut state.jobs {
                if matches!(job.state, JobState::Waiting | JobState::Failed(Failure::Network)) {
                    job.state = JobState::Waiting;
                    job.not_before = None;
                    job.attempts = 0;
                }
            }
            state.mend();
        }
        state.replan();
    }

    fn heard(&self, songs: Vec<Candidate>) {
        let mut state = self.state();
        state.candidates = songs
            .into_iter()
            .filter(|song| is_video_id(&song.track.id))
            .map(|song| (song.track.id.clone(), song))
            .collect();
        state.replan();
    }

    fn save(&self, songs: Vec<Track>) {
        let mut state = self.state();
        for track in songs.into_iter().filter(|track| is_video_id(&track.id)) {
            state.dismissed.remove(&track.id);
            if let Some(entry) = state.entries.get_mut(&track.id) {
                entry.pinned = true;
                continue;
            }
            match state.jobs.iter_mut().find(|job| job.track.id == track.id) {
                Some(job) => {
                    job.kind = Kind::Pinned;
                    if job.state != JobState::Running {
                        restart(job);
                    }
                }
                None => state.add_job(track, Kind::Pinned, 0.0),
            }
        }
        // what was held for the smart ones may have become free
        state.replan();
    }

    fn pause(&self, ids: Option<&HashSet<String>>) {
        for job in self.state().jobs.iter_mut().filter(|job| job.kind == Kind::Pinned && chosen(ids, job)) {
            if matches!(job.state, JobState::Running | JobState::Waiting) {
                job.stop.send_replace(true);
                job.state = JobState::Paused;
            }
        }
    }

    fn resume(&self, ids: Option<&HashSet<String>>) {
        for job in self.state().jobs.iter_mut().filter(|job| chosen(ids, job)) {
            if job.state != JobState::Running {
                restart(job);
            }
        }
    }

    /// Only what is not kept yet.
    fn cancel(&self, ids: Option<&HashSet<String>>) {
        self.state().drop_jobs(|job| job.kind == Kind::Pinned && chosen(ids, job));
    }

    fn remove(&self, ids: &HashSet<String>) {
        let now = now_ms();
        let mut state = self.state();
        state.drop_jobs(|job| ids.contains(&job.track.id));
        for id in ids {
            state.remove_entry(id);
            state.dismissed.insert(id.clone(), now);
        }
        state.replan();
    }

    fn clear(&self, pinned_too: bool) {
        let mut state = self.state();
        state.smart_cleared_at = now_ms();
        state.dismissed.clear();
        state.drop_jobs(|job| pinned_too || job.kind == Kind::Smart);
        let gone: Vec<String> =
            state.entries.values().filter(|entry| pinned_too || !entry.pinned).map(|entry| entry.track.id.clone()).collect();
        for id in gone {
            state.remove_entry(&id);
        }
        state.replan();
    }

    fn lyrics(&self, id: &str) -> Value {
        let (store, entry) = {
            let state = self.state();
            (state.store.clone(), state.entries.get(id).cloned())
        };
        store
            .zip(entry)
            .and_then(|(store, entry)| {
                let lyrics = store.lyrics(&entry)?;
                Some(json!({"reply": lyrics.reply, "external": lyrics.external, "durationMs": lyrics.duration_ms,
                            "timed": entry.lyrics?.timed}))
            })
            .unwrap_or_else(|| json!({}))
    }

    /// Lyrics the front end came by later, for a song that is kept.
    fn keep_lyrics(&self, id: &str, lyrics: &Lyrics) -> Result<Value, &'static str> {
        let changed = self.state().keep_lyrics(id, Some(lyrics), true);
        let changed = changed.map_err(|error| Failure::from(error).word())?;
        if changed {
            self.changed().map_err(Failure::word)?;
        }
        Ok(json!({"kept": changed}))
    }

    /// What goes on, without the songs themselves.
    fn status(&self) -> Value {
        let revision = *self.revision.borrow();
        let state = self.state();
        let jobs: Vec<Value> = state
            .jobs
            .iter()
            .filter(|job| job.kind != Kind::Mend)
            .map(|job| {
                let (word, error) = match job.state {
                    JobState::Waiting => ("waiting", ""),
                    JobState::Running => ("running", ""),
                    JobState::Paused => ("paused", ""),
                    JobState::Failed(failure) => ("failed", failure.word()),
                };
                let (received, total) = job.partial.map_or((0, 0), |partial| (partial.written, partial.length));
                json!({"id": job.track.id, "pinned": job.kind == Kind::Pinned, "state": word, "error": error,
                       "received": received, "total": total})
            })
            .collect();
        let usage = |pinned: bool| {
            let songs = || state.entries.values().filter(|entry| entry.pinned == pinned);
            json!({"count": songs().count(), "bytes": songs().map(Entry::bytes).sum::<u64>()})
        };
        let refused = state.held_back_until.is_some_and(|until| until > Instant::now());
        json!({
            "revision": revision,
            "listRevision": state.list_revision,
            "open": state.store.is_some(),
            "problem": state.problem,
            "jobs": jobs,
            "pinned": usage(true),
            "smart": usage(false),
            "waitingFor": if !state.config.network { "network" } else if refused { "service" } else { "" },
        })
    }

    /// The songs that are kept, and those that are to be.
    fn list(&self) -> Value {
        let state = self.state();
        let entries: Vec<Value> = state
            .entries
            .values()
            .map(|entry| {
                json!({
                    "id": entry.track.id, "song": entry.track.song, "pinned": entry.pinned, "bytes": entry.bytes(),
                    "savedAt": entry.saved_at, "podcast": entry.track.podcast, "itag": entry.audio.itag,
                    "codec": entry.format().codec, "bitrate": entry.audio.bitrate,
                    "lyrics": entry.lyrics.as_ref().map_or("none", |kept| if kept.timed { "timed" } else { "plain" }),
                    "artworkUrl": entry.track.artwork_url,
                    "artworkPath": state.store.as_ref().and_then(|store| store.artwork_path(entry)),
                })
            })
            .collect();
        let jobs: Vec<Value> = state
            .jobs
            .iter()
            .filter(|job| job.kind != Kind::Mend)
            .map(|job| json!({"id": job.track.id, "song": job.track.song, "pinned": job.kind == Kind::Pinned}))
            .collect();
        json!({"listRevision": state.list_revision, "entries": entries, "jobs": jobs})
    }

    /// `status` once it is no longer the one numbered `seen`.
    pub(crate) async fn watch(&self, seen: u64) -> Value {
        let mut revision = self.revision.subscribe();
        if *revision.borrow_and_update() == seen {
            let _ = revision.changed().await;
        }
        if seen != 0 {
            // more is likely to follow at once
            tokio::time::sleep(TELL).await;
        }
        self.status()
    }

    /// Fetches what is to be kept, one song after the other, for as long as
    /// the core is there. `WORKERS` of these run side by side.
    pub(crate) async fn work<S: Source>(self: Arc<Self>, source: Arc<S>, pace: Duration) {
        loop {
            let woken = self.wake.notified();
            tokio::pin!(woken);
            // from here on, so that no change is missed
            woken.as_mut().enable();
            let next = self.state().take();
            match next {
                Next::Work(mut work) => {
                    self.tell();
                    let mut stop = work.stop.clone();
                    let result = tokio::select! {
                        biased;
                        _ = stop.wait_for(|stop| *stop) => Err(Failure::Stopped),
                        result = self.keep(source.as_ref(), &mut work) => result,
                    };
                    if let Err(failure) = result {
                        let me = Arc::clone(&self);
                        let _ = tokio::task::spawn_blocking(move || me.failed(work.serial, failure)).await;
                    }
                    tokio::time::sleep(pace).await;
                }
                Next::At(at) => tokio::select! {
                    _ = woken => {}
                    _ = tokio::time::sleep_until(at.into()) => {}
                },
                Next::Nothing => woken.await,
            }
        }
    }

    async fn keep<S: Source>(self: &Arc<Self>, source: &S, work: &mut Work) -> Result<(), Failure> {
        let store = self.state().store.clone().ok_or(Failure::Stopped)?;
        let mut audio = None;
        let mut artwork_url = work.track.artwork_url.clone();
        if work.needs_audio {
            let stream = source.open(&work.track.id, work.ladder).await?;
            self.has_room(work, stream.length())?;
            self.fetch_audio(&store, &stream, work).await?;
            let part = store.part_path(&work.track.id);
            if !source.is_whole(part).await {
                store.drop_part(&work.track.id);
                if let Some(job) = self.state().job(work.serial) {
                    job.partial = None;
                }
                return Err(Failure::Broken);
            }
            if work.track.duration_ms == 0 {
                work.track.duration_ms = stream.duration_ms();
            }
            artwork_url = artwork_url.or_else(|| stream.format().artwork_url.clone());
            audio = Some((stream.format().clone(), stream.length(), stream.duration_ms(), stream.extension()));
        }
        // Neither holds the song back when it cannot be had now.
        let mut image = None;
        if work.needs_artwork && let Some(url) = &artwork_url {
            for _ in 0..2 {
                match source.image(url).await {
                    Ok(bytes) => image = Some(bytes),
                    Err(Failure::Network) => continue,
                    Err(_) => {}
                }
                break;
            }
        }
        let (lyrics, settled) =
            if work.needs_lyrics { source.lyrics(&work.track, &work.sources).await } else { (None, false) };
        let me = Arc::clone(self);
        let (serial, track) = (work.serial, work.track.clone());
        tokio::task::spawn_blocking(move || {
            let format = audio.map(|(format, bytes, duration, extension)| {
                store.finish_audio(&track.id, extension).map(|file| Audio {
                    file, bytes, itag: format.itag, duration_ms: duration, bitrate: format.bitrate,
                    sample_rate: format.sample_rate, channels: format.channels, loudness_db: format.loudness_db,
                })
            });
            let artwork = image.map(|image| store.keep_artwork(&track.id, &image)).transpose()?;
            me.commit(&store, serial, track, format.transpose()?, artwork, lyrics.as_ref(), settled)
        })
        .await
        .map_err(|_| Failure::Broken)?
    }

    /// A song of nobody's asking is not begun when it could not stay.
    fn has_room(&self, work: &Work, bytes: u64) -> Result<(), Failure> {
        let mut state = self.state();
        let now = now_ms();
        let held = state.held(now);
        let limit = state.config.smart_limit;
        let job = state.job(work.serial).ok_or(Failure::Stopped)?;
        if job.kind == Kind::Smart {
            make_room(&held, limit, bytes + EXTRAS_BYTES, job.score).ok_or(Failure::NoRoom)?;
        }
        Ok(())
    }

    async fn fetch_audio<A: Stream>(&self, store: &Store, stream: &A, work: &Work) -> Result<(), Failure> {
        let (itag, length) = (stream.format().itag, stream.length());
        let going_on = work.partial.filter(|partial| partial.itag == itag && partial.length == length);
        let mut written = going_on.map_or(0, |partial| partial.written);
        let file = File::options()
            .create(true)
            .write(true)
            .truncate(going_on.is_none())
            .open(store.part_path(&work.track.id))?;
        if file.metadata()?.len() < written {
            written = 0;
        }
        let file = Arc::new(file);
        self.progress(work.serial, Partial { itag, length, written });
        while written < length {
            let end = (written + CHUNK).min(length) - 1;
            let bytes = stream.read(written, end).await?;
            let (target, at) = (Arc::clone(&file), written);
            written += bytes.len() as u64;
            tokio::task::spawn_blocking(move || {
                let mut target = target.as_ref();
                target.seek(SeekFrom::Start(at))?;
                target.write_all(&bytes)
            })
            .await
            .map_err(|_| Failure::Broken)??;
            self.progress(work.serial, Partial { itag, length, written });
        }
        file.set_len(length)?;
        Ok(())
    }

    fn progress(&self, serial: u64, partial: Partial) {
        if let Some(job) = self.state().job(serial) {
            job.partial = Some(partial);
        }
        self.tell();
    }

    /// Everything there is of a song has been written: it is kept from now on.
    #[allow(clippy::too_many_arguments)]
    fn commit(
        &self,
        store: &Store,
        serial: u64,
        track: Track,
        audio: Option<Audio>,
        artwork: Option<Kept>,
        lyrics: Option<&Lyrics>,
        settled: bool,
    ) -> Result<(), Failure> {
        let id = track.id.clone();
        let mut state = self.state();
        let now = now_ms();
        let held = state.held(now);
        let limit = state.config.smart_limit;
        let (kind, score) = state.job(serial).map_or((None, 0.0), |job| (Some(job.kind), job.score));
        if let Some(audio) = audio {
            let entry = Entry {
                track, pinned: kind == Some(Kind::Pinned), saved_at: now, audio, artwork, lyrics: None,
                lyrics_settled: settled,
            };
            let gone = match kind {
                Some(Kind::Smart) => make_room(&held, limit, entry.bytes(), score),
                Some(_) => Some(Vec::new()),
                None => None,
            };
            let Some(gone) = gone else {
                // cancelled at the last moment, or better songs came between
                store.delete(&entry, false);
                return Err(if kind.is_none() { Failure::Stopped } else { Failure::NoRoom });
            };
            for id in gone {
                state.remove_entry(&id);
            }
            state.leftover.retain(|(left, _)| *left != id);
            state.entries.insert(id.clone(), entry);
        } else if let Some(entry) = state.entries.get_mut(&id) {
            if artwork.is_some() {
                entry.artwork = artwork;
            }
        } else {
            return Err(Failure::Stopped);
        }
        state.keep_lyrics(&id, lyrics, settled)?;
        state.jobs.retain(|job| job.serial != serial);
        state.refusals = 0;
        state.replan();
        drop(state);
        self.changed()
    }

    /// Decides what becomes of a job that did not end well.
    fn failed(&self, serial: u64, failure: Failure) {
        let mut state = self.state();
        let Some(place) = state.jobs.iter().position(|job| job.serial == serial) else {
            // taken back while it was under way, or done at the last moment
            return;
        };
        let refusals = if failure == Failure::Refused { state.refusals + 1 } else { state.refusals };
        if failure == Failure::Refused {
            // the whole queue waits, longer each time
            state.refusals = refusals;
            state.held_back_until = Some(Instant::now() + Duration::from_secs(60) * 2u32.pow(refusals.min(5) - 1));
        }
        let job = &mut state.jobs[place];
        let most = if failure == Failure::Refused { MOST_REFUSALS } else { MOST_ATTEMPTS };
        job.attempts += u32::from(failure != Failure::Stopped);
        let again = match failure {
            // whoever stopped it said what is to become of it
            Failure::Stopped => {
                if job.state == JobState::Running {
                    job.state = JobState::Waiting;
                }
                drop(state);
                self.tell();
                self.wake.notify_waiters();
                return;
            }
            Failure::Network | Failure::Refused => job.attempts < most,
            Failure::Broken => job.attempts < 2,
            Failure::Unavailable | Failure::Storage | Failure::NoRoom => false,
        };
        if again {
            job.state = JobState::Waiting;
            job.not_before = Some(Instant::now() + Duration::from_secs(10) * 2u32.pow(job.attempts.min(6)));
        } else if job.kind == Kind::Pinned {
            job.state = JobState::Failed(failure);
        } else {
            let id = job.track.id.clone();
            state.given_up.insert(id);
            state.drop_jobs(|job| job.serial == serial);
            state.replan();
        }
        drop(state);
        let _ = self.changed();
    }
}

fn chosen(ids: Option<&HashSet<String>>, job: &Job) -> bool {
    ids.is_none_or(|ids| ids.contains(&job.track.id))
}

fn restart(job: &mut Job) {
    job.state = JobState::Waiting;
    job.attempts = 0;
    job.not_before = None;
}

#[cfg(test)]
mod tests;
