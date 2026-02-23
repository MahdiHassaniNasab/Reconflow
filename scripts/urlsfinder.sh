#!/usr/bin/env bash
# urlsfinder.sh - find & aggregate URLs from live subdomains
# Usage: ./urlsfinder.sh <output_folder_name> <subdomains_file>
# Requires: httpx, katana, hakrawler, gau, waybackurls, jq, unfurl

set -euo pipefail
IFS=$'\n\t'

# ---------- config ----------
DEP_PROGS=(httpx katana hakrawler gau waybackurls jq unfurl)
DEFAULT_KATANA_DEPTH=3
HTTPX_THREADS=50
GAU_THREADS=30
OUT_BASE="${OUT_BASE:-/root/work/results}"
# ----------------------------

die() { echo "ERROR: $*" >&2; exit 1; }
warn() { echo "WARN: $*" >&2; }

if [ $# -ne 2 ]; then
  echo "Usage: $0 <output_folder_name> <subdomains_file>"
  exit 1
fi

OUT_FOLDER_NAME="$1"
SUBDOMAINS_FILE="$2"
OUT_PATH="${OUT_BASE}/${OUT_FOLDER_NAME}_urls"

# check subdomains file
if [ ! -f "$SUBDOMAINS_FILE" ]; then
  die "Subdomains file not found: $SUBDOMAINS_FILE"
fi

# check dependencies
missing=()
for p in "${DEP_PROGS[@]}"; do
  if ! command -v "$p" >/dev/null 2>&1; then
    missing+=("$p")
  fi
done
if [ "${#missing[@]}" -gt 0 ]; then
  echo "The following required programs are missing: ${missing[*]}"
  echo "Please install them and re-run."
  exit 2
fi

# make output dir
mkdir -p "$OUT_PATH"

# create tempfiles and ensure cleanup
TMPDIR="$(mktemp -d)"
trap 'rm -rf "$TMPDIR"' EXIT

LIVE_FILE="$OUT_PATH/live.txt"
KATANA_FILE="$OUT_PATH/katana.txt"
KATANA_QURL="$OUT_PATH/katana_qurl.txt"
KATANA_JSON="$OUT_PATH/katana_forms.jsonl"
KATANA_FORM_GET="$OUT_PATH/katana_form_get.txt"
GAU_FILE="$OUT_PATH/gau.txt"
MERGED="$OUT_PATH/merged.txt"
CLEAN_URLS="$OUT_PATH/clean-urls.txt"
URLS_WITH_PARAMS="$OUT_PATH/urls_with_params.txt"
PARAM_KEYS="$OUT_PATH/param_keys.txt"
JSFILES="$OUT_PATH/jsfiles.txt"
PATH_WORDS="$OUT_PATH/path_words.txt"

echo "[*] Normalizing input file and building canonical list..."
NORM_IN="$TMPDIR/normalized_input.txt"
> "$NORM_IN"
while IFS= read -r line || [ -n "${line-}" ]; do
  # strip CR and trim whitespace
  l="$(printf '%s' "$line" | tr -d '\r' | sed -E 's/^[[:space:]]+//;s/[[:space:]]+$//')"
  [ -z "$l" ] && continue
  # skip comments
  case "$l" in
    \#*) continue ;;
  esac
  # if already has scheme, keep; else prepend https://
  if printf '%s' "$l" | grep -qE '^https?://'; then
    echo "$l"
  else
    # remove any leading '//' or duplicated slashes
    l2="$(printf '%s' "$l" | sed -E 's#^/*##')"
    echo "https://$l2"
  fi
done < "$SUBDOMAINS_FILE" | sort -u > "$NORM_IN"

if [ ! -s "$NORM_IN" ]; then
  die "No valid input URLs after normalization."
fi

echo "[*] Probing normalized URLs with httpx (to find truly live endpoints)..."
HTTPX_OUT="$TMPDIR/httpx_out.txt"
if cat "$NORM_IN" | httpx -silent -threads "$HTTPX_THREADS" -status-code > "$HTTPX_OUT" 2>/dev/null; then
  # extract first column (the URL) and ensure uniqueness
  awk '{print $1}' "$HTTPX_OUT" | sed '/^\s*$/d' | sort -u > "$LIVE_FILE"
else
  warn "httpx failed or produced no output; falling back to normalized list for crawlers"
  cp "$NORM_IN" "$LIVE_FILE"
fi

if [ ! -s "$LIVE_FILE" ]; then
  warn "No live hosts discovered by httpx; using normalized input as live list"
  cp "$NORM_IN" "$LIVE_FILE"
fi

echo "[*] Crawling with katana (depth=${DEFAULT_KATANA_DEPTH})..."
katana -list "$LIVE_FILE" -depth "$DEFAULT_KATANA_DEPTH" -kf -silent -o "$KATANA_FILE" || true

echo "[*] Crawling with hakrawler (including subdomains if supported)..."
# Some hakrawler builds accept -subs; if yours doesn't, it will ignore and still run.
# Use full URLs as input (-u) and enable -subs where available to include subdomain redirects.
if hakrawler --help 2>&1 | grep -q -- '-subs'; then
  cat "$LIVE_FILE" | hakrawler -d "$DEFAULT_KATANA_DEPTH" -u -subs >> "$KATANA_FILE" 2>/dev/null || true
else
  cat "$LIVE_FILE" | hakrawler -d "$DEFAULT_KATANA_DEPTH" -u >> "$KATANA_FILE" 2>/dev/null || true
fi

echo "[*] Collecting query URLs discovered by katana..."
katana -list "$LIVE_FILE" -depth "$DEFAULT_KATANA_DEPTH" -kf -silent -f qurl -o "$KATANA_QURL" || true

echo "[*] Extracting GET forms (katana -fx) and synthesizing form URLs..."
katana -list "$LIVE_FILE" -depth "$DEFAULT_KATANA_DEPTH" -kf -silent -fx -j -o "$KATANA_JSON" || true

if command -v jq >/dev/null 2>&1 && [ -s "$KATANA_JSON" ]; then
  jq -r '
    def base(u):
      (u | capture("^(?<scheme>https?)://(?<host>[^/]+)(?<path>/.*)?")) // {"scheme":"https","host":u,"path":"/"};
    def dirname(p):
      if p == null or p == "" then "/" else
        (p | sub("/+$";"") | sub("/[^/]*$";"") | if . == "" then "/" else . end)
      end;
    def abs_action(action; u):
      if (action|tostring) | test("^(?i)https?://") then action
      else
        (base(u)) as $b
        | ( (if (action|tostring|startswith("/")) then ("/" + (action|tostring|ltrimstr("/"))) else (dirname($b.path) + "/" + (action|tostring)) end)
            | gsub("/+";"/")) as $p
        | "\($b.scheme)://\($b.host)\($p)"
      end;

    select(.type=="form") as $f
    | ($f.form.method // "GET" | ascii_downcase) as $m
    | select($m=="get")
    | ($f.form.action // .url // "") as $action
    | ($f.url // .url // "") as $base
    | abs_action($action; $base) as $abs
    | ($f.form.inputs // [])
    | map(select(.name and (.name|length>0)) | (.name + "="))
    | if length>0 then ($abs + "?" + (join("&"))) else empty end
  ' "$KATANA_JSON" 2>/dev/null | sort -u > "$KATANA_FORM_GET" || true
else
  : > "$KATANA_FORM_GET"
fi

echo "[*] Fetching historical URLs from gau and waybackurls..."
# gau/waybackurls may produce duplicates; appended to GAU_FILE
cat "$LIVE_FILE" | gau --threads "$GAU_THREADS" > "$GAU_FILE" 2>/dev/null || true
cat "$LIVE_FILE" | waybackurls >> "$GAU_FILE" 2>/dev/null || true

echo "[*] Merging & deduplicating URLs..."
cat "$KATANA_FILE" "$GAU_FILE" "$KATANA_QURL" "$KATANA_FORM_GET" \
  | sed '/^\s*$/d' \
  | sort -u > "$MERGED"

echo "[*] Filtering out static file extensions..."
# case-insensitive and ignore query strings for extension check
grep -Eiv '\.(css|js|png|jpg|jpeg|gif|svg|ico|woff2?|ttf|eot|pdf|zip|tar|gz|mp4|mp3|webp)(\?.*)?$' \
  "$MERGED" > "$CLEAN_URLS" || true

echo "[*] Extracting URLs with query parameters (normalized)..."
grep -F '?' "$CLEAN_URLS" \
  | awk -F'?' '{
      base = $1;
      q = $2;
      n = split(q, params, "&");
      keys = "";
      for (i=1;i<=n;i++) {
        split(params[i], kv, "=");
        key = kv[1];
        if (key != "") {
          if (keys == "") keys = key "="; else keys = keys "&" key "=";
        }
      }
      if (keys != "") print base "?" keys;
  }' \
  | sort -u > "$URLS_WITH_PARAMS" || true

echo "[*] Extracting unique parameter keys..."
grep -F '?' "$CLEAN_URLS" \
  | sed -E 's/.*\?(.*)/\1/' \
  | tr '&' '\n' \
  | sed -E 's/=.*//' \
  | grep -v '^$' \
  | sort -u > "$PARAM_KEYS" || true

echo "[*] Extracting JS file URLs..."
grep -Ei '\.js(\?.*)?$' "$MERGED" | sort -u > "$JSFILES" || true

echo "[*] Extracting tokens from URL paths (unfurl)..."
cat "$CLEAN_URLS" | unfurl paths | sed '/^\s*$/d' | sort -u > "$PATH_WORDS" || true

echo "[+] Done!"
echo " - Live subdomains        : $LIVE_FILE"
echo " - Crawled URLs           : $KATANA_FILE"
echo " - Historical URLs        : $GAU_FILE"
echo " - Merged + deduped       : $MERGED"
echo " - Clean URLs             : $CLEAN_URLS"
echo " - URLs with params       : $URLS_WITH_PARAMS"
echo " - Extracted param keys   : $PARAM_KEYS"
echo " - JS file URLs           : $JSFILES"
echo " - Path-based tokens      : $PATH_WORDS"
