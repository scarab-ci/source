#!/bin/sh
# The clone library's entrypoint (ADR-0076 §9, `lib:scarab-ci::source::clone`):
# SHA-pinned git clone into the workspace, credential-free .git/config (token
# via GIT_ASKPASS from tmpfs), opt-in submodules/LFS, and the config-scrub
# guard before handing the tree to the CAS snapshot.
#
# Credential scope: the token is offered only for SCARAB_CLONE_URL's own
# repository over https (see scarab-askpass). Submodules are fetched with no
# credential, so a private submodule fails with SubmoduleUnavailable. LFS
# objects come from the cloned repository's own LFS endpoint; an `lfs.url` in
# the repository's `.lfsconfig` is overridden.
#
# Env contract (set by clone.yaml from the Run's `event` values and the
# library's inputs):
#   SCARAB_CLONE_URL         credential-free https clone URL      (required;
#                            a non-https URL is cloned without the token)
#   SCARAB_CLONE_SHA         the pinned commit, 4-64 lower-case hex (required)
#   SCARAB_CLONE_DEPTH       "1" (default), a number of commits, or "full"
#   SCARAB_CLONE_SUBMODULES  "true" to fetch submodules recursively
#   SCARAB_CLONE_LFS         "true" to pull LFS objects
#   SCARAB_CLONE_TOKEN_FILE  token path (default /scarab/secrets/forge-token,
#                            where `forge_token` mounts it; absent/empty =
#                            anonymous public clone)
#   SCARAB_CLONE_USERNAME_FILE  username path (default
#                            /scarab/secrets/forge-username; absent = x-access-token)
#   SCARAB_WORKSPACE         target dir (default /workspace)
#   SCARAB_CLONE_RETRY_WAITS seconds to wait before each new try of a fetch
#                            that did not reach the forge (default "2 5 10");
#                            clone.yaml does not set it, the tests do
#
# Exit codes, besides 0. To Scarab each is the step's own failure: it runs the
# step again only when a `retry:` or a person says so.
#   2   an input is malformed
#   86  SourceUnavailable: the forge answered and does not have the commit
#   87  SubmoduleUnavailable
#   88  LfsUnavailable
#   89  SourceUnreachable: no try reached the forge or ended its fetch; or
#       SourceAccessRefused: it refused the login, or shows no such repository.
#       Neither says anything about the commit.
set -eu

: "${SCARAB_CLONE_URL:?SCARAB_CLONE_URL is required (a credential-free https URL)}"
: "${SCARAB_CLONE_SHA:?SCARAB_CLONE_SHA is required (the pinned commit of the Run)}"
# The SHA is passed to git as an argument, where a value starting with `-`
# is read as an option (`--upload-pack=<program>` runs the program). The
# server checks its shape before the launch; check it again here, before any
# git command, so the image is safe on its own.
case "$SCARAB_CLONE_SHA" in
  *[!0-9a-f]*)
    echo "scarab-clone: SCARAB_CLONE_SHA is not a lower-case hex commit SHA" >&2
    exit 2
    ;;
esac
if [ "${#SCARAB_CLONE_SHA}" -lt 4 ] || [ "${#SCARAB_CLONE_SHA}" -gt 64 ]; then
  echo "scarab-clone: SCARAB_CLONE_SHA is not 4 to 64 hex digits long" >&2
  exit 2
fi
dest="${SCARAB_WORKSPACE:-/workspace}"
depth="${SCARAB_CLONE_DEPTH:-1}"
refuse_depth() {
  echo "scarab-clone: SCARAB_CLONE_DEPTH must be \"full\" or a number from 1, got \"$depth\"" >&2
  exit 2
}
case "$depth" in
  full) ;;
  *[!0-9]*) refuse_depth ;;
  *[1-9]*) ;;
  *) refuse_depth ;; # nothing but zeros
esac
export SCARAB_CLONE_TOKEN_FILE="${SCARAB_CLONE_TOKEN_FILE:-/scarab/secrets/forge-token}"
export SCARAB_CLONE_USERNAME_FILE="${SCARAB_CLONE_USERNAME_FILE:-/scarab/secrets/forge-username}"

export GIT_ASKPASS=/usr/local/bin/scarab-askpass
export GIT_TERMINAL_PROMPT=0

# The workspace volume is group-owned (Pod fsGroup), not uid-owned — inside
# this single-purpose container git's dubious-ownership guard is noise, and it
# must also cover submodule paths.
git config --global --add safe.directory '*'
# Put the repository path in git's credential prompts, so scarab-askpass can
# check it (without this git names only the host, and the helper refuses).
# git-lfs reads the same setting.
git config --global credential.useHttpPath true

# Print a message without the token, a login in a URL, or control characters
# other than newline and tab. git leaves the first two out of what it writes
# itself, but it repeats what the forge answered.
show() {
  printf '%s\n' "$1" | LC_ALL=C tr -d '\000-\010\013-\037\177' | LC_ALL=C awk '
    BEGIN { while ((getline line < ENVIRON["SCARAB_CLONE_TOKEN_FILE"]) > 0) if (line != "") token[line] }
    {
      for (t in token)
        while ((i = index($0, t)) > 0) $0 = substr($0, 1, i - 1) "[token]" substr($0, i + length(t))
      gsub("://[^/ ]*@", "://")
      print
    }' >&2
}

case "$SCARAB_CLONE_URL" in
  https://*) ;;
  *)
    if [ -s "$SCARAB_CLONE_TOKEN_FILE" ]; then
      show "scarab-clone: $SCARAB_CLONE_URL is not https; cloning without the token"
    fi
    ;;
esac

mkdir -p "$dest"
cd "$dest"
git init -q .
# The persisted remote URL is credential-free BY CONSTRUCTION (ADR-0045):
# auth happens only through the askpass helper, never the URL or argv.
git remote add origin "$SCARAB_CLONE_URL"

# `git fetch` with these arguments. Returns 1 when the forge answered that it
# does not have the pinned commit. Exits 89 when it refused access, and when no
# try reached it.
fetch() {
  tries=1
  for wait in ${SCARAB_CLONE_RETRY_WAITS:-2 5 10} last; do
    # LC_ALL=C: the cases below read git's English messages.
    if message=$(LC_ALL=C git fetch -q "$@" 2>&1); then
      if [ -n "$message" ]; then show "$message"; fi
      return 0
    fi
    show "$message"
    # A fetch that broke off leaves the part of the pack it got, which would
    # go into the workspace snapshot.
    rm -f .git/objects/pack/tmp_*
    # Only git's own lines decide. A `remote:` line is text from the forge, or
    # from a proxy in front of it.
    case "$(printf '%s\n' "$message" | LC_ALL=C sed '/^remote:/d')" in
      # The second is the answer to a SHA that is not the whole one. The third
      # is git's, about a forge that gives out only what its refs lead to.
      *"not our ref $SCARAB_CLONE_SHA"* | *"couldn't find remote ref $SCARAB_CLONE_SHA"* | \
      *"not allow request for unadvertised object $SCARAB_CLONE_SHA"*)
        return 1
        ;;
      *"Authentication failed"* | *"could not read Username"* | *"could not read Password"* | \
      *"returned error: 401"* | *"returned error: 403"* | *"' not found"* | \
      *"does not appear to be a git repository"*)
        show "SourceAccessRefused: the forge does not give access to $SCARAB_CLONE_URL"
        echo "  It refused the login, or has no repository there that this login can read; git's" >&2
        echo "  message is above. Check the forge connection's credential and the repository's name." >&2
        exit 89
        ;;
    esac
    if [ "$wait" != last ]; then
      echo "scarab-clone: fetch failed (try $tries); trying again in ${wait}s" >&2
      sleep "$wait"
      tries=$((tries + 1))
    fi
  done
  show "SourceUnreachable: could not fetch from $SCARAB_CLONE_URL (tries: $tries)"
  echo "  Git's message is above: the forge was not reached, or the fetch broke off. The commit" >&2
  echo "  $SCARAB_CLONE_SHA may still be there. Retry the step once the forge answers." >&2
  exit 89
}

have_commit() { git cat-file -e "$SCARAB_CLONE_SHA^{commit}" 2>/dev/null; }

if [ "$depth" = "full" ]; then
  # Complete history and all refs (the forensic / git-describe case), then the
  # pinned SHA by itself when no ref leads to it (a PR merge ref, for example).
  fetch origin '+refs/heads/*:refs/remotes/origin/*' '+refs/tags/*:refs/tags/*' || true
  have_commit || fetch origin -- "$SCARAB_CLONE_SHA" || true
else
  fetch --depth "$depth" origin -- "$SCARAB_CLONE_SHA" || true
fi

if ! have_commit; then
  # A vanished pinned SHA is TERMINAL (ADR-0045): it will not come back, and
  # it signals an upstream integrity anomaly (history rewritten / ref
  # deleted), not routine churn. Fail fast and loud — never a retry loop.
  echo "SourceUnavailable: the pinned commit $SCARAB_CLONE_SHA no longer exists on the forge" >&2
  echo "  (history rewritten or ref deleted upstream — this run cannot rebuild its source)" >&2
  exit 86
fi

git checkout -q "$SCARAB_CLONE_SHA"

if [ "${SCARAB_CLONE_SUBMODULES:-false}" = "true" ]; then
  # Submodule URLs come from the checked-out .gitmodules, which the commit
  # being built controls (a fork pull request included). They are fetched
  # with no askpass helper, so no credential: an empty GIT_ASKPASS turns git's
  # helper lookup off, and GIT_TERMINAL_PROMPT=0 stops it asking anywhere else.
  if ! GIT_ASKPASS= git submodule update --init --recursive -q; then
    # DOCUMENTED LIMITATION (ADR-0045): the clone credential covers only the
    # run's repository, so private submodules are not supported.
    echo "SubmoduleUnavailable: recursive submodule checkout failed for $SCARAB_CLONE_URL" >&2
    echo "  Submodules are fetched without the run's clone credential, so a private" >&2
    echo "  submodule cannot be fetched. Make the submodule public or vendor it." >&2
    exit 87
  fi
fi
if [ "${SCARAB_CLONE_LFS:-false}" = "true" ]; then
  git lfs install --local >/dev/null
  # Pin the LFS endpoint to the cloned repository's own. `.lfsconfig` is
  # content of the commit being built, and git-lfs answers an endpoint on the
  # clone URL's host with the git remote's credential, so an `lfs.url`
  # naming another repository there would receive the token. Command-line
  # config overrides `.lfsconfig`.
  lfs_repo=$SCARAB_CLONE_URL
  while [ "${lfs_repo%/}" != "$lfs_repo" ]; do lfs_repo=${lfs_repo%/}; done
  lfs_url="${lfs_repo%.git}.git/info/lfs"
  # NB: `git lfs pull` has no -q flag; quiet it via stdout redirect.
  if ! git -c lfs.url="$lfs_url" lfs pull >/dev/null; then
    echo "LfsUnavailable: git-lfs pull failed for $SCARAB_CLONE_URL" >&2
    echo "  (LFS objects unreachable or not covered by the clone credential)" >&2
    exit 88
  fi
fi

# Pre-snapshot guard: refuse to expose a workspace whose .git carries any
# credential (the snapshot includes .git — ADR-0045).
scarab-config-scrub "$dest"

echo "scarab-clone: $SCARAB_CLONE_SHA ready at $dest (depth=$depth)"
