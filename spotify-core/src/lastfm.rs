// SPDX-License-Identifier: GPL-3.0-or-later
//! Last.fm: scrobbling and the account's listening statistics, for the PC and
//! the iPad app alike, through one operation of the C interface that takes and
//! gives JSON.
//!
//! The person brings an API account of their own (key and shared secret); none
//! is built in. The front end keeps the key, the secret and the session in the
//! system's secret store and gives them to `configure`; they are only ever held
//! in memory here, and no error or log says anything of them.
//!
//! Written from Last.fm's documentation: "Scrobbling 2.0", "Authentication
//! Specification" (4. the desktop flow) and the methods' pages.

use std::{
    collections::{BTreeMap, HashMap},
    io::Write,
    path::PathBuf,
    sync::Mutex,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

use reqwest::{Client, StatusCode, Url, header::RETRY_AFTER};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

const API: &str = "https://ws.audioscrobbler.com/2.0/";
const APPROVE: &str = "https://www.last.fm/api/auth/";
const QUEUE_FILE: &str = "lastfm-queue.json";
/// what one request may carry
const BATCH: usize = 50;
/// far more than the two weeks Last.fm looks back
const MOST_QUEUED: usize = 5_000;
const MOST_BODY: usize = 2 * 1024 * 1024;
/// statistics are asked for again after this
const FRESH: Duration = Duration::from_secs(120);
const FIRST_RETRY_SECS: u64 = 30;
const LAST_RETRY_SECS: u64 = 1800;
const RATE_LIMIT_SECS: u64 = 300;
/// after the day's limit of scrobbles is reached
const DAILY_LIMIT_SECS: u64 = 3600;
/// songs given up on in one go before the fault is taken for Last.fm's
const MOST_DROPPED: usize = 3;
const RANKED: &str = "20";

/// What went wrong, as a word the front end has a sentence for.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LastFmError {
    /// not reached, or not understood
    Network,
    /// Last.fm is there but not working
    Service,
    RateLimited(Option<u64>),
    /// the session was revoked: sign in again
    InvalidSession,
    /// the API key or shared secret is wrong or suspended
    InvalidKey,
    /// the person has not allowed it on last.fm yet
    NotAuthorized,
    TokenExpired,
    /// hidden by the account's privacy settings
    Private,
    /// refused for good, as it was sent
    Rejected,
    NotConfigured,
    InvalidRequest,
}

impl LastFmError {
    pub fn code(self) -> &'static str {
        match self {
            Self::Network => "network",
            Self::Service => "service",
            Self::RateLimited(_) => "rateLimited",
            Self::InvalidSession => "invalidSession",
            Self::InvalidKey => "invalidKey",
            Self::NotAuthorized => "notAuthorized",
            Self::TokenExpired => "tokenExpired",
            Self::Private => "private",
            Self::Rejected => "rejected",
            Self::NotConfigured => "notConfigured",
            Self::InvalidRequest => "invalidRequest",
        }
    }

    fn from_api(code: i64) -> Self {
        match code {
            // 4: no permission, which is the session's when there is one
            4 | 9 => Self::InvalidSession,
            10 | 13 | 26 => Self::InvalidKey,
            11 | 16 => Self::Service,
            14 => Self::NotAuthorized,
            15 => Self::TokenExpired,
            17 => Self::Private,
            29 => Self::RateLimited(None),
            _ => Self::Rejected,
        }
    }

    /// worth sending again as it is, later
    fn passes(self) -> bool {
        matches!(self, Self::Network | Self::Service | Self::RateLimited(_))
    }

    /// nothing is worth sending until the person does something
    fn blocks(self) -> bool {
        matches!(self, Self::InvalidSession | Self::InvalidKey)
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Scrobble {
    pub artist: String,
    pub track: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub album: String,
    /// seconds; 0 when unknown
    #[serde(default)]
    pub duration: u64,
    /// when it started, in seconds since 1970 (UTC)
    pub timestamp: i64,
    #[serde(skip)]
    id: u64,
}

#[derive(Serialize, Deserialize)]
struct QueueFile {
    account: String,
    scrobbles: Vec<Scrobble>,
}

#[derive(Clone, Default)]
struct Credentials {
    key: String,
    secret: String,
    /// the account's name and session key
    session: Option<(String, String)>,
}

#[derive(Default)]
struct State {
    credentials: Option<Credentials>,
    queue: Vec<Scrobble>,
    file: Option<PathBuf>,
    next_id: u64,
    /// counts up whenever the account changes, so nothing asked for one is
    /// taken for another
    epoch: u64,
    failures: u32,
    not_before: Option<Instant>,
    blocked: Option<LastFmError>,
    stats: HashMap<String, (Instant, Value)>,
}

pub struct LastFm {
    api: String,
    client: Option<Client>,
    state: Mutex<State>,
    /// one send at a time, so nothing goes out twice and the order holds
    sending: tokio::sync::Mutex<()>,
}

type Parameters = BTreeMap<String, String>;

/// Every parameter but `format`, by name, then the secret.
fn signature(parameters: &Parameters, secret: &str) -> String {
    let mut text = String::new();
    for (name, value) in parameters.iter().filter(|(name, _)| *name != "format" && *name != "callback") {
        text.push_str(name);
        text.push_str(value);
    }
    text.push_str(secret);
    format!("{:x}", md5::compute(text))
}

fn encoded(parameters: &Parameters) -> String {
    let mut url = Url::parse("https://localhost/").expect("a constant address");
    url.query_pairs_mut().extend_pairs(parameters);
    url.query().unwrap_or_default().to_owned()
}

fn text(value: &Value) -> String {
    value.as_str().unwrap_or_default().trim().to_owned()
}

/// Numbers come as strings from some methods.
fn number(value: &Value) -> i64 {
    value.as_i64().or_else(|| value.as_str()?.trim().parse().ok()).unwrap_or(0)
}

/// A list of one comes as the one itself.
fn list(value: &Value) -> Vec<&Value> {
    match value {
        Value::Array(items) => items.iter().collect(),
        Value::Object(_) => vec![value],
        _ => Vec::new(),
    }
}

/// `{"name": …}`, `{"#text": …}` or the name itself, by method.
fn name_of(value: &Value) -> String {
    [&value["name"], &value["#text"], value].into_iter().map(text).find(|name| !name.is_empty()).unwrap_or_default()
}

/// The address to open for a song, album or artist: only ever Last.fm's own.
fn page(value: &Value) -> String {
    let address = text(&value["url"]);
    let ours = Url::parse(&address).is_ok_and(|url| {
        url.scheme() == "https" && url.host_str().is_some_and(|host| host == "last.fm" || host.ends_with(".last.fm"))
    });
    if ours { address } else { String::new() }
}

fn days(period: &str) -> Option<u64> {
    Some(match period {
        "7day" => 7,
        "1month" => 30,
        "3month" => 90,
        "6month" => 180,
        "12month" => 365,
        "overall" => 0,
        _ => return None,
    })
}

/// A key or secret as typed or pasted: 32 hexadecimal digits today, but only
/// what could not be one is refused here.
fn credential(value: &Value) -> Option<String> {
    let value = text(value);
    ((8..=128).contains(&value.len()) && value.bytes().all(|b| b.is_ascii_alphanumeric() || b"-_".contains(&b)))
        .then_some(value)
}

fn queue_file(request: &Value) -> Option<PathBuf> {
    request["directory"].as_str().filter(|folder| !folder.is_empty()).map(|folder| PathBuf::from(folder).join(QUEUE_FILE))
}

impl Default for LastFm {
    fn default() -> Self {
        Self::with_api(API)
    }
}

impl LastFm {
    fn with_api(api: &str) -> Self {
        let client = Client::builder()
            .user_agent(concat!("MaterialAudio/", env!("CARGO_PKG_VERSION")))
            .https_only(api.starts_with("https:"))
            .redirect(reqwest::redirect::Policy::none())
            .retry(reqwest::retry::never())
            .connect_timeout(Duration::from_secs(10))
            .timeout(Duration::from_secs(25))
            .build()
            .ok();
        Self { api: api.to_owned(), client, state: Mutex::default(), sending: tokio::sync::Mutex::default() }
    }

    fn state(&self) -> std::sync::MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// Runs one operation of the C interface.
    pub async fn run(&self, request: Value) -> Result<Value, LastFmError> {
        match request["operation"].as_str().unwrap_or_default() {
            "configure" => self.configure(&request),
            "token" => self.token().await,
            "session" => self.session(&text(&request["token"])).await,
            "disconnect" => Ok(self.disconnect(&request)),
            "nowPlaying" => self.now_playing(&request).await,
            "scrobble" => {
                self.append(&request)?;
                Ok(self.flush().await)
            }
            "flush" => Ok(self.flush().await),
            "stats" => self.stats(&text(&request["period"]), request["fresh"] == true).await,
            _ => Err(LastFmError::InvalidRequest),
        }
    }

    /// Takes the key, the secret, the session when there is one, and the folder
    /// the queue is kept in. Anything held for another account is dropped.
    fn configure(&self, request: &Value) -> Result<Value, LastFmError> {
        let mut state = self.state();
        let key = credential(&request["apiKey"]).ok_or(LastFmError::InvalidKey)?;
        let secret = credential(&request["secret"]).ok_or(LastFmError::InvalidKey)?;
        let (name, session) = (text(&request["name"]), text(&request["sessionKey"]));
        let session = (!name.is_empty() && !session.is_empty()).then_some((name, session));
        let file = queue_file(request);
        let known = state.credentials.as_ref().and_then(|old| old.session.as_ref()).map(|old| old.0.to_lowercase());
        let owner = session.as_ref().map(|new| new.0.to_lowercase());
        if owner.is_some() && (known != owner || state.file != file) {
            // from the last run, or from before its session was revoked
            let saved = file.as_ref().and_then(|file| std::fs::read(file).ok())
                .and_then(|bytes| serde_json::from_slice::<QueueFile>(&bytes).ok())
                .filter(|saved| Some(saved.account.to_lowercase()) == owner);
            state.queue = saved.map(|saved| saved.scrobbles).unwrap_or_default();
            for scrobble in std::mem::take(&mut state.queue) {
                state.push(scrobble);
            }
        }
        state.epoch += 1;
        state.file = file;
        state.credentials = Some(Credentials { key, secret, session });
        state.failures = 0;
        state.not_before = None;
        state.blocked = None;
        state.stats.clear();
        Ok(json!({"pending": state.queue.len(), "connected": owner.is_some()}))
    }

    /// Forgets the account, and what was still to be sent for it.
    fn disconnect(&self, request: &Value) -> Value {
        let mut state = self.state();
        // Whoever says goodbye before anything was sent has not configured.
        for file in [state.file.clone(), queue_file(request)].into_iter().flatten() {
            let _ = std::fs::remove_file(file);
        }
        *state = State { epoch: state.epoch + 1, next_id: state.next_id, ..State::default() };
        json!({"pending": 0, "connected": false})
    }

    fn credentials(&self) -> Result<(Credentials, u64), LastFmError> {
        let state = self.state();
        Ok((state.credentials.clone().ok_or(LastFmError::NotConfigured)?, state.epoch))
    }

    /// One call of the API. Writes are POSTed, and signed calls carry the
    /// session when there is one. Errors are Last.fm's own, whatever the HTTP
    /// status says.
    async fn call(&self, method: &str, mut parameters: Parameters, credentials: &Credentials, signed: bool)
        -> Result<Value, LastFmError> {
        let client = self.client.as_ref().ok_or(LastFmError::Network)?;
        parameters.insert("method".to_owned(), method.to_owned());
        parameters.insert("api_key".to_owned(), credentials.key.clone());
        if signed {
            if !method.starts_with("auth.") {
                let (_, session) = credentials.session.as_ref().ok_or(LastFmError::NotConfigured)?;
                parameters.insert("sk".to_owned(), session.clone());
            }
            let signature = signature(&parameters, &credentials.secret);
            parameters.insert("api_sig".to_owned(), signature);
        }
        parameters.insert("format".to_owned(), "json".to_owned());
        let body = encoded(&parameters);
        let request = if signed {
            client.post(&self.api).header("content-type", "application/x-www-form-urlencoded; charset=utf-8").body(body)
        } else {
            client.get(format!("{}?{body}", self.api))
        };
        // reqwest's errors name the address, which has the key in it
        let mut response = request.send().await.map_err(|_| LastFmError::Network)?;
        let status = response.status();
        let wait = response.headers().get(RETRY_AFTER).and_then(|value| value.to_str().ok()?.trim().parse().ok());
        let mut bytes = Vec::new();
        while let Some(chunk) = response.chunk().await.map_err(|_| LastFmError::Network)? {
            if bytes.len() + chunk.len() > MOST_BODY {
                return Err(LastFmError::Network);
            }
            bytes.extend_from_slice(&chunk);
        }
        let answer: Option<Value> = serde_json::from_slice(&bytes).ok();
        if let Some(code) = answer.as_ref().map(|answer| &answer["error"]).filter(|code| !code.is_null()) {
            return Err(match LastFmError::from_api(number(code)) {
                LastFmError::RateLimited(_) => LastFmError::RateLimited(wait),
                error => error,
            });
        }
        if status == StatusCode::TOO_MANY_REQUESTS {
            return Err(LastFmError::RateLimited(wait));
        }
        match answer {
            Some(answer) if status.is_success() && answer.is_object() => Ok(answer),
            _ => Err(if status.is_server_error() { LastFmError::Service } else { LastFmError::Network }),
        }
    }

    /// The first step of signing in: what the person then allows on last.fm.
    async fn token(&self) -> Result<Value, LastFmError> {
        let (credentials, _) = self.credentials()?;
        let answer = self.call("auth.getToken", Parameters::new(), &credentials, true).await.map_err(|error| match error {
            LastFmError::InvalidSession => LastFmError::InvalidKey,
            error => error,
        })?;
        let token = credential(&answer["token"]).ok_or(LastFmError::Network)?;
        let mut address = Url::parse(APPROVE).expect("a constant address");
        address.query_pairs_mut().append_pair("api_key", &credentials.key).append_pair("token", &token);
        Ok(json!({"token": token, "url": address.as_str()}))
    }

    /// The last step: `NotAuthorized` until the person has allowed it. The
    /// front end keeps what comes back and configures with it.
    async fn session(&self, token: &str) -> Result<Value, LastFmError> {
        let (credentials, _) = self.credentials()?;
        if token.is_empty() || token.len() > 128 {
            return Err(LastFmError::InvalidRequest);
        }
        let parameters = Parameters::from([("token".to_owned(), token.to_owned())]);
        let answer = self.call("auth.getSession", parameters, &credentials, true).await.map_err(|error| match error {
            // 4 is said here of a token that is not one, or no longer
            LastFmError::InvalidSession => LastFmError::TokenExpired,
            error => error,
        })?;
        let (name, key) = (text(&answer["session"]["name"]), text(&answer["session"]["key"]));
        if name.is_empty() || key.is_empty() {
            return Err(LastFmError::Network);
        }
        Ok(json!({"name": name, "sessionKey": key}))
    }

    /// Shown on the profile while it plays. Never tried again.
    async fn now_playing(&self, request: &Value) -> Result<Value, LastFmError> {
        let song = song(request, 0).ok_or(LastFmError::InvalidRequest)?;
        let (credentials, epoch) = self.credentials()?;
        {
            let state = self.state();
            if let Some(problem) = state.blocked {
                return Err(problem);
            }
            if state.not_before.is_some_and(|at| at > Instant::now()) {
                return Ok(json!({"sent": false}));
            }
        }
        let mut parameters = Parameters::from([("artist".to_owned(), song.artist), ("track".to_owned(), song.track)]);
        if !song.album.is_empty() {
            parameters.insert("album".to_owned(), song.album);
        }
        if song.duration > 0 {
            parameters.insert("duration".to_owned(), song.duration.to_string());
        }
        match self.call("track.updateNowPlaying", parameters, &credentials, true).await {
            Ok(_) => Ok(json!({"sent": true})),
            Err(error) => {
                self.note(error, epoch);
                Err(error)
            }
        }
    }

    /// What an error means for whatever is sent next. Returns the wait.
    fn note(&self, error: LastFmError, epoch: u64) -> Option<u64> {
        let mut state = self.state();
        if state.epoch != epoch {
            return None;
        }
        if error.blocks() {
            state.blocked = Some(error);
            return None;
        }
        let wait = match error {
            LastFmError::RateLimited(wait) => wait.unwrap_or(RATE_LIMIT_SECS).clamp(1, 24 * 3600),
            error if error.passes() => {
                let wait = (FIRST_RETRY_SECS << state.failures.min(10)).min(LAST_RETRY_SECS);
                state.failures += 1;
                wait
            }
            _ => return None,
        };
        state.not_before = Some(Instant::now() + Duration::from_secs(wait));
        Some(wait)
    }

    /// Keeps a play until Last.fm has taken it. It survives a restart.
    fn append(&self, request: &Value) -> Result<(), LastFmError> {
        let timestamp = number(&request["timestamp"]);
        let scrobble = song(request, timestamp).filter(|_| timestamp > 0).ok_or(LastFmError::InvalidRequest)?;
        let mut state = self.state();
        if state.credentials.as_ref().is_none_or(|credentials| credentials.session.is_none()) {
            return Err(LastFmError::NotConfigured);
        }
        state.push(scrobble);
        state.save();
        Ok(())
    }

    /// Sends what is waiting, oldest first, as far as it goes now.
    async fn flush(&self) -> Value {
        let _one = self.sending.lock().await;
        let (mut accepted, mut ignored, mut dropped) = (0, 0, 0_usize);
        let mut problem = None;
        let mut most = BATCH;
        loop {
            let (credentials, epoch, batch) = {
                let state = self.state();
                if state.blocked.is_some() || state.not_before.is_some_and(|at| at > Instant::now()) {
                    problem = state.blocked;
                    break;
                }
                let Some(credentials) = state.credentials.clone().filter(|known| known.session.is_some()) else { break };
                (credentials, state.epoch, state.queue.iter().take(most).cloned().collect::<Vec<_>>())
            };
            if batch.is_empty() {
                break;
            }
            let mut parameters = Parameters::new();
            for (index, scrobble) in batch.iter().enumerate() {
                let mut add = |name: &str, value: String| parameters.insert(format!("{name}[{index}]"), value);
                add("artist", scrobble.artist.clone());
                add("track", scrobble.track.clone());
                add("timestamp", scrobble.timestamp.to_string());
                if !scrobble.album.is_empty() {
                    add("album", scrobble.album.clone());
                }
                if scrobble.duration > 0 {
                    add("duration", scrobble.duration.to_string());
                }
            }
            let outcome = self.call("track.scrobble", parameters, &credentials, true).await
                .and_then(|answer| verdicts(&answer, batch.len()).ok_or(LastFmError::Network));
            let mut daily = false;
            let done: Vec<u64> = match outcome {
                Ok(codes) => codes.iter().zip(&batch).filter_map(|(code, scrobble)| {
                    match code {
                        0 => accepted += 1,
                        // the day's limit: they are good tomorrow
                        5 => {
                            daily = true;
                            return None;
                        }
                        _ => ignored += 1,
                    }
                    Some(scrobble.id)
                }).collect(),
                // Refused as it was formed, which one song can be the fault
                // of: the rest goes without it.
                Err(LastFmError::Rejected) if batch.len() > 1 => {
                    most = batch.len() / 2;
                    continue;
                }
                // One after the other is no longer the songs' fault.
                Err(LastFmError::Rejected) if dropped >= MOST_DROPPED => {
                    problem = Some(LastFmError::Rejected);
                    self.note(LastFmError::Service, epoch);
                    break;
                }
                Err(LastFmError::Rejected) => {
                    dropped += 1;
                    batch.iter().map(|scrobble| scrobble.id).collect()
                }
                Err(error) => {
                    problem = Some(error);
                    self.note(error, epoch);
                    break;
                }
            };
            let mut state = self.state();
            if state.epoch != epoch {
                break;
            }
            state.queue.retain(|scrobble| !done.contains(&scrobble.id));
            state.failures = 0;
            state.save();
            most = (most * 2).min(BATCH);
            if daily {
                state.not_before = Some(Instant::now() + Duration::from_secs(DAILY_LIMIT_SECS));
                problem = Some(LastFmError::RateLimited(None));
                break;
            }
        }
        let state = self.state();
        let wait = state.not_before.and_then(|at| at.checked_duration_since(Instant::now())).map(|wait| wait.as_secs() + 1);
        json!({"pending": state.queue.len(), "accepted": accepted, "ignored": ignored, "dropped": dropped,
               "problem": problem.map(LastFmError::code),
               "retryAfter": if state.queue.is_empty() || state.blocked.is_some() { None } else { wait }})
    }

    /// The account's totals, what it heard most in `period`, and what last.
    async fn stats(&self, period: &str, fresh: bool) -> Result<Value, LastFmError> {
        let days = days(period).ok_or(LastFmError::InvalidRequest)?;
        let (credentials, epoch) = self.credentials()?;
        let (user, _) = credentials.session.clone().ok_or(LastFmError::NotConfigured)?;
        if !fresh && let Some((at, known)) = self.state().stats.get(period) && at.elapsed() < FRESH {
            return Ok(known.clone());
        }
        let ask = |entries: &[(&str, &str)]| {
            let mut parameters = Parameters::from([("user".to_owned(), user.clone())]);
            parameters.extend(entries.iter().map(|(name, value)| ((*name).to_owned(), (*value).to_owned())));
            parameters
        };
        let ranked = [("period", period), ("limit", RANKED)];
        let now = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |since| since.as_secs());
        let from = now.saturating_sub(days * 86_400).to_string();
        let info = self.call("user.getInfo", ask(&[]), &credentials, false).await?;
        let (artists, albums, tracks) = tokio::try_join!(
            self.call("user.getTopArtists", ask(&ranked), &credentials, false),
            self.call("user.getTopAlbums", ask(&ranked), &credentials, false),
            self.call("user.getTopTracks", ask(&ranked), &credentials, false),
        )?;
        // The plays of a period are how many there are since its start. Both
        // are hidden from everyone by one of the account's settings.
        let hidden = |result| match result {
            Err(LastFmError::Private) => Ok(Value::Null),
            other => other,
        };
        let recent = hidden(self.call("user.getRecentTracks", ask(&[("limit", RANKED)]), &credentials, false).await)?;
        let since = if days == 0 || recent.is_null() {
            Value::Null
        } else {
            hidden(self.call("user.getRecentTracks", ask(&[("limit", "1"), ("from", &from)]), &credentials, false).await)?
        };
        let user = &info["user"];
        let total = number(&user["playcount"]);
        let plays = match (days, since.is_null()) {
            (0, _) => json!(total),
            (_, true) => Value::Null,
            _ => json!(number(&since["recenttracks"]["@attr"]["total"])),
        };
        let ranks = |value: &Value| -> Vec<Value> {
            list(value).into_iter().map(|item| json!({
                "name": text(&item["name"]), "artist": name_of(&item["artist"]),
                "plays": number(&item["playcount"]), "url": page(item),
            })).filter(|item| item["name"] != "").collect()
        };
        let heard: Vec<Value> = list(&recent["recenttracks"]["track"]).into_iter().map(|item| json!({
            "name": text(&item["name"]), "artist": name_of(&item["artist"]), "album": name_of(&item["album"]),
            "at": number(&item["date"]["uts"]), "playing": item["@attr"]["nowplaying"] == "true", "url": page(item),
        })).filter(|item| item["name"] != "").collect();
        let result = json!({
            "name": text(&user["name"]), "url": page(user), "period": period,
            "total": total, "plays": plays,
            "artistCount": number(&user["artist_count"]), "albumCount": number(&user["album_count"]),
            "trackCount": number(&user["track_count"]), "since": number(&user["registered"]["unixtime"]),
            "artists": ranks(&artists["topartists"]["artist"]), "albums": ranks(&albums["topalbums"]["album"]),
            "tracks": ranks(&tracks["toptracks"]["track"]), "recent": heard, "recentHidden": recent.is_null(),
        });
        let mut state = self.state();
        if state.epoch == epoch {
            state.stats.insert(period.to_owned(), (Instant::now(), result.clone()));
        }
        Ok(result)
    }
}

/// The song a request names, or nothing when Last.fm could not take it.
fn song(request: &Value, timestamp: i64) -> Option<Scrobble> {
    let short = |name: &str| text(&request[name]).chars().take(1024).collect::<String>();
    let song = Scrobble {
        artist: short("artist"), track: short("track"), album: short("album"),
        duration: number(&request["duration"]).clamp(0, 86_400).unsigned_abs(), timestamp, id: 0,
    };
    (!song.artist.is_empty() && !song.track.is_empty()).then_some(song)
}

/// Whether each scrobble was taken (0) or why it was ignored, in order. Nothing
/// when the answer does not say so of every one.
fn verdicts(answer: &Value, sent: usize) -> Option<Vec<i64>> {
    let scrobbles = list(&answer["scrobbles"]["scrobble"]);
    (scrobbles.len() == sent).then(|| {
        scrobbles.into_iter().map(|scrobble| number(&scrobble["ignoredMessage"]["code"])).collect()
    })
}

impl State {
    fn push(&mut self, mut scrobble: Scrobble) {
        self.next_id += 1;
        scrobble.id = self.next_id;
        self.queue.push(scrobble);
        let over = self.queue.len().saturating_sub(MOST_QUEUED);
        self.queue.drain(..over);
    }

    /// Writes the queue beside itself and swaps it in, or takes the file away
    /// when nothing waits. What cannot be written is still sent this session.
    fn save(&self) {
        let (Some(file), Some(session)) =
            (&self.file, self.credentials.as_ref().and_then(|known| known.session.as_ref())) else { return };
        if self.queue.is_empty() {
            let _ = std::fs::remove_file(file);
            return;
        }
        let Some(folder) = file.parent() else { return };
        let _ = std::fs::create_dir_all(folder);
        let written = || -> std::io::Result<()> {
            let bytes = serde_json::to_vec(&json!({"account": session.0, "scrobbles": self.queue}))?;
            let mut draft = tempfile::NamedTempFile::new_in(folder)?;
            draft.write_all(&bytes)?;
            draft.as_file().sync_data()?;
            draft.persist(file).map_err(|error| error.error)?;
            Ok(())
        };
        if written().is_err() {
            eprintln!("Last.fm: the plays still to be sent could not be saved");
        }
    }
}

#[cfg(test)]
mod tests;
