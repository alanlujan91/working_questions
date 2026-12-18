/* Shared chart renderer for the jobs dashboard.
 * Input: one chart spec (JSON written by R, schema 1). Output: an interactive
 * Observable Plot chart with a snapping crosshair, date/value tooltip, date window
 * controls, and a PNG download built from the SAME spec (so page and image agree).
 *
 * Spec (schema 1), values already in display units:
 *   id, type: "line" | "column" | "stacked_column", title, subtitle, caption
 *   series: [{key,label,color}], data: [{date:"YYYY-MM-DD", <key>: number|null}]
 *   y: {suffix,prefix,decimals,signed,domain,zero}   (formats ticks and tooltips)
 *   ref_lines: [{value,label,color,series?,solid?}]   (solid: true draws a firm, unbroken line instead of the dotted default;
 *     series: a series key; the line draws only while that series is shown)
 *   views[].y overrides y for that view (tabbed charts whose tabs have different units)
 *   show_latest: bool, windows: [{id,label,start|months|null}], default_window: id
 *   [G1 additive] type "grouped_column": side-by-side bars per month (one per series; null = no bar).
 *   [G1 additive] y.ticks: approximate y tick count.
 *   [G1 additive] y.tick_decimals: decimals for axis ticks only (tooltips use y.decimals).
 *   [G1 additive] bands: [{start,end?,label?}] shaded x-range (line charts).
 *   [G1 additive] point_labels: {from:"YYYY-MM-DD", series:key, decimals} dot + value label on each point from date.
 *   [G4 additive] series[].mark:"bar" in a line chart draws light 1-month columns under the lines.
 *   [G4 additive] type "category_bar": {groups:[{id,label}], data:[{group,name,value,order,tip}], color, y}.
 *   [G3 additive] vlines: [{date,label,color}] dotted vertical markers (line and column charts; columns centre it in the month).
 *   [G3 additive] bar_labels: true on stacked_column puts value labels inside segments tall enough (>= 15px), <= 30 months in view.
 *   [G3 additive] mark_dates: ["YYYY-MM-DD"] dot + value label for every series at those dates (line charts).
 *   [G3 additive] series[].dash: SVG dash array for a line; series[].tip_key: read tooltip values from another data key.
 *   [G3 additive] y.tip_decimals: decimals for tooltips only. opts.height on buildPlot (used by facet panels).
 *   [G3 additive] type "month_lines": data [{month:1..12, <key>}], one line per series over calendar months (seasonal
 *     overlay); label_keys:[key] labels that series' last point; no date windows; null = gap.
 *   [CPI additive] facet_type:"column" draws each facet panel as columns (default "line"); facet ref_lines still apply.
 *   [G3 additive] facets: [{id,label,series:[{key,label,color,dash?}]}] + legend:[{label,color,dash?}] draws small-multiple
 *     line panels with free y scales sharing one date window; composed into ONE svg so PNG download works.
 * Requires globals d3 and Plot (vendored). No network access.
 */
(function (global) {
  "use strict";
  // Chart colors and font come from site/theme.css (--chart-*); the literals are fallbacks if the variable is missing.
  var cs = global.document ? global.getComputedStyle(global.document.documentElement) : null;
  function tok(name, fallback) { return (cs && cs.getPropertyValue(name).trim()) || fallback; }
  var C1 = tok("--chart-1", "#0f5c66"), C2 = tok("--chart-2", "#d55e00"), C3 = tok("--chart-3", "#e0a81e"),
      C4 = tok("--chart-4", "#2f7eb2"), C5 = tok("--chart-5", "#7c4d8b"), CM = tok("--chart-muted", "#8b95a0");
  var NAVY = tok("--ink", "#16191d"), GREEN = C3, CORAL = C2, CREAM = tok("--chart-paper", "#ffffff");
  var BRAND_PALETTE = [C1, C2, C3, C4, C5];
  var EXTENDED_PALETTE = [C1, C2, C3, C4, C5, CM, "#5d9aa3", "#e6914d", "#9a76ad"];
  var FONT = tok("--chart-font", "Helvetica, Arial, sans-serif");

  // Map legacy/ad-hoc colors in frozen & live chart specs onto the Working Questions System 2 5-color palette
  // in strict brand order: 1-series -> C1, 2-series -> [C1, C2], 3 -> [C1, C2, C3], 4 -> [C1..C4], 5 -> [C1..C5].
  function _colorRole(raw) {
    if (!raw || typeof raw !== "string") return null;
    var h = raw.trim().toLowerCase();
    if (h.indexOf("rgba(") === 0 || h.indexOf("hsla(") === 0) return "translucent";
    if (/^#(000|111|222|333|454545|16191d)$/.test(h)) return "ink";
    if (/^#(caccd4|8d8b7f|595959|8b95a0|8c99a8|ccc|cccccc|bbb|bbbbbb|aaa|aaaaaa|999|999999|888|888888|777|777777|666|666666|d3d3d3|d9d9d9|e5e5e5|f9f9f9|fcf5f2)$/.test(h)) return "muted";
    return "active";
  }

  function _semanticSlot(raw) {
    var h = String(raw || "").trim().toLowerCase();
    if (h === C1.toLowerCase() || /^#(2c3254|1f5a7a|243a50|00366c|2166ac|205871|28587b|1d4e89|155b63|0f5c66|2d779c|2c7bb6|24718c)/.test(h)) return 0; // C1 Deep Teal
    if (h === C2.toLowerCase() || /^#(ff8361|a54848|ad492f|b2182b|b23a48|ef8a62|a51122|d95f02|a4322c|a84b35|aa4938|c94a38|b8685c|d55e00|e7298a|d93b8e)/.test(h)) return 1; // C2 Burnt Amber
    if (h === C3.toLowerCase() || /^#(bf812d|ebc382|e08b3c|cf9170|d49b27|e0a81e|d99b26)/.test(h)) return 2; // C3 Marigold
    if (h === C4.toLowerCase() || /^#(67a9cf|4a7fb5|70ad8f|19765b|1b7f5a|006228|004616|447449|97bc56|1b9e77|20705a|2a827a|a4cccc|2f7eb2|3b558c)/.test(h)) return 3; // C4 Sky Steel
    if (h === C5.toLowerCase() || /^#(755292|490062|6a3d9a|aa1c97|ed70a9|7570b3|7c4d8b|844d7b|ffbfa7|ffc0c0)/.test(h)) return 4; // C5 Deep Violet
    return -1;
  }

  function harmonizeSpec(spec) {
    if (!spec || spec._harmonized || spec.type === "table" || spec.type === "source_figure") return spec;
    var activeKeys = [], seenActive = {}, map = {};
    function collect(raw) {
      if (!raw || typeof raw !== "string") return;
      var k = raw.trim().toLowerCase();
      var role = _colorRole(k);
      if (role === "translucent") { map[k] = "rgba(15, 92, 102, 0.35)"; return; }
      if (role === "ink") { map[k] = NAVY; return; }
      if (role === "muted") { map[k] = CM; return; }
      if (!seenActive[k]) { seenActive[k] = 1; activeKeys.push(k); }
    }
    (spec.series || []).forEach(function (s) { collect(s && s.color); });
    (spec.overlay_lines || []).forEach(function (s) { collect(s && s.color); });
    (spec.facets || []).forEach(function (f) { (f && f.series || []).forEach(function (s) { collect(s && s.color); }); });
    (spec.legend || []).forEach(function (l) { collect(l && l.color); });
    (spec.groups || []).forEach(function (g) { collect(g && g.color); });
    if (typeof spec.color === "string") collect(spec.color);

    var n = activeKeys.length;
    var pool = n <= BRAND_PALETTE.length ? BRAND_PALETTE.slice(0, Math.max(1, n)) : EXTENDED_PALETTE.slice();
    var used = {};
    // Pass 1: honor semantic slot when it falls inside this chart's K-color System 2 pool (e.g. primary blue -> C1, warm coral -> C2).
    activeKeys.forEach(function (k) {
      var slot = _semanticSlot(k);
      if (slot >= 0 && slot < pool.length && !used[pool[slot]]) {
        map[k] = pool[slot];
        used[pool[slot]] = 1;
      }
    });
    // Pass 2: assign any remaining active colors to the next unused slot in System 2 brand order.
    activeKeys.forEach(function (k) {
      if (map[k]) return;
      var next = pool.find(function (c) { return !used[c]; }) || EXTENDED_PALETTE.find(function (c) { return !used[c]; }) || C1;
      map[k] = next;
      used[next] = 1;
    });

    function mapped(orig) {
      if (!orig || typeof orig !== "string") return orig;
      var k = orig.trim().toLowerCase();
      return map[k] || orig;
    }
    var out = Object.assign({}, spec, { _harmonized: true });
    if (spec.series) out.series = spec.series.map(function (s) { return s.color ? Object.assign({}, s, { color: mapped(s.color) }) : s; });
    if (spec.overlay_lines) out.overlay_lines = spec.overlay_lines.map(function (s) { return s.color ? Object.assign({}, s, { color: mapped(s.color) }) : s; });
    if (spec.facets) out.facets = spec.facets.map(function (f) {
      return Object.assign({}, f, {
        series: (f.series || []).map(function (s) { return s.color ? Object.assign({}, s, { color: mapped(s.color) }) : s; }),
        ref_lines: (f.ref_lines || []).map(function (r) { return r.color && map[r.color.toLowerCase()] ? Object.assign({}, r, { color: map[r.color.toLowerCase()] }) : r; })
      });
    });
    if (spec.legend) out.legend = spec.legend.map(function (l) { return l.color ? Object.assign({}, l, { color: mapped(l.color) }) : l; });
    if (spec.groups) out.groups = spec.groups.map(function (g) { return g.color ? Object.assign({}, g, { color: mapped(g.color) }) : g; });
    if (spec.ref_lines) out.ref_lines = spec.ref_lines.map(function (r) { return r.color && map[r.color.toLowerCase()] ? Object.assign({}, r, { color: map[r.color.toLowerCase()] }) : r; });
    if (spec.vlines) out.vlines = spec.vlines.map(function (v) { return v.color ? Object.assign({}, v, { color: mapped(v.color) }) : v; });
    if (spec.diverging_colors && spec.diverging_colors.length >= 2) out.diverging_colors = [C1, C2];
    if (typeof spec.color === "string") out.color = mapped(spec.color);
    return out;
  }
  var fmtMonth = d3.utcFormat("%B %Y"), fmtYear = d3.utcFormat("%Y");

  function fmtValue(v, y) {
    if (v == null || isNaN(v)) return "No data";
    y = y || {};
    var d = y.decimals == null ? 1 : y.decimals;
    var s = Math.abs(v).toLocaleString("en-US", { minimumFractionDigits: d, maximumFractionDigits: d });
    var isZero = Number(s.replace(/,/g, "")) === 0;   // a value that rounds to zero shows no sign (never "-0.00")
    var sign = isZero ? "" : (v < 0 ? "−" : (y.signed && v > 0 ? "+" : ""));
    return sign + (y.prefix || "") + s + (y.suffix || "");
  }

  function parseRows(spec) {
    return spec.data.map(function (r) {
      var o = Object.assign({}, r); o.date = new Date(r.date + "T00:00:00Z"); return o;
    });
  }

  function windowStart(spec, rows, win) {
    var last = d3.max(rows, function (r) { return r.date; });
    var first = d3.min(rows, function (r) { return r.date; });
    if (!win || win.start === null && win.months == null) return first;
    if (win.start) return new Date(win.start + "T00:00:00Z");
    var d = new Date(last); d.setUTCMonth(d.getUTCMonth() - (win.months - 1)); return d;
  }

  function windowPresets(container, wins, initial) {
    if (!container.closest(".briefing")) return wins;
    var december = wins.find(function (w) { return w.id === "dec2024"; });
    // Some cumulative charts already begin in December 2024. Preserve their
    // opening extent while keeping the separate December shortcut identifiable.
    var first = Object.assign({}, initial);
    if (first.id === "max" || /max|since dec(?:ember)? 2024/i.test(first.label)) first.label = "Default";
    return december && december.id !== first.id ? [first, december] : [first];
  }

  function stackedDomain(view, series) {
    var lo = 0, hi = 0;
    view.forEach(function (r) {
      var pos = 0, neg = 0;
      series.forEach(function (s) { var v = r[s.key]; if (v == null) return; if (v >= 0) pos += v; else neg += v; });
      hi = Math.max(hi, pos); lo = Math.min(lo, neg);
    });
    return [lo, hi];
  }

  // ---- Date axis anchored to the LATEST data month (Mike, 2026-11-06) --------------------------------------------------
  // dateBreaksGg is a line-for-line port of tidyusmacro::date_breaks_gg(n, last): the last data month is always a tick, then
  // every n-th month counting BACKWARD from it; never after the last month, never before the left limit. It is tested against
  // the R function (jobs/tests/test_axis_dates.R). axisTicks picks n from the window length and the width so labels never crowd.
  // Every tick reads like "Oct\n2026" (the legacy "%b\n%Y"), so the last label is always the latest month with its year.
  var AXIS_LABEL = d3.utcFormat("%b\n%Y");
  function monthStartUTC(d) { return new Date(Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), 1)); }
  function dateBreaksGg(n, last, firstLimit) {
    last = monthStartUTC(last);
    var start = monthStartUTC(firstLimit); if (last < start) start = last;
    var months = [];
    for (var d = new Date(start); d <= last; d = new Date(Date.UTC(d.getUTCFullYear(), d.getUTCMonth() + 1, 1))) months.push(d);
    var out = [];
    for (var i = months.length - 1; i >= 0; i -= n) out.push(months[i]);   // k, k-n, k-2n, ... (1-based in R)
    return out.reverse();
  }
  function chooseStep(nMonths, width) {
    var maxLabels = Math.max(3, Math.floor(width / 64)), steps = [1, 2, 3, 6, 12, 24, 36, 60, 120, 240];
    for (var i = 0; i < steps.length; i++) if (Math.floor((nMonths - 1) / steps[i]) + 1 <= maxLabels) return steps[i];
    return 240;
  }
  function latestDataDate(view, series) {
    for (var i = view.length - 1; i >= 0; i--)
      for (var j = 0; j < series.length; j++) if (view[i][series[j].key] != null) return view[i].date;
    return view.length ? view[view.length - 1].date : null;
  }
  function axisTicks(first, last, width) {
    var nMonths = (last.getUTCFullYear() - first.getUTCFullYear()) * 12 + last.getUTCMonth() - first.getUTCMonth() + 1;
    return dateBreaksGg(chooseStep(Math.max(1, nMonths), width), last, first);
  }

  // Decision (Mike, 2026-11-05): the ONLY gap a line bridges is the missing October 2025 survey month (spec.bridge_dates, filled
  // from config by build.R). The line is drawn straight across it for display; the data stays missing (tooltips read "No data",
  // nothing is estimated or used in any calculation). Every other gap stays a break. spec.bridge_gaps:false turns bridging off.
  function bridgeRows(spec, rows, key) {
    var dates = spec.bridge_dates;
    if (spec.bridge_gaps === false || !dates || !dates.length) return rows;
    var set = {}; dates.forEach(function (d) { set[d] = 1; });
    return rows.filter(function (r) {
      if (r[key] != null) return true;
      if (!(r.date instanceof Date)) {                          // month_lines rows: {month: 1..12, y2025: ...}; the series key carries the year
        var m = /^y(\d{4})$/.exec(key);
        return !(m && r.month != null && set[m[1] + "-" + (r.month < 10 ? "0" : "") + r.month + "-01"]);
      }
      return !set[r.date.toISOString().slice(0, 10)];          // drop only the listed missing months; other nulls break the line
    });
  }

  function containerBg() { return tok("--bg", CREAM); }

  function tickYFormat(spec, y) {
    var dedupeK = y.suffix === "k" && /\bthousands\b/i.test(spec.subtitle || "");
    return Object.assign({}, y, {
      signed: false,
      suffix: dedupeK ? "" : y.suffix,
      decimals: y.tick_decimals != null ? y.tick_decimals : y.decimals
    });
  }

  // ref_lines[].series names the series a line belongs to (e.g. that series' benchmark average). When the legend hides the
  // series, its line goes too. Lines without a series key (zero, targets, index bases) always draw.
  function withSeriesRefLines(spec) {
    var rls = spec.ref_lines;
    if (!rls || !rls.some(function (r) { return r.series; })) return spec;
    var keys = (spec.series || []).map(function (s) { return s.key; });
    return Object.assign({}, spec, { ref_lines: rls.filter(function (r) { return !r.series || keys.indexOf(r.series) >= 0; }) });
  }

  // Infer column bar width in whole months from the median gap between consecutive dates
  // (1 for monthly, 3 for quarterly, 12 for annual). Explicit spec.bar_months overrides.
  function barStepMonths(spec, rows) {
    if (spec.bar_months != null) return Math.max(1, Math.round(spec.bar_months));
    if (spec.annual) return 12;
    if (!rows || rows.length < 2) return 1;
    var diffs = [];
    for (var i = 1; i < rows.length; i++) {
      var a = rows[i - 1].date, b = rows[i].date;
      if (!(a instanceof Date) || !(b instanceof Date)) continue;
      var dm = (b.getUTCFullYear() - a.getUTCFullYear()) * 12 + (b.getUTCMonth() - a.getUTCMonth());
      if (dm > 0) diffs.push(dm);
    }
    if (!diffs.length) return 1;
    diffs.sort(function (a, b) { return a - b; });
    var med = diffs[Math.floor(diffs.length / 2)];
    if (med >= 11 && med <= 13) return 12;
    if (med >= 2 && med <= 4) return 3;
    return 1;
  }

  function buildPlot(spec, rows, start, width, opts) {
    opts = opts || {};
    var view = rows.filter(function (r) { return r.date >= start; });
    var y = spec.y || {}, series = spec.series, marks = [];
    spec = withSeriesRefLines(spec);   // drop ref lines whose series (ref_lines[].series) is hidden
    var height = opts.height || Math.round(Math.max(300, Math.min(560, width * 0.56)));   // [G3 additive] opts.height for facet panels
    var yDomain = y.domain || null;
    var stepMonths = barStepMonths(spec, rows);
    // Phase-preserving interval: quarterly collections date quarters at quarter-end months (Mar/Jun/Sep/Dec),
    // so Plot's built-in "quarter" interval (Jan/Apr/Jul/Oct) would shift bars off their dates.
    var barInterval = stepMonths === 1 ? "month" : {
      floor: function (d) { return d3.utcMonth.floor(d); },
      offset: function (d, k) { return d3.utcMonth.offset(d, (k == null ? 1 : k) * stepMonths); }
    };
    var barMid = function (d) { return new Date((+d + +d3.utcMonth.offset(d, stepMonths)) / 2); };
    // [G3 additive] vlines: [{date,label,color}] dotted vertical markers (descriptive date annotations).
    var vlineMarks = function (inView, centered) {
      (spec.vlines || []).forEach(function (vl) {
        var d0 = new Date(vl.date + "T00:00:00Z"), d = centered ? barMid(d0) : d0;
        if (!inView(d0)) return;
        marks.push(Plot.ruleX([d], { stroke: vl.color || C2, strokeDasharray: "2,4", strokeWidth: 1.4, strokeOpacity: 0.7 }));
        if (vl.label) marks.push(Plot.text([d], { x: function (q) { return q; }, text: function () { return vl.label; },
          frameAnchor: vl.anchor || "top", dy: vl.dy != null ? vl.dy : -2, dx: vl.align === "end" ? -6 : 5,
          textAnchor: vl.align || "start", fill: vl.color || C2, fontWeight: 700, fontSize: 11.5 }));
      });
    };

    (spec.ref_lines || []).forEach(function (rl) {
      if (rl.start && rl.end && view.length) {
        var from = new Date(Math.max(+view[0].date, Date.parse(rl.start)));
        var to = new Date(Math.min(+view[view.length - 1].date, Date.parse(rl.end)));
        if (from < to) marks.push(Plot.ruleY([{from: from, to: to, value: rl.value}],
          { x1: "from", x2: "to", y: "value", stroke: rl.color || "#777", strokeDasharray: "2,4", strokeWidth: 1.4 }));
        return;
      }
      marks.push(Plot.ruleY([rl.value], rl.solid ? { stroke: rl.color || "#222", strokeWidth: 1.8 } : { stroke: rl.color || "#777", strokeDasharray: "2,4", strokeWidth: 1.4 }));   // ref_lines[].solid: a firm line (e.g. zero)
      // Label sits just under the line, unless the line is in the bottom ~12% of the plot: then it goes above it, so it never
      // lands on the x-axis tick labels (the latest-month label now always occupies the bottom-right corner).
      var allVals = [rl.value]; view.forEach(function (r) { series.forEach(function (q) { if (r[q.key] != null) allVals.push(r[q.key]); }); });
      (spec.ref_lines || []).forEach(function (o) { allVals.push(o.value); });
      var lo = d3.min(allVals), hi = d3.max(allVals), nearBottom = hi > lo && (rl.value - lo) / (hi - lo) < 0.12;
      // ref_lines[].label_at: "start" puts the label at the left end instead of the right, for a chart whose end label would sit on it.
      var atStart = rl.label_at === "start";
      if (rl.label) marks.push(Plot.text([rl], { x: function () { return atStart ? d3.min(view, function (r) { return r.date; }) : d3.max(view, function (r) { return r.date; }); },
        y: "value", text: "label", textAnchor: atStart ? "start" : "end", dx: atStart ? 4 : 0, dy: nearBottom ? -7 : 12, fill: rl.color || "#555", fontWeight: 700, fontSize: 12 }));
    });

    if (spec.type === "line") {
      (spec.bands || []).forEach(function (b) {
        var vs = d3.min(view, function (r) { return r.date; }), ve = d3.max(view, function (r) { return r.date; });
        var x1 = new Date(Math.max(+new Date(b.start + "T00:00:00Z"), +vs));
        var x2 = b.end ? new Date(b.end + "T00:00:00Z") : ve;
        if (x2 < vs || x1 > ve) return;
        marks.push(Plot.rectX([{ x1: x1, x2: x2 }], { x1: "x1", x2: "x2", fill: NAVY, fillOpacity: 0.06 }));
        if (b.label) marks.push(Plot.text([b.label], { x: new Date((+x1 + +x2) / 2), frameAnchor: "top", dy: 10,
          fill: NAVY, fillOpacity: 0.45, fontWeight: 700, fontSize: 15 }));
      });
      // [G4 additive] series with mark:"bar" draw as light columns (one rect per period) UNDER the lines.
      series.forEach(function (s) { if (s.mark === "bar")
        marks.push(Plot.rectY(view, { x: "date", interval: barInterval, y: s.key, fill: s.color, fillOpacity: 0.25 })); });
      // Optional faint shaded gap between two lines, tinted in whichever series is higher.
      if (spec.difference_fill) (function (df) {
        var lineSeries = series.filter(function (s) { return s.mark !== "bar"; });
        var s0 = (df && df.keys && df.keys[0]) ? lineSeries.filter(function (s) { return s.key === df.keys[0]; })[0] : lineSeries[0];
        var s1 = (df && df.keys && df.keys[1]) ? lineSeries.filter(function (s) { return s.key === df.keys[1]; })[0] : lineSeries[1];
        if (!s0 || !s1 || !Plot.differenceY) return;
        var op = (df && df.opacity != null) ? df.opacity : 0.14;
        var diffRows = view.filter(function (r) { return r[s0.key] != null && r[s1.key] != null; });
        if (diffRows.length < 2) return;
        marks.push(Plot.differenceY(diffRows, {
          x: "date", y1: s1.key, y2: s0.key,
          positiveFill: s0.color, negativeFill: s1.color,
          positiveFillOpacity: op, negativeFillOpacity: op,
          stroke: "none", curve: "linear"
        }));
      })(spec.difference_fill);
      series.forEach(function (s) { if (s.mark !== "bar")
        marks.push(Plot.lineY(bridgeRows(spec, view, s.key), { x: "date", y: s.key, stroke: s.color, strokeWidth: s.width || 2.6, strokeOpacity: s.opacity == null ? 1 : s.opacity, curve: "linear", strokeDasharray: s.dash }));
      });
      vlineMarks(function (d) { return view.length && d >= view[0].date && d <= view[view.length - 1].date; });
      // [G3 additive] mark_dates: ["YYYY-MM-DD"] dot + value label for every series at those dates (if in view).
      (spec.mark_dates || []).forEach(function (md) {
        var d0 = new Date(md + "T00:00:00Z"), r0 = view.filter(function (r) { return +r.date === +d0; })[0];
        if (!r0) return;
        series.forEach(function (s) { if (r0[s.key] == null) return;
          marks.push(Plot.dot([r0], { x: "date", y: s.key, fill: s.color, r: 4 }),
            Plot.text([r0], { x: "date", y: s.key, text: function (d) { return fmtValue(d[s.key], y); },
              dy: -12, fill: s.color, fontWeight: 700, fontSize: 12 })); });
      });
      // Optional standalone benchmark points: [{date:"YYYY-MM-DD", value, label, color, dy?}]
      (spec.annotations || []).forEach(function (an) {
        var d0 = new Date(an.date + "T00:00:00Z");
        if (!view.length || d0 < view[0].date || d0 > view[view.length - 1].date) return;
        var pt = [{ date: d0, val: an.value }], col = an.color || C2;
        marks.push(Plot.dot(pt, { x: "date", y: "val", fill: col, stroke: "#ffffff", strokeWidth: 1.5, r: 5 }));
        if (an.label) marks.push(Plot.text(pt, { x: "date", y: "val", text: function () { return an.label; },
          dy: an.dy != null ? an.dy : 16, fill: col, stroke: containerBg(spec), strokeWidth: 3.5, paintOrder: "stroke", fontWeight: 700, fontSize: 12 }));
      });
      if (spec.point_labels) (function (pl) {
        var s = series.filter(function (q) { return q.key === pl.series; })[0] || series[0];
        var pts = view.filter(function (r) { return r.date >= new Date(pl.from + "T00:00:00Z") && r[s.key] != null; });
        var all = view.filter(function (r) { return r[s.key] != null; });
        // Label above local peaks and below local troughs (legacy placement rule).
        pts.forEach(function (r) {
          var i = all.indexOf(r), prev = all[i - 1], next = all[i + 1];
          var mid = (prev && next) ? (prev[s.key] + next[s.key]) / 2 : (prev ? prev[s.key] : next ? next[s.key] : r[s.key]);
          r._up = r[s.key] >= mid; });
        var ly = Object.assign({}, y, { decimals: pl.decimals == null ? y.decimals : pl.decimals });
        var halo = containerBg(spec);
        marks.push(Plot.dot(pts, { x: "date", y: s.key, fill: s.color, r: 3.2 }),
          Plot.text(pts, { x: "date", y: s.key, text: function (d) { return fmtValue(d[s.key], ly); },
            dy: -15, fill: s.color, stroke: halo, strokeWidth: 3.5, paintOrder: "stroke", fontWeight: 700, fontSize: 12, filter: function (d) { return d._up; } }),
          Plot.text(pts, { x: "date", y: s.key, text: function (d) { return fmtValue(d[s.key], ly); },
            dy: 17, fill: s.color, stroke: halo, strokeWidth: 3.5, paintOrder: "stroke", fontWeight: 700, fontSize: 12, filter: function (d) { return !d._up; } }));
      })(spec.point_labels);
      if (spec.show_latest) (function () {
        var ends = [];
        series.forEach(function (s) {
          if (s.mark === "bar") return;
          var pts = view.filter(function (r) { return r[s.key] != null; }), p = pts[pts.length - 1];
          if (p) ends.push({ s: s, p: p, val: p[s.key], dy: 0 });
        });
        if (ends.length > 1) {
          var vals = [];
          view.forEach(function (r) { series.forEach(function (q) { if (r[q.key] != null) vals.push(r[q.key]); }); });
          var lo = yDomain ? yDomain[0] : d3.min(vals), hi = yDomain ? yDomain[1] : d3.max(vals);
          var span = (hi - lo) || 1, plotH = Math.max(120, height - 70), minGap = 16;
          ends.sort(function (a, b) { return b.val - a.val; });
          ends.forEach(function (e) { e.py = (hi - e.val) / span * plotH; });
          for (var i = 1; i < ends.length; i++) {
            var prev = ends[i - 1], cur = ends[i];
            if (cur.py + cur.dy - (prev.py + prev.dy) < minGap) {
              cur.dy = (prev.py + prev.dy + minGap) - cur.py;
            }
          }
        }
        ends.forEach(function (e) {
          marks.push(Plot.dot([e.p], { x: "date", y: e.s.key, fill: e.s.color, r: 4.5 }),
            Plot.text([e.p], { x: "date", y: e.s.key, text: function (d) { return fmtValue(d[e.s.key], y); },
              fill: e.s.color, stroke: containerBg(spec), strokeWidth: 3, paintOrder: "stroke", fontWeight: 700, fontSize: 13, dx: 8, dy: e.dy, textAnchor: "start" }));
        });
      })();
    } else if (spec.type === "grouped_column") {
      // G1 additive. One band per month (fx), one bar per series (x). Missing estimate = no bar.
      var mixedYears = d3.group(view, function (r) { return r.date.getUTCFullYear(); }).size > 1;
      // Mike (2026-11-06): the latest month always carries its year ("Sep 2026"), even when every month is in one year.
      var labYear = d3.utcFormat("%b\n%Y"), labMon = d3.utcFormat("%b"), latestG = latestDataDate(view, series);
      var lab = function (d) { return (mixedYears || (latestG && +d === +latestG)) ? labYear(d) : labMon(d); };
      var gl = [], fxDomain = [];
      view.forEach(function (r) { var l = lab(r.date); if (fxDomain.indexOf(l) < 0) fxDomain.push(l); });   // chronological (Plot sorts band labels alphabetically otherwise)
      view.forEach(function (r) { series.forEach(function (s) {
        if (r[s.key] != null) gl.push({ m: lab(r.date), date: r.date, series: s.label, value: r[s.key], color: s.color,
          tip: fmtMonth(r.date) + "\n" + series.map(function (q) {
            return q.label + ": " + (r[q.key] == null ? "not yet published" : fmtValue(r[q.key], y)); }).join("\n") }); }); });
      if (!yDomain && gl.length) {   // pad so value labels clear the month axis
        var gv = gl.map(function (g) { return g.value; }), glo = Math.min(0, d3.min(gv)), ghi = Math.max(0, d3.max(gv));
        yDomain = [glo < 0 ? glo * 1.16 : 0, ghi > 0 ? ghi * 1.16 : 0]; }
      marks.push(Plot.ruleY([0], { stroke: "#444", strokeWidth: 1 }));
      marks.push(Plot.barY(gl, { fx: "m", x: "series", y: "value", fill: function (d) { return d.color; },
        title: function (d) { return d.tip; }, tip: true }));
      var nGroups = d3.group(view, function (r) { return +r.date; }).size;
      if (nGroups <= 14 && width / nGroups >= 120) {   // value labels only when each month group has room
        marks.push(Plot.text(gl, { fx: "m", x: "series", y: "value", text: function (d) { return fmtValue(d.value, y); },
          dy: -8, fill: NAVY, fontWeight: 700, fontSize: 11, filter: function (d) { return d.value >= 0; } }),
          Plot.text(gl, { fx: "m", x: "series", y: "value", text: function (d) { return fmtValue(d.value, y); },
            dy: 10, fill: NAVY, fontWeight: 700, fontSize: 11, filter: function (d) { return d.value < 0; } }));
      }
    } else {
      // Columns: zero baseline always included. One-row-per-month data; equal adjacent values are kept.
      var stacked = spec.type === "stacked_column";
      var ser = series.map(function (s) { return s; });
      var long = [];
      view.forEach(function (r) { ser.forEach(function (s) {
        if (r[s.key] != null) long.push({ date: r.date, series: s.label, key: s.key, value: r[s.key], color: s.color }); }); });
      var colorMap = {}; ser.forEach(function (s) { colorMap[s.label] = s.color; });
      marks.push(Plot.ruleY([0], { stroke: "#444", strokeWidth: 1 }));
      // [G2 additive fix] Columns use a temporal (utc) x scale and rectY sized to the series cadence
      // (1 month for monthly, 3 months for quarterly, 12 for annual). Drop inset on very dense views so bars never vanish.
      var nSlots = view.length ? Math.max(1, ((view[view.length - 1].date.getUTCFullYear() - view[0].date.getUTCFullYear()) * 12 +
        (view[view.length - 1].date.getUTCMonth() - view[0].date.getUTCMonth())) / stepMonths + 1) : 1;
      var slotPx = Math.max(80, width - 68) / nSlots;
      var barInset = slotPx >= 5 ? 1 : (slotPx >= 2.5 ? 0.5 : 0);
      marks.push(Plot.rectY(long, { x: "date", interval: barInterval, y: "value", insetLeft: barInset, insetRight: barInset,
        fill: function (d) { return (!stacked && spec.diverging_colors && d.value < 0) ? spec.diverging_colors[1] : d.color; } }));
      // [G3 additive] vlines on column charts, drawn through the middle of the bar.
      vlineMarks(function (d) { return view.some(function (r) { return +r.date === +d; }); }, true);
      // [G3 additive] bar_labels: white value labels centred in each stacked segment, only where the segment is tall
      // enough to hold one (>= 15px) and the window shows <= 30 periods. Stacking order = series order.
      if (stacked && spec.bar_labels && view.length <= 30) {
        var yd = yDomain || stackedDomain(view, ser), plotH = height - 70, span = (yd[1] - yd[0]) || 1, labs = [];
        view.forEach(function (r) { var pos = 0, neg = 0, cx = barMid(r.date);
          ser.forEach(function (s) { var v = r[s.key]; if (v == null) return; var mid;
            if (v >= 0) { mid = pos + v / 2; pos += v; } else { mid = neg + v / 2; neg += v; }
            if (Math.abs(v) / span * plotH >= 15) labs.push({ cx: cx, mid: mid, text: fmtValue(v, Object.assign({}, y, { suffix: "", signed: false })) }); }); });
        marks.push(Plot.text(labs, { x: "cx", y: "mid", text: "text", fill: "#fff", fontWeight: 700, fontSize: 12 }));
      }
      view.forEach(function (r) { r._xc = barMid(r.date); });
      // [G5 additive] overlay_lines: [{key,label,color,width,suffix,decimals,signed}] drawn over columns/stacked
      // columns at the bar centre (bars span [date, date + stepMonths)); _xc is that centre. Domain includes overlay values.
      if (spec.overlay_lines) {
        spec.overlay_lines.forEach(function (s) {
          marks.push(Plot.lineY(bridgeRows(spec, view, s.key), { x: "_xc", y: s.key, stroke: s.color, strokeWidth: s.width || 2.4 }));
          marks.push(Plot.dot(view, { x: "_xc", y: s.key, fill: s.color, r: 2.6 })); });
      }
      if (stacked && !yDomain) {
        yDomain = stackedDomain(view, ser);
        (spec.overlay_lines || []).forEach(function (s) { view.forEach(function (r) { if (r[s.key] != null)
          yDomain = [Math.min(yDomain[0], r[s.key]), Math.max(yDomain[1], r[s.key])]; }); });
      }
    }

    // Crosshair + tooltip (one tooltip listing every series at the nearest month).
    var tipText = function (d) {
      var lines = [spec.annual ? fmtYear(d.date) : fmtMonth(d.date)];
      var ty = y.tip_decimals != null ? Object.assign({}, y, { decimals: y.tip_decimals }) : y;   // [G3 additive] y.tip_decimals
      var sy = function (s) { return Object.assign({}, ty, s.suffix != null ? { suffix: s.suffix } : {}, s.decimals != null ? { decimals: s.decimals } : {}, s.signed != null ? { signed: s.signed } : {}); };   // [G5 additive] per-series format
      // [G3 additive] series[].tip_key: read the tooltip value from another data key (e.g. an unmasked series whose
      // plotted values are blanked for display), so omitted-for-visibility months still show their real value.
      series.forEach(function (s) { lines.push(s.label + ": " + fmtValue(d[s.tip_key || s.key], sy(s))); });
      (spec.overlay_lines || []).forEach(function (s) { lines.push(s.label + ": " + fmtValue(d[s.key], sy(s))); });
      return lines.join("\n");
    };
    var anchorKey = series[0].key;
    // Plot's pointer ignores rows whose y is null, which would make a missing month
    // un-hoverable. Give every row a placement value (_y, display only); the tooltip
    // text still reads the real values, so a missing month says "No data".
    var lastY = null;
    view.forEach(function (r) {
      var v = null; series.forEach(function (s) { if (v == null && r[s.key] != null) v = r[s.key]; });
      if (v == null) v = lastY; else lastY = v; r._y = v; });
    if (spec.type !== "grouped_column") {
    var px = spec.type !== "line" ? "_xc" : "date";   // bar centre for columns/stacked columns; data date for lines
    // Use a common pointer y-coordinate in small multiples so the nearest
    // month depends only on horizontal position. Marks keep their actual y.
    var pointer = opts.panel ? { py: d3.mean(view, function (r) { return r._y; }), maxRadius: Infinity } : {};
    marks.push(Plot.ruleX(view, Plot.pointerX({ ...pointer, x: px, stroke: "#999" })));
    (spec.overlay_lines || []).forEach(function (s) { marks.push(Plot.dot(view, Plot.pointerX({ ...pointer, x: px, y: s.key, fill: s.color, r: 5 }))); });
    if (spec.type === "line") series.forEach(function (s) {
      if (s.mark === "bar") return;
      marks.push(Plot.dot(view, Plot.pointerX({ ...pointer, x: "date", y: s.key, fill: s.color, r: 5 })));
    });
    marks.push(Plot.tip(view, Plot.pointerX({ ...pointer, x: px, y: "_y", title: tipText })));
    }

    var lastDate = view.length ? latestDataDate(view, series.concat(spec.overlay_lines || [])) : null;
    var xTicks = lastDate ? axisTicks(view[0].date, lastDate, width) : null;
    if (spec.annual && lastDate) {
      var span = lastDate.getUTCFullYear() - view[0].date.getUTCFullYear();
      var step = d3.tickStep(0, Math.max(1, span), Math.max(2, Math.floor(width / 68)));
      xTicks = d3.range(0, span + 1, Math.max(1, step)).reverse().map(function (n) { return d3.utcYear.offset(lastDate, -n); });
    }   // latest-anchored (see dateBreaksGg)
    var tyFmt = tickYFormat(spec, y);
    var conf = {
      // Month and year occupy two lines, both of which must fit inside the exported SVG.
      marginBottom: opts.compact ? 40 : 46,
      width: width, height: height, marginRight: spec.show_latest ? 64 : 20, marginLeft: Math.max(48, 16 + 7.4 * fmtValue(-8.88, tyFmt).length),   // [G5 additive] fit long tick labels
      style: { background: "transparent", fontSize: "13px", fontFamily: FONT, color: NAVY, overflow: "visible" },
      x: { label: null, type: spec.type === "line" ? "utc" : "band", ticks: spec.type === "line" && xTicks ? xTicks : undefined, tickFormat: spec.type === "line" ? (spec.annual ? fmtYear : AXIS_LABEL) : undefined },
      y: { label: null, grid: true, nice: !y.domain, tickFormat: function (d) { return fmtValue(d, tyFmt); } },
      marks: marks
    };
    if (opts.compact) {
      conf.marginLeft = 42;
      conf.marginRight = spec.show_latest ? 44 : 12;
      conf.style.fontSize = "11px";
    }
    if (spec.type === "grouped_column") {
      conf.x = { axis: null, domain: series.map(function (s) { return s.label; }), paddingInner: 0.08 };
      var tickStep = Math.max(1, Math.ceil(fxDomain.length * 40 / (width - 70)));
      conf.fx = { label: null, axis: "bottom", padding: 0.18, domain: fxDomain,
        ticks: fxDomain.filter(function (_, i) { return (fxDomain.length - 1 - i) % tickStep === 0; }) };
      conf.color = undefined;
    } else if (spec.type !== "line") {
      // [G2 additive fix] temporal x scale for column/stacked_column (see rectY above).
      // Place each tick at its bar centre, but format using the bar's own data date (so a 3-month bar
      // starting Sep 1 whose midpoint lands in Oct still labels as "Sep\n2026").
      var tickDateByMid = {};
      var colTicks = xTicks ? xTicks.map(function (d) { var m = barMid(d); tickDateByMid[+m] = d; return m; }) : null;
      conf.x = { label: null, type: "utc",
        tickFormat: function (d) { var orig = tickDateByMid[+d] || d; return spec.annual ? fmtYear(orig) : AXIS_LABEL(orig); },
        ticks: colTicks || Math.max(4, Math.floor(width / 90)) };
    }
    if (yDomain) conf.y.domain = yDomain;
    if (y.ticks) conf.y.ticks = y.ticks;   // G1 additive: approximate tick count hint
    // [G5 fix] was `else if (y.zero)`, which after G1's `if (y.ticks)` line bound to the wrong `if` and overwrote an explicit/stacked domain.
    if (!yDomain && y.zero) { var vals = []; view.forEach(function (r) { series.concat(spec.overlay_lines || []).forEach(function (s) { if (r[s.key] != null) vals.push(r[s.key]); }); });
      conf.y.domain = [Math.min(0, d3.min(vals)), Math.max(0, d3.max(vals))]; }
    return Plot.plot(conf);
  }

  function embeddedFontCss() {
    return global.MacroDeskPng.embeddedFontCss(FONT);
  }

  // Social-ready PNG (1200px wide at 2x retina, 16:9-friendly Twitter/X margins, or natural height when png_layout === "natural"):
  // editorial Newsreader display title + Jost subtitle/axes + clean white canvas + Mike Konczal mark.
  function toPng(spec, svgNode, filename, container, exportPlot) {
    var legendItems = (spec.series || []).concat(spec.overlay_lines || []);
    var opts = {
      title: spec.title,
      subtitle: spec.subtitle || "",
      caption: spec.caption || "",
      legend: legendItems,
      svg: svgNode,
      buildSvg: exportPlot || null,
      png_layout: spec.png_layout,
      filename: filename,
      container: container,
      preserveWidth: !exportPlot,
      scaleToPlotWidth: Boolean(exportPlot)
    };
    if (spec._action === "copy" && global.MacroDeskPng.copyPng) {
      return global.MacroDeskPng.copyPng(opts);
    }
    return global.MacroDeskPng.exportPng(opts);
  }

  function el(tag, attrs, children) {
    var e = document.createElement(tag);
    Object.keys(attrs || {}).forEach(function (k) { if (k === "text") e.textContent = attrs[k]; else if (k === "class") e.className = attrs[k]; else e.setAttribute(k, attrs[k]); });
    (children || []).forEach(function (c) { e.appendChild(c); });
    return e;
  }

  function choosePngTitle(button, spec, download) {
    return global.MacroDeskPng.choosePngTitle(button, spec, download);
  }

  function addDownloads(bar, png, spec, getStart) {
    var items = [];
    if (spec.csv) {
      var csv = el("a", { href: "#", download: "", class: "csv", text: "Download CSV", title: "Download data for the selected window" });
      csv.addEventListener("click", function () {
        var rows = d3.csvParseRows(spec.csv);
        var header = rows.shift(), dateCol = header.indexOf("date");
        var start = getStart ? getStart().toISOString().slice(0, 10) : "";
        if (start && dateCol >= 0) rows = rows.filter(function (row) { return row[dateCol] >= start; });
        var end = dateCol >= 0 && rows.length ? rows[rows.length - 1][dateCol] : "";
        var data = d3.csvFormatRows([header].concat(rows)) + "\n";
        var url = URL.createObjectURL(new Blob([data], {type: "text/csv;charset=utf-8"}));
        csv.href = url;
        csv.download = [spec.id, start, end].filter(Boolean).join("_") + ".csv";
        setTimeout(function () { URL.revokeObjectURL(url); }, 1000);
      });
      items.push(csv);
    }
    if (spec.png_export !== false) items.push(png);
    if (!items.length) return;
    if (items.length === 1 && !spec.csv) { bar.appendChild(items[0]); return; }
    bar.appendChild(el("div", {class: "chart-downloads"}, items));
  }

  // [G4 additive] type "category_bar": horizontal bars, one small panel per group (no time axis, no windows).
  //   spec.groups: [{id,label}], spec.data: [{group,name,value,order,tip}] (order = 1 at top), spec.color, spec.y format.
  //   Optional sizing (question pages): row_height (px per bar row, default 30), bar_padding (gap between bars, default 0.25), font_size (default "12.5px"), panel_columns (cap).
  function responsiveChart(draw) {
    var timer;
    function resize() { clearTimeout(timer); timer = setTimeout(draw, 120); }
    global.addEventListener("resize", resize);
    draw();
    return { redraw: draw, destroy: function () {
      global.removeEventListener("resize", resize);
      clearTimeout(timer);
    } };
  }

  function renderCategoryBars(container, spec) {
    var y = spec.y || {};
    var bar = el("div", { class: "chart-controls" });
    var dl = el("button", { type: "button", class: "dl", text: "Download PNG" }); addDownloads(bar, dl, spec);
    var grid = el("div", { class: "chart-figure cat-grid", role: "img", "aria-label": spec.title });
    container.replaceChildren(bar, grid);
    var panels = [];
    function draw() {
      var W = Math.max(320, Math.min(1000, grid.clientWidth || container.clientWidth || 900));
      var cols = W >= 760 ? 3 : (W >= 520 ? 2 : 1), gap = 16;
      if (spec.panel_columns) cols = Math.max(1, Math.min(spec.panel_columns, cols));      // spec.panel_columns caps the columns (fewer, wider panels); never more than the width allows
      var rowH = spec.row_height || 30, fontPx = spec.font_size || "12.5px";
      var pw = Math.floor((W - (cols - 1) * gap) / cols);
      var vals = spec.data.filter(function (r) { return r.value != null; }).map(function (r) { return r.value; });
      var lo = Math.min(0, d3.min(vals)), hi = Math.max(0, d3.max(vals)), pad = (hi - lo) * 0.4 || 0.5;
      grid.style.display = "grid"; grid.style.gridTemplateColumns = "repeat(" + cols + ", minmax(0, 1fr))"; grid.style.gap = gap + "px";
      grid.replaceChildren();
      panels = spec.groups.map(function (g) {
        var rows = spec.data.filter(function (r) { return r.group === g.id; }).sort(function (a, b) { return a.order - b.order; });
        var names = rows.map(function (r) { return r.name; });
        var mLeft = spec.margin_left || 112;
        var svg = Plot.plot({
          width: pw, height: 44 + rows.length * rowH, marginLeft: mLeft, marginRight: 8, marginTop: g.label ? 26 : 10, marginBottom: 26,
          style: { background: "transparent", fontSize: fontPx, fontFamily: FONT, color: NAVY, overflow: "visible" },
          x: { label: null, grid: true, domain: [lo - pad, hi + pad], ticks: 3,
               tickFormat: function (d) { return fmtValue(d, Object.assign({}, y, { signed: false, suffix: "" })); } },
          y: { label: null, domain: names, padding: spec.bar_padding != null ? spec.bar_padding : 0.25 },
          marks: [
            g.label ? Plot.text([g.label], { frameAnchor: "top-left", dy: -22, dx: -mLeft, fontWeight: 700, fontSize: 14, fill: NAVY }) : null,
            Plot.ruleX([0], { stroke: "#444" }),
            spec.marker === "dot" ? Plot.dot(rows, {y: "name", x: "value", r: 5,
              fill: d => d.name === spec.highlight ? C1 : "#8b95a0", title: "tip", tip: true}) :
            Plot.barX(rows.filter(function (r) { return r.value != null; }),
              { y: "name", x: "value", fill: spec.color || NAVY, title: function (d) { return d.tip; }, tip: true }),
            Plot.text(rows.filter(function (r) { return r.value != null && r.value >= 0; }),
              { y: "name", x: "value", text: function (d) { return fmtValue(d.value, y); }, dx: spec.marker === "dot" ? 9 : 5, textAnchor: "start", fontWeight: 700, fill: NAVY }),
            Plot.text(rows.filter(function (r) { return r.value != null && r.value < 0; }),
              { y: "name", x: "value", text: function (d) { return fmtValue(d.value, y); }, dx: -9, textAnchor: "end", fontWeight: 700, fill: NAVY }),
            Plot.text(rows.filter(function (r) { return r.value == null; }),
              { y: "name", x: 0, text: function () { return "No data"; }, dx: 5, textAnchor: "start", fill: "#777" })
          ].filter(Boolean)
        });
        var cell = el("div", { class: "cat-panel" }); cell.appendChild(svg); grid.appendChild(cell);
        return svg;
      });
    }
    choosePngTitle(dl, spec, function (exportSpec) {
      // Compose every panel into one SVG at its on-page position, then reuse the shared PNG path.
      var gr = grid.getBoundingClientRect(), NS = "http://www.w3.org/2000/svg";
      var outer = document.createElementNS(NS, "svg");
      var PADX = 16;   // match the 16px text inset used by the PNG header and caption
      outer.setAttribute("width", Math.round(gr.width) + 2 * PADX); outer.setAttribute("height", Math.round(gr.height));
      panels.forEach(function (p) { var r = p.getBoundingClientRect(), c = p.cloneNode(true);
        // a live hover tooltip must never be baked into the image
        c.querySelectorAll('g[aria-label="tip"]').forEach(function (n) { n.remove(); });
        c.setAttribute("x", r.left - gr.left + PADX); c.setAttribute("y", r.top - gr.top); outer.appendChild(c); });
      return toPng(exportSpec, outer, spec.id + ".png", container);
    });
    return responsiveChart(draw);
  }

  // [G3 additive] type "month_lines": one line per series (e.g. per YEAR) across calendar months 1-12 (seasonal overlay).
  //   spec.data: [{month:1..12, <key>: number|null}]; null leaves a gap (missing month). spec.label_keys: [key] puts a
  //   dot-free value label at that series' last point. y.tip_decimals formats tooltips. No date windows.
  function renderMonthLines(container, spec) {
    var y = spec.y || {}, MN = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
    var MF = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
    var bar = el("div", { class: "chart-controls" }), dl = el("button", { type: "button", class: "dl", text: "Download PNG" });
    addDownloads(bar, dl, spec);
    var legend = el("div", { class: "chart-legend" }, spec.series.map(function (s) {
      var i = el("i"); i.style.background = s.color; return el("span", {}, [i, document.createTextNode(s.label)]); }));
    var fig = el("div", { class: "chart-figure", role: "img", "aria-label": spec.title });
    container.replaceChildren(bar, legend, fig);
    var svg;
    function draw() {
      var width = Math.max(320, Math.min(1000, fig.clientWidth || container.clientWidth || 900));
      var rows = spec.data.map(function (r) { return Object.assign({}, r); }), lastY = null;
      rows.forEach(function (r) { var v = null; spec.series.forEach(function (s) { if (v == null && r[s.key] != null) v = r[s.key]; });
        if (v == null) v = lastY; else lastY = v; r._y = v; });      // placement for months with no value
      var ty = Object.assign({}, y, { decimals: y.tip_decimals != null ? y.tip_decimals : y.decimals }), marks = [];
      spec.series.forEach(function (s) {
        marks.push(Plot.lineY(bridgeRows(spec, rows, s.key), { x: "month", y: s.key, stroke: s.color, strokeWidth: 2.4 }),
                   Plot.dot(rows, { x: "month", y: s.key, fill: s.color, r: 2.8 })); });
      (spec.label_keys || []).forEach(function (k) {
        var s = spec.series.filter(function (q) { return q.key === k; })[0], pts = rows.filter(function (r) { return r[k] != null; }), p = pts[pts.length - 1];
        if (s && p) marks.push(Plot.text([p], { x: "month", y: k, text: function (d) { return fmtValue(d[k], ty); },
          fill: s.color, fontWeight: 700, fontSize: 13, dx: 10, textAnchor: "start" })); });
      marks.push(Plot.ruleX(rows, Plot.pointerX({ x: "month", stroke: "#999" })));
      spec.series.forEach(function (s) { marks.push(Plot.dot(rows, Plot.pointerX({ x: "month", y: s.key, fill: s.color, r: 5 }))); });
      marks.push(Plot.tip(rows, Plot.pointerX({ x: "month", y: "_y", title: function (d) {
        return [MF[d.month - 1]].concat(spec.series.map(function (s) { return s.label + ": " + fmtValue(d[s.key], ty); })).join("\n"); } })));
      svg = Plot.plot({ width: width, height: container.closest(".briefing") ? 286 : Math.round(Math.max(300, Math.min(560, width * 0.56))), marginRight: 76, marginLeft: 48,
        style: { background: "transparent", fontSize: "13px", fontFamily: FONT, color: NAVY, overflow: "visible" },
        x: { label: null, domain: [1, 12], ticks: 12, tickFormat: function (d) { return MN[d - 1]; } },
        y: { label: null, grid: true, tickFormat: function (d) { return fmtValue(d, Object.assign({}, y, { signed: false })); } },
        marks: marks });
      fig.replaceChildren(svg);
    }
    choosePngTitle(dl, spec, function (exportSpec) { return toPng(exportSpec, svg, spec.id + ".png", container); });
    return responsiveChart(draw);
  }

  // type "scatter": one dot per row, x against y, optional least-squares line and point labels.
  //   spec.data: [{name, x, y, group?, label?: true, tip?: string}]   (rows with a null x or y are skipped)
  //   spec.x, spec.y: {label, decimals, prefix, suffix, signed} axis titles and number formats (fmtValue)
  //   spec.groups: [{id, label, color}] colors dots by row.group and draws a legend; without it every dot uses spec.color or navy.
  //   spec.curves: [{x, y, group}] joined paths, one per group, in row order (Beveridge-style paths). spec.dot_r: dot radius (default 4; small for dense paths). spec.height: plot height on a briefing page.
  //   spec.fit: true adds the ordinary least-squares line over ALL plotted rows (unweighted); spec.fit_label names it in the legend.
  //   spec.fit_ci: confidence level (0 to 1, default 0 = line only) for the band around the fit. Plot's band is the standard OLS confidence interval for the mean
  //   (t quantile, df n-2), the same as ggplot's geom_smooth(method = "lm", se = TRUE) at that level.
  //   No plottable rows: draws a notice instead of empty axes (builders also refuse to emit such a spec).
  //   spec.label_names: true labels every dot with its name; otherwise only rows with label:true are labeled (label_text, if set, is the shorter text drawn on the plot; label_pos "left"|"right"|"above"|"below" places a label by hand; label_pos_narrow does the same under 480px).
  //   spec.x_domain / spec.y_domain: [lo, hi] to pin an axis (default: the data range, padded).
  function renderScatter(container, spec) {
    var xf = spec.x || {}, yf = spec.y || {};
    var rows = spec.data.filter(function (r) { return r.x != null && r.y != null && !isNaN(r.x) && !isNaN(r.y); });
    if (!rows.length) { container.replaceChildren(el("p", { class: "cap warn", role: "status", text: "No data to draw for this chart." })); return { redraw: function () {}, destroy: function () {} }; }
    var groups = spec.groups || [], colorOf = {};
    groups.forEach(function (g) { colorOf[g.id] = g.color; });
    var bar = el("div", { class: "chart-controls" }), dl = el("button", { type: "button", class: "dl", text: "Download PNG" });
    addDownloads(bar, dl, spec);
    var legendItems = groups.map(function (g) { var i = el("i"); i.style.background = g.color; return el("span", {}, [i, document.createTextNode(g.label)]); });
    if (spec.fit) { var li = el("i"); li.style.background = NAVY; legendItems.push(el("span", {}, [li, document.createTextNode(spec.fit_label || "Linear fit")])); }
    var legend = el("div", { class: "chart-legend" }, legendItems);
    var fig = el("div", { class: "chart-figure", role: "img", "aria-label": spec.title });
    container.replaceChildren(bar, legend, fig);
    var svg;
    function pad(lo, hi) { var p = (hi - lo) * 0.06 || 1; return [lo - p, hi + p]; }
    function build(width, height) {
      var xd = spec.x_domain || pad(d3.min(rows, function (r) { return r.x; }), d3.max(rows, function (r) { return r.x; }));
      var yd = spec.y_domain || pad(d3.min(rows, function (r) { return r.y; }), d3.max(rows, function (r) { return r.y; }));
      var fill = function (r) { return colorOf[r.group] || spec.color || NAVY; };
      var labeled = rows.filter(function (r) { return spec.label_names || r.label; });
      var marks = [];
      if (xd[0] <= 0 && xd[1] >= 0) marks.push(Plot.ruleX([0], { stroke: "#999" }));   // zero lines only when 0 is inside the plotted range (a Beveridge curve never reaches it)
      if (yd[0] <= 0 && yd[1] >= 0) marks.push(Plot.ruleY([0], { stroke: "#999" }));
      if (spec.fit) marks.push(Plot.linearRegressionY(rows, { x: "x", y: "y", stroke: NAVY, strokeWidth: 1.6, fill: NAVY, fillOpacity: 0.12, ci: spec.fit_ci > 0 && spec.fit_ci < 1 ? spec.fit_ci : 0 }));
      if (spec.curves) marks.push(Plot.line(spec.curves, { x: "x", y: "y", z: "group", stroke: fill, strokeWidth: 1.6 }));
      marks.push(Plot.dot(rows, { x: "x", y: "y", fill: fill, fillOpacity: spec.curves ? 0.9 : 0.78, r: spec.dot_r || 4, stroke: spec.curves ? "none" : "white", strokeWidth: 0.6 }));
      // Labels stay inside the plot: a label near the left edge starts at its dot, near the right edge ends at it, otherwise it is centered; a dot in the top
      // tenth gets its label below. A row's label_text (a shortened name) replaces its name on the plot only; the tooltip keeps the full name.
      var xspan = (xd[1] - xd[0]) || 1, yspan = (yd[1] - yd[0]) || 1, groups = {}, probe = document.createElement("canvas").getContext("2d");
      probe.font = "600 11.5px " + FONT;
      labeled.forEach(function (r) {
        var f = (r.x - xd[0]) / xspan, anchor = f < 0.3 ? "start" : (f > 0.7 ? "end" : "middle"), low = (r.y - yd[0]) / yspan > 0.9, side = null;
        // row.label_pos ("left", "right", "above", "below") places one label by hand where neighbors would collide.
        // row.label_pos_narrow replaces label_pos on a phone-width plot (under 480px), where the same placement would collide.
        if (width < 480 && r.label_pos_narrow) r.label_pos = r.label_pos_narrow;
        // A hand-placed side label flips to the other side when it would leave the svg (a narrow phone): the dot's x is estimated from the plot margins.
        var fits = function (a) { var px = 52 + f * (width - 52 - 16), tw = probe.measureText(r.label_text || r.name).width; return a === "start" ? px + 7 + tw <= width - 2 : px - 7 - tw >= 2; };
        if (r.label_pos === "right" && !fits("start")) r.label_pos = "left"; else if (r.label_pos === "left" && !fits("end")) r.label_pos = "right";
        if (r.label_pos === "left") { anchor = "end"; side = "left"; } else if (r.label_pos === "right") { anchor = "start"; side = "right"; } else if (r.label_pos === "below") { anchor = "middle"; low = true; } else if (r.label_pos === "above") { anchor = "middle"; low = false; }
        var key = anchor + (side ? "-side" : (low ? "-below" : "-above"));
        (groups[key] = groups[key] || { anchor: anchor, low: low, side: !!side, rows: [] }).rows.push(r); });
      Object.keys(groups).forEach(function (k) { var g = groups[k];
        marks.push(Plot.text(g.rows, { x: "x", y: "y", text: function (d) { return d.label_text || d.name; }, textAnchor: g.anchor, dx: g.anchor === "start" ? 7 : (g.anchor === "end" ? -7 : 0), dy: g.side ? 0 : (g.low ? 15 : -9),
          fontSize: 11.5, fontWeight: 600, fill: NAVY, stroke: "white", strokeWidth: 3, paintOrder: "stroke" })); });
      marks.push(Plot.tip(rows, Plot.pointer({ x: "x", y: "y", title: function (d) {
        return (d.tip || [d.name, (xf.label || "x") + ": " + fmtValue(d.x, xf), (yf.label || "y") + ": " + fmtValue(d.y, yf)].join("\n")); } })));
      return Plot.plot({ width: width, height: height, marginLeft: 52, marginBottom: 44, marginRight: 16,
        style: { background: "transparent", fontSize: "13px", fontFamily: FONT, color: NAVY, overflow: "visible" },
        x: { label: xf.label ? xf.label + " \u2192" : null, labelAnchor: "center", domain: xd, grid: true, tickFormat: function (d) { return fmtValue(d, Object.assign({}, xf, { signed: false })); } },
        y: { label: yf.label ? "\u2191 " + yf.label : null, domain: yd, grid: true, tickFormat: function (d) { return fmtValue(d, Object.assign({}, yf, { signed: false })); } },
        marks: marks });
    }
    function draw() {
      var width = Math.max(320, Math.min(1000, fig.clientWidth || container.clientWidth || 900));
      svg = build(width, container.closest(".briefing") ? (spec.height || 360) : Math.round(Math.max(320, Math.min(600, width * 0.62))));
      fig.replaceChildren(svg);
    }
    // toPng draws its legend from spec.series; a scatter has groups (and a fit line), so build the legend entries here. Without this the export threw.
    var pngSeries = groups.map(function (g) { return { label: g.label, color: g.color }; }).concat(spec.fit ? [{ label: spec.fit_label || "Linear fit", color: NAVY }] : []);
    choosePngTitle(dl, spec, function (exportSpec) { return toPng(Object.assign({}, exportSpec, { series: pngSeries }), svg, spec.id + ".png", container); });
    return responsiveChart(draw);
  }

  // [G3 additive] spec.facets: [{id,label,series:[{key,label,color,dash?}]}] = small multiples of line panels with free y
  //   scales sharing one date window (spec.windows/default_window as usual). spec.legend: [{label,color,dash?}] drawn once.
  //   Panels are composed into ONE svg so the shared PNG path works unchanged.
  function renderFacets(container, spec) {
    var rows = parseRows(spec), wins = spec.windows || [{ id: "max", label: "Max", start: null }];
    var current = wins.filter(function (w) { return w.id === spec.default_window; })[0] || wins[wins.length - 1];
    var bar = el("div", { class: "chart-controls" });
    var presets = spec.annual ? wins : windowPresets(container, wins, current);
    var btns = presets.map(function (w) { var b = el("button", { type: "button", text: w.label, "data-w": w.id });
      b.addEventListener("click", function () { current = w; sel.value = ""; draw(); }); bar.appendChild(b); return b; });
    var years = d3.range(d3.min(rows, function (r) { return r.date.getUTCFullYear(); }), d3.max(rows, function (r) { return r.date.getUTCFullYear(); }) + 1);
    var sel = el("select", { "aria-label": "Start year for " + spec.title }, [el("option", { value: "", text: "Select start year" })]
      .concat(years.map(function (yy) { return el("option", { value: yy, text: String(yy) }); })));
    sel.addEventListener("change", function () { if (!sel.value) { if (presets.length) btns[0].click(); return; }
      current = { id: "y" + sel.value, label: "Since " + sel.value, start: sel.value + "-01-01" }; draw(); });
    bar.appendChild(sel);
    var dl = el("button", { type: "button", class: "dl", text: "Download PNG" }); addDownloads(bar, dl, spec, function () { return windowStart(spec, rows, current); });
    var dashCss = function (c, dash) { return dash ? "repeating-linear-gradient(90deg," + c + " 0 5px,transparent 5px 8px)" : c; };
    var redundantLegend = (spec.legend || []).length > 0 && spec.facets.length === spec.legend.length &&
      spec.facets.every(function (f) { return f.series && f.series.length === 1 && f.series[0].label === f.label; });
    var facetLegend = redundantLegend ? [] : (spec.legend || []);
    var legend = el("div", { class: "chart-legend" }, facetLegend.map(function (s) {
      var i = el("i"); i.style.background = dashCss(s.color, s.dash); return el("span", {}, [i, document.createTextNode(s.label)]); }));
    var fig = el("div", { class: "chart-figure", role: "img", "aria-label": spec.title });
    container.replaceChildren(bar, legend, fig);
    var outer;
    function panelPlot(W, targetHeight) {
      var NS = "http://www.w3.org/2000/svg";
      // Columns come from the available width: the spec's (or default) count, but never panels narrower than ~220px (a phone gets 1 column, a small tablet 2). draw() re-runs on resize.
      var wanted = spec.facet_columns || Math.min(spec.facets.length, W >= 760 ? 3 : (W >= 520 ? 2 : 1));
      var cols = Math.max(1, Math.min(wanted, spec.facets.length, Math.floor(W / 220)));
      var gap = 16, pw = Math.floor((W - (cols - 1) * gap) / cols);
      var wrapTitles = pw < 270 && spec.facets.some(f => f.title_lines);
      var head = wrapTitles ? 42 : 28;
      var nrows = Math.ceil(spec.facets.length / cols), start = windowStart(spec, rows, current);
      // spec.panel_height (a question page's larger panels) overrides the default heights; release charts do not set it and keep theirs.
      var ph = targetHeight ? targetHeight / nrows - head - 8 : spec.panel_height ||
        (container.closest(".briefing") ? (spec.facets.length > 2 ? (nrows === 1 ? 287 : 185) : 253) : 230);   // one row of 3+ panels matches the 323px single-chart height
      var outer = document.createElementNS(NS, "svg");
      outer.setAttribute("xmlns", NS); outer.setAttribute("width", W); outer.setAttribute("height", nrows * (ph + head + 8));
      outer.style.overflow = "visible";
      var facetY = spec.y;
      if (spec.y && spec.y.shared && !spec.y.domain) {
        var view = rows.filter(function (r) { return r.date >= start; });
        var isCol = (spec.facet_type || "line") === "column";
        var vals = [];
        if (isCol || spec.y.zero) vals.push(0);
        spec.facets.forEach(function (f) {
          (f.series || []).forEach(function (s) {
            view.forEach(function (r) {
              var v = r[s.key];
              if (v != null && isFinite(v)) vals.push(v);
            });
          });
          (f.ref_lines || []).forEach(function (rl) {
            if (rl && rl.value != null && isFinite(rl.value)) vals.push(rl.value);
          });
        });
        if (vals.length) {
          var lo = d3.min(vals), hi = d3.max(vals);
          if (lo === hi) { lo -= 1; hi += 1; }
          var pad = 0.08 * (hi - lo);
          var domLo = (isCol || spec.y.zero) ? (lo < 0 ? lo - pad : 0) : (lo - pad);
          var domHi = hi + pad;
          facetY = Object.assign({}, spec.y, { domain: d3.scaleLinear().domain([domLo, domHi]).nice().domain() });
        }
      }
      spec.facets.forEach(function (f, i) {
        var cx = (i % cols) * (pw + gap), cy = Math.floor(i / cols) * (ph + head + 8);
        var sub = { type: spec.facet_type || "line", series: f.series, y: facetY, annual: spec.annual, bar_months: spec.bar_months, ref_lines: f.ref_lines, bridge_dates: spec.bridge_dates, show_latest: (spec.facet_type || "line") === "line", data: spec.data };   // only line panels carry an end label; columns get no dead right margin
        var p = buildPlot(sub, rows, start, pw, { height: ph, panel: true, compact: wrapTitles });
        p.setAttribute("x", cx); p.setAttribute("y", cy + head);
        // Unpainted space in a nested SVG targets its parent rather than the panel's pointer handler.
        var hitArea = document.createElementNS(NS, "rect");
        hitArea.setAttribute("width", pw); hitArea.setAttribute("height", ph);
        hitArea.setAttribute("fill", "transparent"); hitArea.setAttribute("aria-hidden", "true");
        p.prepend(hitArea);
        var t = document.createElementNS(NS, "text"); t.setAttribute("x", cx + 4); t.setAttribute("y", cy + 18);
        t.setAttribute("font-weight", "700"); t.setAttribute("font-size", "15"); t.setAttribute("fill", NAVY);
        t.setAttribute("font-family", FONT); var lines = wrapTitles && f.title_lines ? f.title_lines : [f.label];
        lines.forEach(function (line, j) {
          var span = document.createElementNS(NS, "tspan");
          span.setAttribute("x", cx + 4); span.setAttribute("dy", j ? 16 : 0);
          span.textContent = line; t.appendChild(span);
        });
        outer.appendChild(t); outer.appendChild(p);
      });
      return outer;
    }
    function draw() {
      outer = panelPlot(Math.max(320, Math.min(1000, fig.clientWidth || container.clientWidth || 900)));
      fig.replaceChildren(outer);
      btns.forEach(function (b) { b.classList.toggle("on", b.getAttribute("data-w") === current.id); b.setAttribute("aria-pressed", b.getAttribute("data-w") === current.id); });
      if (current.id.indexOf("y") === 0 && current.id.length === 5) sel.value = current.id.slice(1);
    }
    choosePngTitle(dl, spec, function (exportSpec) {
      var cols = spec.facet_columns || Math.min(spec.facets.length, 3);
      var nrows = Math.ceil(spec.facets.length / Math.max(1, cols));
      // Tall facet grids (>2 rows) or specs with png_layout: "natural" export at full 1200px width with natural panel heights instead of squashing into 16:9.
      var pngLayout = spec.png_layout || (nrows > 2 ? "natural" : undefined);
      return toPng({ id: spec.id, title: exportSpec.title, subtitle: exportSpec._customSubtitle !== undefined ? exportSpec._customSubtitle : spec.subtitle, caption: spec.caption, series: facetLegend, png_layout: pngLayout, _action: exportSpec._action },
            outer, spec.id + "_" + current.id + ".png", container, container.closest(".briefing") ? panelPlot : null); });
    return responsiveChart(draw);
  }

  // type "table" (schema proposed in collections/jobs/decisions/g2.md): a plain table of rows by columns.
  //   spec.columns: [{key, label, decimals?, suffix?, signed?, format?}]  numeric columns, right-aligned. format "percent1" (value is a fraction: 0.042 -> "4.2%") is the jobs
  //   proposal's one named format; every other column formats with decimals/suffix/signed through fmtValue (default 0 decimals). null/missing = blank.
  //   spec.rows: [{<label key>: "Row name", group?: "Group name", <column key>: number|null}]; spec.row_key (default "industry") names the label key; spec.row_header
  //   (default "") heads the label column. spec.groups: [names] (optional) lists the row groups in display order; each gets a header row. No colors, no windows.
  //   The page shows a real HTML table (screen readers, copy and paste); Download PNG draws the same cells as SVG text through the shared export path.
  function tableFormat(col, v) {
    if (v == null || (typeof v === "number" && isNaN(v))) return "";
    if (col.format === "text" || typeof v === "string") return String(v);
    if (col.format === "percent1") return fmtValue(v * 100, { decimals: 1, suffix: "%" });
    return fmtValue(v, { decimals: col.decimals == null ? 0 : col.decimals, suffix: col.suffix, signed: col.signed });
  }
  // Optional look, all additive (the jobs table sets none of these and renders as before):
  //   spec.banded: true            navy header band, zebra rows.
  //   row.emphasis: true           bold row with a heavy rule under it (the total).
  //   row.indent: n                indent the row label n steps (a sub-row of the row above).
  //   spec.heat: {max, columns?, key_label?}  shade each numeric cell: white to the site's navy for 0..max, a flat pale red for negatives. Rows with row.heat === false
  //                                (the total) and null cells are not shaded. columns (keys) limits it; default every numeric column. key_label captions the color key.
  var INK = tok("--ink", "#16191d"), RULE = tok("--rule", "#d2dfe0"), BAND = tok("--wash", "#f2f6f6"), NEG = "#f7d5be", TINT = tok("--tint", "#e3f0f1");
  function heatFor(spec, col, row, v) {
    var h = spec.heat;
    if (!h || v == null || isNaN(v) || row.heat === false || (h.columns && h.columns.indexOf(col.key) < 0)) return null;
    if (v < 0) {
      var tn = Math.min(1, Math.abs(v) / (h.max || 1));
      return { bg: "rgb(" + Math.round(255 - 42 * tn) + "," + Math.round(255 - 161 * tn) + "," + Math.round(255 - 255 * tn) + ")", fg: tn > 0.55 ? "#fff" : INK };
    }
    var t = Math.min(1, v / (h.max || 1));
    return { bg: "rgb(" + Math.round(255 - 222 * t) + "," + Math.round(255 - 163 * t) + "," + Math.round(255 - 117 * t) + ")", fg: t > 0.5 ? "#fff" : INK };
  }
  function tableRowsByGroup(spec) {
    var rowKey = spec.row_key || "industry", groups = spec.groups || [], out = [];
    if (!groups.length) return (spec.rows || []).map(function (r) { return { row: r }; });
    groups.forEach(function (g) {
      out.push({ group: g });
      (spec.rows || []).filter(function (r) { return r.group === g; }).forEach(function (r) { out.push({ row: r }); });
    });
    return out;
  }
  function tableSvg(spec, width) {
    var NS = "http://www.w3.org/2000/svg", rowKey = spec.row_key || "industry", cols = spec.columns || [], items = tableRowsByGroup(spec), banded = !!spec.banded;
    var rowH = banded ? 34 : 28, headH = banded ? 46 : 34, pad = 16, keyH = spec.heat && spec.heat.key_label ? 30 : 0;
    var labelW = Math.round((width - 2 * pad) * (cols.length > 3 ? 0.30 : 0.42)), colW = (width - 2 * pad - labelW) / Math.max(1, cols.length);
    var lp = document.createElement("canvas").getContext("2d"); lp.font = "14px " + FONT;
    function labelLines(it) {   // a label wider than its column wraps at the space nearest its middle
      var str = String(it.row[rowKey] == null ? "" : it.row[rowKey]), room = labelW - (banded ? 10 : 0) - 10 - 20 * (it.row.indent || 0), i, best = -1;
      if (lp.measureText(str).width <= room) return [str];
      for (i = str.indexOf(" "); i >= 0; i = str.indexOf(" ", i + 1)) if (best < 0 || Math.abs(i - str.length / 2) < Math.abs(best - str.length / 2)) best = i;
      return best < 0 ? [str] : [str.slice(0, best), str.slice(best + 1)];
    }
    var hts = items.map(function (it) { return it.group != null ? (banded ? 30 : rowH) : labelLines(it).length > 1 ? rowH + 16 : rowH; }), tops = [], acc = headH;
    hts.forEach(function (h, k) { tops.push(acc); acc += h; });
    var height = acc + 10 + keyH;
    var svg = document.createElementNS(NS, "svg"); svg.setAttribute("xmlns", NS); svg.setAttribute("width", width); svg.setAttribute("height", height);
    svg.style.fontFamily = FONT;
    function node(tag, attrs) { var n = document.createElementNS(NS, tag); Object.keys(attrs).forEach(function (k) { n.setAttribute(k, attrs[k]); }); svg.appendChild(n); return n; }
    function text(x, y, str, o) { var t = node("text", { x: x, y: y, "font-size": o.size || 14, fill: o.fill || (banded ? INK : NAVY), "font-family": FONT }); if (o.bold) t.setAttribute("font-weight", "700"); if (o.anchor) t.setAttribute("text-anchor", o.anchor); t.textContent = str; }
    function line(y, w, color) { node("line", { x1: pad, x2: width - pad, y1: y, y2: y, stroke: color || (banded ? INK : NAVY), "stroke-width": w }); }
    // Header: wrap a label onto two lines at its last space when it is wider than the column.
    var probe = document.createElement("canvas").getContext("2d"); probe.font = "bold 13px " + FONT;
    function headText(x, str, anchor, fill) {
      var parts = [str], i = str.lastIndexOf(" ");
      if (banded && probe.measureText(str).width > colW - 14 && i > 0) parts = [str.slice(0, i), str.slice(i + 1)];
      parts.forEach(function (ln, k) { text(x, parts.length === 1 ? (banded ? 28 : 22) : 19 + k * 16, ln, { bold: true, size: 13, anchor: anchor, fill: banded ? "#fff" : undefined }); });
    }
    if (banded) node("rect", { x: pad, y: 0, width: width - 2 * pad, height: headH, fill: INK });
    headText(banded ? pad + 10 : pad, spec.row_header || "", null);
    cols.forEach(function (c, i) { headText(pad + labelW + colW * (i + 1) - (banded ? 10 : 0), c.label, "end"); });
    if (!banded) line(headH - 4, 1.5);
    var n = 0;
    items.forEach(function (it, i) {
      var top = tops[i], rh = hts[i], y = top + (banded ? 22 : 19) + (rh - rowH) / 2;
      if (it.group != null) {
        if (banded) { node("rect", { x: pad, y: top, width: width - 2 * pad, height: rh, fill: TINT }); text(pad + 10, y - 2, it.group, { bold: true, size: 13, fill: tok("--muted", "#425b6b") }); }
        else { text(pad, y, it.group, { bold: true, size: 13, fill: "#555" }); line(top + rh - 6, 0.5); }
        return;
      }
      var r = it.row, em = banded && r.emphasis, lines = labelLines(it);
      if (banded && n++ % 2 === 1) node("rect", { x: pad, y: top, width: width - 2 * pad, height: rh, fill: BAND });
      cols.forEach(function (c, j) {
        var h = heatFor(spec, c, r, r[c.key]);
        if (h) node("rect", { x: pad + labelW + colW * j + 0.5, y: top, width: colW - 1, height: rh - 1, fill: h.bg });
      });
      lines.forEach(function (ln, k) { text(pad + (banded ? 10 : spec.groups && spec.groups.length ? 10 : 0) + 20 * (r.indent || 0), lines.length > 1 ? top + 21 + k * 17 : y, ln, { bold: em }); });
      cols.forEach(function (c, j) {
        var h = heatFor(spec, c, r, r[c.key]);
        text(pad + labelW + colW * (j + 1) - (banded ? 10 : 0), y, tableFormat(c, r[c.key]), { anchor: "end", bold: em, fill: h ? h.fg : undefined });
      });
      if (banded) line(top + rh - (em ? 1 : 0.5), em ? 2 : 1, em ? INK : RULE); else line(top + rh - 6, 0.25);
    });
    if (keyH) {
      var y0 = acc + 10, g = node("linearGradient", { id: "heatkey" });
      node("defs", {}).appendChild(g);
      var hk = (spec.heat.columns && spec.heat.columns[0]) || "";
      var negStop = heatFor(spec, { key: hk }, {}, -spec.heat.max).bg, posStop = heatFor(spec, { key: hk }, {}, spec.heat.max).bg;
      var stops = [["0", negStop], ["0.5", "#fff"], ["1", posStop]];
      stops.forEach(function (st) { var e = document.createElementNS(NS, "stop"); e.setAttribute("offset", st[0]); e.setAttribute("stop-color", st[1]); g.appendChild(e); });
      node("rect", { x: pad + 10, y: y0 + 6, width: 120, height: 8, fill: "url(#heatkey)", stroke: RULE, "stroke-width": 0.5 });
      text(pad + 10 + 126, y0 + 14, spec.heat.key_label, { size: 12, fill: tok("--muted", "#425b6b") });
    }
    return svg;
  }
  function renderTable(container, spec) {
    var rowKey = spec.row_key || "industry", cols = spec.columns || [], rows = spec.rows || [];
    if (!rows.length || !cols.length) { container.replaceChildren(el("p", { class: "cap warn", role: "status", text: "No data to draw for this chart." })); return { redraw: function () {}, destroy: function () {} }; }
    var bar = el("div", { class: "chart-controls" }), dl = el("button", { type: "button", class: "dl", text: "Download PNG" });
    addDownloads(bar, dl, spec);
    var head = el("tr", {}, [el("th", { scope: "col", class: "row-head", text: spec.row_header || "" })].concat(cols.map(function (c) { return el("th", { scope: "col", class: c.format === "text" ? "row-head" : "num", text: c.label }); })));
    var body = el("tbody", {}), dataRow = 0;
    tableRowsByGroup(spec).forEach(function (it) {
      if (it.group != null) { body.appendChild(el("tr", { class: "group" }, [el("th", { scope: "colgroup", colspan: String(cols.length + 1), text: it.group })])); return; }
      var lbl = el("th", { scope: "row", class: "row-head", text: String(it.row[rowKey] == null ? "" : it.row[rowKey]) });
      if (it.row.indent) lbl.style.paddingLeft = (10 + 20 * it.row.indent) + "px";
      body.appendChild(el("tr", { class: (it.row.emphasis ? "total" : "") + (spec.banded && dataRow++ % 2 === 1 ? " alt" : "") }, [lbl]
        .concat(cols.map(function (c) {
          var v = it.row[c.key], isText = c.format === "text" || typeof v === "string";
          var h = isText ? null : heatFor(spec, c, it.row, v);
          var td = el("td", { class: isText ? "row-head" : "num" });
          if (isText && c.tone_key && it.row[c.tone_key]) {
            var str = String(v == null ? "" : v), sep = str.indexOf(" \u2014 ");
            var toneColors = { strong: C1, partial: C2, weak: "#4e5c5e" };
            var colr = toneColors[it.row[c.tone_key]] || NAVY;
            if (sep > 0) {
              var lead = el("strong", { text: str.slice(0, sep) });
              lead.style.color = colr;
              td.append(lead, document.createTextNode(str.slice(sep)));
            } else {
              var s = el("strong", { text: str });
              s.style.color = colr;
              td.append(s);
            }
          } else {
            td.textContent = tableFormat(c, v);
          }
          if (h) { td.style.background = h.bg; td.style.color = h.fg; }
          return td; }))));
    });
    var table = el("table", { class: "chart-table" + (spec.banded ? " banded" : ""), "aria-label": spec.title }, [el("thead", {}, [head]), body]);
    var fig = [el("div", { class: "chart-figure table-wrap" }, [table])], lift = null;
    if (spec.history) { lift = liftTable(spec, bar, fig[0], table); fig.push(lift.hint); }
    if (spec.heat && spec.heat.key_label) {
      var hk = (spec.heat.columns && spec.heat.columns[0]) || "";
      var negBg = heatFor(spec, { key: hk }, {}, -spec.heat.max).bg, posBg = heatFor(spec, { key: hk }, {}, spec.heat.max).bg;
      fig.push(el("div", { class: "table-key" }, [el("i", { style: "background:linear-gradient(90deg," + negBg + ",#fff," + posBg + ")" }), el("span", { text: spec.heat.key_label })]));
    }
    container.replaceChildren.apply(container, [bar].concat(fig));
    choosePngTitle(dl, spec, function (exportSpec) {
      var shown = lift ? lift.visible() : null, out = shown ? Object.assign({}, spec, { rows: (spec.rows || []).filter(function (r) { return shown.indexOf(r[rowKey]) >= 0; }) }) : spec;
      return toPng(Object.assign({}, exportSpec, { series: [] }), tableSvg(out, 900), spec.id + ".png", container); });
    return lift ? { redraw: lift.close, destroy: lift.destroy } : { redraw: function () {}, destroy: function () {} };
  }

  // Interactive table (additive, opt-in): a table spec that carries `history` makes every row clickable.
  //   spec.columns[].window: the window (months) the column shows; the chart for a clicked cell draws that window's history.
  //   spec.history: {dates:["YYYY-MM-DD"], windows:[1,3,6,12], series:{<row label>:{"<window>":[numbers or null]}}}. A window with no values
  //   for a row (all null) shows "n/a" in the table and its button is disabled in the chart.
  //   Click a row: the other rows fade, the chosen row slides to the top, and its monthly history grows beneath it against the 2% line.
  //   Click anywhere (or press Escape) to put the table back. A "Measures" menu shows or hides rows. The static table stays the accessible source.
  //   Optional: row.show === false starts a row hidden (it is in the menu, unchecked); history.ref {<row>: value} draws a dashed reference line only for the rows listed
  //   (the 2% line is the Fed's PCE goal, so not every row gets it); history.bridge [<row>] joins the points of a sparse (quarterly) series; history.notes {<row>: text} prints a
  //   one-line note under the chart title.
  function liftTable(spec, bar, wrap, table) {
    var NS = "http://www.w3.org/2000/svg", H = spec.history, cols = spec.columns || [], rowKey = spec.row_key || "industry";
    var body = table.tBodies[0], trs = Array.prototype.slice.call(body.rows), sel = null, win = 12, listeners = [], openH = null;
    var pane = el("div", { class: "lift-pane" }), hint = el("p", { class: "lift-hint", text: "Click a measure or a number to see its history." });
    wrap.classList.add("lift"); wrap.appendChild(pane);
    function on(target, type, fn) { target.addEventListener(type, fn); listeners.push([target, type, fn]); }
    function wins(name) { var s = H.series[name] || {}; return (H.windows || []).filter(function (w) { return (s[w] || []).some(function (v) { return v != null; }); }); }
    function monthLabel(d) { return new Date(d + "T00:00:00Z").toLocaleDateString("en-US", { month: "short", year: "numeric", timeZone: "UTC" }); }
    function f2(v) { return v.toFixed(2); }

    // Rows: keyboard-reachable buttons; empty windows read "n/a" and do nothing.
    trs.forEach(function (tr) {
      var name = tr.cells[0].textContent; tr.dataset.name = name; tr.tabIndex = 0; tr.setAttribute("role", "button");
      if ((spec.rows || []).some(function (r) { return r[rowKey] === name && r.show === false; })) tr.hidden = true;
      tr.setAttribute("aria-label", "Show the history of " + name);
      Array.prototype.forEach.call(tr.cells, function (td, j) {
        if (j === 0) return;
        var w = cols[j - 1].window;
        if (!td.textContent) { td.textContent = "n/a"; td.classList.add("na"); td.title = "No " + w + "-month series for this measure."; }
        else td.dataset.win = w;
      });
    });

    function drawChart(host, name, w) {
      host.replaceChildren();
      var ser = ((H.series[name] || {})[w]) || [], dates = H.dates, vals = ser.filter(function (v) { return v != null; });
      if (!vals.length) { host.appendChild(el("p", { class: "lift-msg", text: "No " + w + "-month series for " + name + "." })); return; }
      var W = 680, Ht = 300, m = { l: 38, r: 56, t: 14, b: 26 }, ref = H.ref && H.ref[name] != null ? H.ref[name] : null, lo = Math.min.apply(null, vals.concat(0, ref == null ? [] : [ref])), hi = Math.max.apply(null, vals.concat(ref == null ? [] : [ref]));
      var step = [1, 2, 5, 10].filter(function (k) { return (hi - lo) / k <= 6; })[0] || 10, ticks = [];
      lo = Math.floor(lo / step) * step; hi = Math.ceil(hi / step) * step;
      for (var t = lo; t <= hi + 1e-9; t += step) ticks.push(t);
      function X(i) { return m.l + (W - m.l - m.r) * i / (dates.length - 1); }
      function Y(v) { return m.t + (Ht - m.t - m.b) * (1 - (v - lo) / (hi - lo)); }
      var svg = document.createElementNS(NS, "svg"); svg.setAttribute("viewBox", "0 0 " + W + " " + Ht); svg.setAttribute("class", "lift-chart"); svg.setAttribute("role", "img");
      svg.setAttribute("aria-label", name + ", " + w + "-month change, annualized percent, " + monthLabel(dates[0]) + " to " + monthLabel(dates[dates.length - 1]) + ". Latest " + f2(vals[vals.length - 1]) + " percent.");
      function add(tag, attrs, txt) { var n = document.createElementNS(NS, tag); Object.keys(attrs).forEach(function (k) { n.setAttribute(k, attrs[k]); }); if (txt != null) n.textContent = txt; svg.appendChild(n); return n; }
      ticks.forEach(function (v) { add("line", { class: "grid", x1: m.l, x2: W - m.r, y1: Y(v), y2: Y(v) }); add("text", { x: m.l - 6, y: Y(v) + 4, "text-anchor": "end" }, v + "%"); });
      dates.forEach(function (d, i) { if (d.slice(5, 7) === "01" && +d.slice(0, 4) % 2 === 1) add("text", { x: X(i), y: Ht - 6, "text-anchor": "middle" }, d.slice(0, 4)); });
      if (ref != null) {
        add("line", { class: "ref", x1: m.l, x2: W - m.r, y1: Y(ref), y2: Y(ref) });
        add("text", { class: "reflab", x: W - m.r + 6, y: Y(ref) + 4 }, ref + "%");
      }
      var d = "", pen = false, li = -1, bridge = (H.bridge || []).indexOf(name) >= 0;
      ser.forEach(function (v, i) { if (v == null) { if (!bridge) pen = false; return; } d += (pen ? "L" : "M") + X(i).toFixed(1) + " " + Y(v).toFixed(1); pen = true; li = i; });
      add("path", { class: "ln", d: d });
      add("circle", { class: "pt", cx: X(li), cy: Y(ser[li]), r: 3.5 });
      add("text", { class: "endlab", x: W - m.r + 6, y: Y(ser[li]) + (ref != null && Math.abs(Y(ser[li]) - Y(ref)) < 14 ? -8 : 4) }, f2(ser[li]));
      var xh = add("line", { class: "xh", y1: m.t, y2: Ht - m.b, opacity: 0 }), dot = add("circle", { class: "pt", r: 4, opacity: 0 }), tip = add("text", { class: "tip", "text-anchor": "middle", y: m.t + 2, opacity: 0 });
      var hit = add("rect", { x: m.l, y: m.t, width: W - m.l - m.r, height: Ht - m.t - m.b, fill: "transparent" });
      function hide() { [xh, dot, tip].forEach(function (n) { n.setAttribute("opacity", 0); }); }
      hit.addEventListener("pointermove", function (e) {
        var r = svg.getBoundingClientRect(), i = Math.round(((e.clientX - r.left) * W / r.width - m.l) / (W - m.l - m.r) * (dates.length - 1));
        i = Math.max(0, Math.min(dates.length - 1, i));
        if (ser[i] == null) { hide(); return; }
        xh.setAttribute("x1", X(i)); xh.setAttribute("x2", X(i)); xh.setAttribute("opacity", 0.35);
        dot.setAttribute("cx", X(i)); dot.setAttribute("cy", Y(ser[i])); dot.setAttribute("opacity", 1);
        tip.textContent = monthLabel(dates[i]) + ": " + f2(ser[i]) + "%"; tip.setAttribute("x", Math.min(W - m.r - 60, Math.max(m.l + 60, X(i)))); tip.setAttribute("opacity", 1);
      });
      hit.addEventListener("pointerleave", hide);
      host.appendChild(svg);
    }
    function fillPane() {
      var avail = wins(sel), group = el("div", { class: "view-segmented", role: "group", "aria-label": "Change window" });
      (H.windows || []).forEach(function (w) {
        var b = el("button", { type: "button", text: w + " mo", "aria-pressed": String(w === win) });
        b.disabled = avail.indexOf(w) < 0;
        b.addEventListener("click", function (e) { e.stopPropagation(); win = w; fillPane(); });
        group.appendChild(b);
      });
      var chart = el("div", {});
      var note = H.notes && H.notes[sel];
      pane.replaceChildren.apply(pane, [el("div", { class: "lift-head" }, [el("h4", { text: sel }), group])].concat(note ? [el("p", { class: "lift-note", text: note })] : [],
        [chart, el("p", { class: "lift-hint", text: "Click another window above to switch, or click here to return to the table." })]));
      drawChart(chart, sel, win);
      trs.forEach(function (tr) { Array.prototype.forEach.call(tr.cells, function (td) { td.classList.toggle("on", tr.dataset.name === sel && td.dataset.win === String(win)); }); });
      if (headRow) { Array.prototype.forEach.call(headRow.cells, function (th) { th.classList.toggle("on", !!sel && th.dataset.win === String(win)); }); }
    }
    function visibleRows() { return trs.filter(function (tr) { return !tr.hidden; }); }
    function open(tr, w) {
      if (sel) return;
      sel = tr.dataset.name; win = wins(sel).indexOf(w) >= 0 ? w : 12; fillPane();
      var th = table.tHead.offsetHeight, rowH = tr.offsetHeight;
      wrap.style.height = wrap.offsetHeight + "px";
      var dy = tr.offsetTop - th;
      wrap.classList.add("open"); tr.classList.add("sel"); tr.style.transform = "translateY(" + (-dy) + "px)";
      pane.style.top = (th + rowH) + "px";
      openH = function () { return th + rowH + pane.offsetHeight + 4; };
      requestAnimationFrame(function () { wrap.style.height = openH() + "px"; });
      hint.style.visibility = "hidden";
    }
    function close() {
      if (!sel) return;
      var tr = trs.filter(function (r) { return r.dataset.name === sel; })[0];
      sel = null; wrap.classList.remove("open"); tr.classList.remove("sel"); tr.style.transform = "";
      trs.forEach(function (r) { Array.prototype.forEach.call(r.cells, function (td) { td.classList.remove("on"); }); });
      if (headRow) { Array.prototype.forEach.call(headRow.cells, function (th) { th.classList.remove("on"); }); }
      wrap.style.height = table.offsetHeight + "px"; hint.style.visibility = "";
      setTimeout(function () { if (!sel) wrap.style.height = ""; }, 520);
      if (tr && document.activeElement === document.body) tr.focus();
    }
    var headRow = table.tHead && table.tHead.rows[0];
    if (headRow) {
      Array.prototype.forEach.call(headRow.cells, function (th, j) {
        if (j === 0 || !cols[j - 1] || cols[j - 1].window == null) return;
        th.dataset.win = cols[j - 1].window;
        on(th, "click", function (e) {
          if (!sel) return;
          var w = +th.dataset.win;
          e.stopPropagation();
          if (wins(sel).indexOf(w) >= 0 && win !== w) { win = w; fillPane(); }
        });
      });
    }
    trs.forEach(function (tr) {
      on(tr, "click", function (e) {
        var td = e.target.closest("td");
        if (sel) {
          if (tr.dataset.name === sel && td) {
            e.stopPropagation();
            if (td.classList.contains("na") || !td.dataset.win) return;
            var w = +td.dataset.win;
            if (wins(sel).indexOf(w) >= 0 && win !== w) { win = w; fillPane(); }
          }
          return;                                   // clicking the measure name or elsewhere bubbles to wrap and closes
        }
        if (td && td.classList.contains("na")) return;
        e.stopPropagation(); open(tr, td && td.dataset.win ? +td.dataset.win : 12);
      });
      on(tr, "keydown", function (e) { if ((e.key === "Enter" || e.key === " ") && !sel) { e.preventDefault(); open(tr, 12); } });
    });
    // Fonts or a resize can change the pane's height after it opens; keep the frame matched to it.
    var ro = window.ResizeObserver ? new ResizeObserver(function () { if (sel && openH) wrap.style.height = openH() + "px"; }) : null;
    if (ro) ro.observe(pane);
    on(wrap, "click", close);
    on(document, "click", function (e) { if (sel && !wrap.contains(e.target) && !e.target.closest(".lift-dd")) close(); });
    on(document, "keydown", function (e) { if (e.key === "Escape") close(); });

    // "Measures" menu: show or hide rows (always at least one).
    var count = el("button", { type: "button", "aria-expanded": "false", "aria-haspopup": "true" }), menu = el("div", { class: "lift-menu", hidden: "" });
    var dd = el("div", { class: "lift-dd" }, [count, menu]);
    function refresh() { count.textContent = "Measures (" + visibleRows().length + ")"; }
    trs.forEach(function (tr) {
      var cb = el("input", { type: "checkbox" }); cb.checked = !tr.hidden;
      cb.addEventListener("change", function () {
        if (!cb.checked && visibleRows().length === 1) { cb.checked = true; return; }
        if (sel === tr.dataset.name) close();
        tr.hidden = !cb.checked; refresh();
      });
      menu.appendChild(el("label", {}, [cb, el("span", { text: tr.dataset.name })]));
    });
    on(count, "click", function (e) { e.stopPropagation(); close(); menu.hidden = !menu.hidden; count.setAttribute("aria-expanded", String(!menu.hidden)); });
    on(menu, "click", function (e) { e.stopPropagation(); });
    on(document, "click", function (e) { if (!dd.contains(e.target)) { menu.hidden = true; count.setAttribute("aria-expanded", "false"); } });
    refresh(); bar.insertBefore(dd, bar.firstChild);
    return { hint: hint, close: close, visible: function () { return visibleRows().map(function (tr) { return tr.dataset.name; }); }, destroy: function () { if (ro) ro.disconnect(); listeners.forEach(function (l) { l[0].removeEventListener(l[1], l[2]); }); } };
  }

  function renderWagePriceTiming(container, spec) {
    const rows = spec.data, lags = d3.range(-8, 9);
    const controls = el("div", {class: "chart-controls chart-primary-controls wpt-controls"});
    function selector(label, options) {
      const input = el("select", {"aria-label": label});
      for (const [value, name] of options) input.add(new Option(name, value));
      controls.append(el("label", {text: label + " "}, [input]));
      return input;
    }
    const measure = selector("Prices", Object.entries(spec.measures));
    measure.setAttribute("aria-label", "Price measure");
    measure.value = "DPCERG";
    const quarters = rows.map((row, i) => [i, row.quarter]);
    const start = selector("From", quarters), end = selector("Through", quarters);
    end.selectedIndex = rows.length - 1;
    // One shortcut: "Since 2020 Q1". Pressing it again returns to the full history. Any other range is chosen with From / Through.
    const ranges = [["Since 2020 Q1", rows.findIndex(r => r.quarter === "2020 Q1"), rows.length-1]];
    const buttons = ranges.map(([label, first, last]) => {
      const b = el("button", {type:"button", class:"range-preset", text:label});
      b.onclick = () => {
        const on = start.selectedIndex===first && end.selectedIndex===last;
        start.selectedIndex = on ? 0 : first; end.selectedIndex = on ? rows.length-1 : last; draw();
      };
      controls.append(b);
      return b;
    });
    const figure = el("div", {class:"chart-figure"});
    figure.style.position="relative";
    const note = el("p", {class:"cap"});
    const tip = el("span", {role:"tooltip"});
    tip.style.cssText="position:absolute;pointer-events:none;background:#182e36;color:white;padding:5px 9px;font:14px sans-serif;z-index:2";
    const png = el("button", {type:"button", class:"dl", text:"Download PNG"});
    const selected = {...spec, csv:"lag_quarters", series:[]};
    const downloads = el("div", {class:"chart-controls"});   // not "primary": the figure footer's Download button opens it as a drawer
    addDownloads(downloads, png, selected);
    container.replaceChildren(controls, figure, note, downloads);
    let svg;
    function draw() {
      const first=start.selectedIndex, last=end.selectedIndex, n=last-first+1;
      const w=figure.clientWidth || 800, height=486;
      const x=d3.scaleBand().domain(lags).range([40,w-12]).padding(.25);
      const y=d3.scaleLinear().domain([-1,1]).range([416,16]);
      svg=d3.create("svg").attr("width",w).attr("height",height).attr("viewBox",[0,0,w,height])
        .attr("font-family",FONT).attr("font-size",13).attr("aria-label",spec.title).node();
      const plot=d3.select(svg);
      function text(xPos,yPos,label,anchor) {
        plot.append("text").attr("x",xPos).attr("y",yPos).attr("text-anchor",anchor).attr("fill",NAVY).text(label);
      }
      for(const tick of y.ticks(10)){
        plot.append("line").attr("x1",40).attr("x2",w-12).attr("y1",y(tick)).attr("y2",y(tick))
          .attr("stroke",tick===0?"#42585e":"#d7dfe0").attr("stroke-width",tick===0?2:1);
        text(34,y(tick)+4,tick.toFixed(1),"end");
      }
      const output=[];
      for(const lag of lags){
        const center=x(lag)+x.bandwidth()/2;
        if(lag%2===0) text(center,440,lag>0?"+"+lag:lag,"middle");
        const pairs=[];
        for(let i=Math.max(first,first-lag);i<=Math.min(last,last-lag);i++)
          pairs.push([rows[i].wage,rows[i+lag][measure.value]]);
        const wageMean=d3.mean(pairs,p=>p[0]), priceMean=d3.mean(pairs,p=>p[1]);
        const covariance=d3.sum(pairs,p=>(p[0]-wageMean)*(p[1]-priceMean));
        const denominator=Math.sqrt(d3.sum(pairs,p=>(p[0]-wageMean)**2)*d3.sum(pairs,p=>(p[1]-priceMean)**2));
        const r=denominator>0?covariance/denominator:null;
        output.push({price_measure:measure.selectedOptions[0].text,from:rows[first].quarter,through:rows[last].quarter,
          lag_quarters:lag,pairs:pairs.length,correlation:r});
        if(r===null) continue;
        const timing=lag===0?"Same quarter":(lag<0?"Prices":"Wages")+" lead by "+Math.abs(lag)+(Math.abs(lag)===1?" quarter":" quarters");
        const label=timing+" · r = "+r.toFixed(2)+" · "+pairs.length+" pairs";
        function show(){
          tip.textContent=label;tip.hidden=false;
          tip.style.left=Math.max(0,Math.min(w-tip.offsetWidth,center-tip.offsetWidth/2))+"px";
          tip.style.top=Math.max(0,Math.min(y(0),y(r))-tip.offsetHeight-4)+"px";
        }
        plot.append("rect").attr("x",x(lag)).attr("width",x.bandwidth()).attr("y",Math.min(y(0),y(r)))
          .attr("height",Math.max(1,Math.abs(y(0)-y(r)))).attr("fill",C1)
          .attr("tabindex",0).attr("aria-label",label).on("pointerenter focus click",show)
          .on("pointerleave blur",()=>tip.hidden=true).on("keydown",e=>{if(e.key==="Escape") tip.hidden=true;});
      }
      text(40,469,"← Prices lead","start");text(w-12,469,"Wages lead →","end");
      figure.replaceChildren(svg,tip);tip.hidden=true;
      buttons.forEach((b,i)=>{const active=first===ranges[i][1]&&last===ranges[i][2];
        b.classList.toggle("on",active);b.setAttribute("aria-pressed",active);});
      note.textContent=n+" quarters selected. Each eight-quarter comparison uses "+Math.max(0,n-8)+" pairs.";
      selected.subtitle=spec.subtitle+" "+measure.selectedOptions[0].text+", "+rows[first].quarter+" to "+rows[last].quarter+".";
      selected.caption=note.textContent+" "+spec.caption;
      selected.csv=d3.csvFormat(output);
    }
    start.onchange=()=>{if(start.selectedIndex>end.selectedIndex) end.selectedIndex=start.selectedIndex;draw();};
    end.onchange=()=>{if(end.selectedIndex<start.selectedIndex) start.selectedIndex=end.selectedIndex;draw();};
    measure.onchange=draw;
    choosePngTitle(png,selected,exportSpec=>toPng(exportSpec,svg,spec.id+".png",container));
    return responsiveChart(draw);
  }

  function fmtCalDate(iso) {
    if (!iso || typeof iso !== "string") return String(iso || "");
    var d = new Date(iso + "T00:00:00Z");
    if (isNaN(d)) return iso;
    return d.toLocaleDateString("en-US", { month: "short", day: "numeric", year: "numeric", timeZone: "UTC" });
  }

  function renderYieldCurve(container, spec) {
    const rows = spec.data;
    const dates = rows.map(row => row.date);
    const latestIdx = dates.length - 1;
    const latestDate = dates[latestIdx];
    const earliestDate = dates[0];

    const rowBar = el("div", {class: "rate-controls-row chart-primary-controls"});
    const seg = el("div", {class: "view-segmented", role: "group", "aria-label": "Comparison window"});
    const presetButtons = [];

    const defaultDays = spec.default_days || 30;
    const cutoff = Date.parse(latestDate) - defaultDays * 86400000;
    let fromIdx = Math.max(0, dates.findLastIndex(date => Date.parse(date) <= cutoff));

    function setActivePreset(activeBtn) {
      presetButtons.forEach(b => b.setAttribute("aria-pressed", String(b === activeBtn)));
    }

    // Calendar date input (supports both typing and calendar picker; snaps weekends/holidays to prior trading day)
    const dateInput = el("input", {
      type: "date",
      class: "rate-date-input",
      "aria-label": "Compare from date",
      min: earliestDate,
      max: latestDate,
      value: dates[fromIdx]
    });

    if (Array.isArray(spec.presets) && spec.presets.length) {
      spec.presets.forEach(p => {
        const b = el("button", {type: "button", text: p.label, "aria-pressed": p.default ? "true" : "false"});
        b.addEventListener("click", () => {
          const endMs = Date.parse(latestDate);
          const targetMs = p.ytd
            ? Date.parse(latestDate.slice(0, 4) + "-01-01")
            : endMs - (p.days || 30) * 86400000;
          fromIdx = Math.max(0, dates.findLastIndex(d => Date.parse(d) <= targetMs));
          dateInput.value = dates[fromIdx];
          setActivePreset(b);
          draw();
        });
        presetButtons.push(b);
        seg.append(b);
      });
      rowBar.append(seg);
    }

    dateInput.addEventListener("change", () => {
      if (!dateInput.value) return;
      const t = Date.parse(dateInput.value);
      if (isNaN(t)) return;
      const idx = dates.findLastIndex(d => Date.parse(d) <= t);
      fromIdx = Math.max(0, idx < 0 ? 0 : idx);
      dateInput.value = dates[fromIdx];
      setActivePreset(null);
      draw();
    });
    const dateWrap = el("label", {class: "rate-date-wrap", text: "From "}, [dateInput]);
    rowBar.append(dateWrap);

    let modeIdx = 0;
    const modeOptions = [spec.level_label || "Yield (%)", "Change (bp)"];
    if (!spec.levels_only) {
      const modeSeg = el("div", {class: "view-segmented", role: "group", "aria-label": "Measure"});
      const modeBtns = modeOptions.map((label, idx) => {
        const b = el("button", {type: "button", text: label, "aria-pressed": String(idx === 0)});
        b.addEventListener("click", () => {
          if (modeIdx === idx) return;
          modeIdx = idx;
          modeBtns.forEach((btn, j) => btn.setAttribute("aria-pressed", String(j === idx)));
          draw();
        });
        modeSeg.appendChild(b);
        return b;
      });
      rowBar.append(modeSeg);
    }

    const downloads = el("div", {class: "chart-controls"});
    const png = el("button", {type: "button", class: "dl", text: "Download PNG"});
    const selected = Object.assign({}, spec);
    addDownloads(downloads, png, selected);
    const figure = el("div", {class: "chart-figure", role: "img"});
    const legend = el("div", {class: "chart-legend"});
    container.replaceChildren(rowBar, legend, figure, downloads);
    let svg;
    function draw() {
      const a = rows[fromIdx], b = rows[latestIdx];
      const fromDate = dates[fromIdx];
      window.__wqRatesWindow = window.__wqRatesWindow || {};
      window.__wqRatesWindow[spec.id] = {from: fromDate, to: latestDate};
      document.dispatchEvent(new CustomEvent("wq:rates-window", {detail: {id: spec.id, from: fromDate, to: latestDate}}));
      const values = spec.maturities.map(({key, label}) => ({
        label, from: a[key], to: b[key], change: Math.round(100 * (b[key] - a[key]))
      }));
      const change = !spec.levels_only && modeIdx === 1;
      const fromLbl = fmtCalDate(fromDate), toLbl = fmtCalDate(latestDate);
      selected.series = change ? [{label: fromLbl + " to " + toLbl, color: C1}] :
        [{label: fromLbl, color: C2}, {label: toLbl, color: C1}];
      selected.subtitle = (spec.levels_only ? (spec.level_label || "Yield (%)") : modeOptions[modeIdx]) + " \u00b7 " + fromLbl + " to " + toLbl;
      selected.csv = d3.csvFormat(values.map(row => ({
        [spec.axis_key || "maturity"]: row.label, from_date: fromDate, [spec.axis_key ? "from_rate_pct" : "from_yield_pct"]: row.from,
        to_date: latestDate, [spec.axis_key ? "to_rate_pct" : "to_yield_pct"]: row.to, change_bp: row.change
      })));
      legend.replaceChildren(...selected.series.map(series => {
        const swatch = el("i");
        swatch.style.background = series.color;
        return el("span", {}, [swatch, document.createTextNode(series.label)]);
      }));
      const marks = change ? [Plot.barY(values, {x:"label", y:"change", fill:C1, inset:4}),
        Plot.ruleY([0])] : ["from","to"].flatMap((key, i) => [
          Plot.lineY(values, {x:"label", y:key, stroke:selected.series[i].color, strokeWidth: i === 1 ? 3 : 2.3}),
          Plot.dot(values, {x:"label", y:key, fill:selected.series[i].color, r: i === 1 ? 4.5 : 3.5})
        ]);
      marks.push(Plot.tip(values, Plot.pointerX({x:"label", y:change ? "change" : "to",
        title:d => d.label + ": " + d.from + "% to " + d.to + "% (" + (d.change > 0 ? "+" : "") + d.change + " bp)"})));
      svg = Plot.plot({width:figure.clientWidth || 800, height:335,
        x:{type:"band", domain:values.map(row => row.label), label:null},
        y:{grid:true, label:null, tickFormat:v => change ? v + " bp" : v + "%"},
        style:{background:"transparent", fontFamily:FONT, color:NAVY, fontSize:"13px"}, marks});
      figure.setAttribute("aria-label", spec.title + ", " + selected.subtitle);
      figure.replaceChildren(svg);
    }
    choosePngTitle(png, selected, exportSpec => toPng(exportSpec, svg, spec.id + ".png", container));
    return responsiveChart(draw);
  }

  function renderRateWaterfall(container, spec) {
    const rows = spec.data;
    const dates = rows.map(r => r.date);
    const dkwRows = spec.dkw || [];
    const rowBar = el("div", {class: "rate-controls-row chart-primary-controls"});
    const seg = el("div", {class: "view-segmented", role: "group", "aria-label": "Decomposition method"});
    const lenses = [
      {id: "horizon4", label: "4-step"},
      {id: "fisher",   label: "Real + Breakeven"},
      {id: "acm",      label: "ACM"},
      {id: "kw",       label: "Kim-Wright"}
    ];
    if (dkwRows.length > 1) lenses.push({id: "dkw", label: "DKW 4-step"});
    if (spec.default_lens === "fisher") {
      lenses.unshift(lenses.splice(1, 1)[0]);
      lenses.find(l => l.id === "horizon4").label = "First and next 5 years";
      lenses.splice(2, 2, {id: "models", label: "Compare Fed models"});
    }
    let activeLens = lenses[0].id;
    const lensBtns = lenses.map((l, idx) => {
      const b = el("button", {type: "button", text: l.label, "aria-pressed": idx === 0 ? "true" : "false"});
      b.addEventListener("click", () => {
        activeLens = l.id;
        lensBtns.forEach(x => x.setAttribute("aria-pressed", String(x === b)));
        draw();
      });
      seg.append(b);
      return b;
    });
    const rangeNote = el("span", {class: "rate-sync-note"});
    rowBar.append(seg, rangeNote);
    const downloads = el("div", {class: "chart-controls"});
    const png = el("button", {type: "button", class: "dl", text: "Download PNG"});
    const selected = Object.assign({}, spec);
    addDownloads(downloads, png, selected);
    const figure = el("div", {class: "chart-figure", role: "img"});
    container.replaceChildren(rowBar, figure, downloads);

    const defaultTo = dates[dates.length - 1];
    const defaultFromIdx = Math.max(0, dates.findLastIndex(d => Date.parse(d) <= Date.parse(defaultTo) - (spec.default_days || 91) * 86400000));
    let curFrom = (window.__wqRatesWindow && spec.sync_from && window.__wqRatesWindow[spec.sync_from]?.from) || dates[defaultFromIdx];
    let curTo   = (window.__wqRatesWindow && spec.sync_from && window.__wqRatesWindow[spec.sync_from]?.to)   || defaultTo;
    let svg;

    function nearestRow(list, targetDate, checkCol) {
      const valid = checkCol ? list.filter(r => r[checkCol] != null && isFinite(r[checkCol])) : list;
      if (!valid.length) return null;
      const t = Date.parse(targetDate);
      let idx = valid.findLastIndex(r => Date.parse(r.date) <= t);
      if (idx < 0) idx = 0;
      return valid[idx];
    }

    function fmtBp(v) {
      const r = Math.round(v);
      return (r > 0 ? "+" : r < 0 ? "\u2212" : "") + Math.abs(r) + " bp";
    }

    function draw() {
      const lens = activeLens;
      let a, b, startVal, endVal, steps = [], actualFrom = curFrom, actualTo = curTo;
      if (lens === "models") {
        const shared = rows.filter(r => [r.acm_exp, r.acm_tp, r.kw_y, r.kw_tp].every(Number.isFinite));
        a = nearestRow(shared, curFrom);
        b = nearestRow(shared, curTo);
        if (!a || !b || a.date >= b.date || a.date > curFrom) {
          rangeNote.textContent = "";
          selected.csv = "";
          svg = null;
          figure.replaceChildren(el("p", {text: "No overlapping model estimates for this window."}));
          return;
        }
        const points = [
          {component: "Expected short rates", model: "ACM", bp: 100 * (b.acm_exp - a.acm_exp)},
          {component: "Expected short rates", model: "Kim-Wright", bp: 100 * ((b.kw_y - b.kw_tp) - (a.kw_y - a.kw_tp))},
          {component: "Term premium", model: "ACM", bp: 100 * (b.acm_tp - a.acm_tp)},
          {component: "Term premium", model: "Kim-Wright", bp: 100 * (b.kw_tp - a.kw_tp)}
        ];
        rangeNote.textContent = fmtCalDate(a.date) + " to " + fmtCalDate(b.date);
        selected.subtitle = "Model estimates, basis-point change · " + rangeNote.textContent;
        selected.series = [{label: "ACM", color: C1}, {label: "Kim-Wright", color: C2}];
        selected.csv = d3.csvFormat(points.map(p => ({...p, bp: Math.round(p.bp), from: a.date, to: b.date})));
        svg = Plot.plot({width: figure.clientWidth || 680, height: 218, marginTop: 30, marginLeft: 76,
          marginRight: 42, marginBottom: 25, style: {fontFamily: FONT, fontSize: "12px"},
          fx: {label: null}, y: {label: null}, x: {label: null, grid: true, ticks: 3, zero: true, nice: true, inset: 16},
          color: {domain: ["ACM", "Kim-Wright"], range: [C1, C2]},
          marks: [Plot.ruleX([0]), Plot.dot(points, {fx: "component", y: "model", x: "bp", fill: "model", r: 5}),
            Plot.text(points, {fx: "component", y: "model", x: "bp", dy: -13, textAnchor: "middle",
              text: p => fmtBp(p.bp), fill: NAVY})]});
        figure.setAttribute("aria-label", spec.title + ", " + selected.subtitle);
        figure.replaceChildren(svg);
        return;
      }
      if (lens === "dkw") {
        a = nearestRow(dkwRows, curFrom, "nom");
        b = nearestRow(dkwRows, curTo, "nom");
        if (!a || !b) return;
        actualFrom = a.date; actualTo = b.date;
        startVal = a.nom; endVal = b.nom;
        steps = [
          {label: "Exp. real short",    bp: 100 * (b.exp_real - a.exp_real)},
          {label: "Real term prem.",    bp: 100 * (b.real_tp  - a.real_tp)},
          {label: "Exp. inflation",     bp: 100 * (b.exp_inf  - a.exp_inf)},
          {label: "Inflation risk",     bp: 100 * (b.inf_rp   - a.inf_rp)}
        ];
      } else if (lens === "kw") {
        a = nearestRow(rows, curFrom, "kw_tp");
        b = nearestRow(rows, curTo, "kw_tp");
        if (!a || !b) return;
        actualFrom = a.date; actualTo = b.date;
        startVal = a.kw_y; endVal = b.kw_y;
        steps = [
          {label: "Exp. short (K-W)",   bp: 100 * ((b.kw_y - b.kw_tp) - (a.kw_y - a.kw_tp))},
          {label: "Term prem. (K-W)",   bp: 100 * (b.kw_tp - a.kw_tp)}
        ];
      } else if (lens === "acm") {
        a = nearestRow(rows, curFrom, "acm_tp");
        b = nearestRow(rows, curTo, "acm_tp");
        if (!a || !b) return;
        actualFrom = a.date; actualTo = b.date;
        startVal = a.dgs10; endVal = b.dgs10;
        const dExp = 100 * (b.acm_exp - a.acm_exp);
        const dTp  = 100 * (b.acm_tp  - a.acm_tp);
        const resid = 100 * (endVal - startVal) - dExp - dTp;
        steps = [
          {label: "Exp. short (ACM)", bp: dExp},
          {label: "Term prem. (ACM)", bp: dTp}
        ];
        if (Math.abs(resid) >= 1) steps.push({label: "Par/zero basis", bp: resid});
      } else {
        a = nearestRow(rows, curFrom, "dgs10");
        b = nearestRow(rows, curTo, "dgs10");
        if (!a || !b) return;
        actualFrom = a.date; actualTo = b.date;
        startVal = a.dgs10; endVal = b.dgs10;
        const dReal10 = 100 * (b.dfii10 - a.dfii10);
        const dBe10   = 100 * ((b.dgs10 - b.dfii10) - (a.dgs10 - a.dfii10));
        if (lens === "fisher") {
          steps = [
            {label: "Real yield (TIPS)",   bp: dReal10},
            {label: "Breakeven inflation", bp: dBe10}
          ];
        } else {
          const dReal5 = 50 * (b.dfii5 - a.dfii5);
          const dReal55 = dReal10 - dReal5;
          const dBe5 = 50 * ((b.dgs5 - b.dfii5) - (a.dgs5 - a.dfii5));
          const dBe55 = dBe10 - dBe5;
          steps = [
            {label: "0\u20135y real",       bp: dReal5},
            {label: "5y5y real",            bp: dReal55},
            {label: "0\u20135y inflation",  bp: dBe5},
            {label: "5y5y inflation",       bp: dBe55}
          ];
        }
      }

      const netBp = Math.round(100 * (endVal - startVal));
      const fromLbl = fmtCalDate(actualFrom), toLbl = fmtCalDate(actualTo);
      rangeNote.textContent = fromLbl + " to " + toLbl + " (net " + fmtBp(netBp) + ")";
      selected.subtitle = lenses.find(l => l.id === lens).label + " \u00b7 " + fromLbl + " to " + toLbl;
      selected.series = [
        {label: "Increase", color: C1},
        {label: "Decrease", color: C2},
        {label: "Start / end 10y", color: NAVY}
      ];

      const cols = [{kind: "start", label: fromLbl, sub: "Start 10y", y0: null, y1: startVal, val: startVal}];
      let running = startVal;
      steps.forEach(s => {
        const next = running + s.bp / 100;
        cols.push({kind: "step", label: s.label, bp: s.bp, y0: running, y1: next});
        running = next;
      });
      cols.push({kind: "end", label: toLbl, sub: "Net " + fmtBp(netBp), y0: null, y1: endVal, val: endVal});

      selected.csv = d3.csvFormat(cols.map(c => ({
        step: c.label,
        from_pct: c.kind === "step" ? c.y0.toFixed(3) : "",
        to_pct: c.y1.toFixed(3),
        change_bp: c.kind === "step" ? Math.round(c.bp) : (c.kind === "end" ? netBp : 0)
      })));

      const levels = cols.flatMap(c => c.kind === "step" ? [c.y0, c.y1] : [c.y1]);
      const rawLo = Math.min(...levels), rawHi = Math.max(...levels);
      const span = Math.max(0.25, rawHi - rawLo);
      const lo = Math.floor((rawLo - span * 0.28) * 10) / 10;
      const hi = Math.ceil((rawHi + span * 0.25) * 10) / 10;

      const W = Math.max(360, figure.clientWidth || 800);
      const H = 315, mL = 56, mR = 18, mT = 26, mB = 58;
      const plotW = W - mL - mR, plotH = H - mT - mB;
      const yOf = v => mT + plotH - ((v - lo) / (hi - lo)) * plotH;
      const yBase = mT + plotH;
      const slotW = plotW / cols.length;
      const barW = Math.min(86, slotW * 0.60);

      const ns = "http://www.w3.org/2000/svg";
      const sEl = (tag, attrs, text) => {
        const n = document.createElementNS(ns, tag);
        if (attrs) Object.keys(attrs).forEach(k => n.setAttribute(k, attrs[k]));
        if (text != null) n.textContent = text;
        return n;
      };
      svg = sEl("svg", {viewBox: `0 0 ${W} ${H}`, width: W, height: H, style: `font-family:${FONT};display:block;width:100%;height:auto`});

      const nTicks = 4;
      for (let i = 0; i <= nTicks; i++) {
        const v = lo + (i / nTicks) * (hi - lo);
        const y = yOf(v);
        svg.append(sEl("line", {x1: mL, y1: y, x2: W - mR, y2: y, stroke: i === 0 ? "#c5d3d4" : "#e6eeee", "stroke-width": 1}));
        svg.append(sEl("text", {x: mL - 8, y: y + 4, "text-anchor": "end", fill: "#4e5c5e", "font-size": 12}, v.toFixed(2) + "%"));
      }

      cols.forEach((c, i) => {
        const cx = mL + slotW * (i + 0.5);
        if (c.kind === "start" || c.kind === "end") {
          const y = yOf(c.val);
          const fill = c.kind === "start" ? "#8b95a0" : NAVY;
          svg.append(sEl("rect", {x: cx - barW / 2, y, width: barW, height: Math.max(2, yBase - y), fill}));
          svg.append(sEl("text", {x: cx, y: y - 7, "text-anchor": "middle", fill, "font-size": 12.5, "font-weight": 600}, c.val.toFixed(2) + "%"));
          svg.append(sEl("text", {x: cx, y: yBase + 19, "text-anchor": "middle", fill: "#4e5c5e", "font-size": 12}, c.label));
          svg.append(sEl("text", {x: cx, y: yBase + 35, "text-anchor": "middle", fill: "#4e5c5e", "font-size": 11}, c.sub));
        } else {
          const yA = yOf(c.y0), yB = yOf(c.y1);
          const top = Math.min(yA, yB), h = Math.max(3, Math.abs(yB - yA));
          const fill = c.bp >= 0 ? C1 : C2;
          svg.append(sEl("rect", {x: cx - barW / 2, y: top, width: barW, height: h, fill}));
          const lblY = c.bp >= 0 ? top - 7 : top + h + 15;
          svg.append(sEl("text", {x: cx, y: lblY, "text-anchor": "middle", fill, "font-size": 12.5, "font-weight": 600}, fmtBp(c.bp)));
          svg.append(sEl("text", {x: cx, y: yBase + 19, "text-anchor": "middle", fill: "#4e5c5e", "font-size": 12}, c.label));
        }
        if (i < cols.length - 1) {
          const connY = yOf(c.y1);
          const nextCx = mL + slotW * (i + 1.5);
          svg.append(sEl("line", {
            x1: cx + barW / 2, y1: connY, x2: nextCx - barW / 2, y2: connY,
            stroke: "#8b95a0", "stroke-width": 1.1, "stroke-dasharray": "3,3"
          }));
        }
      });

      figure.setAttribute("aria-label", spec.title + ", " + selected.subtitle);
      figure.replaceChildren(svg);
    }

    const onSync = e => {
      if (!spec.sync_from || e.detail.id !== spec.sync_from) return;
      curFrom = e.detail.from;
      curTo = e.detail.to;
      draw();
    };
    document.addEventListener("wq:rates-window", onSync);
    choosePngTitle(png, selected, exportSpec => toPng(exportSpec, svg, spec.id + ".png", container));
    const ctrl = responsiveChart(draw);
    return {
      redraw: ctrl.redraw,
      destroy: () => { document.removeEventListener("wq:rates-window", onSync); ctrl.destroy(); }
    };
  }

  function renderAgeProfile(container, spec) {
    const profiles = d3.group(spec.data, row => row.year);
    const years = [...profiles.keys()].sort(d3.descending);
    const ages = profiles.get(spec.year).map(row => row.age);
    const periods = new Map((spec.periods || []).map(period => [period.year, period]));
    const controls = el("div", {class: "chart-controls chart-primary-controls"});
    function select(label, values, initial) {
      const input = el("select", {"aria-label": label});
      values.forEach(value => input.add(new Option(value, value)));
      input.value = initial;
      controls.append(el("label", {text: label + " "}, [input]));
      return input;
    }
    const year = select("Year", years, spec.year);
    const comparison = select("Compare with", years, spec.compare_year);
    const startAge = select("Start age", ages, ages[0]);
    const endAge = select("End age", ages, ages.at(-1));
    year.addEventListener("change", draw);
    comparison.addEventListener("change", draw);
    startAge.addEventListener("change", () => {
      if (+startAge.value > +endAge.value) endAge.value = startAge.value;
      draw();
    });
    endAge.addEventListener("change", () => {
      if (+endAge.value < +startAge.value) startAge.value = endAge.value;
      draw();
    });
    const legend = el("div", {class: "chart-legend"});
    const note = el("p", {class: "cap", role: "status"});
    const figure = el("div", {class: "chart-figure", role: "img"});
    const downloads = el("div", {class: "chart-controls"});
    const png = el("button", {type: "button", class: "dl", text: "Download PNG"});
    const selected = {...spec, csv: "year,center_age,employment_rate_pct"};
    addDownloads(downloads, png, selected);
    container.replaceChildren(controls, legend, figure, note, downloads);
    let svg;

    function draw() {
      const primary = Number(year.value), baseline = Number(comparison.value);
      const first = Number(startAge.value), last = Number(endAge.value);
      const inRange = row => row.age >= first && row.age <= last;
      const shown = [
        {year: primary, color: C1},
        ...(baseline === primary ? [] : [{year: baseline, color: C2, dash: "6 4"}])
      ];
      const label = value => periods.get(value)?.label || String(value);
      const shownPeriods = shown.map(series => periods.get(series.year)).filter(Boolean);
      const shortPeriods = shownPeriods.filter(period => period.missing_months);
      const missing = [...new Set(shortPeriods.map(period => period.missing_months))].join(", ");
      note.textContent = missing ? shortPeriods.map(period => period.label + " uses " + period.months_observed +
        " observed months").join(". ") + ". Missing from CPS: " + missing + "." : "";
      note.hidden = !missing;
      const paired = new Map(profiles.get(baseline).map(row => [row.age, row.rate]));
      const points = profiles.get(primary).filter(inRange);
      const width = figure.clientWidth || 720;
      const marks = shown.map(series => {
        const rows = profiles.get(series.year).filter(inRange);
        return first === last ? Plot.dot(rows, {x: "age", y: "rate", fill: series.color, r: 4}) :
          Plot.lineY(rows, {x: "age", y: "rate", stroke: series.color, strokeDasharray: series.dash, strokeWidth: 2.3});
      });
      marks.push(Plot.tip(points, Plot.pointerX({
        x: "age", y: "rate",
        title: row => ["Ages " + (row.age - 1) + "–" + (row.age + 1),
          label(primary) + ": " + row.rate.toFixed(1) + "%",
          ...(primary === baseline ? [] : [label(baseline) + ": " + paired.get(row.age).toFixed(1) + "%"])
        ].join("\n")
      })));
      svg = Plot.plot({
        width, height: width < 500 ? 280 : 340, marginLeft: 46, marginBottom: 42,
        x: {label: "Center age", domain: first === last ? [first - 1, last + 1] : [first, last],
          ticks: first === last ? [first] : d3.ticks(first, last, width < 500 ? 5 : 8).filter(Number.isInteger),
          tickFormat: d3.format("d")},
        y: {label: null, domain: [0, 100], grid: true, ticks: 5, tickFormat: value => value + "%"},
        style: {background: "transparent", color: NAVY, fontFamily: FONT, fontSize: 13},
        marks
      });
      legend.replaceChildren(...shown.map(series => {
        const swatch = el("i");
        swatch.style.borderTop = "2px " + (series.dash ? "dashed " : "solid ") + series.color;
        swatch.style.height = "0";
        return el("span", {}, [swatch, document.createTextNode(label(series.year))]);
      }));
      selected.series = shown.map(series => ({label: label(series.year), color: series.color}));
      selected.caption = [spec.caption, note.textContent].filter(Boolean).join(" ");
      const zoom = first !== ages[0] || last !== ages.at(-1);
      const rangeLabel = first === last ? "center age " + first : "center ages " + first + "–" + last;
      const selection = [spec.period, shown.map(series => label(series.year)).join(" and "), zoom ? rangeLabel : ""]
        .filter(Boolean).join(", ");
      selected.subtitle = spec.subtitle + " " + selection + ".";
      selected.csv = d3.csvFormat(shown.flatMap(series => {
        const period = periods.get(series.year);
        return profiles.get(series.year).filter(inRange).map(row => ({
          year: row.year, center_age: row.age, employment_rate_pct: row.rate,
          period_start: period?.period_start, period_end: period?.period_end, months_observed: period?.months_observed
        }));
      }));
      figure.setAttribute("aria-label", spec.title + ". " + selected.subtitle);
      figure.replaceChildren(svg);
    }
    choosePngTitle(png, selected, exportSpec => toPng(exportSpec, svg, spec.id + ".png", container));
    return responsiveChart(draw);
  }

  function renderTaylorRule(container, spec) {
    var measures = [
      ["core_pce", "Core PCE", false],
      ["headline_pce", "Headline PCE", false],
      ["core_cpi", "Core CPI", true],
      ["headline_cpi", "Headline CPI", true]
    ];
    var rows = Array.isArray(spec.data) ? spec.data : [];
    var hasSep = rows.length > 0 && rows[rows.length - 1].rstar_sep != null;
    var hasLags = rows.length > 0 && rows[rows.length - 1].actual_lag1 != null && rows[rows.length - 1].gap_chg4 != null;
    var lastRaw = rows[rows.length - 1] || {};
    var defaultRstar = hasSep ? Number(lastRaw.rstar_sep) : 0.5;
    var rules = [
      {
        id: "ba", label: "Balanced approach", aU: 2.0, hasRstar: true,
        blurbHtml: "<strong>Balanced approach:</strong> Puts a full weight of 2.0 on the unemployment gap alongside inflation overshoots. Policymakers favor it because cutting rates aggressively in downturns limits long-term scarring from high unemployment."
      },
      {
        id: "t93", label: "Taylor (1993)", aU: 1.0, hasRstar: true,
        blurbHtml: "<strong>Taylor (1993):</strong> John Taylor\u2019s original benchmark, placing a weight of 1.0 on the unemployment gap. You\u2019d pick it if you think central banks should focus primarily on keeping inflation anchored rather than fine-tuning employment."
      },
      {
        id: "bas", label: "Balanced (shortfalls)", aU: 2.0, hasRstar: true,
        blurbHtml: "<strong>Balanced (shortfalls):</strong> Cuts rates sharply when unemployment rises above its natural rate, but sets the slack term to zero when unemployment falls below it. You\u2019d pick it if you think a tight labor market pulls workers off the sidelines without automatically sparking inflation."
      },
      {
        id: "adj", label: "Adjusted Taylor (1993)", aU: 1.0, hasRstar: true,
        blurbHtml: "<strong>Adjusted Taylor (1993):</strong> Tracks cumulative past quarters when rates were stuck at zero (<i>Z</i><sub>t</sub>) and holds rates lower during recovery to make up for lost stimulus. You\u2019d pick it if you worry that hitting the zero lower bound makes recessions deeper and recoveries slower."
      }
    ];
    if (hasLags || rows.length > 4) {
      rules.push({
        id: "fd", label: "First-difference", aU: 1.0, hasRstar: false,
        blurbHtml: "<strong>First-difference:</strong> Adjusts the rate up or down from last quarter\u2019s funds rate (<i>i</i><sub>t\u22121</sub>) using inflation and the one-year change in slack, without any neutral rate. You\u2019d pick it because neutral rates and natural unemployment are unobservable and easy to mismeasure."
      });
    }

    var ruleId = "ba";
    var cfg = {
      rstarMode: hasSep ? "sep" : "fixed",
      rstar: defaultRstar,
      aPi: 0.5,
      piStar: 2.0,
      aU: 2.0,
      measureIdx: 0
    };
    var activeWindow = spec.default_window || (spec.windows && spec.windows[0] && spec.windows[0].id) || null;
    var f2 = function (x) { return Number(x).toFixed(2); };
    var f1 = function (x) { return Number(x).toFixed(1); };
    var fsigned = function (x) { return (x >= 0 ? "+" : "\u2212") + Math.abs(x).toFixed(2); };
    var getRule = function (id) { return rules.find(function (r) { return r.id === id; }) || rules[0]; };

    function resetToRule(id) {
      var r = getRule(id);
      cfg.rstarMode = hasSep ? "sep" : "fixed";
      cfg.rstar = defaultRstar;
      cfg.aPi = 0.5;
      cfg.piStar = 2.0;
      cfg.aU = r.aU;
    }

    // 1. Top 5-rule switcher + inflation measure selector + standalone rule blurb
    var ruleSeg = el("div", {class: "view-segmented", role: "group", "aria-label": "Federal Reserve policy rule"});
    var ruleBtns = rules.map(function (r) {
      var b = el("button", {type: "button", text: r.label, "aria-pressed": String(r.id === ruleId)});
      b.addEventListener("click", function () {
        if (ruleId === r.id) return;
        ruleId = r.id;
        resetToRule(r.id);
        syncRuleSeg();
        syncSliders();
        update();
      });
      ruleSeg.appendChild(b);
      return b;
    });
    function syncRuleSeg() {
      ruleBtns.forEach(function (b, i) { b.setAttribute("aria-pressed", String(rules[i].id === ruleId)); });
    }

    var measureSeg = el("div", {class: "view-segmented", role: "group", "aria-label": "Inflation measure"});
    var measureBtns = measures.map(function (m, idx) {
      var b = el("button", {type: "button", text: m[1], "aria-pressed": String(idx === cfg.measureIdx)});
      b.addEventListener("click", function () {
        if (cfg.measureIdx === idx) return;
        cfg.measureIdx = idx;
        syncMeasureSeg();
        highlightTerm("pi");
        setTimeout(function () { highlightTerm(null); }, 550);
        update();
      });
      measureSeg.appendChild(b);
      return b;
    });
    function syncMeasureSeg() {
      measureBtns.forEach(function (b, j) { b.setAttribute("aria-pressed", String(j === cfg.measureIdx)); });
    }

    var topControls = el("div", {class: "tr-rule-controls"}, [
      el("div", {class: "tr-rule-row"}, [ruleSeg]),
      el("div", {class: "tr-rule-row"}, [measureSeg])
    ]);
    var blurbEl = el("p", {class: "tr-blurb"});

    // 2. Dynamic colored equation grid
    var eqGrid = el("div", {class: "tr-eq-grid"});
    var eqViz = el("div", {class: "tr-eq-viz", "aria-label": "Policy rule equation breakdown"}, [eqGrid]);
    var colEls = {};

    function renderEqCols(cols) {
      eqGrid.replaceChildren();
      eqGrid.classList.toggle("six-cols", cols.length >= 6);
      colEls = {};
      cols.forEach(function (c, i) {
        if (i > 0) {
          eqGrid.appendChild(el("div", {class: "tr-eq-op", "aria-hidden": "true", text: c.op || "+"}));
        }
        var sym = el("div", {class: "tr-eq-sym"});
        sym.innerHTML = c.sym;
        var val = el("div", {class: "tr-eq-val", text: c.val});
        var nm = el("p", {class: "tr-eq-name", text: c.name});
        var ds = el("p", {class: "tr-eq-desc"});
        ds.innerHTML = c.desc;
        var col = el("div", {class: "tr-eq-col " + c.cls}, [sym, val, nm, ds]);
        col.addEventListener("mouseenter", function () {
          eqGrid.classList.add("is-hovering");
          col.classList.add("is-hovered");
        });
        col.addEventListener("mouseleave", function () {
          eqGrid.classList.remove("is-hovering");
          col.classList.remove("is-hovered");
        });
        colEls[c.key] = col;
        eqGrid.appendChild(col);
      });
    }
    function highlightTerm(term) {
      Object.keys(colEls).forEach(function (k) { colEls[k].classList.toggle("is-active", k === term); });
    }

    // 3. Slider guide tray
    var trayHint = el("span", {class: "tr-tray-hint"});
    var resetBtn = el("button", {type: "button", class: "tr-reset", text: "Reset to Balanced approach"});
    resetBtn.addEventListener("click", function () {
      ruleId = "ba";
      cfg.measureIdx = 0;
      resetToRule("ba");
      syncRuleSeg();
      syncMeasureSeg();
      syncSliders();
      update();
    });

    var sliderDefs = [
      {key: "rstar", term: "rstar", cls: "tr-t-rstar", label: "Neutral real rate (r*)", min: 0, max: 2.5, step: 0.1,
        fmt: function (v) { return f2(v) + "%"; },
        hint: hasSep
          ? "FOMC SEP median minus 2% (" + f2(defaultRstar) + "% in latest quarter). Drag for fixed."
          : "Unobservable baseline; Taylor used 2%, Fed staff often use 0.5%\u20131%."},
      {key: "aPi", term: "igap", cls: "tr-t-igap", label: "Inflation weight", min: 0, max: 1.5, step: 0.1,
        fmt: function (v) { return f1(v); },
        hint: "Above 0 lifts real rates when inflation runs hot."},
      {key: "piStar", term: "igap", cls: "tr-t-igap", label: "Inflation target (\u03c0*)", min: 1.5, max: 3.5, step: 0.25,
        fmt: function (v) { return f2(v) + "%"; },
        hint: "Higher target lowers the prescribed rate."},
      {key: "aU", term: "ugap", cls: "tr-t-ugap", label: "Slack weight", min: 0, max: 2.5, step: 0.25,
        fmt: function (v) { return f2(v); },
        hint: "2.0 is Balanced approach; 1.0 is Taylor (1993) / First-difference."}
    ];
    var slidersWrap = el("div", {class: "tr-sliders"});
    var sliderMap = {};
    var rstarModeBtns = [];
    var uid = "tr-" + Math.random().toString(36).slice(2, 7);

    sliderDefs.forEach(function (def) {
      var id = uid + "-" + def.key;
      var lbl = el("label", {"for": id, text: def.label});
      var valEl = el("span", {class: "tr-s-val"});
      var top = el("div", {class: "tr-s-top"}, [lbl, valEl]);
      var inp = el("input", {id: id, type: "range", min: String(def.min), max: String(def.max), step: String(def.step), value: String(cfg[def.key])});
      var children = [top, inp];

      if (def.key === "rstar" && hasSep) {
        var modeBar = el("div", {class: "tr-rstar-mode", role: "group", "aria-label": "Neutral real rate source"});
        [["sep", "FOMC SEP"], ["fixed", "Fixed"]].forEach(function (pair) {
          var b = el("button", {type: "button", text: pair[1]});
          b.dataset.mode = pair[0];
          b.addEventListener("click", function () {
            cfg.rstarMode = pair[0];
            if (pair[0] === "sep") cfg.rstar = defaultRstar;
            syncSliders();
            highlightTerm("rstar");
            setTimeout(function () { highlightTerm(null); }, 500);
            update();
          });
          rstarModeBtns.push(b);
          modeBar.appendChild(b);
        });
        children.push(modeBar);
      }

      children.push(el("span", {class: "tr-s-hint", text: def.hint}));
      var field = el("div", {class: "tr-s-field " + def.cls}, children);
      inp.addEventListener("pointerdown", function () { highlightTerm(def.term); });
      inp.addEventListener("focus", function () { highlightTerm(def.term); });
      inp.addEventListener("pointerup", function () { highlightTerm(null); });
      inp.addEventListener("blur", function () { highlightTerm(null); });
      inp.addEventListener("input", function () {
        cfg[def.key] = parseFloat(inp.value);
        if (def.key === "rstar") cfg.rstarMode = "fixed";
        syncSliders();
        highlightTerm(def.term);
        update();
      });
      sliderMap[def.key] = {field: field, inp: inp, valEl: valEl, fmt: def.fmt};
      slidersWrap.appendChild(field);
    });

    function syncSliders() {
      var rule = getRule(ruleId);
      sliderMap.rstar.field.hidden = !rule.hasRstar;
      slidersWrap.classList.toggle("three-up", !rule.hasRstar);
      sliderDefs.forEach(function (def) {
        if (def.key === "rstar") {
          sliderMap.rstar.inp.value = String(cfg.rstarMode === "sep" ? defaultRstar : cfg.rstar);
          sliderMap.rstar.valEl.textContent = cfg.rstarMode === "sep"
            ? "SEP (" + f2(defaultRstar) + "%)"
            : f2(cfg.rstar) + "% fixed";
        } else {
          sliderMap[def.key].inp.value = String(cfg[def.key]);
          sliderMap[def.key].valEl.textContent = def.fmt(cfg[def.key]);
        }
      });
      rstarModeBtns.forEach(function (b) { b.setAttribute("aria-pressed", String(b.dataset.mode === cfg.rstarMode)); });
    }
    syncSliders();

    var verdict = el("p", {class: "tr-verdict", "aria-live": "polite"});
    var tray = el("div", {class: "tr-tray"}, [
      el("div", {class: "tr-tray-top"}, [trayHint, resetBtn]),
      slidersWrap,
      verdict
    ]);
    var chart = el("div", {});
    container.replaceChildren(topControls, blurbEl, eqViz, tray, chart);

    var handle;
    function update() {
      var pressedWin = chart.querySelector(".win-btn[aria-pressed='true'], .window-controls button[aria-pressed='true']");
      if (pressedWin && spec.windows) {
        var matched = spec.windows.find(function (w) { return w.label === pressedWin.textContent; });
        if (matched) activeWindow = matched.id;
      }
      if (handle) handle.destroy();

      var rule = getRule(ruleId);
      var mKey = measures[cfg.measureIdx][0];
      var mLabel = measures[cfg.measureIdx][1];
      var cpiAdj = measures[cfg.measureIdx][2] ? 0.3 : 0;

      var rstarChanged = rule.hasRstar && (cfg.rstarMode !== (hasSep ? "sep" : "fixed") ||
        (cfg.rstarMode === "fixed" && !hasSep && Math.abs(cfg.rstar - defaultRstar) > 1e-9));
      var slidersCustomized = rstarChanged || Math.abs(cfg.aPi - 0.5) > 1e-9 ||
        Math.abs(cfg.piStar - 2.0) > 1e-9 || Math.abs(cfg.aU - rule.aU) > 1e-9;
      var isDefaultState = ruleId === "ba" && cfg.measureIdx === 0 && !slidersCustomized;

      var activeName = slidersCustomized ? "Your approach" : rule.label;
      blurbEl.innerHTML = rule.blurbHtml;
      resetBtn.disabled = isDefaultState;
      trayHint.textContent = slidersCustomized
        ? "Customized from " + rule.label + " \u2014 now showing Your approach"
        : "Adjust any slider to test your own approach";

      var z = 0;
      var data = rows.map(function (row, idx) {
        var pi = Number(row[mKey]) - cpiAdj;
        var rs = (cfg.rstarMode === "sep" && row.rstar_sep != null) ? Number(row.rstar_sep) : cfg.rstar;
        var igap = cfg.aPi * (pi - cfg.piStar);
        var gapVal = Number(row.gap);
        var actualLag1 = row.actual_lag1 != null ? Number(row.actual_lag1) : (idx > 0 ? Number(rows[idx - 1].actual) : Number(row.actual));
        var gapChg4 = row.gap_chg4 != null ? Number(row.gap_chg4) : (idx >= 4 ? gapVal - Number(rows[idx - 4].gap) : 0);

        // Balanced approach (Core PCE, FOMC SEP r*) reference line
        var baPi = Number(row.core_pce);
        var baRs = hasSep ? Number(row.rstar_sep) : 0.5;
        var baseline = Math.max(0.125, baRs + baPi + 0.5 * (baPi - 2.0) + 2.0 * gapVal);

        var ugap = 0, implied = 0, zCur = 0;
        if (ruleId === "fd") {
          ugap = cfg.aU * gapChg4;
          implied = Math.max(0.125, actualLag1 + igap + ugap);
        } else if (ruleId === "bas") {
          ugap = cfg.aU * Math.min(gapVal, 0);
          implied = Math.max(0.125, rs + pi + igap + ugap);
        } else if (ruleId === "adj") {
          ugap = cfg.aU * gapVal;
          var raw = rs + pi + igap + ugap;
          zCur = z;
          implied = Math.max(0.125, raw - z);
          z = raw < 0.125 ? z + (0.125 - raw) : Math.max(0, z - (raw - 0.125));
        } else {
          ugap = cfg.aU * gapVal;
          implied = Math.max(0.125, rs + pi + igap + ugap);
        }
        return {
          date: row.date,
          implied: implied,
          baseline: baseline,
          actual: Number(row.actual),
          actual_lag1: actualLag1,
          rstar: rs,
          pi: pi,
          igap: igap,
          ugap: ugap,
          z: zCur,
          difference: implied - Number(row.actual)
        };
      });

      var now = data[data.length - 1];
      var quarter = 1 + Math.floor((Number(String(now.date).slice(5, 7)) - 1) / 3);
      var qLabel = String(now.date).slice(0, 4) + " Q" + quarter;
      var prevQ = quarter === 1 ? "Q4" : "Q" + (quarter - 1);

      var cols;
      if (ruleId === "fd") {
        cols = [
          {key: "i", cls: "tr-t-i", sym: "i<sub>t</sub>", val: f2(now.implied) + "%", name: "Recommended rate", desc: "Funds rate prescribed for this quarter (floored at 0.125%)."},
          {key: "rstar", op: "=", cls: "tr-t-rstar", sym: "i<sub>t\u22121</sub>", val: f2(now.actual_lag1) + "% (" + prevQ + ")", name: "Prior funds rate", desc: "Actual effective funds rate last quarter. Replaces r* so no neutral-rate estimate is needed."},
          {key: "igap", op: "+", cls: "tr-t-igap", sym: f1(cfg.aPi) + "(\u03c0 \u2212 " + f1(cfg.piStar) + "%)", val: fsigned(now.igap) + " pts", name: "Inflation overshoot", desc: "Raises rates when " + mLabel + " (" + f2(now.pi) + "%) runs above target."},
          {key: "ugap", op: "+", cls: "tr-t-ugap", sym: f1(cfg.aU) + "(\u0394slack<sub>4q</sub>)", val: fsigned(now.ugap) + " pts", name: "4-quarter slack change", desc: "Change in the unemployment gap over the past year. Responds to direction, not level."}
        ];
      } else {
        cols = [
          {key: "i", cls: "tr-t-i", sym: "i<sub>t</sub>", val: f2(now.implied) + "%", name: "Recommended rate", desc: "The federal funds rate the rule prescribes (floored at 0.125%)."},
          {key: "rstar", op: "=", cls: "tr-t-rstar", sym: cfg.rstarMode === "sep" ? "r*<sub>t</sub>" : "r*", val: f2(now.rstar) + (cfg.rstarMode === "sep" ? "% (SEP)" : "% (fixed)"), name: "Neutral real rate", desc: cfg.rstarMode === "sep" ? "Baseline before reacting to shocks. FOMC SEP median minus 2% (since 2012)." : "Baseline before reacting to shocks. Held fixed by the slider below."},
          {key: "pi", op: "+", cls: "tr-t-pi", sym: "\u03c0", val: f2(now.pi) + "% (" + mLabel + ")", name: "Current inflation", desc: "Four-quarter inflation, added one-for-one to turn real into nominal."},
          {key: "igap", op: "+", cls: "tr-t-igap", sym: f1(cfg.aPi) + "(\u03c0 \u2212 " + f1(cfg.piStar) + "%)", val: fsigned(now.igap) + " pts", name: "Inflation overshoot", desc: "Lifts the real rate when prices run above target (the Taylor principle)."},
          {key: "ugap", op: "+", cls: "tr-t-ugap", sym: ruleId === "bas" ? f1(cfg.aU) + " min(u*\u2212u, 0)" : f1(cfg.aU) + "(u* \u2212 u)", val: fsigned(now.ugap) + " pts", name: ruleId === "bas" ? "Employment shortfalls" : "Labor-market slack", desc: ruleId === "bas" ? "Cuts rates when u exceeds u*; ignores tight labor markets." : "Raises rates when jobs are tight and cuts them in downturns."}
        ];
        if (ruleId === "adj") {
          cols.push({key: "z", op: "\u2212", cls: "tr-t-z", sym: "Z<sub>t</sub>", val: f2(now.z) + " pts", name: "ELB shortfall", desc: "Cumulative past quarters where Taylor (1993) was stuck below 0.125% (<i>Z</i><sub>t</sub>)."});
        }
      }
      renderEqCols(cols);

      var diffAct = now.implied - now.actual;
      var diffBa = now.implied - now.baseline;
      var dir = diffAct >= 0 ? "above" : "below";
      var cmp = isDefaultState ? "" : " (" + fsigned(diffBa) + " points vs. Balanced approach)";
      verdict.innerHTML = "<strong>" + qLabel + " (" + activeName + ", " + mLabel + "):</strong> " + f2(now.implied) +
        "%, which is <strong>" + f2(Math.abs(diffAct)) + " points " + dir + "</strong> the actual " +
        f2(now.actual) + "% funds rate" + cmp + ".";

      var series = [];
      if (!isDefaultState) {
        series.push({key: "baseline", label: "Balanced approach", color: CM, dash: "4,3", width: 1.6});
      }
      series.push({key: "implied", label: activeName, color: C1});
      series.push({key: "actual", label: "Effective funds rate", color: C2});

      var sub = activeName + ", " + mLabel + ". Quarterly rates, percent.";
      var exportRows = data.map(function (d) {
        return {date: d.date, implied: d.implied, balanced_baseline: d.baseline, actual: d.actual, difference: d.difference};
      });
      handle = renderChartCore(chart, Object.assign({}, spec, {
        _harmonized: false,
        type: "line",
        data: data,
        csv: d3.csvFormat(exportRows),
        default_window: activeWindow || spec.default_window,
        subtitle: sub,
        y: {decimals: 2, suffix: "%"},
        series: series
      }));
      enhanceBriefingFigure(container, spec);
    }
    update();
    return {redraw: function () { if (handle) handle.redraw(); }, destroy: function () { if (handle) handle.destroy(); }};
  }

  function renderInflationBreadth(container, spec, options) {
    var baskets = spec.baskets || {};
    var basketKeys = Object.keys(baskets);
    if (!basketKeys.length) {
      container.replaceChildren(el("p", { class: "cap warn", role: "status", text: "No data to draw for this chart." }));
      return { redraw: function () {}, destroy: function () {} };
    }
    var state = {
      basket: baskets[spec.default_basket] ? spec.default_basket : basketKeys[0],
      side: spec.default_side === "below" ? "below" : "above",
      weighting: spec.default_weighting === "weighted" ? "weighted" : "unweighted",
      threshold: spec.threshold != null ? Number(spec.threshold) : 3,
      selectedSeries: Array.isArray(spec.default_series) && spec.default_series.length ? spec.default_series.slice() : ["m3"]
    };
    var cache = {};
    var ks = [1, 3, 6, 12];

    function computeRows(b, side, weighting, thresholdPct) {
      var key = [state.basket, side, weighting, thresholdPct].join("|");
      if (cache[key]) return cache[key];
      if (!b.raw) {
        var prefix = (weighting === "weighted" ? "w" : "u") + (side === "below" ? "b" : "a");
        return (cache[key] = (b.data || []).map(function (r) {
          return { date: r.date, m1: r[prefix + "1"], m3: r[prefix + "3"], m6: r[prefix + "6"], m12: r[prefix + "12"] };
        }));
      }
      var raw = b.raw, months = raw.months || [], nM = months.length;
      var wtot = raw.wtot || [], a = raw.a || [], u = raw.u || null, w = raw.w || [];
      var nI = a.length, rule = raw.rule, woff = raw.woff || 0, thr = thresholdPct / 100;
      var weighted = weighting === "weighted", isAbove = side === "above";
      var rows = [];
      for (var pos = 12; pos < nM; pos++) {
        var row = { date: months[pos] + "-01", m1: null, m3: null, m6: null, m12: null };
        for (var ki = 0; ki < ks.length; ki++) {
          var k = ks[ki], bp = pos - k, wp = pos - k + woff;
          if (bp < 0 || wp < 0 || wp >= nM) continue;
          while (wp >= 0 && (wtot[wp] == null || !isFinite(wtot[wp]))) wp--;
          if (wp < 0) continue;
          var baseTot = wtot[wp];
          if (!(baseTot > 0)) continue;
          var sumBase = 0, hitCount = 0, eligCount = 0, hitWeight = 0;
          for (var i = 0; i < nI; i++) {
            var wi = w[i];
            if (!wi) continue;
            var w0 = wi[wp];
            if (!(w0 > 0)) continue;
            var ai = a[i], ui = u ? u[i] : null;
            var num = null, den = null;
            if (rule === "single") {
              if (ai && ai[pos] > 0 && ai[bp] > 0) { num = ai[pos]; den = ai[bp]; }
            } else if (k === 12) {
              if (ui && ui[pos] > 0 && ui[bp] > 0) { num = ui[pos]; den = ui[bp]; }
            } else {
              if (ai && ai[pos] > 0 && ai[bp] > 0) { num = ai[pos]; den = ai[bp]; }
              else if (ui && ui[pos] > 0 && ui[bp] > 0) { num = ui[pos]; den = ui[bp]; }
            }
            if (num == null) continue;
            sumBase += w0;
            eligCount++;
            var rate = Math.pow(num / den, 12 / k) - 1;
            var hit = isAbove ? (rate > thr) : (rate < thr);
            if (hit) { hitCount++; hitWeight += w0; }
          }
          if (eligCount > 0 && sumBase / baseTot >= 0.90) {
            row["m" + k] = Math.round((weighted ? (hitWeight / sumBase) : (hitCount / eligCount)) * 1000) / 10;
          }
        }
        rows.push(row);
      }
      return (cache[key] = rows);
    }

    function segGroup(ariaLabel, items, getVal, setVal) {
      var group = el("div", { class: "view-segmented", role: "group", "aria-label": ariaLabel });
      var btns = items.map(function (it) {
        var b = el("button", { type: "button", text: it[1], "aria-pressed": String(getVal() === it[0]) });
        b.addEventListener("click", function () {
          if (getVal() === it[0]) return;
          setVal(it[0]);
          btns.forEach(function (btn, j) { btn.setAttribute("aria-pressed", String(items[j][0] === getVal())); });
          update();
        });
        group.appendChild(b);
        return b;
      });
      return group;
    }

    var dlId = "breadth-cutoffs-" + Math.random().toString(36).slice(2, 8);
    var datalist = el("datalist", { id: dlId }, [0, 1, 2, 2.5, 3, 4, 5, 6, 8, 10].map(function (v) {
      return el("option", { value: String(v) });
    }));
    var cutoffInput = el("input", {
      type: "number",
      class: "breadth-cutoff-input",
      value: String(state.threshold),
      step: "0.5",
      min: "-20",
      max: "50",
      list: dlId,
      "aria-label": "Inflation cutoff percentage"
    });
    function applyCutoff() {
      var v = parseFloat(cutoffInput.value);
      if (!isFinite(v) || v < -20 || v > 50 || v === state.threshold) return;
      state.threshold = v;
      update();
    }
    cutoffInput.addEventListener("input", applyCutoff);
    cutoffInput.addEventListener("change", function () {
      var v = parseFloat(cutoffInput.value);
      if (!isFinite(v) || v < -20 || v > 50) { cutoffInput.value = String(state.threshold); return; }
      applyCutoff();
    });
    var cutoffWrap = el("div", { class: "breadth-cutoff-group" }, [
      segGroup("Direction relative to cutoff", [["above", "Above"], ["below", "Below"]],
        function () { return state.side; }, function (v) { state.side = v; }),
      el("label", { class: "breadth-cutoff-box" }, [cutoffInput, el("span", { text: "%" }), datalist])
    ]);

    var controlItems = [];
    if (basketKeys.length > 1) {
      controlItems.push(segGroup("Inflation basket", basketKeys.map(function (k) { return [k, baskets[k].label || k.toUpperCase()]; }),
        function () { return state.basket; }, function (v) { state.basket = v; }));
    }
    controlItems.push(cutoffWrap, segGroup("Weighting", [["unweighted", "Unweighted"], ["weighted", "Spending-weighted"]],
      function () { return state.weighting; }, function (v) { state.weighting = v; }));
    var controls = el("div", { class: "rate-controls-row breadth-controls" }, controlItems);
    var chart = el("div", {});
    container.replaceChildren(controls, chart);

    var handle = null;
    function fmtThreshold(v) { return Number.isInteger(v) ? String(v) : String(v); }
    function update() {
      if (handle) handle.destroy();
      var b = baskets[state.basket];
      var thrStr = fmtThreshold(state.threshold);
      var rows = computeRows(b, state.side, state.weighting, state.threshold);
      var subject = state.weighting === "weighted" ? (b.weight_noun || (b.label + " spending weight")) : (b.noun || (b.label + " categories"));
      var weightTag = state.weighting === "weighted" ? "" : ", unweighted";
      var dynTitle = "Share of the price basket rising " + state.side + " " + thrStr + "%";
      var subtitle = "Share of " + subject + " rising " + state.side + " " + thrStr + "% over the past 1, 3, 6, and 12 months (annualized)" + weightTag + ".";
      var caption = b.caption || spec.caption;
      var figEl = container.closest(".briefing-figure");
      var titleEl = figEl && figEl.querySelector("figcaption h3, figcaption h2");
      if (titleEl) titleEl.textContent = dynTitle;
      var subEl = figEl && figEl.querySelector("figcaption .sub");
      if (subEl) subEl.textContent = subtitle;
      var capEl = figEl && figEl.querySelector(".fig-footer .cap, p.cap:not(.warn)");
      if (capEl && caption) capEl.textContent = caption;

      var childSpec = {
        schema: 1,
        id: spec.id + "-" + state.basket + "-" + state.side + "-" + thrStr + "pct-" + state.weighting,
        type: "line",
        title: dynTitle + " (" + b.label + ", " + state.weighting + ")",
        subtitle: subtitle,
        caption: caption,
        interactive_legend: true,
        default_series: state.selectedSeries,
        on_series_change: function (keys) { state.selectedSeries = keys ? keys.slice() : null; },
        show_latest: true,
        y: { suffix: "%", decimals: 0, tip_decimals: 1, domain: [0, 100] },
        windows: b.windows || [{ id: "max", label: "Max", start: null }],
        default_window: b.default_window || "max",
        series: [
          { key: "m1", label: "Past 1M", color: C4 },
          { key: "m3", label: "Past 3M", color: C1 },
          { key: "m6", label: "Past 6M", color: C3 },
          { key: "m12", label: "Past 12M", color: C2 }
        ],
        data: rows,
        csv: d3.csvFormat(rows)
      };
      handle = renderChartCore(chart, childSpec, options || {});
      enhanceBriefingFigure(container, Object.assign({}, spec, { title: dynTitle }));
    }
    update();
    return { redraw: function () { if (handle) handle.redraw(); }, destroy: function () { if (handle) handle.destroy(); } };
  }

  function renderSourceFigure(container, spec) {
    var url = "data:image/png;base64," + spec.image;
    var png = el("a", {href:url, download:spec.id+".png", text:"Download PNG"});
    var bar = el("div", {class:"chart-controls"});
    addDownloads(bar, png, spec);
    var img = el("img", {src:url, alt:spec.title + ". " + spec.subtitle});
    img.style.width = "100%";
    container.replaceChildren(bar, img);
    return {redraw:function () {}, destroy:function () {}};
  }

  var activeFigPopovers = [];
  function closeAllFigPopovers(restoreFocus) {
    activeFigPopovers.slice().forEach(function (entry) {
      if (!entry.root.isConnected) return;
      entry.close(restoreFocus);
    });
    activeFigPopovers = activeFigPopovers.filter(function (entry) { return entry.root.isConnected; });
  }
  if (typeof document !== "undefined") {
    document.addEventListener("click", function (ev) {
      if (!ev.target || !ev.target.closest || !ev.target.closest(".fig-footer-tools")) closeAllFigPopovers(false);
    });
    document.addEventListener("keydown", function (ev) {
      if (ev.key === "Escape") closeAllFigPopovers(true);
    });
  }

  function savedPngTitle(specId) {
    if (!specId || typeof document === "undefined") return "";
    var node = document.getElementById("png-titles");
    if (!node) return "";
    try { return JSON.parse(node.textContent)[specId] || ""; } catch (e) { return ""; }
  }

  // Style 1D export bar (Copy, PNG, Dates / CSV) for briefing figures (applies cleanly to both new and frozen pages).
  function enhanceBriefingFigure(container, spec) {
    if (!container || !container.classList || !container.classList.contains("mount")) return;
    var fig = container.closest(".briefing-figure");
    if (!fig || !fig.closest(".briefing")) return;

    // 1. Ensure a figure title exists inside <figcaption> (frozen pages previously omitted it).
    var fc = fig.querySelector("figcaption");
    if (fc && !fc.querySelector("h2, h3") && spec && spec.title) {
      var h3 = el("h3", { class: "fig-title", text: spec.title });
      fc.insertBefore(h3, fc.firstChild);
    }

    // 2. Wire Style 1D footer actions + Dates / CSV drawer to the native .chart-controls bar.
    var bars = Array.prototype.slice.call(container.querySelectorAll(".chart-controls"))
      .filter(function (n) { return n.tagName !== "LABEL" && !n.classList.contains("chart-primary-controls"); });
    var bar = bars.length ? bars[bars.length - 1] : null;
    if (!bar) return;

    var presets = Array.prototype.slice.call(bar.querySelectorAll("button[data-w]"));
    var yearSel = bar.querySelector("select");
    var liftDd = bar.querySelector(".lift-dd");
    var csvLink = bar.querySelector(".chart-downloads a.csv");
    var pngBtn = bar.querySelector("button.dl") || bar.querySelector("a[download]:not(.csv)");
    if (!presets.length && !yearSel && !liftDd && !csvLink && !pngBtn) return;

    // Clean up any previous tools, drawer, or status (e.g. if views switcher re-rendered).
    var oldTools = fig.querySelector(".fig-footer-tools");
    if (oldTools) oldTools.remove();
    var oldDrawer = fig.querySelector(".fig-drawer");
    if (oldDrawer) oldDrawer.remove();
    var oldStatus = fig.querySelector(".fig-action-status");
    if (oldStatus) oldStatus.remove();

    var footer = fig.querySelector(".fig-footer");
    if (!footer) {
      var caps = Array.prototype.slice.call(fig.children).filter(function (c) {
        return c.tagName === "P" && c.classList.contains("cap") && !c.classList.contains("warn");
      });
      var cap = caps.length ? caps[caps.length - 1] : null;
      footer = el("div", { class: "fig-footer" });
      if (cap) {
        fig.insertBefore(footer, cap);
        footer.appendChild(cap);
      } else {
        fig.appendChild(footer);
      }
    }

    var filterNote = el("span", { class: "fig-filter-note" });
    filterNote.hidden = true;
    var resetLink = el("button", { type: "button", class: "fig-quiet-btn", text: "Reset" });
    resetLink.hidden = true;

    var tools = el("div", { class: "fig-footer-tools" }, [filterNote, resetLink]);
    var actionStatus = el("p", { class: "fig-action-status", role: "status", "aria-live": "polite" });
    var statusTimer = null;
    function setStatus(msg, ms) {
      if (statusTimer) { clearTimeout(statusTimer); statusTimer = null; }
      actionStatus.textContent = msg;
      if (msg && ms) {
        statusTimer = setTimeout(function () { actionStatus.textContent = ""; }, ms);
      }
    }

    // Copy + PNG actions (click once to arm/title, click again or press Enter to run)
    var pngHandler = pngBtn && pngBtn._wqPngHandler;
    if (pngBtn) {
      var actGroup = el("div", { class: "fig-act-group" });
      if (pngHandler) {
        var defaultTitle = (spec && spec.id && savedPngTitle(spec.id)) || (pngHandler.spec && (pngHandler.spec.title || pngHandler.spec.png_title)) || (spec && spec.title) || "";
        var customTitle = defaultTitle;
        var customSubtitle = null;
        var armed = null;

        function getDefaultSubtitle() {
          if (pngBtn && typeof pngBtn._wqActiveSubtitle === "function") return pngBtn._wqActiveSubtitle() || "";
          return (pngHandler.spec && pngHandler.spec.subtitle) || (spec && spec.subtitle) || "";
        }

        var copyBtn = el("button", { type: "button", class: "fig-act-btn", "data-fig-action": "copy", "aria-expanded": "false", text: "Copy" });
        var pngActBtn = el("button", { type: "button", class: "fig-act-btn", "data-fig-action": "png", "aria-expanded": "false", text: "PNG" });
        var vidSpec0 = (pngBtn && typeof pngBtn._wqVideoSpec === "function" && global.MacroDeskVideo) ? pngBtn._wqVideoSpec() : null;
        var vidActBtn = (vidSpec0 && global.MacroDeskVideo.isEligible(vidSpec0))
          ? el("button", { type: "button", class: "fig-act-btn", "data-fig-action": "video", text: "Video" })
          : null;
        actGroup.appendChild(copyBtn);
        actGroup.appendChild(pngActBtn);
        if (vidActBtn) actGroup.appendChild(vidActBtn);

        var titlePop = el("div", { class: "fig-title-pop", role: "dialog", "aria-label": "Confirm or edit chart title and subtitle" });
        titlePop.hidden = true;
        var popPrompt = el("p", { class: "fig-pop-prompt" });
        var titleInputId = "fig-title-" + Math.random().toString(36).slice(2, 9);
        var titleLabel = el("label", { "for": titleInputId, text: "Chart title" });
        var titleReset = el("button", { type: "button", class: "fig-pop-reset", text: "Reset" });
        titleReset.hidden = true;
        var titleInput = el("input", { id: titleInputId, type: "text", class: "fig-pop-input" });
        titleInput.value = customTitle;
        var subInputId = "fig-sub-" + Math.random().toString(36).slice(2, 9);
        var subLabel = el("label", { "for": subInputId, text: "Subtitle" });
        var subReset = el("button", { type: "button", class: "fig-pop-reset", text: "Reset" });
        subReset.hidden = true;
        var subInput = el("input", { id: subInputId, type: "text", class: "fig-pop-input" });
        subInput.value = getDefaultSubtitle();
        var popSubmit = el("button", { type: "submit", class: "fig-pop-submit" });
        var popForm = el("form", {}, [
          popPrompt,
          el("div", { class: "fig-pop-head" }, [titleLabel, titleReset]),
          titleInput,
          el("div", { class: "fig-pop-head fig-pop-sub-head" }, [subLabel, subReset]),
          subInput,
          el("div", { class: "fig-pop-actions" }, [
            el("span", { class: "fig-pop-hint", text: "Press Enter or click again" }),
            popSubmit
          ])
        ]);
        titlePop.appendChild(popForm);

        function syncTitleReset() {
          var cur = titleInput.value.trim() || defaultTitle;
          titleReset.hidden = cur === defaultTitle;
        }
        function syncSubReset() {
          var defSub = getDefaultSubtitle();
          subReset.hidden = subInput.value.trim() === defSub.trim();
        }
        titleInput.addEventListener("input", function () {
          customTitle = titleInput.value;
          syncTitleReset();
        });
        titleReset.addEventListener("click", function () {
          customTitle = defaultTitle;
          titleInput.value = defaultTitle;
          syncTitleReset();
          if (global.matchMedia && global.matchMedia("(pointer: fine)").matches) {
            titleInput.focus();
            titleInput.select();
          }
        });
        subInput.addEventListener("input", function () {
          var defSub = getDefaultSubtitle();
          customSubtitle = subInput.value.trim() === defSub.trim() ? null : subInput.value;
          syncSubReset();
        });
        subReset.addEventListener("click", function () {
          var defSub = getDefaultSubtitle();
          customSubtitle = null;
          subInput.value = defSub;
          syncSubReset();
          if (global.matchMedia && global.matchMedia("(pointer: fine)").matches) {
            subInput.focus();
            subInput.select();
          }
        });

        function closePop(restoreFocus) {
          var prev = armed;
          armed = null;
          titlePop.hidden = true;
          copyBtn.setAttribute("aria-expanded", "false");
          pngActBtn.setAttribute("aria-expanded", "false");
          if (restoreFocus && prev) {
            (prev === "copy" ? copyBtn : pngActBtn).focus();
          }
        }
        activeFigPopovers.push({ root: tools, close: closePop });

        function runExport(mode) {
          var chosen = titleInput.value.trim() || defaultTitle;
          var defSub = getDefaultSubtitle();
          var chosenSub = subInput.value.trim();
          customTitle = chosen;
          customSubtitle = chosenSub === defSub.trim() ? null : chosenSub;
          closePop(false);
          var handler = (pngBtn && pngBtn._wqPngHandler) || pngHandler;
          try {
            var res = handler.run(Object.assign({}, handler.spec, { title: chosen, subtitle: chosenSub, _customSubtitle: chosenSub, _action: mode }));
            Promise.resolve(res).then(function () {
              setStatus(mode === "copy" ? "Copied PNG to clipboard" : "Downloaded PNG", mode === "copy" ? 2500 : 2000);
            }).catch(function (err) {
              if (mode === "copy") {
                var needsHttps = (err && err.code === "CLIPBOARD_UNAVAILABLE") || (global.location && global.location.protocol === "file:");
                setStatus(needsHttps ? "Clipboard copy requires HTTPS; click PNG to download." : "Could not copy PNG; click PNG to download.", 4000);
              } else {
                setStatus("Could not export PNG", 3500);
              }
            });
          } catch (err) {
            setStatus(mode === "copy" ? "Could not copy PNG; click PNG to download." : "Could not export PNG", 4000);
          }
        }

        function arm(mode) {
          if (armed === mode) {
            runExport(mode);
            return;
          }
          closeAllFigPopovers(false);
          armed = mode;
          var btn = mode === "copy" ? copyBtn : pngActBtn;
          popPrompt.textContent = mode === "copy"
            ? "Click Copy again for current text, or edit below:"
            : "Click PNG again for current text, or edit below:";
          popSubmit.textContent = mode === "copy" ? "Copy PNG" : "Download PNG";
          titleInput.value = customTitle || defaultTitle;
          var defSub = getDefaultSubtitle();
          subInput.value = customSubtitle !== null ? customSubtitle : defSub;
          syncTitleReset();
          syncSubReset();
          titlePop.hidden = false;
          btn.setAttribute("aria-expanded", "true");
          if (global.matchMedia && global.matchMedia("(pointer: fine)").matches) {
            titleInput.focus();
            titleInput.select();
          }
        }

        copyBtn.addEventListener("click", function (ev) { ev.stopPropagation(); arm("copy"); });
        pngActBtn.addEventListener("click", function (ev) { ev.stopPropagation(); arm("png"); });
        if (vidActBtn) {
          vidActBtn.addEventListener("click", function (ev) {
            ev.stopPropagation();
            closeAllFigPopovers(false);
            var vspec = pngBtn._wqVideoSpec();
            var defSub = vspec.subtitle || "";
            global.MacroDeskVideo.openVideoDialog(vspec, {
              title: customTitle || defaultTitle,
              subtitle: customSubtitle !== null ? customSubtitle : defSub,
              triggerBtn: vidActBtn,
              onTitleChange: function (t) {
                customTitle = t;
                titleInput.value = t;
                syncTitleReset();
              },
              onSubtitleChange: function (s) {
                var curDef = getDefaultSubtitle();
                customSubtitle = s.trim() === curDef.trim() ? null : s;
                subInput.value = s;
                syncSubReset();
              }
            });
          });
        }
        popForm.addEventListener("submit", function (ev) {
          ev.preventDefault();
          if (armed === "copy" || armed === "png") runExport(armed);
        });
        tools.appendChild(actGroup);
        tools.appendChild(titlePop);
      } else {
        var staticPngBtn = el("button", { type: "button", class: "fig-act-btn", "data-fig-action": "png", text: "PNG" });
        staticPngBtn.addEventListener("click", function () { pngBtn.click(); });
        actGroup.appendChild(staticPngBtn);
        tools.appendChild(actGroup);
      }
    }

    var hasAdjust = Boolean(presets.length || yearSel || liftDd);
    var drawer = null;
    if (hasAdjust) {
      var idleLabel = csvLink ? "Dates / CSV" : "Dates";
      var toggle = el("button", { type: "button", class: "fig-quiet-btn", text: idleLabel, "aria-expanded": "false" });
      tools.appendChild(toggle);

      drawer = el("div", { class: "fig-drawer" });
      drawer.hidden = true;

      toggle.addEventListener("click", function () {
        var open = drawer.hidden;
        drawer.hidden = !open;
        toggle.setAttribute("aria-expanded", String(open));
        toggle.textContent = open ? "Hide options" : idleLabel;
      });

      var leftGroup = el("div", { class: "fig-drawer-group" });
      var defaultBtn = presets.find(function (b) { return b.classList.contains("on"); }) || presets[0] || null;
      var drawerBtns = [];
      var ySel = null;

      function syncFilterState(customLabel) {
        if (customLabel) {
          filterNote.textContent = customLabel;
          filterNote.hidden = false;
          resetLink.hidden = false;
        } else {
          filterNote.hidden = true;
          resetLink.hidden = true;
        }
      }

      if (liftDd) leftGroup.appendChild(liftDd);

      presets.forEach(function (b) {
        var db = el("button", { type: "button", class: "fig-drawer-btn" + (b.classList.contains("on") ? " on" : ""), text: b.textContent });
        db.addEventListener("click", function () {
          b.click();
          drawerBtns.forEach(function (x) { x.classList.remove("on"); });
          db.classList.add("on");
          if (ySel) ySel.value = "";
          syncFilterState(b === defaultBtn ? "" : b.textContent);
        });
        drawerBtns.push(db);
        leftGroup.appendChild(db);
      });

      if (yearSel) {
        ySel = el("select", { class: "fig-drawer-select", "aria-label": yearSel.getAttribute("aria-label") || "Start year" });
        Array.prototype.slice.call(yearSel.options).forEach(function (opt) {
          var o = el("option", { value: opt.value, text: opt.value ? "Since " + opt.value : "Start year…" });
          if (opt.value && yearSel.value === opt.value) o.selected = true;
          ySel.appendChild(o);
        });
        ySel.addEventListener("change", function () {
          yearSel.value = ySel.value;
          yearSel.dispatchEvent(new Event("change", { bubbles: true }));
          drawerBtns.forEach(function (x) { x.classList.remove("on"); });
          if (!ySel.value && defaultBtn) {
            var idx = presets.indexOf(defaultBtn);
            if (idx >= 0) drawerBtns[idx].classList.add("on");
            syncFilterState("");
          } else {
            syncFilterState("Since " + ySel.value);
          }
        });
        leftGroup.appendChild(ySel);
      }

      resetLink.addEventListener("click", function () {
        if (defaultBtn) {
          defaultBtn.click();
          drawerBtns.forEach(function (x, i) { x.classList.toggle("on", presets[i] === defaultBtn); });
        }
        if (ySel) ySel.value = "";
        syncFilterState("");
      });

      var rightGroup = el("div", { class: "fig-drawer-group" });
      if (csvLink) {
        var cBtn = el("button", { type: "button", class: "fig-drawer-dl", text: "Download CSV" });
        cBtn.addEventListener("click", function () { csvLink.click(); });
        rightGroup.appendChild(cBtn);
      }

      if (leftGroup.childNodes.length) drawer.appendChild(leftGroup);
      if (rightGroup.childNodes.length) drawer.appendChild(rightGroup);
    } else if (csvLink) {
      var directCsv = el("button", { type: "button", class: "fig-quiet-btn", text: "CSV" });
      directCsv.addEventListener("click", function () { csvLink.click(); });
      tools.appendChild(directCsv);
    }

    footer.appendChild(tools);
    if (drawer) footer.insertAdjacentElement("afterend", drawer);
    (drawer || footer).insertAdjacentElement("afterend", actionStatus);
    fig.classList.add("has-drawer");
  }

  function renderChart(container, spec, options) {
    var handle = renderChartCore(container, spec, options);
    enhanceBriefingFigure(container, spec);
    return handle;
  }

  function renderNumericLine(container, spec) {
    var y = spec.y || {}, xk = spec.x_key || "x";
    var bar = el("div", { class: "chart-controls" }), dl = el("button", { type: "button", class: "dl", text: "Download PNG" });
    addDownloads(bar, dl, spec);
    var legend = el("div", { class: "chart-legend" }, spec.series.map(function (s) {
      var i = el("i"); i.style.background = s.color; return el("span", {}, [i, document.createTextNode(s.label)]);
    }));
    var fig = el("div", { class: "chart-figure", role: "img", "aria-label": spec.title });
    container.replaceChildren(bar, legend, fig);
    var svg;
    function draw() {
      var width = Math.max(320, Math.min(1000, fig.clientWidth || container.clientWidth || 720));
      var rows = spec.data.map(function (r) {
        var o = Object.assign({}, r), v = null;
        spec.series.forEach(function (s) { if (v == null && o[s.key] != null) v = o[s.key]; });
        o._y = v != null ? v : 0;
        return o;
      });
      var vals = [];
      rows.forEach(function (r) { spec.series.forEach(function (s) { if (r[s.key] != null) vals.push(r[s.key]); }); });
      (spec.ref_lines || []).forEach(function (rl) { vals.push(rl.value); });
      var yDom = y.domain;
      if (!yDom && vals.length) {
        var lo = d3.min(vals), hi = d3.max(vals), pad = (hi - lo) * 0.1 || 0.5;
        yDom = [lo - pad, hi + pad];
      }
      var marks = [];
      (spec.ref_lines || []).forEach(function (rl) {
        marks.push(Plot.ruleY([rl.value], { stroke: rl.color || "#666", strokeWidth: rl.solid ? 1.3 : 1, strokeDasharray: rl.solid ? null : "4 4" }));
      });
      spec.series.forEach(function (s) {
        var pts = rows.filter(function (r) { return r[s.key] != null; });
        marks.push(
          Plot.lineY(pts, { x: xk, y: s.key, stroke: s.color, strokeWidth: 2.3, strokeDasharray: s.dash || null }),
          Plot.dot(pts, { x: xk, y: s.key, fill: s.color, r: 2.4 })
        );
      });
      marks.push(Plot.ruleX(rows, Plot.pointerX({ x: xk, stroke: "#999" })));
      spec.series.forEach(function (s) {
        var pts = rows.filter(function (r) { return r[s.key] != null; });
        marks.push(Plot.dot(pts, Plot.pointerX({ x: xk, y: s.key, fill: s.color, r: 5 })));
      });
      marks.push(Plot.tip(rows, Plot.pointerX({
        x: xk, y: "_y",
        title: function (d) {
          var hdr = spec.x_band_half != null
            ? ("Ages " + (d[xk] - spec.x_band_half) + "–" + (d[xk] + spec.x_band_half))
            : ((spec.x_label || "Value") + " " + d[xk]);
          return [hdr].concat(spec.series.map(function (s) {
            return s.label + ": " + (d[s.key] != null ? fmtValue(d[s.key], y) : "n/a");
          })).join("\n");
        }
      })));
      svg = Plot.plot({
        width: width, height: width < 500 ? 300 : 360, marginLeft: 52, marginRight: 16, marginTop: 14, marginBottom: 42,
        style: { background: "transparent", color: NAVY, fontFamily: FONT, fontSize: "13px", overflow: "visible" },
        x: { label: spec.x_label || null, domain: spec.x_domain, ticks: spec.x_ticks || (width < 500 ? 6 : 10), tickFormat: d3.format("d") },
        y: { label: null, domain: yDom, grid: true, tickFormat: function (v) { return fmtValue(v, Object.assign({}, y, { signed: false })); } },
        marks: marks
      });
      fig.replaceChildren(svg);
    }
    choosePngTitle(dl, spec, function (exportSpec) {
      if (!svg) return;
      var clone = svg.cloneNode(true);
      clone.querySelectorAll('g[aria-label="tip"]').forEach(function (n) { n.remove(); });
      return toPng(exportSpec, clone, spec.id + ".png", container);
    });
    return responsiveChart(draw);
  }

  function renderChartCore(container, spec, options) {
    options = options || {};
    spec = harmonizeSpec(spec);
    if (spec.views) {
      var barEl = el("div", { class: "view-segmented", role: "group", "aria-label": "Choose breakdown" });
      var chart = el("div", {});
      var activeIdx = 0, activeVlIdx = 0;
      var viewBtns = spec.views.map(function (view, idx) {
        var b = el("button", { type: "button", text: view.label, "aria-pressed": String(idx === 0) });
        b.addEventListener("click", function () {
          if (activeIdx === idx) return;
          activeIdx = idx;
          viewBtns.forEach(function (btn, j) { btn.setAttribute("aria-pressed", String(j === idx)); });
          update();
        });
        barEl.appendChild(b);
        return b;
      });
      var topBar = barEl;
      if (spec.vline_sets && spec.vline_sets.length) {
        var vlBar = el("div", { class: "view-segmented", role: "group", "aria-label": "Choose model family" });
        var vlBtns = spec.vline_sets.map(function (vs, idx) {
          var b = el("button", { type: "button", text: vs.label, "aria-pressed": String(idx === 0) });
          b.addEventListener("click", function () {
            if (activeVlIdx === idx) return;
            activeVlIdx = idx;
            vlBtns.forEach(function (btn, j) { btn.setAttribute("aria-pressed", String(j === idx)); });
            update();
          });
          vlBar.appendChild(b);
          return b;
        });
        topBar = el("div", { class: "rate-controls-row breadth-controls chart-primary-controls" }, [barEl, vlBar]);
      }
      container.replaceChildren(topBar, chart);
      var handle;
      function update() {
        if (handle) handle.destroy();
        var view = spec.views[activeIdx];
        var vlSet = spec.vline_sets && spec.vline_sets.length ? spec.vline_sets[activeVlIdx] : null;
        var rows;
        if (view.data !== undefined) {
          rows = view.data;
        } else {
          var keys = view.series.map(function (s) { return s.key; });
          rows = spec.data.map(function (row) {
            var o = { date: row.date }, hasVal = false;
            keys.forEach(function (k) {
              if (row[k] != null) { o[k] = row[k]; hasVal = true; }
              else o[k] = null;
            });
            return hasVal ? o : null;
          }).filter(Boolean);
        }
        var figEl = container.closest(".briefing-figure");
        var subEl = figEl && figEl.querySelector("figcaption .sub");
        var activeSub = (vlSet && view.subtitle && view.subtitle.indexOf("{launches}") >= 0)
          ? view.subtitle.replace("{launches}", vlSet.label)
          : (view.subtitle || spec.subtitle);
        if (subEl && activeSub) subEl.textContent = activeSub;
        var childSpec = Object.assign({}, spec, {
          _harmonized: false,
          views: undefined,
          vline_sets: undefined,
          interactive_legend: view.interactive_legend !== false,
          title: spec.title + " (" + view.label.toLowerCase() + (vlSet ? ", " + vlSet.label : "") + ")",
          y: view.y !== undefined ? view.y : spec.y,
          subtitle: activeSub,
          windows: view.windows || spec.windows,
          default_window: view.default_window || spec.default_window,
          bands: view.bands !== undefined ? view.bands : spec.bands,
          vlines: vlSet ? vlSet.vlines : (view.vlines !== undefined ? view.vlines : spec.vlines),
          ref_lines: view.ref_lines !== undefined ? view.ref_lines : spec.ref_lines,
          mark_dates: view.mark_dates !== undefined ? view.mark_dates : spec.mark_dates,
          annotations: view.annotations !== undefined ? view.annotations : spec.annotations,
          groups: view.groups !== undefined ? view.groups : spec.groups,
          data: rows,
          csv: d3.csvFormat(rows),
          series: view.series !== undefined ? view.series : spec.series
        });
        handle = renderChartCore(chart, childSpec, options);
        enhanceBriefingFigure(container, spec);
      }
      update();
      return { redraw: function () { if (handle) handle.redraw(); }, destroy: function () { if (handle) handle.destroy(); } };
    }
    if (spec.type === "taylor_rule") return renderTaylorRule(container, spec);
    if (spec.type === "inflation_breadth") return renderInflationBreadth(container, spec, options);
    if (spec.type === "source_figure") return renderSourceFigure(container, spec);
    if (spec.type === "wage_price_timing") return renderWagePriceTiming(container, spec);
    if (spec.type === "yield_curve") return renderYieldCurve(container, spec);
    if (spec.type === "rate_waterfall") return renderRateWaterfall(container, spec);
    if (spec.type === "age_profile") return renderAgeProfile(container, spec);
    if (spec.type === "numeric_line") return renderNumericLine(container, spec);
    if (spec.type === "category_bar") return renderCategoryBars(container, spec);
    if (spec.type === "month_lines") return renderMonthLines(container, spec);   // [G3 additive]
    if (spec.type === "scatter") return renderScatter(container, spec);
    if (spec.type === "table") return renderTable(container, spec);
    // Apply the display layout to frozen builds as well as new releases.
    var reasons = spec.id === "jobs-unemployment-reasons";
    if ((reasons || spec.id === "jobs-prime-age") && !spec.facets) {
      var titles = {
        job_leavers: ["Job leavers"],
        not_on_temporary_layoff: ["Job losers not on", "temporary layoff"],
        on_temporary_layoff: ["Job losers on", "temporary layoff"],
        entrants: ["New entrants and", "reentrants"]
      };
      spec = Object.assign({}, spec, {
        facet_columns: reasons ? 2 : undefined,
        facets: spec.series.map(function (series) {
          var lines = reasons && titles[series.key];
          return { label: lines ? lines.join(" ") : series.label, title_lines: lines, series: [series],
            ref_lines: (spec.ref_lines || []).filter(function (line) { return line.color === series.color; }) };
        }),
        legend: reasons ? [] : spec.series
      });
    }
    if (spec.facets) return renderFacets(container, spec);                         // [G3 additive]
    var rows = parseRows(spec);
    var wins = spec.windows || [{ id: "max", label: "Max", start: null }];
    var current = wins.filter(function (w) { return w.id === spec.default_window; })[0] || wins[wins.length - 1];
    var fig = el("div", { class: "chart-figure", role: "img", "aria-label": spec.title });
    var bar = el("div", { class: "chart-controls" });
    var presets = windowPresets(container, wins, current);
    var btns = presets.map(function (w) {
      var b = el("button", { type: "button", text: w.label, "data-w": w.id });
      b.addEventListener("click", function () { current = w; sel.value = ""; draw(); }); bar.appendChild(b); return b; });
    var years = d3.range(d3.min(rows, function (r) { return r.date.getUTCFullYear(); }), d3.max(rows, function (r) { return r.date.getUTCFullYear(); }) + 1);
    var sel = el("select", { "aria-label": "Start year for " + spec.title }, [el("option", { value: "", text: "Select start year" })]
      .concat(years.map(function (y) { return el("option", { value: y, text: String(y) }); })));
    sel.addEventListener("change", function () { if (!sel.value) { if (presets.length) btns[0].click(); return; }
      current = { id: "y" + sel.value, label: "Since " + sel.value, start: sel.value + "-01-01" }; draw(); });
    bar.appendChild(sel);
    var dl = el("button", { type: "button", class: "dl", text: "Download PNG" });
    addDownloads(bar, dl, spec, function () { return windowStart(spec, rows, current); });
    var legendSeries = spec.series.length > 1 || spec.type === "stacked_column" || spec.overlay_lines ?
      spec.series.concat(spec.overlay_lines || []).filter(function (s) { return !(s.opacity != null && s.opacity < 1); }) : [];
    var isInteractiveLegend = spec.interactive_legend !== false && spec.type === "line" && !spec.overlay_lines && legendSeries.length > 1;
    var selectedKeys = isInteractiveLegend && Array.isArray(spec.default_series) && spec.default_series.length ? spec.default_series.slice() : null;   // null = all series shown; otherwise array of selected series keys
    var legendBtns = [];
    var resetLegendBtn = null;
    function syncLegendUI() {
      legendBtns.forEach(function (pair) {
        var isSubset = selectedKeys !== null;
        var on = isSubset && selectedKeys.indexOf(pair.key) >= 0;
        pair.btn.setAttribute("aria-pressed", String(on));
        pair.btn.classList.toggle("focused", on);
        pair.btn.classList.toggle("dim", Boolean(isSubset && !on));
      });
      if (resetLegendBtn) resetLegendBtn.hidden = selectedKeys === null;
    }
    var legendChildren = legendSeries.map(function (s) {
      var i = el("i"); i.style.background = s.color; if (s.mark === "bar") i.style.opacity = "0.35";
      if (isInteractiveLegend) {
        var lb = el("button", { type: "button", title: "Click to select " + s.label + " (click multiple to compare)", "aria-pressed": "false" }, [i, document.createTextNode(s.label)]);
        lb.addEventListener("click", function () {
          if (selectedKeys === null) {
            selectedKeys = [s.key];
          } else if (selectedKeys.indexOf(s.key) >= 0) {
            selectedKeys = selectedKeys.filter(function (k) { return k !== s.key; });
            if (!selectedKeys.length) selectedKeys = null;
          } else {
            selectedKeys = selectedKeys.concat([s.key]);
            if (selectedKeys.length >= legendSeries.length) selectedKeys = null;
          }
          if (typeof spec.on_series_change === "function") spec.on_series_change(selectedKeys);
          syncLegendUI();
          draw();
        });
        legendBtns.push({ key: s.key, btn: lb });
        return lb;
      }
      return el("span", {}, [i, document.createTextNode(s.label)]);
    });
    if (isInteractiveLegend) {
      legendChildren.unshift(el("span", { class: "legend-hint", text: "Click to select:" }));
      resetLegendBtn = el("button", { type: "button", class: "legend-reset", text: "Show all" });
      resetLegendBtn.hidden = true;
      resetLegendBtn.addEventListener("click", function () {
        selectedKeys = null;
        if (typeof spec.on_series_change === "function") spec.on_series_change(selectedKeys);
        syncLegendUI();
        draw();
      });
      legendChildren.push(resetLegendBtn);
      syncLegendUI();
    }
    var legend = el("div", { class: "chart-legend" + (isInteractiveLegend ? " interactive" : "") }, legendChildren);
    container.replaceChildren(bar, legend, fig);
    var svg;
    function resolveActiveSubtitle(filtered) {
      if (!selectedKeys || !filtered || !filtered.length) return spec.subtitle || "";
      if (filtered.length === 1 && filtered[0].subtitle != null) return filtered[0].subtitle;
      if (spec.subset_subtitle != null) return spec.subset_subtitle;
      var sub = spec.subtitle || "";
      if (spec.difference_fill) {
        var lineCount = filtered.filter(function (s) { return s.mark !== "bar"; }).length;
        if (lineCount < 2) sub = sub.replace(/\s*Shading shows[^.]*\.?/, "").trim();
      }
      return sub;
    }
    function activeSpec() {
      if (!selectedKeys) return spec;
      var filtered = spec.series.filter(function (s) { return selectedKeys.indexOf(s.key) >= 0; });
      if (!filtered.length) return spec;
      return Object.assign({}, spec, { series: filtered, subtitle: resolveActiveSubtitle(filtered) });
    }
    function syncFigureSubtitle(exp) {
      var figEl = container.closest && container.closest("figure");
      var subEl = figEl && figEl.querySelector("figcaption .sub");
      if (subEl && exp && exp.subtitle != null && subEl.textContent !== exp.subtitle) {
        subEl.textContent = exp.subtitle;
      }
    }
    function draw() {
      var width = Math.max(320, Math.min(1000, fig.clientWidth || container.clientWidth || 900));
      var exp = activeSpec();
      syncFigureSubtitle(exp);
      svg = buildPlot(exp, rows, windowStart(spec, rows, current), width, { height: container.closest(".briefing") ? 323 : undefined });
      fig.replaceChildren(svg);
      btns.forEach(function (b) { b.classList.toggle("on", b.getAttribute("data-w") === current.id); b.setAttribute("aria-pressed", b.getAttribute("data-w") === current.id); });
      if (current.id.indexOf("y") === 0 && current.id.length === 5) sel.value = current.id.slice(1);
    }
    choosePngTitle(dl, spec, function (exportSpec) {
      var exp = activeSpec();
      var pngName = [spec.id, current.id].concat(selectedKeys || []).join("_") + ".png";
      var sub = exportSpec._customSubtitle !== undefined ? exportSpec._customSubtitle : exp.subtitle;
      return toPng(Object.assign({}, exportSpec, { series: exp.series, subtitle: sub }), svg, pngName, container,
        container.closest(".briefing") ? function (width, height) {
          return buildPlot(exp, rows, windowStart(spec, rows, current), width, {height: height});
        } : null); });
    dl._wqActiveSubtitle = function () {
      return activeSpec().subtitle || "";
    };
    dl._wqVideoSpec = function () {
      var exp = activeSpec();
      var s0 = windowStart(spec, rows, current);
      var filteredRows = rows.filter(function (r) { return r.date >= s0; }).map(function (r) {
        var copy = Object.assign({}, r);
        copy.date = r.date.toISOString().slice(0, 10);
        return copy;
      });
      return {
        type: spec.type || "line",
        id: spec.id,
        title: spec.title,
        subtitle: exp.subtitle,
        caption: spec.caption,
        series: exp.series,
        overlay_lines: spec.overlay_lines,
        y: spec.y,
        ref_lines: withSeriesRefLines(exp).ref_lines,
        bands: spec.bands,
        vlines: spec.vlines,
        mark_dates: spec.mark_dates,
        bridge_dates: spec.bridge_dates,
        bridge_gaps: spec.bridge_gaps,
        annual: spec.annual,
        diverging_colors: spec.diverging_colors,
        data: filteredRows
      };
    };
    return responsiveChart(draw);
  }

  global.JobsChart = { render: renderChart, fmtValue: fmtValue, _bridgeRows: bridgeRows, _dateBreaksGg: dateBreaksGg, _chooseStep: chooseStep, _axisTicks: axisTicks };
})(window);
