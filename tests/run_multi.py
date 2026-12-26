#!/usr/bin/env python3
"""Several commands in one sentence: all known parts run in order without the AI; unknown parts fall back to the normal path."""
import os, subprocess, sys, tempfile, time
R = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
APP = os.path.join(R, "app/build/Jiyan.app/Contents/MacOS/Jiyan")
data = tempfile.mkdtemp(); open(data + "/settings.json", "w").write('{"onboarded": true}')
env = dict(os.environ, JIYAN_DATA=data, JIYAN_DRY="1", JIYAN_MOCK_LOOP=os.path.join(data, "none.json"))
open(env["JIYAN_MOCK_LOOP"], "w").write('["{\\"done\\":true,\\"say\\":\\"loop\\"}"]')
def say(t):
    t0 = time.time(); o = subprocess.run([APP, "--say", t], capture_output=True, text=True, env=env, timeout=60).stdout; return o, time.time() - t0
fails = []
def check(n, c, o):
    print(("PASS " if c else "FAIL ") + n)
    if not c: fails.append(n); print("   ", o.strip().replace("\n", " | ")[:300])
o, t = say("open Calculator and press 7"); check("open + click run in order, no AI", o.index("DRY open_app") < o.index("DRY ax_click") if "DRY ax_click" in o and "DRY open_app" in o else False, o)
o, t = say("open Safari, mute the volume, then next tab"); check("three commands", o.count("DRY") == 3, o)
o, t = say("add task buy milk and eggs"); check("a task title with 'and' stays one task", "DRY" not in o and "buy milk and eggs" in o.lower() or "Added" in o, o)
o, t = say("open Notes and write a shopping list"); check("unknown part goes to the step-by-step loop", "loop" in o, o)
print("multi tests:", "OK" if not fails else f"{len(fails)} failed"); sys.exit(1 if fails else 0)
