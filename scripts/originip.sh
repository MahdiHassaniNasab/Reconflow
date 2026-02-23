#!/bin/bash
set -euo pipefail

# Colors
YELLOW="\e[93m"
CYAN="\e[96m"
RED="\e[1;91m"
GREEN="\e[92m"
RESET="\e[0m"

DOMAIN="${1:-}"
INPUT="${2:-}"
THRESHOLD="${3:-1}"   # Outlier if count <= threshold (default 1)

if [[ -z "$DOMAIN" || -z "$INPUT" ]]; then
  echo -e "${RED}[!] Missing arguments.${RESET}"
  echo -e "${YELLOW}Usage: $0 domain.com subdomain_list.txt [outlier_threshold]${RESET}"
  echo -e "${YELLOW}Example: $0 gama.ir finalsub.txt 1${RESET}"
  exit 1
fi

if [[ ! -f "$INPUT" ]]; then
  echo -e "${RED}[!] File not found:${RESET} $INPUT"
  exit 1
fi

# Deps
for cmd in dnsx jq cdn-ranges python3; do
  command -v "$cmd" >/dev/null 2>&1 || { echo -e "${RED}[!] Missing dependency:${RESET} $cmd"; exit 1; }
done

OUTDIR="/root/work/non-cdn/$DOMAIN"
mkdir -p "$OUTDIR"

OUTPUT="$OUTDIR/non_cdn_domains.txt"
TMPMAP="$OUTDIR/subdomain_ip_map.txt"
REPORT="$OUTDIR/outliers_report.txt"

RANGES_FILE="/tmp/cdn_ranges.txt"
ERR_FILE="/tmp/cdn_ranges.err"

: > "$OUTPUT"
: > "$TMPMAP"
: > "$REPORT"
: > "$ERR_FILE"

echo -e "${CYAN}[*] Started at $(date)${RESET}"

# -----------------------------
# Step 1: CDN ranges (resilient)
# -----------------------------
echo -e "${CYAN}[*] Getting latest CDN ranges...${RESET}"

set +e
cdn-ranges -format txt -output "$RANGES_FILE" >"$ERR_FILE" 2>&1
rc=$?
set -e

if [[ $rc -ne 0 ]]; then
  echo -e "${YELLOW}[!] cdn-ranges failed, retrying without Imperva...${RESET}"
  cdn-ranges -format txt -output "$RANGES_FILE" \
    -providers "akamai,arvancloud,bunny,cachefly,cdn77,cdnetworks,cloudflare,cloudfront,ddos-guard,edgecast,edgenext,edgio,f5,fastly,gcore,leaseweb,limelight" \
    >>"$ERR_FILE" 2>&1 || true
fi

if [[ ! -s "$RANGES_FILE" ]]; then
  echo -e "${RED}[Fatal] CDN ranges empty. Aborting.${RESET}"
  echo -e "${RED}Last errors:${RESET}"
  tail -n 40 "$ERR_FILE" || true
  exit 1
fi

echo -e "${CYAN}[i] CDN ranges loaded: $(wc -l < "$RANGES_FILE") CIDRs${RESET}"

# -----------------------------
# Step 2: Resolve subdomains
# -----------------------------
echo -e "${CYAN}[*] Resolving subdomains...${RESET}"

dnsx -silent -json -l "$INPUT" \
| jq -r 'select(.a!=null) | .host as $h | .a[] | "\($h) \(.)"' \
> "$TMPMAP"

echo -e "${CYAN}[i] Resolved $(wc -l < "$TMPMAP") A-records${RESET}"

if [[ ! -s "$TMPMAP" ]]; then
  echo -e "${RED}[Fatal] No A records resolved. Aborting.${RESET}"
  exit 1
fi

# -----------------------------
# Step 3: Non-CDN detection (python ipaddress)
# -----------------------------
echo -e "${CYAN}[*] Checking which IPs are NOT in CDN ranges (python ipaddress)...${RESET}"

python3 - "$RANGES_FILE" "$TMPMAP" "$OUTPUT" <<'PY'
import sys, ipaddress

ranges_path, map_path, out_path = sys.argv[1], sys.argv[2], sys.argv[3]

nets = []
with open(ranges_path, "r", encoding="utf-8", errors="ignore") as f:
    for line in f:
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        try:
            nets.append(ipaddress.ip_network(line, strict=False))
        except Exception:
            pass

def is_cdn(ip: str) -> bool:
    try:
        ip_obj = ipaddress.ip_address(ip)
    except Exception:
        return False
    for n in nets:
        if ip_obj.version != n.version:
            continue
        if ip_obj in n:
            return True
    return False

out_lines = []
with open(map_path, "r", encoding="utf-8", errors="ignore") as f:
    for line in f:
        parts = line.split()
        if len(parts) < 2:
            continue
        host, ip = parts[0], parts[1]
        if not is_cdn(ip):
            out_lines.append(f"{host} {ip}")

# dedupe
seen = set()
final = []
for l in out_lines:
    if l not in seen:
        seen.add(l)
        final.append(l)

with open(out_path, "w", encoding="utf-8") as f:
    f.write("\n".join(final) + ("\n" if final else ""))

print(f"[i] Non-CDN found: {len(final)}")
PY

# -----------------------------
# Step 4: Outlier detection (in same script)
# -----------------------------
echo -e "${CYAN}[*] Detecting outliers (rare IPs and /24) threshold<=${THRESHOLD}...${RESET}"

# If OUTPUT is empty, still write a report
{
  echo "Domain: $DOMAIN"
  echo "Generated: $(date)"
  echo "Input list: $INPUT"
  echo "Resolved map: $TMPMAP"
  echo "Non-CDN list: $OUTPUT"
  echo "Outlier threshold (<=): $THRESHOLD"
  echo
} >> "$REPORT"

if [[ ! -s "$OUTPUT" ]]; then
  echo "Non-CDN output is empty. Either everything is CDN OR CDN ranges are too broad." >> "$REPORT"
  echo -e "${YELLOW}[i] No non-cdn entries to analyze for outliers.${RESET}"
else
  # Clean (host ipv4) from OUTPUT
  CLEAN="$OUTDIR/.clean_noncdn.txt"
  awk 'NF>=2 && $2 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ {print $1, $2}' "$OUTPUT" > "$CLEAN"

  echo "==============================" >> "$REPORT"
  echo "IP frequency (top)" >> "$REPORT"
  echo "==============================" >> "$REPORT"
  awk '{print $2}' "$CLEAN" | sort | uniq -c | sort -nr | head -n 50 >> "$REPORT"
  echo >> "$REPORT"

  echo "==============================" >> "$REPORT"
  echo "Outlier IPs (count <= $THRESHOLD)" >> "$REPORT"
  echo "==============================" >> "$REPORT"
  awk '{print $2}' "$CLEAN" | sort | uniq -c | awk -v t="$THRESHOLD" '$1<=t{print $2, "count="$1}' | sort >> "$REPORT"
  echo >> "$REPORT"

  echo "==============================" >> "$REPORT"
  echo "Hosts on outlier IPs" >> "$REPORT"
  echo "==============================" >> "$REPORT"
  awk -v t="$THRESHOLD" '
    NR==FNR {cnt[$2]++; next}
    cnt[$2] <= t {printf "%-35s %-16s (ip_count=%d)\n",$1,$2,cnt[$2]}
  ' "$CLEAN" "$CLEAN" >> "$REPORT"
  echo >> "$REPORT"

  echo "==============================" >> "$REPORT"
  echo "/24 frequency (top)" >> "$REPORT"
  echo "==============================" >> "$REPORT"
  awk '{
    split($2,o,".");
    print o[1]"."o[2]"."o[3]".0/24"
  }' "$CLEAN" | sort | uniq -c | sort -nr | head -n 50 >> "$REPORT"
  echo >> "$REPORT"

  echo "==============================" >> "$REPORT"
  echo "Hosts in outlier /24 (count <= $THRESHOLD)" >> "$REPORT"
  echo "==============================" >> "$REPORT"
  awk -v t="$THRESHOLD" '
    function to24(ip, o){ split(ip,o,"."); return o[1]"."o[2]"."o[3]".0/24" }
    NR==FNR {r=to24($2); r24cnt[r]++; next}
    {
      r=to24($2)
      if (r24cnt[r] <= t)
        printf "%-35s %-16s %-18s (r24_count=%d)\n",$1,$2,r,r24cnt[r]
    }
  ' "$CLEAN" "$CLEAN" >> "$REPORT"

  rm -f "$CLEAN"
fi

echo -e "${GREEN}[+] Done.${RESET}"
echo -e "${YELLOW}[i] Map saved to:${RESET} $TMPMAP"
echo -e "${YELLOW}[i] Non-CDN saved to:${RESET} $OUTPUT"
echo -e "${YELLOW}[i] Outliers report:${RESET} $REPORT"
