#!/usr/bin/env bash
#
# Saves a live EDGAR response as a fixture for test.sh, named by the SHA-256 of
# its URL, the same key filing-trace.sh uses in fixture mode.
#
# Usage: SEC_UA="Your Name you@example.com" tests/record.sh URL [URL ...]

set -euo pipefail

: "${SEC_UA:?set SEC_UA to your name and email first}"
cd "$(dirname "$0")"
mkdir -p fixtures

for url in "$@"; do
    if command -v sha256sum >/dev/null 2>&1; then
        key=$(printf '%s' "$url" | sha256sum | cut -d' ' -f1)
    else
        key=$(printf '%s' "$url" | shasum -a 256 | cut -d' ' -f1)
    fi
    curl -sfL -A "$SEC_UA" -o "fixtures/$key.body" "$url"
    printf '%s\t%s\n' "$key" "$url" >>fixtures/INDEX.tsv
    sleep 0.15
    echo "saved $url"
done
