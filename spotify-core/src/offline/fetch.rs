// SPDX-License-Identifier: GPL-3.0-or-later

//! Where songs to be kept come from: the service in the app, and something
//! made up in the tests.

use std::{io, path::PathBuf, sync::Arc};

use serde::Deserialize;
use serde_json::{Value, json};
use swiftify_native_audio::media::MediaCancellation;

use super::{
    Failure,
    store::{Lyrics, Track},
};
use crate::{
    file_playback::PlaybackMedia,
    http_audio::HttpAudio,
    youtube::{StreamFormat, YoutubeError, YoutubeMusic},
};

/// Which sources of lyrics the front end has turned on.
#[derive(Clone, Debug, Default, Deserialize)]
#[serde(default)]
pub(crate) struct LyricSources {
    /// beside the service itself, in the order they are asked in
    #[serde(rename = "lyricProviders")]
    pub(crate) providers: Vec<String>,
    /// those are asked even for a song with timed lines, for timed words
    #[serde(rename = "wordLyrics")]
    pub(crate) words: bool,
}

pub(crate) trait Stream: Send + Sync {
    fn length(&self) -> u64;
    fn duration_ms(&self) -> u64;
    fn extension(&self) -> &'static str;
    fn format(&self) -> &StreamFormat;
    fn read(&self, start: u64, end: u64) -> impl Future<Output = Result<Arc<[u8]>, Failure>> + Send;
}

pub(crate) trait Source: Send + Sync + 'static {
    type Audio: Stream;
    fn open(&self, id: &str, ladder: &'static [u64]) -> impl Future<Output = Result<Self::Audio, Failure>> + Send;
    /// whether the file at `path` is audio that can be played
    fn is_whole(&self, path: PathBuf) -> impl Future<Output = bool> + Send;
    fn image(&self, url: &str) -> impl Future<Output = Result<Vec<u8>, Failure>> + Send;
    /// what was found, and whether every source gave its answer
    fn lyrics(&self, track: &Track, sources: &LyricSources) -> impl Future<Output = (Option<Lyrics>, bool)> + Send;
}

impl From<YoutubeError> for Failure {
    fn from(error: YoutubeError) -> Self {
        match error {
            YoutubeError::Network => Self::Network,
            YoutubeError::HttpStatus(code) if code >= 500 || code == 408 => Self::Network,
            YoutubeError::Denied | YoutubeError::Credentials => Self::Refused,
            YoutubeError::Unavailable | YoutubeError::InvalidRequest => Self::Unavailable,
            _ => Self::Broken,
        }
    }
}

/// How a request for a piece of audio went wrong. An address the service gave
/// out may have run out as well as been refused; the next try gets a new one.
fn read_failure(error: &io::Error) -> Failure {
    match error.kind() {
        io::ErrorKind::PermissionDenied => Failure::Refused,
        io::ErrorKind::InvalidData | io::ErrorKind::InvalidInput => Failure::Broken,
        _ => Failure::Network,
    }
}

pub(crate) struct Song {
    audio: HttpAudio,
    duration: u64,
    format: StreamFormat,
}

impl Stream for Song {
    fn length(&self) -> u64 {
        self.audio.len()
    }

    fn duration_ms(&self) -> u64 {
        self.duration
    }

    fn extension(&self) -> &'static str {
        self.audio.extension()
    }

    fn format(&self) -> &StreamFormat {
        &self.format
    }

    async fn read(&self, start: u64, end: u64) -> Result<Arc<[u8]>, Failure> {
        self.audio.read_range(start, end).await.map_err(|error| read_failure(&error))
    }
}

/// The service, through the session that plays from it too.
pub(crate) struct Service(pub(crate) Arc<YoutubeMusic>);

impl Source for Service {
    type Audio = Song;

    async fn open(&self, id: &str, ladder: &'static [u64]) -> Result<Song, Failure> {
        let (audio, duration, format) = self.0.download(id, ladder).await?;
        Ok(Song { audio, duration, format })
    }

    async fn is_whole(&self, path: PathBuf) -> bool {
        tokio::task::spawn_blocking(move || {
            PlaybackMedia::File(path)
                .open(MediaCancellation::default())
                .is_ok_and(|opened| opened.decoder.take(4_096).count() > 0)
        })
        .await
        .unwrap_or(false)
    }

    async fn image(&self, url: &str) -> Result<Vec<u8>, Failure> {
        Ok(self.0.image(url).await?)
    }

    async fn lyrics(&self, track: &Track, sources: &LyricSources) -> (Option<Lyrics>, bool) {
        find_lyrics(track, sources, |request| self.0.catalogue(request)).await
    }
}

/// Looks for lyrics as the players do: an episode has the captions of its
/// video, a song what the service has, and what the other sources have where
/// that is none, not timed, or not by the word where words are wanted.
async fn find_lyrics<F>(track: &Track, sources: &LyricSources, ask: impl Fn(Value) -> F) -> (Option<Lyrics>, bool)
where
    F: Future<Output = Result<Value, YoutubeError>>,
{
    let operation = if track.podcast { "captions" } else { "lyrics" };
    let mut settled = true;
    let mut found: Option<(Lyrics, bool)> = None;
    let mut known = None;
    match ask(json!({"operation": operation, "id": track.id})).await {
        Ok(reply) => {
            let lyrics = Lyrics { reply: reply.to_string(), external: false, duration_ms: track.duration_ms };
            found = lyrics.timed().map(|timed| (lyrics, timed));
            known = found.is_some().then_some(reply);
        }
        Err(YoutubeError::Unavailable) => {}
        Err(_) => settled = false,
    }
    let timed = found.as_ref().is_some_and(|(_, timed)| *timed);
    let named = !track.title.trim().is_empty() && !track.artist.trim().is_empty();
    if !track.podcast && !sources.providers.is_empty() && named && (!timed || sources.words) {
        let mut request = json!({
            "operation": "fallback_lyrics", "title": track.title, "artist": track.artist, "album": track.album,
            "durationMs": track.duration_ms, "providers": sources.providers, "videoId": track.id,
        });
        if let Some(known) = known {
            request["known"] = known;
        }
        match ask(request).await {
            Ok(reply) => {
                let lyrics = Lyrics { reply: reply.to_string(), external: true, duration_ms: track.duration_ms };
                if let Some(better) = lyrics.timed()
                    && (better || found.is_none())
                {
                    found = Some((lyrics, better));
                }
            }
            Err(YoutubeError::Unavailable) => {}
            Err(_) => settled = false,
        }
    }
    (found.map(|(lyrics, _)| lyrics), settled)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::offline::store::tests::track;
    use std::sync::Mutex;

    /// looks for lyrics with the replies given for each operation
    async fn find(track: &Track, providers: &[&str], words: bool, replies: &Value) -> (Option<Lyrics>, bool, Vec<Value>) {
        let asked = Mutex::new(Vec::new());
        let sources = LyricSources { providers: providers.iter().map(|name| (*name).to_owned()).collect(), words };
        let (found, settled) = find_lyrics(track, &sources, |request| {
            let reply = replies[request["operation"].as_str().unwrap()].clone();
            asked.lock().unwrap().push(request);
            async move { if reply.is_null() { Err(YoutubeError::Network) } else { Ok(reply) } }
        })
        .await;
        (found, settled, asked.into_inner().unwrap())
    }

    #[tokio::test]
    async fn an_episode_gets_its_captions_and_a_song_the_best_there_is() {
        let timed = json!({"timed": true, "lines": [{"text": "a", "startMs": 0}]});
        let plain = json!({"timed": false, "lines": [{"text": "a"}]});
        let none = json!({"timed": false, "lines": []});
        let synced = json!({"syncedLyrics": "[00:01.00] a"});

        let mut episode = track("aaaaaaaaaaa");
        episode.podcast = true;
        let (found, settled, asked) = find(&episode, &["lrclib"], true, &json!({"captions": timed})).await;
        assert!(settled && found.unwrap().timed() == Some(true));
        assert_eq!(asked, [json!({"operation": "captions", "id": "aaaaaaaaaaa"})]);

        let song = track("aaaaaaaaaaa");
        let (found, _, asked) = find(&song, &["lrclib"], false, &json!({"lyrics": timed})).await;
        assert!(!found.unwrap().external && asked.len() == 1);

        let replies = json!({"lyrics": plain, "fallback_lyrics": synced});
        let (found, settled, asked) = find(&song, &["lrclib"], false, &replies).await;
        assert!(settled && found.unwrap().external);
        assert_eq!(asked[1]["known"], plain);
        // turned off, the others are not asked
        let (found, _, asked) = find(&song, &[], true, &replies).await;
        assert!(!found.unwrap().external && asked.len() == 1);

        // plain ones of others do not take the place of the service's
        let replies = json!({"lyrics": plain, "fallback_lyrics": {"plainLyrics": "b"}});
        assert!(!find(&song, &["lrclib"], false, &replies).await.0.unwrap().external);

        let (found, settled, _) = find(&song, &["lrclib"], false, &json!({"lyrics": none})).await;
        assert!(found.is_none() && !settled);
        let nothing = json!({"lyrics": none, "fallback_lyrics": {}});
        let (found, settled, _) = find(&song, &["lrclib"], false, &nothing).await;
        assert!(found.is_none() && settled);
    }
}
