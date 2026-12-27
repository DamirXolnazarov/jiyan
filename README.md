<p align="center"><img src="docs/assets/icon.png" width="128" alt="Jiyan icon: a lowercase j with a green dot"></p>

# Jiyan

**Website and download: https://getjiyan.vercel.app**

A voice assistant for the Mac, for people whose work is scattered across tabs and apps. It speaks **English**, **Uzbek** and **Russian**, and runs on your Mac, for free, by default.

Hold **Option+Space** (or clap twice, or say "Jiyan"), say what you want, let go.

**What it does**
- **Your day:** the first time you open it each day it tells you what is overdue, what is due this week and what is on your list. Say "good morning" any time.
- **Tasks, deadlines, applications, reflections:** "add deadline Science fair on March 3", "what's due this week". Reminders before each deadline.
- **Finds files even when you don't know the name:** "find the Hail Mary movie" finds a 2-hour video in Downloads; "search for my business textbook" shows it in Finder and asks if it should open it.
- **Controls your Mac:** opens and closes apps, folders and sites, presses buttons, types, scrolls, takes a photo, plays a YouTube video.
- **Reads for you:** your screen, a document, a web page. Researches a competition or program and pulls out the deadlines and steps.
- **Email outreach:** counts unread mail and replies to your cold emails (through Apple Mail), reminds you of follow-ups, and can have ChatGPT (in your Chrome) write the next batch, saved as drafts. It never sends.
- **Telegram:** “text Aziz I can't come tonight” writes it and asks “Send it?”; say yes.
- **Your evening:** “I'm done for today” tells you what's still due; “open it”, “read me the last paragraph” (highlighted on screen), “wake me at 7:30”.
- **Interrupt any time:** talk over it loudly, clap twice, or hold Option+Space.
- **Chess:** reads the board on Lichess or Chess.com and tells you the best move (Stockfish).
- **Learns you:** "when I say study mode, open Notion and close Telegram". The screen shows the commands you use most.

> Status: pre-release, built for one person first. See `docs/REPORT.md` for exactly what works, what is untested and what is blocked.

## What is different

- **Uzbek speech works locally.** A fine-tuned Whisper model (Apache-2.0) runs on the Mac through whisper.cpp. No account, no key, no upload.
- **Common commands need no AI model.** About 30 everyday commands (open an app, volume, shortcuts, tasks, reminders) are handled by a small rule-based router in milliseconds, in Uzbek (Latin and Cyrillic), Russian and English.
- **The brain is local by default** (Qwen3-VL 4B through Ollama). Claude is an optional online brain that uses your own account and is clearly labelled.
- **Safe by construction.** Jiyan can only do actions from a fixed list. Sending and deleting wait for your OK: say “yes” (or click). Anything suggested by text on a web page or the screen still needs a click, so a page can't talk Jiyan into acting. It never types passwords, pays, or submits applications.

## Privacy

Local-only mode is on by default: voice, screen and text stay on the Mac. Turning on the online brain or the online voice is a separate switch, and before a screenshot or page text is sent anywhere, Jiyan shows it to you and names the destination. The only thing Jiyan sends on its own is a daily update check: it downloads a small `latest.json` from this repository's newest GitHub release, with no ID and nothing about you or your usage (GitHub counts the download, which tells the author roughly how many copies are in use). Turn it off in Settings → "Check for updates". A **Stop** button and the global hotkey **Control+Option+Command+.** cancel everything at once. The menu bar shows when the microphone is muted, and muting really stops the audio engine.

## Requirements

- Mac with Apple Silicon, macOS 14 or later, 16 GB memory recommended.
- About 5 GB of disk for models (downloaded on first run, with progress).

## Install (when a release exists)

Open `Jiyan.dmg`, drag Jiyan to Applications, right-click, Open the first time (the build is not notarized yet). The first-run screen explains each permission and downloads the models.

## Build from source

```
git clone <this repo> && cd jiyan
app/build.sh                    # builds app/build/Jiyan.app
scripts/package.sh              # builds dist/Jiyan.dmg with everything bundled
python3 tests/run_router.py     # router tests (no model needed)
python3 tests/run_agent.py      # safety tests with the local model
python3 tests/run_fill_test.py  # form-filling safety test (needs Chrome)
```

Models are not in the repository. `scripts/convert_uz_model.sh <hf-repo> <name> <quant>` converts a Hugging Face Whisper fine-tune into the format Jiyan loads.

## Limitations (honest list)

- The local 4B brain is weak in Uzbek and slow (seconds per answer). That is why common commands bypass it. For better answers switch to Claude in Settings (online).
- There is **no local Uzbek voice** with a redistributable license yet: Uzbek replies are shown as text. English and Russian are spoken.
- Controlling other apps needs the Accessibility permission. Browser reading and filling need Chrome's or Safari's "Allow JavaScript from Apple Events".
- Telegram sending drives the Telegram app and only messages contacts saved in your profile with their display name, so it can check it is in the right chat. It is untested against a real chat.
- Wake word "Jiyan" depends on Apple's recognizer and is unreliable. Push-to-talk is the reliable way in.
- The speech benchmark in `benchmark/` uses machine voices until real recordings are added.

## Benchmark

See `benchmark/results.md` (real recordings) and `benchmark/results_synthetic.md` (development proxy). Run `python3 benchmark/run_benchmark.py --audio <folder> --models multi,uz-small`.

## Credits

- Exact-phrase command matching (the whole sentence must be a known command, otherwise it goes to the brain) is ported from [Opensky](https://github.com/saadkamal/opensky) by Saad Kamal and contributors, MIT license. See `THIRD_PARTY_NOTICES`.
- App control uses the macOS driver from [Kelpie](https://github.com/HenriGrimm/Kelpie), Apache-2.0. See `THIRD_PARTY_LICENSES.md`.

## License

Apache-2.0 for Jiyan itself (`LICENSE`). Bundled and downloaded components have their own licenses: see `THIRD_PARTY_LICENSES.md`. Piper (the voice engine) is GPL-3.0 and runs as a separate process.
