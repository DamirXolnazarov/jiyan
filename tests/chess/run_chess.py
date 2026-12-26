#!/usr/bin/env python3
"""Chess tests: engine, spoken moves, reading a board picture (normal and flipped), and reading Lichess/Chess.com page structure."""
import os, subprocess, sys, tempfile, json
R = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
APP = os.path.join(R, "app/build/Jiyan.app/Contents/MacOS/Jiyan"); C = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
HERE = os.path.dirname(os.path.abspath(__file__)); prof = tempfile.mkdtemp()
fails = []
def check(n, c, o=""):
    print(("PASS " if c else "FAIL ") + n)
    if not c: fails.append(n); print("   ", str(o)[:300])
def run(*a, env=None): return subprocess.run([APP] + list(a), capture_output=True, text=True, env=env, timeout=60).stdout
def shot(path, h): subprocess.run([C, "--headless=new", "--user-data-dir=" + prof, "--hide-scrollbars", "--force-device-scale-factor=1", "--window-size=600,560", "--virtual-time-budget=6000", "--screenshot=" + path, "file://" + HERE + "/board.html#" + h], capture_output=True)
START = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
check("engine finds back-rank mate", "d4d8" in run("--chess-best", "6k1/5ppp/8/8/3Q4/8/5PPP/6K1 w - - 0 1"))
for spoken, want in [("knight to f3", "g1f3"), ("e two e four", "e2e4"), ("E4", "e2e4"), ("pawn d4", "d2d4"), ("bishop c4", "nil"), ("castle short", "nil")]:
    o = run("--chess-parse", START, spoken); check(f"spoken move '{spoken}'", f"MOVE: {want}" in o, o)
env = dict(os.environ, JIYAN_DATA=tempfile.mkdtemp())
P1 = "r1bqkb1r/pppp1ppp/2n2n2/4p3/2B1P3/5N2/PPPP1PPP/RNBQK2R"; P2 = "6k1/5ppp/8/8/3Q4/8/5PPP/6K1"
d = tempfile.mkdtemp()
for name, h in [("start", ""), ("p1", P1), ("p2", P2), ("fstart", "flip"), ("fp1", P1 + " flip")]: shot(f"{d}/{name}.png", h)
check("learns the starting position", "CAL: ok" in run("--chess-calibrate", f"{d}/start.png", "60", "40", "480", env=env))
check("reads position 1 from the picture", f"FEN: {P1}" in run("--chess-read", f"{d}/p1.png", env=env))
check("reads position 2 from the picture", f"FEN: {P2}" in run("--chess-read", f"{d}/p2.png", env=env))
run("--chess-calibrate", f"{d}/fstart.png", "60", "40", "480", env=env)
check("reads a flipped board (black at the bottom)", f"FEN: {P1}" in run("--chess-read", f"{d}/fp1.png", env=env))
# page readers against pages built like Lichess and Chess.com
js = open(os.path.join(R, "ui/chess_dom.js")).read()
def dom(page):
    f = tempfile.NamedTemporaryFile("w", suffix=".html", delete=False); f.write(page + "<pre id=o></pre><script>document.getElementById('o').textContent=" + js.strip().rstrip(";") + "</script>"); f.close()
    out = subprocess.run([C, "--headless=new", "--user-data-dir=" + prof, "--window-size=800,800", "--dump-dom", "file://" + f.name], capture_output=True, text=True).stdout
    return json.loads(out.split("<pre id=\"o\">")[1].split("</pre>")[0].replace("&quot;", '"'))
li = '<div class="cg-wrap orientation-black"><cg-board style="display:block;width:400px;height:400px;position:relative">' + \
     '<piece class="white king" style="transform: translate(150px, 0px)"></piece><piece class="black queen" style="transform: translate(200px, 350px)"></piece></cg-board></div><l4x><kwdb>e4</kwdb><kwdb>e5</kwdb><kwdb>Nf3</kwdb></l4x>'
j = dom(li); sq = {p["sq"]: p["p"] for p in j["pieces"]}
check("Lichess page: pieces, flipped board, black to move", j["site"] == "lichess" and sq.get("e1") == "K" and sq.get("d8") == "q" and j["orientation"] == "black" and j["ply"] == 3, j)
cc = '<wc-chess-board class="board" style="display:block;width:400px;height:400px"><div class="piece wk square-51"></div><div class="piece bq square-48"></div><div class="piece wp square-24"></div></wc-chess-board>'
j = dom(cc); sq = {p["sq"]: p["p"] for p in j["pieces"]}
check("Chess.com page: pieces and squares", j["site"] == "chess.com" and sq == {"e1": "K", "d8": "q", "b4": "P"}, j)
print("chess tests:", "OK" if not fails else f"{len(fails)} failed"); sys.exit(1 if fails else 0)
