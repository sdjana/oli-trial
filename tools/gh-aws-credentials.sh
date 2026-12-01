#!/usr/bin/env bash
# gh-aws-credentials.sh <account file> <environment>
# The account file is accounts/<account>.env and the environment's file must be environments/<account>/<NAME>.env.
# Gets short-lived credentials for the account's deploy role and hands them to later steps of the job.
#   chain: the runner's own credentials call sts assume-role with the ExternalId (secret AWS_EXTERNAL_ID),
#          1 h session (the STS role-chaining cap).
#   oidc:  the job's GitHub OIDC token (audience sts.amazonaws.com) -> sts assume-role-with-web-identity, 2 h session.
# Session name gh-<GITHUB_RUN_ID>-<GITHUB_ACTOR>, characters outside [A-Za-z0-9+=,.@-] -> '-', cut to 64.
# The secret key, session token and web-identity token are validated (charset + length; a refusal never
# prints the value) and then masked (::add-mask::) before anything else is printed: masking a value that
# holds a newline would mask only its first line and print the rest. Then sts get-caller-identity, run with ONLY the new keys, must name ACCOUNT and
# assumed-role/<role name>/; only after that are AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY, AWS_SESSION_TOKEN
# and AWS_REGION appended to $GITHUB_ENV. Never prints a credential or the ExternalId; a refusal names the key
# or check, not the value.
set -euo pipefail
die() { echo "gh-aws-credentials.sh: $*" >&2; exit 1; }

[ $# -eq 2 ] || die "usage: gh-aws-credentials.sh <account file> <environment>"
ACCOUNT_FILE="$1" GH_ENV="$2"
[[ "$GH_ENV" =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,39}$ ]] || die "environment name is not valid"
[ -f "$ACCOUNT_FILE" ] || die "account file not found"
HERE="$(cd "$(dirname "$0")" && pwd)"

val() { # val <KEY>: a value of the account file, read as data
  local v
  v="$(bash "$HERE/env-value.sh" "$1" "$ACCOUNT_FILE")" || die "$1: could not be read from the account file"
  printf '%s' "$v"
}
ACCOUNT="$(val ACCOUNT)"
[[ "$ACCOUNT" =~ ^[0-9]{12}$ ]] || die "ACCOUNT is not a 12-digit account id"
# the account file accounts/<account>.env must be the one for this environment: environments/<account>/<NAME>.env
# exists beside accounts/ (exact case)
FOLDER="$(basename "$ACCOUNT_FILE")"
case "$FOLDER" in *.env) FOLDER="${FOLDER%.env}" ;; *) die "the account file is not <account>.env" ;; esac
[[ "$FOLDER" =~ ^[a-z0-9][a-z0-9-]{0,31}$ ]] || die "the account file's name is not a valid account name"
EDIR="$(cd "$(dirname "$ACCOUNT_FILE")/../environments/$FOLDER" 2>/dev/null && pwd)" \
  || die "the environment has no file in the account file's folder"
{ [ -f "$EDIR/$GH_ENV.env" ] && [ -n "$(ls "$EDIR" | grep -Fx -- "$GH_ENV.env")" ]; } \
  || die "the environment has no file in the account file's folder"
MODE="$(val AWS_AUTH_MODE)"
case "$MODE" in chain|oidc) ;; *) die "AWS_AUTH_MODE must be chain or oidc" ;; esac
REGION="$(val AWS_REGION)"
[[ "$REGION" =~ ^[a-z]{2}(-[a-z]+)+-[0-9]+$ ]] || die "AWS_REGION is not valid"
ROLE="$(val OLI_DEPLOY_ROLE_ARN)"
[[ "$ROLE" =~ ^arn:aws:iam::([0-9]{12}):role/([A-Za-z0-9+=,.@_/-]+)$ ]] || die "OLI_DEPLOY_ROLE_ARN is not a role ARN"
[ "${BASH_REMATCH[1]}" = "$ACCOUNT" ] || die "OLI_DEPLOY_ROLE_ARN is in a different account than ACCOUNT"
ROLE_NAME="${ROLE##*/}"
[ -n "$ROLE_NAME" ] || die "OLI_DEPLOY_ROLE_ARN has no role name"

# --- the job ---
[ -n "${GITHUB_ENV:-}" ] || die "GITHUB_ENV is not set (run this as a GitHub Actions step)"
[ -f "$GITHUB_ENV" ] && [ -w "$GITHUB_ENV" ] || die "GITHUB_ENV is not a writable file"
[[ "${GITHUB_RUN_ID:-}" =~ ^[0-9]{1,20}$ ]] || die "GITHUB_RUN_ID is missing or not a number"
[ -n "${GITHUB_ACTOR:-}" ] || die "GITHUB_ACTOR is missing"
command -v aws >/dev/null 2>&1 || die "aws is required"
command -v jq >/dev/null 2>&1 || die "jq is required"
ACTOR="$(printf '%s' "$GITHUB_ACTOR" | LC_ALL=C tr -c 'A-Za-z0-9+=,.@-' '-')"
SESSION="gh-$GITHUB_RUN_ID-$ACTOR"
SESSION="${SESSION:0:64}"

umask 077
W="$(mktemp -d)" || die "cannot create a temp dir"
trap 'rm -rf "$W"' EXIT

# sts <args...>: runs aws sts with the runner's credentials; output to $W/sts.json. On failure relays only
# the AWS error code (its message can carry the role ARN or caller identity).
sts() {
  if aws sts "$@" --output json > "$W/sts.json" 2> "$W/sts.err"; then return 0; fi
  local code
  code="$(sed -n -E 's/.*An error occurred \(([A-Za-z0-9.]+)\).*/\1/p' "$W/sts.err" | head -n 1)"
  die "sts $1 failed${code:+ ($code)}"
}

if [ "$MODE" = chain ]; then
  [ -n "${AWS_EXTERNAL_ID:-}" ] || die "AWS_EXTERNAL_ID is not set (the GitHub Environment secret, chain mode)"
  # 3600, not more: the runner's credentials are themselves a role session (instance profile), and STS
  # caps a role-chained session at 1 hour; a longer DurationSeconds is rejected.
  sts assume-role --role-arn "$ROLE" --external-id "$AWS_EXTERNAL_ID" \
    --role-session-name "$SESSION" --duration-seconds 3600
else
  [ -n "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ] && [ -n "${ACTIONS_ID_TOKEN_REQUEST_TOKEN:-}" ] \
    || die "the job has no id-token permission (ACTIONS_ID_TOKEN_REQUEST_URL/_TOKEN are not set)"
  command -v curl >/dev/null 2>&1 || die "curl is required"
  # the request token goes in a header read from stdin, never on argv; its charset keeps the config line intact
  [[ "$ACTIONS_ID_TOKEN_REQUEST_TOKEN" =~ ^[A-Za-z0-9._~+/=-]+$ ]] || die "ACTIONS_ID_TOKEN_REQUEST_TOKEN has unexpected characters"
  case "$ACTIONS_ID_TOKEN_REQUEST_URL" in https://*) ;; *) die "ACTIONS_ID_TOKEN_REQUEST_URL is not https" ;; esac
  case "$ACTIONS_ID_TOKEN_REQUEST_URL" in *\?*) SEP='&' ;; *) SEP='?' ;; esac
  printf 'header = "Authorization: bearer %s"\n' "$ACTIONS_ID_TOKEN_REQUEST_TOKEN" \
    | curl -sS --fail --proto '=https' --max-time 30 -K - "${ACTIONS_ID_TOKEN_REQUEST_URL}${SEP}audience=sts.amazonaws.com" \
      > "$W/oidc.json" 2>/dev/null || die "the GitHub OIDC token request failed"
  WEBTOK="$(jq -r '.value // empty | strings' "$W/oidc.json" 2>/dev/null)" || die "the GitHub OIDC token response is not valid"
  rm -f "$W/oidc.json"
  [ -n "$WEBTOK" ] || die "the GitHub OIDC token response has no token"
  [[ "$WEBTOK" =~ ^[A-Za-z0-9._-]+$ ]] || die "the GitHub OIDC token is not a JWT"
  echo "::add-mask::$WEBTOK"
  sts assume-role-with-web-identity --role-arn "$ROLE" --role-session-name "$SESSION" \
    --web-identity-token "$WEBTOK" --duration-seconds 7200
fi

# --- credentials: validate first (a refusal never prints the value), then mask ---
cred() { # cred <field>
  local v
  v="$(jq -r --arg f "$1" '.Credentials[$f] // empty | strings' "$W/sts.json" 2>/dev/null)" \
    || die "the sts response is not valid"
  printf '%s' "$v"
}
AKID="$(cred AccessKeyId)"
SECRET="$(cred SecretAccessKey)"
TOKEN="$(cred SessionToken)"
rm -f "$W/sts.json"
# charset + length (a newline or '=' line in a value would add lines to $GITHUB_ENV, and ::add-mask:: of a
# multi-line value masks only its first line)
[[ "$AKID" =~ ^[A-Z0-9]+$ ]] && [ "${#AKID}" -ge 16 ] && [ "${#AKID}" -le 128 ] \
  || die "the sts response has no valid AccessKeyId"
[[ "$SECRET" =~ ^[A-Za-z0-9/+=]+$ ]] && [ "${#SECRET}" -ge 16 ] && [ "${#SECRET}" -le 256 ] \
  || die "the sts response has no valid SecretAccessKey"
[[ "$TOKEN" =~ ^[A-Za-z0-9/+=]+$ ]] && [ "${#TOKEN}" -ge 16 ] && [ "${#TOKEN}" -le 8192 ] \
  || die "the sts response has no valid SessionToken"
echo "::add-mask::$SECRET"
echo "::add-mask::$TOKEN"
echo "::add-mask::$AKID"

# --- who are we now? only the new keys: environment keys outrank file credentials, and no profile,
#     web-identity or container credentials are left to win ---
env -u AWS_PROFILE -u AWS_DEFAULT_PROFILE -u AWS_ROLE_ARN -u AWS_WEB_IDENTITY_TOKEN_FILE -u AWS_ROLE_SESSION_NAME \
    -u AWS_CONTAINER_CREDENTIALS_RELATIVE_URI -u AWS_CONTAINER_CREDENTIALS_FULL_URI -u AWS_CONTAINER_AUTHORIZATION_TOKEN \
    AWS_ACCESS_KEY_ID="$AKID" AWS_SECRET_ACCESS_KEY="$SECRET" AWS_SESSION_TOKEN="$TOKEN" AWS_REGION="$REGION" \
    aws sts get-caller-identity --output json > "$W/id.json" 2>/dev/null \
  || die "sts get-caller-identity failed with the new credentials"
jq -e --arg a "$ACCOUNT" '.Account == $a' "$W/id.json" >/dev/null 2>&1 \
  || die "the new credentials are for a different account than ACCOUNT"
ARN="$(jq -r '.Arn // empty | strings' "$W/id.json" 2>/dev/null)" || die "the caller identity is not valid"
case "$ARN" in
  "arn:aws:sts::$ACCOUNT:assumed-role/$ROLE_NAME/"?*) ;;
  *) die "the new credentials are not a session of the deploy role" ;;
esac

printf 'AWS_ACCESS_KEY_ID=%s\nAWS_SECRET_ACCESS_KEY=%s\nAWS_SESSION_TOKEN=%s\nAWS_REGION=%s\n' \
  "$AKID" "$SECRET" "$TOKEN" "$REGION" >> "$GITHUB_ENV"
echo "gh-aws-credentials.sh: $MODE credentials for the deploy role, session $SESSION"
