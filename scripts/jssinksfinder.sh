#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "Usage: $0 <domain_name> <path_to_js_urls_file_or_dir>" >&2
  exit 1
fi

DOMAIN="$1"
INPUT_PATH="$2"

# اگر ورودی پوشه بود، jsfiles.txt داخلش رو استفاده کن
if [[ -d "$INPUT_PATH" ]]; then
  if [[ -f "$INPUT_PATH/jsfiles.txt" ]]; then
    JS_FILE_LIST="$INPUT_PATH/jsfiles.txt"
  else
    echo "Given path is a directory. Expected $INPUT_PATH/jsfiles.txt to exist." >&2
    exit 1
  fi
else
  JS_FILE_LIST="$INPUT_PATH"
fi

OUTPUT_DIR="${OUTPUT_DIR:-/root/work/results}"
TMP_DIR="${TMP_DIR:-/tmp/jssinks.$$}"
UA="${UA:-Mozilla/5.0 (compatible; jssinks/1.2)}"
CONNECT_TIMEOUT="${CONNECT_TIMEOUT:-10}"
MAX_TIME="${MAX_TIME:-40}"
MAX_SIZE_BYTES="${MAX_SIZE_BYTES:-3145728}" # 3MB
PARALLEL="${PARALLEL:-6}" # xargs -P

mkdir -p "$OUTPUT_DIR" "$TMP_DIR"

OUT_CSV="${OUTPUT_DIR}/${DOMAIN}_jssinks.csv"
echo "js_url,file_status,sink,pattern,line,match_snippet" > "$OUT_CSV"

# -------------------------
# Regex Patterns (fixed)
# -------------------------
SINK_PATTERNS=$(cat <<'REGEX'
(?i)\b(eval|Function)\s*\(
(?i)\b(setTimeout|setInterval)\s*\(\s*(['"])(?:(?:(?!\2).)|\\\2)+\2
(?i)\bdocument\.(write|writeln)\s*\(
(?i)\b(innerHTML|outerHTML|srcdoc)\s*=
(?i)\binsertAdjacentHTML\s*\(
(?i)\bcreateContextualFragment\s*\(
(?i)\bnew\s+DOMParser\s*\(\s*\)\s*\.parseFromString\s*\(\s*[^,]+,\s*['"]text/html['"]
(?i)\b(setAttribute\s*\(\s*['"](src|href|data)['"]\s*,|\.(src|href|data)\s*=)
(?i)\$\s*\(\s*['"][^'"]+['"]\s*\)\s*\.\s*(html|append|prepend|before|after)\s*\(
REGEX
)

SOURCE_PATTERNS=$(cat <<'REGEX'
(?i)\b(location\.(search|hash|href)|document\.(URL|documentURI|referrer)|window\.name|history\.state|localStorage\.getItem\s*\(|sessionStorage\.getItem\s*\(|URLSearchParams\s*\(|new\s+URL\s*\()
(?i)\baddEventListener\s*\(\s*['"]message['"]
REGEX
)

SINK_REGEX=$(echo "$SINK_PATTERNS"    | grep -v '^#' | sed '/^\s*$/d' | paste -sd'|' -)
SOURCE_REGEX=$(echo "$SOURCE_PATTERNS" | grep -v '^#' | sed '/^\s*$/d' | paste -sd'|' -)

# -------------------------
# Worker script
# -------------------------
WORKER="${TMP_DIR}/worker.sh"
cat > "$WORKER" <<'WRK'
#!/usr/bin/env bash
set -euo pipefail

JSURL="$1"
OUT_CSV="$2"
UA="$3"
CONNECT_TIMEOUT="$4"
MAX_TIME="$5"
MAX_SIZE_BYTES="$6"
SINK_REGEX="$7"
SOURCE_REGEX="$8"
TMP_DIR="${9:-/tmp}"

[[ -z "$JSURL" ]] && exit 0
KEY="$(echo -n "$JSURL" | md5sum | awk '{print $1}')"
JS_PATH="${TMP_DIR}/${KEY}.js"

# Fetch JS
if ! curl -A "$UA" -L --compressed --fail --silent \
     --connect-timeout "$CONNECT_TIMEOUT" --max-time "$MAX_TIME" \
     --max-filesize "$MAX_SIZE_BYTES" "$JSURL" -o "$JS_PATH" \
     2>"${JS_PATH}.curlerr"; then
  ERR="$(head -c 180 "${JS_PATH}.curlerr" 2>/dev/null | tr '\n' ' ' | sed -E 's/\"/\"\"/g')"
  echo "\"${JSURL}\",\"fetch_failed\",\"\",\"\",\"\",\"${ERR}\"" >> "$OUT_CSV"
  exit 0
fi

if [[ ! -s "$JS_PATH" ]]; then
  echo "\"${JSURL}\",\"empty\",\"\",\"\",\"\",\"\"" >> "$OUT_CSV"
  exit 0
fi

STATUS="ok"
HAS_MATCH=0

# --- Scan for SINKs ---
if grep -nEI "$SINK_REGEX" "$JS_PATH" | awk -F: '!seen[$1$2]++ {print}' > "${JS_PATH}.sinks"; then
  if [[ -s "${JS_PATH}.sinks" ]]; then
    HAS_MATCH=1
    while IFS= read -r LINE; do
      LINENO="${LINE%%:*}"
      TEXT="${LINE#*:}"
      SINK_KEY="$(echo "$TEXT" | grep -oiE 'eval|Function|setTimeout|setInterval|document\.write|document\.writeln|innerHTML|outerHTML|srcdoc|insertAdjacentHTML|createContextualFragment|DOMParser|html|append|prepend|before|after|setAttribute|\.src|\.href|\.data' | head -n1 || true)"
      SNIPPET="$(echo "$TEXT" | tr '\t' ' ' | sed -E 's/\s+/ /g' | cut -c1-180)"
      SNIPPET="${SNIPPET//\"/\"\"}"
      echo "\"${JSURL}\",\"${STATUS}\",\"${SINK_KEY}\",\"SINK\",\"${LINENO}\",\"${SNIPPET}\"" >> "$OUT_CSV"
    done < "${JS_PATH}.sinks"
  fi
fi

# --- Scan for SOURCEs ---
if grep -nEI "$SOURCE_REGEX" "$JS_PATH" | awk -F: '!seen[$1$2]++ {print}' > "${JS_PATH}.sources"; then
  if [[ -s "${JS_PATH}.sources" ]]; then
    while IFS= read -r LINE; do
      LINENO="${LINE%%:*}"
      TEXT="${LINE#*:}"
      SRC_KEY="$(echo "$TEXT" | grep -oiE 'location\.search|location\.hash|location\.href|document\.URL|document\.documentURI|document\.referrer|window\.name|history\.state|localStorage|getItem|sessionStorage|URLSearchParams|new URL|addEventListener' | head -n1 || true)"
      SNIPPET="$(echo "$TEXT" | tr '\t' ' ' | sed -E 's/\s+/ /g' | cut -c1-180)"
      SNIPPET="${SNIPPET//\"/\"\"}"
      echo "\"${JSURL}\",\"${STATUS}\",\"${SRC_KEY}\",\"SOURCE\",\"${LINENO}\",\"${SNIPPET}\"" >> "$OUT_CSV"
    done < "${JS_PATH}.sources"
  fi
fi

# If nothing found, mark CLEAN
if [[ $HAS_MATCH -eq 0 ]]; then
  echo "\"${JSURL}\",\"${STATUS}\",\"\",\"CLEAN\",\"\",\"\"" >> "$OUT_CSV"
fi
WRK
chmod +x "$WORKER"

# -------------------------
# Run Scans in Parallel
# -------------------------
echo "[*] Scanning JS files for DOM XSS sinks & sources..."
TOTAL_FILES=$(grep -cv '^\s*$' "$JS_FILE_LIST" || true)
echo "[i] Input list: $JS_FILE_LIST ($TOTAL_FILES urls)"

grep -v '^\s*$' "$JS_FILE_LIST" | sed 's/\r$//' | \
  xargs -I {} -P "$PARALLEL" bash -lc \
  '"$0" "$1" "$2" "$3" "$4" "$5" "$6" "$7" "$8" "$9"' \
  "$WORKER" {} "$OUT_CSV" "$UA" "$CONNECT_TIMEOUT" "$MAX_TIME" "$MAX_SIZE_BYTES" "$SINK_REGEX" "$SOURCE_REGEX" "$TMP_DIR"

# -------------------------
# Summary
# -------------------------
TOTAL_SINKS=$(grep -c ',SINK,' "$OUT_CSV" || true)
TOTAL_SOURCES=$(grep -c ',SOURCE,' "$OUT_CSV" || true)
echo "[summary] scanned_files=${TOTAL_FILES} sinks=${TOTAL_SINKS} sources=${TOTAL_SOURCES}"
echo "[✓] Done. Results CSV: $OUT_CSV"
