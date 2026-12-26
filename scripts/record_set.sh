#!/bin/bash
# Record the 50 benchmark commands. For each one: read the text, press Enter, say it, press Enter again.
# Files go to benchmark/recordings/<id>.wav (16 kHz mono). Already-recorded ids are skipped, so you can stop and resume.
# Needs ffmpeg (brew install ffmpeg) and microphone permission for your Terminal.
cd "$(dirname "$0")/.."; mkdir -p benchmark/recordings
python3 - <<'PY' | while IFS=$'\t' read -r id lang text; do
import csv
for r in csv.DictReader(open("benchmark/commands_uz_50.csv", encoding="utf-8")): print(f"{r['id']}\t{r['lang']}\t{r['text']}")
PY
  out="benchmark/recordings/$id.wav"; [ -f "$out" ] && continue
  while true; do
    echo; echo "[$id/50] ($lang)   >>>  $text"; read -r -p "Enter = start recording " _
    ffmpeg -loglevel error -y -f avfoundation -i ":default" -ar 16000 -ac 1 "$out" </dev/null & PID=$!
    read -r -p "recording... Enter = stop " _; kill -INT $PID 2>/dev/null; wait $PID 2>/dev/null
    read -r -p "keep it? [Y/n] " k; [ "$k" = "n" ] || break
  done
done
echo "Done. Run: .venv/bin/python benchmark/run_benchmark.py --audio benchmark/recordings --models multi,uz-small"
