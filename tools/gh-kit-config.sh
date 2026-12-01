#!/usr/bin/env bash
# gh-kit-config.sh [--root <repo dir>] [--tag <release tag>]
# Reads and validates oli-kit.env, the customer configuration at the root of this repository (default: the parent
# of this script's directory, never the current directory or a download). The file is read as DATA with
# env-value.sh: never sourced, nothing expanded. Keys:
#   CUSTOMER            customer id, lower case (^[a-z][a-z0-9-]{0,31}$); must equal the manifest's customer and
#                       every environment file's CUSTOMER
#   RELEASE_TAG_PREFIX  release tag prefix, e.g. acme-v (^[a-z][a-z0-9-]{0,31}-v$); a release tag is
#                       <prefix><x.y.z>-p<x.y.z>
#   RELEASE_KEY_FILE    the pinned release public key, a .pub file directly under keys/ (no "..", no symlink)
#   FEED_PACKAGE        optional here (D2Sol's publish-release.sh requires it): the ADO Universal Package name
# With --tag, also refuses unless the tag is <RELEASE_TAG_PREFIX><x.y.z>-p<x.y.z> (same numeric limits as ever).
# stdout: CUSTOMER=, RELEASE_TAG_PREFIX=, RELEASE_KEY_FILE=, RELEASE_KEY=<absolute path>, FEED_PACKAGE= lines.
# A refusal names the key or the check, never the value.
set -euo pipefail
die() { echo "gh-kit-config.sh: $*" >&2; exit 1; }

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="" TAG="" HAVE_TAG=0
while [ $# -gt 0 ]; do
  case "$1" in
    --root) [ $# -ge 2 ] || die "--root needs a directory"; ROOT="$2"; shift 2 ;;
    --tag)  [ $# -ge 2 ] || die "--tag needs a value"; TAG="$2"; HAVE_TAG=1; shift 2 ;;
    *) die "usage: gh-kit-config.sh [--root <dir>] [--tag <release tag>]" ;;
  esac
done
[ -n "$ROOT" ] || ROOT="$HERE/.."
ROOT="$(cd "$ROOT" 2>/dev/null && pwd)" || die "root directory not found"

CFG="$ROOT/oli-kit.env"
[ -e "$CFG" ] || die "oli-kit.env not found at the repository root"
{ [ -f "$CFG" ] && [ ! -L "$CFG" ]; } || die "oli-kit.env is not a regular file"

val() { # val <KEY>: the value, or a refusal naming the key
  local v rc=0
  v="$(bash "$HERE/env-value.sh" "$1" "$CFG" 2>/dev/null)" || rc=$?
  [ "$rc" -eq 0 ] || die "$1: could not be read from oli-kit.env"
  printf '%s' "$v"
}

CUSTOMER="$(val CUSTOMER)"
[ -n "$CUSTOMER" ] || die "CUSTOMER is missing from oli-kit.env"
[[ "$CUSTOMER" =~ ^[a-z][a-z0-9-]{0,31}$ ]] || die "CUSTOMER in oli-kit.env is not valid"

PREFIX="$(val RELEASE_TAG_PREFIX)"
[ -n "$PREFIX" ] || die "RELEASE_TAG_PREFIX is missing from oli-kit.env"
[[ "$PREFIX" =~ ^[a-z][a-z0-9-]{0,31}-v$ ]] || die "RELEASE_TAG_PREFIX in oli-kit.env is not valid (lower-case letters, digits and -, ending in -v)"

KEYF="$(val RELEASE_KEY_FILE)"
[ -n "$KEYF" ] || die "RELEASE_KEY_FILE is missing from oli-kit.env"
case "$KEYF" in *..*) die "RELEASE_KEY_FILE in oli-kit.env must not contain .." ;; esac
[[ "$KEYF" =~ ^keys/[A-Za-z0-9][A-Za-z0-9._-]{0,99}\.pub$ ]] || die "RELEASE_KEY_FILE in oli-kit.env must be keys/<name>.pub"
[ ! -L "$ROOT/keys" ] || die "keys/ is a symlink"
[ -e "$ROOT/$KEYF" ] || die "RELEASE_KEY_FILE names a key file that does not exist"
{ [ -f "$ROOT/$KEYF" ] && [ ! -L "$ROOT/$KEYF" ]; } || die "RELEASE_KEY_FILE is not a regular file"

FEED="$(val FEED_PACKAGE)"
if [ -n "$FEED" ]; then
  case "$FEED" in *..*) die "FEED_PACKAGE in oli-kit.env is not valid" ;; esac
  [[ "$FEED" =~ ^[a-z0-9][a-z0-9._-]{0,99}$ ]] || die "FEED_PACKAGE in oli-kit.env is not valid"
fi

if [ "$HAVE_TAG" -eq 1 ]; then
  # literal prefix match, then the fixed version pattern: the prefix never becomes part of a regex
  case "$TAG" in "$PREFIX"*) ;; *) die "the release tag does not start with RELEASE_TAG_PREFIX" ;; esac
  REST="${TAG#"$PREFIX"}"
  [[ "$REST" =~ ^[0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,6}-p[0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,6}$ ]] \
    || die "the release tag is not a <RELEASE_TAG_PREFIX><x.y.z>-p<x.y.z> tag"
fi

printf 'CUSTOMER=%s\nRELEASE_TAG_PREFIX=%s\nRELEASE_KEY_FILE=%s\nRELEASE_KEY=%s\nFEED_PACKAGE=%s\n' \
  "$CUSTOMER" "$PREFIX" "$KEYF" "$ROOT/$KEYF" "$FEED"
