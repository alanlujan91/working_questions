// Release calendar. Reads only the saved static file assets/calendar.json; no agency requests.
(function () {
  var DATA_URL = 'assets/calendar.json', BASE = '../';
  var MONTHS = ['January','February','March','April','May','June','July','August','September','October','November','December'];
  var DAYS = ['Sunday','Monday','Tuesday','Wednesday','Thursday','Friday','Saturday'];
  var ORD = { '1st': 1, first: 1, '2nd': 2, second: 2, '3rd': 3, third: 3, '4th': 4, fourth: 4 };
  var $ = function (id) { return document.getElementById(id); };
  var state = { data: null, idx: window.RELEASES_INDEX || null, y: 0, m: 0, agency: 'all', covered: false, day: null, lastDay: null };

  function el(tag, attrs, kids) {
    var e = document.createElement(tag);
    Object.keys(attrs || {}).forEach(function (k) { if (k === 'text') e.textContent = attrs[k]; else e.setAttribute(k, attrs[k]); });
    (kids || []).forEach(function (c) { e.appendChild(typeof c === 'string' ? document.createTextNode(c) : c); });
    return e;
  }
  function parts(d) { var p = d.split('-'); return { y: +p[0], m: +p[1], d: +p[2] }; }
  function weekday(y, m, d) { return new Date(Date.UTC(y, m - 1, d)).getUTCDay(); }
  function longDate(d) { var p = parts(d); return DAYS[weekday(p.y, p.m, p.d)] + ', ' + MONTHS[p.m - 1] + ' ' + p.d + ', ' + p.y; }
  function shortMonthDay(m, d) { return MONTHS[m - 1].slice(0, 3) + ' ' + d; }
  function clock(t) {
    if (!t) return null;
    var h = +t.slice(0, 2), mi = t.slice(3, 5), pm = h >= 12; h = h % 12 || 12;
    return h + ':' + mi + ' ' + (pm ? 'p.m.' : 'a.m.');
  }
  function pad(n) { return (n < 10 ? '0' : '') + n; }
  var today = releaseCalendarDate.today;

  function collectionOf(url) { var s = /^releases\/([a-z0-9-]+)\//.exec(url || ''); return s && s[1]; }
  function quarter(e) { var q = /^(\S+) Quarter (\d{4})$/i.exec(e.reference_period || ''); var n = q && ORD[q[1].toLowerCase()]; return n ? { y: q[2], q: n } : null; }
  function editionKey(e) {
    var q = quarter(e); if (q) return q.y + '-' + pad(q.q * 3);
    var m = /^([A-Z][a-z]+) (\d{4})$/.exec(e.reference_period || ''), i = m ? MONTHS.indexOf(m[1]) : -1;
    return i >= 0 ? m[2] + '-' + pad(i + 1) : null;
  }
  function briefingFor(e) {
    var idx = state.idx, c = collectionOf(e.analysis_url), k = editionKey(e), col = c && idx && idx.collections && idx.collections[c];
    if (!col || !k || !Array.isArray(col.months) || col.months.indexOf(k) < 0) return null;
    var start = Date.parse(e.starts_at_utc || ''); if (isNaN(start) || start > Date.now()) return null;
    if (k === col.latest && !(Date.parse(col.last_published_at || '') >= start)) return null;
    return BASE + 'releases/' + c + '/' + k + '/index.html';
  }

  function syncHash() {
    if (!window.history || !history.replaceState) return;
    if (state.day) {
      history.replaceState(null, '', '#' + state.y + '-' + pad(state.m) + '-' + pad(state.day));
    } else if (/^#\d{4}-\d{2}-\d{2}$/.test(location.hash)) {
      history.replaceState(null, '', location.pathname + location.search);
    }
  }

  function importedYears() {
    var s = {}; Object.keys(state.data.agencies).forEach(function (a) { state.data.agencies[a].years.forEach(function (y) { s[y] = true; }); });
    return s;
  }
  function passes(e) {
    return (state.agency === 'all' || e.agency === state.agency) && (!state.covered || e.covered);
  }
  // Undated (TBA) events belong to the month the agency targets (target_month, YYYY-MM). One with no
  // target month is listed in every month of the year its snapshot covers, never in other years.
  function tbaEvents() {
    var ym = state.y + '-' + pad(state.m);
    return state.data.events.filter(function (e) {
      if (e.release_date) return false;
      if (e.target_month) return e.target_month === ym;
      var sy = /-(\d{4})$/.exec(e.snapshot_id || '');
      return !!sy && +sy[1] === state.y;
    });
  }
  function monthEvents() {
    var prefix = state.y + '-' + pad(state.m) + '-';
    return state.data.events.filter(function (e) { return e.release_date && e.release_date.indexOf(prefix) === 0; });
  }

  function renderGrid(evs) {
    var tbody = $('grid').querySelector('tbody'); tbody.innerHTML = '';
    var first = weekday(state.y, state.m, 1), n = new Date(Date.UTC(state.y, state.m, 0)).getUTCDate(), t = today();
    var counts = {}, cov = {};
    evs.filter(passes).forEach(function (e) { var d = +e.release_date.slice(8); counts[d] = (counts[d] || 0) + 1; if (e.covered) cov[d] = true; });
    var tr = el('tr');
    for (var i = 0; i < first; i++) tr.appendChild(el('td', { 'class': 'blank' }));
    for (var d = 1; d <= n; d++) {
      if (tr.children.length === 7) { tbody.appendChild(tr); tr = el('tr'); }
      var c = counts[d] || 0;
      var b = el('button', { type: 'button', 'class': 'day' + (cov[d] ? ' has-covered' : '') + (t.y === state.y && t.m === state.m && t.d === d ? ' today' : ''),
        'aria-pressed': String(state.day === d), 'data-day': d,
        'aria-label': MONTHS[state.m - 1] + ' ' + d + ': ' + (c ? c + (c === 1 ? ' release' : ' releases') : 'no releases') + (cov[d] ? ', includes covered here' : '') },
        [el('span', { 'class': 'n', text: d }), el('span', { 'class': 'c', text: c ? String(c) : '' })]);
      if (b.classList.contains('today')) b.setAttribute('aria-current', 'date');
      b.addEventListener('click', function () {
        var v = +this.getAttribute('data-day');
        if (state.day === v) { state.lastDay = v; state.day = null; }
        else { state.day = v; state.lastDay = v; }
        syncHash();
        render();
      });
      tr.appendChild(el('td', {}, [b]));
    }
    while (tr.children.length < 7) tr.appendChild(el('td', { 'class': 'blank' }));
    tbody.appendChild(tr);
  }

  function eventNode(e) {
    var t = e.schedule_status === 'TBA' ? 'TBA' : (clock(e.release_time) || 'Time not listed');
    var labelText = e.official_title + (e.reference_period && e.official_title.indexOf(e.reference_period) < 0 ? ' · ' + e.reference_period : '');
    var officialUrl = e.release_url || e.source_url;
    var main = el('div', { 'class': 'event-main' });

    if (e.covered) {
      var postedHref = briefingFor(e);
      var link = el('a', { 'class': 'release-link', href: postedHref || (BASE + e.analysis_url), text: labelText });
      main.appendChild(link);
      main.appendChild(el('span', { 'class': 'tag', text: postedHref ? 'Briefing posted' : 'Our analysis' }));
      if (e.schedule_status && e.schedule_status !== 'scheduled' && e.schedule_status !== 'TBA') {
        main.appendChild(el('span', { 'class': 'status-pill', text: e.schedule_status.charAt(0).toUpperCase() + e.schedule_status.slice(1) }));
      }
      if (officialUrl) {
        main.appendChild(el('a', {
          'class': 'agency-link',
          href: officialUrl,
          target: '_blank',
          rel: 'noopener',
          'aria-label': 'Official ' + e.agency + ' page for ' + e.official_title,
          text: e.agency + ' ↗'
        }));
      }
    } else {
      var ext = el('a', { 'class': 'release-link', href: officialUrl, target: '_blank', rel: 'noopener', text: labelText });
      main.appendChild(ext);
      if (e.schedule_status && e.schedule_status !== 'scheduled' && e.schedule_status !== 'TBA') {
        main.appendChild(el('span', { 'class': 'status-pill', text: e.schedule_status.charAt(0).toUpperCase() + e.schedule_status.slice(1) }));
      }
      main.appendChild(el('span', { 'class': 'agency-badge', text: e.agency + ' ↗', 'aria-hidden': 'true' }));
    }

    return el('li', { 'class': 'event' + (e.covered ? ' covered' : '') }, [
      el('span', { 'class': 't', text: t }),
      main
    ]);
  }

  function renderAgenda(evs) {
    var host = $('agenda'); host.innerHTML = '';
    var list = evs.filter(passes);
    var tba = tbaEvents().filter(passes);
    if (state.day) list = list.filter(function (e) { return +e.release_date.slice(8) === state.day; });
    var label = MONTHS[state.m - 1] + ' ' + state.y;
    var dayFilter = $('dayfilter'), clearBtn = $('clear-day');
    if (state.day) {
      dayFilter.hidden = false;
      $('dayfilter-text').textContent = 'Showing ' + longDate(state.y + '-' + pad(state.m) + '-' + pad(state.day)) + '.';
      clearBtn.textContent = 'Show whole month';
    } else if (state.lastDay) {
      dayFilter.hidden = false;
      $('dayfilter-text').textContent = 'Showing all of ' + label + '.';
      clearBtn.textContent = 'Back to ' + shortMonthDay(state.m, state.lastDay);
    } else {
      dayFilter.hidden = true;
    }
    var groups = {}, order = [];
    list.forEach(function (e) { if (!groups[e.release_date]) { groups[e.release_date] = []; order.push(e.release_date); } groups[e.release_date].push(e); });
    order.forEach(function (d) {
      var ul = el('ul', { 'class': 'items' }); groups[d].forEach(function (e) { ul.appendChild(eventNode(e)); });
      host.appendChild(el('div', { 'class': 'dategroup' }, [el('h3', { text: longDate(d) }), ul]));
    });
    if (tba.length && !state.day) {
      var u = el('ul', { 'class': 'items' }); tba.forEach(function (e) { u.appendChild(eventNode(e)); });
      host.appendChild(el('div', { 'class': 'dategroup' }, [el('h3', { text: tba.every(function (e) { return e.target_month; }) ? 'Expected in ' + label + ', date to be announced' : 'Date to be announced' }), u]));
    }
    var msg = '';
    var all = monthEvents();
    if (!importedYears()[state.y]) msg = state.y + ' has not been imported, so no releases are shown. This does not mean there are none. It can be imported with calendar/scripts/import.R (see calendar/README.md).';
    else if (!all.length && !tba.length) msg = 'No imported releases in ' + label + '.';
    else if (!list.length && !tba.length) msg = state.day ? 'No releases match the filters on this day.' : 'No releases in ' + label + ' match the filters. Clear a filter to see the ' + all.length + ' imported releases.';
    else msg = list.length + (list.length === 1 ? ' release' : ' releases') + (state.day ? '' : ' in ' + label) + '.';
    $('status').textContent = msg;
  }

  function renderProvenance() {
    var p = $('provenance'); p.innerHTML = '';
    var a = state.data.agencies;
    Object.keys(a).forEach(function (k) {
      var yrs = a[k].years.map(function (y) { return y + ' retrieved ' + a[k].retrieved_at[y].slice(0, 10); }).join('; ');
      p.appendChild(el('p', { text: k + ': ' + yrs + '.' }));
    });
    p.appendChild(el('p', { text: 'Each year is imported once, around the start of the year, and refreshed by hand if an agency changes dates. This page never contacts BLS or BEA. Agency dates can change after import; check the official agency page.' }));
  }

  function render() {
    $('month-label').textContent = MONTHS[state.m - 1] + ' ' + state.y;
    var evs = monthEvents();
    renderGrid(evs); renderAgenda(evs);
  }
  function shift(n) {
    state.m += n;
    if (state.m < 1) { state.m = 12; state.y--; }
    if (state.m > 12) { state.m = 1; state.y++; }
    state.day = null; state.lastDay = null;
    syncHash();
    render();
  }

  function init(data) {
    state.data = data; var t = today(); state.y = t.y; state.m = t.m;
    var h = /^#(\d{4})-(\d{2})-(\d{2})$/.exec(location.hash);
    if (h) { state.y = +h[1]; state.m = +h[2]; state.day = +h[3]; state.lastDay = +h[3]; }
    $('prev').addEventListener('click', function () { shift(-1); });
    $('next').addEventListener('click', function () { shift(1); });
    $('today').addEventListener('click', function () {
      var n = today(); state.y = n.y; state.m = n.m; state.day = null; state.lastDay = null;
      syncHash(); render();
    });
    $('clear-day').addEventListener('click', function () {
      if (state.day) { state.lastDay = state.day; state.day = null; }
      else if (state.lastDay) { state.day = state.lastDay; }
      syncHash(); render();
    });
    $('covered-only').addEventListener('change', function () { state.covered = this.checked; render(); });
    Array.prototype.forEach.call(document.querySelectorAll('input[name=agency]'), function (r) { r.addEventListener('change', function () { state.agency = this.value; render(); }); });
    releaseCalendarDate.onChange(function (current, previous) {
      if (!state.day && state.y === previous.y && state.m === previous.m) { state.y = current.y; state.m = current.m; state.lastDay = null; }
      render();
    });
    renderProvenance(); render();
  }

  function loadPublished() {
    if (!window.fetch) return;
    fetch(BASE + 'releases/index.json').then(function (r) { return r.ok ? r.json() : null; }).then(function (idx) {
      if (!idx || !idx.collections || !state.data) return;
      state.idx = idx;
      render();
    }).catch(function () {});
  }

  if (window.CALENDAR_DATA) { init(window.CALENDAR_DATA); loadPublished(); }
  else fetch(DATA_URL).then(function (r) { if (!r.ok) throw new Error(r.status); return r.json(); }).then(function (d) { init(d); loadPublished(); }).catch(function () {
    $('status').textContent = 'The saved calendar could not be loaded. Run calendar/scripts/build.R to create public/calendar/assets/calendar.js.';
  });
})();
