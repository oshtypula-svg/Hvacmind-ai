#!/usr/bin/env bash
# Fails if anything that looks like a real secret is in the repository or in a built app.
#   scripts/check-secrets.sh            # scan tracked files
#   scripts/check-secrets.sh <path>     # scan a build product (e.g. HVACMind.app) byte-for-byte
set -euo pipefail

PATTERNS=(
  'sk-ant-[A-Za-z0-9_-]{20,}'                                  # Anthropic API key
  'sk-(proj-)?[A-Za-z0-9]{32,}'                                # OpenAI-style key
  'sb_secret_[A-Za-z0-9_-]{16,}'                               # Supabase secret key
  'eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]*c2VydmljZV9yb2xl'   # legacy service_role JWT ("service_role" in payload)
  '-----BEGIN ([A-Z]+ )?PRIVATE KEY-----'                      # private keys
  'AKIA[0-9A-Z]{16}'                                           # AWS access key
)
REGEX="$(IFS='|'; echo "${PATTERNS[*]}")"

if [ $# -gt 0 ]; then
  if grep -rEaoh "$REGEX" "$1" >/tmp/secret-hits.txt 2>/dev/null; then
    echo "Possible secret found in build product $1:" >&2
    sed -E 's/(.{12}).*/\1… (redacted)/' /tmp/secret-hits.txt | sort -u >&2
    exit 1
  fi
  echo "No secrets found in $1"
  exit 0
fi

cd "$(git rev-parse --show-toplevel)"
hits=$(git ls-files -z | xargs -0 grep -nEI "$REGEX" -- 2>/dev/null | grep -v '^scripts/check-secrets.sh:' || true)
if [ -n "$hits" ]; then
  echo "Possible secret committed:" >&2
  echo "$hits" | cut -d: -f1,2 >&2
  exit 1
fi
echo "No secrets found in tracked files"
