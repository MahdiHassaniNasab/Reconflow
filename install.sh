#!/usr/bin/env bash
set -euo pipefail

need() {
  command -v "$1" >/dev/null 2>&1 || return 1
}

REQUIRED=(subfinder assetfinder massdns httpx dnsx katana hakrawler gau waybackurls jq unfurl cdn-ranges python3 curl)

echo "[*] Checking dependencies..."
missing=()
for t in "${REQUIRED[@]}"; do
  if ! need "$t"; then
    missing+=("$t")
  fi
done

if [[ ${#missing[@]} -gt 0 ]]; then
  echo "[!] Missing tools:"
  printf " - %s\n" "${missing[@]}"
  echo
  echo "Install them, then re-run ./install.sh"
  exit 1
fi

echo "[+] All required tools are installed."
