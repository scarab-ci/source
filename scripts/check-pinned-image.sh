#!/usr/bin/env bash
# Is clone.yaml ready to release? Checks the image it pins:
#   - main built it, from the commit its tag names, and signed it;
#   - clone/ has not changed since that commit;
#   - it has no critical CVE with a fix, and its base is not past its end of
#     life.
# The last line printed is the image. image.yml runs this on a `v*` tag, and
# gives the image the version tags when it passes. Run it before you tag.
set -euo pipefail
cd "$(dirname "$0")/.."

lib=clone.yaml
repo=ghcr.io/scarab-ci/clone
workflow=https://github.com/scarab-ci/source/.github/workflows/image.yml

pin=$(sed -nE "s#^ +image: ($repo[:@][^ ]*)\$#\1#p" "$lib")
if [[ ! "$pin" =~ ^$repo:sha-([0-9a-f]{40})@(sha256:[0-9a-f]{64})$ ]]; then
  echo "error: $lib must pin one $repo:sha-<commit>@sha256:<digest>, found '$pin' (scripts/pin-clone-image.sh)" >&2
  exit 1
fi
commit=${BASH_REMATCH[1]} digest=${BASH_REMATCH[2]}

if ! git cat-file -e "$commit^{commit}" 2>/dev/null; then
  echo "error: $lib pins a build of $commit, which is not in this clone" >&2
  exit 1
fi
if ! git diff --quiet "$commit" -- clone; then
  echo "error: clone/ changed after the build $lib pins ($commit); pin a newer one (scripts/pin-clone-image.sh)" >&2
  git diff --stat "$commit" -- clone >&2
  exit 1
fi

cosign="$(scripts/sec/tools.sh cosign | tail -1)/cosign"
if ! "$cosign" verify "$repo@$digest" \
    --certificate-identity "$workflow@refs/heads/main" \
    --certificate-github-workflow-sha "$commit" \
    --certificate-oidc-issuer https://token.actions.githubusercontent.com > /dev/null; then
  echo "error: image.yml on main did not sign $repo@$digest at $commit; pin a signed build (scripts/pin-clone-image.sh)" >&2
  exit 1
fi
echo "signed by image.yml on main, at $commit"

scripts/sec/image_scan.sh "$repo@$digest"
echo "$repo@$digest"
