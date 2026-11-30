#!/usr/bin/env bash
# check-zip.sh <zip> — refuses a zip whose entries could write outside the unzip
# directory: absolute paths, ".." components, backslashes, or symlink entries.
# Run on the verified zip just before unzip (defence in depth: the zip is signed).
# The zipinfo listing (`unzip -Z`) is read ONCE; entry names and Unix modes both come
# from it, and any listing error, unparsable line or entry-count mismatch fails closed.
# Exit 0 = safe to unzip; exit 1 with a reason (entry names are not printed).
set -euo pipefail
die() { echo "check-zip: $*" >&2; exit 1; }
[ $# -eq 1 ] || die "usage: check-zip.sh <zip>"
[ -f "$1" ] || die "zip not found"
command -v unzip >/dev/null 2>&1 || die "unzip is required"
LISTING=$(unzip -Z "$1" 2>/dev/null) || die "cannot list the zip"
# header line 2: "Zip file size: N bytes, number of entries: K"
WANT=$(printf '%s\n' "$LISTING" | sed -n -E '2s/^Zip file size: [0-9]+ bytes, number of entries: ([0-9]+)$/\1/p')
[ -n "$WANT" ] || die "cannot list the zip"
[ "$WANT" -gt 0 ] || die "zip is empty"
# entry lines: mode version os size type/flags method date time name (name may hold spaces)
RE='^([^[:space:]]{10})[[:space:]]+[^[:space:]]+[[:space:]]+[^[:space:]]+[[:space:]]+[0-9]+[[:space:]]+[^[:space:]]+[[:space:]]+[^[:space:]]+[[:space:]]+[^[:space:]]+[[:space:]]+[^[:space:]]+[[:space:]](.+)$'
n=0; ln=0
while IFS= read -r line; do
  ln=$((ln+1))
  [ "$ln" -le 2 ] && continue                       # Archive: / Zip file size:
  [ "$ln" -eq $((WANT+3)) ] && break                # totals line
  [[ "$line" =~ $RE ]] || die "cannot parse the zip listing"
  mode="${BASH_REMATCH[1]}"; e="${BASH_REMATCH[2]}"
  n=$((n+1))
  case "$mode" in l*) die "symlink entry in the zip" ;; esac
  case "$e" in
    /*) die "absolute path entry" ;;
    *\\*) die "backslash in an entry name" ;;
    ..|../*|*/..|*/../*) die "'..' path component in an entry" ;;
  esac
done <<EOF_LISTING
$LISTING
EOF_LISTING
[ "$n" = "$WANT" ] || die "zip listing does not match its entry count"
