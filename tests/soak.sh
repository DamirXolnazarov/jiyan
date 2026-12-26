#!/bin/bash
# Soak test for the "unexplained quit": run the app idle and log pid/CPU/memory every 30 s.
# Usage: tests/soak.sh <minutes>   (stops the app at the end; refuses to run when memory is already tight)
MIN="${1:-10}"; APP="$(cd "$(dirname "$0")/.." && pwd)/app/build/Jiyan.app"
FREE=$(memory_pressure | awk '/free percentage/ {gsub("%","",$5); print $5}'); [ "${FREE:-0}" -lt 40 ] && { echo "only ${FREE}% memory free; not starting"; exit 2; }
DATA="$(mktemp -d)"; echo '{"onboarded": true}' > "$DATA/settings.json"
open -n --env JIYAN_DATA="$DATA" "$APP"; sleep 6
PID=$(pgrep -x Jiyan | head -1); [ -z "$PID" ] && { echo "app did not start"; exit 1; }
END=$(( $(date +%s) + MIN*60 )); echo "pid $PID for $MIN min"
while [ "$(date +%s)" -lt "$END" ]; do
  kill -0 "$PID" 2>/dev/null || { echo "$(date +%T) QUIT: process $PID is gone"; exit 1; }
  ps -o %cpu=,rss= -p "$PID" | awk -v t="$(date +%T)" '{printf "%s cpu=%s%% rss=%dMB\n", t, $1, $2/1024}'; sleep 30
done
echo "survived $MIN min"; kill "$PID"
