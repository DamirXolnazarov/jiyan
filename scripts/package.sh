#!/bin/bash
# Build dist/Jiyan.dmg with everything the app needs inside it (no Python, Node or Ollama to install by hand).
# Models (speech, brain) are NOT inside the dmg: the first-run Setup downloads them with progress.
#
# Signing: with a Developer ID, run   SIGN_ID="Developer ID Application: Name (TEAMID)" scripts/package.sh
# and then notarize (see docs/RELEASE.md). Without SIGN_ID the app is ad-hoc signed and users must right-click, Open once.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"; cd "$HERE"
APP="app/build/Jiyan.app"; RES="$APP/Contents/Resources"
app/build.sh
mkdir -p "$RES/bin/lib" "$RES/ollama"

# 1) whisper.cpp server: a static build with Metal embedded (scripts/build_whisper_server.sh), no Homebrew libraries
[ -x vendor/whisper-server ] || scripts/build_whisper_server.sh
cp vendor/whisper-server "$RES/bin/whisper-server"

# chess engine (Stockfish, GPL-3.0, separate process; only system libraries)
cp "$(command -v stockfish || echo /opt/homebrew/bin/stockfish)" "$RES/bin/stockfish"

# 2) local brain engine (Ollama, MIT). Models live in Application Support, not in the app.
cp -R /Applications/Ollama.app/Contents/Resources/. "$RES/ollama/"

# 3) text-to-speech: a relocatable Python with Piper (GPL-3.0, separate process) and nothing else
# the standalone Python itself (not a venv, whose links point outside the app)
PYBIN="$(cd / && uv python find --system 3.12 2>/dev/null || uv python find 3.12)"
PYHOME="$(dirname "$(dirname "$(python3 -c "import os,sys;print(os.path.realpath(sys.argv[1]))" "$PYBIN")")")"
rm -rf "$RES/tts-python"; cp -R "$PYHOME" "$RES/tts-python"
uv pip install -q --python "$RES/tts-python/bin/python3" --break-system-packages piper-tts
find "$RES/tts-python" -name "__pycache__" -type d -prune -exec rm -rf {} + 2>/dev/null; find "$RES/tts-python" -type d \( -name test -o -name tests -o -name idle_test \) -prune -exec rm -rf {} + 2>/dev/null || true

# 4) licenses
cp LICENSE THIRD_PARTY_LICENSES.md "$RES/"

# 5) sign (inside-out) and build the dmg
# Release builds are ad-hoc signed (a local development certificate means nothing on other Macs). With a Developer ID set SIGN_ID.
ID="${SIGN_ID:--}"
find "$RES" -type f \( -name "*.dylib" -o -name "*.so" -o -perm +111 \) -exec codesign --force --sign "$ID" {} \; 2>/dev/null || true
codesign --force --deep --sign "$ID" ${SIGN_ID:+--options runtime} "$APP"
mkdir -p dist; rm -f dist/Jiyan.dmg
STAGE="$(mktemp -d)"; cp -R "$APP" "$STAGE/"; ln -s /Applications "$STAGE/Applications"
hdiutil create -volname Jiyan -srcfolder "$STAGE" -ov -format UDZO dist/Jiyan.dmg >/dev/null
rm -rf "$STAGE"; ls -la dist/Jiyan.dmg
