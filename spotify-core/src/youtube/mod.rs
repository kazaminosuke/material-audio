// SPDX-License-Identifier: GPL-3.0-or-later

mod captions;
mod catalogue;
mod lrclib;
mod resolver;
mod translate;
mod transport;

use std::{
    path::PathBuf,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use reqwest::Url;
use serde_json::Value;
use swiftify_native_audio::media::MediaCancellation;
use tokio::{runtime::Handle, sync::watch};

use crate::{
    automix::Automix,
    file_playback::PlaybackMedia,
    http_audio::{HttpAudio, valid_cdn_url},
    offline::Offline,
};
use resolver::{Resolver, challenge_token, signature_token};
use transport::{Auth, Bundle, Transport};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum YoutubeError {
    InvalidRequest,
    Credentials,
    Denied,
    Unavailable,
    Response,
    HttpStatus(u16),
    Locator,
    Network,
    Player,
}

impl std::fmt::Display for YoutubeError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        if let Self::HttpStatus(code) = self {
            return write!(f, "YouTube Music returned HTTP {code}.");
        }
        f.write_str(match self {
            Self::InvalidRequest => "Invalid YouTube Music request.",
            Self::Credentials => "YouTube Music did not confirm the supplied signed-in session.",
            Self::Denied => "YouTube Music refused this request.",
            Self::Unavailable => "This item is unavailable on YouTube Music.",
            Self::Response => "YouTube Music returned an unexpected response.",
            Self::Locator => "YouTube Music returned an unsupported audio locator.",
            Self::HttpStatus(_) => unreachable!("handled above"),
            Self::Network => "Could not communicate with YouTube Music.",
            Self::Player => "Material Audio could not read the current YouTube Music player.",
        })
    }
}

const TRACK_PREFIX: &str = "youtube:track:";

pub(super) fn is_video_id(id: &str) -> bool {
    id.len() == 11
        && id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
}

pub(super) fn track_id(uri: &str) -> Option<&str> {
    uri.strip_prefix(TRACK_PREFIX).filter(|id| is_video_id(id))
}

struct ResolvedMedia {
    provider: HttpAudio,
    duration: u64,
    format: StreamFormat,
}

/// The quietest a loudness correction may make a track: YouTube reports a
/// few videos far above its reference, and a misreported value should not
/// silence a song.
const MIN_LOUDNESS_GAIN_DB: f32 = -24.0;

/// How loud the service measured the recording, in dB above its playback
/// reference. The track value comes first. A value for each format is read
/// only when the response says those are meaningful, because music responses
/// otherwise list zeros for every format.
fn content_loudness_db(response: &Value, offer: &Value) -> Option<f32> {
    let config = response.pointer("/playerConfig/audioConfig");
    let track = config.and_then(|config| config.get("loudnessDb")).and_then(Value::as_f64);
    let per_format = config
        .and_then(|config| config.get("enablePerFormatLoudness"))
        .and_then(Value::as_bool)
        .unwrap_or(false);
    let format = per_format
        .then(|| offer.get("loudnessDb").and_then(Value::as_f64))
        .flatten();
    let loudness = track.or(format)? as f32;
    (loudness.is_finite() && loudness.abs() <= 60.0).then_some(loudness)
}

/// The linear gain that brings a track down to the service's reference, as
/// YouTube's own player does. Quieter recordings stay as they are: the
/// response has no peak level, so a boost could clip.
pub(super) fn loudness_gain(loudness_db: Option<f32>) -> f32 {
    match loudness_db {
        Some(db) if db > 0.0 => 10f32.powf((-db).max(MIN_LOUDNESS_GAIN_DB) / 20.0),
        _ => 1.0,
    }
}

/// Which offered audio format to prefer. The service decides what it offers;
/// the choice only orders the formats Swiftify can decode.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Quality {
    /// Opus 774 (Premium), then AAC 141, Opus 251, AAC 140, Opus 250/249
    Auto,
    /// AAC 141, Opus 774, AAC 140, Opus 251/250/249
    Aac,
    /// the smallest stream: Opus 249/250, AAC 140, then larger ones
    Low,
}

impl Quality {
    pub(super) fn from_code(code: u32) -> Self {
        match code {
            1 => Self::Aac,
            2 => Self::Low,
            _ => Self::Auto,
        }
    }

    fn ladder(self) -> &'static [u64] {
        match self {
            Self::Auto => &[774, 141, 251, 140, 250, 249],
            Self::Aac => &[141, 774, 140, 251, 250, 249],
            Self::Low => &[249, 250, 140, 251, 141, 774],
        }
    }
}

/// The format a track is actually streamed in, as the service described it.
#[derive(Clone, Debug, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct StreamFormat {
    pub(super) itag: u64,
    pub(super) codec: &'static str,
    pub(super) container: &'static str,
    /// average bits per second, falling back to the peak the offer lists
    pub(super) bitrate: u64,
    pub(super) sample_rate: u64,
    pub(super) channels: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) artwork_url: Option<String>,
    /// the service's loudness measurement, in dB above its reference
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) loudness_db: Option<f32>,
    /// played from what is kept on the device
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub(super) offline: bool,
}

struct WarmMedia {
    id: String,
    quality: Quality,
    loaded: Instant,
    result: Result<ResolvedMedia, YoutubeError>,
}

impl WarmMedia {
    fn matches(&self, video_id: &str, quality: Quality) -> bool {
        self.id == video_id
            && (matches!(self.result, Err(YoutubeError::Denied))
                || (self.quality == quality && self.loaded.elapsed() < Duration::from_secs(600)))
    }
}

pub(super) struct CancelInput(pub Option<MediaCancellation>);

impl Drop for CancelInput {
    fn drop(&mut self) {
        if let Some(input) = &self.0 {
            input.cancel();
        }
    }
}

pub(super) struct YoutubeMusic {
    transport: Arc<Transport>,
    sessions: watch::Sender<Arc<Session>>,
    resolver: Resolver,
    session_changes: tokio::sync::Mutex<()>,
    /// counts the calls that change the session; only the last one counts
    session_turn: watch::Sender<u64>,
    prefetch_generation: watch::Sender<u64>,
    warm: Mutex<Option<WarmMedia>>,
    /// what is kept on the device plays from there
    offline: Arc<Offline>,
}

impl YoutubeMusic {
    pub(super) fn new(cache: Option<PathBuf>) -> Result<Self, YoutubeError> {
        let transport = Arc::new(Transport::new()?);
        let anonymous = Arc::new(Session::new(Arc::clone(&transport), None));
        Ok(Self {
            transport,
            sessions: watch::Sender::new(anonymous),
            resolver: Resolver::new(cache),
            session_changes: tokio::sync::Mutex::new(()),
            session_turn: watch::Sender::new(0),
            prefetch_generation: watch::Sender::new(0),
            warm: Mutex::new(None),
            offline: Arc::default(),
        })
    }

    pub(super) fn offline(&self) -> &Arc<Offline> {
        &self.offline
    }

    pub(super) fn set_locale(&self, language: &str) {
        self.transport.set_locale(language);
    }

    pub(super) fn begin_session_change(&self) -> u64 {
        let mut turn = 0;
        self.session_turn.send_modify(|latest| {
            *latest += 1;
            turn = *latest;
        });
        turn
    }

    /// None when a later change began meanwhile: it decides, at once rather
    /// than after this one's network requests ran out of time.
    pub(super) async fn set_session(&self, raw: &str, turn: u64) -> Option<Result<(), YoutubeError>> {
        let mut turns = self.session_turn.subscribe();
        tokio::select! {
            biased;
            _ = turns.wait_for(|latest| *latest != turn) => None,
            result = self.replace_session(raw) => Some(result),
        }
    }

    async fn replace_session(&self, raw: &str) -> Result<(), YoutubeError> {
        let _guard = self.session_changes.lock().await;
        let auth = if raw.is_empty() {
            None
        } else {
            Some(Auth::parse(raw)?)
        };
        let next = Arc::new(Session::new(Arc::clone(&self.transport), auth));
        if next.is_authenticated() {
            next.bootstrap(None).await?;
        }
        self.sessions.send_replace(next);
        self.begin_prefetch();
        Ok(())
    }

    pub(super) async fn catalogue(&self, body: Value) -> Result<Value, YoutubeError> {
        if body["operation"].as_str() == Some("translate_lyrics") {
            return translate::translate_lyrics(&self.transport, &body).await;
        }
        let mut sessions = self.sessions.subscribe();
        let active = sessions.borrow_and_update().clone();
        tokio::select! {
            biased;
            _ = sessions.changed() => Err(YoutubeError::Credentials),
            result = active.catalogue(body) => result,
        }
    }

    pub(super) fn begin_prefetch(&self) -> u64 {
        let mut warm = self.warm.lock().unwrap_or_else(|error| error.into_inner());
        warm.take();
        let mut ticket = 0;
        self.prefetch_generation.send_modify(|generation| {
            *generation = generation.wrapping_add(1);
            ticket = *generation;
        });
        ticket
    }

    pub(super) async fn prefetch(&self, id: String, quality: Quality, ticket: u64, automix: Automix) {
        let mut sessions = self.sessions.subscribe();
        let session = sessions.borrow_and_update().clone();
        let mut generation = self.prefetch_generation.subscribe();
        let input = MediaCancellation::default();
        let _cancel_input = CancelInput(Some(input.clone()));
        if let Some((path, ..)) = self.offline.saved_audio(&id) {
            // nothing to fetch; only how it opens is heard ahead of its turn
            if automix.is_wanted() {
                let listening = tokio::task::spawn_blocking(move || {
                    automix.listen(&id, &PlaybackMedia::File(path), &input);
                });
                tokio::select! {
                    biased;
                    _ = generation.wait_for(|active| *active != ticket) => {}
                    _ = listening => {}
                }
            }
            return;
        }
        let result = tokio::select! {
            biased;
            _ = generation.wait_for(|active| *active != ticket) => return,
            _ = sessions.changed() => return,
            result = async {
                let resolved = self.resolve_media(&session, &id, quality.ladder()).await?;
                let id = id.clone();
                tokio::task::spawn_blocking(move || {
                    resolved.provider.prebuffer(&input).map_err(|error| match error.kind() {
                        std::io::ErrorKind::PermissionDenied => YoutubeError::Denied,
                        _ => YoutubeError::Network,
                    })?;
                    if automix.is_wanted() {
                        // what is read of it stays to be played from
                        automix.listen(&id, &PlaybackMedia::Provider(Arc::new(resolved.provider.clone())), &input);
                    }
                    Ok(resolved)
                }).await.map_err(|_| YoutubeError::Network)?
            } => result,
        };
        if matches!(result, Err(YoutubeError::Network)) {
            return;
        }
        let mut warm = self.warm.lock().unwrap_or_else(|error| error.into_inner());
        if *generation.borrow() == ticket && !sessions.has_changed().unwrap_or(true) {
            *warm = Some(WarmMedia {
                id,
                quality,
                loaded: Instant::now(),
                result,
            });
        }
    }

    pub(super) async fn media(
        &self,
        video_id: &str,
        quality: Quality,
    ) -> Result<(PlaybackMedia, u64, StreamFormat), YoutubeError> {
        if let Some((path, duration, format)) = self.offline.play(video_id) {
            // it plays as it is, whatever the network and the session do
            self.begin_prefetch();
            return Ok((PlaybackMedia::File(path), duration, format));
        }
        let mut sessions = self.sessions.subscribe();
        let active = sessions.borrow_and_update().clone();
        let ready = {
            let mut warm = self.warm.lock().unwrap_or_else(|error| error.into_inner());
            let found = warm.take().filter(|item| item.matches(video_id, quality));
            self.prefetch_generation
                .send_modify(|generation| *generation = generation.wrapping_add(1));
            found
        };
        let resolved = if let Some(warm) = ready {
            warm.result?
        } else {
            tokio::select! {
                biased;
                _ = sessions.changed() => return Err(YoutubeError::Credentials),
                result = self.resolve_media(&active, video_id, quality.ladder()) => result?,
            }
        };
        if sessions.has_changed().unwrap_or(true) {
            return Err(YoutubeError::Credentials);
        }
        Ok((
            PlaybackMedia::Provider(Arc::new(resolved.provider)),
            resolved.duration,
            resolved.format,
        ))
    }

    /// the smallest stream of a song, to be worked on rather than played
    pub(super) async fn small_media(&self, video_id: &str) -> Result<PlaybackMedia, YoutubeError> {
        if let Some((path, ..)) = self.offline.saved_audio(video_id) {
            return Ok(PlaybackMedia::File(path));
        }
        let mut sessions = self.sessions.subscribe();
        let active = sessions.borrow_and_update().clone();
        let resolved = tokio::select! {
            biased;
            _ = sessions.changed() => return Err(YoutubeError::Credentials),
            result = self.resolve_media(&active, video_id, Quality::Low.ladder()) => result?,
        };
        Ok(PlaybackMedia::Provider(Arc::new(resolved.provider)))
    }

    /// The stream a song is kept from: the first of `ladder` there is of its
    /// original sound, to be stored as the service sends it.
    pub(super) async fn download(
        &self,
        video_id: &str,
        ladder: &[u64],
    ) -> Result<(HttpAudio, u64, StreamFormat), YoutubeError> {
        let mut sessions = self.sessions.subscribe();
        let active = sessions.borrow_and_update().clone();
        let resolved = tokio::select! {
            biased;
            _ = sessions.changed() => return Err(YoutubeError::Network),
            result = self.resolve_media(&active, video_id, ladder) => result?,
        };
        Ok((resolved.provider, resolved.duration, resolved.format))
    }

    /// A cover or a thumbnail, from the hosts the service keeps those on.
    pub(super) async fn image(&self, url: &str) -> Result<Vec<u8>, YoutubeError> {
        const MAX_IMAGE: usize = 8 * 1024 * 1024;
        let url = catalogue::image_url(url).ok_or(YoutubeError::Unavailable)?;
        let response = self
            .transport
            .client
            .get(url)
            .send()
            .await
            .map_err(|_| YoutubeError::Network)?;
        match response.status().as_u16() {
            200 => transport::read_bounded(response, MAX_IMAGE).await,
            408 | 429 | 500..=599 => Err(YoutubeError::Network),
            _ => Err(YoutubeError::Unavailable),
        }
    }

    async fn resolve_media(
        &self,
        session: &Session,
        video_id: &str,
        ladder: &[u64],
    ) -> Result<ResolvedMedia, YoutubeError> {
        if !is_video_id(video_id) {
            return Err(YoutubeError::InvalidRequest);
        }
        let (result, bundle) = session.player(video_id).await?;
        match result
            .pointer("/playabilityStatus/status")
            .and_then(Value::as_str)
        {
            Some("OK") => {}
            // what asks for a login may ask for it of every song. Anything else,
            // such as a check of age, is about this one.
            Some("LOGIN_REQUIRED") => return Err(YoutubeError::Denied),
            Some(_) => return Err(YoutubeError::Unavailable),
            None => return Err(YoutubeError::Response),
        }
        if result.pointer("/videoDetails/isLive") == Some(&Value::Bool(true)) {
            return Err(YoutubeError::Unavailable);
        }

        let offers = result
            .pointer("/streamingData/adaptiveFormats")
            .and_then(Value::as_array)
            .ok_or(YoutubeError::Unavailable)?;
        let offer = Offer::choose(offers, ladder).ok_or(YoutubeError::Unavailable)?;
        let url = self.resolve_url(offer.row, &bundle).await?;
        let media = HttpAudio::new(
            self.transport.client.clone(),
            url,
            offer.length,
            offer.extension,
            Handle::current(),
            offer.index,
        )
        .map_err(|_| YoutubeError::Response)?;
        let mut format = offer.format();
        format.loudness_db = content_loudness_db(&result, offer.row);
        format.artwork_url = result
            .pointer("/videoDetails/thumbnail/thumbnails")
            .and_then(Value::as_array)
            .and_then(|list| catalogue::best_thumbnail_url(list));
        Ok(ResolvedMedia {
            provider: media,
            duration: offer.duration,
            format,
        })
    }

    async fn resolve_url(&self, row: &Value, bundle: &Bundle) -> Result<Url, YoutubeError> {
        let (mut url, cipher) = if let Some(url) = row.get("url").and_then(Value::as_str) {
            (parse_media_url(url)?, None)
        } else {
            let data = row
                .get("signatureCipher")
                .or_else(|| row.get("cipher"))
                .and_then(Value::as_str)
                .filter(|s| s.len() <= 16_384)
                .ok_or(YoutubeError::Locator)?;
            let mut url = None;
            let mut signature = None;
            let mut parameter = None;
            for (key, value) in reqwest::Url::parse(&format!("https://invalid.invalid/?{data}"))
                .map_err(|_| YoutubeError::Locator)?
                .query_pairs()
            {
                match key.as_ref() {
                    "url" if url.is_none() => url = Some(parse_media_url(&value)?),
                    "s" if signature.is_none() && signature_token(&value) => {
                        signature = Some(value.into_owned());
                    }
                    "sp" if parameter.is_none()
                        && matches!(value.as_ref(), "sig" | "signature") =>
                    {
                        parameter = Some(value.into_owned());
                    }
                    _ => return Err(YoutubeError::Locator),
                }
            }
            (
                url.ok_or(YoutubeError::Locator)?,
                Some((
                    signature.ok_or(YoutubeError::Locator)?,
                    parameter.unwrap_or_else(|| "signature".into()),
                )),
            )
        };

        let mut n = None;
        let mut unsigned = Vec::new();
        for (key, value) in url.query_pairs() {
            if key == "n" {
                if n.is_some() || !challenge_token(&value) {
                    return Err(YoutubeError::Locator);
                }
                n = Some(value.into_owned());
            } else {
                if cipher
                    .as_ref()
                    .is_some_and(|(_, parameter)| key == parameter.as_str())
                {
                    return Err(YoutubeError::Locator);
                }
                unsigned.push((key.into_owned(), value.into_owned()));
            }
        }
        if cipher.is_none() && n.is_none() {
            return Ok(url);
        }
        let (signature, parameter) = cipher.unwrap_or_else(|| (String::new(), "signature".into()));
        let has_signature = !signature.is_empty();
        let (signature, n) = self
            .resolver
            .solve(Arc::clone(&bundle.source), signature, parameter.clone(), n)
            .await
            .map_err(|_| YoutubeError::Player)?;
        url.query_pairs_mut().clear().extend_pairs(unsigned);
        if has_signature {
            url.query_pairs_mut().append_pair(&parameter, &signature);
        }
        if let Some(n) = n {
            url.query_pairs_mut().append_pair("n", &n);
        }
        Ok(url)
    }
}

struct Offer<'a> {
    itag: u64,
    row: &'a Value,
    extension: &'static str,
    length: u64,
    duration: u64,
    index: Option<(u64, u64)>,
}

impl Offer<'_> {
    fn format(&self) -> StreamFormat {
        let m4a = self.extension == "m4a";
        StreamFormat {
            itag: self.itag,
            codec: if m4a { "AAC" } else { "Opus" },
            container: if m4a { "MP4" } else { "WebM" },
            bitrate: decimal(self.row.get("averageBitrate"))
                .or_else(|| decimal(self.row.get("bitrate")))
                .filter(|bits| *bits < 10_000_000)
                .unwrap_or(0),
            sample_rate: decimal(self.row.get("audioSampleRate"))
                .filter(|rate| *rate <= 384_000)
                .unwrap_or(0),
            channels: decimal(self.row.get("audioChannels"))
                .filter(|channels| *channels <= 8)
                .unwrap_or(0),
            artwork_url: None,
            loudness_db: None,
            offline: false,
        }
    }
}

fn decimal(value: Option<&Value>) -> Option<u64> {
    let value = value?;
    value.as_u64().or_else(|| value.as_str()?.parse().ok())
}

/// Which sound of a video an offered stream carries, the wanted one first.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
enum AudioKind {
    /// what was recorded, as the response says
    Original,
    /// the only sound, or the one a player starts with
    Default,
    /// another language of which nothing is said
    Other,
    /// spoken over, by people or a machine, or described for the blind
    Dubbed,
}

/// The `acont` of a stream's `xtags`: base64 of a list of key and value.
fn audio_content(xtags: &str) -> Option<String> {
    let bytes = URL_SAFE_NO_PAD.decode(xtags.trim_end_matches('=')).ok()?;
    let field = |from: &[u8], tag: u8| -> Option<(usize, usize)> {
        let length = usize::from(*from.get(1)?);
        (from[0] == tag && length < 0x80 && 2 + length <= from.len()).then_some((2, 2 + length))
    };
    let mut rest = bytes.as_slice();
    while !rest.is_empty() {
        let (start, end) = field(rest, 0x0a)?;
        let pair = &rest[start..end];
        let (key, after) = field(pair, 0x0a)?;
        let (value, stop) = field(&pair[after..], 0x12)?;
        if &pair[key..after] == b"acont" {
            return String::from_utf8(pair[after..][value..stop].to_vec()).ok();
        }
        rest = &rest[end..];
    }
    None
}

fn audio_kind(row: &Value) -> AudioKind {
    let track = &row["audioTrack"];
    match row["xtags"].as_str().and_then(audio_content).as_deref() {
        Some("original") => return AudioKind::Original,
        Some(_) => return AudioKind::Dubbed,
        None => {}
    }
    if track["isAutoDubbed"] == true {
        return AudioKind::Dubbed;
    }
    // "ja.4" is the original, "en-US.3" and "en-US.10" are spoken over it
    match track["id"].as_str().and_then(|id| id.rsplit_once('.')) {
        Some((_, "4")) => return AudioKind::Original,
        Some((_, "3" | "10")) => return AudioKind::Dubbed,
        _ => {}
    }
    let name = track["displayName"]
        .as_str()
        .unwrap_or_default()
        .to_lowercase();
    if name.contains("original") || name.contains("オリジナル") {
        AudioKind::Original
    } else if track.is_null() || track["audioIsDefault"] == true {
        AudioKind::Default
    } else {
        AudioKind::Other
    }
}

/// The language an offered stream is spoken in, such as "ja".
fn track_language(row: &Value) -> Option<String> {
    let id = row.pointer("/audioTrack/id")?.as_str()?;
    let language = id.split_once('.').map_or(id, |(language, _)| language);
    (!language.is_empty()).then(|| language.to_owned())
}

impl<'a> Offer<'a> {
    /// The best stream of the original sound: a video may offer each quality
    /// once for every language it was dubbed into. Within one sound the
    /// service's quality ladder stands, and the decoder is matched with the
    /// MIME offer, so an unknown container is never treated as AAC.
    fn choose(offers: &'a [Value], ladder: &[u64]) -> Option<Self> {
        let mut kinds: Vec<_> = offers.iter().map(audio_kind).collect();
        kinds.sort_unstable();
        kinds.dedup();
        kinds.into_iter().find_map(|kind| {
            ladder.iter().find_map(|&itag| {
                offers
                    .iter()
                    .filter(|row| audio_kind(row) == kind)
                    .find_map(|row| Self::from_row(row, itag))
            })
        })
    }

    fn from_row(row: &'a Value, itag: u64) -> Option<Self> {
        if row["itag"].as_u64()? != itag {
            return None;
        }
        let mime = row["mimeType"].as_str()?;
        let extension = if [141, 140].contains(&itag)
            && mime.starts_with("audio/mp4;")
            && mime.contains("mp4a.")
        {
            "m4a"
        } else if ![141, 140].contains(&itag)
            && mime.starts_with("audio/webm;")
            && mime.contains("opus")
        {
            "webm"
        } else {
            return None;
        };
        let length = decimal(row.get("contentLength")).filter(|n| *n != 0)?;
        let duration = decimal(row.get("approxDurationMs")).unwrap_or(0);
        let index = (extension == "m4a")
            .then(|| {
                let start = decimal(row.pointer("/indexRange/start"))?;
                let end = decimal(row.pointer("/indexRange/end"))?;
                (start <= end && end < length && end - start < 256 * 1024).then_some((start, end))
            })
            .flatten();
        Some(Self {
            itag,
            row,
            extension,
            length,
            duration,
            index,
        })
    }
}

fn parse_media_url(raw: &str) -> Result<Url, YoutubeError> {
    let url = Url::parse(raw).map_err(|_| YoutubeError::Locator)?;
    if raw.len() <= 16_384 && raw.bytes().all(|b| b.is_ascii_graphic()) && valid_cdn_url(&url) {
        Ok(url)
    } else {
        Err(YoutubeError::Locator)
    }
}

use transport::Session;

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn stream(itag: u64, audio_track: Value, xtags: Option<&str>) -> Value {
        let mime = if itag == 140 {
            "audio/mp4; codecs=\"mp4a.40.2\""
        } else {
            "audio/webm; codecs=\"opus\""
        };
        let mut row = json!({"itag": itag, "mimeType": mime, "contentLength": "1000"});
        if !audio_track.is_null() {
            row["audioTrack"] = audio_track;
        }
        if let Some(xtags) = xtags {
            row["xtags"] = json!(xtags);
        }
        row
    }

    fn chosen(offers: &[Value], quality: Quality) -> (u64, String) {
        let offer = Offer::choose(offers, quality.ladder()).unwrap();
        (
            offer.itag,
            track_language(offer.row).unwrap_or_default(),
        )
    }

    // as YouTube sends them
    const DUBBED_EN: &str = "ChQKBWFjb250EgtkdWJiZWQtYXV0bwoNCgRsYW5nEgVlbi1VUw";
    const ORIGINAL_JA: &str = "ChEKBWFjb250EghvcmlnaW5hbAoKCgRsYW5nEgJqYQ";

    #[test]
    fn plays_the_original_sound_and_not_a_dubbed_one() {
        assert_eq!(audio_content(DUBBED_EN).as_deref(), Some("dubbed-auto"));
        assert_eq!(audio_content(ORIGINAL_JA).as_deref(), Some("original"));
        for junk in ["", "?", "Ch", "ChQKBWFj", "AAAA"] {
            assert_eq!(audio_content(junk), None, "{junk}");
        }

        // a player that starts with the listener's language marks that one
        let english = json!({"displayName": "英語 (US)", "id": "en-US.10", "audioIsDefault": true});
        let japanese = json!({"displayName": "日本語", "id": "ja.4", "audioIsDefault": false});
        let tagged = [
            stream(251, english.clone(), Some(DUBBED_EN)),
            stream(140, english.clone(), Some(DUBBED_EN)),
            stream(140, japanese.clone(), Some(ORIGINAL_JA)),
            stream(251, japanese.clone(), Some(ORIGINAL_JA)),
        ];
        assert_eq!(chosen(&tagged, Quality::Auto), (251, "ja".into()));
        assert_eq!(chosen(&tagged, Quality::Aac), (140, "ja".into()));
        // the sound comes before its quality
        assert_eq!(chosen(&tagged[..3], Quality::Auto), (140, "ja".into()));

        // told by the track alone
        let untagged = [stream(251, english, None), stream(251, japanese, None)];
        assert_eq!(chosen(&untagged, Quality::Auto), (251, "ja".into()));
        let named = [
            stream(251, json!({"id": "en.1", "displayName": "English"}), None),
            stream(251, json!({"id": "ja.2", "displayName": "Japanese original"}), None),
        ];
        assert_eq!(chosen(&named, Quality::Auto), (251, "ja".into()));
        let started = [
            stream(251, json!({"id": "en.1", "displayName": "English"}), None),
            stream(251, json!({"id": "ja.2", "displayName": "Japanese", "audioIsDefault": true}), None),
        ];
        assert_eq!(chosen(&started, Quality::Auto), (251, "ja".into()));
    }

    #[test]
    fn a_song_with_one_sound_keeps_the_quality_ladder() {
        let song = [stream(140, Value::Null, None), stream(251, Value::Null, None)];
        assert_eq!(chosen(&song, Quality::Auto).0, 251);
        assert_eq!(chosen(&song, Quality::Aac).0, 140);
        // nothing but a dubbed one is still better than silence
        let dubbed = [stream(251, json!({"id": "en-US.10"}), Some(DUBBED_EN))];
        assert_eq!(chosen(&dubbed, Quality::Low).0, 251);
        assert!(Offer::choose(&[], Quality::Auto.ladder()).is_none());
    }

    #[tokio::test]
    async fn only_the_last_session_change_counts_and_it_does_not_wait() {
        let music = Arc::new(YoutubeMusic::new(None).unwrap());
        let sign_in = music.begin_session_change();
        let sign_out = music.begin_session_change();
        // run in the wrong order, as two workers may
        assert_eq!(music.set_session("", sign_out).await, Some(Ok(())));
        assert_eq!(music.set_session("not a session", sign_in).await, None);

        // one stuck behind another gives way as soon as a later one is made
        let held = music.session_changes.lock().await;
        let turn = music.begin_session_change();
        let waiting = tokio::spawn({
            let music = Arc::clone(&music);
            async move { music.set_session("", turn).await }
        });
        tokio::task::yield_now().await;
        let last = music.begin_session_change();
        assert_eq!(waiting.await.unwrap(), None);
        drop(held);
        assert_eq!(music.set_session("", last).await, Some(Ok(())));
    }

    // Optional end-to-end public playback check. It opens the same decoder as
    // playback, without a user session, history submission or an audio device.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    #[ignore = "requires public YouTube network access and SWIFTIFY_TEST_YOUTUBE_ID"]
    async fn public_audio_first_second_decodes() {
        let id = std::env::var("SWIFTIFY_TEST_YOUTUBE_ID").expect("set a public YouTube video ID");
        assert!(is_video_id(&id));
        let music = YoutubeMusic::new(None).unwrap();
        for quality in [Quality::Auto, Quality::Aac, Quality::Low] {
            let (media, _, format) = music.media(&id, quality).await.expect("resolve public audio");
            let count = tokio::task::spawn_blocking(move || {
                let opened = media.open(MediaCancellation::default()).expect("open public audio");
                use rodio::Source;
                let samples = usize::from(opened.decoder.channels()) * opened.decoder.sample_rate() as usize;
                let failure = opened.failure.clone();
                let count = opened.decoder.take(samples).count();
                assert_eq!(failure.kind(), None);
                assert_eq!(count, samples);
                count
            }).await.unwrap();
            println!("{quality:?} itag={} {}: {count} decoded samples", format.itag, format.codec);
        }
    }

    #[test]
    fn loudness_comes_from_the_track_and_only_lowers_the_level() {
        let offer = json!({"itag": 251, "loudnessDb": 0.0006});
        let loud = json!({"playerConfig": {"audioConfig": {"loudnessDb": 6.0, "perceptualLoudnessDb": -1.0}}});
        assert_eq!(content_loudness_db(&loud, &offer), Some(6.0));
        assert!((loudness_gain(Some(6.0)) - 0.501_187).abs() < 1e-5);

        let quiet = json!({"playerConfig": {"audioConfig": {"loudnessDb": -1.784}}});
        assert_eq!(content_loudness_db(&quiet, &offer), Some(-1.784));
        assert_eq!(loudness_gain(Some(-1.784)), 1.0);
        assert_eq!(loudness_gain(None), 1.0);
        assert_eq!(loudness_gain(Some(0.0)), 1.0);
        // the floor keeps a misreported value from silencing the song
        assert!((loudness_gain(Some(50.0)) - 10f32.powf(-24.0 / 20.0)).abs() < 1e-6);
    }

    #[test]
    fn format_loudness_needs_the_response_to_vouch_for_it() {
        let offer = json!({"itag": 251, "loudnessDb": 5.22});
        let unflagged = json!({"playerConfig": {"audioConfig": {}}});
        assert_eq!(content_loudness_db(&unflagged, &offer), None);
        let flagged = json!({"playerConfig": {"audioConfig": {"enablePerFormatLoudness": true}}});
        assert_eq!(content_loudness_db(&flagged, &offer), Some(5.22));
        let nonsense = json!({"playerConfig": {"audioConfig": {"loudnessDb": f64::MAX}}});
        assert_eq!(content_loudness_db(&nonsense, &offer), None);
        assert_eq!(content_loudness_db(&json!({}), &offer), None);
    }

    #[test]
    fn warm_media_matches_prefetched_quality_for_all_modes() {
        let warm_aac = WarmMedia {
            id: "abcdefgh123".to_owned(),
            quality: Quality::Aac,
            loaded: Instant::now(),
            result: Err(YoutubeError::Unavailable),
        };
        assert!(warm_aac.matches("abcdefgh123", Quality::Aac));
        assert!(!warm_aac.matches("abcdefgh123", Quality::Auto));
        assert!(!warm_aac.matches("abcdefgh123", Quality::Low));
        assert!(!warm_aac.matches("other000001", Quality::Aac));

        let warm_low = WarmMedia {
            id: "abcdefgh123".to_owned(),
            quality: Quality::Low,
            loaded: Instant::now(),
            result: Err(YoutubeError::Unavailable),
        };
        assert!(warm_low.matches("abcdefgh123", Quality::Low));
        assert!(!warm_low.matches("abcdefgh123", Quality::Auto));

        let denied = WarmMedia {
            id: "abcdefgh123".to_owned(),
            quality: Quality::Auto,
            loaded: Instant::now(),
            result: Err(YoutubeError::Denied),
        };
        assert!(denied.matches("abcdefgh123", Quality::Aac));
    }
}
