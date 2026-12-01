#!/usr/bin/env bash
# gen-environment-choices.sh [--check] [--root <repo dir>]
# Writes the `options:` list of the `environment` input in .github/workflows/deploy.yml from the file names of
# environments/<account>/<NAME>.env (*.env only, sorted in C order). Refused: a file directly in environments/,
# an account folder name that is not valid, one name in two folders (compared ignoring case: GitHub Environment
# names are case-insensitive). GitHub has no dynamic choices, so the list is committed and check.yml runs --check
# on every pull request. No env files -> `options: []`.
# The block is found by its exact layout (on: / workflow_dispatch: / inputs: / environment: / options: at
# indents 0/2/4/6/8, items at 10); every other byte of the file is kept. --check: exit 1 when the committed list
# differs, nothing is written.
set -euo pipefail
die() { echo "gen-environment-choices.sh: $*" >&2; exit 1; }

HERE="$(cd "$(dirname "$0")" && pwd)"
CHECK=0 ROOT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --check) CHECK=1; shift ;;
    --root) [ $# -ge 2 ] || die "--root needs a directory"; ROOT="$2"; shift 2 ;;
    *) die "unknown option (usage: gen-environment-choices.sh [--check] [--root <dir>])" ;;
  esac
done
[ -n "$ROOT" ] || ROOT="$HERE/.."
ROOT="$(cd "$ROOT" 2>/dev/null && pwd)" || die "root directory not found"
WF="$ROOT/.github/workflows/deploy.yml"
[ -f "$WF" ] || die ".github/workflows/deploy.yml not found"

NAMES=""
for f in "$ROOT"/environments/*.env; do
  [ -f "$f" ] || continue
  die "an environment file is directly in environments/ (move it to environments/<account>/)"
done
for f in "$ROOT"/environments/*/*.env; do
  [ -f "$f" ] || continue
  a="$(basename "$(dirname "$f")")"
  [[ "$a" =~ ^[a-z0-9][a-z0-9-]{0,31}$ ]] || die "an environments/ folder name is not a valid account name"
  n="$(basename "$f" .env)"
  [[ "$n" =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,39}$ ]] || die "an environment file name is not a valid environment name"
  NAMES="$NAMES$n"$'\n'
done
[ -z "$(printf '%s' "$NAMES" | LC_ALL=C tr '[:lower:]' '[:upper:]' | LC_ALL=C sort | uniq -d)" ] || die "more than one environment file for one environment name"
NAMES="$(printf '%s' "$NAMES" | LC_ALL=C sort)"

TMP="$(mktemp "$WF.XXXXXX")" || die "cannot create a temp file"
trap 'rm -f "$TMP"' EXIT

# awk: copy the file, replacing the options block of on.workflow_dispatch.inputs.environment; exit 3 when the
# block is not found exactly once.
NAMES="$NAMES" awk '
  BEGIN { n = split(ENVIRON["NAMES"], names, "\n"); found = 0 }
  function indent(s) { match(s, /^ */); return RLENGTH }
  skip {
    if ($0 ~ /^          - /) next
    skip = 0
  }
  {
    blank = ($0 ~ /^[[:space:]]*$/)
    if (!blank && indent($0) == 0)  { top = $0; wd = 0; inp = 0; env = 0 }
    if (top ~ /^on:[[:space:]]*$/) {
      if (!blank && indent($0) == 2) { wd = ($0 ~ /^  workflow_dispatch:[[:space:]]*$/); inp = 0; env = 0 }
      if (wd && !blank && indent($0) == 4) { inp = ($0 ~ /^    inputs:[[:space:]]*$/); env = 0 }
      if (wd && inp && !blank && indent($0) == 6) env = ($0 ~ /^      environment:[[:space:]]*$/)
      if (wd && inp && env && $0 ~ /^        options:/) {
        found++
        if (n == 0 || (n == 1 && names[1] == "")) print "        options: []"
        else { print "        options:"; for (i = 1; i <= n; i++) if (names[i] != "") print "          - " names[i] }
        skip = 1
        next
      }
    }
    print
  }
  END { if (found != 1) exit 3 }
' "$WF" > "$TMP" || die "deploy.yml has no single options list under on.workflow_dispatch.inputs.environment"

if [ "$CHECK" -eq 1 ]; then
  cmp -s "$WF" "$TMP" || die "the environment choices in deploy.yml differ from environments/*/*.env (run tools/gen-environment-choices.sh)"
  echo "environment choices are up to date"
  exit 0
fi
if cmp -s "$WF" "$TMP"; then echo "environment choices are up to date"; exit 0; fi
chmod 644 "$TMP"
mv "$TMP" "$WF"
echo "environment choices written"
