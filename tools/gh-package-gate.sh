#!/usr/bin/env bash
# gh-package-gate.sh <verified manifest.json> <KIT_VERSION file>
# Exit 0 when the package's platformVersion >= the kit's MIN_PLATFORM_VERSION.
set -euo pipefail
die() { echo "gh-package-gate.sh: $*" >&2; exit 1; }
[ $# -eq 2 ] || die "usage: gh-package-gate.sh <manifest.json> <KIT_VERSION>"
[ -f "$1" ] || die "manifest not found"
[ -f "$2" ] || die "KIT_VERSION not found"
V="$(jq -r '.platformVersion // empty | strings' "$1" 2>/dev/null)" || die "manifest is not valid JSON"
MIN="$(sed -n -E 's/^MIN_PLATFORM_VERSION=(.*)$/\1/p' "$2" | tail -n 1 | tr -d '\r[:space:]')"
re='^[0-9]{1,6}\.[0-9]{1,6}\.[0-9]{1,6}$'
[[ "$V" =~ $re ]] || die "manifest has no valid platformVersion"
[[ "$MIN" =~ $re ]] || die "KIT_VERSION has no valid MIN_PLATFORM_VERSION"
IFS=. read -r a1 a2 a3 <<<"$V"
IFS=. read -r b1 b2 b3 <<<"$MIN"
if [ $((10#$a1)) -ne $((10#$b1)) ]; then ok=$(( 10#$a1 > 10#$b1 ))
elif [ $((10#$a2)) -ne $((10#$b2)) ]; then ok=$(( 10#$a2 > 10#$b2 ))
else ok=$(( 10#$a3 >= 10#$b3 )); fi
[ "$ok" -eq 1 ] || die "package platform $V is older than the kit's minimum"
