#!/usr/bin/env bash
# guard-env.sh [--list] — refuses environment variables that could steer the
# credential or deploy steps (a queue-time variable becomes an environment
# variable): AWS endpoint/config/profile overrides (e.g. AWS_ENDPOINT_URL_STS would
# send the OIDC token elsewhere), curl/TLS/proxy overrides, shell start-up files,
# loader injection, node start-up options and extra CAs, and TRIVY_BIN (bypasses sbom-scan.sh's pinned-hash check).
# Exit 1 naming each variable set (even empty); values are never printed. Exit 0 otherwise.
# Run it as a child (`bash guard-env.sh`): it only sees exported variables, which is
# what later commands would inherit.
# Residual: BASH_ENV is sourced by bash before any script (including this one)
# runs, so the real control is the ADO project setting "Limit variables that can be
# set at queue time" = ON; this guard is the second line.
set -euo pipefail
# ENV is deliberately not listed: hosted images may export it, and it only affects
# interactive sh (sh -i), which no step runs. NODE_OPTIONS (--require/--import) and
# NODE_EXTRA_CA_CERTS steer every node process the deploy starts.
NAMES="AWS_ENDPOINT_URL AWS_CONFIG_FILE AWS_SHARED_CREDENTIALS_FILE AWS_PROFILE AWS_CA_BUNDLE
BASH_ENV CURL_HOME CURL_CA_BUNDLE SSL_CERT_FILE SSL_CERT_DIR HTTPS_PROXY https_proxy ALL_PROXY
NODE_OPTIONS NODE_EXTRA_CA_CERTS TRIVY_BIN LD_PRELOAD DYLD_INSERT_LIBRARIES"
if [ "${1:-}" = --list ]; then printf '%s\n' $NAMES; exit 0; fi
[ $# -eq 0 ] || { echo "usage: guard-env.sh [--list]" >&2; exit 2; }
bad=""
for n in $NAMES; do
  if [ -n "${!n+x}" ]; then bad="$bad $n"; fi
done
for n in $(compgen -e); do
  case "$n" in AWS_ENDPOINT_URL_*) bad="$bad $n" ;; esac
done
if [ -n "$bad" ]; then
  echo "guard-env: refusing to run with these variables set:$bad" >&2
  exit 1
fi
