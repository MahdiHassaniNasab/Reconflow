# Workflow

Recommended pipeline:

1) Subdomain discovery + permutations
- scripts/subfinder.sh
Outputs (default):
- /root/work/results/<domain>/finalsub.txt

2) URL discovery
- scripts/urlsfinder.sh <domain> /root/work/results/<domain>/finalsub.txt
Outputs (default):
- /root/work/results/<domain>_urls/clean-urls.txt
- /root/work/results/<domain>_urls/urls_with_params.txt
- /root/work/results/<domain>_urls/jsfiles.txt

3) Non-CDN + outlier IP report
- scripts/originip.sh <domain> /root/work/results/<domain>/finalsub.txt 1
Outputs (default):
- /root/work/non-cdn/<domain>/non_cdn_domains.txt
- /root/work/non-cdn/<domain>/outliers_report.txt

4) JS sink/source scan (DOM XSS recon)
- scripts/jssinksfinder.sh <domain> /root/work/results/<domain>_urls/jsfiles.txt
Outputs (default):
- /root/work/results/<domain>_jssinks.csv

Tips:
- Run inside a dedicated VPS/container to avoid messing your host.
- Tune PARALLEL, HTTPX_THREADS, MASSDNS_RATE depending on resources.
- Start conservative on public bug bounty targets to avoid rate limits.
