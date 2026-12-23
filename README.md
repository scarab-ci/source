# source

Libraries for [Scarab](https://github.com/thulasi-ram/scarab-ci) that fetch a
Run's source.

| Library | Invoke | What it does |
|---|---|---|
| [`clone.yaml`](clone.yaml) | `lib:scarab-ci::source::clone` | checks out the Run's repository at the commit the Run is pinned to, with the forge token Scarab mounts as a file |

Usage: [Libraries](https://thulasi-ram.github.io/scarab-ci/usage/libraries/).

## Install

An org admin installs a library from its git source at a full commit, such as
`github.com/scarab-ci/source//clone.yaml@<commit>`, and trusts that source
before its Step receives a forge token. Library trust is per source.

## The clone image

`clone/` is the image `clone.yaml` runs: git, git-lfs, the askpass helper that
reads the token from the mounted file, and the guard that checks `.git/config`
holds no credential. Each push to `main` publishes `ghcr.io/scarab-ci/clone`
for linux/amd64 and linux/arm64, tagged `sha-<commit>` and `edge`.

`clone.yaml` pins the image by digest. A commit cannot pin the image built from
it, so a change to `clone/` lands first, and then a second commit pins the
published build:

```sh
scripts/pin-clone-image.sh sha-<commit>
```

## When a checkout fails

The end of the Step's log names the reason, below git's own message.

| Exit code | The log says | What it means |
|---|---|---|
| 86 | `SourceUnavailable` | the forge answered and does not have the pinned commit |
| 87 | `SubmoduleUnavailable` | a submodule could not be fetched; the forge token is not used for submodules |
| 88 | `LfsUnavailable` | Git LFS objects could not be fetched |
| 89 | `SourceUnreachable` | no fetch succeeded: DNS, the network or the forge. Tried four times, 2, 5 and 10 seconds apart |
| 89 | `SourceAccessRefused` | the forge refused the login, or shows no such repository to it. Tried once |

Scarab does not run the Step again by itself for any of them. After an 89 the
commit may still be there: Retry the Step once the cause is gone.

## Develop

```sh
cargo test
cargo clippy --all-targets -- -D warnings
docker build -t clone clone
```

The tests run the image's scripts with the host's `sh` and `git`. They need no
container and make no network calls.
