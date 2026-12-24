// SPDX-License-Identifier: GPL-3.0-or-later
//! SA01: lets the paired iPad ask this PC for lyric timing. Only the request
//! and its audio come in and only the timing goes out; the iPad plays on its
//! own. The one other answer is the PC's YouTube Music sign-in. The
//! application gives either only once the person at the PC allows it; an iPad
//! whose request says `"approval": true` is told that they are being asked
//! (`{"type":"approval"}`), and it may take as long as it takes. It shares the
//! speaker pairing secret but never its keys: every MAC and key is derived
//! under an "ai-" label, so nothing recorded on one channel is accepted by the
//! other.
//!
//! Wire: the PC sends `SA01` + 16 random bytes. The iPad answers with a 16
//! byte nonce and HMAC(secret, "ai-client" || hello || nonce); the PC proves
//! itself with HMAC(secret, "ai-server" || hello || nonce). After that each
//! side sends records of a big-endian u32 length and AES-256-GCM ciphertext,
//! keyed per direction, with a counting nonce. A record's first byte is `J`
//! (JSON) or `P` (16 kHz mono s16le samples of the request just announced).
//!
//! This module only moves authenticated messages; what they ask for is
//! decided by the application, which polls for them.

use aws_lc_rs::{aead, hmac, rand};
use serde_json::{Value, json};
use std::{
    collections::VecDeque,
    io::{self, Read, Write},
    net::{Ipv4Addr, SocketAddrV4, TcpListener, TcpStream},
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
        mpsc::{Receiver, Sender, channel},
    },
    thread,
    time::{Duration, Instant},
};

/// Fifteen minutes of 16 kHz mono, the most the AI helper takes.
pub(crate) const MAX_SAMPLES: usize = 15 * 60 * 16_000;
/// Also the most a request's JSON may take: it is one record.
const MAX_RECORD: usize = 96 * 1024;
const HANDSHAKE: Duration = Duration::from_secs(3);
/// A connection with nothing to do is dropped, so another may connect.
const IDLE: Duration = Duration::from_secs(20);
/// Audio must keep arriving once a request has announced it.
const UPLOAD_STALL: Duration = Duration::from_secs(10);

#[derive(Default)]
struct Shared {
    stop: AtomicBool,
    inner: Mutex<Inner>,
}

#[derive(Default)]
struct Inner {
    events: VecDeque<String>,
    audio: Option<(u64, Vec<u8>)>,
    /// the current request's replies go here
    reply: Option<(u64, Sender<String>)>,
    next_id: u64,
    /// the connection being served, to be cut when this stops
    socket: Option<TcpStream>,
}

pub struct Offload {
    shared: Arc<Shared>,
    address: String,
    worker: Option<thread::JoinHandle<()>>,
}

/// Waits for the worker, which looks up every few milliseconds, so the port is
/// free when this returns: a new pairing code listens on it again at once.
impl Drop for Offload {
    fn drop(&mut self) {
        self.shared.stop.store(true, Ordering::Release);
        if let Ok(inner) = self.shared.inner.lock()
            && let Some(socket) = &inner.socket
        {
            let _ = socket.shutdown(std::net::Shutdown::Both);
        }
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        }
    }
}

impl Offload {
    /// `offer` is a speaker invitation, `ip:port/hex`. The port listened on
    /// is the one after the speaker's.
    pub(crate) fn start(offer: &str) -> io::Result<Self> {
        let (endpoint, code) = offer.split_once('/').ok_or_else(invalid)?;
        let speaker: SocketAddrV4 = endpoint.parse().map_err(|_| invalid())?;
        let ip = *speaker.ip();
        if !(ip.is_private() || (cfg!(test) && ip.is_loopback())) || code.len() != 32 {
            return Err(invalid());
        }
        let mut secret = [0u8; 16];
        for (byte, pair) in secret.iter_mut().zip(code.as_bytes().chunks_exact(2)) {
            *byte = std::str::from_utf8(pair)
                .ok()
                .and_then(|p| u8::from_str_radix(p, 16).ok())
                .ok_or_else(invalid)?;
        }
        let port = speaker.port().checked_add(1).ok_or_else(invalid)?;
        Self::listen(ip, port, secret)
    }

    fn listen(ip: Ipv4Addr, port: u16, mut secret: [u8; 16]) -> io::Result<Self> {
        let listener = TcpListener::bind((ip, port))?;
        listener.set_nonblocking(true)?;
        let address = listener.local_addr()?.to_string();
        let key = hmac::Key::new(hmac::HMAC_SHA256, &secret);
        secret.fill(0);
        let shared = Arc::new(Shared::default());
        let served = shared.clone();
        let worker = thread::Builder::new()
            .name("swiftify-ipad-ai".to_owned())
            .spawn(move || serve(listener, key, served))?;
        Ok(Self {
            shared,
            address,
            worker: Some(worker),
        })
    }

    pub(crate) fn address(&self) -> &str {
        &self.address
    }

    /// The next `{"type":"request"|"cancel","id":n,...}` to act on.
    pub(crate) fn poll(&self) -> Option<String> {
        self.shared.inner.lock().ok()?.events.pop_front()
    }

    /// The audio that came with request `id`, once. Kept when longer than `most`.
    pub(crate) fn take_audio(&self, id: u64, most: usize) -> Option<Vec<u8>> {
        let mut inner = self.shared.inner.lock().ok()?;
        match inner.audio.take() {
            Some((of, audio)) if of == id && audio.len() <= most => Some(audio),
            other => {
                inner.audio = other;
                None
            }
        }
    }

    /// Send a JSON message for request `id`. A "result" or "error" ends it.
    pub(crate) fn reply(&self, id: u64, message: &str) -> bool {
        let Ok(inner) = self.shared.inner.lock() else {
            return false;
        };
        match &inner.reply {
            Some((of, sender)) if *of == id => sender.send(message.to_owned()).is_ok(),
            _ => false,
        }
    }
}

fn invalid() -> io::Error {
    io::ErrorKind::InvalidData.into()
}

fn serve(listener: TcpListener, key: hmac::Key, shared: Arc<Shared>) {
    while !shared.stop.load(Ordering::Acquire) {
        if let Ok((socket, addr)) = listener.accept()
            && let std::net::IpAddr::V4(peer) = addr.ip()
            && (peer.is_private() || peer.is_loopback())
        {
            if let Ok(mut inner) = shared.inner.lock() {
                inner.socket = socket.try_clone().ok();
            }
            let _ = session(socket, &key, &shared);
            if let Ok(mut inner) = shared.inner.lock() {
                inner.socket = None;
            }
        }
        thread::sleep(Duration::from_millis(30));
    }
}

/// One record direction.
struct Cipher {
    key: aead::LessSafeKey,
    sequence: u64,
}

impl Cipher {
    fn new(master: &hmac::Key, label: &[u8], hello: &[u8], nonce: &[u8]) -> io::Result<Self> {
        let secret = hmac::sign(master, &[label, hello, nonce].concat());
        let key =
            aead::UnboundKey::new(&aead::AES_256_GCM, secret.as_ref()).map_err(|_| invalid())?;
        Ok(Self {
            key: aead::LessSafeKey::new(key),
            sequence: 0,
        })
    }

    fn nonce(&mut self) -> io::Result<aead::Nonce> {
        let mut nonce = [0u8; 12];
        nonce[4..].copy_from_slice(&self.sequence.to_be_bytes());
        self.sequence = self.sequence.checked_add(1).ok_or_else(invalid)?;
        Ok(aead::Nonce::assume_unique_for_key(nonce))
    }

    fn send(&mut self, tcp: &mut TcpStream, mut record: Vec<u8>) -> io::Result<()> {
        let nonce = self.nonce()?;
        self.key
            .seal_in_place_append_tag(nonce, aead::Aad::empty(), &mut record)
            .map_err(|_| invalid())?;
        tcp.write_all(&(record.len() as u32).to_be_bytes())?;
        tcp.write_all(&record)
    }

    fn open(&mut self, record: &mut [u8]) -> io::Result<usize> {
        let nonce = self.nonce()?;
        self.key
            .open_in_place(nonce, aead::Aad::empty(), record)
            .map(|plain| plain.len())
            .map_err(|_| invalid())
    }
}

struct Upload {
    id: u64,
    request: Value,
    audio: Vec<u8>,
    bytes: usize,
}

struct Active {
    id: u64,
    replies: Receiver<String>,
}

/// Ends whatever the connection left behind, however it ended.
struct Session<'a> {
    shared: &'a Shared,
    active: Option<Active>,
}

impl Drop for Session<'_> {
    fn drop(&mut self) {
        let Some(active) = self.active.take() else {
            return;
        };
        if let Ok(mut inner) = self.shared.inner.lock() {
            inner.reply = None;
            inner.audio = None;
            inner
                .events
                .push_back(json!({"type": "cancel", "id": active.id}).to_string());
        }
    }
}

fn session(mut tcp: TcpStream, master: &hmac::Key, shared: &Shared) -> io::Result<()> {
    tcp.set_nonblocking(false)?;
    tcp.set_nodelay(true)?;
    tcp.set_read_timeout(Some(Duration::from_millis(20)))?;
    tcp.set_write_timeout(Some(Duration::from_secs(2)))?;
    let mut hello = [0u8; 20];
    hello[..4].copy_from_slice(b"SA01");
    rand::fill(&mut hello[4..]).map_err(|_| invalid())?;
    tcp.write_all(&hello)?;

    let mut buffer = Vec::new();
    let mut chunk = vec![0u8; 64 * 1024];
    let started = Instant::now();
    while buffer.len() < 48 {
        if started.elapsed() > HANDSHAKE || shared.stop.load(Ordering::Acquire) {
            return Ok(());
        }
        match tcp.read(&mut chunk) {
            Ok(0) => return Ok(()),
            Ok(n) => buffer.extend_from_slice(&chunk[..n]),
            Err(e) if waiting(&e) => {}
            Err(e) => return Err(e),
        }
    }
    let nonce: [u8; 16] = buffer[..16].try_into().map_err(|_| invalid())?;
    let proof = [b"ai-client".as_slice(), &hello, &nonce].concat();
    hmac::verify(master, &proof, &buffer[16..48]).map_err(|_| invalid())?;
    buffer.drain(..48);
    let answer = hmac::sign(master, &[b"ai-server".as_slice(), &hello, &nonce].concat());
    tcp.write_all(answer.as_ref())?;
    let mut incoming = Cipher::new(master, b"ai-c2s", &hello, &nonce)?;
    let mut outgoing = Cipher::new(master, b"ai-s2c", &hello, &nonce)?;

    let mut session = Session {
        shared,
        active: None,
    };
    let mut upload: Option<Upload> = None;
    let mut heard = Instant::now();
    loop {
        if shared.stop.load(Ordering::Acquire) {
            return Ok(());
        }
        // Replies first, so a result is out before another request is read.
        if let Some(active) = &session.active {
            let mut done = false;
            for message in active.replies.try_iter() {
                let kind = serde_json::from_str::<Value>(&message)
                    .ok()
                    .and_then(|v| v["type"].as_str().map(str::to_owned));
                done |= matches!(kind.as_deref(), Some("result" | "error"));
                outgoing.send(&mut tcp, [b"J", message.as_bytes()].concat())?;
                if done {
                    break;
                }
            }
            if done {
                if let Ok(mut inner) = shared.inner.lock() {
                    inner.reply = None;
                    inner.audio = None;
                }
                session.active = None;
                heard = Instant::now();
            }
        }
        match tcp.read(&mut chunk) {
            Ok(0) => return Ok(()),
            Ok(n) => {
                buffer.extend_from_slice(&chunk[..n]);
                heard = Instant::now();
            }
            Err(e) if waiting(&e) => {}
            Err(e) => return Err(e),
        }
        let mut at = 0;
        while buffer.len() - at >= 4 {
            let size =
                u32::from_be_bytes(buffer[at..at + 4].try_into().map_err(|_| invalid())?) as usize;
            if size == 0 || size > MAX_RECORD {
                return Err(invalid());
            }
            if buffer.len() - at - 4 < size {
                break;
            }
            let record = &mut buffer[at + 4..at + 4 + size];
            let length = incoming.open(record)?;
            let (&kind, body) = record[..length].split_first().ok_or_else(invalid)?;
            match kind {
                b'J' => {
                    let request: Value = serde_json::from_slice(body).map_err(|_| invalid())?;
                    match request["type"].as_str() {
                        Some("cancel") => {
                            upload = None;
                            if let Some(active) = session.active.take()
                                && let Ok(mut inner) = shared.inner.lock()
                            {
                                inner.reply = None;
                                inner.audio = None;
                                inner.events.push_back(
                                    json!({"type": "cancel", "id": active.id}).to_string(),
                                );
                                outgoing.send(
                                    &mut tcp,
                                    b"J{\"type\":\"error\",\"reason\":\"cancelled\"}".to_vec(),
                                )?;
                            }
                        }
                        // "session" asks for this PC's sign-in; it has no
                        // audio, and its person is asked every time.
                        Some(kind @ ("align" | "session")) => {
                            // One request at a time on a connection.
                            if session.active.is_some() || upload.is_some() {
                                return Err(invalid());
                            }
                            let samples = if kind == "session" {
                                0
                            } else {
                                request["samples"].as_u64().ok_or_else(invalid)?
                            };
                            let samples = usize::try_from(samples).map_err(|_| invalid())?;
                            if samples > MAX_SAMPLES {
                                return Err(invalid());
                            }
                            let id = {
                                let mut inner = shared.inner.lock().map_err(|_| invalid())?;
                                inner.next_id += 1;
                                inner.next_id
                            };
                            upload = Some(Upload {
                                id,
                                request,
                                audio: Vec::new(),
                                bytes: samples * 2,
                            });
                        }
                        Some("ping") => {
                            outgoing.send(&mut tcp, b"J{\"type\":\"pong\"}".to_vec())?;
                        }
                        _ => return Err(invalid()),
                    }
                }
                b'P' => {
                    let Some(pending) = upload.as_mut() else {
                        // Audio still in flight behind a cancel.
                        at += 4 + size;
                        continue;
                    };
                    if pending.audio.len() + body.len() > pending.bytes {
                        return Err(invalid());
                    }
                    pending.audio.extend_from_slice(body);
                }
                _ => return Err(invalid()),
            }
            at += 4 + size;
            if upload.as_ref().is_some_and(|p| p.audio.len() == p.bytes)
                && let Some(ready) = upload.take()
            {
                let (sender, replies) = channel();
                let mut inner = shared.inner.lock().map_err(|_| invalid())?;
                inner.reply = Some((ready.id, sender));
                inner.audio = Some((ready.id, ready.audio));
                inner.events.push_back(
                    json!({"type": "request", "id": ready.id, "request": ready.request})
                        .to_string(),
                );
                session.active = Some(Active {
                    id: ready.id,
                    replies,
                });
            }
        }
        buffer.drain(..at);
        let limit = if upload.is_some() {
            Some(UPLOAD_STALL)
        } else if session.active.is_none() {
            Some(IDLE)
        } else {
            None
        };
        if limit.is_some_and(|limit| heard.elapsed() > limit) {
            return Ok(());
        }
    }
}

fn waiting(error: &io::Error) -> bool {
    matches!(
        error.kind(),
        io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut | io::ErrorKind::Interrupted
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    const CODE: &str = "000102030405060708090a0b0c0d0e0f";

    fn server() -> (Offload, hmac::Key) {
        let secret: [u8; 16] = std::array::from_fn(|i| i as u8);
        let offload = Offload::listen(Ipv4Addr::LOCALHOST, 0, secret).unwrap();
        (offload, hmac::Key::new(hmac::HMAC_SHA256, &secret))
    }

    struct Client {
        tcp: TcpStream,
        out: Cipher,
        back: Cipher,
    }

    impl Client {
        fn connect(address: &str, key: &hmac::Key) -> Self {
            let mut tcp = TcpStream::connect(address).unwrap();
            tcp.set_read_timeout(Some(Duration::from_secs(3))).unwrap();
            let mut hello = [0; 20];
            tcp.read_exact(&mut hello).unwrap();
            assert_eq!(&hello[..4], b"SA01");
            let nonce = [9u8; 16];
            let proof = hmac::sign(key, &[b"ai-client".as_slice(), &hello, &nonce].concat());
            tcp.write_all(&[nonce.as_slice(), proof.as_ref()].concat())
                .unwrap();
            let mut answer = [0; 32];
            tcp.read_exact(&mut answer).unwrap();
            hmac::verify(
                key,
                &[b"ai-server".as_slice(), &hello, &nonce].concat(),
                &answer,
            )
            .unwrap();
            let out = Cipher::new(key, b"ai-c2s", &hello, &nonce).unwrap();
            let back = Cipher::new(key, b"ai-s2c", &hello, &nonce).unwrap();
            Self { tcp, out, back }
        }

        fn json(&mut self, value: &Value) {
            let record = [b"J".as_slice(), value.to_string().as_bytes()].concat();
            self.out.send(&mut self.tcp, record).unwrap();
        }

        fn audio(&mut self, bytes: &[u8]) {
            let record = [b"P".as_slice(), bytes].concat();
            self.out.send(&mut self.tcp, record).unwrap();
        }

        fn read(&mut self) -> Option<Value> {
            let mut size = [0; 4];
            self.tcp.read_exact(&mut size).ok()?;
            let mut record = vec![0; u32::from_be_bytes(size) as usize];
            self.tcp.read_exact(&mut record).ok()?;
            let length = self.back.open(&mut record).unwrap();
            assert_eq!(record[0], b'J');
            Some(serde_json::from_slice(&record[1..length]).unwrap())
        }
    }

    fn event(offload: &Offload) -> Value {
        let until = Instant::now() + Duration::from_secs(3);
        loop {
            if let Some(text) = offload.poll() {
                return serde_json::from_str(&text).unwrap();
            }
            assert!(Instant::now() < until, "no event");
            thread::sleep(Duration::from_millis(5));
        }
    }

    #[test]
    fn request_audio_progress_and_result_round_trip_then_another() {
        let (offload, key) = server();
        let mut client = Client::connect(offload.address(), &key);
        for round in 0..2u8 {
            client.json(&json!({"type": "align", "samples": 40_000, "lines": ["a"]}));
            client.audio(&vec![round; 50_000]);
            client.audio(&vec![round + 1; 30_000]);
            let request = event(&offload);
            assert_eq!(request["type"], "request");
            assert_eq!(request["request"]["lines"][0], "a");
            let id = request["id"].as_u64().unwrap();
            assert!(offload.take_audio(id + 1, usize::MAX).is_none());
            // a buffer too small for it loses nothing
            assert!(offload.take_audio(id, 79_999).is_none());
            let audio = offload.take_audio(id, 80_000).unwrap();
            assert_eq!(audio.len(), 80_000);
            assert_eq!((audio[0], audio[79_999]), (round, round + 1));
            assert!(offload.take_audio(id, usize::MAX).is_none());
            assert!(offload.reply(id, r#"{"type":"progress","value":0.5}"#));
            assert_eq!(client.read().unwrap()["value"], 0.5);
            assert!(offload.reply(id, r#"{"type":"result","lines":[]}"#));
            assert_eq!(client.read().unwrap()["type"], "result");
            // The request is over: nothing more can be said for it.
            let until = Instant::now() + Duration::from_secs(2);
            while offload.reply(id, r#"{"type":"progress"}"#) {
                assert!(Instant::now() < until);
                thread::sleep(Duration::from_millis(5));
            }
        }
    }

    #[test]
    fn cancel_and_disconnect_both_tell_the_application() {
        let (offload, key) = server();
        let mut client = Client::connect(offload.address(), &key);
        client.json(&json!({"type": "align", "samples": 0}));
        let id = event(&offload)["id"].as_u64().unwrap();
        client.json(&json!({"type": "cancel"}));
        assert_eq!(client.read().unwrap()["reason"], "cancelled");
        assert_eq!(event(&offload), json!({"type": "cancel", "id": id}));
        assert!(!offload.reply(id, r#"{"type":"result"}"#));
        client.json(&json!({"type": "align", "samples": 0}));
        let id = event(&offload)["id"].as_u64().unwrap();
        drop(client);
        assert_eq!(event(&offload), json!({"type": "cancel", "id": id}));
    }

    #[test]
    fn wrong_secret_bad_bounds_and_replay_are_refused() {
        let (offload, key) = server();
        // wrong secret: closed without an answer
        let mut tcp = TcpStream::connect(offload.address()).unwrap();
        tcp.set_read_timeout(Some(Duration::from_secs(3))).unwrap();
        let mut hello = [0; 20];
        tcp.read_exact(&mut hello).unwrap();
        tcp.write_all(&[0; 48]).unwrap();
        assert_eq!(tcp.read(&mut hello).unwrap(), 0);
        for request in [
            json!({"type": "align", "samples": MAX_SAMPLES + 1}),
            json!({"type": "align"}),
            json!({"type": "run", "samples": 0}),
        ] {
            let mut client = Client::connect(offload.address(), &key);
            client.json(&request);
            assert!(client.read().is_none());
        }
        // more audio than announced
        let mut client = Client::connect(offload.address(), &key);
        client.json(&json!({"type": "align", "samples": 1}));
        client.audio(&[0; 4]);
        assert!(client.read().is_none());
        // a repeated record fails authentication
        let mut client = Client::connect(offload.address(), &key);
        client.json(&json!({"type": "ping"}));
        assert_eq!(client.read().unwrap()["type"], "pong");
        client.out.sequence = 0;
        client.json(&json!({"type": "ping"}));
        assert!(client.read().is_none());
        assert!(offload.poll().is_none());
    }

    #[test]
    fn invitation_parsing_and_private_scope() {
        for bad in [
            "8.8.8.8:24863/",
            &format!("8.8.8.8:24863/{CODE}"),
            &format!("0.0.0.0:24863/{CODE}"),
            &format!("192.168.1.2:65535/{CODE}"),
            "192.168.1.2:24863/zz0102030405060708090a0b0c0d0e0f",
            "192.168.1.2:24863",
        ] {
            assert!(Offload::start(bad).is_err(), "{bad}");
        }
    }

    /// The vectors the iPad client's tests use (ipad/Tests): a change here is
    /// a protocol change.
    #[test]
    fn known_answer_vectors() {
        let secret: [u8; 16] = std::array::from_fn(|i| i as u8);
        let key = hmac::Key::new(hmac::HMAC_SHA256, &secret);
        let hello = [b"SA01".as_slice(), &[1; 16]].concat();
        let nonce = [2u8; 16];
        let hex = |bytes: &[u8]| bytes.iter().map(|b| format!("{b:02x}")).collect::<String>();
        let proof = hmac::sign(&key, &[b"ai-client".as_slice(), &hello, &nonce].concat());
        let mut cipher = Cipher::new(&key, b"ai-c2s", &hello, &nonce).unwrap();
        let mut record = b"J{\"type\":\"ping\"}".to_vec();
        let n = cipher.nonce().unwrap();
        cipher
            .key
            .seal_in_place_append_tag(n, aead::Aad::empty(), &mut record)
            .unwrap();
        assert_eq!(
            hex(proof.as_ref()),
            "c1f1614bc2ac378f22261cfc4dcb48a3da7d9eb31aaf13baa5abf5d740024b8e"
        );
        assert_eq!(
            hex(&record),
            "a64c27362318670313605b071b36bdac5849176368462c437d4e1db42ebcd5db"
        );
    }

    #[test]
    fn stopping_mid_request_frees_the_port_at_once() {
        let (offload, key) = server();
        let mut client = Client::connect(offload.address(), &key);
        client.json(&json!({"type": "align", "samples": 0}));
        event(&offload);
        let port = offload.address().rsplit(':').next().unwrap().parse().unwrap();
        for _ in 0..5 {
            let began = Instant::now();
            drop(Offload::listen(Ipv4Addr::LOCALHOST, 0, [0; 16]).unwrap());
            assert!(began.elapsed() < Duration::from_secs(1));
        }
        let began = Instant::now();
        drop(offload);
        assert!(began.elapsed() < Duration::from_secs(1));
        assert!(client.read().is_none());
        let again = Offload::listen(Ipv4Addr::LOCALHOST, port, [0; 16]);
        assert!(again.is_ok(), "{:?}", again.err());
    }

    /// Whatever a connection breaks off with, nothing half received reaches
    /// the application and the next connection is served.
    #[test]
    fn broken_connections_leave_nothing_behind() {
        let (offload, key) = server();
        // hung up during the handshake
        TcpStream::connect(offload.address()).unwrap().write_all(&[1; 20]).unwrap();
        // hung up during the audio
        let mut client = Client::connect(offload.address(), &key);
        client.json(&json!({"type": "align", "samples": 1000}));
        client.audio(&[0; 500]);
        drop(client);
        // hung up inside a record
        let mut client = Client::connect(offload.address(), &key);
        client.tcp.write_all(&[0, 0, 1, 0, 9, 9, 9]).unwrap();
        drop(client);
        // records of no size and of too much
        for size in [0, MAX_RECORD as u32 + 1, u32::MAX] {
            let mut client = Client::connect(offload.address(), &key);
            client.tcp.write_all(&size.to_be_bytes()).unwrap();
            assert!(client.read().is_none());
        }
        // authenticated, but not a message
        for record in [b"J{".to_vec(), b"Jnull".to_vec(), b"X".to_vec(), Vec::new()] {
            let mut client = Client::connect(offload.address(), &key);
            client.out.send(&mut client.tcp, record).unwrap();
            assert!(client.read().is_none());
        }
        // a second request on top of one under way ends both
        let mut client = Client::connect(offload.address(), &key);
        client.json(&json!({"type": "session"}));
        let id = event(&offload)["id"].as_u64().unwrap();
        client.json(&json!({"type": "session"}));
        assert!(client.read().is_none());
        assert_eq!(event(&offload), json!({"type": "cancel", "id": id}));
        assert!(!offload.reply(id, r#"{"type":"result"}"#));

        let mut client = Client::connect(offload.address(), &key);
        // withdrawn during the audio: what is still on its way is ignored
        client.json(&json!({"type": "align", "samples": 1000}));
        client.audio(&[0; 500]);
        client.json(&json!({"type": "cancel"}));
        client.audio(&[0; 1500]);
        client.json(&json!({"type": "ping"}));
        assert_eq!(client.read().unwrap()["type"], "pong");
        assert!(offload.poll().is_none());
    }

    /// The other end of the iPad client's integration test
    /// (tools/ipad-loopback.sh): a stand-in application on loopback that
    /// answers until a request says "stop".
    #[test]
    #[ignore = "run by tools/ipad-loopback.sh"]
    fn serve_for_the_ipad_client() {
        let file = std::env::var("SA01_ADDRESS_FILE").expect("SA01_ADDRESS_FILE");
        let (offload, _) = server();
        std::fs::write(&file, offload.address()).unwrap();
        let mut sessions = 0;
        let until = Instant::now() + Duration::from_secs(600);
        let mut cancelled = 0;
        while Instant::now() < until {
            let Some(text) = offload.poll() else {
                thread::sleep(Duration::from_millis(5));
                continue;
            };
            let event: Value = serde_json::from_str(&text).unwrap();
            if event["type"] == "cancel" {
                cancelled += 1;
                continue;
            }
            let id = event["id"].as_u64().unwrap();
            let request = &event["request"];
            // the person here is asked first
            assert_eq!(request["approval"], true);
            offload.reply(id, r#"{"type":"approval"}"#);
            if request["type"] == "session" {
                sessions += 1;
                match sessions {
                    1 => {}
                    2 => {
                        offload.reply(id, r#"{"type":"error","reason":"denied"}"#);
                        continue;
                    }
                    // nobody answers, until the iPad takes it back
                    _ => continue,
                }
                let session = json!({"cookies": {"SAPISID": "loopback", "LOGIN_INFO": "l"},
                                     "userAgent": "Loopback/1.0 (test)"});
                offload.reply(id, &json!({"type": "result", "session": session}).to_string());
                continue;
            }
            let samples = request["samples"].as_u64().unwrap() as usize;
            let audio = offload.take_audio(id, usize::MAX).unwrap();
            assert_eq!(audio.len(), samples * 2);
            let lines: Vec<&str> = request["lines"]
                .as_array()
                .unwrap()
                .iter()
                .map(|l| l.as_str().unwrap())
                .collect();
            match lines[0] {
                "hang" => {}
                "drop" => {
                    let inner = offload.shared.inner.lock().unwrap();
                    let _ = inner.socket.as_ref().unwrap().shutdown(std::net::Shutdown::Both);
                }
                "refuse" => {
                    offload.reply(id, r#"{"type":"error","reason":"weak"}"#);
                }
                "stop" => {
                    let reply =
                        json!({"type": "error", "reason": format!("cancelled={cancelled}")});
                    offload.reply(id, &reply.to_string());
                    thread::sleep(Duration::from_millis(200));
                    return;
                }
                _ => {
                    offload.reply(id, r#"{"type":"progress","value":0.25}"#);
                    let timed: Vec<Value> = lines
                        .iter()
                        .enumerate()
                        .map(|(i, text)| {
                            let start = 100 * (i + 1) + usize::from(audio.last() == Some(&7));
                            json!({"text": text, "start": start, "end": start + 50, "rest": false,
                                   "words": [{"start": start, "end": start + 50, "at": 0, "length": 1}]})
                        })
                        .collect();
                    let reply = json!({"type": "result", "model": "loopback", "lines": timed});
                    offload.reply(id, &reply.to_string());
                }
            }
        }
        panic!("no stop request");
    }
}
