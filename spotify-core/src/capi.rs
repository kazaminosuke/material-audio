/*
 * Swiftify, a spotify player for desktop
 * Copyright (C) 2026  shred0s
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

//! a plain c abi over `SpotifyCore` for the linux qt front end. the header is
//! `include/swiftify_core.h`.
//!
//! swift-bridge ran the async calls on a runtime of its own. here the core owns
//! one, and an async call returns at once: its result is queued as a completion
//! and a byte is written to a socket whose other end the front end watches, so
//! results are collected on the caller's own thread and nothing calls back into
//! c++ from a tokio worker.
//!
//! strings crossing the boundary are nul-terminated utf-8. any string this file
//! hands out is owned by the caller and released with `swiftify_string_free`.
//! a null error string means success.

#[cfg(unix)]
use std::{
    io::Write,
    os::{fd::AsRawFd, unix::net::UnixStream},
};
use std::{
    collections::{HashMap, VecDeque, hash_map::Entry},
    ffi::{CStr, CString, c_char, c_int, c_void},
    future::Future,
    ptr,
    sync::{Arc, Mutex, OnceLock},
    time::Duration,
};

use tokio::{runtime::{Builder, Runtime}, sync::{oneshot, watch}};

use swiftify_native_audio::media::MediaCancellation;

use crate::{SpotifyCore, equalizer_frequencies, file_playback::PlaybackMedia, lastfm::{LastFm, LastFmError}, offline, youtube::{self, YoutubeMusic}};

/// two workers are plenty for one session's network traffic, and keep the
/// process from starting a thread per core for a music player.
const RUNTIME_WORKER_THREADS: usize = 2;

fn runtime() -> &'static Runtime {
    static RUNTIME: OnceLock<Runtime> = OnceLock::new();
    RUNTIME.get_or_init(|| {
        Builder::new_multi_thread()
            .worker_threads(RUNTIME_WORKER_THREADS)
            .thread_name("swiftify-core")
            .enable_all()
            .build()
            .expect("failed to start the spotify core runtime")
    })
}

struct Completion {
    request_id: u64,
    ok: bool,
    payload: CString,
}

/// what the front end asked to be called with when a completion is queued,
/// from whichever thread queued it (`swiftify_core_set_completion_callback`)
struct Waker {
    callback: extern "C" fn(*mut c_void),
    context: *mut c_void,
}

// SAFETY: the front end hands over a callback that may be called from any
// thread, with a context it keeps alive until it takes the callback back.
unsafe impl Send for Waker {}

struct CompletionQueue {
    pending: Mutex<VecDeque<Completion>>,
    /// written to whenever a completion is queued
    #[cfg(unix)]
    notifier: UnixStream,
    /// the end the front end polls. kept here so the descriptor lives exactly
    /// as long as anything can still queue a completion.
    #[cfg(unix)]
    receiver: UnixStream,
    /// called instead, by a front end that asked for that (windows, ios)
    waker: Mutex<Option<Waker>>,
}

impl CompletionQueue {
    fn new() -> std::io::Result<Self> {
        #[cfg(unix)]
        let (notifier, receiver) = {
            let (notifier, receiver) = UnixStream::pair()?;
            notifier.set_nonblocking(true)?;
            receiver.set_nonblocking(true)?;
            (notifier, receiver)
        };
        Ok(Self {
            pending: Mutex::new(VecDeque::new()),
            #[cfg(unix)]
            notifier,
            #[cfg(unix)]
            receiver,
            waker: Mutex::new(None),
        })
    }

    fn push(&self, request_id: u64, result: Result<String, String>) {
        let (ok, payload) = match result {
            Ok(value) => (true, value),
            Err(error) => (false, error),
        };
        let completion = Completion {
            request_id,
            ok,
            payload: c_string_lossy(payload),
        };
        if let Ok(mut pending) = self.pending.lock() {
            pending.push_back(completion);
        }
        // held while calling, so taking the callback back waits for a call
        // under way
        if let Ok(waker) = self.waker.lock()
            && let Some(waker) = waker.as_ref()
        {
            // nobody reads the socket then, and iOS may take it from a
            // suspended app, after which writing to it could end the process
            (waker.callback)(waker.context);
            return;
        }
        // a full socket already has unread bytes waiting, which wakes the
        // reader just the same, so a would-block write needs no retry.
        #[cfg(unix)]
        let _ = (&self.notifier).write(&[1]);
    }

    fn pop(&self) -> Option<Completion> {
        self.pending.lock().ok()?.pop_front()
    }
}

/// the handle the front end holds.
pub struct SwiftifyCore {
    core: Arc<SpotifyCore>,
    music: Option<Arc<YoutubeMusic>>,
    completions: Arc<CompletionQueue>,
    closing: watch::Sender<bool>,
    youtube_requests: Arc<Mutex<YoutubeRequests>>,
    lastfm: Arc<LastFm>,
}

type YoutubeRequests = HashMap<u64, Option<oneshot::Sender<()>>>;

struct PendingYoutubeRequest {
    id: u64,
    requests: Arc<Mutex<YoutubeRequests>>,
}

impl Drop for PendingYoutubeRequest {
    fn drop(&mut self) {
        self.requests.lock().unwrap_or_else(std::sync::PoisonError::into_inner).remove(&self.id);
    }
}

/// Every request ends in one completion, or its caller waits forever: one
/// whose task panics is answered as the task is dropped.
struct Answer {
    completions: Arc<CompletionQueue>,
    request_id: u64,
    owed: bool,
}

impl Answer {
    fn give(mut self, result: Result<String, String>) {
        self.owed = false;
        self.completions.push(self.request_id, result);
    }

    /// the core is closing: nobody waits any more
    fn withdraw(mut self) {
        self.owed = false;
    }
}

impl Drop for Answer {
    fn drop(&mut self) {
        if self.owed {
            self.completions.push(self.request_id, Err("the request stopped unexpectedly".to_owned()));
        }
    }
}

impl SwiftifyCore {
    fn spawn<F, T>(&self, request_id: u64, operation: impl FnOnce(Arc<SpotifyCore>) -> F)
    where
        F: Future<Output = Result<T, String>> + Send + 'static,
        T: Into<String>,
    {
        let answer = Answer { completions: Arc::clone(&self.completions), request_id, owed: true };
        let future = operation(Arc::clone(&self.core));
        let mut closing = self.closing.subscribe();
        runtime().spawn(async move {
            if *closing.borrow_and_update() {
                return answer.withdraw();
            }
            tokio::select! {
                biased;
                _ = closing.changed() => answer.withdraw(),
                result = future => answer.give(result.map(Into::into)),
            }
        });
    }
}

struct Unit;

impl From<Unit> for String {
    fn from(_: Unit) -> Self {
        String::new()
    }
}

fn c_string_lossy(value: String) -> CString {
    CString::new(value).unwrap_or_else(|error| {
        let mut bytes = error.into_vec();
        bytes.retain(|byte| *byte != 0);
        CString::new(bytes).unwrap_or_default()
    })
}

fn into_raw(value: String) -> *mut c_char {
    c_string_lossy(value).into_raw()
}

fn error_string(result: Result<(), String>) -> *mut c_char {
    match result {
        Ok(()) => ptr::null_mut(),
        Err(error) => into_raw(error),
    }
}

/// # Safety
/// `value` is null or a nul-terminated string valid for this call.
unsafe fn read_str(value: *const c_char) -> Result<String, String> {
    if value.is_null() {
        return Err("a required string was missing".to_owned());
    }
    // SAFETY: the caller guarantees a valid nul-terminated string.
    unsafe { CStr::from_ptr(value) }
        .to_str()
        .map(str::to_owned)
        .map_err(|_| "a string was not valid utf-8".to_owned())
}

/// # Safety
/// `handle` is null or a live pointer from `swiftify_core_new`.
unsafe fn handle<'a>(handle: *const SwiftifyCore) -> Option<&'a SwiftifyCore> {
    // SAFETY: the caller guarantees the pointer is null or live.
    unsafe { handle.as_ref() }
}

const MISSING_CORE: &str = "the spotify core is not available";

/// a new core, or null if its completion socket could not be created.
#[unsafe(no_mangle)]
pub extern "C" fn swiftify_core_new() -> *mut SwiftifyCore {
    let Ok(completions) = CompletionQueue::new() else {
        return ptr::null_mut();
    };
    Box::into_raw(Box::new(SwiftifyCore {
        core: Arc::new(SpotifyCore::new()),
        music: YoutubeMusic::new(youtube_cache()).ok().map(Arc::new),
        completions: Arc::new(completions),
        closing: watch::Sender::new(false),
        youtube_requests: Arc::new(Mutex::new(HashMap::new())),
        lastfm: Arc::default(),
    }))
}

fn youtube_cache() -> Option<std::path::PathBuf> {
    use std::path::PathBuf;
    let cache = std::env::var_os("XDG_CACHE_HOME").map(PathBuf::from)
        .filter(|path| path.is_absolute())
        .or_else(|| std::env::var_os("HOME").map(PathBuf::from)
            // An iOS app may not write at the top of its container.
            .filter(|path| path.is_absolute())
            .map(|home| home.join(if cfg!(target_os = "ios") { "Library/Caches" } else { ".cache" })))?;
    Some(cache.join("swiftify").join("youtube-player"))
}

/// # Safety
/// `core` is null or a pointer from `swiftify_core_new` that is not used again.
/// Cancel async operations. Blocking reads may finish after the handle closes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_free(core: *mut SwiftifyCore) {
    if core.is_null() {
        return;
    }
    // SAFETY: the caller hands back ownership of a pointer from `swiftify_core_new`.
    let core = unsafe { Box::from_raw(core) };
    core.closing.send_replace(true);
    core.core.speaker.stop(true);
    core.core.disconnect();
}

/// the descriptor that becomes readable when a completion is waiting. the
/// caller drains it and then calls `swiftify_core_take_completion` until it
/// returns false. it stays open until `swiftify_core_free`.
///
/// # Safety
/// `core` is null or live.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_completion_fd(core: *const SwiftifyCore) -> c_int {
    #[cfg(unix)]
    {
        // SAFETY: forwarded from the caller.
        unsafe { handle(core) }
            .map(|core| core.completions.receiver.as_raw_fd())
            .unwrap_or(-1)
    }
    // no descriptor to poll here: swiftify_core_set_completion_callback
    #[cfg(not(unix))]
    {
        let _ = core;
        -1
    }
}

/// `callback(context)` is called, from whichever thread finished the call,
/// each time a completion is queued; null takes it back, waiting for a call
/// under way to return. for where there is no descriptor to poll (windows).
///
/// # Safety
/// `core` is null or live; `context` stays valid until the callback is taken
/// back or `core` is freed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_set_completion_callback(
    core: *const SwiftifyCore,
    callback: Option<extern "C" fn(*mut c_void)>,
    context: *mut c_void,
) {
    // SAFETY: forwarded from the caller.
    let Some(core) = (unsafe { handle(core) }) else {
        return;
    };
    if let Ok(mut waker) = core.completions.waker.lock() {
        *waker = callback.map(|callback| Waker { callback, context });
    }
}

/// takes the oldest finished async call. `payload` receives the call's value on
/// success (lyrics json, or an empty string) or its error message, and must be
/// freed with `swiftify_string_free`.
///
/// # Safety
/// `core` is null or live; the out pointers are valid for writes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_take_completion(
    core: *const SwiftifyCore,
    request_id: *mut u64,
    ok: *mut bool,
    payload: *mut *mut c_char,
) -> bool {
    // SAFETY: forwarded from the caller.
    let Some(core) = (unsafe { handle(core) }) else {
        return false;
    };
    if request_id.is_null() || ok.is_null() || payload.is_null() {
        return false;
    }
    let Some(completion) = core.completions.pop() else {
        return false;
    };
    // SAFETY: the caller guarantees the out pointers are writable.
    unsafe {
        *request_id = completion.request_id;
        *ok = completion.ok;
        *payload = completion.payload.into_raw();
    }
    true
}

/// # Safety
/// `value` is null or a string returned by this library, not yet freed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_string_free(value: *mut c_char) {
    if !value.is_null() {
        // SAFETY: every string handed out came from `CString::into_raw`.
        drop(unsafe { CString::from_raw(value) });
    }
}

macro_rules! async_call {
    // `prepare` runs at the call, on the caller's thread, before the work is
    // handed to the runtime: what has to happen in the order calls are made
    ($(#[$doc:meta])* $name:ident($($arg:ident),*) => |$core:ident| prepare { $($prepare:tt)* } run $body:expr) => {
        $(#[$doc])*
        ///
        /// # Safety
        /// `core` is null or live; string arguments are null or valid.
        #[unsafe(no_mangle)]
        pub unsafe extern "C" fn $name(
            core: *const SwiftifyCore,
            request_id: u64,
            $($arg: *const c_char),*
        ) {
            // SAFETY: forwarded from the caller.
            let Some(handle) = (unsafe { handle(core) }) else {
                return;
            };
            $(
                // SAFETY: forwarded from the caller.
                let $arg = match unsafe { read_str($arg) } {
                    Ok(value) => value,
                    Err(error) => {
                        handle.completions.push(request_id, Err(error));
                        return;
                    }
                };
            )*
            #[allow(unused_variables)]
            let $core = &handle.core;
            $($prepare)*
            handle.spawn(request_id, move |$core| async move { $body });
        }
    };
    ($(#[$doc:meta])* $name:ident($($arg:ident),*) => |$core:ident| $body:expr) => {
        async_call!($(#[$doc])* $name($($arg),*) => |$core| prepare {} run $body);
    };
}

async_call!(
    /// opens a session with the access token and builds the player. completes
    /// with the login to reconnect with (swiftify_core_connect_stored).
    swiftify_core_connect(access_token, client_id) => |core| {
        core.connect_returning_login(access_token, client_id).await
    }
);
async_call!(
    /// opens a session with a login an earlier connection completed with: no
    /// token is spent. completes with the login to keep from then on.
    swiftify_core_connect_stored(login, client_id) => |core| {
        core.connect_stored(login, client_id).await
    }
);
/// Plays a Spotify or YouTube Music track through the native audio engine.
///
/// # Safety
/// `core` is null or live; `uri` is null or a valid nul-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_play_track(
    core: *const SwiftifyCore, request_id: u64, uri: *const c_char,
) {
    unsafe { play_track(core, request_id, uri, PlayAnswer::Nothing, 0) }
}

/// Plays a YouTube Music track, optionally preferring AAC at the highest offered quality.
///
/// # Safety
/// `core` is null or live; `uri` is null or a valid nul-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_youtube_play_track(
    core: *const SwiftifyCore, request_id: u64, uri: *const c_char, prefer_aac: bool,
) {
    let quality = if prefer_aac { youtube::Quality::Aac } else { youtube::Quality::Auto };
    unsafe { play_track(core, request_id, uri, PlayAnswer::Itag(quality), 0) }
}

/// Plays a YouTube Music track with a format preference: 0 automatic (highest
/// offered, Opus first), 1 AAC first, 2 smallest stream. The completion payload
/// is JSON describing the format that is streamed: itag, codec, container,
/// bitrate (bits per second), sampleRate and channels.
///
/// # Safety
/// `core` is null or live; `uri` is null or a valid nul-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_youtube_play(
    core: *const SwiftifyCore, request_id: u64, uri: *const c_char, quality: u32,
) {
    unsafe { play_track(core, request_id, uri, PlayAnswer::Format(youtube::Quality::from_code(quality)), 0) }
}

/// Like `swiftify_core_youtube_play`, overlapping the song with the file or
/// YouTube Music song playing now over up to `fade_ms`: an equal-power
/// crossfade. Plays it plainly when nothing such is sounding.
///
/// # Safety
/// `core` is null or live; `uri` is null or a valid nul-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_youtube_crossfade(
    core: *const SwiftifyCore, request_id: u64, uri: *const c_char, quality: u32, fade_ms: u32,
) {
    unsafe {
        play_track(core, request_id, uri, PlayAnswer::Format(youtube::Quality::from_code(quality)), fade_ms)
    }
}

#[derive(Clone, Copy)]
enum PlayAnswer {
    Nothing,
    Itag(youtube::Quality),
    Format(youtube::Quality),
}

unsafe fn play_track(
    core: *const SwiftifyCore, request_id: u64, uri: *const c_char, answer: PlayAnswer, fade_ms: u32,
) {
    let Some(handle) = (unsafe { handle(core) }) else { return };
    let uri = match unsafe { read_str(uri) } {
        Ok(uri) => uri,
        Err(error) => return handle.completions.push(request_id, Err(error)),
    };
    let music = handle.music.clone();
    let ticket = handle.core.begin_playback_request();
    handle.spawn(request_id, move |core| async move {
        if !matches!(answer, PlayAnswer::Nothing) || uri.starts_with("youtube:") {
            let video_id = youtube::track_id(&uri).ok_or_else(|| youtube::YoutubeError::InvalidRequest.to_string())?;
            let music = music.ok_or_else(|| youtube::YoutubeError::Network.to_string())?;
            let quality = match answer {
                PlayAnswer::Itag(quality) | PlayAnswer::Format(quality) => quality,
                PlayAnswer::Nothing => youtube::Quality::Auto,
            };
            let fade = Duration::from_millis(u64::from(fade_ms));
            let format = core.play_youtube_as(&music, video_id, ticket, quality, fade).await?;
            Ok(match answer {
                PlayAnswer::Nothing => String::new(),
                PlayAnswer::Itag(_) => format.itag.to_string(),
                PlayAnswer::Format(_) => serde_json::to_string(&format).map_err(|error| error.to_string())?,
            })
        } else {
            if let Some(music) = music { music.begin_prefetch(); }
            core.play_track_as(uri, ticket).await?;
            Ok(String::new())
        }
    });
}

/// Warms the next queued YouTube Music track at `quality`, or cancels warming on null.
///
/// # Safety
/// `core` is null or live; `uri` is null or a valid nul-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_youtube_preload_quality(
    core: *const SwiftifyCore, uri: *const c_char, quality: u32,
) {
    let Some(handle) = (unsafe { handle(core) }) else { return };
    let Some(music) = handle.music.clone() else { return };
    let ticket = music.begin_prefetch();
    let Some(id) = (unsafe { read_str(uri) }).ok().and_then(|uri| youtube::track_id(&uri).map(str::to_owned))
        else { return };
    let quality = youtube::Quality::from_code(quality);
    let mut closing = handle.closing.subscribe();
    let automix = handle.core.automix();
    runtime().spawn(async move {
        if *closing.borrow_and_update() { return; }
        tokio::select! {
            biased;
            _ = closing.changed() => {},
            _ = music.prefetch(id, quality, ticket, automix) => {},
        }
    });
}

/// Warms the next queued YouTube Music track at automatic quality, or cancels warming on null.
///
/// # Safety
/// `core` is null or live; `uri` is null or a valid nul-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_youtube_preload(
    core: *const SwiftifyCore, uri: *const c_char,
) {
    unsafe { swiftify_core_youtube_preload_quality(core, uri, 0) }
}

/// Sets the locale preference ("ja" / "en") for YouTube Music metadata requests.
///
/// # Safety
/// `core` is null or live; `language` is null or a valid nul-terminated UTF-8 string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_youtube_set_locale(
    core: *const SwiftifyCore, language: *const c_char,
) {
    let Some(handle) = (unsafe { handle(core) }) else { return };
    let Some(music) = handle.music.as_ref() else { return };
    if let Ok(lang) = unsafe { read_str(language) } {
        music.set_locale(&lang);
    }
}

fn cancellable_youtube_read(operation: Option<&str>) -> bool {
    matches!(
        operation,
        Some("lyrics" | "fallback_lyrics" | "playlist" | "liked" | "album" | "artist" | "search" | "home" | "radio")
    )
}

#[cfg(test)]
#[test]
fn cancelling_youtube_pages_never_opts_in_account_mutations() {
    for operation in ["lyrics", "fallback_lyrics", "playlist", "liked", "album", "artist", "search", "home", "radio"] {
        assert!(cancellable_youtube_read(Some(operation)), "{operation}");
    }
    for operation in [
        "like", "dislike", "unlike", "save", "unsave", "recordHistory", "historyRemove",
        "playlistCreate", "playlistUpdate", "playlistDelete", "playlistAdd", "playlistRemove",
        "playlistMove", "playlistSave", "playlistUnsave", "albumSave", "albumUnsave",
        "artistSubscribe", "artistUnsubscribe", "account", "unknown", "",
    ] {
        assert!(!cancellable_youtube_read(Some(operation)), "{operation}");
    }
    assert!(!cancellable_youtube_read(None));
}

/// Executes a catalogue operation and returns its normalized JSON.
///
/// # Safety
/// `core` is null or live; `json` is null or a valid nul-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_youtube_request(
    core: *const SwiftifyCore, request_id: u64, json: *const c_char,
) {
    let Some(handle) = (unsafe { handle(core) }) else { return };
    let input = match unsafe { read_str(json) } {
        Ok(input) if input.len() <= 32_768 => input,
        _ => return handle.completions.push(request_id, Err(youtube::YoutubeError::InvalidRequest.to_string())),
    };
    let body: serde_json::Value = match serde_json::from_str(&input) {
        Ok(body) => body,
        Err(_) => return handle.completions.push(request_id, Err(youtube::YoutubeError::InvalidRequest.to_string())),
    };
    let cancellable = cancellable_youtube_read(body["operation"].as_str());
    let music = handle.music.clone();
    let operation = async move {
        let music = music.ok_or_else(|| youtube::YoutubeError::Network.to_string())?;
        music.catalogue(body).await.map(|result| result.to_string()).map_err(|error| error.to_string())
    };
    // Cancellation is exposed only for explicitly allowed reads. Mutations still
    // deliver their original completion even if a caller asks to cancel them.
    if !cancellable {
        handle.spawn(request_id, |_| operation);
        return;
    }
    let Some(cancelled) = register_cancellable(handle, request_id) else { return };
    let pending = PendingYoutubeRequest { id: request_id, requests: Arc::clone(&handle.youtube_requests) };
    handle.spawn(request_id, |_| async move {
        let _pending = pending;
        tokio::select! {
            biased;
            _ = cancelled => Err("YouTube Music read request cancelled.".to_owned()),
            result = operation => result,
        }
    });
}

/// Runs one Last.fm operation (lastfm.rs) and returns its JSON. An error is one
/// of its words, never a sentence.
///
/// # Safety
/// `core` is null or live; `json` is null or a valid nul-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_lastfm_request(
    core: *const SwiftifyCore, request_id: u64, json: *const c_char,
) {
    let Some(handle) = (unsafe { handle(core) }) else { return };
    let body = unsafe { read_str(json) }.ok().filter(|input| input.len() <= 32_768)
        .and_then(|input| serde_json::from_str::<serde_json::Value>(&input).ok());
    let Some(body) = body else {
        return handle.completions.push(request_id, Err(LastFmError::InvalidRequest.code().to_owned()));
    };
    let lastfm = Arc::clone(&handle.lastfm);
    handle.spawn(request_id, |_| async move {
        lastfm.run(body).await.map(|result| result.to_string()).map_err(|error| error.code().to_owned())
    });
}

/// Keeps songs for offline playing in `directory` from now on, and goes on
/// with what was left to fetch as soon as `swiftify_core_offline_request` has
/// configured it. Returns null, or why it cannot be used as one word: "busy"
/// while another process has it open, "newer" when a later version wrote it,
/// "storage", or "invalid". Reads the disk, briefly.
///
/// # Safety
/// `core` is null or live; `directory` is null or a valid nul-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_offline_open(core: *const SwiftifyCore, directory: *const c_char) -> *mut c_char {
    let opened = (|| {
        let music = unsafe { handle(core) }.and_then(|handle| Some((handle, handle.music.as_ref()?)));
        let directory = unsafe { read_str(directory) }.ok().map(std::path::PathBuf::from);
        let (handle, music) = music.ok_or("invalid")?;
        let directory = directory.filter(|directory| directory.is_absolute()).ok_or("invalid")?;
        let offline = music.offline();
        offline.open(&directory)?;
        let source = Arc::new(offline::fetch::Service(Arc::clone(music)));
        for _ in 0..offline::WORKERS {
            let work = Arc::clone(offline).work(Arc::clone(&source), offline::PACE);
            let mut closing = handle.closing.subscribe();
            runtime().spawn(async move {
                tokio::select! {
                    _ = closing.wait_for(|closing| *closing) => {}
                    _ = work => {}
                }
            });
        }
        Ok::<_, &str>(())
    })();
    error_string(opened.map_err(str::to_owned))
}

/// Carries out one operation on what is kept offline (offline/mod.rs) and
/// returns its JSON; an error is one word. Operations that change something
/// take effect in the order of these calls. "watch" answers once the state is
/// no longer the one whose revision it names.
///
/// # Safety
/// `core` is null or live; `json` is null or a valid nul-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_offline_request(
    core: *const SwiftifyCore, request_id: u64, json: *const c_char,
) {
    // a play history of thousands of songs, each with its description
    const MAX_REQUEST: usize = 32 * 1024 * 1024;
    let Some(handle) = (unsafe { handle(core) }) else { return };
    let input = unsafe { read_str(json) }.ok().filter(|input| input.len() <= MAX_REQUEST);
    let (Some(input), Some(music)) = (input, &handle.music) else {
        return handle.completions.push(request_id, Err("invalid".to_owned()));
    };
    let offline = Arc::clone(music.offline());
    // its place in the order is taken here, before any worker runs
    let turn = offline.turn();
    handle.spawn(request_id, |_| async move {
        let turn = turn.come().await;
        let body = serde_json::from_str::<serde_json::Value>(&input).map_err(|_| "invalid".to_owned())?;
        if body["operation"] == "watch" {
            drop(turn);
            return Ok(offline.watch(body["revision"].as_u64().unwrap_or(0)).await.to_string());
        }
        tokio::task::spawn_blocking(move || {
            let _turn = turn;
            offline.request(&body).map(|reply| reply.to_string()).map_err(str::to_owned)
        })
        .await
        .map_err(|_| "failed".to_owned())?
    });
}

/// Makes `request_id` cancellable. Every request has to end in a completion,
/// or its caller waits forever: an ID already in use is answered with an
/// error at once, and a lock poisoned by an earlier panic is still used.
fn register_cancellable(handle: &SwiftifyCore, request_id: u64) -> Option<oneshot::Receiver<()>> {
    let (cancel, cancelled) = oneshot::channel();
    let mut requests = handle.youtube_requests.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
    match requests.entry(request_id) {
        Entry::Vacant(entry) => {
            entry.insert(Some(cancel));
            Some(cancelled)
        }
        Entry::Occupied(_) => {
            drop(requests);
            handle.completions.push(request_id, Err("request id already in use".to_owned()));
            None
        }
    }
}

/// Cancels a supported read-only YouTube Music request by completion ID.
///
/// # Safety
/// `core` is null or live.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_youtube_cancel_request(core: *const SwiftifyCore, request_id: u64) {
    let Some(handle) = (unsafe { handle(core) }) else { return };
    let pending = handle.youtube_requests.lock().unwrap_or_else(std::sync::PoisonError::into_inner)
        .get_mut(&request_id).and_then(Option::take);
    if let Some(cancel) = pending {
        let _ = cancel.send(());
    }
}

/// A song as a speech model hears it: base64 of 16-bit little-endian samples,
/// one channel at 16 kHz, of at most its first fifteen minutes. `song` is a
/// YouTube Music song's URI or a file's path. Can be cancelled with
/// `swiftify_core_youtube_cancel_request`.
///
/// # Safety
/// `core` is null or live; `song` is null or a valid nul-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_hear(core: *const SwiftifyCore, request_id: u64, song: *const c_char) {
    let Some(handle) = (unsafe { handle(core) }) else { return };
    let song = match unsafe { read_str(song) } {
        Ok(song) => song,
        Err(error) => return handle.completions.push(request_id, Err(error)),
    };
    let Some(cancelled) = register_cancellable(handle, request_id) else { return };
    let pending = PendingYoutubeRequest { id: request_id, requests: Arc::clone(&handle.youtube_requests) };
    let music = handle.music.clone();
    handle.spawn(request_id, |_| async move {
        use base64::Engine;

        let _pending = pending;
        let input = MediaCancellation::default();
        let _stop = youtube::CancelInput(Some(input.clone()));
        let operation = async move {
            let media = if song.starts_with("youtube:") {
                let id = youtube::track_id(&song).ok_or_else(|| youtube::YoutubeError::InvalidRequest.to_string())?;
                let music = music.ok_or_else(|| youtube::YoutubeError::Network.to_string())?;
                music.small_media(id).await.map_err(|error| error.to_string())?
            } else {
                PlaybackMedia::File(song.into())
            };
            tokio::task::spawn_blocking(move || {
                let samples = crate::hearing::hear(&media, &input)?;
                let bytes: Vec<u8> = samples.into_iter().flat_map(i16::to_le_bytes).collect();
                Ok(base64::engine::general_purpose::STANDARD.encode(bytes))
            })
            .await
            .map_err(|_| "could not hear the song".to_owned())?
        };
        tokio::select! {
            biased;
            _ = cancelled => Err("cancelled".to_owned()),
            result = operation => result,
        }
    });
}

/// Identifies a song from transient mono `f32` microphone audio using a
/// Shazam-compatible acoustic fingerprint. Copies `samples` on the calling
/// thread; can be cancelled with `swiftify_core_youtube_cancel_request`.
///
/// # Safety
/// `core` is null or live; `samples` points to `count` readable `f32` values
/// (when `count > 0`); `locale` is null or a valid nul-terminated UTF-8 string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_recognize_audio(
    core: *const SwiftifyCore,
    request_id: u64,
    samples: *const f32,
    count: usize,
    sample_rate: u32,
    locale: *const c_char,
) {
    const MAX_INPUT_SAMPLES: usize = 192_000 * 15;
    let Some(handle) = (unsafe { handle(core) }) else { return };
    if samples.is_null() || count == 0 {
        return handle.completions.push(request_id, Err("no audio samples provided".to_owned()));
    }
    if count > MAX_INPUT_SAMPLES {
        return handle.completions.push(request_id, Err("audio sample buffer exceeds maximum length".to_owned()));
    }
    let pcm = unsafe { std::slice::from_raw_parts(samples, count) }.to_vec();
    let locale = if locale.is_null() {
        "en".to_owned()
    } else {
        match unsafe { read_str(locale) } {
            Ok(text) => text,
            Err(_) => "en".to_owned(),
        }
    };
    let Some(cancelled) = register_cancellable(handle, request_id) else { return };
    let pending = PendingYoutubeRequest { id: request_id, requests: Arc::clone(&handle.youtube_requests) };
    handle.spawn(request_id, |_| async move {
        let _pending = pending;
        let operation = crate::recognition::recognize_audio(pcm, sample_rate, locale);
        tokio::select! {
            biased;
            _ = cancelled => Err("cancelled".to_owned()),
            result = operation => result,
        }
    });
}

/// Validates and sets a consented YouTube Music session in this process. The
/// empty string signs out. A later call replaces one still being validated,
/// which then ends as superseded. The caller owns any OS keychain storage.
///
/// # Safety
/// `core` is null or live; `json` is null or a valid nul-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_youtube_set_session(
    core: *const SwiftifyCore, request_id: u64, json: *const c_char,
) {
    let Some(handle) = (unsafe { handle(core) }) else { return };
    let input = match unsafe { read_str(json) } {
        Ok(input) if input.len() <= 32_768 => input,
        _ => return handle.completions.push(request_id, Err(youtube::YoutubeError::InvalidRequest.to_string())),
    };
    // taken here, in the order of the calls: two workers may start them the
    // other way round, and a sign-out must not lose to the sign-in before it
    let music = handle.music.clone().map(|music| (music.begin_session_change(), music));
    handle.spawn(request_id, move |core| async move {
        let (turn, music) = music.ok_or_else(|| youtube::YoutubeError::Network.to_string())?;
        match music.set_session(&input, turn).await {
            Some(result) => result.map_err(|error| error.to_string())?,
            None => return Err(crate::SUPERSEDED.to_owned()),
        }
        core.stop_youtube();
        Ok(Unit)
    });
}
async_call!(
    /// rebuilds the audio output and keeps the session.
    swiftify_core_restart_audio_output() => |core| {
        core.restart_audio_output().await.map(|()| Unit)
    }
);

/// Seeks on a worker and reports completion with the given request ID.
///
/// # Safety
/// `core` is null or a live core.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_seek_async(
    core: *const SwiftifyCore,
    request_id: u64,
    position_ms: u32,
) {
    // SAFETY: forwarded from the caller.
    let Some(handle) = (unsafe { handle(core) }) else { return };
    let ticket = handle.core.begin_seek();
    handle.spawn(request_id, move |core| async move {
        tokio::task::spawn_blocking(move || core.seek_as(position_ms, ticket))
            .await
            .map_err(|error| format!("seek worker failed: {error}"))?
            .map(|()| Unit)
    });
}

/// starts a preloaded track and overlaps it with the one already playing.
///
/// # Safety
/// `core` is null or live; `spotify_uri` is a nul-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_crossfade_track(
    core: *const SwiftifyCore,
    request_id: u64,
    spotify_uri: *const c_char,
    duration_ms: u32,
) {
    // SAFETY: forwarded from the caller.
    let Some(handle) = (unsafe { handle(core) }) else {
        return;
    };
    // SAFETY: forwarded from the caller.
    let spotify_uri = match unsafe { read_str(spotify_uri) } {
        Ok(uri) => uri,
        Err(error) => {
            handle.completions.push(request_id, Err(error));
            return;
        }
    };
    let ticket = handle.core.begin_playback_request();
    handle.spawn(request_id, move |core| async move {
        core.crossfade_track_as(spotify_uri, duration_ms, ticket)
            .await
            .map(|()| Unit)
    });
}

/// prepares the active player, and optionally the standby player, without starting a track.
///
/// # Safety
/// `core` is null or live; `spotify_uri` is a nul-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_preload_track(
    core: *const SwiftifyCore,
    spotify_uri: *const c_char,
    preload_standby: c_int,
) -> *mut c_char {
    // SAFETY: forwarded from the caller.
    let Some(handle) = (unsafe { handle(core) }) else {
        return into_raw(MISSING_CORE.to_owned());
    };
    // SAFETY: forwarded from the caller.
    match unsafe { read_str(spotify_uri) }
        .and_then(|uri| handle.core.preload_track(uri, preload_standby != 0))
    {
        Ok(()) => ptr::null_mut(),
        Err(error) => into_raw(error),
    }
}
async_call!(
    /// plays a music file from anywhere on disk; replaced by a later play
    /// call, as above
    swiftify_core_play_file(path) => |core| prepare {
        let ticket = core.begin_playback_request();
    } run {
        core.play_file_as(path, ticket, Duration::ZERO).await.map(|()| Unit)
    }
);

/// Plays a music file, overlapping it with the file or YouTube Music song
/// playing now over up to `fade_ms` (see `swiftify_core_youtube_crossfade`).
///
/// # Safety
/// `core` is null or live; `path` is null or a valid nul-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_crossfade_file(
    core: *const SwiftifyCore, request_id: u64, path: *const c_char, fade_ms: u32,
) {
    let Some(handle) = (unsafe { handle(core) }) else { return };
    let path = match unsafe { read_str(path) } {
        Ok(path) => path,
        Err(error) => return handle.completions.push(request_id, Err(error)),
    };
    let ticket = handle.core.begin_playback_request();
    handle.spawn(request_id, move |core| async move {
        core.play_file_as(path, ticket, Duration::from_millis(u64::from(fade_ms))).await.map(|()| Unit)
    });
}
async_call!(
    /// completes with the lyrics as json.
    swiftify_core_lyrics_json(spotify_uri) => |core| {
        core.lyrics_json(spotify_uri).await
    }
);
async_call!(
    /// completes with a playlist's songs as json, read through the session.
    swiftify_core_playlist_json(playlist_uri) => |core| {
        core.playlist_json(playlist_uri).await
    }
);
async_call!(
    /// completes with an artist's top songs as json, read through the session.
    swiftify_core_artist_top_tracks_json(artist_uri) => |core| {
        core.artist_top_tracks_json(artist_uri).await
    }
);

/// what a music file's tags say, as json (crate::local::LocalTags), or null
/// with `*error` set. an embedded cover is written into `artwork_dir`. it
/// needs no core and may be called from any thread.
///
/// # Safety
/// `path` and `artwork_dir` are null or valid strings; `error` is null or
/// valid for a write.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_read_local_tags(
    path: *const c_char,
    artwork_dir: *const c_char,
    error: *mut *mut c_char,
) -> *mut c_char {
    let fail = |message: String| {
        if !error.is_null() {
            // SAFETY: the caller guarantees `error` is writable.
            unsafe { *error = into_raw(message) };
        }
        ptr::null_mut()
    };
    // SAFETY: forwarded from the caller.
    let path = match unsafe { read_str(path) } {
        Ok(path) => path,
        Err(message) => return fail(message),
    };
    // SAFETY: forwarded from the caller.
    let artwork_dir = (!artwork_dir.is_null())
        .then(|| unsafe { read_str(artwork_dir) })
        .transpose();
    let artwork_dir = match artwork_dir {
        Ok(directory) => directory.map(std::path::PathBuf::from),
        Err(message) => return fail(message),
    };
    match crate::local::read_tags(std::path::Path::new(&path), artwork_dir.as_deref()) {
        Ok(tags) => match serde_json::to_string(&tags) {
            Ok(json) => into_raw(json),
            Err(message) => fail(message.to_string()),
        },
        Err(message) => fail(message),
    }
}

/// the lyrics kept in a music file, as LRC, TTML or plain text, or null with
/// none. it needs no core and may be called from any thread.
///
/// # Safety
/// `path` is null or a valid string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_read_local_lyrics(path: *const c_char) -> *mut c_char {
    // SAFETY: forwarded from the caller.
    let lyrics = unsafe { read_str(path) }
        .ok()
        .and_then(|path| crate::local::read_lyrics(std::path::Path::new(&path)));
    lyrics.map_or(ptr::null_mut(), into_raw)
}

/// writes edits (crate::local::TagEdits, as json) into a music file's tags,
/// with `artwork` (`artwork_len` bytes of an image, or null) as its front
/// cover. returns null on success, or an error message to free. the file is
/// left as it was if anything fails. needs no core and may be called from
/// any thread.
///
/// # Safety
/// `path` and `edits` are null or valid strings; `artwork` is null or valid
/// for `artwork_len` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_write_local_tags(
    path: *const c_char,
    edits: *const c_char,
    artwork: *const u8,
    artwork_len: usize,
) -> *mut c_char {
    // SAFETY: forwarded from the caller.
    let (path, edits) = match unsafe { (read_str(path), read_str(edits)) } {
        (Ok(path), Ok(edits)) => (path, edits),
        (Err(message), _) | (_, Err(message)) => return into_raw(message),
    };
    let edits: crate::local::TagEdits = match serde_json::from_str(&edits) {
        Ok(edits) => edits,
        Err(message) => return into_raw(format!("the edits could not be read: {message}")),
    };
    if !artwork.is_null() && artwork_len > crate::local::MAX_COVER_BYTES {
        return into_raw("the cover is too large".to_owned());
    }
    let artwork = (!artwork.is_null() && artwork_len > 0)
        // SAFETY: the caller guarantees `artwork_len` readable bytes.
        .then(|| unsafe { std::slice::from_raw_parts(artwork, artwork_len) });
    error_string(crate::local::write_tags(
        std::path::Path::new(&path),
        &edits,
        artwork,
    ))
}

/// # Safety
/// `core` is null or live.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_disconnect(core: *const SwiftifyCore) {
    // SAFETY: forwarded from the caller.
    if let Some(core) = unsafe { handle(core) } {
        core.core.disconnect();
    }
}

macro_rules! fallible_call {
    ($name:ident($($arg:ident: $ty:ty),*) => |$core:ident| $body:expr) => {
        /// returns null on success, or an error message to free.
        ///
        /// # Safety
        /// `core` is null or live.
        #[unsafe(no_mangle)]
        pub unsafe extern "C" fn $name(core: *const SwiftifyCore $(, $arg: $ty)*) -> *mut c_char {
            // SAFETY: forwarded from the caller.
            match unsafe { handle(core) } {
                Some(handle) => {
                    let $core = &handle.core;
                    error_string($body)
                }
                None => into_raw(MISSING_CORE.to_owned()),
            }
        }
    };
}

fallible_call!(swiftify_core_play() => |core| core.play());
fallible_call!(swiftify_core_pause() => |core| core.pause());
fallible_call!(swiftify_core_seek(position_ms: u32) => |core| core.seek(position_ms));
fallible_call!(swiftify_core_set_volume(volume: f32) => |core| core.set_volume(volume));
fallible_call!(swiftify_core_set_stream_quality(kbps: u32) => |core| core.set_stream_quality(kbps));
fallible_call!(swiftify_core_set_volume_normalization(enabled: bool) => |core| core.set_volume_normalization(enabled));
fallible_call!(swiftify_core_set_replay_gain(prefer_album: bool, preamp_db: f32, untagged_db: f32) => |core| core.set_replay_gain_policy(prefer_album, preamp_db, untagged_db));
/// keeps streamed songs in `path`, up to `limit_bytes`; an empty path keeps
/// none. applies the next time playback connects. returns null on success, or
/// an error message to free.
///
/// # Safety
/// `core` is null or live; `path` is a nul-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_set_audio_cache(
    core: *const SwiftifyCore,
    path: *const c_char,
    limit_bytes: u64,
) -> *mut c_char {
    // SAFETY: forwarded from the caller.
    let Some(handle) = (unsafe { handle(core) }) else {
        return into_raw(MISSING_CORE.to_owned());
    };
    // SAFETY: forwarded from the caller.
    match unsafe { read_str(path) } {
        Ok(path) => error_string(handle.core.set_audio_cache(path, limit_bytes)),
        Err(error) => into_raw(error),
    }
}
fallible_call!(swiftify_core_set_playback_shaping(tempo: f32, pitch_semitones: f32, preserves_pitch: bool)
    => |core| core.set_playback_shaping(tempo, pitch_semitones, preserves_pitch));
fallible_call!(swiftify_core_set_preamp_gain(gain_db: f32) => |core| core.set_preamp_gain(gain_db));
fallible_call!(swiftify_core_set_skip_silence(enabled: bool) => |core| {
    core.set_skip_silence(enabled);
    Ok::<(), String>(())
});
fallible_call!(swiftify_core_set_automix(wanted: bool) => |core| {
    core.set_automix(wanted);
    Ok::<(), String>(())
});

/// The file that plays next, so that how it opens is known by its turn.
///
/// # Safety
/// `core` is null or live; `path` is a valid nul-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_prepare_file(core: *const SwiftifyCore, path: *const c_char) {
    let Some(handle) = (unsafe { handle(core) }) else { return };
    if let Ok(path) = unsafe { read_str(path) } {
        handle.core.prepare_file(path);
    }
}

/// Where the song playing is last heard, in ms, once that is known; 0 before.
///
/// # Safety
/// `core` is null or live.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_last_sound_ms(core: *const SwiftifyCore) -> u64 {
    (unsafe { handle(core) }).map_or(0, |handle| handle.core.last_sound_ms())
}
fallible_call!(swiftify_core_set_analysis(waveform: bool, tempo: bool) => |core| {
    core.set_analysis(waveform, tempo);
    Ok::<(), String>(())
});

/// the waveform and tempo of the song playing, as JSON: `generation` (which
/// song), `bucketMs`, `peaks` (base64, a byte a bar: 0 not heard yet, else
/// 1–255 from -48 dBFS to full scale), `bpm` (or null), `complete` (every bar
/// is known) and `tempoComplete` (the whole song went into `bpm`).
/// returns a string to free, or null without a core.
///
/// # Safety
/// `core` is null or live.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_analysis(core: *const SwiftifyCore) -> *mut c_char {
    use base64::{Engine, engine::general_purpose::STANDARD};
    // SAFETY: forwarded from the caller.
    let Some(handle) = (unsafe { handle(core) }) else {
        return std::ptr::null_mut();
    };
    let snapshot = handle.core.analysis();
    into_raw(
        serde_json::json!({
            "generation": snapshot.generation,
            "bucketMs": crate::analysis::BUCKET_MS,
            "peaks": STANDARD.encode(&snapshot.peaks),
            "bpm": snapshot.bpm,
            "complete": snapshot.complete,
            "tempoComplete": snapshot.tempo_complete,
        })
        .to_string(),
    )
}
fallible_call!(swiftify_core_set_vocal_reduction(strength: f32)
    => |core| core.set_vocal_reduction(strength));
fallible_call!(swiftify_core_set_channel_mix(balance: f32, mono: bool, swap: bool, crossfeed: u32)
    => |core| core.set_channel_mix(balance, mono, swap, crossfeed.min(255) as u8));

/// a parametric equalizer profile: `count` filters of four floats each
/// (kind, frequency in Hz, gain in dB, Q), kind 0 peaking, 1 low shelf,
/// 2 high shelf, 3 low pass, 4 high pass. returns null on success, or an
/// error message to free.
///
/// # Safety
/// `core` is null or live; `bands` points to `count * 4` floats, or is null
/// when `count` is 0.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_set_parametric_eq(
    core: *const SwiftifyCore,
    preamp_db: f32,
    bands: *const f32,
    count: usize,
) -> *mut c_char {
    let Some(core) = (unsafe { handle(core) }) else {
        return into_raw(MISSING_CORE.to_owned());
    };
    let filters: Vec<[f32; 4]> = if count == 0 {
        Vec::new()
    } else if bands.is_null() {
        return into_raw("parametric filters were missing".to_owned());
    } else {
        // SAFETY: the caller guarantees `count * 4` readable floats.
        unsafe { std::slice::from_raw_parts(bands, count.saturating_mul(4)) }
            .as_chunks::<4>().0.to_vec()
    };
    match core.core.set_parametric_eq(preamp_db, &filters) {
        Ok(()) => ptr::null_mut(),
        Err(error) => into_raw(error),
    }
}

/// returns null on success, or an error message to free.
///
/// # Safety
/// `core` is null or live; `gains_db` points to `count` floats.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_set_equalizer(
    core: *const SwiftifyCore,
    gains_db: *const f32,
    count: usize,
) -> *mut c_char {
    // SAFETY: forwarded from the caller.
    let Some(core) = (unsafe { handle(core) }) else {
        return into_raw(MISSING_CORE.to_owned());
    };
    if gains_db.is_null() {
        return into_raw("equalizer gains were missing".to_owned());
    }
    // SAFETY: the caller guarantees `count` readable floats.
    let gains = unsafe { std::slice::from_raw_parts(gains_db, count) }.to_vec();
    error_string(core.core.set_equalizer(gains))
}

macro_rules! query {
    ($name:ident -> $ty:ty, $fallback:expr, |$core:ident| $body:expr) => {
        /// # Safety
        /// `core` is null or live.
        #[unsafe(no_mangle)]
        pub unsafe extern "C" fn $name(core: *const SwiftifyCore) -> $ty {
            // SAFETY: forwarded from the caller.
            match unsafe { handle(core) } {
                Some(handle) => {
                    let $core = &handle.core;
                    $body
                }
                None => $fallback,
            }
        }
    };
}

#[derive(Default)]
#[repr(C)]
pub struct SwiftifyPlaybackClock {
    revision: u64,
    position_ms: u32,
    duration_ms: u32,
    submitted_ms: u32,
    latency_ms: u32,
    flags: u32,
}

/// # Safety
/// `core` is null or live, and `output` is null or writable for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_playback_clock(
    core: *const SwiftifyCore,
    output: *mut SwiftifyPlaybackClock,
) -> bool {
    // SAFETY: forwarded from the caller.
    let Some(handle) = (unsafe { handle(core) }) else { return false };
    if output.is_null() {
        return false;
    }
    let clock = handle.core.playback_clock();
    let flags = u32::from(clock.local)
        | (u32::from(clock.latency_ms.is_some()) << 1)
        | (u32::from(clock.drained) << 2)
        | (u32::from(clock.input_error) << 3)
        | (u32::from(clock.refused) << 4);
    // SAFETY: the caller supplies writable memory and need not initialize it.
    unsafe {
        output.write(SwiftifyPlaybackClock {
            revision: clock.revision,
            position_ms: clock.position_ms,
            duration_ms: clock.duration_ms,
            submitted_ms: clock.submitted_ms,
            latency_ms: clock.latency_ms.unwrap_or_default(),
            flags,
        });
    }
    true
}

#[unsafe(no_mangle)]
pub extern "C" fn swiftify_core_speaker_default_port() -> u16 {
    crate::lan_speaker::DEFAULT_PORT
}

/// Start only on a specific private IPv4 interface. Returns an ephemeral
/// pairing invitation or null, never app credentials.
///
/// # Safety
/// `core` is null or live. The caller frees the returned string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_speaker_start(core: *const SwiftifyCore, ip: u32, ipad_only: bool) -> *mut c_char {
    // SAFETY: same contract, with no error out-parameter.
    unsafe { swiftify_core_speaker_start_at(core, ip, swiftify_core_speaker_default_port(), ipad_only, ptr::null_mut()) }
}

/// # Safety
/// Same as speaker_start; busy is null or a writable bool for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_speaker_start_at(
    core: *const SwiftifyCore, ip: u32, port: u16, ipad_only: bool, busy: *mut bool,
) -> *mut c_char {
    // SAFETY: both pointers satisfy the caller contract.
    let busy = unsafe { busy.as_mut() };
    // SAFETY: core is null or live by contract.
    let result = unsafe { handle(core) }.map(|h| h.core.speaker.start_at(ip.into(), port, ipad_only));
    if let Some(busy) = busy {
        *busy = matches!(&result, Some(Err(e)) if e.kind() == std::io::ErrorKind::AddrInUse);
    }
    result.and_then(Result::ok).map(into_raw).unwrap_or(ptr::null_mut())
}

/// Resume only on the exact saved private endpoint after explicit consent.
///
/// # Safety
/// `core` is null or live; `offer` is null or a valid nul-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_speaker_resume(core: *const SwiftifyCore, offer: *const c_char, ipad_only: bool) -> bool {
    // SAFETY: same contract, with no error out-parameter.
    unsafe { swiftify_core_speaker_resume_checked(core, offer, ipad_only, ptr::null_mut()) }
}

/// # Safety
/// Same as speaker_resume; busy is null or a writable bool for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_speaker_resume_checked(
    core: *const SwiftifyCore, offer: *const c_char, ipad_only: bool, busy: *mut bool,
) -> bool {
    // SAFETY: pointers satisfy the caller contract.
    let mut busy = unsafe { busy.as_mut() };
    if let Some(flag) = busy.as_deref_mut() { *flag = false; }
    // SAFETY: core is null or live by contract.
    let Some(handle) = (unsafe { handle(core) }) else { return false };
    if offer.is_null() { return false; }
    // SAFETY: borrowed for this call; nothing is retained by the core.
    let Ok(offer) = (unsafe { CStr::from_ptr(offer) }).to_str() else { return false };
    let result = handle.core.speaker.resume(offer, ipad_only);
    if let Some(flag) = busy {
        *flag = matches!(&result, Err(e) if e.kind() == std::io::ErrorKind::AddrInUse);
    }
    result.is_ok()
}

/// # Safety
/// `core` is null or live.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_speaker_stop(core: *const SwiftifyCore, muted: bool) {
    // SAFETY: forwarded from the caller.
    if let Some(handle) = unsafe { handle(core) } { handle.core.speaker.stop(muted); }
}

/// # Safety
/// `core` is null or live.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_speaker_adjust(core: *const SwiftifyCore, pc: u8, ipad: u8, trim_ms: i32) {
    // SAFETY: forwarded from the caller.
    if let Some(handle) = unsafe { handle(core) } { handle.core.speaker.adjust(pc, ipad, trim_ms); }
}

query!(swiftify_core_speaker_status -> u32, 0, |core| core.speaker.status());
query!(swiftify_core_session_is_valid -> bool, false, |core| core.session_is_valid());
query!(swiftify_core_audio_output_stalled -> bool, false, |core| core.audio_output_stalled());
query!(swiftify_core_playback_position_ms -> u32, 0, |core| core.playback_position_ms());
query!(swiftify_core_playback_duration_ms -> u32, 0, |core| core.playback_duration_ms());
query!(swiftify_core_take_end_of_track -> bool, false, |core| core.take_end_of_track());
query!(swiftify_core_volume -> f32, 0.75, |core| core.volume());
query!(swiftify_core_output_rate -> u32, 0, |core| core.output_rate());

/// # Safety
/// `core` is null or live.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_set_spectrum_enabled(
    core: *const SwiftifyCore,
    enabled: bool,
) {
    // SAFETY: forwarded from the caller.
    if let Some(core) = unsafe { handle(core) } {
        core.core.set_spectrum_enabled(enabled);
    }
}

/// copies up to `capacity` band levels (0...1) into `out` and returns how many
/// were written. allocates nothing, so it is safe to call every frame.
///
/// # Safety
/// `core` is null or live; `out` points to `capacity` writable floats.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_spectrum_levels(
    core: *const SwiftifyCore,
    out: *mut f32,
    capacity: usize,
) -> usize {
    // SAFETY: forwarded from the caller.
    let Some(core) = (unsafe { handle(core) }) else {
        return 0;
    };
    if out.is_null() {
        return 0;
    }
    // SAFETY: the caller guarantees `capacity` writable floats.
    let out = unsafe { std::slice::from_raw_parts_mut(out, capacity) };
    core.core.copy_spectrum_levels(out)
}

/// the equalizer's centre frequencies in hz, in band order. returns how many
/// were written.
///
/// # Safety
/// `out` points to `capacity` writable floats.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_equalizer_frequencies(out: *mut f32, capacity: usize) -> usize {
    if out.is_null() {
        return 0;
    }
    let frequencies = equalizer_frequencies();
    let count = frequencies.len().min(capacity);
    // SAFETY: the caller guarantees `capacity` writable floats.
    unsafe { std::slice::from_raw_parts_mut(out, count) }.copy_from_slice(&frequencies[..count]);
    count
}

/// audio another program plays, handed over as it plays (live_input.rs)
pub struct SwiftifyLiveBuffer {
    buffer: Arc<crate::live_input::LiveBuffer>,
    rate: u32,
    channels: u32,
}

/// a buffer for interleaved f32 audio at `rate` and `channels`. it outlives
/// any core it plays through; free it with `swiftify_live_buffer_free`.
#[unsafe(no_mangle)]
pub extern "C" fn swiftify_live_buffer_new(rate: u32, channels: u32) -> *mut SwiftifyLiveBuffer {
    Box::into_raw(Box::new(SwiftifyLiveBuffer {
        buffer: Arc::new(crate::live_input::LiveBuffer::new(rate, channels)),
        rate,
        channels,
    }))
}

/// # Safety
/// `buffer` is null or a pointer from `swiftify_live_buffer_new` that is not
/// used again.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_live_buffer_free(buffer: *mut SwiftifyLiveBuffer) {
    if !buffer.is_null() {
        // SAFETY: the caller hands back ownership.
        drop(unsafe { Box::from_raw(buffer) });
    }
}

/// adds `count` interleaved samples. safe to call from any thread, such as
/// the one recording them.
///
/// # Safety
/// `buffer` is null or live; `samples` points to `count` floats.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_live_buffer_push(
    buffer: *const SwiftifyLiveBuffer,
    samples: *const f32,
    count: usize,
) {
    // SAFETY: forwarded from the caller.
    let Some(buffer) = (unsafe { buffer.as_ref() }) else {
        return;
    };
    if samples.is_null() || count == 0 {
        return;
    }
    // SAFETY: the caller guarantees `count` readable floats.
    buffer
        .buffer
        .push(unsafe { std::slice::from_raw_parts(samples, count) });
}

/// plays what is pushed into `buffer` through the equalizer and the spectrum,
/// in place of whatever played; one already playing carries on. returns null
/// on success, or an error message to free.
///
/// # Safety
/// `core` and `buffer` are null or live.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_play_live(
    core: *const SwiftifyCore,
    buffer: *const SwiftifyLiveBuffer,
) -> *mut c_char {
    // SAFETY: forwarded from the caller.
    let Some(core) = (unsafe { handle(core) }) else {
        return into_raw(MISSING_CORE.to_owned());
    };
    // SAFETY: forwarded from the caller.
    let Some(buffer) = (unsafe { buffer.as_ref() }) else {
        return into_raw("the live buffer was missing".to_owned());
    };
    error_string(core.core.play_live(Arc::clone(&buffer.buffer), buffer.rate, buffer.channels))
}

/// hands `count` interleaved stereo samples, heard at `output_gain` of their
/// full level, to the spectrum alone, for audio another program plays to the
/// speakers itself. safe to call from any thread, such as the one recording.
///
/// # Safety
/// `core` is null or live; `samples` points to `count` floats.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_analyse_live(
    core: *const SwiftifyCore,
    samples: *const f32,
    count: usize,
    output_gain: f32,
) {
    // SAFETY: forwarded from the caller.
    let Some(core) = (unsafe { handle(core) }) else {
        return;
    };
    if samples.is_null() || count == 0 {
        return;
    }
    // SAFETY: the caller guarantees `count` readable floats.
    core.core
        .analyse_live(unsafe { std::slice::from_raw_parts(samples, count) }, f64::from(output_gain));
}

/// # Safety
/// `core` is null or live.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_core_stop_live(core: *const SwiftifyCore) {
    // SAFETY: forwarded from the caller.
    if let Some(core) = unsafe { handle(core) } {
        core.core.stop_live();
    }
}

#[cfg(test)]
mod tests {
    #[cfg(unix)]
    use std::io::Read;
    use std::time::Duration;

    use super::*;

    fn wait_for_completion(core: *const SwiftifyCore) -> (u64, bool, String) {
        let fd = unsafe { swiftify_core_completion_fd(core) };
        #[cfg(unix)]
        let mut reader = {
            assert!(fd >= 0);
            unsafe { &(&*core).completions.receiver }
        };
        #[cfg(not(unix))]
        assert_eq!(fd, -1);

        for _ in 0..200 {
            #[cfg(unix)]
            {
                let mut byte = [0; 16];
                let _ = reader.read(&mut byte);
            }
            let mut request_id = 0;
            let mut ok = true;
            let mut payload = ptr::null_mut();
            if unsafe {
                swiftify_core_take_completion(core, &mut request_id, &mut ok, &mut payload)
            } {
                let text = unsafe { CStr::from_ptr(payload) }
                    .to_string_lossy()
                    .into_owned();
                unsafe { swiftify_string_free(payload) };
                return (request_id, ok, text);
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        panic!("no completion arrived");
    }

    #[test]
    fn an_async_call_without_a_session_completes_with_its_error() {
        let core = swiftify_core_new();
        let uri = CString::new("spotify:track:4uLU6hMCjMI75M1A2tKUQC").unwrap();
        unsafe { swiftify_core_play_track(core, 7, uri.as_ptr()) };

        let (request_id, ok, payload) = wait_for_completion(core);
        assert_eq!(request_id, 7);
        assert!(!ok);
        assert!(!payload.is_empty());
        unsafe { swiftify_core_free(core) };
    }

    #[test]
    fn a_cancellable_request_always_completes() {
        let core = swiftify_core_new();
        let handle = unsafe { &*core };
        // a panic elsewhere poisoned the table of cancellable requests
        let requests = Arc::clone(&handle.youtube_requests);
        let _ = std::thread::spawn(move || {
            let _held = requests.lock().unwrap();
            panic!("poison");
        })
        .join();
        assert!(register_cancellable(handle, 3).is_some());
        // the same id again is answered at once instead of left waiting
        assert!(register_cancellable(handle, 3).is_none());
        let (request_id, ok, payload) = wait_for_completion(core);
        assert_eq!((request_id, ok), (3, false));
        assert!(payload.contains("already in use"), "{payload}");
        unsafe { swiftify_core_free(core) };
    }

    #[test]
    fn a_request_whose_task_panics_still_completes() {
        let core = swiftify_core_new();
        let handle = unsafe { &*core };
        handle.spawn(5, |_| async {
            if true {
                panic!("a bug while reading a reply");
            }
            Ok(Unit)
        });
        let (request_id, ok, payload) = wait_for_completion(core);
        assert_eq!((request_id, ok), (5, false));
        assert!(!payload.is_empty());
        unsafe { swiftify_core_free(core) };
    }

    /// The iPad withdraws work as fast as songs are skipped: before it is
    /// known, while it runs and after it ended.
    #[test]
    fn racing_cancellations_answer_every_request_exactly_once() {
        const REQUESTS: u64 = 300;
        let core = swiftify_core_new();
        let address = core as usize;
        let song = CString::new("/nonexistent/song.flac").unwrap();
        let cancelling: Vec<_> = (0..3).map(|_| std::thread::spawn(move || {
            for id in 0..REQUESTS {
                unsafe { swiftify_core_youtube_cancel_request(address as *const SwiftifyCore, id) };
                std::thread::yield_now();
            }
        })).collect();
        for id in 0..REQUESTS {
            unsafe { swiftify_core_hear(core, id, song.as_ptr()) };
        }
        for thread in cancelling {
            thread.join().unwrap();
        }
        let mut answered: Vec<u64> = (0..REQUESTS).map(|_| wait_for_completion(core).0).collect();
        answered.sort_unstable();
        assert_eq!(answered, (0..REQUESTS).collect::<Vec<_>>());
        std::thread::sleep(Duration::from_millis(50));
        let handle = unsafe { &*core };
        assert!(handle.completions.pop().is_none());
        assert!(handle.youtube_requests.lock().unwrap().is_empty());
        unsafe { swiftify_core_free(core) };
    }

    #[test]
    fn a_callback_replaces_the_socket_and_is_not_called_once_taken_back() {
        use std::sync::atomic::{AtomicUsize, Ordering};
        extern "C" fn count(context: *mut c_void) {
            unsafe { &*context.cast::<AtomicUsize>() }.fetch_add(1, Ordering::SeqCst);
        }
        let calls = AtomicUsize::new(0);
        let core = swiftify_core_new();
        let handle = unsafe { &*core };
        let context = ptr::from_ref(&calls).cast_mut().cast();
        unsafe { swiftify_core_set_completion_callback(core, Some(count), context) };
        handle.completions.push(1, Ok(String::new()));
        assert_eq!(calls.load(Ordering::SeqCst), 1);
        #[cfg(unix)]
        assert!((&handle.completions.receiver).read(&mut [0; 1]).is_err());
        unsafe { swiftify_core_set_completion_callback(core, None, ptr::null_mut()) };
        handle.completions.push(2, Ok(String::new()));
        assert_eq!(calls.load(Ordering::SeqCst), 1);
        unsafe { swiftify_core_free(core) };
    }

    /// two files of steady tones, one crossfaded into the other on the real
    /// output: run with SWIFTIFY_CROSSFADE_CAPTURE set while the output is
    /// recorded (experiments/session-2026-12-10/crossfade-capture.py)
    #[cfg(target_os = "linux")]
    #[test]
    #[ignore = "plays on the default output; run by the capture script"]
    fn files_crossfade_on_the_output() {
        let tone = |name: &str, hz: f64, seconds: u32| {
            let path = std::env::temp_dir().join(format!("swiftify-{name}-{}.wav", std::process::id()));
            let mut wav = hound::WavWriter::create(&path, hound::WavSpec {
                channels: 2,
                sample_rate: 48_000,
                bits_per_sample: 16,
                sample_format: hound::SampleFormat::Int,
            }).unwrap();
            for frame in 0..48_000 * seconds {
                let value = (f64::from(frame) / 48_000.0 * hz * std::f64::consts::TAU).sin();
                let sample = (value * 8_000.0) as i16;
                wav.write_sample(sample).unwrap();
                wav.write_sample(sample).unwrap();
            }
            wav.finalize().unwrap();
            CString::new(path.to_str().unwrap()).unwrap()
        };
        let (first, second) = (tone("a440", 440.0, 6), tone("b880", 880.0, 6));
        let core = swiftify_core_new();
        assert!(unsafe { swiftify_core_set_volume(core, 1.0) }.is_null());
        unsafe { swiftify_core_play_file(core, 1, first.as_ptr()) };
        let (_, ok, error) = wait_for_completion(core);
        assert!(ok, "{error}");
        // 3 s left of the first: the fade runs over what is left of it
        std::thread::sleep(Duration::from_millis(3_000));
        unsafe { swiftify_core_crossfade_file(core, 2, second.as_ptr(), 2_500) };
        let (_, ok, error) = wait_for_completion(core);
        assert!(ok, "{error}");
        std::thread::sleep(Duration::from_millis(4_500));
        let mut clock = SwiftifyPlaybackClock::default();
        assert!(unsafe { swiftify_core_playback_clock(core, &mut clock) });
        // the clock is the second song's, from its start
        assert!((4_000..5_200).contains(&clock.position_ms), "{}", clock.position_ms);
        unsafe { swiftify_core_free(core) };
    }

    #[cfg(target_os = "linux")]
    #[test]
    #[ignore = "requires the ALSA null configuration from native-audio CI"]
    fn local_clock_tracks_dsp_and_paused_async_seek() {
        let path = std::env::temp_dir().join(format!("swiftify-clock-{}.wav", std::process::id()));
        let mut wav = hound::WavWriter::create(&path, hound::WavSpec {
            channels: 1,
            sample_rate: 48_000,
            bits_per_sample: 16,
            sample_format: hound::SampleFormat::Int,
        }).unwrap();
        for frame in 0..96_000 {
            wav.write_sample(if frame % 120 < 60 { 3_000i16 } else { -3_000 }).unwrap();
        }
        wav.finalize().unwrap();
        let path_text = CString::new(path.to_str().unwrap()).unwrap();
        let core = swiftify_core_new();
        let read = || {
            let mut snapshot = SwiftifyPlaybackClock::default();
            assert!(unsafe { swiftify_core_playback_clock(core, &mut snapshot) });
            snapshot
        };
        assert_eq!(read().flags, 0);
        unsafe { swiftify_core_set_playback_shaping(core, 1.25, 0.0, true) };
        unsafe { swiftify_core_play_file(core, 10, path_text.as_ptr()) };
        let (id, ok, error) = wait_for_completion(core);
        assert_eq!(id, 10);
        assert!(ok, "{error}");
        assert!(unsafe { swiftify_core_pause(core) }.is_null());

        let prior = read();
        assert_eq!(prior.flags & 1, 1);
        assert_eq!(prior.duration_ms, 2_000);
        unsafe { swiftify_core_seek_async(core, 11, 800) };
        let (id, ok, error) = wait_for_completion(core);
        assert_eq!(id, 11);
        assert!(ok, "{error}");
        let sought = read();
        assert_ne!(sought.revision, prior.revision);
        assert_eq!((sought.position_ms, sought.submitted_ms), (800, 800));
        std::thread::sleep(Duration::from_millis(120));
        assert_eq!(read().position_ms, 800);

        assert!(unsafe { swiftify_core_play(core) }.is_null());
        let deadline = std::time::Instant::now() + Duration::from_secs(4);
        let mut ended = false;
        while std::time::Instant::now() < deadline {
            let snapshot = read();
            assert!(snapshot.position_ms <= snapshot.submitted_ms);
            if unsafe { swiftify_core_take_end_of_track(core) } {
                assert_eq!(snapshot.revision, sought.revision);
                assert!(snapshot.position_ms >= 1_960);
                ended = true;
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        assert!(ended);
        assert!(!unsafe { swiftify_core_take_end_of_track(core) });
        unsafe { swiftify_core_free(core) };
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn songs_are_kept_offline_through_the_c_interface() {
        let directory = tempfile::tempdir().unwrap();
        let core = swiftify_core_new();
        let path = CString::new(directory.path().to_str().unwrap()).unwrap();
        unsafe {
            assert!(swiftify_core_offline_open(core, path.as_ptr()).is_null());
            swiftify_core_offline_request(
                core, 5, c"{\"operation\":\"save\",\"songs\":[{\"id\":\"aaaaaaaaaaa\",\"title\":\"A\"}]}".as_ptr(),
            );
            assert_eq!(wait_for_completion(core), (5, true, "{}".to_owned()));
            // no network was allowed yet, so it only waits
            swiftify_core_offline_request(core, 6, c"{\"operation\":\"watch\",\"revision\":0}".as_ptr());
            let (id, ok, status) = wait_for_completion(core);
            let status: serde_json::Value = serde_json::from_str(&status).unwrap();
            assert!(ok && id == 6 && status["jobs"][0]["state"] == "waiting" && status["waitingFor"] == "network");
            swiftify_core_offline_request(core, 7, c"nonsense".as_ptr());
            assert_eq!(wait_for_completion(core), (7, false, "invalid".to_owned()));

            // a second core has to leave them alone
            let other = swiftify_core_new();
            let problem = swiftify_core_offline_open(other, path.as_ptr());
            assert_eq!(CStr::from_ptr(problem).to_str(), Ok("busy"));
            swiftify_string_free(problem);
            swiftify_core_free(other);
            swiftify_core_free(core);
        }
    }

    #[test]
    fn a_missing_argument_completes_instead_of_crashing() {
        let core = swiftify_core_new();
        unsafe { swiftify_core_lyrics_json(core, 3, ptr::null()) };

        let (request_id, ok, _) = wait_for_completion(core);
        assert_eq!(request_id, 3);
        assert!(!ok);
        unsafe { swiftify_core_free(core) };
    }

    #[test]
    fn sync_calls_report_errors_and_values() {
        let core = swiftify_core_new();
        let error = unsafe { swiftify_core_play(core) };
        assert!(!error.is_null());
        unsafe { swiftify_string_free(error) };

        assert!(unsafe { swiftify_core_set_volume(core, 0.4) }.is_null());
        assert!((unsafe { swiftify_core_volume(core) } - 0.4).abs() < f32::EPSILON);

        let mut levels = [1.0; 64];
        let count =
            unsafe { swiftify_core_spectrum_levels(core, levels.as_mut_ptr(), levels.len()) };
        assert_eq!(count, 48);
        assert!(levels[..count].iter().all(|level| *level == 0.0));

        let mut frequencies = [0.0; 8];
        let count =
            unsafe { swiftify_equalizer_frequencies(frequencies.as_mut_ptr(), frequencies.len()) };
        assert_eq!(
            &frequencies[..count],
            &[60.0, 150.0, 400.0, 1000.0, 2400.0, 15000.0]
        );
        unsafe { swiftify_core_free(core) };
    }

    #[test]
    fn the_header_names_the_superseded_message() {
        // the front end tells a replaced request from a failed one by it
        let header = include_str!("../include/swiftify_core.h");
        let define = format!("#define SWIFTIFY_CORE_SUPERSEDED \"{}\"", crate::SUPERSEDED);
        assert!(header.contains(&define));
    }

    #[test]
    fn the_header_names_the_unavailable_message() {
        // the front end skips a track spotify will not play by it
        let header = include_str!("../include/swiftify_core.h");
        let define = format!("#define SWIFTIFY_CORE_UNAVAILABLE \"{}\"", crate::UNAVAILABLE);
        assert!(header.contains(&define));
    }

    #[test]
    fn null_handles_are_harmless() {
        assert_eq!(unsafe { swiftify_core_completion_fd(ptr::null()) }, -1);
        assert!(!unsafe { swiftify_core_session_is_valid(ptr::null()) });
        let error = unsafe { swiftify_core_pause(ptr::null()) };
        assert!(!error.is_null());
        unsafe { swiftify_string_free(error) };
        unsafe { swiftify_core_free(ptr::null_mut()) };
    }
}

// --- AI offload for the paired iPad (ai_offload.rs) -----------------------

/// Listen for lyric timing requests on the port after `offer`'s, with its
/// secret. Null on failure; `busy` says the port was taken.
///
/// # Safety
/// `offer` is null or a nul-terminated string; `busy` is null or writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_offload_start(
    offer: *const c_char, busy: *mut bool,
) -> *mut crate::ai_offload::Offload {
    // SAFETY: by the caller contract.
    let offer = (!offer.is_null()).then(|| unsafe { CStr::from_ptr(offer) });
    let result = offer
        .and_then(|offer| offer.to_str().ok())
        .map(crate::ai_offload::Offload::start);
    // SAFETY: null or writable by contract.
    if let Some(busy) = unsafe { busy.as_mut() } {
        *busy = matches!(&result, Some(Err(e)) if e.kind() == std::io::ErrorKind::AddrInUse);
    }
    result
        .and_then(Result::ok)
        .map(|offload| Box::into_raw(Box::new(offload)))
        .unwrap_or(ptr::null_mut())
}

/// The address listened on. Free with swiftify_string_free.
///
/// # Safety
/// `offload` is null or from swiftify_offload_start and not yet stopped.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_offload_address(
    offload: *const crate::ai_offload::Offload,
) -> *mut c_char {
    // SAFETY: by the caller contract.
    unsafe { offload.as_ref() }
        .map_or(ptr::null_mut(), |o| into_raw(o.address().to_owned()))
}

/// The next event as JSON, or null. Free with swiftify_string_free.
///
/// # Safety
/// As swiftify_offload_address.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_offload_poll(
    offload: *const crate::ai_offload::Offload,
) -> *mut c_char {
    // SAFETY: by the caller contract.
    unsafe { offload.as_ref() }
        .and_then(crate::ai_offload::Offload::poll)
        .map_or(ptr::null_mut(), into_raw)
}

/// Copy request `id`'s audio into `out`, once. Returns the bytes copied, or
/// 0 when there is none or it does not fit (it is kept then).
///
/// # Safety
/// As swiftify_offload_address; `out` is writable for `capacity` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_offload_take_audio(
    offload: *const crate::ai_offload::Offload, id: u64, out: *mut u8, capacity: usize,
) -> usize {
    // SAFETY: by the caller contract.
    let Some(offload) = (unsafe { offload.as_ref() }) else {
        return 0;
    };
    if out.is_null() {
        return 0;
    }
    let Some(audio) = offload.take_audio(id, capacity) else {
        return 0;
    };
    // SAFETY: `out` has room for `capacity` and the source is a distinct Vec.
    unsafe { ptr::copy_nonoverlapping(audio.as_ptr(), out, audio.len()) };
    audio.len()
}

/// # Safety
/// As swiftify_offload_address; `message` is a nul-terminated JSON object.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_offload_reply(
    offload: *const crate::ai_offload::Offload, id: u64, message: *const c_char,
) -> bool {
    // SAFETY: by the caller contract.
    let Some(offload) = (unsafe { offload.as_ref() }) else {
        return false;
    };
    if message.is_null() {
        return false;
    }
    // SAFETY: nul-terminated by contract.
    unsafe { CStr::from_ptr(message) }
        .to_str()
        .is_ok_and(|message| offload.reply(id, message))
}

/// Close the listener and any connection. The pointer is dead afterwards.
///
/// # Safety
/// `offload` is null or from swiftify_offload_start, not yet stopped.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_offload_stop(offload: *mut crate::ai_offload::Offload) {
    if !offload.is_null() {
        // SAFETY: from Box::into_raw, and given back exactly once.
        drop(unsafe { Box::from_raw(offload) });
    }
}
