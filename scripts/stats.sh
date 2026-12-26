#!/bin/bash
# How many people download and use Jiyan. Needs the GitHub CLI (gh) logged in as the repo owner.
#  - Jiyan.dmg downloads = installs (roughly)
#  - latest.json downloads = daily update checks: each running copy fetches it about once a day,
#    so the growth per day of the newest release's latest.json count is roughly the daily active users.
#  - views/clones: GitHub keeps only the last 14 days.
# Snapshots are appended to stats/history.csv so you can see the trend.
set -euo pipefail
R="${REPO:-DamirXolnazarov/jiyan}"
cd "$(dirname "$0")/.."; mkdir -p stats
echo "== Downloads per release =="
gh api "repos/$R/releases" --jq '.[] | "\(.tag_name)\t" + ([.assets[] | "\(.name): \(.download_count)"] | join("   "))'
dmg=$(gh api "repos/$R/releases" --jq '[.[].assets[] | select(.name=="Jiyan.dmg") | .download_count] | add // 0')
checks=$(gh api "repos/$R/releases" --jq '[.[].assets[] | select(.name=="latest.json") | .download_count] | add // 0')
v=$(gh api "repos/$R/traffic/views" --jq '"\(.count)\t\(.uniques)"'); c=$(gh api "repos/$R/traffic/clones" --jq '"\(.count)\t\(.uniques)"')
stars=$(gh api "repos/$R" --jq .stargazers_count)
echo; echo "Total app downloads: $dmg    update checks (all time): $checks    stars: $stars"
echo "Last 14 days  page views / unique visitors: $(echo "$v" | tr '\t' ' / ')    clones / unique: $(echo "$c" | tr '\t' ' / ')"
[ -f stats/history.csv ] || echo "date,dmg_downloads,update_checks,stars" > stats/history.csv
prev=$(tail -1 stats/history.csv | cut -d, -f3)
echo "$(date +%F),$dmg,$checks,$stars" >> stats/history.csv
[[ "$prev" =~ ^[0-9]+$ ]] && echo "Update checks since the last snapshot: $((checks - prev))  (≈ copies in use per day, if run daily)"
