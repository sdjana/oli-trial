#!/usr/bin/env bash
# gh-resolve.sh <environment> [--root <repo dir>]
# Resolves a GitHub Environment name to its env file and its account file and prints
# KEY=VALUE lines. Files are read as data (env-value.sh). A refusal names the key or
# check, never the value.
set -euo pipefail
die() { echo "gh-resolve.sh: $*" >&2; exit 1; }

HERE="$(cd "$(dirname "$0")" && pwd)"
GH_ENV="" ROOT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --root) [ $# -ge 2 ] || die "--root needs a directory"; ROOT="$2"; shift 2 ;;
    -*) die "unknown option" ;;
    *) [ -z "$GH_ENV" ] || die "usage: gh-resolve.sh <environment> [--root <dir>]"; GH_ENV="$1"; shift ;;
  esac
done
[ -n "$GH_ENV" ] || die "usage: gh-resolve.sh <environment> [--root <dir>]"
[[ "$GH_ENV" =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,39}$ ]] || die "environment name is not valid"
[ -n "$ROOT" ] || ROOT="$HERE/.."
ROOT="$(cd "$ROOT" 2>/dev/null && pwd)" || die "root directory not found"

ENV_FILE="$ROOT/environments/$GH_ENV.env"
[ -f "$ENV_FILE" ] || die "no environment file for this environment"
# exact-case match even on case-insensitive filesystems
[ -n "$(ls "$ROOT/environments" | grep -Fx -- "$GH_ENV.env")" ] || die "no environment file for this environment"

val() { # val <KEY> <file>
  local v rc=0
  v="$("$HERE/env-value.sh" "$1" "$2")" || rc=$?
  [ "$rc" -eq 0 ] || die "$1: could not be read from $(basename "$2")"
  printf '%s' "$v"
}

STACK_ENV="$(val ENVIRONMENT "$ENV_FILE")"
[ -n "$STACK_ENV" ] || die "ENVIRONMENT is missing from the environment file"
[[ "$STACK_ENV" =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,39}$ ]] || die "ENVIRONMENT is not valid"
ACCOUNT="$(val ACCOUNT "$ENV_FILE")"
[ -n "$ACCOUNT" ] || die "ACCOUNT is missing from the environment file"
CUSTOMER="$(val CUSTOMER "$ENV_FILE")"
[ -n "$CUSTOMER" ] || die "CUSTOMER is missing from the environment file"
[[ "$CUSTOMER" =~ ^[a-z][a-z0-9-]{0,31}$ ]] || die "CUSTOMER is not valid"

ACCOUNT_FILE="" COUNT=0
f="" envs="" e=""
for f in "$ROOT"/accounts/*.env; do
  [ -f "$f" ] || continue
  envs="$(val ENVIRONMENTS "$f")"
  set -f
  for e in $envs; do
    if [ "$e" = "$GH_ENV" ]; then ACCOUNT_FILE="$f"; COUNT=$((COUNT+1)); break; fi
  done
  set +f
done
[ "$COUNT" -ge 1 ] || die "no account file lists this environment"
[ "$COUNT" -eq 1 ] || die "more than one account file lists this environment"

A_ACCOUNT="$(val ACCOUNT "$ACCOUNT_FILE")"
[ "$A_ACCOUNT" = "$ACCOUNT" ] || die "ACCOUNT differs between the environment file and the account file"

TIER="$(val TIER "$ACCOUNT_FILE")"
case "$TIER" in nonprod|preprod|prod) ;; *) die "TIER must be nonprod, preprod or prod" ;; esac
# a prod account and a PROD environment go together: the env file's ENVIRONMENT_TIER (when present) must not
# put a PROD environment in a non-prod account, or a non-PROD environment in the prod account
ENV_TIER="$(val ENVIRONMENT_TIER "$ENV_FILE")"
if [ -n "$ENV_TIER" ]; then
  if [ "$TIER" = "prod" ] && [ "$ENV_TIER" != "PROD" ]; then
    die "the account file's TIER is prod but the environment file's ENVIRONMENT_TIER is not PROD"
  fi
  if [ "$ENV_TIER" = "PROD" ] && [ "$TIER" != "prod" ]; then
    die "the environment file's ENVIRONMENT_TIER is PROD but the account file's TIER is not prod"
  fi
fi
AWS_REGION="$(val AWS_REGION "$ACCOUNT_FILE")"
[ -n "$AWS_REGION" ] || die "AWS_REGION is missing from the account file"
[[ "$AWS_REGION" =~ ^[a-z]{2}(-[a-z]+)+-[0-9]+$ ]] || die "AWS_REGION is not valid"
AUTH="$(val AWS_AUTH_MODE "$ACCOUNT_FILE")"
case "$AUTH" in chain|oidc) ;; *) die "AWS_AUTH_MODE must be chain or oidc" ;; esac
ROLE="$(val OLI_DEPLOY_ROLE_ARN "$ACCOUNT_FILE")"
[[ "$ROLE" =~ ^arn:aws:iam::([0-9]{12}):role/.+$ ]] || die "OLI_DEPLOY_ROLE_ARN is not a role ARN"
[ "${BASH_REMATCH[1]}" = "$ACCOUNT" ] || die "OLI_DEPLOY_ROLE_ARN is in a different account than ACCOUNT"
MINREV="$(val MIN_REVIEWERS "$ACCOUNT_FILE")"
[[ "$MINREV" =~ ^[0-9]+$ ]] || die "MIN_REVIEWERS must be a number"
if [ "$TIER" = "prod" ] && [ "$MINREV" -lt 2 ]; then die "prod needs MIN_REVIEWERS >= 2"; fi

RAW="$(val RUNS_ON "$ACCOUNT_FILE")"
RUNS_ON="$(printf '%s' "$RAW" | jq -cs 'if length != 1 then error("n") else .[0] end
  | if type=="string" then (if length>0 then . else error("e") end)
    elif type=="object" and length>0 and ((keys - ["group","labels"]) | length)==0
      and ((has("group") | not) or (.group | type=="string" and length>0))
      and ((has("labels") | not) or (.labels | type=="array" and all(type=="string"))) then .
    else error("bad") end' 2>/dev/null)" \
  || die "RUNS_ON must be one JSON string or an object with only group (string) and/or labels (strings)"
case "$RUNS_ON" in ""|*$'\n'*) die "RUNS_ON must be one JSON string or an object with only group (string) and/or labels (strings)" ;; esac

printf 'GH_ENVIRONMENT=%s\nSTACK_ENVIRONMENT=%s\nENV_FILE=%s\nACCOUNT_FILE=%s\nACCOUNT=%s\nTIER=%s\nAWS_REGION=%s\nOLI_DEPLOY_ROLE_ARN=%s\nAWS_AUTH_MODE=%s\nRUNS_ON=%s\nMIN_REVIEWERS=%s\nCUSTOMER=%s\n' \
  "$GH_ENV" "$STACK_ENV" "$ENV_FILE" "$ACCOUNT_FILE" "$ACCOUNT" "$TIER" "$AWS_REGION" "$ROLE" "$AUTH" "$RUNS_ON" "$MINREV" "$CUSTOMER"
