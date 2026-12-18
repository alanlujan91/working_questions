// Edition dropdown in the site header of published edition and library pages.
// The page bakes the months known when it was rendered (data-edition-months). On load this refreshes the list from releases/index.json,
// relative to the page, so an older edition built before a newer month existed still offers it. If the fetch fails (file://) the baked list stays.
// Question pages (header data-edition-section="questions") list dated snapshots, YYYY-MM-DD, from questions/index.json ("questions": [{slug, snapshots}]).
// Fewer than two months: no control at all (a baked one is removed; one is created when a second month appears).
(function () {
  var h = document.querySelector('header.site[data-edition-slug]'); if (!h) return;
  var wrap = h.querySelector('.wrap'); if (!wrap) return;
  var M = ['January','February','March','April','May','June','July','August','September','October','November','December'];
  var slug = h.getAttribute('data-edition-slug'), cur = h.getAttribute('data-edition-current'), kind = h.getAttribute('data-edition-kind');
  var dated = h.getAttribute('data-edition-section') === 'questions';
  var ok = function (m) { return dated ? /^\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$/.test(m) : /^\d{4}-(0[1-9]|1[0-2])$/.test(m); };
  // A quarterly release (header data-edition-frequency, refreshed from releases/index.json "frequency") lists "2026 Q3", not the quarter-end month.
  var quarterly = h.getAttribute('data-edition-frequency') === 'quarterly';
  var label = function (m) { return dated ? M[+m.slice(5, 7) - 1] + ' ' + (+m.slice(8)) + ', ' + m.slice(0, 4) : quarterly ? m.slice(0, 4) + ' Q' + Math.ceil(+m.slice(5) / 3) : M[+m.slice(5) - 1] + ' ' + m.slice(0, 4); };
  // Releases and questions: the newest month (or snapshot date) lives at the slug root (releases/<slug>/), older months in releases/<slug>/<YYYY-MM>/. A page knows which it is
  // from data-edition-root; the newest month is the first of the baked list until releases/index.json refreshes it.
  var atRoot = h.getAttribute('data-edition-root') === '1';
  var latest = (h.getAttribute('data-edition-months') || '').split(',')[0];
  var up = atRoot ? '' : '../';
  function bind(sel) {
    sel.addEventListener('change', function () {
      if (!ok(sel.value)) return;
      if (sel.value === latest) location.href = up + kind;
      else location.href = up + sel.value + '/' + kind;
    });
  }
  function render(months) {
    var sel = wrap.querySelector('select.edition-select');
    if (months.length < 2) { if (sel) sel.parentNode.removeChild(sel); return; }
    if (!sel) {
      sel = document.createElement('select'); sel.className = 'edition-select'; sel.setAttribute('aria-label', 'Edition');
      bind(sel); wrap.appendChild(sel);
    }
    while (sel.firstChild) sel.removeChild(sel.firstChild);
    months.forEach(function (m, i) {
      var o = document.createElement('option'); o.value = m;
      o.textContent = label(m) + (i === 0 ? ' (latest)' : '');
      if (m === cur) o.selected = true;
      sel.appendChild(o);
    });
  }
  var first = wrap.querySelector('select.edition-select'); if (first) bind(first);
  if (!window.fetch) return;
  fetch(atRoot ? '../index.json' : '../../index.json').then(function (r) { return r.ok ? r.json() : null; }).then(function (idx) {
    var c = dated ? ((idx && idx.questions) || []).filter(function (q) { return q.slug === slug; })[0] : idx && idx.collections && idx.collections[slug];
    var months = c && Array.isArray(dated ? c.snapshots : c.months) ? (dated ? c.snapshots : c.months).filter(ok) : null;
    if (c && c.frequency) quarterly = c.frequency === 'quarterly';
    if (months && months.indexOf(cur) !== -1) { latest = months[0]; render(months); }
  }).catch(function () {});
})();
