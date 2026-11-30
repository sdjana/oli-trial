#!/usr/bin/env bash
# gh-fetch-release.sh <owner/repo> <tag> <env file> <out dir>
# Downloads a published release and verifies it with the kit's own key before anything uses it:
#   tag pattern (before any gh call) -> release is not a draft and has exactly manifest.json, SHA256SUMS,
#   SHA256SUMS.sig and one .zip -> download into a fresh private dir -> verify-release.sh (signature, checksums,
#   customer) into <out dir> -> deploy-class-guard.sh -> gh-package-gate.sh -> the tag names the manifest's
#   versions. The key and KIT_VERSION come from this kit (the parent of this script's directory), never from
#   the download. stdout: verify-release.sh's line, then ZIP_SHA256=<hex> as the last line.
# The download dir is removed on every exit; <out dir> is emptied when a check after verification refuses.
set -euo pipefail
die() { echo "gh-fetch-release.sh: $*" >&2; exit 1; }

[ $# -eq 4 ] || die "usage: gh-fetch-release.sh <owner/repo> <tag> <env file> <out dir>"
REPO="$1" TAG="$2" ENV_FILE="$3" OUT="$4"
[[ "$TAG" =~ ^dcas-v[0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,6}-p[0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,6}$ ]] \
  || die "the release tag is not a dcas-v<x.y.z>-p<x.y.z> tag"
[[ "$REPO" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,99}/[A-Za-z0-9_.-]{1,100}$ ]] || die "the repository is not owner/name"
[ -n "$OUT" ] || die "the out dir is empty"
[ -f "$ENV_FILE" ] || die "environment file not found"

HERE="$(cd "$(dirname "$0")" && pwd)"
KIT="$(cd "$HERE/.." && pwd)"
KEY="$KIT/keys/oli-release-dcas.pub"
KITV="$KIT/KIT_VERSION"
[ -f "$KEY" ] || die "the kit has no keys/oli-release-dcas.pub"
[ -f "$KITV" ] || die "the kit has no KIT_VERSION"
command -v gh >/dev/null 2>&1 || die "gh is required"
command -v jq >/dev/null 2>&1 || die "jq is required"

CUSTOMER="$(bash "$HERE/env-value.sh" CUSTOMER "$ENV_FILE")" || die "CUSTOMER could not be read from the environment file"
[ -n "$CUSTOMER" ] || die "CUSTOMER is missing from the environment file"

umask 077
DL="$(mktemp -d)" || die "cannot create a download dir"
VERIFIED=0
cleanup() {
  rm -rf "$DL"
  # refused after verification: do not leave a refused release in <out dir> (verify-release.sh
  # only succeeds into an empty or new dir, so everything in it is ours)
  if [ "$VERIFIED" -eq 1 ] && [ -d "$OUT" ]; then find "$OUT" -mindepth 1 -delete 2>/dev/null || true; fi
}
trap cleanup EXIT

# --- the release as published: not a draft, exactly the four assets ---
VIEW="$(gh release view "$TAG" --repo "$REPO" --json isDraft,assets 2>/dev/null)" \
  || die "the release could not be read (missing, or no access)"
printf '%s' "$VIEW" | jq -e '.isDraft == false' >/dev/null 2>&1 || die "the release is a draft (or its draft state is unknown)"
printf '%s' "$VIEW" | jq -e '
  (.assets | type == "array" and length == 4)
  and ([.assets[] | .name | strings] as $n
       | ($n | length) == 4
       and ($n | unique | length) == 4
       and ($n | map(select(. == "manifest.json" or . == "SHA256SUMS" or . == "SHA256SUMS.sig")) | length) == 3
       and ($n | map(select(test("^[A-Za-z0-9][A-Za-z0-9._+-]*\\.zip$"))) | length) == 1)' >/dev/null 2>&1 \
  || die "the release must have exactly 4 assets: manifest.json, SHA256SUMS, SHA256SUMS.sig and one .zip"

# --- download and verify (verify-release.sh works on private copies and checks the dir holds exactly 4 files) ---
mkdir "$DL/assets"
gh release download "$TAG" --repo "$REPO" --dir "$DL/assets" >&2 || die "the release assets could not be downloaded"
VLINE="$(bash "$HERE/verify-release.sh" "$DL/assets" --key "$KEY" --customer "$CUSTOMER" --out "$OUT")" \
  || die "the release failed verification"
VERIFIED=1
[[ "$VLINE" =~ \ sha256=([0-9a-f]{64})\  ]] || die "unexpected verify output"
ZIPSHA="${BASH_REMATCH[1]}"
M="$OUT/manifest.json"

# their output goes to stderr: under GITHUB_ACTIONS=true the guard prints its ::error:: reason on stdout, and
# this script's stdout is captured by the workflow (and discarded when it fails)
bash "$HERE/deploy-class-guard.sh" "$ENV_FILE" "$M" - >&2 || die "the deploy-class guard refused the release"
bash "$HERE/gh-package-gate.sh" "$M" "$KITV" >&2 || die "the package gate refused the release"
WANT="$(jq -r '"dcas-v" + (.customerVersion | strings) + "-p" + (.platformVersion | strings)' "$M" 2>/dev/null)" \
  || die "the manifest has no customerVersion/platformVersion"
[ "$WANT" = "$TAG" ] || die "the release tag does not match the manifest's customerVersion and platformVersion"
jq -e --arg s "$ZIPSHA" '.zipSha256 == $s' "$M" >/dev/null 2>&1 || die "the manifest zipSha256 does not match the verified zip"

VERIFIED=0
printf '%s\n' "$VLINE"
printf 'ZIP_SHA256=%s\n' "$ZIPSHA"
