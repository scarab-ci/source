//! What `clone/scarab-clone.sh` says and does when it cannot fetch.
//!
//! It used to call every failed fetch a vanished commit (exit 86), a DNS
//! failure included, and to try once. A vanished commit does not come back; a
//! network failure does. Exit 86 is for a forge that answered and does not
//! have the commit; 89 is for one that was not reached or refused access.
//!
//! The tests run the real script with the real `git` against a local
//! repository, over `file://` or from a listener on 127.0.0.1. The listener
//! serves the repository's files (git's "dumb" HTTP protocol), which git reads
//! only with `depth: full`.

mod support;

use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::path::Path;
use std::process::{Command, Output};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use support::{head_of, Fixture};

/// A commit no repository here has.
const GONE: &str = "0000000000000000000000000000000000000001";

/// `(status, extra headers, body)`.
type Answer = (&'static str, &'static str, Vec<u8>);

/// A forge on 127.0.0.1. `answer` gets the number of requests before this one
/// and the path below the repository; `None` serves the repository's file.
struct Forge {
    url: String,
    paths: Arc<Mutex<Vec<String>>>,
}

impl Forge {
    fn new(fx: &Fixture, answer: fn(usize, &str) -> Option<Answer>) -> Self {
        let git_dir = fx.src().join(".git");
        let status = Command::new("git")
            .arg("update-server-info")
            .current_dir(fx.src())
            .status()
            .unwrap();
        assert!(status.success());
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let paths: Arc<Mutex<Vec<String>>> = Arc::default();
        let log = paths.clone();
        std::thread::spawn(move || {
            for conn in listener.incoming().flatten() {
                serve(conn, &git_dir, &log, answer);
            }
        });
        Forge {
            url: format!("http://127.0.0.1:{port}/acme/web.git"),
            paths,
        }
    }

    /// How often a fetch started: each asks for `info/refs` first.
    fn fetches(&self) -> usize {
        let paths = self.paths.lock().unwrap();
        paths.iter().filter(|p| *p == "info/refs").count()
    }
}

fn serve(
    mut conn: TcpStream,
    git_dir: &Path,
    log: &Mutex<Vec<String>>,
    answer: fn(usize, &str) -> Option<Answer>,
) {
    conn.set_read_timeout(Some(Duration::from_secs(5))).ok();
    let mut buf = Vec::new();
    let mut chunk = [0u8; 4096];
    while !buf.windows(4).any(|w| w == b"\r\n\r\n") {
        match conn.read(&mut chunk) {
            Ok(0) | Err(_) => return,
            Ok(n) => buf.extend_from_slice(&chunk[..n]),
        }
    }
    let head = String::from_utf8_lossy(&buf).to_string();
    let target = head.split_whitespace().nth(1).unwrap_or_default();
    let path = target.split('?').next().unwrap();
    let path = path.trim_start_matches("/acme/web.git/").to_string();
    let before = {
        let mut log = log.lock().unwrap();
        log.push(path.clone());
        log.len() - 1
    };
    let (status, headers, body) =
        answer(before, &path).unwrap_or_else(|| match std::fs::read(git_dir.join(&path)) {
            Ok(body) => ("200 OK", "", body),
            Err(_) => ("404 Not Found", "", Vec::new()),
        });
    let _ = write!(
        conn,
        "HTTP/1.1 {status}\r\n{headers}Content-Length: {}\r\nConnection: close\r\n\r\n",
        body.len()
    );
    let _ = conn.write_all(&body);
}

fn stderr(out: &Output) -> String {
    String::from_utf8_lossy(&out.stderr).to_string()
}

/// A port of this machine nothing listens on.
fn closed_port() -> u16 {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    listener.local_addr().unwrap().port()
}

fn busy() -> Option<Answer> {
    Some(("503 Service Unavailable", "", Vec::new()))
}

/// The forge answered and does not have the commit: exit 86, after one try.
/// `0123456` is a SHA that is not the whole one, which git asks for by name.
#[test]
fn a_commit_the_forge_does_not_have_is_source_unavailable_at_once() {
    let fx = Fixture::new();
    for depth in ["1", "full"] {
        for sha in [GONE, "0123456"] {
            let out = fx.clone(sha, depth);
            let said = stderr(&out);
            assert_eq!(out.status.code(), Some(86), "depth {depth}: {said}");
            assert!(
                said.contains(&format!("SourceUnavailable: the pinned commit {sha}")),
                "depth {depth}: {said}"
            );
            assert!(!said.contains("trying again"), "depth {depth}: {said}");
        }
    }
}

/// Nothing answers at the forge's address: exit 89 after every try, git's own
/// message in the log, and no word that the commit is gone.
#[test]
fn a_forge_that_is_not_reached_does_not_make_the_commit_gone() {
    let fx = Fixture::new();
    let url = format!("http://127.0.0.1:{}/acme/web.git", closed_port());
    for depth in ["1", "full"] {
        let out = fx.clone_from(&url, &fx.sha, depth);
        let said = stderr(&out);
        assert_eq!(out.status.code(), Some(89), "depth {depth}: {said}");
        assert!(said.contains("SourceUnreachable"), "depth {depth}: {said}");
        assert!(said.contains("(tries: 4)"), "depth {depth}: {said}");
        assert!(said.contains("Failed to connect"), "depth {depth}: {said}");
        assert!(!said.contains("SourceUnavailable"), "depth {depth}: {said}");
    }
}

/// Two failed tries and then an answer: the clone succeeds.
#[test]
fn a_fetch_is_tried_again_until_the_forge_answers() {
    let fx = Fixture::new();
    let forge = Forge::new(&fx, |before, _| if before < 2 { busy() } else { None });
    let out = fx.clone_from(&forge.url, &fx.sha, "full");
    assert!(out.status.success(), "{}", stderr(&out));
    assert_eq!(head_of(&fx.workspace()), fx.sha);
    assert_eq!(forge.fetches(), 3);
}

/// With `depth: full` the pinned commit is fetched by itself when no ref leads
/// to it. That second fetch failing for the network is exit 89 too, with its
/// message; it used to be hidden and read as a vanished commit.
#[test]
fn the_second_fetch_of_a_full_clone_reports_its_own_failure() {
    let fx = Fixture::new();
    let forge = Forge::new(&fx, |before, path| {
        if before > 0 && path == "info/refs" {
            busy()
        } else {
            None
        }
    });
    let out = fx.clone_from(&forge.url, GONE, "full");
    let said = stderr(&out);
    assert_eq!(out.status.code(), Some(89), "{said}");
    assert!(said.contains("SourceUnreachable"), "{said}");
    assert!(said.contains("503"), "{said}");
    assert_eq!(forge.fetches(), 1 + 4);
}

/// A refused login, and a repository the forge says it does not have: exit 89
/// in their own words, after one try. What the forge answered is in the log
/// without the token and without a login in a URL.
#[test]
fn refused_access_is_not_tried_again_and_shows_no_credential() {
    let fx = Fixture::new();
    let refused: [fn(usize, &str) -> Option<Answer>; 2] = [
        |_, _| {
            Some((
                "401 Unauthorized",
                "WWW-Authenticate: Basic realm=\"forge\"\r\n",
                Vec::new(),
            ))
        },
        |_, _| {
            Some((
                "404 Not Found",
                "Content-Type: text/plain\r\n",
                b"nothing for TOKEN at https://bot:s3cret@forge.example/x\n".to_vec(),
            ))
        },
    ];
    for (answer, git_says) in refused.into_iter().zip(["fatal: ", "remote: nothing for "]) {
        let forge = Forge::new(&fx, answer);
        let url = forge.url.replace("http://", "http://bot:s3cret@");
        let out = fx.clone_from(&url, &fx.sha, "full");
        let said = stderr(&out);
        assert_eq!(out.status.code(), Some(89), "{said}");
        assert!(said.contains("SourceAccessRefused"), "{said}");
        assert!(!said.contains("SourceUnavailable"), "{said}");
        assert!(!said.contains("trying again"), "{said}");
        assert!(said.contains(git_says), "{said}");
        for credential in ["TOKEN", "s3cret"] {
            assert!(!said.contains(credential), "{credential} is in: {said}");
        }
    }
}
