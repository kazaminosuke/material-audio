// SPDX-License-Identifier: GPL-3.0-or-later
//! Opt-in, app-only LAN output. Network I/O, crypto and allocation never run
//! in the CPAL callback. A second device does not advance the playback clock.
use aws_lc_rs::{aead, hmac, rand};
use rtrb::{Consumer, Producer, RingBuffer};
use std::{
    io::{self, Read, Write},
    net::{Ipv4Addr, SocketAddrV4, TcpListener, TcpStream},
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering},
    },
    thread,
    time::{Duration, Instant},
};

pub(crate) const DEFAULT_PORT: u16 = 24863;
const LEAD: Duration = Duration::from_millis(160);
const SAMPLES: usize = 1024; // interleaved f32 stereo
const CAPACITY: usize = 48;

#[derive(Default)]
pub(crate) struct Speaker {
    enabled: AtomicBool,
    rate: AtomicU32,
    route: Mutex<Option<Route>>,
}

#[derive(Default)]
struct State {
    stop: AtomicBool,
    connected: AtomicBool,
    epoch: AtomicU64,
    dropped: AtomicU64,
}

struct Block {
    epoch: u64,
    due: u64,
    rate: u32,
    count: usize,
    pcm: [f32; SAMPLES],
}

struct Route {
    tx: Producer<Block>,
    state: Arc<State>,
    start: Instant,
    delay: Box<[f32]>,
    cursor: usize,
    rate: u32,
    local: f32,
    remote: f32,
    trim_us: i64,
    resume: bool,
    retiring: usize,
    last_remote_end: u64,
}

impl Drop for Route {
    fn drop(&mut self) {
        self.state.stop.store(true, Ordering::Release);
    }
}

fn elapsed(start: Instant) -> u64 {
    start.elapsed().as_micros() as u64
}

impl Speaker {
    /// Rebuild the delay buffer only when a new device opens, not on its callback.
    pub(crate) fn set_rate(&self, rate: u32) {
        let Ok(mut route) = self.route.lock() else {
            return;
        };
        self.rate.store(rate, Ordering::Release);
        if let Some(route) = route.as_mut() {
            route.reset_rate(rate);
        }
    }

    // Isolate concurrent loopback tests. Port 0 is never accepted at the
    // production entry point, nor is one port silently replaced by another.
    #[cfg(test)]
    pub(crate) fn start(&self, ip: Ipv4Addr, ipad_only: bool) -> io::Result<String> {
        self.listen(ip, 0, ipad_only, None)
    }

    pub(crate) fn start_at(&self, ip: Ipv4Addr, port: u16, ipad_only: bool) -> io::Result<String> {
        if port < 1024 {
            return Err(io::ErrorKind::InvalidInput.into());
        }
        self.listen(ip, port, ipad_only, None)
    }

    /// Only the OS credential store may supply a saved invitation. Never fall
    /// back to a wildcard or different port, or take over a live route.
    pub(crate) fn resume(&self, offer: &str, ipad_only: bool) -> io::Result<()> {
        let (endpoint, code) = offer.split_once('/').ok_or_else(invalid)?;
        let addr: SocketAddrV4 = endpoint.parse().map_err(|_| invalid())?;
        if !(addr.ip().is_private() || (cfg!(test) && addr.ip().is_loopback()))
            || addr.port() < 1024
            || addr.to_string() != endpoint
            || code.len() != 32
            || !code
                .bytes()
                .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
        {
            return Err(invalid());
        }
        self.listen(*addr.ip(), addr.port(), ipad_only, Some(code))?;
        Ok(())
    }

    fn listen(
        &self,
        ip: Ipv4Addr,
        port: u16,
        ipad_only: bool,
        saved: Option<&str>,
    ) -> io::Result<String> {
        if !(ip.is_private() || (cfg!(test) && ip.is_loopback())) {
            return Err(io::ErrorKind::InvalidInput.into());
        }
        let mut active = self
            .route
            .lock()
            .map_err(|_| io::Error::other("speaker unavailable"))?;
        // A second UI / FFI call must not replace an invitation, unmute an
        // iPad-only route, or even create a transient second listener.
        if active
            .as_ref()
            .is_some_and(|route| !route.state.stop.load(Ordering::Acquire))
        {
            return Err(io::ErrorKind::AlreadyExists.into());
        }
        let listener = TcpListener::bind((ip, port))?;
        listener.set_nonblocking(true)?;
        let mut secret = [0u8; 16];
        let mut offer = String::new();
        if let Some(code) = saved {
            // resume() checked the exact ASCII hex length before binding.
            for (byte, pair) in secret.iter_mut().zip(code.as_bytes().chunks_exact(2)) {
                *byte = u8::from_str_radix(std::str::from_utf8(pair).map_err(|_| invalid())?, 16)
                    .map_err(|_| invalid())?;
            }
        } else {
            rand::fill(&mut secret).map_err(|_| io::Error::other("randomness unavailable"))?;
            let endpoint = listener.local_addr()?;
            offer = format!(
                "{endpoint}/{}",
                secret.map(|byte| format!("{byte:02x}")).concat()
            );
        }
        let key = hmac::Key::new(hmac::HMAC_SHA256, &secret);
        secret.fill(0);

        let (tx, rx) = RingBuffer::new(CAPACITY);
        let state = Arc::new(State::default());
        let worker = state.clone();
        let start = Instant::now();
        thread::Builder::new()
            .name("swiftify-ipad".to_owned())
            .spawn(move || serve(listener, key, rx, worker, start))?;
        let mut route = Route {
            tx,
            state,
            start,
            delay: Box::default(),
            cursor: 0,
            rate: 0,
            local: if ipad_only { 0.0 } else { 1.0 },
            remote: 1.0,
            trim_us: 0,
            resume: false,
            retiring: 0,
            last_remote_end: 0,
        };
        route.reset_rate(self.rate.load(Ordering::Acquire));
        *active = Some(route);
        self.enabled.store(true, Ordering::Release);
        Ok(offer)
    }

    /// A core reset revokes the session but must not unmute an iPad-only route.
    pub(crate) fn stop(&self, muted: bool) {
        if let Ok(mut route) = self.route.lock() {
            // Revoke the invitation immediately, but do not throw away the
            // last 160 ms when switching back to the PC in the middle of a song.
            if !muted
                && let Some(old) = route.as_mut()
                && !old.delay.is_empty()
                && !old.state.stop.load(Ordering::Acquire)
            {
                old.state.stop.store(true, Ordering::Release);
                old.retiring = old.delay.len();
                old.last_remote_end = 0;
                return;
            }
            *route = None;
            self.enabled.store(muted, Ordering::Release);
        }
    }

    pub(crate) fn adjust(&self, local: u8, remote: u8, trim_ms: i32) {
        if let Ok(mut guard) = self.route.lock()
            && let Some(route) = guard.as_mut()
        {
            route.local = f32::from(local.min(100)) / 100.0;
            route.remote = f32::from(remote.min(100)) / 100.0;
            route.trim_us = i64::from(trim_ms.clamp(-80, 80)) * 1000;
        }
    }

    /// 0 = off, 1 = awaiting an authenticated receiver, 2 = connected.
    pub(crate) fn status(&self) -> u32 {
        let Ok(route) = self.route.lock() else {
            return 0;
        };
        route
            .as_ref()
            .filter(|link| !link.state.stop.load(Ordering::Acquire))
            .map_or(0, |link| {
                1 + u32::from(link.state.connected.load(Ordering::Acquire))
            })
    }

    /// A positive receiver adjustment can outlive the device clock. Do
    /// not flush its final non-silent packet on normal automatic advance.
    pub(crate) fn pending_at(&self, now: Instant) -> bool {
        self.enabled.load(Ordering::Acquire)
            && self.route.lock().is_ok_and(|guard| {
                guard.as_ref().is_some_and(|route| {
                    route.state.connected.load(Ordering::Acquire)
                        && now.saturating_duration_since(route.start).as_micros()
                            < u128::from(route.last_remote_end)
                })
            })
    }

    pub(crate) fn reset(&self, preserve: bool) {
        if self.enabled.load(Ordering::Acquire)
            && let Ok(mut guard) = self.route.lock()
            && let Some(route) = guard.as_mut()
        {
            route.state.epoch.fetch_add(1, Ordering::AcqRel);
            route.resume = preserve;
            route.last_remote_end = 0;
            if !preserve && route.retiring > 0 {
                *guard = None;
                self.enabled.store(false, Ordering::Release);
                return;
            }
            if !preserve {
                route.delay.fill(0.0);
                route.cursor = 0;
            }
        }
    }

    /// The caller has already silenced the buffer. Never fall back to the local
    /// device while an iPad-only route is being reconfigured or disconnected.
    pub(crate) fn render(
        &self,
        out: &mut [f32],
        now: Instant,
        latency: Option<Duration>,
        mix: impl FnOnce(&mut [f32], Option<Duration>),
    ) {
        if !self.enabled.load(Ordering::Acquire) {
            mix(out, latency);
            return;
        }
        let Ok(mut guard) = self.route.try_lock() else {
            return;
        };
        let Some(route) = guard.as_mut().filter(|route| !route.delay.is_empty()) else {
            return;
        };
        if route.retiring > 0 {
            let n = route.retiring.min(out.len());
            for sample in &mut out[..n] {
                *sample = route.delay[route.cursor];
                route.cursor = (route.cursor + 1) % route.delay.len();
            }
            route.retiring -= n;
            if route.retiring == 0 {
                self.enabled.store(false, Ordering::Release);
                if out.len() > n {
                    let prefix = Duration::from_secs_f64((n / 2) as f64 / f64::from(route.rate));
                    mix(
                        &mut out[n..],
                        Some(latency.unwrap_or_default().saturating_add(prefix)),
                    );
                }
            }
            return;
        }
        let latency = latency.unwrap_or_default();
        mix(out, Some(latency.saturating_add(route.heard_after())));
        let at = now
            .saturating_duration_since(route.start)
            .saturating_add(latency)
            .as_micros() as u64;
        route.render(out, at);
    }
}

impl Route {
    fn reset_rate(&mut self, rate: u32) {
        self.rate = rate;
        let frames = if (8_000..=384_000).contains(&rate) {
            (u64::from(rate) * LEAD.as_millis() as u64 / 1000) as usize
        } else {
            0
        };
        self.delay = vec![0.0; 2 * frames].into_boxed_slice();
        self.cursor = 0;
        self.resume = false;
        self.last_remote_end = 0;
        if self.retiring > 0 {
            self.retiring = self.delay.len();
        }
        self.state.epoch.fetch_add(1, Ordering::AcqRel);
    }

    /// How long after the device's own latency the music is heard. With the
    /// PC muted only the iPad is heard, and the trim moves it.
    fn heard_after(&self) -> Duration {
        if self.local > 0.0 {
            return LEAD;
        }
        let trim = Duration::from_micros(self.trim_us.unsigned_abs());
        if self.trim_us >= 0 {
            LEAD.saturating_add(trim)
        } else {
            LEAD.saturating_sub(trim)
        }
    }

    fn render(&mut self, out: &mut [f32], at: u64) {
        if self.state.connected.load(Ordering::Acquire) {
            let epoch = self.state.epoch.load(Ordering::Acquire);
            let rate = self.rate;
            let trim = self.trim_us;
            let mut send = |samples: &[f32], first: usize| {
                for (i, chunk) in samples.chunks(SAMPLES).enumerate() {
                    let offset = ((first + i * SAMPLES) as u64 / 2) * 1_000_000 / u64::from(rate);
                    let due = at.saturating_add(offset).saturating_add_signed(trim);
                    let mut block = Block {
                        epoch,
                        due,
                        rate,
                        count: chunk.len(),
                        pcm: [0.0; SAMPLES],
                    };
                    for (dest, src) in block.pcm.iter_mut().zip(chunk) {
                        *dest = *src * self.remote;
                    }
                    if self.tx.push(block).is_err() {
                        self.state.dropped.fetch_add(1, Ordering::Relaxed);
                    } else if self.remote > 0.0 && chunk.iter().any(|value| *value != 0.0) {
                        let duration = (chunk.len() as u64 / 2) * 1_000_000 / u64::from(rate);
                        self.last_remote_end =
                            self.last_remote_end.max(due.saturating_add(duration));
                    }
                }
            };
            if self.resume {
                send(&self.delay[self.cursor..], 0);
                send(&self.delay[..self.cursor], self.delay.len() - self.cursor);
            }
            send(out, self.delay.len());
        }
        self.resume = false;
        for sample in out {
            let delayed = std::mem::replace(&mut self.delay[self.cursor], *sample);
            *sample = delayed * self.local;
            self.cursor += 1;
            if self.cursor == self.delay.len() {
                self.cursor = 0;
            }
        }
    }
}

fn serve(
    listener: TcpListener,
    key: hmac::Key,
    mut rx: Consumer<Block>,
    state: Arc<State>,
    start: Instant,
) {
    while !state.stop.load(Ordering::Acquire) {
        if let Ok((socket, addr)) = listener.accept()
            && let std::net::IpAddr::V4(peer) = addr.ip()
            && (peer.is_private() || peer.is_loopback())
        {
            let _ = session(socket, &key, &mut rx, &state, start);
            state.connected.store(false, Ordering::Release);
        }
        thread::sleep(Duration::from_millis(30));
    }
}

fn invalid() -> io::Error {
    io::ErrorKind::InvalidData.into()
}

/// Challenge and client random are unique per connection. Each record is
/// authenticated, implicitly sequenced and bound to this connection's key.
fn session(
    mut tcp: TcpStream,
    key: &hmac::Key,
    rx: &mut Consumer<Block>,
    state: &State,
    start: Instant,
) -> io::Result<()> {
    tcp.set_nonblocking(false)?;
    tcp.set_nodelay(true)?;
    tcp.set_read_timeout(Some(Duration::from_millis(3)))?;
    tcp.set_write_timeout(Some(Duration::from_millis(80)))?;
    let mut hello = *b"SS01................";
    rand::fill(&mut hello[4..]).map_err(|_| invalid())?;
    tcp.write_all(&hello)?;
    let mut proof = [0u8; 56]; // client nonce, big-endian monotonic microseconds, MAC
    let mut filled = 0;
    let mut deadline = Instant::now() + Duration::from_secs(2);
    let mut previous = 0;
    let mut nonce = [0u8; 16];
    let mut aes = None;
    let mut sequence = 0u64;
    let mut epoch = 0;
    let mut wire = Vec::with_capacity(4200);
    while Instant::now() < deadline && !state.stop.load(Ordering::Acquire) {
        match tcp.read(&mut proof[filled..]) {
            Ok(0) => break,
            Ok(n) => filled += n,
            Err(e)
                if matches!(
                    e.kind(),
                    io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut
                ) => {}
            Err(e) => return Err(e),
        }
        if filled == proof.len() {
            let mut msg = b"ping".to_vec();
            msg.extend_from_slice(&hello);
            msg.extend_from_slice(&proof[..24]);
            hmac::verify(key, &msg, &proof[24..]).map_err(|_| invalid())?;
            let stamp = u64::from_be_bytes(proof[16..24].try_into().map_err(|_| invalid())?);
            if stamp <= previous || (aes.is_some() && proof[..16] != nonce) {
                return Err(invalid());
            }
            previous = stamp;
            if aes.is_none() {
                nonce.copy_from_slice(&proof[..16]);
                let mut context = b"audio".to_vec();
                context.extend_from_slice(&hello);
                context.extend_from_slice(&nonce);
                let secret = hmac::sign(key, &context);
                let key = aead::UnboundKey::new(&aead::AES_256_GCM, secret.as_ref())
                    .map_err(|_| invalid())?;
                aes = Some(aead::LessSafeKey::new(key));
                // Never send a previous connection's backlog.
                while rx.pop().is_ok() {}
                epoch = state.epoch.fetch_add(1, Ordering::AcqRel) + 1;
            }
            wire.clear();
            wire.push(b'S');
            wire.extend_from_slice(&proof[16..24]);
            wire.extend_from_slice(&elapsed(start).to_be_bytes());
            seal(
                &mut tcp,
                aes.as_ref().ok_or_else(invalid)?,
                &mut sequence,
                &mut wire,
            )?;
            state.connected.store(true, Ordering::Release);
            deadline = Instant::now() + Duration::from_secs(5);
            filled = 0;
        }
        let Some(cipher) = &aes else { continue };
        let current = state.epoch.load(Ordering::Acquire);
        if epoch != current {
            epoch = current;
            wire.clear();
            wire.push(b'F');
            seal(&mut tcp, cipher, &mut sequence, &mut wire)?;
        }
        for _ in 0..CAPACITY {
            let Ok(block) = rx.pop() else { break };
            if state.stop.load(Ordering::Acquire) {
                return Ok(());
            }
            // A seek can race an in-flight network drain. Send the flush
            // before, rather than discarding, the first new-generation block.
            let current = state.epoch.load(Ordering::Acquire);
            if current != epoch {
                epoch = current;
                wire.clear();
                wire.push(b'F');
                seal(&mut tcp, cipher, &mut sequence, &mut wire)?;
            }
            if block.epoch != epoch || block.due <= elapsed(start) {
                state.dropped.fetch_add(1, Ordering::Relaxed);
                continue;
            }
            wire.clear();
            wire.push(b'P');
            wire.extend_from_slice(&block.due.to_be_bytes());
            wire.extend_from_slice(&block.rate.to_be_bytes());
            for sample in &block.pcm[..block.count] {
                wire.extend_from_slice(&sample.to_le_bytes());
            }
            seal(&mut tcp, cipher, &mut sequence, &mut wire)?;
        }
    }
    Ok(())
}

fn seal(
    tcp: &mut TcpStream,
    cipher: &aead::LessSafeKey,
    sequence: &mut u64,
    wire: &mut Vec<u8>,
) -> io::Result<()> {
    let mut nonce = [0u8; 12];
    nonce[4..].copy_from_slice(&sequence.to_be_bytes());
    *sequence = sequence.checked_add(1).ok_or_else(invalid)?;
    let nonce = aead::Nonce::assume_unique_for_key(nonce);
    cipher
        .seal_in_place_append_tag(nonce, aead::Aad::empty(), wire)
        .map_err(|_| invalid())?;
    tcp.write_all(&(wire.len() as u16).to_be_bytes())?;
    tcp.write_all(wire)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::Shutdown;

    fn client(offer: &str) -> (TcpStream, hmac::Key) {
        let (addr, secret) = offer.split_once('/').unwrap();
        let tcp = TcpStream::connect(addr).unwrap();
        tcp.set_read_timeout(Some(Duration::from_secs(2))).unwrap();
        let key: Vec<u8> = (0..secret.len())
            .step_by(2)
            .map(|i| u8::from_str_radix(&secret[i..i + 2], 16).unwrap())
            .collect();
        (tcp, hmac::Key::new(hmac::HMAC_SHA256, &key))
    }

    fn record(tcp: &mut TcpStream, key: &aead::LessSafeKey, serial: u64) -> Vec<u8> {
        let mut size = [0; 2];
        tcp.read_exact(&mut size).unwrap();
        let mut wire = vec![0; usize::from(u16::from_be_bytes(size))];
        tcp.read_exact(&mut wire).unwrap();
        let mut n = [0; 12];
        n[4..].copy_from_slice(&serial.to_be_bytes());
        key.open_in_place(
            aead::Nonce::assume_unique_for_key(n),
            aead::Aad::empty(),
            &mut wire,
        )
        .unwrap()
        .to_vec()
    }

    fn authenticate(offer: &str) -> (TcpStream, aead::LessSafeKey, Vec<u8>) {
        let (mut tcp, key) = client(offer);
        let mut hello = [0; 20];
        tcp.read_exact(&mut hello).unwrap();
        assert_eq!(&hello[..4], b"SS01");
        let mut end = vec![5; 16];
        let derive = [b"audio".as_slice(), &hello, &end].concat();
        let aes = hmac::sign(&key, &derive);
        let cipher = aead::LessSafeKey::new(
            aead::UnboundKey::new(&aead::AES_256_GCM, aes.as_ref()).unwrap(),
        );
        end.extend_from_slice(&123u64.to_be_bytes());
        let challenge = [b"ping".as_slice(), &hello, &end].concat();
        end.extend_from_slice(hmac::sign(&key, &challenge).as_ref());
        tcp.write_all(&end[..7]).unwrap();
        tcp.write_all(&end[7..]).unwrap();
        let sync = record(&mut tcp, &cipher, 0);
        assert_eq!(sync[0], b'S');
        assert_eq!(&sync[1..9], &123u64.to_be_bytes());
        (tcp, cipher, end)
    }

    fn wait_for(speaker: &Speaker, state: u32) {
        let until = Instant::now() + Duration::from_secs(2);
        while speaker.status() != state {
            assert!(Instant::now() < until);
            thread::sleep(Duration::from_millis(2));
        }
    }

    #[test]
    fn pc_default_private_bind_scope_and_muted_reset() {
        let speaker = Speaker::default();
        let mut out = [0.0; 32];
        speaker.render(&mut out, Instant::now(), None, |out, l| {
            assert!(l.is_none());
            out.fill(0.5);
        });
        assert_eq!(out, [0.5; 32]);
        for ip in [
            Ipv4Addr::UNSPECIFIED,
            Ipv4Addr::BROADCAST,
            Ipv4Addr::new(192, 0, 2, 1),
        ] {
            assert_eq!(
                speaker.start(ip, true).unwrap_err().kind(),
                io::ErrorKind::InvalidInput
            );
        }
        speaker.stop(true);
        out.fill(0.0);
        speaker.render(&mut out, Instant::now(), None, |_, _| panic!("muted"));
        assert_eq!(out, [0.0; 32]);
        speaker.stop(false);
        assert_eq!(speaker.status(), 0);
    }

    #[test]
    fn reentry_requires_explicit_stop_and_cannot_unmute_an_ipad_only_route() {
        let speaker = Speaker::default();
        speaker.set_rate(48_000);
        let first = speaker.start(Ipv4Addr::LOCALHOST, true).unwrap();
        assert_eq!(
            speaker
                .start(Ipv4Addr::LOCALHOST, false)
                .unwrap_err()
                .kind(),
            io::ErrorKind::AlreadyExists
        );
        let mut out = [0.0; SAMPLES];
        for _ in 0..20 {
            speaker.render(&mut out, Instant::now(), None, |buf, _| buf.fill(0.4));
            assert_eq!(out, [0.0; SAMPLES]);
        }
        let (_socket, _cipher, _) = authenticate(&first);
        wait_for(&speaker, 2);
        speaker.stop(false);
        let next = speaker.start(Ipv4Addr::LOCALHOST, false).unwrap();
        assert!(next.split_once('/').unwrap().1 != first.split_once('/').unwrap().1);
        speaker.stop(true);
        speaker.render(&mut out, Instant::now(), None, |_, _| panic!("muted"));
        assert_eq!(out, [0.0; SAMPLES]);
    }

    #[test]
    fn configured_port_rejects_privileged_and_occupied_then_pairs_on_exact_port() {
        let speaker = Speaker::default();
        let ip = Ipv4Addr::LOCALHOST;
        assert_eq!(DEFAULT_PORT, 24863);
        for port in [0, 80, 1023] {
            assert_eq!(
                speaker.start_at(ip, port, false).unwrap_err().kind(),
                io::ErrorKind::InvalidInput
            );
        }
        let occupied = TcpListener::bind((ip, 0)).unwrap();
        let addr = occupied.local_addr().unwrap();
        assert_eq!(
            speaker.start_at(ip, addr.port(), true).unwrap_err().kind(),
            io::ErrorKind::AddrInUse
        );
        assert_eq!(speaker.status(), 0);
        drop(occupied);
        let offer = speaker.start_at(ip, addr.port(), true).unwrap();
        assert_eq!(offer.split_once('/').unwrap().0, addr.to_string());
        let (_tcp, _key, _) = authenticate(&offer);
        wait_for(&speaker, 2);
        speaker.stop(true);
        assert_eq!(speaker.status(), 0);
    }

    #[test]
    fn resume_rejects_invalid_saved_records_and_occupied_endpoints() {
        let speaker = Speaker::default();
        let code = "9ea96afe48db19a01053d761d52b6a20";
        for endpoint in [
            "0.0.0.0:49000",
            "8.8.8.8:49000",
            "localhost:49000",
            "[::1]:49000",
            "127.0.0.1:0",
            "127.0.0.1:80",
            "127.0.0.1:08000",
            "127.0.0.1:65536",
        ] {
            assert_eq!(
                speaker
                    .resume(&format!("{endpoint}/{code}"), false)
                    .unwrap_err()
                    .kind(),
                io::ErrorKind::InvalidData
            );
        }
        let occupied = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).unwrap();
        let addr = occupied.local_addr().unwrap();
        for bad in [
            "",
            &code[..31],
            &format!("{code}0"),
            &format!("{}z", &code[..31]),
            &code.to_uppercase(),
            &format!("{}é", &code[..30]),
        ] {
            assert_eq!(
                speaker
                    .resume(&format!("{addr}/{bad}"), false)
                    .unwrap_err()
                    .kind(),
                io::ErrorKind::InvalidData
            );
        }
        assert_eq!(
            speaker
                .resume(&format!("{addr}/{code}"), false)
                .unwrap_err()
                .kind(),
            io::ErrorKind::AddrInUse
        );
        assert_eq!(speaker.status(), 0);
    }

    #[test]
    fn saved_endpoint_restores_after_stop_without_reusing_a_session_key() {
        let speaker = Speaker::default();
        speaker.set_rate(48_000);
        let offer = speaker.start(Ipv4Addr::LOCALHOST, true).unwrap();
        let (socket, _, old_proof) = authenticate(&offer);
        wait_for(&speaker, 2);
        assert_eq!(
            speaker.resume(&offer, false).unwrap_err().kind(),
            io::ErrorKind::AlreadyExists
        );
        socket.shutdown(Shutdown::Both).unwrap();
        wait_for(&speaker, 1);
        speaker.stop(false);
        // The stopped worker closes its listener asynchronously.
        let until = Instant::now() + Duration::from_secs(2);
        while let Err(error) = speaker.resume(&offer, true) {
            assert_eq!(error.kind(), io::ErrorKind::AddrInUse);
            assert!(Instant::now() < until);
            thread::sleep(Duration::from_millis(10));
        }
        let (mut replay, _) = client(&offer);
        let mut hello = [0; 20];
        replay.read_exact(&mut hello).unwrap();
        replay.write_all(&old_proof).unwrap();
        assert_eq!(replay.read(&mut hello).unwrap(), 0);
        wait_for(&speaker, 1);
        let (mut active, key, _) = authenticate(&offer);
        wait_for(&speaker, 2);
        let mut buffer = [0.0; SAMPLES];
        speaker.render(&mut buffer, Instant::now(), None, |out, _| out.fill(0.3));
        assert_eq!(buffer, [0.0; SAMPLES]);
        let pcm = record(&mut active, &key, 1);
        assert_eq!(&pcm[13..17], &0.3f32.to_le_bytes());
        speaker.stop(false);
        assert_eq!(active.read(&mut hello).unwrap(), 0);
        assert_eq!(speaker.status(), 0);
        let fresh = speaker.start(Ipv4Addr::LOCALHOST, false).unwrap();
        assert_ne!(
            fresh.split_once('/').unwrap().1,
            offer.split_once('/').unwrap().1
        );
        speaker.stop(false);
    }

    #[test]
    fn playout_delay_follows_rate_seek_drops_old_samples_and_pause_holds() {
        for rate in [44_100, 48_000, 96_000] {
            let speaker = Speaker::default();
            speaker.set_rate(rate);
            let _offer = speaker.start(Ipv4Addr::LOCALHOST, false).unwrap();
            speaker.adjust(25, 100, -23);
            let mut out = vec![0.0; 2 * rate as usize * 160 / 1000];
            let now = Instant::now();
            speaker.render(&mut out, now, Some(Duration::from_millis(10)), |out, l| {
                assert_eq!(l, Some(Duration::from_millis(170)));
                out.fill(0.75);
            });
            assert!(out.iter().all(|&v| v == 0.0));
            speaker.reset(true);
            speaker.render(&mut out, now + LEAD, None, |out, _| out.fill(0.5));
            assert!(out.iter().all(|&v| v == 0.75 * 0.25));
            speaker.reset(false);
            speaker.render(&mut out, now + LEAD * 2, None, |out, _| out.fill(0.25));
            assert!(out.iter().all(|&v| v == 0.0));
            speaker.adjust(0, 100, 0);
            speaker.render(&mut out, now + LEAD * 3, None, |out, _| out.fill(0.5));
            assert!(out.iter().all(|&v| v == 0.0));
            speaker.stop(false);
        }
    }

    #[test]
    fn the_clock_follows_the_trimmed_ipad_when_it_alone_plays() {
        let speaker = Speaker::default();
        speaker.set_rate(48_000);
        let _offer = speaker.start(Ipv4Addr::LOCALHOST, true).unwrap();
        let mut out = vec![0.0; 512];
        let heard = |speaker: &Speaker, out: &mut [f32]| {
            let mut seen = None;
            speaker.render(out, Instant::now(), Some(Duration::from_millis(10)), |_, l| {
                seen = l;
            });
            seen
        };
        speaker.adjust(0, 100, 40);
        assert_eq!(heard(&speaker, &mut out), Some(Duration::from_millis(210)));
        speaker.adjust(0, 100, -80);
        assert_eq!(heard(&speaker, &mut out), Some(Duration::from_millis(90)));
        // with the PC heard, the iPad is trimmed to it instead
        speaker.adjust(60, 100, -80);
        assert_eq!(heard(&speaker, &mut out), Some(Duration::from_millis(170)));
        speaker.stop(true);
    }

    #[test]
    fn loopback_auth_pcm_gain_clock_flush_replay_disconnect_and_repair() {
        let speaker = Speaker::default();
        speaker.set_rate(48_000);
        let offer = speaker.start(Ipv4Addr::LOCALHOST, true).unwrap();
        let (mut fake, _) = client(&offer);
        let mut header = [0; 20];
        fake.read_exact(&mut header).unwrap();
        fake.write_all(&[0; 56]).unwrap();
        assert_eq!(fake.read(&mut header).unwrap(), 0);
        wait_for(&speaker, 1);
        let (mut socket, cipher, old_proof) = authenticate(&offer);
        wait_for(&speaker, 2);
        speaker.adjust(0, 50, 40);
        let mut block = [0.0; SAMPLES];
        let before = elapsed(speaker.route.lock().unwrap().as_ref().unwrap().start);
        speaker.render(
            &mut block,
            Instant::now(),
            Some(Duration::from_millis(10)),
            |out, _| {
                for (i, v) in out.iter_mut().enumerate() {
                    *v = i as f32 / 2048.0;
                }
            },
        );
        let after = elapsed(speaker.route.lock().unwrap().as_ref().unwrap().start);
        let pcm = record(&mut socket, &cipher, 1);
        assert_eq!(pcm[0], b'P');
        let due = u64::from_be_bytes(pcm[1..9].try_into().unwrap());
        assert!((before + 210_000..=after + 210_000).contains(&due));
        assert_eq!(&pcm[9..13], &48_000u32.to_be_bytes());
        assert_eq!(pcm.len(), 13 + SAMPLES * 4);
        for (i, data) in pcm[13..].chunks_exact(4).enumerate() {
            assert_eq!(
                f32::from_le_bytes(data.try_into().unwrap()),
                i as f32 / 4096.0
            );
        }
        speaker.reset(false);
        assert_eq!(record(&mut socket, &cipher, 2), b"F");
        socket.shutdown(Shutdown::Both).unwrap();
        wait_for(&speaker, 1);
        for _ in 0..25 {
            block.fill(0.0);
            speaker.render(&mut block, Instant::now(), None, |v, _| v.fill(1.0));
            assert!(block.iter().all(|v| *v == 0.0));
        }
        let (mut impostor, _) = client(&offer);
        impostor.read_exact(&mut header).unwrap();
        impostor.write_all(&old_proof).unwrap();
        assert_eq!(impostor.read(&mut header).unwrap(), 0);
        let (mut rejoined, new_key, _) = authenticate(&offer);
        wait_for(&speaker, 2);
        speaker.render(&mut block, Instant::now(), None, |v, _| v.fill(-0.5));
        let next = record(&mut rejoined, &new_key, 1);
        assert_eq!(&next[13..17], &(-0.25f32).to_le_bytes());
        speaker.stop(false);
        assert_eq!(rejoined.read(&mut header).unwrap(), 0);
        assert_eq!(speaker.status(), 0);
    }

    #[test]
    fn real_queue_two_tones_keep_their_tail_and_clock_before_auto_advance() {
        use swiftify_native_audio::render::{PcmFrame, RenderQueue, frame_time};
        let speaker = Speaker::default();
        speaker.set_rate(48_000);
        let offer = speaker.start(Ipv4Addr::LOCALHOST, false).unwrap();
        speaker.adjust(100, 100, 40);
        let (mut socket, cipher, _) = authenticate(&offer);
        wait_for(&speaker, 2);
        let mut seq = 1;
        let origin = speaker.route.lock().unwrap().as_ref().unwrap().start;
        // These are virtual callback timestamps, not hardware measurements.
        // Leave slack for hosts with coarse TCP timeout granularity.
        let mut start = Instant::now() + Duration::from_secs(2);
        for hz in [440.0, 831.0] {
            speaker.reset(false);
            assert_eq!(record(&mut socket, &cipher, seq), b"F");
            seq += 1;
            let q = RenderQueue::new(48_000, 24_000, Duration::ZERO);
            let total = 480 * 25;
            let samples: Vec<f32> = (0..total)
                .flat_map(|i| {
                    let a = (i as f32 + 1.0) * hz * std::f32::consts::TAU / 48_000.0;
                    [a.sin() / 2.0, a.cos() / 2.0]
                })
                .collect();
            let mut i = 0;
            q.produce(
                |out| {
                    let count = out.len().min(total - i);
                    for frame in &mut out[..count] {
                        *frame = PcmFrame {
                            stereo: [samples[2 * i], samples[2 * i + 1]],
                            media_end: frame_time(i as u64 + 1, 48_000),
                        };
                        i += 1;
                    }
                    count
                },
                || None,
            );
            let mut local = Vec::new();
            let mut remote = Vec::new();
            for block in 0..41 {
                let mut out = [0.0; 960];
                let now = start + Duration::from_millis(10 * block);
                speaker.render(&mut out, now, Some(Duration::ZERO), |pcm, latency| {
                    q.render(pcm, 1.0, now, latency);
                });
                local.extend_from_slice(&out);
                let record = record(&mut socket, &cipher, seq);
                seq += 1;
                assert_eq!(record[0], b'P');
                let due = u64::from_be_bytes(record[1..9].try_into().unwrap());
                let expected = now.duration_since(origin).as_micros() as u64 + 200_000;
                assert_eq!(due, expected);
                remote.extend(
                    record[13..]
                        .chunks_exact(4)
                        .map(|b| f32::from_le_bytes(b.try_into().unwrap())),
                );
                if block == 24 {
                    let pos = q.position(Some(now));
                    assert!(pos.exhausted && !pos.drained);
                    assert_eq!(pos.audible, Some(Duration::from_millis(80)));
                }
            }
            let eof = start + Duration::from_millis(410);
            assert!(q.position(Some(eof)).drained);
            assert!(speaker.pending_at(eof));
            assert!(!speaker.pending_at(eof + Duration::from_millis(40)));
            assert_eq!(&local[960 * 16..], samples);
            assert_eq!(&remote[..samples.len()], samples);
            assert!(remote[samples.len()..].iter().all(|x| *x == 0.0));
            start += Duration::from_millis(460);
        }
        speaker.stop(false);
    }

    #[test]
    fn a_stalled_consumer_cannot_expand_the_queue_or_block_pc_playout() {
        let speaker = Speaker::default();
        speaker.set_rate(48_000);
        let _offer = speaker.start(Ipv4Addr::LOCALHOST, false).unwrap();
        // No socket is accepted: simulate a receiver that has stopped reading.
        let state = speaker
            .route
            .lock()
            .unwrap()
            .as_ref()
            .unwrap()
            .state
            .clone();
        state.connected.store(true, Ordering::Release);
        for i in 0..(CAPACITY + 32) {
            let mut out = [0.0; SAMPLES];
            speaker.render(&mut out, Instant::now(), None, |buf, _| buf.fill(0.5));
            if i >= 15 {
                assert_eq!(out, [0.5; SAMPLES]);
            }
        }
        assert_eq!(state.dropped.load(Ordering::Relaxed), 32);
        speaker.stop(false);
    }

    #[test]
    fn switch_to_pc_revokes_before_draining_without_skipping_the_tail() {
        let speaker = Speaker::default();
        speaker.set_rate(48_000);
        let _offer = speaker.start(Ipv4Addr::LOCALHOST, false).unwrap();
        let mut sound = vec![0.0; 2 * 7680];
        speaker.render(&mut sound, Instant::now(), None, |out, _| out.fill(0.7));
        assert!(sound.iter().all(|v| *v == 0.0));
        speaker.stop(false);
        assert_eq!(speaker.status(), 0);
        sound.resize(sound.len() + 2, 0.0);
        speaker.render(&mut sound, Instant::now(), None, |out, latency| {
            assert_eq!(latency, Some(LEAD));
            assert_eq!(out.len(), 2);
            out.fill(0.3);
        });
        assert!(sound[..2 * 7680].iter().all(|v| *v == 0.7));
        assert_eq!(&sound[2 * 7680..], &[0.3, 0.3]);
        speaker.render(&mut sound, Instant::now(), None, |out, latency| {
            assert!(latency.is_none());
            out.fill(0.2);
        });
        assert!(sound.iter().all(|v| *v == 0.2));
    }
}
