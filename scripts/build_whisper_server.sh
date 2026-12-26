#!/bin/bash
# Builds a self-contained whisper-server (static libraries, Metal shaders embedded) into vendor/whisper-server.
# No Homebrew libraries are needed at run time. Uses at most 4 build jobs so the Mac stays responsive.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"; W="$HERE/vendor/whisper.cpp"; mkdir -p "$HERE/vendor"
[ -d "$W" ] || git clone --depth 1 --branch v1.8.2 https://github.com/ggml-org/whisper.cpp "$W" 2>/dev/null || git clone --depth 1 https://github.com/ggml-org/whisper.cpp "$W"
cmake -S "$W" -B "$W/build" -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON -DGGML_NATIVE=OFF -DGGML_OPENMP=OFF -DWHISPER_BUILD_EXAMPLES=ON -DWHISPER_BUILD_TESTS=OFF >/dev/null
nice -n 10 cmake --build "$W/build" --target whisper-server -j 4 >/dev/null
cp "$W/build/bin/whisper-server" "$HERE/vendor/whisper-server"; otool -L "$HERE/vendor/whisper-server" | tail -n +2; ls -la "$HERE/vendor/whisper-server"
