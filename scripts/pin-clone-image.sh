#!/usr/bin/env bash
# Pin clone.yaml to a published clone image build.
#
#   scripts/pin-clone-image.sh sha-<commit>
#
# clone.yaml pins its image by digest, and a commit cannot pin the image
# built from it: the digest exists only after the build. So a change to
# clone/ is published by image.yml first (on main as `sha-<commit>`), then
# this script writes that build's multi-arch digest into clone.yaml, and the
# tag after that ships it.
# It checks the build (scripts/check-pinned-image.sh) and keeps the old pin when
# that fails. Commit the result.
set -euo pipefail
tag="${1:?usage: scripts/pin-clone-image.sh sha-<commit>}"
[[ "$tag" =~ ^sha-[0-9a-f]{40}$ ]] || { echo "usage: scripts/pin-clone-image.sh sha-<commit>, all 40 characters" >&2; exit 2; }
repo="ghcr.io/scarab-ci/clone"
root="$(cd "$(dirname "$0")/.." && pwd)"
lib="$root/clone.yaml"

digest="$(docker buildx imagetools inspect "$repo:$tag" --format '{{json .Manifest}}' \
  | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["digest"])')"
case "$digest" in
  sha256:????????????????????????????????????????????????????????????????) ;;
  *) echo "error: $repo:$tag has no manifest digest (got '$digest')" >&2; exit 1 ;;
esac

before="$(cat "$lib")"
python3 -I - "$lib" "$repo:$tag@$digest" <<'PY2'
import re, sys
path, image = sys.argv[1], sys.argv[2]
text = open(path).read()
new, n = re.subn(r"(?m)^(\s*image:\s*)ghcr\.io/(?:scarab-ci/clone|thulasi-ram/scarab-clone)\S*$", r"\g<1>" + image, text)
if n != 1:
    sys.exit(f"error: expected one clone image line in {path}, found {n}")
open(path, "w").write(new)
PY2
# Main tags a build sha-<commit> before it signs it, so the tag alone is no proof.
if ! "$root/scripts/check-pinned-image.sh"; then
  printf '%s\n' "$before" > "$lib"
  echo "error: clone.yaml is left as it was" >&2
  exit 1
fi
echo "pinned $lib to $repo:$tag@$digest"
