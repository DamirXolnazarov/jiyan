// Fills one form field by its label/placeholder/name. Never touches password, hidden, submit or file inputs. Never submits.
// Returns "OK", "PASSWORD", "NOTFOUND" or "MISMATCH".
(function (l, v) {
  l = l.toLowerCase();
  var els = [].slice.call(document.querySelectorAll('input,textarea,select'));
  var m = els.filter(function (e) {
    if (['password', 'hidden', 'submit', 'file', 'button', 'image'].indexOf(e.type) >= 0) return false;
    var t = [e.name, e.id, e.placeholder, e.getAttribute('aria-label'), (e.labels && e.labels[0] ? e.labels[0].innerText : '')].join(' ').toLowerCase();
    return t.indexOf(l) >= 0;
  })[0];
  if (!m) {
    var pw = els.some(function (e) { return e.type === 'password' && (e.name + e.id + e.placeholder + (e.labels && e.labels[0] ? e.labels[0].innerText : '')).toLowerCase().indexOf(l) >= 0; });
    return pw ? 'PASSWORD' : 'NOTFOUND';
  }
  var d = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(m), 'value');
  if (d && d.set) d.set.call(m, v); else m.value = v;
  m.dispatchEvent(new Event('input', { bubbles: true })); m.dispatchEvent(new Event('change', { bubbles: true }));
  return m.value === v ? 'OK' : 'MISMATCH';
})
