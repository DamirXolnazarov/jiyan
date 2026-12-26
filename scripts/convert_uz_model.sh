#!/bin/bash
# Convert a Hugging Face Whisper fine-tune to a quantized whisper.cpp (ggml) file in Application Support.
# Usage: scripts/convert_uz_model.sh <hf-repo> <output-name> <quant: q5_0|q5_1|q8_0>
#   e.g. scripts/convert_uz_model.sh navai-uz/whisper-small-uzbek ggml-uz-small-q5_1.bin q5_1
# Needs: ~/jiyan/.venv with torch, transformers, openai-whisper, huggingface_hub; whisper-quantize (brew whisper-cpp).
# Peak memory is about 3x the model size: do not run it next to heavy apps on a 16 GB Mac.
set -euo pipefail
REPO="$1"; OUT="$2"; Q="${3:-q5_1}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"; PY="$HERE/.venv/bin/python"
DEST="$HOME/Library/Application Support/Jiyan/models"; TMP="$(mktemp -d)"; mkdir -p "$DEST"
# the free-memory guard: refuse to start when the Mac is already under pressure
FREE=$(memory_pressure | awk '/free percentage/ {gsub("%","",$5); print $5}')
[ "${FREE:-0}" -lt 35 ] && { echo "Only ${FREE}% memory free; close apps first."; exit 2; }
"$PY" - "$REPO" "$TMP/model" <<'PYEOF'
import sys
from huggingface_hub import snapshot_download
snapshot_download(sys.argv[1], local_dir=sys.argv[2], allow_patterns=["*.json", "*.txt", "model.safetensors", "pytorch_model.bin", "added_tokens.json", "merges.txt"])
PYEOF
SITE="$("$PY" -c 'import whisper,os;print(os.path.dirname(os.path.dirname(whisper.__file__)))')"
mkdir -p "$TMP/out"
[ -f "$HERE/scripts/convert-h5-to-ggml.py" ] || curl -sL -o "$HERE/scripts/convert-h5-to-ggml.py" https://raw.githubusercontent.com/ggerganov/whisper.cpp/master/models/convert-h5-to-ggml.py
nice -n 10 "$PY" "$HERE/scripts/convert-h5-to-ggml.py" "$TMP/model" "$SITE" "$TMP/out"
whisper-quantize "$TMP/out/ggml-model.bin" "$DEST/$OUT" "$Q"
rm -rf "$TMP"; ls -la "$DEST/$OUT"
