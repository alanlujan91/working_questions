// Shared by the calendar and the release status block below.
// releasesIndex: releases/index.json, fetched once (rewritten by every explicit Publish and by rebuild-site; draft autosaves never touch it).
// Resolves null on any failure (file:// open, missing file), and both blocks fall back to what the page can show without it.
// releases/index.js (window.RELEASES_INDEX, same data) is the fallback, so file:// opens show the same status as the served site.
var releasesIndex = window.fetch && window.Promise
  ? fetch('releases/index.json').then(function (r) { return r.ok ? r.json() : null; }).catch(function () { return null; })
      .then(function (j) { return j || window.RELEASES_INDEX || null; })
  : { then: function (f) { f(window.RELEASES_INDEX || null); } };
var WQ = (function () {
  var MONTHS = ['January','February','March','April','May','June','July','August','September','October','November','December'];
  var ORD = { '1st': 1, first: 1, '2nd': 2, second: 2, '3rd': 3, third: 3, '4th': 4, fourth: 4 };
  function pad(n) { return (n < 10 ? '0' : '') + n; }
  function collectionOf(url) { var s = /^releases\/([a-z0-9-]+)\//.exec(url || ''); return s && s[1]; }
  // The calendar writes quarters both ways ("3rd Quarter 2026" for GDP, "Third Quarter 2026" for ECI).
  function quarter(e) { var q = /^(\S+) Quarter (\d{4})$/i.exec(e.reference_period || ''); var n = q && ORD[q[1].toLowerCase()]; return n ? { y: q[2], q: n } : null; }
  // The edition folder an event's briefing lives in: "October 2026" -> 2026-10; a quarter -> its quarter-end month, as releases/index.json stores it.
  function editionKey(e) {
    var q = quarter(e); if (q) return q.y + '-' + pad(q.q * 3);
    var m = /^([A-Z][a-z]+) (\d{4})$/.exec(e.reference_period || ''), i = m ? MONTHS.indexOf(m[1]) : -1;
    return i >= 0 ? m[2] + '-' + pad(i + 1) : null;
  }
  // "3rd Quarter 2026" -> "2026 Q3"; monthly periods pass through.
  function periodLabel(e) { var q = quarter(e); return q ? q.y + ' Q' + q.q : (e.reference_period || ''); }
  // The posted briefing for a covered event, or null. Posted means the release is out, the collection has that period's edition, and, when that
  // edition is the latest, it was published after the release (a GDP quarter's edition exists from the advance estimate, before the second
  // estimate is written up). An older edition is taken as posted. A republish moves last_published_at, which can only turn a release "posted".
  function briefingFor(e, idx) {
    var c = collectionOf(e.analysis_url), k = editionKey(e), col = c && idx && idx.collections && idx.collections[c];
    if (!col || !k || !Array.isArray(col.months) || col.months.indexOf(k) < 0) return null;
    var start = Date.parse(e.starts_at_utc || ''); if (isNaN(start) || start > Date.now()) return null;
    if (k === col.latest && !(Date.parse(col.last_published_at || '') >= start)) return null;
    return 'releases/' + c + '/' + k + '/index.html';
  }
  // The collection's latest briefing (releases/<collection>/index.html always holds the newest edition), for a covered release whose own
  // briefing is not posted yet: clicking the next jobs report opens the last one. Null for anything without a collection page.
  function latestFor(e) { var c = e && e.covered && collectionOf(e.analysis_url); return c ? 'releases/' + c + '/index.html' : null; }
  // Public names come from the Monthly data rows, so the calendar, the status block and the rows say the same thing.
  var names = {};
  Array.prototype.forEach.call(document.querySelectorAll('.releases a'), function (a) { var c = /^releases\/([a-z0-9-]+)\/index\.html$/.exec(a.getAttribute('href') || ''); if (c) names[c[1]] = a.textContent.trim(); });
  function nameOf(e) { var c = collectionOf(e.analysis_url); return (c && names[c]) || e.display_name || e.official_title; }
  // Short labels (calendar cells, the "Next release" line), keyed by the collection in the release's analysis link (releases/<collection>/...).
  var SHORT = { jobs: 'Jobs', cpi: 'CPI', jolts: 'JOLTS', pce: 'PCE', gdp: 'GDP', eci: 'ECI' };
  function shortName(e) { var c = collectionOf(e.analysis_url); return (c && SHORT[c]) || e.display_name || e.official_title; }
  return { MONTHS: MONTHS, pad: pad, collectionOf: collectionOf, editionKey: editionKey, periodLabel: periodLabel, briefingFor: briefingFor, latestFor: latestFor, names: names, nameOf: nameOf, shortName: shortName };
})();

// Month calendar from the saved calendar file. No agency requests.
// Every covered day has the same navy fill. A day with one covered release links to that release's briefing once it is posted, and to the
// collection's latest briefing before then. Days with two covered releases (GDP and PCE together) and uncovered release days link to the full calendar.
// Mouse and keyboard: hover or focus shows the day's releases. Touch: the first tap pins them (with links), a second tap follows the cell's link.
(function () {
  var host = document.getElementById('mini'), note = document.getElementById('home-agenda-note');
  if (!host || !window.CALENDAR_DATA) {
    if (note) { note.hidden = false; note.innerHTML = 'The release calendar is not available right now. <a href="calendar/index.html">Open the full calendar</a>.'; }
    var key0 = document.getElementById('cal-key'); if (key0) key0.hidden = true;
    return;
  }
  var data = window.CALENDAR_DATA, pop = document.getElementById('mini-pop'), label = document.getElementById('mini-label');
  var todayBtn = document.getElementById('mini-today');
  var MONTHS = WQ.MONTHS, pad = WQ.pad;
  var DAYS = ['Sunday','Monday','Tuesday','Wednesday','Thursday','Friday','Saturday'];
  var now = releaseCalendarDate.today(), y = now.y, m = now.m;
  var idx = null;   // releases/index.json once loaded; until then (or if it fails) covered days link to the calendar
  var pinned = null, lastPointer = 'mouse';
  function clock(t) { if (!t) return 'time not listed'; var h = +t.slice(0, 2), pm = h >= 12; h = h % 12 || 12; return h + ':' + t.slice(3) + ' ' + (pm ? 'p.m.' : 'a.m.') + ' ET'; }
  function el(tag, cls, text) { var e = document.createElement(tag); if (cls) e.className = cls; if (text) e.textContent = text; return e; }
  var byDate = {}; data.events.forEach(function (e) { if (e.release_date) (byDate[e.release_date] = byDate[e.release_date] || []).push(e); });
  var shortName = WQ.shortName;
  function title(e) { return e.official_title + (e.reference_period && e.official_title.indexOf(e.reference_period) < 0 ? ' · ' + e.reference_period : ''); }

  function show(a, iso, pin) {
    var p = iso.split('-'), dow = new Date(Date.UTC(+p[0], +p[1] - 1, +p[2])).getUTCDay(), heading = DAYS[dow] + ', ' + MONTHS[+p[1] - 1] + ' ' + (+p[2]);
    pop.innerHTML = ''; pop.appendChild(el('strong', '', heading));
    var ul = el('ul');
    byDate[iso].forEach(function (e) {
      var li = el('li'); li.appendChild(el('span', '', title(e)));
      li.appendChild(el('span', 't', ' ' + clock(e.release_time) + ' · ' + e.agency));
      if (e.covered) {
        var href = idx && WQ.briefingFor(e, idx);
        var latest = !href && WQ.latestFor(e);
        if ((href || latest) && pin) { var link = el('a', 'tag', href ? 'Read the briefing' : 'Read the latest briefing'); link.href = href || latest; li.appendChild(document.createTextNode(' ')); li.appendChild(link); }
        else li.appendChild(el('span', 'tag', href ? ' Briefing posted' : ' Covered here'));
      }
      ul.appendChild(li);
    });
    pop.appendChild(ul);
    if (pin) { var more = el('a', 'more', 'Open in full calendar'); more.href = 'calendar/index.html#' + iso; pop.appendChild(more); }
    // Hover and focus show a tooltip; a pinned touch view holds links, so it is a small non-modal dialog instead.
    pinned = pin ? a : null; pop.classList.toggle('pinned', !!pin);
    pop.setAttribute('role', pin ? 'dialog' : 'tooltip');
    if (pin) pop.setAttribute('aria-label', heading); else pop.removeAttribute('aria-label');
    pop.hidden = false;
    var r = a.getBoundingClientRect(), w = pop.offsetWidth, h = pop.offsetHeight;
    var left = Math.max(8, Math.min(r.left + r.width / 2 - w / 2, window.innerWidth - w - 8));
    var top = r.bottom + 8; if (top + h > window.innerHeight - 8) top = Math.max(8, r.top - h - 8);
    pop.style.left = left + 'px'; pop.style.top = top + 'px';
  }
  function hide(force) { if (pinned && !force) return; pinned = null; pop.hidden = true; pop.classList.remove('pinned'); }

  function dayLink(evs, iso, d) {
    var covered = evs.filter(function (e) { return e.covered; }), others = evs.length - covered.length;
    var posted = idx ? covered.map(function (e) { return WQ.briefingFor(e, idx); }) : [];
    var single = covered.length === 1 && (posted[0] || WQ.latestFor(covered[0]));
    var href = single || 'calendar/index.html#' + iso;
    var parts = covered.map(function (e, i) { return WQ.nameOf(e) + (posted[i] ? ', briefing posted' : ', covered here'); });
    if (others) parts.push(others + (others === 1 ? ' other release' : ' other releases'));
    return { href: href, covered: covered,
      label: MONTHS[m - 1] + ' ' + d + ': ' + parts.join('; ') + (!single ? '. Opens the full calendar.' : posted[0] ? '. Opens the briefing.' : '. Opens the latest ' + WQ.nameOf(covered[0]) + ' briefing.') };
  }

  function render() {
    label.textContent = MONTHS[m - 1] + ' ' + y;
    if (todayBtn) todayBtn.disabled = y === now.y && m === now.m;
    var tbody = host.querySelector('tbody'); tbody.innerHTML = '';
    var first = new Date(Date.UTC(y, m - 1, 1)).getUTCDay(), n = new Date(Date.UTC(y, m, 0)).getUTCDate();
    var tr = el('tr'), i;
    for (i = 0; i < first; i++) tr.appendChild(el('td'));
    for (var d = 1; d <= n; d++) {
      if (tr.children.length === 7) { tbody.appendChild(tr); tr = el('tr'); }
      var iso = y + '-' + pad(m) + '-' + pad(d), evs = byDate[iso], td = el('td'), c;
      var isToday = now.y === y && now.m === m && now.d === d;
      // One covered release per collection; a shared day (GDP and PCE) gives each its own link.
      var seenColl = {}, targets = (evs || []).filter(function (e) { var k = e.covered && WQ.collectionOf(e.analysis_url); return k && !seenColl[k] && (seenColl[k] = 1); });
      if (evs && targets.length > 1) {
        var dayHref = 'calendar/index.html#' + iso, info2 = dayLink(evs, iso, d);
        c = el('div', 'd split' + (isToday ? ' today' : ''));
        var num = el('a', 'day-number', String(d)); num.href = dayHref;
        num.setAttribute('aria-label', info2.label.replace(/\. Opens the full calendar\.$/, '') + '. Opens the full calendar for this day.');
        c.appendChild(num);
        targets.forEach(function (e) {
          var posted = idx && WQ.briefingFor(e, idx), a = el('a', 'release-name', shortName(e));
          a.href = posted || WQ.latestFor(e) || dayHref;
          a.setAttribute('aria-label', MONTHS[m - 1] + ' ' + d + ': ' + WQ.nameOf(e) + (posted ? '. Opens the briefing.' : '. Opens the latest ' + WQ.nameOf(e) + ' briefing.'));
          c.appendChild(a);
        });
        td.className = 'covered-day';
        (function (box, dn, s) {
          box.addEventListener('mouseenter', function () { if (!pinned) show(box, s); });
          box.addEventListener('mouseleave', function () { hide(); });
          box.addEventListener('focusin', function () { if (!pinned) show(box, s); });
          box.addEventListener('focusout', function (ev) { if (!box.contains(ev.relatedTarget)) hide(); });
          // Touch: the day number opens the pinned list first (second tap follows); release names go straight to their briefing.
          dn.addEventListener('click', function (ev) {
            if (lastPointer !== 'touch' && lastPointer !== 'pen') return;
            if (pinned === box) return;
            ev.preventDefault(); show(box, s, true);
          });
        })(c, num, iso);
      } else if (evs) {
        var info = dayLink(evs, iso, d);
        c = el('a', 'd' + (isToday ? ' today' : '')); c.href = info.href;
        c.appendChild(el('span', 'day-number', String(d)));
        // Covered days name their releases ("Jobs", "CPI", "ECI"...) inside the cell; other release days are underlined by CSS.
        var seen = {};
        info.covered.forEach(function (e) { var s = shortName(e); if (!seen[s]) { seen[s] = 1; c.appendChild(el('span', 'release-name', s)); } });
        td.className = info.covered.length ? 'covered-day' : 'release-day';
        c.setAttribute('aria-label', info.label);
        (function (a, s) {
          a.addEventListener('mouseenter', function () { if (!pinned) show(a, s); });
          a.addEventListener('focus', function () { if (!pinned) show(a, s); });
          a.addEventListener('mouseleave', function () { hide(); });
          a.addEventListener('blur', function () { hide(); });
          a.addEventListener('click', function (ev) {
            if (lastPointer !== 'touch' && lastPointer !== 'pen') return;
            if (pinned === a) return;   // second tap follows the link
            ev.preventDefault(); show(a, s, true);
          });
        })(c, iso);
      } else { c = el('span', 'd' + (isToday ? ' today' : '')); c.appendChild(el('span', 'day-number', String(d))); }
      if (isToday) td.classList.add('current-day');
      if (isToday) c.setAttribute('aria-current', 'date');
      td.appendChild(c); tr.appendChild(td);
    }
    while (tr.children.length < 7) tr.appendChild(el('td'));
    tbody.appendChild(tr); hide(true);
  }
  host.addEventListener('pointerdown', function (e) { lastPointer = e.pointerType || 'mouse'; }, true);
  document.addEventListener('pointerdown', function (e) { if (pinned && !pop.contains(e.target) && !pinned.contains(e.target)) hide(true); });
  window.addEventListener('scroll', function () { hide(true); }, { passive: true });
  document.getElementById('mini-prev').addEventListener('click', function () { m--; if (m < 1) { m = 12; y--; } render(); renderList(true); });
  document.getElementById('mini-next').addEventListener('click', function () { m++; if (m > 12) { m = 1; y++; } render(); renderList(true); });
  if (todayBtn) todayBtn.addEventListener('click', function () { y = now.y; m = now.m; render(); renderList(true); });
  document.addEventListener('keydown', function (e) { if (e.key === 'Escape') hide(true); });
  render();
  releasesIndex.then(function (loaded) {
    if (!loaded || !loaded.collections) return;
    idx = loaded;
    render();
    renderList();
  });

  // List view: paginated releases for the selected month, sharing the month navigation with Calendar view.
  var calV = document.getElementById('cal-view'), listV = document.getElementById('list-view'), bc = document.getElementById('view-cal'), bl = document.getElementById('view-list');
  var listLabel = document.getElementById('list-label'), listRange = document.getElementById('list-range'), listPager = document.getElementById('list-pager');
  var PAGE_SIZE = 6, listPage = 1;
  function defaultListPage(monthEvents, totalPages) {
    if (y !== now.y || m !== now.m || !monthEvents.length) return 1;
    var todayIso = now.y + '-' + pad(now.m) + '-' + pad(now.d);
    for (var i = 0; i < monthEvents.length; i++) {
      if (monthEvents[i].release_date >= todayIso) return Math.floor(i / PAGE_SIZE) + 1;
    }
    return totalPages;
  }
  function renderList(resetPage) {
    var prefix = y + '-' + pad(m) + '-';
    var todayIso = now.y + '-' + pad(now.m) + '-' + pad(now.d);
    var monthEvents = data.events.filter(function (e) { return e.release_date && e.release_date.indexOf(prefix) === 0; })
      .sort(function (a, b) { return (a.release_date + (a.release_time || '99')).localeCompare(b.release_date + (b.release_time || '99')); });
    var total = monthEvents.length, totalPages = Math.max(1, Math.ceil(total / PAGE_SIZE));
    if (resetPage) listPage = defaultListPage(monthEvents, totalPages);
    if (listPage > totalPages) listPage = totalPages;
    if (listPage < 1) listPage = 1;
    if (listLabel) listLabel.textContent = MONTHS[m - 1] + ' ' + y;
    var start = (listPage - 1) * PAGE_SIZE, end = Math.min(start + PAGE_SIZE, total);
    if (listRange) listRange.textContent = total ? (start + 1) + '–' + end + ' of ' + total : '';
    var ag = document.getElementById('home-agenda'); ag.replaceChildren();
    if (!total) {
      ag.appendChild(el('li', 'meta', 'No releases in the saved calendar for this month.'));
    } else {
      monthEvents.slice(start, end).forEach(function (e) {
        var p = e.release_date.split('-'), dow = new Date(Date.UTC(+p[0], +p[1] - 1, +p[2])).getUTCDay();
        var li = el('li', e.release_date === todayIso ? 'is-today' : '');
        var href = e.covered && idx && WQ.briefingFor(e, idx);
        var coveredHref = href || WQ.latestFor(e);
        var extHref = !e.covered && e.release_url;
        var a = el('a', 'when', DAYS[dow].slice(0, 3) + ', ' + MONTHS[+p[1] - 1].slice(0, 3) + ' ' + (+p[2]) + (e.release_date === todayIso ? ' (Today)' : ''));
        a.href = coveredHref || extHref || ('calendar/index.html#' + e.release_date);
        if (extHref) { a.target = '_blank'; a.rel = 'noopener'; }
        li.appendChild(a);
        li.appendChild(el('span', 'what', e.official_title + (e.reference_period && e.official_title.indexOf(e.reference_period) < 0 ? ' · ' + e.reference_period : '')));
        var meta = el('span', 'meta', clock(e.release_time) + ' · ' + e.agency + (extHref ? ' ↗' : '')); li.appendChild(meta);
        if (e.covered) { li.appendChild(document.createTextNode(' ')); li.appendChild(el('span', 'tag', href ? 'Briefing posted' : 'Covered here')); }
        ag.appendChild(li);
      });
    }
    if (listPager) {
      listPager.replaceChildren();
      listPager.hidden = totalPages <= 1;
      if (totalPages > 1) {
        var prevBtn = el('button', 'pager-step', 'Previous'); prevBtn.type = 'button'; prevBtn.disabled = listPage <= 1; prevBtn.setAttribute('aria-label', 'Previous page');
        prevBtn.addEventListener('click', function () { if (listPage > 1) { listPage--; renderList(); } });
        listPager.appendChild(prevBtn);
        var nums = el('div', 'pager-pages');
        for (var pIdx = 1; pIdx <= totalPages; pIdx++) {
          (function (n) {
            var btn = el('button', 'pager-num', String(n)); btn.type = 'button'; btn.setAttribute('aria-label', 'Page ' + n);
            if (n === listPage) btn.setAttribute('aria-current', 'page');
            btn.addEventListener('click', function () { if (listPage !== n) { listPage = n; renderList(); } });
            nums.appendChild(btn);
          })(pIdx);
        }
        listPager.appendChild(nums);
        var nextBtn = el('button', 'pager-step', 'Next'); nextBtn.type = 'button'; nextBtn.disabled = listPage >= totalPages; nextBtn.setAttribute('aria-label', 'Next page');
        nextBtn.addEventListener('click', function () { if (listPage < totalPages) { listPage++; renderList(); } });
        listPager.appendChild(nextBtn);
      }
    }
  }
  renderList(true);
  releaseCalendarDate.onChange(function (current, previous) {
    if (y === previous.y && m === previous.m) { y = current.y; m = current.m; }
    now = current; render(); renderList(true);
  });
  function setView(list) {
    if (list) renderList(true);
    calV.hidden = list; listV.hidden = !list; hide(true);
    bc.setAttribute('aria-pressed', String(!list)); bl.setAttribute('aria-pressed', String(list));
  }
  bc.addEventListener('click', function () { setView(false); });
  bl.addEventListener('click', function () { setView(true); });
})();

// Current questions and categorical topic tabs (Option A).
// questions/index.json (written by `python3 -m editor questions ...` and by every question Publish) lists the current set, categories, and archive.
// questions/index.js carries the same data as a script so file:// opens also get the full topic tabs.
// The questions baked into index.html stay as the no-JS / fetch-failure fallback.
(function () {
  var list = document.querySelector('.question-list'); if (!list) return;
  var tabsBar = document.getElementById('q-tabs-bar');
  var tabsWrap = document.getElementById('q-tabs');
  var filterBtn = document.getElementById('q-filter-toggle');
  var filterRow = document.getElementById('q-filter-row');
  var filterInput = document.getElementById('q-filter-input');
  var filterCount = document.getElementById('q-filter-count');
  var pastLink = document.querySelector('.past-questions');

  var state = {
    tab: 'featured',
    featured: [],
    all: [],
    categories: [],
    catLabels: {}
  };

  function el(tag, cls, text) {
    var e = document.createElement(tag);
    if (cls) e.className = cls;
    if (text != null) e.textContent = text;
    return e;
  }

  function questionHref(q) {
    return q.href || (q.latest && /^[a-z0-9-]+$/.test(q.slug) ? 'questions/' + q.slug + '/index.html' : null);
  }

  function makeLi(q, showMeta) {
    var li = el('li', 'q');
    var t = el('span', 't', q.title);
    var href = questionHref(q);
    if (href) {
      var a = document.createElement('a');
      a.href = href;
      a.appendChild(t);
      li.appendChild(a);
    } else {
      li.appendChild(t);
    }
    if (q.answer) {
      var p = el('p', 'ans');
      p.appendChild(el('span', '', q.answer));
      li.appendChild(p);
    }
    if (showMeta) {
      var meta = el('div', 'q-meta-line');
      meta.appendChild(el('span', q.status === 'current' ? 'q-meta-current' : '', q.status === 'current' ? 'Featured on homepage' : 'Archive briefing'));
      var catLabel = q.category && state.catLabels[q.category];
      if (catLabel) meta.appendChild(el('span', 'q-meta-topic', catLabel));
      li.appendChild(meta);
    }
    return li;
  }

  function renderList() {
    if (!state.all.length) return;
    var words = filterInput ? filterInput.value.trim().toLowerCase().split(/\s+/).filter(Boolean) : [];
    var pool = state.tab === 'featured'
      ? state.featured
      : state.tab === 'all'
        ? state.all
        : state.all.filter(function (q) { return q.category === state.tab; });

    var rows = words.length
      ? state.all.filter(function (q) {
          var catLabel = (q.category && state.catLabels[q.category]) || '';
          var hay = [q.title, q.slug, q.summary, q.answer, catLabel].join(' ').toLowerCase();
          return words.every(function (w) { return hay.indexOf(w) >= 0; });
        })
      : pool;

    var isFiltered = state.tab !== 'featured' || words.length > 0;
    list.classList.toggle('is-filtered', isFiltered);

    if (!rows.length) {
      list.replaceChildren(el('li', 'q-empty', 'No matching questions. Try a broader term, such as “prices” or “jobs”.'));
    } else {
      list.replaceChildren.apply(list, rows.map(function (q) {
        return makeLi(q, isFiltered);
      }));
    }
    if (filterCount) {
      filterCount.textContent = words.length
        ? rows.length + (rows.length === 1 ? ' match across all topics' : ' matches across all topics')
        : '';
    }
  }

  function renderTabs() {
    if (!tabsBar || !tabsWrap) return;
    var tabDefs = [{ id: 'featured', label: 'Featured', count: state.featured.length }];
    state.categories.forEach(function (c) {
      var n = state.all.filter(function (q) { return q.category === c.id; }).length;
      if (n > 0) tabDefs.push({ id: c.id, label: c.label, count: n });
    });
    tabDefs.push({ id: 'all', label: 'All questions', count: state.all.length });

    if (tabDefs.length <= 2) return;
    if (!tabDefs.some(function (t) { return t.id === state.tab; })) state.tab = 'featured';

    tabsWrap.replaceChildren();
    tabDefs.forEach(function (t) {
      var btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'q-tab';
      btn.setAttribute('role', 'tab');
      btn.setAttribute('aria-selected', String(t.id === state.tab));
      btn.setAttribute('data-tab', t.id);
      btn.appendChild(document.createTextNode(t.label));
      btn.appendChild(el('span', 'tab-n', String(t.count)));
      btn.addEventListener('click', function () {
        state.tab = t.id;
        tabsWrap.querySelectorAll('.q-tab').forEach(function (b) {
          b.setAttribute('aria-selected', String(b === btn));
        });
        if (filterInput) filterInput.value = '';
        renderList();
      });
      tabsWrap.appendChild(btn);
    });
    tabsBar.hidden = false;
    if (pastLink) pastLink.hidden = true;
  }

  function applyIndex(idx) {
    if (!idx || !Array.isArray(idx.questions) || !idx.questions.length) return;
    var by = {};
    idx.questions.forEach(function (q) { by[q.slug] = q; });

    state.categories = Array.isArray(idx.categories) ? idx.categories : [];
    state.catLabels = {};
    state.categories.forEach(function (c) { state.catLabels[c.id] = c.label; });

    state.all = idx.questions
      .filter(function (q) { return q.latest || q.href || q.status !== 'draft'; })
      .sort(function (a, b) {
        return (a.status === 'current' ? 0 : 1) - (b.status === 'current' ? 0 : 1)
          || ((a.order || 999) - (b.order || 999))
          || (b.latest || '').localeCompare(a.latest || '')
          || (b.last_published_at || '').localeCompare(a.last_published_at || '');
      });

    state.featured = Array.isArray(idx.current) && idx.current.length
      ? idx.current.map(function (slug) { return by[slug]; }).filter(Boolean)
      : state.all.filter(function (q) { return q.status === 'current'; });

    renderTabs();
    renderList();
  }

  if (filterBtn && filterRow && filterInput) {
    filterBtn.addEventListener('click', function () {
      var open = filterRow.hidden;
      filterRow.hidden = !open;
      filterBtn.setAttribute('aria-expanded', String(open));
      if (open) {
        filterInput.focus();
      } else {
        filterInput.value = '';
        renderList();
      }
    });
    filterInput.addEventListener('input', function (ev) {
      if (!ev.isComposing) renderList();
    });
    filterInput.addEventListener('compositionend', renderList);
  }

  if (window.QUESTIONS_INDEX) applyIndex(window.QUESTIONS_INDEX);
  if (!window.fetch) return;
  fetch('questions/index.json').then(function (r) { return r.ok ? r.json() : null; }).then(function (idx) {
    if (idx) applyIndex(idx);
  }).catch(function () {});
})();

// Release status: the desk under the masthead and the label on each Monthly data row.
// Two sources, both already on the page's load path:
//  - CALENDAR_DATA (calendar/assets/calendar.js): covered events carry analysis_url releases/<collection>/..., which gives each row its next date
//    and the desk its "Next release" (the earliest covered event whose start time has not passed).
//  - releasesIndex (releases/index.json): latest month and last_published_at per collection. last_published_at is the newest edition's publish
//    time, so a republish moves it ("Updated", not "First posted").
// Fallbacks: no calendar file drops the next dates; a failed fetch (file:// open, missing file) keeps the baked row labels and drops "Latest briefing".
// The block re-renders every minute, so a tab left open on release morning rolls "Today, 8:30 a.m. ET" over to the next release once it is out.
(function () {
  var desk = document.getElementById('desk'), nextItem = document.getElementById('desk-next'), latestItem = document.getElementById('desk-latest');
  var cal = window.CALENDAR_DATA, zone = (cal && cal.timezone) || 'America/New_York', events = cal && Array.isArray(cal.events) ? cal.events : [];
  var M = WQ.MONTHS, pad = WQ.pad, D = ['Sun','Mon','Tue','Wed','Thu','Fri','Sat'];
  var zoned = new Intl.DateTimeFormat('en-CA', { timeZone: zone, year: 'numeric', month: '2-digit', day: '2-digit' });
  function el(tag, cls, text) { var e = document.createElement(tag); if (cls) e.className = cls; if (text) e.textContent = text; return e; }
  function clock(t) { if (!t) return ''; var h = +t.slice(0, 2), pm = h >= 12; h = h % 12 || 12; return h + ':' + t.slice(3) + ' ' + (pm ? 'p.m.' : 'a.m.') + ' ET'; }
  function quarterOrMonth(c) {
    // A quarterly release (frequency "quarterly") prints the quarter, "2026 Q3", not the quarter-end month.
    return c.frequency === 'quarterly' ? c.latest.slice(0, 4) + ' Q' + Math.ceil(+c.latest.slice(5) / 3) : M[+c.latest.slice(5) - 1] + ' ' + c.latest.slice(0, 4);
  }
  // Rows keyed by collection, with the label baked into index.html kept as the fallback text.
  var rows = {};
  Array.prototype.forEach.call(document.querySelectorAll('.releases li.live'), function (li) {
    var a = li.querySelector('a'), s = li.querySelector('.status'), c = a && /^releases\/([a-z0-9-]+)\/index\.html$/.exec(a.getAttribute('href') || '');
    if (c && s) rows[c[1]] = { status: s, baked: s.textContent.trim() };
  });
  var idx;   // undefined while releases/index.json loads, null if it failed

  function render() {
    var nowMs = Date.now(), todayIso = zoned.format(new Date(nowMs)), thisYear = +todayIso.slice(0, 4);
    var tomorrowIso = new Date(Date.UTC(thisYear, +todayIso.slice(5, 7) - 1, +todayIso.slice(8) + 1)).toISOString().slice(0, 10);
    // Calendar-day label in the schedule's zone: "Nov 25", with the year only when it is not this year.
    function day(isoDate) { var p = isoDate.split('-'); return M[+p[1] - 1].slice(0, 3) + ' ' + (+p[2]) + (+p[0] !== thisYear ? ', ' + p[0] : ''); }
    // A UTC timestamp as the calendar day it falls on in the schedule's zone (a 9 p.m. ET publish is that day, not the next UTC day).
    function dayOf(stamp) { var t = new Date(stamp); if (isNaN(t)) return null; var d = zoned.format(t); return d === todayIso ? 'today' : day(d); }

    // Upcoming covered events, earliest first. Start time decides "upcoming", so a release drops off the desk once it is out.
    var upcoming = events.filter(function (e) {
      if (!e.covered || !e.release_date) return false;
      var t = Date.parse(e.starts_at_utc || '');
      return isNaN(t) ? e.release_date >= todayIso : t > nowMs;
    }).sort(function (a, b) { return (a.starts_at_utc || a.release_date).localeCompare(b.starts_at_utc || b.release_date); });
    var nextFor = {};
    upcoming.forEach(function (e) { var c = WQ.collectionOf(e.analysis_url); if (c && !nextFor[c]) nextFor[c] = e; });

    var hasNext = false;
    if (nextItem && upcoming.length) {
      var first = upcoming[0], sameTime = upcoming.filter(function (e) { return e.release_date === first.release_date && e.release_time === first.release_time; });
      var p = first.release_date.split('-'), dow = D[new Date(Date.UTC(+p[0], +p[1] - 1, +p[2])).getUTCDay()];
      var label = first.release_date === todayIso ? 'Today' : first.release_date === tomorrowIso ? 'Tomorrow, ' + day(first.release_date) : dow + ', ' + day(first.release_date);
      var dd = nextItem.querySelector('dd'); dd.replaceChildren();
      var when = el('a', 'desk-when', label + (first.release_time ? ', ' + clock(first.release_time) : ''));
      // One release at that time: open its collection's latest briefing (what just happened). Two at once: the full calendar for that day.
      var colls = {}; sameTime.forEach(function (e) { colls[WQ.collectionOf(e.analysis_url)] = 1; });
      when.href = (Object.keys(colls).length === 1 && WQ.latestFor(first)) || 'calendar/index.html#' + first.release_date; dd.appendChild(when);
      // Short names only ("GDP and PCE"): the full titles, periods and estimate stage wrapped the desk line. The calendar has the detail.
      var seenShort = {}, named = sameTime.filter(function (e) { var s = WQ.shortName(e); return seenShort[s] ? false : (seenShort[s] = 1); });
      if (Object.keys(colls).length > 1) {
        named.forEach(function (e, i) {
          if (i) dd.appendChild(document.createTextNode(i === named.length - 1 ? ' and ' : ', '));
          var posted = idx && WQ.briefingFor(e, idx), link = el('a', 'desk-release', WQ.shortName(e));
          link.href = posted || WQ.latestFor(e) || when.href;
          link.setAttribute('aria-label', 'Latest ' + WQ.nameOf(e) + ' briefing');
          dd.appendChild(link);
        });
      } else dd.appendChild(document.createTextNode(named.map(WQ.shortName).join(' and ')));
      hasNext = true;
    }
    if (nextItem) nextItem.hidden = !hasNext;

    // Rows wait for the index (or its failure) so the baked label is not briefly followed by a next date and then replaced.
    var newest = null;
    if (idx !== undefined) Object.keys(rows).forEach(function (key) {
      var row = rows[key], c = idx && idx.collections && idx.collections[key], bits = [];
      if (c && /^\d{4}-\d{2}$/.test(c.latest)) {
        bits.push(quarterOrMonth(c) + ' data');
        var up = c.last_published_at && dayOf(c.last_published_at);
        if (up) bits.push('Updated ' + up);
        if (up && (!newest || c.last_published_at > newest.c.last_published_at)) newest = { key: key, c: c };
      } else bits.push(row.baked);
      if (nextFor[key]) bits.push('Next ' + (nextFor[key].release_date === todayIso ? 'today' : day(nextFor[key].release_date)));
      // Each segment wraps as a unit, so a narrow box breaks at the dots, not inside "Next Dec 4".
      row.status.replaceChildren();
      bits.forEach(function (b, i) { if (i) row.status.appendChild(document.createTextNode(' · ')); row.status.appendChild(el('span', 'seg', b)); });
    });
    if (latestItem && newest) {
      var ld = latestItem.querySelector('dd'); ld.replaceChildren();
      ld.appendChild(el('span', 'desk-when', 'Updated ' + dayOf(newest.c.last_published_at)));
      var a = el('a', '', WQ.names[newest.key] || newest.c.title); a.href = 'releases/' + newest.key + '/index.html';
      ld.appendChild(a); ld.appendChild(document.createTextNode(', ' + quarterOrMonth(newest.c) + ' data'));
    }
    if (latestItem) latestItem.hidden = !newest;
    if (desk) desk.hidden = !(hasNext || newest);
  }

  render();
  releasesIndex.then(function (loaded) { idx = loaded && loaded.collections ? loaded : null; render(); });
  window.setInterval(render, 60000);
  document.addEventListener('visibilitychange', function () { if (!document.hidden) render(); });
})();

// Animated homepage previews (Labor Market + GDP & GDI) share one Pause/Play motion toggle and honor prefers-reduced-motion.
(function () {
  const images = Array.from(document.querySelectorAll('.viz-preview[data-animated-src]'));
  const toggle = document.getElementById('viz-motion');
  if (!images.length || !toggle) return;
  const statics = images.map(img => img.getAttribute('src'));
  const preference = matchMedia('(prefers-reduced-motion: reduce)');
  let playing = !preference.matches;
  function setMotion(next) {
    playing = next;
    images.forEach((img, i) => { img.src = playing ? img.dataset.animatedSrc : statics[i]; });
    toggle.textContent = playing ? 'Pause motion' : 'Play motion';
  }
  setMotion(playing);
  toggle.hidden = false;
  toggle.onclick = () => setMotion(!playing);
  preference.addEventListener('change', () => setMotion(!preference.matches));
})();
