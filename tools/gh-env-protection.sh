#!/usr/bin/env bash
# gh-env-protection.sh <owner/repo> <environment> <tier> <min_reviewers>
# Checks the GitHub Environment's protection against what its tier requires.
set -euo pipefail
die() { echo "gh-env-protection.sh: $*" >&2; exit 1; }
[ $# -eq 4 ] || die "usage: gh-env-protection.sh <owner/repo> <environment> <tier> <min_reviewers>"
REPO="$1" ENVN="$2" TIER="$3" MIN="$4"
[[ "$REPO" =~ ^[A-Za-z0-9_.-]{1,100}/[A-Za-z0-9_.-]{1,100}$ ]] || die "repository is not valid"
[[ "$ENVN" =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,39}$ ]] || die "environment name is not valid"
case "$TIER" in nonprod|preprod|prod) ;; *) die "tier is not valid" ;; esac
[[ "$MIN" =~ ^[0-9]{1,3}$ ]] || die "min_reviewers is not valid"

J="$(gh api "repos/$REPO/environments/$ENVN" 2>/dev/null)" || die "environment is not configured in GitHub"
echo "$J" | jq -e . >/dev/null 2>&1 || die "environment is not configured in GitHub"

NOTMAIN="the environment's deployment branches are not restricted to main"
branch_ok=0
if [ "$TIER" = "nonprod" ] && [ "$(echo "$J" | jq '.deployment_branch_policy.protected_branches == true')" = "true" ]; then
  branch_ok=1
elif [ "$(echo "$J" | jq '.deployment_branch_policy.custom_branch_policies == true')" = "true" ]; then
  P="$(gh api --paginate "repos/$REPO/environments/$ENVN/deployment-branch-policies" 2>/dev/null)" || die "deployment branch policies could not be read"
  [ "$(echo "$P" | jq -s '[.[].branch_policies[]?] | length == 1 and .[0].name == "main" and ((.[0].type // "branch") == "branch")' 2>/dev/null)" = "true" ] && branch_ok=1
fi
[ "$branch_ok" -eq 1 ] || die "$NOTMAIN"

if [ "$TIER" != "nonprod" ]; then
  n="$(echo "$J" | jq '[.protection_rules[]? | select(.type == "required_reviewers")] | length')"
  [ "$n" -ge 1 ] || die "environment has no required reviewers rule"
  r="$(echo "$J" | jq '[.protection_rules[]? | select(.type == "required_reviewers") | (.reviewers | length)] | add')"
  [ "$r" -ge "$MIN" ] || die "environment has fewer required reviewers than MIN_REVIEWERS"
fi
if [ "$TIER" = "prod" ]; then
  [ "$(echo "$J" | jq '[.protection_rules[]? | select(.type == "required_reviewers") | .prevent_self_review == true] | any')" = "true" ] \
    || die "environment does not prevent self-review"
fi
echo "environment protection ok"
