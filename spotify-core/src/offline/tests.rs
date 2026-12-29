// SPDX-License-Identifier: GPL-3.0-or-later

use super::{
    smart::tests::heard as heard_song,
    store::tests::{kept, track},
    *,
};
use std::{
    fs,
    sync::atomic::{AtomicUsize, Ordering},
};

const A: &str = "aaaaaaaaaaa";
const B: &str = "bbbbbbbbbbb";
const C: &str = "ccccccccccc";
const D: &str = "ddddddddddd";

/// A service made up of what the tests want of it.
#[derive(Default)]
struct Fake {
    /// how long the audio of every song is
    bytes: u64,
    /// failures to give, by song, one for each try
    failures: Mutex<HashMap<String, Vec<Failure>>>,
    /// songs whose audio stops after the first chunk until this is taken away
    stuck: Arc<Mutex<HashSet<String>>>,
    opened: Mutex<Vec<(String, Vec<u64>)>>,
    reads: Arc<Mutex<Vec<(String, u64)>>>,
    at_once: Arc<AtomicUsize>,
    most_at_once: Arc<AtomicUsize>,
    no_lyrics: Mutex<bool>,
    damaged: Mutex<bool>,
}

struct FakeSong {
    id: String,
    bytes: u64,
    format: StreamFormat,
    stuck: Arc<Mutex<HashSet<String>>>,
    reads: Arc<Mutex<Vec<(String, u64)>>>,
    at_once: Arc<AtomicUsize>,
}

impl Drop for FakeSong {
    fn drop(&mut self) {
        self.at_once.fetch_sub(1, Ordering::SeqCst);
    }
}

fn format(itag: u64) -> StreamFormat {
    StreamFormat {
        itag,
        codec: "Opus",
        container: "WebM",
        bitrate: 128_000,
        sample_rate: 48_000,
        channels: 2,
        artwork_url: None,
        loudness_db: Some(2.0),
        offline: false,
    }
}

impl Stream for FakeSong {
    fn length(&self) -> u64 {
        self.bytes
    }

    fn duration_ms(&self) -> u64 {
        200_000
    }

    fn extension(&self) -> &'static str {
        "webm"
    }

    fn format(&self) -> &StreamFormat {
        &self.format
    }

    async fn read(&self, start: u64, end: u64) -> Result<Arc<[u8]>, Failure> {
        self.reads.lock().unwrap().push((self.id.clone(), start));
        tokio::time::sleep(Duration::from_millis(5)).await;
        while start > 0 && self.stuck.lock().unwrap().contains(&self.id) {
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
        Ok((start..=end).map(|at| at as u8).collect())
    }
}

impl Source for Fake {
    type Audio = FakeSong;

    async fn open(&self, id: &str, ladder: &'static [u64]) -> Result<FakeSong, Failure> {
        self.opened.lock().unwrap().push((id.to_owned(), ladder.to_vec()));
        if let Some(failure) = self.failures.lock().unwrap().get_mut(id).and_then(Vec::pop) {
            return Err(failure);
        }
        let now = self.at_once.fetch_add(1, Ordering::SeqCst) + 1;
        self.most_at_once.fetch_max(now, Ordering::SeqCst);
        Ok(FakeSong {
            id: id.to_owned(),
            bytes: self.bytes,
            format: format(ladder[0]),
            stuck: Arc::clone(&self.stuck),
            reads: Arc::clone(&self.reads),
            at_once: Arc::clone(&self.at_once),
        })
    }

    async fn is_whole(&self, path: PathBuf) -> bool {
        !*self.damaged.lock().unwrap() && fs::metadata(path).is_ok_and(|found| found.len() == self.bytes)
    }

    async fn image(&self, _: &str) -> Result<Vec<u8>, Failure> {
        Ok(b"\x89PNG cover".to_vec())
    }

    async fn lyrics(&self, track: &Track, _: &LyricSources) -> (Option<Lyrics>, bool) {
        if *self.no_lyrics.lock().unwrap() {
            return (None, false);
        }
        let reply = json!({"timed": true, "lines": [{"text": track.title, "startMs": 0}]}).to_string();
        (Some(Lyrics { reply, external: false, duration_ms: 200_000 }), true)
    }
}

struct Rig {
    directory: tempfile::TempDir,
    offline: Arc<Offline>,
    source: Arc<Fake>,
    workers: Vec<tokio::task::JoinHandle<()>>,
}

impl Rig {
    fn new(bytes: u64) -> Self {
        Self::with(Fake { bytes, ..Fake::default() })
    }

    fn with(source: Fake) -> Self {
        let mut rig = Self {
            directory: tempfile::tempdir().unwrap(),
            offline: Arc::default(),
            source: Arc::new(source),
            workers: Vec::new(),
        };
        rig.start();
        rig
    }

    fn start(&mut self) {
        self.offline.open(self.directory.path()).unwrap();
        for _ in 0..WORKERS {
            let work = Arc::clone(&self.offline).work(Arc::clone(&self.source), Duration::from_millis(1));
            self.workers.push(tokio::spawn(work));
        }
    }

    async fn restart(&mut self) {
        for worker in self.workers.drain(..) {
            worker.abort();
            let _ = worker.await;
        }
        self.offline = Arc::default();
        self.start();
    }

    fn ask(&self, body: Value) -> Value {
        self.offline.request(&body).unwrap()
    }

    fn configure(&self, config: Value) {
        self.ask(json!({"operation": "configure", "config": config}));
    }

    fn save(&self, ids: &[&str]) {
        let songs: Vec<Track> = ids.iter().map(|id| with_cover(id)).collect();
        self.ask(json!({"operation": "save", "songs": songs}));
    }

    /// the songs that are kept, by hand and by themselves
    fn kept(&self) -> (Vec<String>, Vec<String>) {
        let list = self.ask(json!({"operation": "list"}));
        let of = |pinned: bool| {
            let mut ids: Vec<String> = list["entries"].as_array().unwrap().iter()
                .filter(|entry| entry["pinned"] == pinned)
                .map(|entry| entry["id"].as_str().unwrap().to_owned()).collect();
            ids.sort();
            ids
        };
        (of(true), of(false))
    }

    fn jobs(&self) -> Vec<Value> {
        self.offline.status()["jobs"].as_array().unwrap().clone()
    }

    async fn until(&self, what: &str, done: impl Fn(&Self) -> bool) {
        for _ in 0..1_000 {
            if done(self) {
                return;
            }
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
        panic!("never came to {what}: {}", self.offline.status());
    }

    fn parts(&self) -> usize {
        fs::read_dir(self.directory.path().join("audio")).unwrap()
            .filter(|file| file.as_ref().unwrap().path().extension().is_some_and(|name| name == "part")).count()
    }
}

fn with_cover(id: &str) -> Track {
    Track { artwork_url: Some("https://i.ytimg.com/a.jpg".into()), song: json!({"uri": id}), ..track(id) }
}

/// heard `plays` times lately, the last time now
fn favourite(id: &str, plays: u32) -> Value {
    let candidate = heard_song(id, plays, plays, 0);
    let mut song = serde_json::to_value(with_cover(id)).unwrap();
    song["plays"] = candidate.plays.into();
    song["recentPlays"] = candidate.recent_plays.into();
    song["lastPlayedAt"] = now_ms().into();
    song
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_song_kept_by_hand_comes_with_its_cover_and_lyrics_and_plays_from_the_disk() {
    let rig = Rig::new(CHUNK * 2 + 10);
    rig.save(&[A]);
    // nothing is fetched while the network may not be used
    tokio::time::sleep(Duration::from_millis(30)).await;
    assert!(rig.source.opened.lock().unwrap().is_empty());
    assert_eq!(rig.offline.status()["waitingFor"], "network");
    assert!(rig.offline.play(A).is_none());

    rig.configure(json!({"network": true}));
    rig.until("a kept song", |rig| rig.kept().0 == [A]).await;
    let (path, duration, format) = rig.offline.play(A).unwrap();
    let audio = fs::read(path).unwrap();
    assert_eq!(audio, (0..CHUNK * 2 + 10).map(|at| at as u8).collect::<Vec<_>>());
    assert_eq!((duration, format.itag, format.offline), (200_000, 774, true));
    assert_eq!(format.loudness_db, Some(2.0));

    let list = rig.ask(json!({"operation": "list"}));
    let entry = &list["entries"][0];
    assert_eq!(fs::read(entry["artworkPath"].as_str().unwrap()).unwrap(), b"\x89PNG cover");
    assert_eq!((&entry["lyrics"], &entry["song"]), (&json!("timed"), &json!({"uri": A})));
    let lyrics = rig.ask(json!({"operation": "lyrics", "id": A}));
    assert!(lyrics["reply"].as_str().unwrap().contains(&format!("Song {A}")));
    assert_eq!(rig.offline.status()["pinned"]["count"], 1);
    assert!(rig.jobs().is_empty());
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn formats_follow_the_preset_and_episodes_may_be_small() {
    let rig = Rig::new(10);
    rig.configure(json!({"network": true, "preset": 2, "podcastsSmall": true}));
    let mut episode = track(B);
    episode.podcast = true;
    rig.ask(json!({"operation": "save", "songs": [track(A), episode]}));
    rig.until("both songs", |rig| rig.kept().0.len() == 2).await;
    let mut opened = rig.source.opened.lock().unwrap().clone();
    opened.sort();
    assert_eq!(opened, [(A.to_owned(), vec![141, 140, 774, 251]), (B.to_owned(), vec![250, 249, 140])]);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn no_more_than_two_songs_are_fetched_at_once() {
    let rig = Rig::new(CHUNK * 3);
    let ids: Vec<String> = (0..8).map(|n| format!("song{n:07}")).collect();
    rig.save(&ids.iter().map(String::as_str).collect::<Vec<_>>());
    rig.configure(json!({"network": true}));
    rig.until("all songs", |rig| rig.kept().0.len() == 8).await;
    assert_eq!(rig.source.most_at_once.load(Ordering::SeqCst), 2);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_paused_song_goes_on_where_it_was_and_a_cancelled_one_leaves_nothing() {
    let rig = Rig::new(CHUNK * 2);
    rig.source.stuck.lock().unwrap().extend([A.to_owned(), B.to_owned()]);
    rig.configure(json!({"network": true}));
    rig.save(&[A, B]);
    rig.until("half of both", |rig| rig.jobs().iter().all(|job| job["received"] == CHUNK)).await;
    rig.ask(json!({"operation": "pause", "ids": [A]}));
    rig.ask(json!({"operation": "cancel", "ids": [B]}));
    rig.until("one paused job", |rig| rig.jobs().len() == 1 && rig.jobs()[0]["state"] == "paused").await;
    assert_eq!(rig.parts(), 1);

    rig.source.stuck.lock().unwrap().clear();
    rig.source.reads.lock().unwrap().clear();
    rig.ask(json!({"operation": "resume"}));
    rig.until("the paused song", |rig| rig.kept().0 == [A]).await;
    assert_eq!(*rig.source.reads.lock().unwrap(), [(A.to_owned(), CHUNK)]);
    assert_eq!(rig.parts(), 0);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn what_was_asked_for_is_fetched_after_a_restart_and_a_broken_part_is_not_used() {
    let mut rig = Rig::new(CHUNK * 2);
    rig.source.stuck.lock().unwrap().insert(A.to_owned());
    rig.configure(json!({"network": true}));
    rig.save(&[A, B]);
    rig.until("one song and a half", |rig| rig.kept().0 == [B] && rig.jobs()[0]["received"] == CHUNK).await;
    rig.source.stuck.lock().unwrap().clear();
    rig.ask(json!({"operation": "pause"}));
    rig.restart().await;
    assert_eq!(rig.parts(), 0);
    assert_eq!(rig.jobs()[0]["state"], "paused");
    assert_eq!(rig.kept().0, [B]);
    rig.source.reads.lock().unwrap().clear();
    rig.configure(json!({"network": true}));
    rig.ask(json!({"operation": "resume"}));
    rig.until("both songs", |rig| rig.kept().0 == [A, B]).await;
    assert_eq!(rig.source.reads.lock().unwrap()[0], (A.to_owned(), 0));
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn failures_are_told_and_refusals_hold_the_queue_back() {
    let rig = Rig::new(10);
    rig.source.failures.lock().unwrap().insert(A.into(), vec![Failure::Unavailable]);
    rig.source.failures.lock().unwrap().insert(B.into(), vec![Failure::Refused]);
    rig.configure(json!({"network": true}));
    rig.save(&[A]);
    rig.until("a failure", |rig| rig.jobs()[0]["state"] == "failed").await;
    assert_eq!(rig.jobs()[0]["error"], "unavailable");
    rig.save(&[B]);
    rig.until("a refusal", |rig| rig.offline.status()["waitingFor"] == "service").await;
    rig.save(&[C]);
    tokio::time::sleep(Duration::from_millis(30)).await;
    assert!(!rig.source.opened.lock().unwrap().iter().any(|(id, _)| id == C));
    // a page that does not decode is no song
    let rig = Rig::new(10);
    *rig.source.damaged.lock().unwrap() = true;
    rig.configure(json!({"network": true}));
    rig.save(&[A]);
    rig.until("a second try to come", |rig| rig.offline.state().jobs[0].attempts == 1).await;
    assert_eq!((rig.parts(), rig.kept().0.len()), (0, 0));
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn songs_heard_again_and_again_are_kept_within_the_limit() {
    let rig = Rig::new(1_000);
    let limit = |bytes: u64| rig.configure(json!({"network": true, "smart": true, "smartLimit": bytes}));
    limit(DEFAULT_LIMIT);
    let hear = |songs: &[(&str, u32)]| {
        let songs: Vec<Value> = songs.iter().map(|(id, plays)| favourite(id, *plays)).collect();
        rig.ask(json!({"operation": "heard", "songs": songs}));
    };
    hear(&[(A, 9), (B, 6), (C, 3), (D, 1)]);
    rig.until("the favourites", |rig| rig.kept().1 == [A, B, C]).await;
    assert!(rig.kept().0.is_empty());

    // kept by hand from now on, and no longer counted
    rig.save(&[C]);
    let one = rig.offline.status()["pinned"]["bytes"].as_u64().unwrap();
    limit(one + 10);
    assert_eq!(rig.kept(), (vec![C.to_owned()], vec![A.to_owned()]));
    limit(1);
    assert_eq!(rig.kept(), (vec![C.to_owned()], vec![]));
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_better_loved_song_takes_the_place_of_the_least_loved() {
    let rig = Rig::new(4_000_000);
    rig.configure(json!({"network": true, "smart": true, "smartLimit": 9_000_000}));
    let mut short = [favourite(A, 4), favourite(B, 3)];
    for song in &mut short {
        song["durationMs"] = 200_000.into();
    }
    rig.ask(json!({"operation": "heard", "songs": short}));
    rig.until("two songs", |rig| rig.kept().1 == [A, B]).await;
    rig.ask(json!({"operation": "heard", "songs": [favourite(A, 4), favourite(B, 3), favourite(C, 9)]}));
    rig.until("the newcomer", |rig| rig.kept().1 == [A, C]).await;
    // and one worth less than all of them stays out
    rig.ask(json!({"operation": "heard", "songs": [favourite(A, 4), favourite(B, 2), favourite(C, 9)]}));
    tokio::time::sleep(Duration::from_millis(50)).await;
    assert_eq!(rig.kept().1, [A, C]);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_song_taken_away_is_not_kept_again_before_it_is_heard_again() {
    let rig = Rig::new(100);
    rig.configure(json!({"network": true, "smart": true}));
    let songs = json!([favourite(A, 5), favourite(B, 5)]);
    rig.ask(json!({"operation": "heard", "songs": songs}));
    rig.until("both songs", |rig| rig.kept().1 == [A, B]).await;
    tokio::time::sleep(Duration::from_millis(3)).await;
    rig.ask(json!({"operation": "remove", "ids": [A]}));
    rig.ask(json!({"operation": "heard", "songs": songs}));
    tokio::time::sleep(Duration::from_millis(30)).await;
    assert_eq!(rig.kept().1, [B]);
    rig.save(&[C]);
    rig.until("one by hand", |rig| rig.kept().0 == [C]).await;
    rig.ask(json!({"operation": "clearSmart"}));
    assert_eq!(rig.kept(), (vec![C.to_owned()], vec![]));
    tokio::time::sleep(Duration::from_millis(3)).await;
    rig.ask(json!({"operation": "heard", "songs": [favourite(A, 6), songs[1]]}));
    rig.until("the song heard since", |rig| rig.kept().1 == [A]).await;
    rig.ask(json!({"operation": "clearAll"}));
    assert_eq!(rig.kept(), (vec![], vec![]));
    assert_eq!(fs::read_dir(rig.directory.path().join("audio")).unwrap().count(), 0);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_song_removed_while_it_plays_keeps_its_file_until_another_does() {
    let rig = Rig::new(100);
    rig.configure(json!({"network": true}));
    rig.save(&[A, B]);
    rig.until("both songs", |rig| rig.kept().0.len() == 2).await;
    let (path, ..) = rig.offline.play(A).unwrap();
    rig.ask(json!({"operation": "remove", "ids": [A]}));
    assert!(path.exists() && rig.offline.play(A).is_none() && path.exists());
    rig.offline.play(B).unwrap();
    assert!(!path.exists());

    // a file that went bad is fetched again
    let (path, ..) = rig.offline.play(B).unwrap();
    fs::write(&path, "x").unwrap();
    assert!(rig.offline.play(B).is_none());
    rig.until("a whole file", |rig| rig.offline.saved_audio(B).is_some()).await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn lyrics_that_could_not_be_had_are_filled_in_later() {
    let mut rig = Rig::new(100);
    *rig.source.no_lyrics.lock().unwrap() = true;
    rig.configure(json!({"network": true}));
    rig.save(&[A, B]);
    rig.until("both songs", |rig| rig.kept().0.len() == 2).await;
    let lyrics = |rig: &Rig, id: &str| rig.ask(json!({"operation": "lyrics", "id": id}));
    assert_eq!(lyrics(&rig, A), json!({}));
    // found while the song played
    let plain = json!({"timed": false, "lines": [{"text": "plain"}]}).to_string();
    let timed = json!({"timed": true, "lines": [{"text": "timed"}]}).to_string();
    let keep = |rig: &Rig, id: &str, reply: &str| {
        rig.ask(json!({"operation": "keepLyrics", "id": id, "lyrics": {"reply": reply, "external": false, "durationMs": 5}}))
    };
    assert_eq!(keep(&rig, A, &plain), json!({"kept": true}));
    assert_eq!(keep(&rig, A, &timed), json!({"kept": true}));
    // the worse do not take the place of the better
    assert_eq!(keep(&rig, A, &plain), json!({"kept": false}));
    assert_eq!(lyrics(&rig, A)["reply"], timed);
    assert_eq!(keep(&rig, D, &timed), json!({"kept": false}));

    // and the next start looks for the rest by itself, without the audio
    *rig.source.no_lyrics.lock().unwrap() = false;
    rig.restart().await;
    rig.source.opened.lock().unwrap().clear();
    rig.configure(json!({"network": true}));
    rig.until("lyrics", |rig| lyrics(rig, B)["timed"] == true).await;
    assert!(rig.source.opened.lock().unwrap().is_empty());
    assert_eq!(lyrics(&rig, A)["reply"], timed);
}

#[tokio::test]
async fn requests_are_carried_out_in_the_order_they_were_made_in() {
    let offline = Offline::default();
    let (first, second, third) = (offline.turn(), offline.turn(), offline.turn());
    let mut third = Box::pin(third.come());
    assert!(futures_now(&mut third).await.is_none());
    drop(first.come().await);
    assert!(futures_now(&mut third).await.is_none());
    drop(second);
    assert!(futures_now(&mut third).await.is_some());
    assert_eq!(offline.request(&json!({"operation": "save", "songs": []})), Err("closed"));
    assert_eq!(offline.request(&json!({"operation": "dance"})), Err("closed"));
}

async fn futures_now<F: Future + Unpin>(future: &mut F) -> Option<F::Output> {
    tokio::time::timeout(Duration::from_millis(5), future).await.ok()
}

#[tokio::test]
async fn a_watcher_hears_of_a_change() {
    let directory = tempfile::tempdir().unwrap();
    let offline = Arc::new(Offline::default());
    offline.open(directory.path()).unwrap();
    let seen = offline.watch(0).await["revision"].as_u64().unwrap();
    let watching = tokio::spawn({
        let offline = Arc::clone(&offline);
        async move { offline.watch(seen).await }
    });
    tokio::time::sleep(Duration::from_millis(10)).await;
    assert!(!watching.is_finished());
    offline.request(&json!({"operation": "save", "songs": [track(A)]})).unwrap();
    let status = watching.await.unwrap();
    assert_eq!(status["jobs"][0]["state"], "waiting");
    assert!(status["revision"].as_u64().unwrap() > seen);
}

#[test]
fn an_unreadable_store_is_told_and_what_is_there_plays_on_without_a_network() {
    let directory = tempfile::tempdir().unwrap();
    let (store, mut index) = Store::open(directory.path()).unwrap();
    index.entries.push(kept(&store, A, 50, true));
    store.save_index(&index).unwrap();
    let offline = Offline::default();
    assert_eq!(offline.open(directory.path()), Err("busy"));
    assert_eq!(offline.status()["problem"], "busy");
    drop(store);
    offline.open(directory.path()).unwrap();
    // never configured, never online
    assert!(offline.play(A).is_some());
}

#[tokio::test]
async fn the_service_plays_what_is_kept_without_asking_anybody() {
    let directory = tempfile::tempdir().unwrap();
    let (store, mut index) = Store::open(directory.path()).unwrap();
    index.entries.push(kept(&store, A, 50, false));
    store.save_index(&index).unwrap();
    drop(store);
    let music = crate::youtube::YoutubeMusic::new(None).unwrap();
    music.offline().open(directory.path()).unwrap();
    let whole = Duration::from_millis(200);
    let song = tokio::time::timeout(whole, music.media(A, crate::youtube::Quality::Aac)).await.unwrap();
    let (media, duration, format) = song.unwrap();
    assert!(media.is_local() && format.offline && duration == 200_000);
    assert!(tokio::time::timeout(whole, music.small_media(A)).await.unwrap().unwrap().is_local());
}

/// Keeps a public song as a guest, all the way from the service to the disk.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
#[ignore = "requires public YouTube network access and SWIFTIFY_TEST_YOUTUBE_ID"]
async fn a_public_song_is_kept_whole() {
    let id = std::env::var("SWIFTIFY_TEST_YOUTUBE_ID").unwrap();
    let directory = tempfile::tempdir().unwrap();
    let music = Arc::new(crate::youtube::YoutubeMusic::new(None).unwrap());
    let offline = Arc::clone(music.offline());
    offline.open(directory.path()).unwrap();
    let work = Arc::clone(&offline).work(Arc::new(fetch::Service(Arc::clone(&music))), PACE);
    let _worker = tokio::spawn(work);
    offline.request(&json!({"operation": "configure", "config": {"network": true}})).unwrap();
    let song = Track { artwork_url: Some(format!("https://i.ytimg.com/vi/{id}/hqdefault.jpg")), ..track(&id) };
    offline.request(&json!({"operation": "save", "songs": [song]})).unwrap();
    for _ in 0..600 {
        let status = offline.status();
        if offline.saved_audio(&id).is_some() || status["jobs"][0]["state"] == "failed" {
            break;
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    println!("{}\n{}", offline.status(), offline.list());
    let (path, duration, format) = offline.saved_audio(&id).expect("a kept song");
    let decoder = crate::file_playback::PlaybackMedia::File(path).open(Default::default()).unwrap().decoder;
    let rate = u64::from(rodio::Source::sample_rate(&decoder)) * u64::from(rodio::Source::channels(&decoder));
    let heard = decoder.count() as u64 * 1_000 / rate;
    println!("itag {} {duration} ms, decoded {heard} ms", format.itag);
    assert!(heard.abs_diff(duration) < 1_500);
    assert!(offline.list()["entries"][0]["artworkPath"].is_string());
}
