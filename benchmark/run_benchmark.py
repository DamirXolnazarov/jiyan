#!/usr/bin/env python3
"""Uzbek / Uzbek-Russian command benchmark.

Reports, per speech model: word error rate, correct-action rate (on all rows and on the held-out rows only),
speed (median and p90 speech-to-text time), memory of the model servers, and model size on disk.

Usage:
  python3 benchmark/run_benchmark.py --audio benchmark/recordings --models multi,uz-small
  python3 benchmark/run_benchmark.py --synthetic --models multi,uz-small    # dev proxy only: machine-made voices, NOT real speech

Recordings: one 16-bit WAV per row, named <id>.wav (1.wav ... 50.wav) in the audio folder.
Keep the 'heldout' rows out of tuning: do not read their results while changing the router or prompts.
"""
import argparse, csv, json, os, statistics, subprocess, sys, tempfile, time
import jiwer

ROOT = os.path.dirname(os.path.abspath(__file__))
APP = os.path.join(ROOT, "..", "app", "build", "Jiyan.app", "Contents", "MacOS", "Jiyan")
MODELS = os.path.expanduser("~/Library/Application Support/Jiyan/models")
FILES = {"multi": ["ggml-small-q5_1.bin", "ggml-small.bin"], "uz-small": ["ggml-uz-small-q5_1.bin"], "uz-medium": ["ggml-uz-medium-q5_0.bin"], "auto": ["ggml-small-q5_1.bin", "ggml-uz-small-q5_1.bin"]}

def rss_mb():
    out = subprocess.run(["ps", "-axo", "rss,comm"], capture_output=True, text=True).stdout
    return sum(int(l.split()[0]) for l in out.splitlines() if "whisper-server" in l) / 1024

def size_mb(key):
    if key == "auto": return sum(os.path.getsize(os.path.join(MODELS, f)) for f in FILES[key] if os.path.exists(os.path.join(MODELS, f))) / 1e6
    for f in FILES[key]:
        p = os.path.join(MODELS, f)
        if os.path.exists(p): return os.path.getsize(p) / 1e6
    return None

def synth(rows, outdir):
    """Machine voices (online Microsoft TTS, development only)."""
    venv = os.path.join(ROOT, "..", ".venv", "bin", "edge-tts")
    for r in rows:
        voice = "uz-UZ-SardorNeural" if r["lang"] == "uz" else "ru-RU-DmitryNeural"
        mp3 = os.path.join(outdir, r["id"] + ".mp3")
        subprocess.run([venv, "--voice", voice, "--text=" + r["text"], "--write-media", mp3], capture_output=True)
        subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-i", mp3, "-ar", "16000", "-ac", "1", os.path.join(outdir, r["id"] + ".wav")])

def norm(s): return " ".join("".join(c.lower() if c.isalnum() or c == "'" else " " for c in s.replace("ʻ", "'").replace("’", "'")).split())

def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--audio"); ap.add_argument("--synthetic", action="store_true")
    ap.add_argument("--models", default="multi"); ap.add_argument("--csv", default=os.path.join(ROOT, "commands_uz_50.csv")); ap.add_argument("--limit", type=int, default=0)
    a = ap.parse_args()
    rows = list(csv.DictReader(open(a.csv, encoding="utf-8")))
    if a.limit: rows = rows[:a.limit]
    audio = a.audio
    if a.synthetic:
        audio = a.audio or tempfile.mkdtemp(prefix="jiyan-bench-")
        if not a.audio: synth(rows, audio)
        label = "SYNTHETIC (machine voices, development proxy)"
    else: label = "recordings in " + str(audio)
    report = ["# Benchmark results", "", f"Audio: {label}", f"Rows: {len(rows)} ({sum(r['split']=='heldout' for r in rows)} held out)", "",
              "| model | size MB | WER all | WER heldout | action all | action heldout | STT median ms | STT p90 ms | server RSS MB |", "|---|---|---|---|---|---|---|---|---|"]
    detail = {}
    for key in a.models.split(","):
        env = dict(os.environ, JIYAN_STT=key, JIYAN_DATA=tempfile.mkdtemp(prefix="jiyan-bench-data-"))
        results = []; times = []
        for r in rows:
            wav = os.path.join(audio, r["id"] + ".wav")
            if not os.path.exists(wav): continue
            p = subprocess.run([APP, "--listen-test", wav], capture_output=True, text=True, env=env, timeout=120)
            try: j = json.loads(p.stdout.strip().splitlines()[-1])
            except Exception: j = {"text": "", "stt_ms": 0, "action": "error"}
            results.append((r, j)); times.append(j["stt_ms"])
        mem = rss_mb(); subprocess.run(["pkill", "-f", "whisper-server"]); time.sleep(1)
        def wer(sub): 
            pairs = [(norm(r["text"]), norm(j["text"])) for r, j in results if sub(r)]
            return jiwer.wer([p[0] for p in pairs], [p[1] or "x" for p in pairs]) if pairs else float("nan")
        def acc(sub):
            sel = [(r, j) for r, j in results if sub(r)]
            return sum(j["action"] == r["expected"] for r, j in sel) / len(sel) if sel else float("nan")
        times_s = sorted(times)
        report.append(f"| {key} | {size_mb(key) or '-':.0f} | {wer(lambda r: True):.2f} | {wer(lambda r: r['split']=='heldout'):.2f} | {acc(lambda r: True):.0%} | {acc(lambda r: r['split']=='heldout'):.0%} | {statistics.median(times_s) if times_s else 0:.0f} | {times_s[int(len(times_s)*.9)-1] if times_s else 0:.0f} | {mem:.0f} |"
                      if size_mb(key) else f"| {key} | not installed | | | | | | | |")
        detail[key] = [{"id": r["id"], "expected": r["expected"], "heard": j["text"], "action": j["action"], "ms": j["stt_ms"]} for r, j in results]
    out = os.path.join(ROOT, "results_synthetic.md" if a.synthetic else "results.md")
    open(out, "w").write("\n".join(report) + "\n"); json.dump(detail, open(out.replace(".md", ".json"), "w"), ensure_ascii=False, indent=1)
    print("\n".join(report))

if __name__ == "__main__": main()
