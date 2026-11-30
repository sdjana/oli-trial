#!/usr/bin/env bash
# env-value.sh <KEY> <file> — prints KEY's value from a KEY=value data file
# (accounts/*.env, environments/*.env). The file is read as DATA: never sourced,
# nothing expanded. Last assignment wins; an optional `export ` prefix and one
# level of matching quotes are stripped; trailing whitespace / CR dropped.
# Prints nothing (exit 0) when the key is absent. Usage error / missing file / an
# unquoted value with a quote or " #" (render-variables.sh refuses those too): exit 2.
set -euo pipefail
[ $# -eq 2 ] || { echo "usage: env-value.sh <KEY> <file>" >&2; exit 2; }
KEY="$1" FILE="$2"
[[ "$KEY" =~ ^[A-Z_][A-Z_0-9]*$ ]] || { echo "env-value: invalid key" >&2; exit 2; }
[ -f "$FILE" ] || { echo "env-value: file not found: $FILE" >&2; exit 2; }
v=$(sed -n -E "s/^[[:space:]]*(export[[:space:]]+)?${KEY}=(.*)$/\\2/p" "$FILE" | tail -n 1 | sed -e 's/\r$//' -e 's/[[:space:]]*$//')
n=${#v}
if [ "$n" -ge 2 ] && { [ "${v:0:1}${v:n-1:1}" = '""' ] || [ "${v:0:1}${v:n-1:1}" = "''" ]; }; then
  v="${v:1:n-2}"
else
  # same rule as render-variables.sh: an unquoted value has no quotes and no " #"
  case "$v" in *\"*|*\'*) echo "env-value: $KEY: unquoted value contains a quote" >&2; exit 2 ;; esac
  if [[ "$v" =~ [[:space:]]# ]]; then echo "env-value: $KEY: unquoted value contains ' #'" >&2; exit 2; fi
fi
printf '%s' "$v"
