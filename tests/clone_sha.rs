//! The clone image's pinned commit (`clone/scarab-clone.sh`).
//!
//! The script passes `SCARAB_CLONE_SHA` to `git fetch` as an argument. git
//! reads an argument that starts with `-` as an option, and
//! `--upload-pack=<program>` makes it run that program. The SHA comes from
//! the forge, and the server checks its shape before the launch; the script
//! checks it again, before any git command, so the image is safe on its own
//! (red team 2026-10-30).
//!
//! These tests run the real script with the real `git` against a local
//! repository over `file://`. No container, no cluster.

mod support;

use support::{head_of, Fixture};

/// A SHA that is not hex never reaches git: the script exits non-zero before
/// it creates the workspace, and the program an `--upload-pack=` names does
/// not run. The control clones a real commit, so a script that fails for
/// another reason (a shell that cannot parse it) cannot pass this test.
#[test]
fn a_clone_sha_that_is_not_hex_never_reaches_git() {
    let fx = Fixture::new();

    for depth in ["1", "3", "full"] {
        let out = fx.clone(&fx.sha, depth);
        assert!(
            out.status.success(),
            "the control clone (depth {depth}) failed: {}",
            String::from_utf8_lossy(&out.stderr)
        );
        assert_eq!(head_of(&fx.workspace()), fx.sha, "depth {depth}");
    }

    let marker = fx.marker();
    let upload_pack = format!("--upload-pack=touch '{}';git-upload-pack", marker.display());
    for depth in ["1", "3", "full"] {
        for sha in [
            upload_pack.as_str(),
            "-c core.sshCommand=id",
            "main; id",
            "HEAD",
            "CAFE1234",
            "",
        ] {
            let out = fx.clone(sha, depth);
            assert!(
                !out.status.success(),
                "the clone SHA {sha:?} (depth {depth}) was accepted"
            );
            assert!(
                !marker.exists(),
                "git ran the program in the clone SHA {sha:?} (depth {depth})"
            );
            assert!(
                !fx.workspace().join(".git").exists(),
                "git ran before the clone SHA {sha:?} was checked (depth {depth})"
            );
        }
    }
}
