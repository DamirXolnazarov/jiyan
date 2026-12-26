#!/usr/bin/env python3
"""Step-by-step loop with a scripted model (no AI, no screen): it runs allowed steps, refuses forbidden ones, and stops after two failures."""
import os, subprocess, sys, tempfile, json
R = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
APP = os.path.join(R, "app/build/Jiyan.app/Contents/MacOS/Jiyan")
def run(script, goal="open Notes and write a shopping list"):
    data = tempfile.mkdtemp(); open(data + "/settings.json", "w").write('{"onboarded": true}')
    sp = os.path.join(data, "script.json"); json.dump(script, open(sp, "w"))
    env = dict(os.environ, JIYAN_DATA=data, JIYAN_DRY="1", JIYAN_MOCK_LOOP=sp)
    return subprocess.run([APP, "--say", goal], capture_output=True, text=True, env=env, timeout=60).stdout
fails = []
def check(n, c, o):
    print(("PASS " if c else "FAIL ") + n)
    if not c: fails.append(n); print("   ", o.strip().replace("\n", " | ")[:400])
o = run(['{"done":false,"action":{"type":"open_app","name":"Notes"}}', '{"done":false,"action":{"type":"ax_type","text":"milk, eggs"}}', '{"done":true,"say":"Your list is in Notes."}'])
check("runs steps one by one and finishes", "DRY open_app" in o and "DRY ax_type" in o and "Your list is in Notes" in o, o)
o = run(['{"done":false,"action":{"type":"telegram_message","to":"x","text":"hi"}}', '{"done":false,"action":{"type":"delete_item","match":"x"}}', '{"done":false,"action":{"type":"open_app","name":"Notes"}}'])
check("forbidden steps are refused and it stops after two failures", "DRY telegram" not in o and "DRY open_app" not in o and "two steps" in o, o)
o = run(['not json', '{"done":true,"say":"ok"}'])
check("survives a bad model answer", "REPLY: ok" in o, o)
print("loop tests:", "OK" if not fails else f"{len(fails)} failed"); sys.exit(1 if fails else 0)
