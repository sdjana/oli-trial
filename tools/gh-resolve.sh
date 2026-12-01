#!/usr/bin/env bash
# gh-resolve.sh <environment> [--root <repo dir>]
# Resolves a GitHub Environment name to its env file environments/<account>/<NAME>.env and its account file
# accounts/<account>.env (the folder names the account file) and prints KEY=VALUE lines. ACCOUNT comes from the
# account file. Files are read as data (env-value.sh). A refusal names the key or check, never the value.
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

# environments/<account>/<NAME>.env: the folder names the account file accounts/<account>.env. Exact-case
# matches even on case-insensitive filesystems (names are compared, not looked up).
FOLDER="" COUNT=0 d=""
for d in "$ROOT"/environments/*/; do
  [ -d "$d" ] || continue
  if [ -f "$d$GH_ENV.env" ] && [ -n "$(ls "$d" | grep -Fx -- "$GH_ENV.env")" ]; then
    FOLDER="$(basename "$d")"; COUNT=$((COUNT+1))
  fi
done
[ "$COUNT" -ge 1 ] || die "no environment file for this environment"
[ "$COUNT" -eq 1 ] || die "more than one environment file for this environment"
[[ "$FOLDER" =~ ^[a-z0-9][a-z0-9-]{0,31}$ ]] || die "the environment file's folder name is not a valid account name"
ENV_FILE="$ROOT/environments/$FOLDER/$GH_ENV.env"
ACCOUNT_FILE="$ROOT/accounts/$FOLDER.env"
{ [ -f "$ACCOUNT_FILE" ] && [ -n "$(ls "$ROOT/accounts" | grep -Fx -- "$FOLDER.env")" ]; } \
  || die "no account file for the environment's folder"

val() { # val <KEY> <file>
  local v rc=0
  v="$("$HERE/env-value.sh" "$1" "$2")" || rc=$?
  [ "$rc" -eq 0 ] || die "$1: could not be read from $(basename "$2")"
  printf '%s' "$v"
}

STACK_ENV="$(val ENVIRONMENT "$ENV_FILE")"
[ -n "$STACK_ENV" ] || die "ENVIRONMENT is missing from the environment file"
[[ "$STACK_ENV" =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,39}$ ]] || die "ENVIRONMENT is not valid"
CUSTOMER="$(val CUSTOMER "$ENV_FILE")"
[ -n "$CUSTOMER" ] || die "CUSTOMER is missing from the environment file"
[[ "$CUSTOMER" =~ ^[a-z][a-z0-9-]{0,31}$ ]] || die "CUSTOMER is not valid"

# ACCOUNT comes from the account file. An environment file need not name it; when it still does, it must agree.
ACCOUNT="$(val ACCOUNT "$ACCOUNT_FILE")"
[ -n "$ACCOUNT" ] || die "ACCOUNT is missing from the account file"
[[ "$ACCOUNT" =~ ^[0-9]{12}$ ]] || die "ACCOUNT is not a 12-digit account id"
E_ACCOUNT="$(val ACCOUNT "$ENV_FILE")"
if [ -n "$E_ACCOUNT" ] && [ "$E_ACCOUNT" != "$ACCOUNT" ]; then
  die "ACCOUNT differs between the environment file and the account file"
fi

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
