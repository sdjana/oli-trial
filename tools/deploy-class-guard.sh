#!/usr/bin/env bash
# deploy-class-guard.sh <envFile> <manifest.json> <run.json|->
# Run by BOTH pipeline stages (and the GHES deploy kit) right after verify-release.sh, on the manifest it verified (signed via SHA256SUMS).
# Pipeline 69 and the GHES deploy kit take DEPLOY_CLASS=release environments only:
#   - DEPLOY_CLASS (env file) missing or not dev|release -> refuse; dev -> refuse (the dev lane deploys
#     dev environments);
#   - release: the manifest's buildClass is absent or "release"; its platformRef is platform-v<x.y.z>
#     (a main-platform build never reaches a release environment);
#   - <run.json> is the JSON of the package run ({"sourceBranch": ...}, source=build). When it is a file, the
#     run must be of refs/tags/dcas-v*; "-" (source=feed, or a stage with no run data) skips that one check.
# Fails closed. A refusal never contains the value it refused.
set -euo pipefail
die() {
  if [ -n "${TF_BUILD:-}" ]; then echo "##vso[task.logissue type=error]$*"
  elif [ "${GITHUB_ACTIONS:-}" = "true" ]; then echo "::error::$*"
  else echo "deploy-class-guard: $*" >&2; fi
  exit 1
}
[ $# -eq 3 ] || die "usage: deploy-class-guard.sh <envFile> <manifest.json> <run.json|->"
HERE="$(cd "$(dirname "$0")" && pwd)"
CLASS=$(bash "$HERE/env-value.sh" DEPLOY_CLASS "$1") || die "cannot read DEPLOY_CLASS"
case "$CLASS" in
  release) ;;
  dev) die "dev environments are deployed by the dev lane; this lane takes DEPLOY_CLASS=release only" ;;
  *) die "DEPLOY_CLASS missing or not dev/release in the environment file" ;;
esac
[ -f "$2" ] || die "manifest not found"
jq -e '(.buildClass // "release") == "release"' "$2" >/dev/null 2>&1 \
  || die "the manifest buildClass is not release (a dev build is never deployed here)"
PREF=$(jq -r '.platformRef // ""' "$2") || die "cannot read the manifest"
[[ "$PREF" =~ ^platform-v[0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,6}$ ]] \
  || die "a release environment needs a manifest platformRef of platform-v<x.y.z> (the manifest names none or an unknown one)"
if [ "$3" != "-" ]; then
  [ -f "$3" ] || die "the package run data was not found"
  jq -e '(.sourceBranch // "") | type == "string" and startswith("refs/tags/dcas-v")' "$3" >/dev/null 2>&1 \
    || die "the package run is not a signed release: it must be a run of a refs/tags/dcas-v* tag"
fi
