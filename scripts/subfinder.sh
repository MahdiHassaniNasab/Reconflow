#!/usr/bin/env bash
# subfinder.sh — Passive→Resolve→Permute (sed-less suffix trim; no 'unterminated s')
# Requires: subfinder, assetfinder, massdns, httpx
# Default OUTDIR: /root/work/results/<domain>

set -Eeuo pipefail
shopt -s lastpipe

# ---------- Config ----------
DOMAIN=""
WORDLIST=""
: "${OUTBASE:=/root/work/results}"
OUTDIR=""
RESOLVERS_DEFAULT="../wl/resolvers.txt"   # همان مسیر خودت

# massdns/httpx
: "${MASSDNS_RATE:=15000}"
: "${HTTPX_THREADS:=50}"
: "${HTTPX_MC:=200,204,301,302,307,308}"
: "${HTTPX_TIMEOUT:=10}"
: "${HTTPX_RETRIES:=2}"

log(){ printf "[*] %s\n" "$*"; }
err(){ printf "[!] %s\n" "$*" >&2; }
dedupe_sort(){ LC_ALL=C sort -u; }
need(){ command -v "$1" >/dev/null 2>&1 || { err "missing tool: $1"; exit 1; }; }

# ---------- Args ----------
while [[ $# -gt 0 ]]; do
  case "$1" in
    -d|--domain) DOMAIN="$2"; shift 2;;
    -w|--wordlist) WORDLIST="$2"; shift 2;;
    --resolvers) RESOLVERS_DEFAULT="$2"; shift 2;;
    -o|--outdir) OUTDIR="$2"; shift 2;;
    --outbase) OUTBASE="$2"; shift 2;;
    -h|--help)
      cat <<EOF
Usage: $0 -d <domain> -w <wordlist> [--resolvers <path>] [-o <outdir>]
Defaults: OUTDIR=/root/work/results/<domain>  resolvers=\$RESOLVERS or $RESOLVERS_DEFAULT
EOF
      exit 0;;
    *) err "unknown option: $1"; exit 1;;
  esac
done

[[ -n "$DOMAIN" && -n "$WORDLIST" ]] || { err "please provide --domain and --wordlist"; exit 1; }
[[ -f "$WORDLIST" ]] || { err "wordlist not found: $WORDLIST"; exit 1; }

RESOLVERS="${RESOLVERS:-$RESOLVERS_DEFAULT}"
[[ -f "$RESOLVERS" ]] || { err "resolvers not found: $RESOLVERS"; exit 1; }

OUTDIR="${OUTDIR:-${OUTBASE%/}/$DOMAIN}"
mkdir -p "$OUTDIR"

need subfinder; need assetfinder; need massdns; need httpx

# ---------- Tmp ----------
TMPDIR="$(mktemp -d)"
trap 'rm -rf "$TMPDIR"' EXIT

log "Target: $DOMAIN"
log "Outdir: $OUTDIR"
log "Resolvers: $RESOLVERS"

# ---------- 1) Passive ----------
log "Passive collection via subfinder + assetfinder"
subfinder -d "$DOMAIN" -silent 2>/dev/null | dedupe_sort > "$TMPDIR/subfinder.txt"
assetfinder --subs-only "$DOMAIN" 2>/dev/null | grep -F ".$DOMAIN" | dedupe_sort > "$TMPDIR/assetfinder.txt"
cat "$TMPDIR/subfinder.txt" "$TMPDIR/assetfinder.txt" | dedupe_sort > "$TMPDIR/passive_subs.txt"

# ---------- 2) HTTP triage ----------
log "HTTP probing passives (httpx)"
httpx -l "$TMPDIR/passive_subs.txt" -silent > "$OUTDIR/passive_live.txt" || true

# ---------- helper: strip '.$DOMAIN' at END (no regex) ----------
strip_suffix_end() {
  # stdin -> stdout, اگر انتهای خط '.$DOMAIN' بود، حذف می‌کند (بدون regex)
  awk -v d=".$DOMAIN" '{
    L=length($0); DL=length(d);
    if (L>=DL && substr($0, L-DL+1, DL)==d) print substr($0,1,L-DL);
    else print
  }'
}

# ---------- 3) Tokens from live passives (NO sed regex) ----------
log "Extracting tokens from live passives"
# حذف http:// و https:// بدون -E
sed 's#http://##g;s#https://##g' "$OUTDIR/passive_live.txt" \
  | strip_suffix_end \
  | dedupe_sort > "$TMPDIR/found_alive_parts.raw.txt"

tr '.' '\n' < "$TMPDIR/found_alive_parts.raw.txt" \
  | sed '/^$/d' \
  | dedupe_sort > "$TMPDIR/found_alive_tokens.txt"

# ---------- 4) First-round permutations ----------
log "Generating first-round permutations"
PERM1="$TMPDIR/${DOMAIN}_permute.txt"; : > "$PERM1"
while read -r x; do
  [[ -n "$x" ]] || continue
  echo "${x}.${DOMAIN}"
  while read -r f; do
    [[ -n "$f" ]] || continue
    echo "${x}-${x}.${DOMAIN}"
    echo "${x}.${x}.${DOMAIN}"
    echo "${x}.${f}.${DOMAIN}"
    echo "${f}.${x}.${DOMAIN}"
    echo "${x}-${f}.${DOMAIN}"
    echo "${f}-${x}.${DOMAIN}"
    echo "${f}${x}.${DOMAIN}"
    echo "${x}${f}.${DOMAIN}"
    echo "${f}.${x}-${f}.${DOMAIN}"
    echo "${x}.${f}-${x}.${DOMAIN}"
  done < "$TMPDIR/found_alive_tokens.txt"
done < "$WORDLIST" | grep -F ".${DOMAIN}" | dedupe_sort > "$PERM1"

# ---------- 5) MassDNS perms ----------
log "Resolving permutations (massdns)"
massdns -r "$RESOLVERS" -t A -o S -w "$TMPDIR/massdns_raw.txt" -s "$MASSDNS_RATE" "$PERM1" 2>/dev/null || true
awk '/ A | AAAA / {gsub(/\.$/,"",$1); print $1}' "$TMPDIR/massdns_raw.txt" | dedupe_sort > "$OUTDIR/alive_permutations.txt"

# ---------- 6) Tokens from alive perms (NO sed regex) ----------
strip_suffix_end < "$OUTDIR/alive_permutations.txt" | dedupe_sort > "$TMPDIR/massdns_alive_parts.raw.txt"
tr '.' '\n' < "$TMPDIR/massdns_alive_parts.raw.txt" | sed '/^$/d' | dedupe_sort > "$TMPDIR/massdns_alive_tokens.txt"

# ---------- 7) Second-round permutations ----------
log "Generating second-round permutations"
PERM2="$TMPDIR/${DOMAIN}_repermute.txt"; : > "$PERM2"
while read -r x; do
  [[ -n "$x" ]] || continue
  echo "${x}.${DOMAIN}"
  while read -r f; do
    [[ -n "$f" ]] || continue
    echo "${x}-${x}.${DOMAIN}"
    echo "${x}.${x}.${DOMAIN}"
    echo "${x}.${f}.${DOMAIN}"
    echo "${f}.${x}.${DOMAIN}"
    echo "${x}-${f}.${DOMAIN}"
    echo "${f}-${x}.${DOMAIN}"
    echo "${f}${x}.${DOMAIN}"
    echo "${x}${f}.${DOMAIN}"
    echo "${x}-${f}-${x}.${DOMAIN}"
    echo "${f}-${x}-${f}.${DOMAIN}"
  done < "$TMPDIR/massdns_alive_tokens.txt"
done < "$WORDLIST" | grep -F ".${DOMAIN}" | dedupe_sort > "$PERM2"

# ---------- 8) Resolve re-perms ----------
log "Resolving re-permutations (massdns)"
massdns -r "$RESOLVERS" -t A -o S -w "$TMPDIR/massdns_re_raw.txt" -s "$MASSDNS_RATE" "$PERM2" 2>/dev/null || true
awk '/ A | AAAA / {gsub(/\.$/,"",$1); print $1}' "$TMPDIR/massdns_re_raw.txt" | dedupe_sort > "$OUTDIR/repermuted_alive.txt"

# ---------- 9) HTTP probe re-perms ----------
log "HTTP probing re-permutations (httpx)"
httpx -l "$OUTDIR/repermuted_alive.txt" -silent > "$OUTDIR/repermuted_httpx_alive.txt" || true

# ---------- 10) Final merge ----------
log "Combining results into finalsub.txt"
cat "$OUTDIR/passive_live.txt" "$OUTDIR/repermuted_httpx_alive.txt" \
  | sed 's#http://##g;s#https://##g' \
  | tr '[:upper:]' '[:lower:]' \
  | dedupe_sort > "$OUTDIR/finalsub.txt"

log "[+] Done. Results in $OUTDIR"
log "    passive_live.txt"
log "    alive_permutations.txt"
log "    repermuted_alive.txt"
log "    repermuted_httpx_alive.txt"
log "    finalsub.txt"
