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

Wait for main's `image` run of that commit: the script refuses a build that is not
signed, and a commit that is no longer in main's history.

## Verify a release

Each release's `clone.yaml` pins its image by digest, and main built and signed that
image with [cosign](https://docs.sigstore.dev/cosign/). The checks below show
which workflow built it, from which commit, and what is in it. They do not say
that it has no bugs.

Releases up to `v0.1.1` pin an image with no signature, and the checks fail on
it.

There is no public key to fetch. The signature's certificate names the workflow
file and the branch it ran on, and GitHub vouches for both:

| | |
|---|---|
| Identity | `https://github.com/scarab-ci/source/.github/workflows/image.yml@refs/heads/main` |
| Issuer | `https://token.actions.githubusercontent.com` |

The identity names main for a release too, because the image is built before
the commit that pins it. The image has no version tag after `0.1.1`, and its
`latest` is that old: use the digest `clone.yaml` names.

`clone.yaml` names the image as `clone:sha-<commit>@sha256:<digest>`. Take both from the file you
install, and use cosign 3.1.7 or later:

```sh
COMMIT=...              # the 40 characters after sha-
DIGEST=sha256:...

cosign verify "ghcr.io/scarab-ci/clone@$DIGEST" \
  --certificate-identity https://github.com/scarab-ci/source/.github/workflows/image.yml@refs/heads/main \
  --certificate-github-workflow-sha "$COMMIT" \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

The build provenance and the SBOMs, one for each platform, need the
[GitHub CLI](https://cli.github.com/), signed in:

```sh
gh attestation verify "oci://ghcr.io/scarab-ci/clone@$DIGEST" \
  --repo scarab-ci/source \
  --cert-identity https://github.com/scarab-ci/source/.github/workflows/image.yml@refs/heads/main
```

Add `--predicate-type https://cyclonedx.org/bom` to check the SBOMs instead, and
`--format json` to get their text.

The image is scanned for known CVEs when a release is tagged, and the newest
release's every Monday (`.github/workflows/image-scan.yml`).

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

### Release

1. If `clone/` changed, pin its published build first ("The clone image", above).
2. On `main`, run `scripts/check-pinned-image.sh`. It checks that main signed the
   image `clone.yaml` pins, that `clone/` has not changed since, and that the
   image has no critical CVE with a fix.
3. Tag `v<version>` on `main`. The tag's `image` run repeats the check.
4. When that run is green, make the GitHub Release. An org installs the file at
   the tag or its commit, whether the run is green or not.
