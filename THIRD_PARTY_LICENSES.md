# Third-party components

Checked 2026-12-26. "Bundled" means shipped inside the app. "Downloaded" means fetched on first run. "Tool" means used only to build or convert.

| Component | Use | License | Notes |
|---|---|---|---|
| whisper.cpp (`whisper-server`) | speech recognition engine, bundled | MIT | https://github.com/ggml-org/whisper.cpp |
| OpenAI Whisper small (multilingual) | speech model, downloaded | MIT | weights from the whisper.cpp Hugging Face repo |
| `navai-uz/whisper-small-uzbek` | Uzbek speech model, converted by `scripts/convert_uz_model.sh` | Apache-2.0 | fine-tune of OpenAI Whisper. Must be hosted by the project (see docs/BLOCKED.md) |
| `islomov/rubaistt_v2_medium` | Uzbek speech model candidate | Apache-2.0 | compared in the benchmark if converted |
| Qwen3-VL 4B Instruct | local brain, downloaded through Ollama | Apache-2.0 | Alibaba Qwen team |
| Ollama | runs the local brain | MIT | https://github.com/ollama/ollama |
| Piper (`piper-tts` 1.9.2) | local voice engine | **GPL-3.0-or-later** | runs as a separate process, not linked into the app. Source: https://github.com/OHF-Voice/piper1-gpl. Distributing it means offering this source |
| Piper voice `en_US-joe-medium` | English voice | CC0 | dataset license CC0 |
| Piper voice `ru_RU-denis-medium` | Russian voice | CC0 | dataset license CC0 |
| espeak-ng (inside Piper) | text to phonemes | GPL-3.0 | same note as Piper |
| Kelpie macOS driver (`KelpieDriver`) | app control: window snapshot with element ids, verified press/type, menus, hard limits. Bundled, unmodified, built from source | Apache-2.0 | https://github.com/HenriGrimm/Kelpie (native/driver-macos). Ideas also taken from Kelpie: half-second audio lookback, clip padding, app-name hint words, schema-constrained actions |
| Stockfish 19 | chess engine, bundled | **GPL-3.0** | separate process, unmodified; source: https://github.com/official-stockfish/Stockfish |
| Lichess cburnett piece images | used only by tests (fetched from lichess1.org) | CC BY-SA 3.0 | not shipped |
| edge-tts | optional online voice, **not bundled** | LGPL-3.0 | off by default; uses an unofficial Microsoft endpoint, so it is not suitable for a public release |
| PyTorch, transformers, openai-whisper | model conversion, tool only | BSD-3, Apache-2.0, MIT | not shipped |
| Apple frameworks (AppKit, WebKit, Speech, Vision, AVFoundation) | system | Apple SDK terms | not redistributed |

**Rejected for the public build**
- `rhasspy/piper-voices` English `ryan`, `hfc_male`: CC BY-NC-SA (non-commercial, share-alike).
- Piper Russian `ruslan`: CC BY-NC-SA.
- Meta MMS-TTS Uzbek and fine-tunes of it: CC BY-NC 4.0.
- `mrmuminov/f5-tts-uzbek`: CC BY-NC 4.0.

**Uzbek voice candidates (not integrated)**: `mrmuminov/Qwen3-TTS-12Hz-0.6B-Uzbek` (Apache-2.0, 2.5 GB, PyTorch) and `Anadilorg/Anadil_Uzbek_TTS` (MIT adapter for VoxCPM2). Both need a Python/PyTorch runtime and were too heavy to bundle in this build.
