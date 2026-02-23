#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 3 ]]; then
  echo "Usage: $0 <domain> <wordlist_path> <resolvers_path>"
  echo "Example: $0 example.com wl.txt resolvers.txt"
  exit 1
fi

DOMAIN="$1"
WORDLIST="$2"
RESOLVERS="$3"

# 1) Subdomains
./scripts/subfinder.sh -d "$DOMAIN" -w "$WORDLIST" --resolvers "$RESOLVERS"

SUBS="/root/work/results/${DOMAIN}/finalsub.txt"
if [[ ! -f "$SUBS" ]]; then
  echo "[!] Expected subdomains file not found: $SUBS"
  exit 1
fi

# 2) URLs
./scripts/urlsfinder.sh "$DOMAIN" "$SUBS"
JSFILES="/root/work/results/${DOMAIN}_urls/jsfiles.txt"

# 3) Non-CDN report (optional, but useful)
./scripts/originip.sh "$DOMAIN" "$SUBS" 1 || true

# 4) JS sinks/sources scan (if jsfiles exists)
if [[ -s "$JSFILES" ]]; then
  ./scripts/jssinksfinder.sh "$DOMAIN" "$JSFILES"
else
  echo "[i] No jsfiles.txt found or it is empty, skipping jssinks scan."
fi

echo "[✓] Pipeline finished."
