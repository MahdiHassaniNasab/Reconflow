# ReconFlow

ReconFlow is a modular Bash-based reconnaissance framework for bug bounty and web application security assessments.

It glues together a clean workflow:
1) Subdomain discovery + smart permutations
2) URL discovery (crawl + history)
3) Non-CDN origin hunting + IP outlier reporting
4) JS sink/source scanning (DOM XSS hunting)

## Features
- Passive subdomain enum: subfinder + assetfinder
- Permutations + resolution: massdns
- Live probing: httpx
- URL aggregation: katana, hakrawler, gau, waybackurls
- CDN bypass hints: cdn-ranges + dnsx + outlier IP report
- DOM XSS recon: sink/source patterns over fetched JS

## Project layout
- scripts/            main tools
- docs/workflow.md    recommended pipeline and outputs
- examples/           small example inputs
- install.sh          dependency checker
- run.sh              pipeline runner (optional)

## Quick start
```bash
chmod +x install.sh run.sh
./install.sh
./run.sh example.com /path/to/wordlist.txt /path/to/resolvers.txt
```

## Individual usage
### Subdomains
```bash
./scripts/subfinder.sh -d example.com -w /path/to/wordlist.txt --resolvers /path/to/resolvers.txt
```

### URLs
```bash
./scripts/urlsfinder.sh example.com /root/work/results/example.com/finalsub.txt
```

### Non-CDN + outliers
```bash
./scripts/originip.sh example.com /root/work/results/example.com/finalsub.txt 1
```

### JS sinks/sources
```bash
./scripts/jssinksfinder.sh example.com /root/work/results/example.com_urls/jsfiles.txt
```

## Output defaults
Most scripts default to writing under:
- /root/work/results
- /root/work/non-cdn

You can override:
- OUT_BASE / OUTBASE / OUTPUT_DIR env vars (script-dependent)

## Disclaimer
Use only on targets you have permission to test. You are responsible for your actions.
