// Reads the chess position from Lichess or Chess.com pages. Returns a JSON string, or "" when there is no board.
(function () {
  var cx = window.screenX + (window.outerWidth - window.innerWidth), cy = window.screenY + (window.outerHeight - window.innerHeight);
  var kinds = { pawn: 'p', knight: 'n', bishop: 'b', rook: 'r', queen: 'q', king: 'k' };
  var cg = document.querySelector('cg-board');
  if (cg) {   // Lichess (chessground)
    var r = cg.getBoundingClientRect(), s = r.width / 8, wrap = cg.closest('.cg-wrap'), black = !!(wrap && wrap.classList.contains('orientation-black'));
    var ps = [].map.call(cg.querySelectorAll('piece'), function (p) {
      var c = p.className; if (/ghost|fading|anim/.test(c)) return null;
      var k = null; for (var n in kinds) if (c.indexOf(n) >= 0) k = kinds[n];
      var m = (p.style.transform || '').match(/translate\(([-\d.]+)px,\s*([-\d.]+)px\)/); if (!k || !m) return null;
      var col = Math.round(parseFloat(m[1]) / s), row = Math.round(parseFloat(m[2]) / s);
      var f = black ? 7 - col : col, rk = black ? row + 1 : 8 - row;
      return { sq: 'abcdefgh'[f] + rk, p: c.indexOf('white') >= 0 ? k.toUpperCase() : k };
    }).filter(Boolean);
    var moves = document.querySelectorAll('l4x kwdb').length || document.querySelectorAll('.tview2 move').length || document.querySelectorAll('rm6 kwdb').length;
    return JSON.stringify({ site: 'lichess', orientation: black ? 'black' : 'white', pieces: ps, ply: moves || -1, rect: { x: cx + r.left, y: cy + r.top, w: r.width, h: r.height } });
  }
  var b = document.querySelector('wc-chess-board, chess-board');
  if (b) {    // Chess.com
    var r2 = b.getBoundingClientRect(), flipped = b.classList.contains('flipped');
    var ps2 = [].map.call(b.querySelectorAll('.piece'), function (p) {
      var c = p.className, t = c.match(/\b([wb])([pnbrqk])\b/), q = c.match(/square-(\d)(\d)/); if (!t || !q) return null;
      return { sq: 'abcdefgh'[+q[1] - 1] + q[2], p: t[1] === 'w' ? t[2].toUpperCase() : t[2] };
    }).filter(Boolean);
    var plies = document.querySelectorAll('.main-line-ply').length || document.querySelectorAll('[data-ply]').length;
    return JSON.stringify({ site: 'chess.com', orientation: flipped ? 'black' : 'white', pieces: ps2, ply: plies || -1, rect: { x: cx + r2.left, y: cy + r2.top, w: r2.width, h: r2.height } });
  }
  return '';
})()
