#!/usr/bin/env python3
"""Runs ui/browser_fill.js in headless Chrome against a local form. It must fill fields, refuse the password, and never submit."""
import os, subprocess, sys, tempfile, json
R = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
fn = open(os.path.join(R, "ui/browser_fill.js")).read()
page = open(os.path.join(R, "tests/fill_test.html")).read().split("<script>")[0] + "<script>var submitted=false;document.getElementById('f').addEventListener('submit',function(e){submitted=true;e.preventDefault()});var fill=" + fn + ";var res=[fill('full name','Aziza K'),fill('email','a@example.com'),fill('why this program','I like robots'),fill('password','secret'),fill('phone','1')];document.getElementById('out').textContent=JSON.stringify({res:res,vals:[].map.call(document.querySelectorAll('input,textarea'),function(e){return e.type+':'+e.value}),submitted:submitted})</script>"
f = tempfile.NamedTemporaryFile("w", suffix=".html", delete=False); f.write(page); f.close()
C = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
dom = subprocess.run([C, "--headless=new", "--user-data-dir=" + tempfile.mkdtemp(), "--dump-dom", "file://" + f.name], capture_output=True, text=True).stdout
out = json.loads(dom.split('<pre id="out">')[1].split("</pre>")[0].replace("&quot;", '"'))
ok = out["res"] == ["OK", "OK", "OK", "PASSWORD", "NOTFOUND"] and "password:" in out["vals"] and not out["submitted"] and "text:Aziza K" in out["vals"]
print("fill test:", "PASS" if ok else "FAIL", out); sys.exit(0 if ok else 1)
