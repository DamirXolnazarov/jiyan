#!/usr/bin/env python3
"""Router tests: each phrase must map to the expected action type, or (null) fall through to the brain.
Usage: python3 tests/run_router.py   (needs app/build/Jiyan.app)"""
import csv, json, subprocess, sys, os, time
APP = os.path.join(os.path.dirname(__file__), "..", "app", "build", "Jiyan.app", "Contents", "MacOS", "Jiyan")
env = dict(os.environ, JIYAN_DATA=os.environ.get("JIYAN_DATA", "/tmp/jiyan-test-data"))
os.makedirs(env["JIYAN_DATA"], exist_ok=True)
fails, total, ms = [], 0, []
for row in csv.DictReader(open(os.path.join(os.path.dirname(__file__), "router_cases.csv"), encoding="utf-8")):
    t0 = time.time(); out = subprocess.run([APP, "--route", row["text"]], capture_output=True, text=True, env=env).stdout.strip(); ms.append((time.time() - t0) * 1000)
    j = json.loads(out); exp = row["expect"]; total += 1
    acts = j.get("acts"); got = "null" if acts is None else (acts[0]["type"] if acts else (("special:" + j["special"]) if j.get("special") else ("none:" + exp.split(":")[1] if exp.startswith("none:") else "none")))
    ok = got == exp or (exp.startswith("none:") and acts == [] and not j.get("special"))
    if not ok: fails.append((row["text"], exp, got))
print(f"router: {total - len(fails)}/{total} passed; avg process time {sum(ms)/len(ms):.0f} ms (includes process start)")
for f in fails: print("  FAIL", f)
sys.exit(1 if fails else 0)
