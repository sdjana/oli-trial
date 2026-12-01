#!/usr/bin/env bash
# gh-promotion-gate.sh <owner/repo> <release> <zipSha256> [--root <dir>]
# Passes only when the same release and zip last succeeded in a pre-prod environment. --root (default: the parent
# of this script's directory) is the repository whose oli-kit.env and environment and account files are read.
# Only deployments created by the workflow (GITHUB_TOKEN, creator login github-actions[bot]) count: a user with
# write access can create a deployment through the API, and that one must not open the gate.
set -euo pipefail
die() { echo "gh-promotion-gate.sh: $*" >&2; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="" REL="" SHA="" ROOT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --root) [ $# -ge 2 ] || die "--root needs a directory"; ROOT="$2"; shift 2 ;;
    -*) die "unknown option" ;;
    *) if [ -z "$REPO" ]; then REPO="$1"; elif [ -z "$REL" ]; then REL="$1"; elif [ -z "$SHA" ]; then SHA="$1"; else die "too many arguments"; fi; shift ;;
  esac
done
[ -n "$SHA" ] || die "usage: gh-promotion-gate.sh <owner/repo> <release> <zipSha256> [--root <dir>]"
[[ "$REPO" =~ ^[A-Za-z0-9_.-]{1,100}/[A-Za-z0-9_.-]{1,100}$ ]] || die "repository is not valid"
[[ "$SHA" =~ ^[0-9a-f]{64}$ ]] || die "zipSha256 is not valid"
ROOT_ARGS=()
[ -z "$ROOT" ] || ROOT_ARGS=(--root "$ROOT")
# the release tag pattern comes from oli-kit.env (RELEASE_TAG_PREFIX) at the same root gh-resolve.sh reads
bash "$HERE/gh-kit-config.sh" ${ROOT_ARGS[@]+"${ROOT_ARGS[@]}"} --tag "$REL" >/dev/null || die "release tag is not valid"

REFUSE="no successful pre-prod deployment of this release and zip"
RAW="$(gh api --paginate "repos/$REPO/deployments?per_page=100")" || die "could not list deployments"
# newest matching deployment per environment: "<environment> <id>"
LINES="$(echo "$RAW" | jq -rs --arg rel "$REL" --arg sha "$SHA" '
  add // []
  | map(select((.creator | type) == "object" and .creator.login == "github-actions[bot]"))
  | map(. + {p: (.payload | if type == "string" then (try fromjson catch {}) else . end)})
  | map(select((.p | type) == "object" and .p.release == $rel and .p.zipSha256 == $sha and .p.planOnly == false and (.environment | type == "string" and test("\\A[A-Za-z0-9][A-Za-z0-9_-]{0,39}\\z"))))
  | group_by(.environment)
  | map(sort_by([.created_at, .id]) | last)
  | .[] | [.environment, (.id | tostring)] | @tsv')" || die "could not read deployments"

while IFS=$'\t' read -r envn id; do
  [ -n "$envn" ] || continue
  [[ "$envn" =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,39}$ ]] || continue
  [[ "$id" =~ ^[0-9]{1,20}$ ]] || continue
  res="$("$HERE/gh-resolve.sh" "$envn" ${ROOT_ARGS[@]+"${ROOT_ARGS[@]}"} 2>/dev/null)" || continue
  [ "$(echo "$res" | sed -n 's/^TIER=//p')" = "preprod" ] || continue
  st="$(gh api "repos/$REPO/deployments/$id/statuses" | jq -r '.[0].state // empty')" || continue
  if [ "$st" = "success" ]; then echo "promotion gate ok"; exit 0; fi
done <<EOF2
$LINES
EOF2
die "$REFUSE"
