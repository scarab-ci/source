//! A repository to clone and the clone script to clone it with, for the tests
//! that run `clone/scarab-clone.sh`.

#![allow(dead_code)] // each test file uses a part

use std::path::{Path, PathBuf};
use std::process::{Command, Output};

const SCRIPT: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/clone/scarab-clone.sh");
const SCRUB: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/clone/scarab-config-scrub");

/// A source repository with one commit, and a place to clone it.
pub struct Fixture {
    dir: tempfile::TempDir,
    pub sha: String,
}

impl Fixture {
    pub fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let src = dir.path().join("src");
        std::fs::create_dir_all(&src).unwrap();
        let git = |args: &[&str]| {
            let out = Command::new("git")
                .args(args)
                .current_dir(&src)
                .env("GIT_CONFIG_NOSYSTEM", "1")
                .env("HOME", dir.path())
                .output()
                .unwrap();
            assert!(out.status.success(), "git {args:?}: {out:?}");
            String::from_utf8(out.stdout).unwrap().trim().to_string()
        };
        git(&["init", "-q"]);
        std::fs::write(src.join("README"), "hello\n").unwrap();
        git(&["add", "README"]);
        git(&[
            "-c",
            "user.name=t",
            "-c",
            "user.email=t@example.com",
            "commit",
            "-q",
            "-m",
            "first",
        ]);
        let sha = git(&["rev-parse", "HEAD"]);

        // The image puts its helpers on PATH; run them from the source tree.
        let bin = dir.path().join("bin");
        std::fs::create_dir_all(&bin).unwrap();
        let scrub = bin.join("scarab-config-scrub");
        std::fs::write(&scrub, format!("#!/bin/sh\nexec sh '{SCRUB}' \"$@\"\n")).unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&scrub, std::fs::Permissions::from_mode(0o755)).unwrap();
        }
        // The token and username files `forge_token` mounts (ADR-0076 §9).
        std::fs::write(dir.path().join("forge-token"), "TOKEN").unwrap();
        std::fs::write(dir.path().join("forge-username"), "scarab-bot").unwrap();
        Fixture { dir, sha }
    }

    pub fn workspace(&self) -> PathBuf {
        self.dir.path().join("ws")
    }

    pub fn marker(&self) -> PathBuf {
        self.dir.path().join("pwned")
    }

    /// The source repository.
    pub fn src(&self) -> PathBuf {
        self.dir.path().join("src")
    }

    /// Settings for every git the script runs, the one that serves a
    /// `file://` repository included.
    pub fn git_config(&self, text: &str) {
        let dir = self.dir.path().join("xdg/git");
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("config"), text).unwrap();
    }

    /// Run the clone script for `sha` into a fresh workspace.
    pub fn clone(&self, sha: &str, depth: &str) -> Output {
        self.clone_from(&format!("file://{}", self.src().display()), sha, depth)
    }

    /// The same, from `url`. A fetch that does not reach the forge is tried
    /// four times with no wait between.
    pub fn clone_from(&self, url: &str, sha: &str, depth: &str) -> Output {
        let ws = self.workspace();
        let _ = std::fs::remove_dir_all(&ws);
        let home = self.dir.path().join("home");
        let _ = std::fs::remove_dir_all(&home);
        std::fs::create_dir_all(&home).unwrap();
        let path = format!(
            "{}:{}",
            self.dir.path().join("bin").display(),
            std::env::var("PATH").unwrap_or_default()
        );
        Command::new("sh")
            .arg(SCRIPT)
            .env_clear()
            .env("PATH", path)
            .env("HOME", &home)
            .env("XDG_CONFIG_HOME", self.dir.path().join("xdg"))
            .env("GIT_CONFIG_NOSYSTEM", "1")
            .env("SCARAB_CLONE_URL", url)
            .env("SCARAB_CLONE_RETRY_WAITS", "0 0 0")
            .env("SCARAB_CLONE_SHA", sha)
            .env("SCARAB_CLONE_DEPTH", depth)
            .env(
                "SCARAB_CLONE_TOKEN_FILE",
                self.dir.path().join("forge-token"),
            )
            .env(
                "SCARAB_CLONE_USERNAME_FILE",
                self.dir.path().join("forge-username"),
            )
            .env("SCARAB_WORKSPACE", &ws)
            .output()
            .unwrap()
    }
}

pub fn head_of(ws: &Path) -> String {
    let out = Command::new("git")
        .args(["rev-parse", "HEAD"])
        .current_dir(ws)
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .env("GIT_CEILING_DIRECTORIES", ws.parent().unwrap())
        .output()
        .unwrap();
    String::from_utf8(out.stdout).unwrap().trim().to_string()
}
