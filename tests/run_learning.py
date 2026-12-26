#!/usr/bin/env python3
"""Teach a phrase, confirm it (test-only click in dry mode), then use it; forget it; preferences are stored."""
import os, subprocess, sys, tempfile
R = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
APP = os.path.join(R, "app/build/Jiyan.app/Contents/MacOS/Jiyan")
data = tempfile.mkdtemp(); open(data + "/settings.json", "w").write('{"onboarded": true}')
env = dict(os.environ, JIYAN_DATA=data, JIYAN_DRY="1")
def say(t, confirm=False):
    e = dict(env); 
    if confirm: e["JIYAN_TEST_CONFIRM"] = "1"
    return subprocess.run([APP, "--say", t], capture_output=True, text=True, env=e, timeout=60).stdout
fails = []
def check(n, c, o):
    print(("PASS " if c else "FAIL ") + n)
    if not c: fails.append(n); print("   ", o.strip().replace("\n", " | ")[:300])
o = say("when I say study mode, open Notes and mute the volume"); check("teaching asks to confirm and lists the steps", "PENDING:" in o and "notes" in o.lower() and "volume" in o.lower(), o)
o = say("when I say study mode, open Notes and mute the volume", confirm=True); check("confirmed teaching is stored", "CONFIRMED: Learned" in o, o)
o = say("study mode"); check("taught phrase runs instantly", "DRY open_app" in o and "DRY volume" in o, o)
o = say("when I say close it all, delete the essay"); check("cannot teach risky steps", "PENDING" not in o and "Learned" not in o, o)
o = say("when I say open notes, mute"); check("cannot override a built-in command", "already means" in o, o)
o = say("forget study mode"); check("forget removes it", "study mode" not in open(data + "/aliases.json").read(), o)
say("remember that I like short answers"); check("preference saved", "short answers" in open(data + "/preferences.txt").read(), "")
print("learning tests:", "OK" if not fails else f"{len(fails)} failed"); sys.exit(1 if fails else 0)
