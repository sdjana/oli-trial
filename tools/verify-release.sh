#!/usr/bin/env bash
# verify-release.sh <dir> --key <pub.pem> --customer <c> --out <dir>
# Offline verifier for an Oli customer release. Never unzips anything.
# Order: dir contents -> private copy -> key checks -> signature -> checksums -> manifest -> move to --out.
# Every check after the copy runs on the private copies, so the files cannot change between check and use.
set -euo pipefail

die() { echo "verify-release: $*" >&2; exit 1; }

# --- one sha256 helper (sha256sum on Linux, shasum on macOS) ---
if command -v sha256sum >/dev/null 2>&1; then
  sha256_stdin() { sha256sum | cut -d' ' -f1; }
elif command -v shasum >/dev/null 2>&1; then
  sha256_stdin() { shasum -a 256 | cut -d' ' -f1; }
else
  die "need sha256sum or shasum"
fi
sha256_file() { sha256_stdin < "$1"; }

command -v openssl >/dev/null 2>&1 || die "openssl is required but not installed"
command -v jq >/dev/null 2>&1 || die "jq is required but not installed"

# --- args ---
DIR="" KEY="" CUSTOMER="" HAVE_CUSTOMER=0 OUT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --key)      [ $# -ge 2 ] || die "--key needs a value";      KEY="$2"; shift 2 ;;
    --customer) [ $# -ge 2 ] || die "--customer needs a value"; CUSTOMER="$2"; HAVE_CUSTOMER=1; shift 2 ;;
    --out)      [ $# -ge 2 ] || die "--out needs a value";      OUT="$2"; shift 2 ;;
    -*)         die "unknown option: $1" ;;
    *)          [ -z "$DIR" ] || die "unexpected argument: $1"; DIR="$1"; shift ;;
  esac
done
[ -n "$DIR" ] || die "usage: verify-release.sh <dir> --key <pub.pem> --customer <c> --out <dir>"
[ -n "$KEY" ] || die "--key is required"
[ -n "$OUT" ] || die "--out is required"
[ "$HAVE_CUSTOMER" -eq 1 ] && [ -n "$CUSTOMER" ] || die "--customer is required"
[ -d "$DIR" ] || die "not a directory: $DIR"
[ -f "$KEY" ] || die "key file not found: $KEY"

DIRREAL="$(cd "$DIR" && pwd -P)"

# --- (1) directory holds exactly the four files, nothing else ---
ENTRIES=()
while IFS= read -r e; do ENTRIES+=("$e"); done < <(find "$DIRREAL" -mindepth 1 -maxdepth 1 -print | LC_ALL=C sort)
FILES=()
for e in "${ENTRIES[@]+"${ENTRIES[@]}"}"; do
  b="$(basename "$e")"
  [ -f "$e" ] && [ ! -L "$e" ] || die "unexpected entry (not a regular file): $b"
  FILES+=("$b")
done
ZIP="" NZIP=0
for b in "${FILES[@]+"${FILES[@]}"}"; do
  case "$b" in
    manifest.json|SHA256SUMS|SHA256SUMS.sig) ;;
    *.zip) ZIP="$b"; NZIP=$((NZIP+1)) ;;
    *) die "unexpected file in release directory: $b" ;;
  esac
done
[ "$NZIP" -eq 1 ] || die "expected exactly one .zip, found $NZIP"
[ "${#FILES[@]}" -eq 4 ] || die "release directory must contain exactly manifest.json, SHA256SUMS, SHA256SUMS.sig and one .zip"
for need in manifest.json SHA256SUMS SHA256SUMS.sig; do
  [ -f "$DIRREAL/$need" ] || die "missing $need"
done
printf '%s' "$ZIP" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._+-]*\.zip$' || die "unsafe zip file name"

# --- --out: must not exist or be empty, and not be inside the release dir ---
if [ -e "$OUT" ] || [ -L "$OUT" ]; then
  [ -d "$OUT" ] && [ ! -L "$OUT" ] || die "--out exists and is not a directory"
  [ -z "$(find "$OUT" -mindepth 1 -maxdepth 1 -print -quit)" ] || die "--out must be empty or not exist"
  OUTREAL="$(cd "$OUT" && pwd -P)"
else
  [ -d "$(dirname "$OUT")" ] || die "--out parent directory does not exist"
  OUTREAL="$(cd "$(dirname "$OUT")" && pwd -P)/$(basename "$OUT")"
fi
case "$OUTREAL" in
  "$DIRREAL"|"$DIRREAL"/*) die "--out must be outside the release directory" ;;
esac

# --- step 0: private copies; all later checks use only these ---
umask 077
WORK="$(mktemp -d)" || die "cannot create temp dir"
trap 'rm -rf "$WORK"' EXIT
for f in manifest.json SHA256SUMS SHA256SUMS.sig "$ZIP"; do
  cp "$DIRREAL/$f" "$WORK/$f" || die "cannot copy $f"
done
SRC="$DIRREAL"
DIRREAL="$WORK"

# --- (2) key must live outside the release dir ---
KEYSRC="$KEY"; hops=0
while [ -L "$KEYSRC" ] && [ "$hops" -lt 10 ]; do
  t="$(readlink "$KEYSRC")"
  case "$t" in /*) KEYSRC="$t" ;; *) KEYSRC="$(dirname "$KEYSRC")/$t" ;; esac
  hops=$((hops+1))
done
[ ! -L "$KEYSRC" ] || die "--key symlink chain too long"
KEYREAL="$(cd "$(dirname "$KEYSRC")" && pwd -P)/$(basename "$KEYSRC")"
case "$KEYREAL" in
  "$SRC"/*) die "--key must be outside the release directory" ;;
esac

# --- key must be an EC P-256 public key (PEM "PUBLIC KEY", P-256 SPKI) ---
P256_SPKI_PREFIX="3059301306072a8648ce3d020106082a8648ce3d030107034200"
KEYERR="key is not an EC P-256 public key"
[ "$(head -n 1 "$KEYREAL")" = "-----BEGIN PUBLIC KEY-----" ] || die "$KEYERR"
KEYDER="$(openssl pkey -pubin -in "$KEYREAL" -outform DER 2>/dev/null | od -An -tx1 | tr -d ' \n')" || true
case "$KEYDER" in
  "$P256_SPKI_PREFIX"*) ;;
  *) die "$KEYERR" ;;
esac

# --- (3) signature over SHA256SUMS ---
openssl dgst -sha256 -verify "$KEYREAL" -signature "$DIRREAL/SHA256SUMS.sig" "$DIRREAL/SHA256SUMS" >/dev/null 2>&1 \
  || die "signature verification failed"

# --- (4) checksums: exactly manifest.json and the zip, two lines ---
LINES=()
while IFS= read -r l || [ -n "$l" ]; do LINES+=("$l"); done < "$DIRREAL/SHA256SUMS"
[ "${#LINES[@]}" -eq 2 ] || die "SHA256SUMS must have exactly 2 entries"
SEEN_MANIFEST=0 SEEN_ZIP=0 ZIPSHA=""
for l in "${LINES[@]}"; do
  printf '%s' "$l" | grep -Eq '^[0-9a-f]{64}  [A-Za-z0-9][A-Za-z0-9._+-]*$' || die "malformed SHA256SUMS line"
  want="${l%%  *}"; fname="${l#*  }"
  case "$fname" in
    manifest.json) [ "$SEEN_MANIFEST" -eq 0 ] || die "duplicate SHA256SUMS entry"; SEEN_MANIFEST=1 ;;
    "$ZIP")        [ "$SEEN_ZIP" -eq 0 ] || die "duplicate SHA256SUMS entry"; SEEN_ZIP=1 ;;
    *) die "SHA256SUMS lists unexpected file: $fname" ;;
  esac
  got="$(sha256_file "$DIRREAL/$fname")"
  [ "$got" = "$want" ] || die "checksum mismatch: $fname"
  [ "$fname" != "$ZIP" ] || ZIPSHA="$got"
done
[ "$SEEN_MANIFEST" -eq 1 ] && [ "$SEEN_ZIP" -eq 1 ] || die "SHA256SUMS must list manifest.json and $ZIP"

# --- (5) manifest ---
M="$DIRREAL/manifest.json"
jq -e 'type == "object"' "$M" >/dev/null 2>&1 || die "manifest.json is not a JSON object"
DUPS="$(jq -c --stream 'select(length==2 and (.[0]|length)==1) | .[0][0]' "$M" 2>/dev/null | sort | uniq -d)" \
  || die "manifest.json is not valid JSON"
[ -z "$DUPS" ] || die "manifest has duplicate keys"
jq -e '(.deployContract | type) == "number" and .deployContract == 1' "$M" >/dev/null 2>&1 \
  || die "manifest deployContract must be 1"
jq -e --arg v "$CUSTOMER" '.customer == $v' "$M" >/dev/null 2>&1 || die "manifest customer does not match --customer"
jq -e --arg v "$ZIP" '.zip == $v' "$M" >/dev/null 2>&1 || die "manifest zip does not match the zip file name"
jq -e --arg v "$ZIPSHA" '.zipSha256 == $v' "$M" >/dev/null 2>&1 || die "manifest zipSha256 does not match the zip"

FP="$(openssl pkey -pubin -in "$KEYREAL" -outform DER 2>/dev/null | sha256_stdin | cut -c1-16)"
[ -n "$FP" ] || die "could not fingerprint public key"
# --- success: move the verified copies into --out ---
if [ ! -d "$OUTREAL" ]; then mkdir -m 700 "$OUTREAL" || die "cannot create --out"; fi
chmod 700 "$OUTREAL"
for f in manifest.json SHA256SUMS SHA256SUMS.sig "$ZIP"; do
  mv "$WORK/$f" "$OUTREAL/$f" || die "cannot move $f into --out"
done
echo "verified ${ZIP%.zip} sha256=$ZIPSHA key=$FP"
