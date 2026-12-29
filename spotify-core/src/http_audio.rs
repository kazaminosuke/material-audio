// SPDX-License-Identifier: GPL-3.0-or-later

//! Cookie-free, seekable reads of one authorized CDN audio object.

use std::{
    collections::VecDeque,
    io::{self, Read, Seek, SeekFrom},
    sync::{
        Arc, Mutex, PoisonError,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};

use reqwest::{
    Client, Response, StatusCode, Url,
    header::{ACCEPT_ENCODING, CONTENT_ENCODING, CONTENT_LENGTH, CONTENT_RANGE, HeaderMap, LOCATION, RANGE},
};
use swiftify_native_audio::media::{MediaCancellation, MediaInput, MediaProvider};
use tokio::{runtime::Handle, time};

const BLOCK_BYTES: u64 = 64 * 1024;
/// the first 24 seconds of a song at 256 kbps, and a little over
const CACHED_BLOCKS: usize = 14;
const MAX_REDIRECTS: usize = 3;
const MAX_LOCATOR_BYTES: usize = 16 * 1024;
const DEADLINE: Duration = Duration::from_secs(3);
/// for the longer ranges a song is kept in; nothing waits for these to play
const DOWNLOAD_DEADLINE: Duration = Duration::from_secs(17);
const CANCEL_POLL: Duration = Duration::from_millis(10);
const REDIRECT_TTL: Duration = Duration::from_secs(300);
const MID_STREAM_RETRY_BACKOFFS: [Duration; 2] =
    [Duration::from_millis(100), Duration::from_millis(250)];

#[derive(Clone)]
pub(crate) struct HttpAudio {
    object: Arc<RemoteObject>,
}

impl HttpAudio {
    /// The client must disable automatic redirects, decoding, retries, and
    /// credential defaults. Session headers are applied to Music requests only.
    pub(crate) fn new(
        client: Client,
        url: Url,
        len: u64,
        extension: &str,
        handle: Handle,
        index_range: Option<(u64, u64)>,
    ) -> Result<Self, String> {
        let extension = match extension {
            "webm" => "webm",
            "m4a" => "m4a",
            _ => return Err("unsupported audio container".into()),
        };
        if !valid_cdn_url(&url) || len == 0 {
            return Err("invalid audio locator".into());
        }
        let index_blocks = index_range
            .filter(|&(start, end)| start <= end && end < len)
            .map(|(start, end)| {
                let first = start / BLOCK_BYTES;
                (first, (end / BLOCK_BYTES).min(first + 1))
            });
        Ok(Self {
            object: Arc::new(RemoteObject {
                client,
                url,
                allow_url: valid_cdn_url,
                len,
                extension,
                handle,
                index_blocks,
                cache: Mutex::new(BlockCache::new(len, index_blocks)),
                redirect: Mutex::new(None),
                redirect_ttl: REDIRECT_TTL,
                miss: tokio::sync::Mutex::new(()),
                denied: AtomicBool::new(false),
            }),
        })
    }

    pub(crate) fn len(&self) -> u64 {
        self.object.len
    }

    pub(crate) fn extension(&self) -> &'static str {
        self.object.extension
    }

    /// The bytes from `start` through `end`, past the blocks kept for playing.
    pub(crate) async fn read_range(&self, start: u64, end: u64) -> io::Result<Arc<[u8]>> {
        if start > end || end >= self.object.len {
            return Err(io::ErrorKind::InvalidInput.into());
        }
        self.object.check(&MediaCancellation::default())?;
        self.object.fetch_range(start, end, DOWNLOAD_DEADLINE).await
    }

    pub(crate) fn prebuffer(&self, cancellation: &MediaCancellation) -> io::Result<()> {
        self.object.block(0, cancellation, false)?;
        if let Some((first, last)) = self.object.index_blocks {
            for block in first..=last {
                self.object.block(block, cancellation, false)?;
            }
        }
        Ok(())
    }
}

pub(crate) fn valid_cdn_url(url: &Url) -> bool {
    url.scheme() == "https"
        && url.domain().is_some_and(|domain| {
            domain == "googlevideo.com" || domain.ends_with(".googlevideo.com")
        })
        && url.port_or_known_default() == Some(443)
        && url.username().is_empty()
        && url.password().is_none()
        && url.fragment().is_none()
        && url.path() == "/videoplayback"
        && url.as_str().len() <= MAX_LOCATOR_BYTES
}

impl MediaProvider for HttpAudio {
    fn open(&self) -> io::Result<MediaInput> {
        self.open_cancellable(MediaCancellation::default())
    }

    fn open_cancellable(&self, cancellation: MediaCancellation) -> io::Result<MediaInput> {
        // Verify the first audio block before probing its format.
        self.prebuffer(&cancellation)?;
        let reader = HttpReader {
            object: Arc::clone(&self.object),
            position: 0,
            cancellation,
            terminal: None,
        };
        Ok(MediaInput::new(
            reader,
            Some(self.object.len),
            Some(self.object.extension.to_owned()),
        ))
    }
}

struct CachedRedirect {
    url: Url,
    cached_at: Instant,
}

struct RemoteObject {
    client: Client,
    url: Url,
    allow_url: fn(&Url) -> bool,
    len: u64,
    extension: &'static str,
    handle: Handle,
    index_blocks: Option<(u64, u64)>,
    cache: Mutex<BlockCache>,
    redirect: Mutex<Option<CachedRedirect>>,
    redirect_ttl: Duration,
    miss: tokio::sync::Mutex<()>,
    denied: AtomicBool,
}

impl RemoteObject {
    fn check(&self, cancellation: &MediaCancellation) -> io::Result<()> {
        if cancellation.is_cancelled() {
            return Err(io::ErrorKind::ConnectionAborted.into());
        }
        if self.denied.load(Ordering::Acquire) {
            return Err(io::ErrorKind::PermissionDenied.into());
        }
        Ok(())
    }

    fn cached(&self, index: u64) -> Option<Arc<[u8]>> {
        self.cache
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .get(index)
    }

    fn cached_redirect(&self) -> Option<Url> {
        let mut slot = self.redirect.lock().unwrap_or_else(PoisonError::into_inner);
        match slot.as_ref() {
            Some(cached) if cached.cached_at.elapsed() < self.redirect_ttl => {
                Some(cached.url.clone())
            }
            Some(_) => {
                *slot = None;
                None
            }
            None => None,
        }
    }

    fn store_redirect(&self, final_url: Url) {
        let mut slot = self.redirect.lock().unwrap_or_else(PoisonError::into_inner);
        if final_url == self.url {
            *slot = None;
        } else if slot.as_ref().is_none_or(|cached| cached.url != final_url) {
            *slot = Some(CachedRedirect {
                url: final_url,
                cached_at: Instant::now(),
            });
        }
    }

    fn clear_redirect(&self) {
        *self.redirect.lock().unwrap_or_else(PoisonError::into_inner) = None;
    }

    fn block(
        &self,
        index: u64,
        cancellation: &MediaCancellation,
        retry_transient: bool,
    ) -> io::Result<Arc<[u8]>> {
        self.check(cancellation)?;
        if let Some(block) = self.cached(index) {
            return Ok(block);
        }

        // Decoder preparation runs in spawn_blocking; playback reads on the
        // PCM producer thread. Neither the audio callback nor the async
        // control runtime performs synchronous network I/O.
        self.handle.block_on(async {
            let fetch = async {
                // At most one in-flight request per locator, including the old
                // and new decoders while a seek is being prepared.
                let _miss = self.miss.lock().await;
                let mut attempt = 0;
                loop {
                    self.check(cancellation)?;
                    if let Some(block) = self.cached(index) {
                        return Ok(block);
                    }
                    match self.fetch(index).await {
                        Ok(block) => {
                            self.check(cancellation)?;
                            self.cache
                                .lock()
                                .unwrap_or_else(PoisonError::into_inner)
                                .insert(index, Arc::clone(&block));
                            return Ok(block);
                        }
                        Err(error)
                            if retry_transient
                                && attempt < MID_STREAM_RETRY_BACKOFFS.len()
                                && is_retryable_mid_stream(&error) =>
                        {
                            let delay = MID_STREAM_RETRY_BACKOFFS[attempt];
                            attempt += 1;
                            time::sleep(delay).await;
                        }
                        Err(error) => return Err(error),
                    }
                }
            };
            tokio::select! {
                biased;
                _ = cancelled(cancellation) => Err(io::ErrorKind::ConnectionAborted.into()),
                result = fetch => result,
            }
        })
    }

    async fn fetch(&self, index: u64) -> io::Result<Arc<[u8]>> {
        let start = index * BLOCK_BYTES;
        let end = start.saturating_add(BLOCK_BYTES - 1).min(self.len - 1);
        self.fetch_range(start, end, DEADLINE).await
    }

    async fn fetch_range(&self, start: u64, end: u64, deadline: Duration) -> io::Result<Arc<[u8]>> {
        if let Some(cached) = self.cached_redirect() {
            match time::timeout(deadline, self.fetch_once(&cached, false, start, end)).await {
                Ok(Ok((block, final_url))) => {
                    self.store_redirect(final_url);
                    return Ok(block);
                }
                Ok(Err(_)) | Err(_) => {
                    // A cached edge redirect can expire, move, or fail transiently.
                    // Evict it and re-resolve once from the initial locator before
                    // poisoning `denied` or surfacing a block error.
                    self.clear_redirect();
                }
            }
        }
        let (block, final_url) =
            time::timeout(deadline, self.fetch_once(&self.url, true, start, end))
                .await
                .unwrap_or_else(|_| Err(io::ErrorKind::TimedOut.into()))?;
        self.store_redirect(final_url);
        Ok(block)
    }

    async fn fetch_once(
        &self,
        target: &Url,
        from_initial: bool,
        start: u64,
        end: u64,
    ) -> io::Result<(Arc<[u8]>, Url)> {
        let wanted = (end - start + 1) as usize;
        let (mut response, final_url) =
            request_range(&self.client, target, start, end, self.allow_url).await?;

        match response.status() {
            StatusCode::UNAUTHORIZED
            | StatusCode::FORBIDDEN
            | StatusCode::PROXY_AUTHENTICATION_REQUIRED
            | StatusCode::UNAVAILABLE_FOR_LEGAL_REASONS => {
                if from_initial {
                    self.denied.store(true, Ordering::Release);
                }
                return Err(fetch_error(
                    io::ErrorKind::PermissionDenied,
                    "CDN refused access",
                ));
            }
            code @ (StatusCode::REQUEST_TIMEOUT
            | StatusCode::INTERNAL_SERVER_ERROR
            | StatusCode::BAD_GATEWAY
            | StatusCode::SERVICE_UNAVAILABLE
            | StatusCode::GATEWAY_TIMEOUT) => {
                return Err(io::Error::new(
                    io::ErrorKind::ResourceBusy,
                    AudioFetchError::Status(code),
                ));
            }
            StatusCode::PARTIAL_CONTENT => {}
            StatusCode::NO_CONTENT => {
                return Err(fetch_error(
                    io::ErrorKind::UnexpectedEof,
                    "empty CDN response",
                ));
            }
            _ => {
                return Err(fetch_error(
                    io::ErrorKind::InvalidData,
                    "CDN did not return HTTP 206",
                ));
            }
        }
        if response.content_length() == Some(0) {
            return Err(fetch_error(
                io::ErrorKind::UnexpectedEof,
                "empty CDN response",
            ));
        }
        if !valid_response(response.headers(), start, end, self.len) {
            return Err(fetch_error(
                io::ErrorKind::InvalidData,
                "CDN returned an invalid byte range",
            ));
        }

        let mut block = Vec::with_capacity(wanted);
        while let Some(chunk) = response.chunk().await.map_err(request_error)? {
            if chunk.len() > wanted - block.len() {
                return Err(fetch_error(
                    io::ErrorKind::InvalidData,
                    "CDN response exceeded the requested byte range",
                ));
            }
            block.extend_from_slice(&chunk);
        }
        if block.len() != wanted {
            let reason = if block.is_empty() {
                "empty CDN response"
            } else {
                "incomplete CDN byte range"
            };
            return Err(fetch_error(io::ErrorKind::UnexpectedEof, reason));
        }
        Ok((Arc::from(block), final_url))
    }
}

fn is_retryable_mid_stream(error: &io::Error) -> bool {
    matches!(
        error.kind(),
        io::ErrorKind::ResourceBusy
            | io::ErrorKind::TimedOut
            | io::ErrorKind::ConnectionRefused
            | io::ErrorKind::ConnectionReset
            | io::ErrorKind::UnexpectedEof
            | io::ErrorKind::HostUnreachable
            | io::ErrorKind::NetworkUnreachable
    )
}

/// Never propagate arbitrary server text or a signed URL across the audio boundary.
#[derive(Debug)]
enum AudioFetchError {
    Reason(&'static str),
    Status(StatusCode),
}

impl std::fmt::Display for AudioFetchError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Reason(reason) => f.write_str(reason),
            Self::Status(status) => write!(f, "CDN returned HTTP {}", status.as_u16()),
        }
    }
}

impl std::error::Error for AudioFetchError {}

fn fetch_error(kind: io::ErrorKind, reason: &'static str) -> io::Error {
    io::Error::new(kind, AudioFetchError::Reason(reason))
}

/// A fixed category for the player's existing bounded reconnect policy. Keep the
/// reason separate from the category and do not retry denials or malformed media.
pub(crate) fn describe_fetch_error(error: &io::Error) -> String {
    let kind = error.kind();
    let category = if matches!(kind, io::ErrorKind::ResourceBusy | io::ErrorKind::TimedOut
        | io::ErrorKind::ConnectionRefused | io::ErrorKind::ConnectionReset
        | io::ErrorKind::HostUnreachable | io::ErrorKind::NetworkUnreachable) {
        "temporary audio fetch failure"
    } else {
        "could not fetch audio stream"
    };
    if let Some(reason) = error.get_ref().and_then(|cause| cause.downcast_ref::<AudioFetchError>()) {
        format!("{category}: {reason}")
    } else {
        format!("{category}: {kind}")
    }
}

fn redirect_target(
    current: &Url,
    headers: &HeaderMap,
    allow: impl Fn(&Url) -> bool,
) -> io::Result<Url> {
    let invalid = || fetch_error(io::ErrorKind::InvalidData, "invalid CDN redirect target");
    let mut locations = headers.get_all(LOCATION).iter();
    let raw = locations.next().and_then(|h| h.to_str().ok()).ok_or_else(invalid)?;
    if locations.next().is_some()
        || raw.is_empty()
        || raw.len() > MAX_LOCATOR_BYTES
        || !raw.bytes().all(|b| b.is_ascii_graphic() && b != b'\\')
    {
        return Err(invalid());
    }
    current.join(raw).ok().filter(allow).ok_or_else(invalid)
}

async fn request_range(
    client: &Client,
    initial: &Url,
    start: u64,
    end: u64,
    allow: impl Fn(&Url) -> bool,
) -> io::Result<(Response, Url)> {
    // The client never follows redirects automatically. Recreate the range
    // request at each verified target with no Music cookies/auth or referrer.
    if !allow(initial) {
        return Err(fetch_error(io::ErrorKind::InvalidData, "invalid CDN audio locator"));
    }
    let range = format!("bytes={start}-{end}");
    let mut visited = vec![initial.clone()];
    loop {
        let current = visited.last().expect("initial URL");
        let response = client
            .get(current.clone())
            .header(RANGE, range.as_str())
            .header(ACCEPT_ENCODING, "identity")
            .send()
            .await
            .map_err(request_error)?;
        if !matches!(
            response.status(),
            StatusCode::MOVED_PERMANENTLY | StatusCode::FOUND | StatusCode::SEE_OTHER
                | StatusCode::TEMPORARY_REDIRECT | StatusCode::PERMANENT_REDIRECT
        ) {
            return Ok((response, visited.pop().expect("initial URL")));
        }
        let next = redirect_target(current, response.headers(), &allow)?;
        if visited.contains(&next) {
            return Err(fetch_error(io::ErrorKind::InvalidData, "CDN redirect loop"));
        }
        if visited.len() > MAX_REDIRECTS {
            return Err(fetch_error(io::ErrorKind::InvalidData, "too many CDN redirects"));
        }
        visited.push(next);
    }
}

async fn cancelled(cancellation: &MediaCancellation) {
    while !cancellation.is_cancelled() {
        time::sleep(CANCEL_POLL).await;
    }
}

fn source_io_kind(error: &reqwest::Error) -> Option<io::ErrorKind> {
    let mut source = std::error::Error::source(error);
    while let Some(cause) = source {
        if let Some(io_err) = cause.downcast_ref::<io::Error>() {
            return Some(io_err.kind());
        }
        source = cause.source();
    }
    None
}

fn request_error(error: reqwest::Error) -> io::Error {
    // Reqwest errors can include the signed URL. Keep only a static category.
    let kind = if error.is_timeout() {
        io::ErrorKind::TimedOut
    } else if error.is_connect() {
        io::ErrorKind::ConnectionRefused
    } else if error.is_body() {
        io::ErrorKind::UnexpectedEof
    } else if matches!(
        source_io_kind(&error),
        Some(io::ErrorKind::ConnectionReset | io::ErrorKind::BrokenPipe | io::ErrorKind::UnexpectedEof)
    ) {
        io::ErrorKind::ConnectionReset
    } else {
        io::ErrorKind::ConnectionAborted
    };
    kind.into()
}

fn valid_response(headers: &HeaderMap, start: u64, end: u64, len: u64) -> bool {
    let mut ranges = headers.get_all(CONTENT_RANGE).iter();
    let expected = format!("bytes {start}-{end}/{len}");
    ranges.next().and_then(|value| value.to_str().ok()) == Some(expected.as_str())
        && ranges.next().is_none()
        && headers
            .get_all(CONTENT_ENCODING)
            .iter()
            .all(|value| value.as_bytes().eq_ignore_ascii_case(b"identity"))
        && headers.get(CONTENT_LENGTH).is_none_or(|value| {
            value.to_str().ok().and_then(|raw| raw.parse().ok()) == Some(end - start + 1)
        })
}

struct BlockCache {
    entries: VecDeque<(u64, Arc<[u8]>)>,
    tail: u64,
    index: Option<(u64, u64)>,
}

impl BlockCache {
    fn new(len: u64, index: Option<(u64, u64)>) -> Self {
        Self {
            entries: VecDeque::with_capacity(CACHED_BLOCKS),
            tail: (len - 1) / BLOCK_BYTES,
            index,
        }
    }

    fn get(&mut self, index: u64) -> Option<Arc<[u8]>> {
        let position = self.entries.iter().position(|(key, _)| *key == index)?;
        let entry = self.entries.remove(position)?;
        let block = Arc::clone(&entry.1);
        self.entries.push_front(entry);
        Some(block)
    }

    fn insert(&mut self, index: u64, block: Arc<[u8]>) {
        if self.entries.len() == CACHED_BLOCKS {
            // Keep MP4 initialization, the advertised index, and the tail
            // where an unadvertised moov box can reside.
            let tail_start = self.tail.saturating_sub(1);
            let position = self.entries.iter().rposition(|(key, _)| {
                *key != 0
                    && *key < tail_start
                    && self
                        .index
                        .is_none_or(|(start, end)| !(start..=end).contains(key))
            });
            if let Some(position) = position {
                self.entries.remove(position);
            } else {
                return;
            }
        }
        self.entries.push_front((index, block));
    }
}

struct HttpReader {
    object: Arc<RemoteObject>,
    position: u64,
    cancellation: MediaCancellation,
    terminal: Option<io::ErrorKind>,
}

impl Read for HttpReader {
    fn read(&mut self, buffer: &mut [u8]) -> io::Result<usize> {
        if buffer.is_empty() {
            return Ok(0);
        }
        self.object.check(&self.cancellation)?;
        if let Some(kind) = self.terminal {
            return Err(kind.into());
        }
        if self.position >= self.object.len {
            return Ok(0);
        }

        let index = self.position / BLOCK_BYTES;
        let block = self
            .object
            .block(index, &self.cancellation, true)
            .inspect_err(|error| {
                self.terminal = Some(error.kind());
            })?;
        let offset = (self.position % BLOCK_BYTES) as usize;
        let count = buffer.len().min(block.len() - offset);
        buffer[..count].copy_from_slice(&block[offset..offset + count]);
        self.position += count as u64;
        Ok(count)
    }
}

impl Seek for HttpReader {
    fn seek(&mut self, from: SeekFrom) -> io::Result<u64> {
        self.object.check(&self.cancellation)?;
        self.position = match from {
            SeekFrom::Start(offset) => Some(offset),
            SeekFrom::End(delta) => self.object.len.checked_add_signed(delta),
            SeekFrom::Current(delta) => self.position.checked_add_signed(delta),
        }
        .ok_or(io::ErrorKind::InvalidInput)?;
        Ok(self.position)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{
        io::{BufRead, BufReader, Write},
        net::{TcpListener, TcpStream},
        sync::mpsc,
        thread,
    };

    #[test]
    fn only_direct_https_cdn_locators_are_allowed() {
        let valid = "https://rr1---sn-example.googlevideo.com/videoplayback?sig=test";
        assert!(valid_cdn_url(&Url::parse(valid).unwrap()));
        for invalid in [
            "http://rr1.googlevideo.com/videoplayback",
            "https://googlevideo.com.evil.example/videoplayback",
            "https://badgooglevideo.com/videoplayback",
            "https://1234@googlevideo.com/videoplayback",
            "https://googlevideo.com:8080/videoplayback",
            "https://googlevideo.com/redirect",
            "https://googlevideo.com/videoplayback#fragment",
        ] {
            assert!(!valid_cdn_url(&Url::parse(invalid).unwrap()), "{invalid}");
        }
    }

    #[test]
    fn location_is_revalidated_and_not_merged_with_original_query() {
        let from = Url::parse("https://r1.googlevideo.com/videoplayback?sig=old").unwrap();
        let mut headers = HeaderMap::new();
        headers.insert(LOCATION, "https://r2.googlevideo.com/videoplayback?sig=new".parse().unwrap());
        assert_eq!(redirect_target(&from, &headers, valid_cdn_url).unwrap().query(), Some("sig=new"));
        headers.append(LOCATION, "/videoplayback?sig=duplicate".parse().unwrap());
        assert!(redirect_target(&from, &headers, valid_cdn_url).is_err());
        headers.clear();
        assert!(redirect_target(&from, &headers, valid_cdn_url).is_err());
        for bad in [
            "http://r2.googlevideo.com/videoplayback",
            "https://r2.googlevideo.com:8443/videoplayback",
            "https://example.invalid/videoplayback",
            "https://127.0.0.1/videoplayback",
            "https://[::1]/videoplayback",
            "https://name@r2.googlevideo.com/videoplayback",
            "https://music.youtube.com/videoplayback",
            "/unsupported",
            "/videoplayback#fragment",
        ] {
            headers.insert(LOCATION, bad.parse().unwrap());
            assert!(redirect_target(&from, &headers, valid_cdn_url).is_err());
        }
    }

    fn expect_range(listener: &TcpListener, path: &str, range: &str) -> TcpStream {
        let end = std::time::Instant::now() + DEADLINE;
        let mut stream = loop {
            match listener.accept() {
                Ok((stream, _)) => break stream,
                Err(e) if e.kind() == io::ErrorKind::WouldBlock && std::time::Instant::now() < end =>
                    thread::sleep(Duration::from_millis(5)),
                Err(e) => panic!("expected {path}: {e}"),
            }
        };
        stream.set_nonblocking(false).unwrap();
        stream.set_read_timeout(Some(DEADLINE)).unwrap();
        let mut reader = BufReader::new(&mut stream);
        let mut headers = String::new();
        loop {
            assert_ne!(reader.read_line(&mut headers).unwrap(), 0);
            if headers.ends_with("\r\n\r\n") { break; }
        }
        assert!(headers.starts_with(&format!("GET {path} HTTP/1.1\r\n")));
        let headers = headers.to_ascii_lowercase();
        assert_eq!(headers.matches("\r\nrange:").count(), 1);
        assert!(headers.contains(&format!("\r\nrange: bytes={range}\r\n")));
        assert_eq!(headers.matches("\r\naccept-encoding: identity\r\n").count(), 1);
        for marker in ["\r\ncookie:", "\r\nauthorization:", "\r\nreferer:"] {
            assert!(!headers.contains(marker));
        }
        stream
    }

    fn range_trace(responses: &[(&str, &str)]) -> io::Result<(StatusCode, String)> {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        listener.set_nonblocking(true).unwrap();
        let root = Url::parse(&format!("http://{}/media?hop=0", listener.local_addr().unwrap())).unwrap();
        let responses: Vec<_> = responses.iter().map(|(path, reply)| (path.to_string(), reply.to_string())).collect();
        let server = thread::spawn(move || {
            for (path, reply) in responses {
                let mut stream = expect_range(&listener, &path, "0-7");
                stream.write_all(reply.as_bytes()).unwrap();
            }
            listener
        });
        let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
        let client = Client::builder().no_proxy().redirect(reqwest::redirect::Policy::none()).build().unwrap();
        let result = runtime.block_on(async {
            let (response, _) = time::timeout(DEADLINE, request_range(&client, &root, 0, 7, |url| {
                url.origin() == root.origin() && url.path() == "/media"
            })).await.expect("test server deadline")?;
            let status = response.status();
            if status == StatusCode::PARTIAL_CONTENT {
                assert!(valid_response(response.headers(), 0, 7, 8));
            }
            Ok((status, response.text().await.unwrap()))
        });
        let listener = server.join().unwrap();
        assert!(listener.accept().is_err(), "an unexpected extra request was made");
        result
    }

    #[test]
    fn redirect_retains_range_and_stops_on_loop_limit_or_unapproved_target() {
        const BODY: &str = "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 0-7/8\r\nContent-Length: 8\r\nConnection: close\r\n\r\nabcdefgh";
        const H1: &str = "HTTP/1.1 302 Found\r\nLocation: ?hop=1\r\nSet-Cookie: ignored=1\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
        const H2: &str = "HTTP/1.1 307 Temporary Redirect\r\nLocation: ?hop=2\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
        const H3: &str = "HTTP/1.1 308 Permanent Redirect\r\nLocation: ?hop=3\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
        const H4: &str = "HTTP/1.1 302 Found\r\nLocation: ?hop=4\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
        const LOOP: &str = "HTTP/1.1 302 Found\r\nLocation: ?hop=0\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
        const OUTSIDE: &str = "HTTP/1.1 302 Found\r\nLocation: /outside\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
        assert_eq!(range_trace(&[("/media?hop=0", BODY)]).unwrap().1, "abcdefgh");
        let first = [("/media?hop=0", H1), ("/media?hop=1", H2), ("/media?hop=2", H3)];
        assert_eq!(range_trace(&[&first[..], &[("/media?hop=3", BODY)]].concat()).unwrap().1, "abcdefgh");
        assert_eq!(range_trace(&[&first[..], &[("/media?hop=3", H4)]].concat()).unwrap_err().to_string(), "too many CDN redirects");
        assert_eq!(range_trace(&[("/media?hop=0", H1), ("/media?hop=1", LOOP)]).unwrap_err().to_string(), "CDN redirect loop");
        assert_eq!(range_trace(&[("/media?hop=0", OUTSIDE)]).unwrap_err().to_string(), "invalid CDN redirect target");
    }

    #[test]
    fn empty_audio_is_rejected_before_format_detection() {
        for (reply, reason) in [
            ("HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 0-7/8\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", "empty CDN response"),
            ("HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 0-7/8\r\nConnection: close\r\n\r\n", "empty CDN response"),
            ("HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 0-7/8\r\nConnection: close\r\n\r\nabc", "incomplete CDN byte range"),
        ] {
            let (_runtime, source, server) = test_provider(move |mut stream| stream.write_all(reply.as_bytes()).unwrap());
            let error = source.open().err().expect("must fail before decode");
            server.join().unwrap();
            assert_eq!(error.kind(), io::ErrorKind::UnexpectedEof);
            assert_eq!(error.to_string(), reason);
        }
    }

    #[test]
    fn ranges_reject_shifted_duplicate_and_encoded_responses() {
        let mut headers = HeaderMap::new();
        headers.insert(CONTENT_RANGE, "bytes 65536-65635/65636".parse().unwrap());
        assert!(valid_response(&headers, 65_536, 65_635, 65_636));
        assert!(!valid_response(&headers, 65_535, 65_635, 65_636));
        assert!(!valid_response(&headers, 65_536, 65_635, 65_637));
        headers.insert(CONTENT_ENCODING, "gzip".parse().unwrap());
        assert!(!valid_response(&headers, 65_536, 65_635, 65_636));
        headers.remove(CONTENT_ENCODING);
        headers.insert(CONTENT_LENGTH, "101".parse().unwrap());
        assert!(!valid_response(&headers, 65_536, 65_635, 65_636));
        headers.remove(CONTENT_LENGTH);
        headers.append(CONTENT_RANGE, "bytes 65536-65635/65636".parse().unwrap());
        assert!(!valid_response(&headers, 65_536, 65_635, 65_636));
    }

    #[test]
    fn cache_retains_index_and_tail_without_growing() {
        let mut cache = BlockCache::new(24 * BLOCK_BYTES, Some((3, 4)));
        for index in [0, 3, 4, 22, 23].into_iter().chain(5..22) {
            cache.insert(index, Arc::from(vec![index as u8]));
            assert!(cache.entries.len() <= CACHED_BLOCKS);
        }
        for index in [0, 3, 4, 22, 23] {
            assert_eq!(cache.get(index).unwrap().as_ref(), &[index as u8]);
        }
        assert!(cache.get(5).is_none());
        assert!(cache.get(21).is_some());
    }

    fn test_provider(
        respond: impl FnOnce(TcpStream) + Send + 'static,
    ) -> (tokio::runtime::Runtime, HttpAudio, thread::JoinHandle<()>) {
        loopback_provider(8, move |listener| respond(expect_range(&listener, "/media", "0-7")))
    }

    fn loopback_provider(
        len: u64,
        serve: impl FnOnce(TcpListener) + Send + 'static,
    ) -> (tokio::runtime::Runtime, HttpAudio, thread::JoinHandle<()>) {
        loopback_provider_with_ttl(len, REDIRECT_TTL, serve)
    }

    fn loopback_provider_with_ttl(
        len: u64,
        redirect_ttl: Duration,
        serve: impl FnOnce(TcpListener) + Send + 'static,
    ) -> (tokio::runtime::Runtime, HttpAudio, thread::JoinHandle<()>) {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        listener.set_nonblocking(true).unwrap();
        let url = Url::parse(&format!("http://{}/media", listener.local_addr().unwrap())).unwrap();
        let server = thread::spawn(move || serve(listener));
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .unwrap();
        let source = HttpAudio {
            object: Arc::new(RemoteObject {
                client: Client::builder()
                    .no_proxy()
                    .retry(reqwest::retry::never())
                    .redirect(reqwest::redirect::Policy::none())
                    .build()
                    .unwrap(),
                url,
                allow_url: |url| url.scheme() == "http" && url.host_str() == Some("127.0.0.1") && url.path() == "/media",
                len,
                extension: "m4a",
                handle: runtime.handle().clone(),
                index_blocks: None,
                cache: Mutex::new(BlockCache::new(len, None)),
                redirect: Mutex::new(None),
                redirect_ttl,
                miss: tokio::sync::Mutex::new(()),
                denied: AtomicBool::new(false),
            }),
        };
        (runtime, source, server)
    }

    // Exercise the actual media reader, not just the redirect helper. Read a
    // full first block, then follow a redirect for a short final range.
    fn redirected_tail(denied: bool) -> (tokio::runtime::Runtime, HttpAudio, thread::JoinHandle<()>) {
        let len = BLOCK_BYTES + 4;
        loopback_provider(len, move |listener| {
            let first = format!("0-{}", BLOCK_BYTES - 1);
            let last = format!("{BLOCK_BYTES}-{}", len - 1);
            {
                let mut stream = expect_range(&listener, "/media", &first);
                write!(stream, "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes {first}/{len}\r\nContent-Length: {BLOCK_BYTES}\r\nConnection: close\r\n\r\n").unwrap();
                stream.write_all(&vec![b'a'; BLOCK_BYTES as usize]).unwrap();
            }
            expect_range(&listener, "/media", &last)
                .write_all(b"HTTP/1.1 302 Found\r\nLocation: ?tail\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
                .unwrap();
            let mut stream = expect_range(&listener, "/media?tail", &last);
            if denied {
                stream.write_all(b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n").unwrap();
            } else {
                write!(stream, "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes {last}/{len}\r\nContent-Length: 4\r\nConnection: close\r\n\r\ntail").unwrap();
            }
        })
    }

    #[test]
    fn reader_preserves_nonzero_range_through_redirect_and_reuses_bytes() {
        let (_runtime, source, server) = redirected_tail(false);
        let mut reader = source.open().unwrap();
        reader.seek(SeekFrom::End(-6)).unwrap();
        let mut bytes = Vec::new();
        reader.read_to_end(&mut bytes).unwrap();
        assert_eq!(bytes, b"aatail");
        server.join().unwrap();
        // The server is gone. Seeking a new reader must hit both cached blocks.
        let mut reopened = source.open().unwrap();
        reopened.seek(SeekFrom::End(-6)).unwrap();
        bytes.clear();
        reopened.read_to_end(&mut bytes).unwrap();
        assert_eq!(bytes, b"aatail");
    }

    #[test]
    fn redirected_refusal_stops_open_readers_and_reopen_even_for_cached_bytes() {
        let (_runtime, source, server) = redirected_tail(true);
        let mut active = source.open().unwrap();
        let mut other = source.open().unwrap();
        active.seek(SeekFrom::Start(BLOCK_BYTES)).unwrap();
        let denied = io::ErrorKind::PermissionDenied;
        assert_eq!(active.read(&mut [0; 1]).unwrap_err().kind(), denied);
        server.join().unwrap();
        assert_eq!(other.read(&mut [0; 1]).unwrap_err().kind(), denied);
        assert_eq!(source.open().err().unwrap().kind(), denied);
    }

    #[test]
    fn reopening_reuses_covered_bytes_and_keeps_readers_independent() {
        let (_runtime, source, server) = test_provider(|mut stream| {
            stream.write_all(b"HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 0-7/8\r\nContent-Length: 8\r\nConnection: close\r\n\r\nabcdefgh").unwrap();
        });
        let mut old = source.open().unwrap();
        let mut first_two = [0; 2];
        old.read_exact(&mut first_two).unwrap();
        assert_eq!(&first_two, b"ab");
        server.join().unwrap();

        let mut replacement = source.open().unwrap();
        replacement.seek(SeekFrom::End(-2)).unwrap();
        let mut tail = Vec::new();
        replacement.read_to_end(&mut tail).unwrap();
        assert_eq!(tail, b"gh");
        old.read_exact(&mut first_two).unwrap();
        assert_eq!(&first_two, b"cd");
    }

    #[test]
    fn temporary_gateway_failure_does_not_poison_a_fresh_range_read() {
        const AUDIO: &[u8] = include_bytes!("../../native-audio/tests/audio/sweep.m4a");
        let len = AUDIO.len();
        let range = format!("0-{}", len - 1);
        let (_runtime, source, server) = loopback_provider(len as u64, move |listener| {
            let mut failed = expect_range(&listener, "/media", &range);
            failed.write_all(b"HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n").unwrap();
            drop(failed);
            let mut retry = expect_range(&listener, "/media", &range);
            write!(retry, "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes {range}/{len}\r\nContent-Length: {len}\r\nConnection: close\r\n\r\n").unwrap();
            retry.write_all(AUDIO).unwrap();
        });
        let error = source.open().err().expect("first request must fail");
        let decoder = swiftify_native_audio::decode::open_media(source.open().unwrap()).unwrap();
        server.join().unwrap();
        assert_eq!(decoder.sample_rate(), 48_000);
        assert!(decoder.filter(|sample| sample.abs() > 0.001).count() > 1_000);
        assert_eq!(error.kind(), io::ErrorKind::ResourceBusy);
        assert_eq!(describe_fetch_error(&error), "temporary audio fetch failure: CDN returned HTTP 503");
    }

    #[test]
    fn only_transient_fetch_reasons_trigger_player_reconnect() {
        for kind in [io::ErrorKind::TimedOut, io::ErrorKind::ConnectionRefused, io::ErrorKind::ConnectionReset,
                     io::ErrorKind::NetworkUnreachable, io::ErrorKind::HostUnreachable] {
            let e = io::Error::new(kind, "opaque locator must not be shown");
            assert_eq!(describe_fetch_error(&e), format!("temporary audio fetch failure: {kind}"));
        }
        for kind in [io::ErrorKind::PermissionDenied, io::ErrorKind::InvalidData, io::ErrorKind::UnexpectedEof,
                     io::ErrorKind::ConnectionAborted] {
            let e = io::Error::new(kind, "opaque locator must not be shown");
            assert_eq!(describe_fetch_error(&e), format!("could not fetch audio stream: {kind}"));
        }
    }

    #[test]
    fn explicit_refusal_is_persistent_across_reopen() {
        let (_runtime, source, server) = test_provider(|mut stream| {
            stream
                .write_all(
                    b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                )
                .unwrap();
        });
        assert_eq!(source.open().err().unwrap().kind(), io::ErrorKind::PermissionDenied);
        server.join().unwrap();
        assert_eq!(
            source.open().err().unwrap().kind(),
            io::ErrorKind::PermissionDenied
        );
    }

    #[test]
    fn cancellation_interrupts_a_blocked_response() {
        let (requested, wait_for_request) = mpsc::channel();
        let (release_server, wait_to_close) = mpsc::channel();
        let (_runtime, source, server) = test_provider(move |_stream| {
            requested.send(()).unwrap();
            let _ = wait_to_close.recv_timeout(DEADLINE);
        });
        let cancellation = MediaCancellation::default();
        let worker_token = cancellation.clone();
        let (send, receive) = mpsc::channel();
        let worker = thread::spawn(move || {
            let result = source.open_cancellable(worker_token).map(|_| ()).map_err(|error| error.kind());
            send.send(result).unwrap();
        });
        wait_for_request.recv_timeout(DEADLINE).unwrap();
        cancellation.cancel();
        let result = receive.recv_timeout(Duration::from_millis(500));
        release_server.send(()).unwrap();
        server.join().unwrap();
        worker.join().unwrap();
        assert_eq!(result.unwrap(), Err(io::ErrorKind::ConnectionAborted));
    }

    fn write_partial(stream: &mut TcpStream, range: &str, total: u64, body: &[u8]) {
        write!(
            stream,
            "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes {range}/{total}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
            body.len()
        )
        .unwrap();
        stream.write_all(body).unwrap();
    }

    #[test]
    fn redirect_target_is_cached_within_ttl_and_expires_after_ttl() {
        let len = 2 * BLOCK_BYTES + 4;
        let ttl = Duration::from_millis(250);
        let (_runtime, source, server) = loopback_provider_with_ttl(len, ttl, move |listener| {
            let r0 = format!("0-{}", BLOCK_BYTES - 1);
            let r1 = format!("{BLOCK_BYTES}-{}", 2 * BLOCK_BYTES - 1);
            let r2 = format!("{}-{}", 2 * BLOCK_BYTES, len - 1);

            // Block 0: initial URL redirects to edge 1.
            expect_range(&listener, "/media", &r0)
                .write_all(b"HTTP/1.1 302 Found\r\nLocation: ?edge=1\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
                .unwrap();
            let mut s0 = expect_range(&listener, "/media?edge=1", &r0);
            write_partial(&mut s0, &r0, len, &vec![b'a'; BLOCK_BYTES as usize]);
            drop(s0);

            // Block 1 (within TTL): hits edge 1 directly without revisiting /media.
            let mut s1 = expect_range(&listener, "/media?edge=1", &r1);
            write_partial(&mut s1, &r1, len, &vec![b'b'; BLOCK_BYTES as usize]);
            drop(s1);

            // Block 2 (after TTL expiry): re-resolves from /media to edge 2.
            expect_range(&listener, "/media", &r2)
                .write_all(b"HTTP/1.1 302 Found\r\nLocation: ?edge=2\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
                .unwrap();
            let mut s2 = expect_range(&listener, "/media?edge=2", &r2);
            write_partial(&mut s2, &r2, len, b"tail");
            drop(s2);

            assert!(listener.accept().is_err(), "unexpected extra request");
        });

        let mut reader = source.open().unwrap();
        let mut buf = [0u8; 4];
        reader.read_exact(&mut buf).unwrap();
        assert_eq!(&buf, b"aaaa");

        reader.seek(SeekFrom::Start(BLOCK_BYTES)).unwrap();
        reader.read_exact(&mut buf).unwrap();
        assert_eq!(&buf, b"bbbb");

        thread::sleep(ttl + Duration::from_millis(60));
        reader.seek(SeekFrom::Start(2 * BLOCK_BYTES)).unwrap();
        let mut tail = Vec::new();
        reader.read_to_end(&mut tail).unwrap();
        assert_eq!(tail, b"tail");
        server.join().unwrap();
    }

    #[test]
    fn stale_cached_redirect_403_and_410_reresolve_from_initial_url() {
        for (stale_reply, fresh_denied) in [
            (
                "HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                false,
            ),
            (
                "HTTP/1.1 410 Gone\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                false,
            ),
            (
                "HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                true,
            ),
        ] {
            let len = BLOCK_BYTES + 4;
            let (_runtime, source, server) = loopback_provider(len, move |listener| {
                let r0 = format!("0-{}", BLOCK_BYTES - 1);
                let r1 = format!("{BLOCK_BYTES}-{}", len - 1);

                expect_range(&listener, "/media", &r0)
                    .write_all(b"HTTP/1.1 302 Found\r\nLocation: ?edge=1\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
                    .unwrap();
                let mut s0 = expect_range(&listener, "/media?edge=1", &r0);
                write_partial(&mut s0, &r0, len, &vec![b'a'; BLOCK_BYTES as usize]);
                drop(s0);

                // Block 1 tries cached edge 1 and receives stale 403/410.
                expect_range(&listener, "/media?edge=1", &r1)
                    .write_all(stale_reply.as_bytes())
                    .unwrap();

                // Evicts cache and re-resolves from initial /media -> edge 2.
                expect_range(&listener, "/media", &r1)
                    .write_all(b"HTTP/1.1 302 Found\r\nLocation: ?edge=2\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
                    .unwrap();
                let mut s1 = expect_range(&listener, "/media?edge=2", &r1);
                if fresh_denied {
                    s1.write_all(
                        b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                    )
                    .unwrap();
                } else {
                    write_partial(&mut s1, &r1, len, b"tail");
                }
                drop(s1);
                assert!(listener.accept().is_err(), "unexpected extra request");
            });

            let mut reader = source.open().unwrap();
            reader.seek(SeekFrom::Start(BLOCK_BYTES)).unwrap();
            let mut tail = Vec::new();
            if fresh_denied {
                assert_eq!(
                    reader.read_to_end(&mut tail).unwrap_err().kind(),
                    io::ErrorKind::PermissionDenied
                );
                server.join().unwrap();
                assert_eq!(
                    source.open().err().unwrap().kind(),
                    io::ErrorKind::PermissionDenied
                );
            } else {
                reader.read_to_end(&mut tail).unwrap();
                assert_eq!(tail, b"tail");
                server.join().unwrap();
                assert!(source.open().is_ok());
            }
        }
    }

    #[test]
    fn mid_stream_transient_503_and_truncated_body_recover_without_interrupting_reader() {
        let len = 2 * BLOCK_BYTES + 4;
        let (_runtime, source, server) = loopback_provider(len, move |listener| {
            let r0 = format!("0-{}", BLOCK_BYTES - 1);
            let r1 = format!("{BLOCK_BYTES}-{}", 2 * BLOCK_BYTES - 1);
            let r2 = format!("{}-{}", 2 * BLOCK_BYTES, len - 1);

            let mut s0 = expect_range(&listener, "/media", &r0);
            write_partial(&mut s0, &r0, len, &vec![b'a'; BLOCK_BYTES as usize]);
            drop(s0);

            // Block 1 fails once with 503, then recovers on retry.
            expect_range(&listener, "/media", &r1)
                .write_all(b"HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
                .unwrap();
            let mut s1 = expect_range(&listener, "/media", &r1);
            write_partial(&mut s1, &r1, len, &vec![b'b'; BLOCK_BYTES as usize]);
            drop(s1);

            // Block 2 returns a truncated body, then recovers on retry.
            let mut s2_short = expect_range(&listener, "/media", &r2);
            write!(
                s2_short,
                "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes {r2}/{len}\r\nConnection: close\r\n\r\nta"
            )
            .unwrap();
            drop(s2_short);
            let mut s2 = expect_range(&listener, "/media", &r2);
            write_partial(&mut s2, &r2, len, b"tail");
            drop(s2);
            assert!(listener.accept().is_err(), "unexpected extra request");
        });

        let mut reader = source.open().unwrap();
        let mut all = Vec::new();
        reader.read_to_end(&mut all).unwrap();
        server.join().unwrap();
        assert_eq!(all.len(), len as usize);
        assert!(all[..BLOCK_BYTES as usize].iter().all(|&b| b == b'a'));
        assert!(
            all[BLOCK_BYTES as usize..(2 * BLOCK_BYTES) as usize]
                .iter()
                .all(|&b| b == b'b')
        );
        assert_eq!(&all[(2 * BLOCK_BYTES) as usize..], b"tail");
    }

    #[test]
    fn rapid_seek_cancels_in_flight_block_and_reuses_cached_redirect() {
        let len = 2 * BLOCK_BYTES + 4;
        let (started_tx, started_rx) = mpsc::channel();
        let (release_tx, release_rx) = mpsc::channel();
        let (_runtime, source, server) = loopback_provider(len, move |listener| {
            let r0 = format!("0-{}", BLOCK_BYTES - 1);
            let r1 = format!("{BLOCK_BYTES}-{}", 2 * BLOCK_BYTES - 1);
            let r2 = format!("{}-{}", 2 * BLOCK_BYTES, len - 1);

            expect_range(&listener, "/media", &r0)
                .write_all(b"HTTP/1.1 302 Found\r\nLocation: ?edge=1\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
                .unwrap();
            let mut s0 = expect_range(&listener, "/media?edge=1", &r0);
            write_partial(&mut s0, &r0, len, &vec![b'a'; BLOCK_BYTES as usize]);
            drop(s0);

            // Reader A requests block 1 via cached edge 1 and stalls until cancelled.
            let blocked = expect_range(&listener, "/media?edge=1", &r1);
            started_tx.send(()).unwrap();

            // Reader B seeks to block 2 and reuses cached edge 1 directly.
            let mut s2 = expect_range(&listener, "/media?edge=1", &r2);
            write_partial(&mut s2, &r2, len, b"tail");
            drop(s2);

            let _ = release_rx.recv_timeout(DEADLINE);
            drop(blocked);
            assert!(listener.accept().is_err(), "unexpected extra request");
        });

        // Prebuffer populates block 0 and caches ?edge=1.
        source.prebuffer(&MediaCancellation::default()).unwrap();

        let cancel_a = MediaCancellation::default();
        let source_a = source.clone();
        let token_a = cancel_a.clone();
        let (res_tx, res_rx) = mpsc::channel();
        let worker = thread::spawn(move || {
            let mut reader_a = source_a.open_cancellable(token_a).unwrap();
            reader_a.seek(SeekFrom::Start(BLOCK_BYTES)).unwrap();
            let mut byte = [0u8; 1];
            let kind = reader_a.read(&mut byte).unwrap_err().kind();
            res_tx.send(kind).unwrap();
        });

        started_rx.recv_timeout(DEADLINE).unwrap();
        cancel_a.cancel();
        assert_eq!(
            res_rx.recv_timeout(Duration::from_secs(1)).unwrap(),
            io::ErrorKind::ConnectionAborted
        );
        worker.join().unwrap();

        let mut reader_b = source.open().unwrap();
        reader_b.seek(SeekFrom::Start(2 * BLOCK_BYTES)).unwrap();
        let mut tail = Vec::new();
        reader_b.read_to_end(&mut tail).unwrap();
        assert_eq!(tail, b"tail");
        let _ = release_tx.send(());
        server.join().unwrap();
    }
}
