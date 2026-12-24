// SPDX-License-Identifier: GPL-3.0-or-later
//! Against a stand-in for Last.fm on loopback: nothing here leaves the machine,
//! and the key, secret and session are made up.
use super::*;
use std::{
    collections::VecDeque,
    io::Read,
    net::TcpListener,
    sync::{Arc, mpsc},
};

const KEY: &str = "00000000000000000000000000000001";
const SECRET: &str = "00000000000000000000000000000002";
const SESSION: &str = "made-up-session";

type Asked = HashMap<String, String>;

struct Service {
    address: String,
    asked: mpsc::Receiver<Asked>,
    answers: Arc<Mutex<VecDeque<(u16, String)>>>,
}

impl Service {
    fn start() -> Self {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = format!("http://{}/2.0/", listener.local_addr().unwrap());
        let answers = Arc::new(Mutex::new(VecDeque::<(u16, String)>::new()));
        let (send, asked) = mpsc::channel();
        let queue = Arc::clone(&answers);
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let mut stream = stream.unwrap();
                let mut read = Vec::new();
                let mut part = [0; 4096];
                let (head, length) = loop {
                    let count = stream.read(&mut part).unwrap();
                    read.extend_from_slice(&part[..count]);
                    if let Some(end) = read.windows(4).position(|bytes| bytes == b"\r\n\r\n") {
                        let head = String::from_utf8(read[..end].to_vec()).unwrap();
                        let length = head.lines().find_map(|line| {
                            line.to_ascii_lowercase().strip_prefix("content-length:").map(|n| n.trim().parse().unwrap())
                        });
                        break (head, end + 4 + length.unwrap_or(0));
                    }
                };
                while read.len() < length {
                    let count = stream.read(&mut part).unwrap();
                    read.extend_from_slice(&part[..count]);
                }
                let line = head.lines().next().unwrap().to_owned();
                let body = String::from_utf8(read[length - (length - head.len() - 4)..].to_vec()).unwrap();
                let query = if line.starts_with("GET") {
                    line.split(' ').nth(1).unwrap().split_once('?').unwrap().1.to_owned()
                } else {
                    body
                };
                let mut asked: Asked = Url::parse(&format!("http://x/?{query}")).unwrap()
                    .query_pairs().into_owned().collect();
                asked.insert("HTTP".to_owned(), line.split(' ').next().unwrap().to_owned());
                let _ = send.send(asked);
                let (status, body) = queue.lock().unwrap().pop_front().unwrap_or((500, String::new()));
                let _ = write!(stream, "HTTP/1.1 {status} X\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len());
            }
        });
        Self { address, asked, answers }
    }

    fn will(&self, status: u16, answer: Value) {
        self.answers.lock().unwrap().push_back((status, answer.to_string()));
    }

    fn heard(&self) -> Asked {
        self.asked.recv_timeout(Duration::from_secs(5)).unwrap()
    }

    fn quiet(&self) -> bool {
        self.asked.try_recv().is_err()
    }
}

fn runs<T>(work: impl Future<Output = T>) -> T {
    tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap().block_on(work)
}

fn configured(service: &Service, folder: &std::path::Path) -> LastFm {
    let lastfm = LastFm::with_api(&service.address);
    lastfm.configure(&account(folder, "Listener")).unwrap();
    lastfm
}

fn account(folder: &std::path::Path, name: &str) -> Value {
    json!({"apiKey": KEY, "secret": SECRET, "name": name, "sessionKey": SESSION, "directory": folder})
}

fn play(track: &str, timestamp: i64) -> Value {
    json!({"operation": "scrobble", "artist": "A & B", "track": track, "album": "C", "duration": 200, "timestamp": timestamp})
}

fn taken(codes: &[i64]) -> Value {
    let songs: Vec<Value> = codes.iter().map(|code| json!({"ignoredMessage": {"code": code.to_string(), "#text": ""}})).collect();
    let songs = if songs.len() == 1 { songs[0].clone() } else { json!(songs) };
    json!({"scrobbles": {"scrobble": songs, "@attr": {"accepted": 0, "ignored": 0}}})
}

fn failed(code: i64) -> Value {
    json!({"error": code, "message": "said in English"})
}

#[test]
fn signs_as_the_specification_says() {
    // its own example: md5("api_keyxxxxxxxxmethodauth.getSessiontokenxxxxxxxmysecret")
    let parameters = Parameters::from([
        ("token".to_owned(), "xxxxxxx".to_owned()),
        ("method".to_owned(), "auth.getSession".to_owned()),
        ("api_key".to_owned(), "xxxxxxxx".to_owned()),
        ("format".to_owned(), "json".to_owned()),
    ]);
    assert_eq!(signature(&parameters, "mysecret"),
               format!("{:x}", md5::compute("api_keyxxxxxxxxmethodauth.getSessiontokenxxxxxxxmysecret")));
    assert_eq!(format!("{:x}", md5::compute("")), "d41d8cd98f00b204e9800998ecf8427e");
    // names are ordered by their bytes, as "[" comes after the digits
    let songs = Parameters::from(["track[1]", "track[10]", "track[2]"].map(|name| (name.to_owned(), String::new())));
    assert_eq!(signature(&songs, ""), format!("{:x}", md5::compute("track[10]track[1]track[2]")));
    assert_eq!(encoded(&Parameters::from([("a".to_owned(), "夜 &+=".to_owned())])), "a=%E5%A4%9C+%26%2B%3D");
}

#[test]
fn signs_in_through_the_browser() {
    let service = Service::start();
    let lastfm = LastFm::with_api(&service.address);
    assert_eq!(runs(lastfm.token()), Err(LastFmError::NotConfigured));
    assert_eq!(lastfm.configure(&json!({"apiKey": "no key", "secret": SECRET})), Err(LastFmError::InvalidKey));
    lastfm.configure(&json!({"apiKey": KEY, "secret": SECRET})).unwrap();
    service.will(200, json!({"token": "0123456789abcdef"}));
    let token = runs(lastfm.run(json!({"operation": "token"}))).unwrap();
    assert_eq!(token["url"], format!("https://www.last.fm/api/auth/?api_key={KEY}&token=0123456789abcdef"));
    let asked = service.heard();
    assert_eq!((asked["method"].as_str(), asked["HTTP"].as_str()), ("auth.getToken", "POST"));
    assert!(!asked.contains_key("sk"));
    // not allowed yet, then no longer a token, then allowed
    for (code, error) in [(14, LastFmError::NotAuthorized), (15, LastFmError::TokenExpired), (4, LastFmError::TokenExpired)] {
        service.will(403, failed(code));
        assert_eq!(runs(lastfm.session("0123456789abcdef")), Err(error));
    }
    service.will(200, json!({"session": {"name": "Listener", "key": SESSION, "subscriber": 0}}));
    let session = runs(lastfm.run(json!({"operation": "session", "token": "0123456789abcdef"}))).unwrap();
    assert_eq!(session, json!({"name": "Listener", "sessionKey": SESSION}));
    // nothing is kept, or sent, before that is given to configure
    assert_eq!(runs(lastfm.run(play("a", 1))), Err(LastFmError::NotConfigured));
}

#[test]
fn plays_wait_on_disk_and_go_out_in_order() {
    let service = Service::start();
    let folder = tempfile::tempdir().unwrap();
    let lastfm = configured(&service, folder.path());
    service.will(503, json!("nothing to read"));
    let said = runs(lastfm.run(play("first", 1_000))).unwrap();
    assert_eq!((said["pending"].as_i64(), said["problem"].as_str()), (Some(1), Some("service")));
    assert!((1..=31).contains(&said["retryAfter"].as_i64().unwrap()));
    service.heard();
    // not before that time, and the play is not lost with the app
    let said = runs(lastfm.run(play("second", 2_000))).unwrap();
    assert_eq!(said["pending"], 2);
    assert!(service.quiet());
    let saved = std::fs::read_to_string(folder.path().join(QUEUE_FILE)).unwrap();
    assert!(!saved.contains(SESSION) && !saved.contains(KEY) && !saved.contains(SECRET), "{saved}");
    drop(lastfm);

    let lastfm = configured(&service, folder.path());
    service.will(200, taken(&[0, 3]));
    let said = runs(lastfm.run(json!({"operation": "flush"}))).unwrap();
    assert_eq!((said["pending"].as_i64(), said["accepted"].as_i64(), said["ignored"].as_i64()), (Some(0), Some(1), Some(1)));
    let asked = service.heard();
    assert_eq!(asked["method"], "track.scrobble");
    assert_eq!((asked["track[0]"].as_str(), asked["timestamp[0]"].as_str()), ("first", "1000"));
    assert_eq!((asked["track[1]"].as_str(), asked["artist[1]"].as_str()), ("second", "A & B"));
    assert_eq!(asked["sk"], SESSION);
    let mut signed: Parameters = asked.into_iter().filter(|(name, _)| name != "HTTP").collect();
    let sent = signed.remove("api_sig").unwrap();
    assert_eq!(signature(&signed, SECRET), sent);
    assert!(!folder.path().join(QUEUE_FILE).exists());
}

#[test]
fn many_plays_go_out_fifty_at_a_time() {
    let service = Service::start();
    let folder = tempfile::tempdir().unwrap();
    let lastfm = configured(&service, folder.path());
    for index in 1..=120 {
        lastfm.append(&play(&format!("t{index}"), index)).unwrap();
    }
    for count in [50, 50, 20] {
        service.will(200, taken(&vec![0; count]));
    }
    let said = runs(lastfm.flush());
    assert_eq!((said["accepted"].as_i64(), said["pending"].as_i64()), (Some(120), Some(0)));
    for (first, count) in [("t1", 50), ("t51", 50), ("t101", 20)] {
        let asked = service.heard();
        assert_eq!(asked["track[0]"], first);
        assert_eq!(asked.keys().filter(|name| name.starts_with("track[")).count(), count);
    }
}

#[test]
fn a_revoked_session_keeps_the_plays_until_the_same_account_is_back() {
    let service = Service::start();
    let folder = tempfile::tempdir().unwrap();
    let lastfm = configured(&service, folder.path());
    service.will(403, failed(9));
    let said = runs(lastfm.run(play("kept", 1))).unwrap();
    assert_eq!((said["problem"].as_str(), said["pending"].as_i64()), (Some("invalidSession"), Some(1)));
    assert!(said["retryAfter"].is_null());
    service.heard();
    // nothing more is sent with it, but plays are still kept
    let said = runs(lastfm.run(play("kept too", 2))).unwrap();
    assert_eq!((said["problem"].as_str(), said["pending"].as_i64()), (Some("invalidSession"), Some(2)));
    let song = json!({"operation": "nowPlaying", "artist": "a", "track": "b"});
    assert_eq!(runs(lastfm.run(song)), Err(LastFmError::InvalidSession));
    assert!(service.quiet());
    assert_eq!(lastfm.configure(&account(folder.path(), "listener")).unwrap()["pending"], 2);
    // another account does not get them
    assert_eq!(lastfm.configure(&account(folder.path(), "Someone")).unwrap()["pending"], 0);
    lastfm.append(&play("theirs", 3)).unwrap();
    let goodbye = json!({"operation": "disconnect", "directory": folder.path()});
    assert_eq!(lastfm.disconnect(&goodbye)["pending"], 0);
    assert!(!folder.path().join(QUEUE_FILE).exists());
    // nor does the file stay when nothing was configured since the start
    std::fs::write(folder.path().join(QUEUE_FILE), "{}").unwrap();
    LastFm::default().disconnect(&goodbye);
    assert!(!folder.path().join(QUEUE_FILE).exists());
    assert_eq!(runs(lastfm.run(play("a", 1))), Err(LastFmError::NotConfigured));
}

#[test]
fn what_is_refused_for_good_does_not_hold_up_the_rest() {
    let service = Service::start();
    let folder = tempfile::tempdir().unwrap();
    let lastfm = configured(&service, folder.path());
    for index in 1..=4 {
        lastfm.append(&play(&format!("t{index}"), index)).unwrap();
    }
    // four, two and one refused; that one is given up on and the rest goes
    for _ in 0..3 {
        service.will(400, failed(6));
    }
    service.will(200, taken(&[0, 0]));
    service.will(200, taken(&[0]));
    let said = runs(lastfm.flush());
    assert_eq!((said["dropped"].as_i64(), said["accepted"].as_i64(), said["pending"].as_i64()), (Some(1), Some(3), Some(0)));
    // when all are, it is not the songs: most are kept for later
    for index in 1..=6 {
        lastfm.append(&play(&format!("t{index}"), index)).unwrap();
    }
    for _ in 0..12 {
        service.will(200, failed(8));
    }
    let said = runs(lastfm.flush());
    assert_eq!((said["dropped"].as_i64(), said["pending"].as_i64(), said["problem"].as_str()), (Some(3), Some(3), Some("rejected")));
}

#[test]
fn limits_are_waited_out() {
    let service = Service::start();
    let folder = tempfile::tempdir().unwrap();
    let lastfm = configured(&service, folder.path());
    lastfm.append(&play("a", 1)).unwrap();
    lastfm.append(&play("b", 2)).unwrap();
    service.will(200, taken(&[0, 5]));
    let said = runs(lastfm.flush());
    assert_eq!((said["accepted"].as_i64(), said["pending"].as_i64()), (Some(1), Some(1)));
    assert!(said["retryAfter"].as_i64().unwrap() > 3_000);

    lastfm.configure(&account(folder.path(), "Listener")).unwrap();
    service.will(200, failed(29));
    let said = runs(lastfm.flush());
    assert_eq!((said["problem"].as_str(), said["pending"].as_i64()), (Some("rateLimited"), Some(1)));
    assert!(said["retryAfter"].as_i64().unwrap() > 200);
    // an answer that does not say what became of each play is no answer
    lastfm.configure(&account(folder.path(), "Listener")).unwrap();
    service.will(200, json!({"scrobbles": {}}));
    let said = runs(lastfm.flush());
    assert_eq!((said["problem"].as_str(), said["pending"].as_i64()), (Some("network"), Some(1)));
}

#[test]
fn nothing_without_a_name_and_an_artist_is_sent() {
    let service = Service::start();
    let folder = tempfile::tempdir().unwrap();
    let lastfm = configured(&service, folder.path());
    for request in [json!({"artist": " ", "track": "a", "timestamp": 1}), json!({"artist": "a", "timestamp": 1}),
                    json!({"artist": "a", "track": "b"})] {
        assert_eq!(lastfm.append(&request), Err(LastFmError::InvalidRequest));
    }
    service.will(200, json!({"nowplaying": {}}));
    let song = json!({"operation": "nowPlaying", "artist": "a", "track": "b", "duration": 0});
    assert_eq!(runs(lastfm.run(song)).unwrap(), json!({"sent": true}));
    let asked = service.heard();
    assert_eq!(asked["method"], "track.updateNowPlaying");
    assert!(!asked.contains_key("album") && !asked.contains_key("duration") && !asked.contains_key("timestamp"));
}

#[test]
fn an_error_names_neither_the_key_nor_the_address() {
    let folder = tempfile::tempdir().unwrap();
    let lastfm = LastFm::with_api("http://127.0.0.1:1/2.0/");
    lastfm.configure(&account(folder.path(), "Listener")).unwrap();
    let error = runs(lastfm.run(json!({"operation": "stats", "period": "7day"}))).unwrap_err();
    assert_eq!(error.code(), "network");
}

#[test]
fn statistics_come_in_one_shape() {
    let service = Service::start();
    let folder = tempfile::tempdir().unwrap();
    let lastfm = configured(&service, folder.path());
    assert_eq!(runs(lastfm.stats("yesterday", false)), Err(LastFmError::InvalidRequest));
    service.will(200, json!({"user": {"name": "Listener", "playcount": "1234", "artist_count": "56", "track_count": 78,
        "album_count": "9", "url": "https://www.last.fm/user/Listener", "registered": {"unixtime": "1100000000", "#text": 1}}}));
    // the three lists are asked for at once, so each answer has all of them
    let lists = json!({
        "topartists": {"artist": {"name": "Only", "playcount": "5", "url": "https://www.last.fm/music/Only"}},
        "topalbums": {"album": [{"name": "Al", "playcount": "4", "artist": {"name": "Ar"}, "url": "https://evil.example/"}]},
        "toptracks": {"track": [{"name": "Tr", "playcount": "3", "artist": {"name": "Ar"}}, {"name": ""}]}});
    for _ in 0..3 {
        service.will(200, lists.clone());
    }
    service.will(200, json!({"recenttracks": {"@attr": {"total": "1234"}, "track": [
        {"name": "Now", "artist": {"#text": "Ar"}, "album": {"#text": ""}, "@attr": {"nowplaying": "true"}},
        {"name": "Then", "artist": {"#text": "Ar"}, "album": {"#text": "Al"}, "date": {"uts": "1700000000"}}]}}));
    service.will(200, json!({"recenttracks": {"@attr": {"total": "42"}, "track": []}}));
    let said = runs(lastfm.run(json!({"operation": "stats", "period": "7day"}))).unwrap();
    assert_eq!((said["total"].as_i64(), said["plays"].as_i64()), (Some(1234), Some(42)));
    assert_eq!((said["artistCount"].as_i64(), said["trackCount"].as_i64(), said["albumCount"].as_i64()), (Some(56), Some(78), Some(9)));
    assert_eq!(said["artists"], json!([{"name": "Only", "artist": "", "plays": 5, "url": "https://www.last.fm/music/Only"}]));
    assert_eq!(said["albums"], json!([{"name": "Al", "artist": "Ar", "plays": 4, "url": ""}]));
    assert_eq!(said["tracks"].as_array().unwrap().len(), 1);
    assert_eq!(said["recent"][0]["playing"], true);
    assert_eq!((said["recent"][1]["at"].as_i64(), said["recent"][1]["album"].as_str()), (Some(1_700_000_000), Some("Al")));
    let asked = service.heard();
    assert_eq!((asked["HTTP"].as_str(), asked["user"].as_str()), ("GET", "Listener"));
    assert!(!asked.contains_key("sk") && !asked.contains_key("api_sig"));
    for _ in 0..4 {
        service.heard();
    }
    // asked again at once, it is not asked of Last.fm again
    assert_eq!(runs(lastfm.stats("7day", false)).unwrap(), said);
    // recent plays may be hidden from everyone
    service.heard();
    assert!(service.quiet());
    service.will(200, json!({"user": {"name": "Listener", "playcount": "1"}}));
    for _ in 0..3 {
        service.will(200, lists.clone());
    }
    service.will(400, failed(17));
    let said = runs(lastfm.stats("overall", false)).unwrap();
    assert_eq!((said["recentHidden"].as_bool(), said["plays"].as_i64()), (Some(true), Some(1)));
}
