/* Generalized browser-side MP4 video export for Working Macro time-series charts.
 * Supports line (including mixed mark:"bar" underlays), column, stacked_column (+ overlay_lines),
 * and grouped_column specs. Lazy-loads vendored Mediabunny (WebCodecs H.264) only on export click. */
(function (global) {
  "use strict";

  var FPS = 30;
  var DEFAULT_DRAW_SEC = 4;
  var DEFAULT_HOLD_SEC = 2;
  var MIN_DRAW_SEC = 1;
  var MAX_DRAW_SEC = 12;
  var MIN_HOLD_SEC = 0;
  var MAX_HOLD_SEC = 12;
  var LATEST_DUR = 0.40;
  var ELIGIBLE_TYPES = { line: 1, column: 1, stacked_column: 1, grouped_column: 1 };
  var MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
  var ROOM = { top: 250, bottom: 560, left: 76, right: 180 };
  var FORMATS = {
    "horizontal": {
      W: 1920, H: 1080, top: 72, bottom: 1080 - 62, left: 100, right: 1920 - 100,
      titleMax: 60, subPx: 30, axisPx: 26, legPx: 26, labelPx: 30, sourcePx: 24, sigPx: 28,
      sourceLines: 1, overlay: false, suffix: "horizontal"
    },
    "vertical-room": {
      W: 1080, H: 1920, top: ROOM.top, bottom: 1920 - ROOM.bottom, left: ROOM.left, right: 1080 - ROOM.right,
      titleMax: 56, subPx: 28, axisPx: 26, legPx: 24, labelPx: 28, sourcePx: 22, sigPx: 26,
      sourceLines: 2, overlay: true, suffix: "vertical"
    },
    "vertical-full": {
      W: 1080, H: 1920, top: 110, bottom: 1920 - 100, left: 76, right: 1080 - 76,
      titleMax: 64, subPx: 30, axisPx: 28, legPx: 26, labelPx: 30, sourcePx: 24, sigPx: 28,
      sourceLines: 2, overlay: true, suffix: "vertical-full"
    }
  };
  var SWATCHES = [
    ["White", "#ffffff"],
    ["Mineral", "#f2f6f6"],
    ["Pale teal", "#e3f0f1"],
    ["Deep teal", "#0f5c66"],
    ["Ink", "#16191d"]
  ];
  var LIGHT_SERIES = ["#0f5c66", "#d55e00", "#e0a81e", "#2f7eb2", "#7c4d8b"];
  var DARK_SERIES = ["#8fd0d6", "#ff9b52", "#f5c94c", "#7fc4f0", "#cfa3e0"];

  function isEligible(spec) {
    if (!spec || spec.video_export === false) return false;
    if (spec.facets || spec.views) return false;
    var t = spec.type || "line";
    return Boolean(ELIGIBLE_TYPES[t] && Array.isArray(spec.series) && spec.series.length > 0 && Array.isArray(spec.data) && spec.data.length > 1);
  }

  function mediabunnyUrl() {
    var scripts = global.document ? global.document.querySelectorAll("script[src]") : [];
    for (var i = 0; i < scripts.length; i++) {
      var s = scripts[i].getAttribute("src") || "";
      if (s.indexOf("d3-7.9.0.min.js") >= 0 || s.indexOf("plot-0.6.16.umd.min.js") >= 0) {
        return new URL("mediabunny.min.mjs", new URL(s, global.document.baseURI)).href;
      }
    }
    for (var j = 0; j < scripts.length; j++) {
      var vs = scripts[j].getAttribute("src") || "";
      if (vs.indexOf("video-export.js") >= 0 && vs.indexOf("/assets/") >= 0) {
        return new URL("../../site/vendor/mediabunny.min.mjs", new URL(vs, global.document.baseURI)).href;
      }
    }
    return new URL("site/vendor/mediabunny.min.mjs", global.document ? global.document.baseURI : "").href;
  }

  // ── Color & contrast helpers ──────────────────────────────────────────
  function normHex(h) {
    var m = /^#?([0-9a-f]{6})$/i.exec(String(h || "").trim());
    return m ? "#" + m[1].toLowerCase() : "#ffffff";
  }
  function hexToRgb(h) {
    h = normHex(h).slice(1);
    return [parseInt(h.slice(0, 2), 16), parseInt(h.slice(2, 4), 16), parseInt(h.slice(4, 6), 16)];
  }
  function rgbToHex(c) {
    return "#" + c.map(function (v) { return Math.max(0, Math.min(255, Math.round(v))).toString(16).padStart(2, "0"); }).join("");
  }
  function lum(hex) {
    var c = hexToRgb(hex).map(function (v) {
      v /= 255;
      return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4);
    });
    return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];
  }
  function contrast(a, b) {
    var la = lum(a), lb = lum(b);
    return (Math.max(la, lb) + 0.05) / (Math.min(la, lb) + 0.05);
  }
  function mix(a, b, t) {
    var A = hexToRgb(a), B = hexToRgb(b);
    return rgbToHex([A[0] + (B[0] - A[0]) * t, A[1] + (B[1] - A[1]) * t, A[2] + (B[2] - A[2]) * t]);
  }
  function parseColorToHex(raw) {
    if (!raw || typeof raw !== "string") return "#0f5c66";
    var s = raw.trim();
    if (/^#[0-9a-f]{6}$/i.test(s)) return s.toLowerCase();
    if (/^#[0-9a-f]{3}$/i.test(s)) return "#" + s[1] + s[1] + s[2] + s[2] + s[3] + s[3];
    if (s.indexOf("rgba(") === 0 || s.indexOf("rgb(") === 0) {
      var nums = s.match(/[\d.]+/g);
      if (nums && nums.length >= 3) return rgbToHex([+nums[0], +nums[1], +nums[2]]);
    }
    return "#0f5c66";
  }

  function ensureContrast(hex, bg, ink, minRatio) {
    if (contrast(hex, bg) >= minRatio) return hex;
    for (var t = 0.1; t <= 1.001; t += 0.1) {
      var cand = mix(hex, ink, t);
      if (contrast(cand, bg) >= minRatio) return cand;
    }
    return ink;
  }

  function paletteFor(bg) {
    bg = normHex(bg);
    var dark = contrast(bg, "#ffffff") > contrast(bg, "#16191d");
    var ink = dark ? "#ffffff" : "#16191d";
    var muted = ink;
    for (var t = 0.62; t >= 0; t -= 0.04) {
      var m = mix(ink, bg, t);
      if (contrast(m, bg) >= 4.5) { muted = m; break; }
    }
    var grid = mix(bg, ink, dark ? 0.22 : 0.15);
    var rule = mix(bg, ink, dark ? 0.34 : 0.24);
    var sig = dark
      ? ensureContrast("#8fd0d6", bg, ink, 3)
      : ensureContrast("#0f5c66", bg, ink, 3);
    var weak = contrast(ink, bg) < 4.8;

    function adaptColor(raw, idx) {
      var base = parseColorToHex(raw);
      if (raw && typeof raw === "string" && raw.indexOf("rgba(") === 0) {
        return dark ? "#8fa4b0" : "#8b95a0";
      }
      var lower = base.toLowerCase();
      if (lower === "#8b95a0" || lower === "#caccd4") {
        return ensureContrast(dark ? "#a8b4be" : "#8b95a0", bg, ink, 2.2);
      }
      var slot = LIGHT_SERIES.indexOf(lower);
      if (dark) {
        var cand = slot >= 0 ? DARK_SERIES[slot] : DARK_SERIES[idx % DARK_SERIES.length];
        if (slot < 0 && contrast(base, bg) >= 3.2) cand = base;
        return ensureContrast(cand, bg, ink, 3);
      }
      return ensureContrast(base, bg, ink, 3);
    }

    return { bg: bg, dark: dark, ink: ink, muted: muted, grid: grid, rule: rule, sig: sig, weak: weak, adaptColor: adaptColor };
  }

  // ── Formatting & text helpers ─────────────────────────────────────────
  function fmtVal(v, y) {
    if (v == null || isNaN(v)) return "";
    if (global.JobsChart && typeof global.JobsChart.fmtValue === "function") {
      return global.JobsChart.fmtValue(v, y);
    }
    y = y || {};
    var d = y.decimals == null ? 1 : y.decimals;
    var s = Math.abs(v).toLocaleString("en-US", { minimumFractionDigits: d, maximumFractionDigits: d });
    var isZero = Number(s.replace(/,/g, "")) === 0;
    var sign = isZero ? "" : (v < 0 ? "−" : (y.signed && v > 0 ? "+" : ""));
    return sign + (y.prefix || "") + s + (y.suffix || "");
  }

  function tickFmtSpec(spec, y) {
    var dedupeK = y && y.suffix === "k" && /\bthousands\b/i.test(spec.subtitle || "");
    return Object.assign({}, y || {}, {
      signed: false,
      suffix: dedupeK ? "" : (y && y.suffix) || "",
      decimals: (y && y.tick_decimals != null) ? y.tick_decimals : (y && y.decimals)
    });
  }

  function fmtDateShort(iso, annual, quarterly) {
    if (!iso) return "";
    if (annual) return String(iso).slice(0, 4);
    var m = +String(iso).slice(5, 7);
    if (quarterly) {
      var q = Math.floor((m - 1) / 3) + 1;
      return "Q" + q + " ’" + String(iso).slice(2, 4);
    }
    return (MONTHS[m - 1] || "") + " ’" + String(iso).slice(2, 4);
  }

  function wrap(ctx, text, maxW) {
    var words = String(text || "").trim().split(/\s+/).filter(Boolean);
    var lines = [], cur = "";
    words.forEach(function (wd) {
      var test = cur ? cur + " " + wd : wd;
      if (ctx.measureText(test).width <= maxW || !cur) cur = test;
      else { lines.push(cur); cur = wd; }
    });
    if (cur) lines.push(cur);
    return lines;
  }

  function fitTitle(ctx, text, maxW, maxPx, minPx) {
    for (var px = maxPx; px >= minPx; px -= 2) {
      ctx.font = "600 " + px + "px Newsreader, Georgia, serif";
      var lines = wrap(ctx, text, maxW);
      if (lines.length <= 2 && lines.every(function (l) { return ctx.measureText(l).width <= maxW; })) {
        return { px: px, lines: lines };
      }
    }
    ctx.font = "600 " + minPx + "px Newsreader, Georgia, serif";
    return { px: minPx, lines: wrap(ctx, text, maxW).slice(0, 2) };
  }

  function clamp01(v) { return Math.max(0, Math.min(1, v)); }
  function easeOut(t) { return 1 - Math.pow(1 - clamp01(t), 3); }

  function clampInt(raw, min, max, fallback) {
    if (raw === "" || raw === null || raw === undefined || typeof raw === "boolean") return fallback;
    var n = Number(raw);
    if (!isFinite(n)) return fallback;
    return Math.max(min, Math.min(max, Math.round(n)));
  }

  function resolveTiming(opts) {
    opts = opts || {};
    var drawSec, holdSec, total;
    if (opts.drawDuration != null || opts.holdDuration != null) {
      drawSec = clampInt(opts.drawDuration, MIN_DRAW_SEC, MAX_DRAW_SEC, DEFAULT_DRAW_SEC);
      holdSec = clampInt(opts.holdDuration, MIN_HOLD_SEC, MAX_HOLD_SEC, DEFAULT_HOLD_SEC);
      total = drawSec + holdSec;
    } else if (opts.duration != null) {
      total = Math.max(MIN_DRAW_SEC, Number(opts.duration) || (DEFAULT_DRAW_SEC + DEFAULT_HOLD_SEC));
      drawSec = Math.max(MIN_DRAW_SEC, total - 1.95);
      holdSec = Math.max(0, total - drawSec);
    } else {
      drawSec = DEFAULT_DRAW_SEC;
      holdSec = DEFAULT_HOLD_SEC;
      total = DEFAULT_DRAW_SEC + DEFAULT_HOLD_SEC;
    }
    var drawStart = Math.min(0.35, drawSec * 0.15);
    var lastFrameT = Math.max(drawStart + 0.5, total - 1 / FPS);
    var drawEnd = Math.min(drawSec, lastFrameT);
    var latestEnd = Math.min(lastFrameT, drawEnd + LATEST_DUR);
    var latestIn = Math.max(drawStart, latestEnd - LATEST_DUR);
    var staticAfter = Math.max(drawEnd, latestEnd);
    return {
      drawSec: drawSec,
      holdSec: holdSec,
      total: total,
      drawStart: drawStart,
      drawEnd: drawEnd,
      latestIn: latestIn,
      latestDur: LATEST_DUR,
      staticAfter: staticAfter
    };
  }

  function niceTicks(lo, hi, count) {
    if (global.d3 && typeof global.d3.ticks === "function") {
      var ts = global.d3.ticks(lo, hi, count || 5);
      if (ts.length >= 2) return ts;
    }
    var step = (hi - lo) / Math.max(1, (count || 5) - 1) || 1;
    var out = [];
    for (var v = lo; v <= hi + step * 0.01; v += step) out.push(v);
    return out;
  }

  // ── Spec normalization & scales ───────────────────────────────────────
  function prepareChart(spec) {
    var type = spec.type || "line";
    var y = spec.y || {};
    var series = (spec.series || []).slice();
    var overlays = (spec.overlay_lines || []).slice();
    var rows = (spec.data || []).map(function (r) { return Object.assign({}, r); });
    var bridgeSet = {};
    if (spec.bridge_gaps !== false && Array.isArray(spec.bridge_dates)) {
      spec.bridge_dates.forEach(function (d) { bridgeSet[d] = 1; });
    }

    var allSer = series.concat(overlays);
    var lo = Infinity, hi = -Infinity;

    if (y.domain && y.domain.length === 2) {
      lo = +y.domain[0];
      hi = +y.domain[1];
    } else if (type === "stacked_column") {
      lo = 0; hi = 0;
      rows.forEach(function (r) {
        var pos = 0, neg = 0;
        series.forEach(function (s) {
          var v = r[s.key];
          if (v == null || isNaN(v)) return;
          if (v >= 0) pos += +v; else neg += +v;
        });
        hi = Math.max(hi, pos);
        lo = Math.min(lo, neg);
        overlays.forEach(function (s) {
          var v = r[s.key];
          if (v != null && !isNaN(v)) { hi = Math.max(hi, +v); lo = Math.min(lo, +v); }
        });
      });
    } else {
      rows.forEach(function (r) {
        allSer.forEach(function (s) {
          var v = r[s.key];
          if (v != null && !isNaN(v)) { lo = Math.min(lo, +v); hi = Math.max(hi, +v); }
        });
      });
      if (type === "column" || type === "grouped_column" || y.zero) {
        lo = Math.min(0, lo);
        hi = Math.max(0, hi);
      }
      if (type === "grouped_column") {
        if (lo < 0) lo *= 1.12;
        if (hi > 0) hi *= 1.12;
      }
    }

    (spec.ref_lines || []).forEach(function (rl) {
      if (rl && rl.value != null && !y.domain) {
        lo = Math.min(lo, +rl.value);
        hi = Math.max(hi, +rl.value);
      }
    });

    if (!isFinite(lo) || !isFinite(hi)) { lo = 0; hi = 1; }
    if (lo === hi) { lo -= 0.5; hi += 0.5; }
    if (!y.domain) {
      var pad = (hi - lo) * 0.08;
      if (!(type === "column" || type === "grouped_column" || type === "stacked_column" || y.zero) || lo < 0) lo -= pad;
      hi += pad;
    }

    var yTicks = niceTicks(lo, hi, y.ticks || 5);
    if (!y.domain && yTicks.length >= 2) {
      lo = Math.min(lo, yTicks[0]);
      hi = Math.max(hi, yTicks[yTicks.length - 1]);
    }

    // Reserve right-side space for endpoint value labels on clean line charts (<= 4 non-bar lines)
    var lineSer = (type === "line" ? series.filter(function (s) { return s.mark !== "bar"; }) : []).concat(overlays);
    var showEndLabels = lineSer.length > 0 && lineSer.length <= 4;

    return {
      type: type, y: y, series: series, overlays: overlays, allSer: allSer,
      rows: rows, bridgeSet: bridgeSet, yLo: lo, yHi: hi, yTicks: yTicks,
      lineSer: lineSer, showEndLabels: showEndLabels
    };
  }

  // ── Pure frame renderer: preview and MP4 export both call this ─────────
  function drawFrame(ctx, t, opts, prep, spec) {
    var F = FORMATS[opts.format] || FORMATS.horizontal;
    var P = opts.palette;
    var timing = resolveTiming(opts);
    var DRAW_START = timing.drawStart;
    var DRAW_END = timing.drawEnd;
    var LATEST_IN = timing.latestIn;
    var LATEST_DUR = timing.latestDur;

    var W = F.W, H = F.H;
    ctx.save();
    ctx.fillStyle = P.bg;
    ctx.fillRect(0, 0, W, H);
    ctx.textBaseline = "alphabetic";

    var maxW = F.right - F.left;

    // 1. Title & subtitle
    var fit = fitTitle(ctx, opts.title || spec.title || " ", maxW, F.titleMax, 38);
    ctx.fillStyle = P.ink;
    ctx.textAlign = "left";
    ctx.font = "600 " + fit.px + "px Newsreader, Georgia, serif";
    var y = F.top + fit.px * 0.88;
    fit.lines.forEach(function (ln, idx) {
      ctx.fillText(ln, F.left, y + idx * fit.px * 1.14);
    });
    y += (fit.lines.length - 1) * fit.px * 1.14;

    var subText = (opts.subtitle !== undefined ? opts.subtitle : (spec.subtitle || "")).trim();
    if (subText) {
      ctx.font = "400 " + F.subPx + "px Jost, Arial, sans-serif";
      ctx.fillStyle = P.muted;
      var subLines = wrap(ctx, subText, maxW).slice(0, 2);
      y += F.subPx + 14;
      subLines.forEach(function (ln, idx) {
        ctx.fillText(ln, F.left, y + idx * (F.subPx * 1.24));
      });
      y += (subLines.length - 1) * (F.subPx * 1.24);
    }

    // 2. Legend (when multi-series, stacked, or overlay lines exist)
    var legItems = prep.allSer.filter(function (s) { return !(s.opacity != null && s.opacity < 1); });
    if (legItems.length > 1 || prep.type === "stacked_column" || prep.overlays.length) {
      y += 38;
      ctx.font = "500 " + F.legPx + "px Jost, Arial, sans-serif";
      var lx = F.left;
      legItems.forEach(function (s, idx) {
        var col = P.adaptColor(s.color, idx);
        var label = s.label || s.key;
        var itemW = 28 + ctx.measureText(label).width + 28;
        if (lx + itemW > F.right && lx > F.left) {
          lx = F.left;
          y += F.legPx + 14;
        }
        ctx.save();
        if (s.mark === "bar") {
          ctx.fillStyle = col;
          ctx.globalAlpha = 0.4;
          ctx.fillRect(lx, y - 15, 18, 13);
        } else if (s.dash) {
          ctx.strokeStyle = col;
          ctx.lineWidth = 4;
          ctx.setLineDash([7, 5]);
          ctx.beginPath();
          ctx.moveTo(lx, y - 8);
          ctx.lineTo(lx + 20, y - 8);
          ctx.stroke();
        } else {
          ctx.fillStyle = col;
          ctx.fillRect(lx, y - 11, 18, 6);
        }
        ctx.restore();
        ctx.fillStyle = P.ink;
        ctx.fillText(label, lx + 26, y);
        lx += itemW;
      });
    }

    // 3. Footer height reservation
    var capRaw = (global.MacroDeskPng && global.MacroDeskPng.stripAttribution)
      ? global.MacroDeskPng.stripAttribution(spec.caption || "")
      : (spec.caption || "").replace(/(?:^|\s+)(?:Calculations by\s+)?Mike Konczal\.?\s*$/i, "").trim();
    ctx.font = "600 " + F.sigPx + "px Newsreader, Georgia, serif";
    var sigW = opts.credit ? ctx.measureText("Mike Konczal").width + 32 : 0;
    ctx.font = "400 " + F.sourcePx + "px Jost, Arial, sans-serif";
    var capLines = wrap(ctx, capRaw, Math.max(260, maxW - sigW)).slice(0, F.sourceLines === 2 ? 2 : 2);
    var footH = 26 + Math.max(1, capLines.length) * (F.sourcePx * 1.28);

    // 4. Plot box & axes
    var plotTop = y + 36;
    var xAxisH = 54;
    var plotBottom = F.bottom - footH - xAxisH;

    var tyFmt = tickFmtSpec(spec, prep.y);
    ctx.font = "500 " + F.axisPx + "px Jost, Arial, sans-serif";
    var maxYLabW = 0;
    prep.yTicks.forEach(function (v) {
      var w = ctx.measureText(fmtVal(v, tyFmt)).width;
      if (w > maxYLabW) maxYLabW = w;
    });

    var endLabelReserve = 0;
    if (prep.showEndLabels) {
      ctx.font = "600 " + F.labelPx + "px Jost, Arial, sans-serif";
      prep.lineSer.forEach(function (s) {
        for (var i = prep.rows.length - 1; i >= 0; i--) {
          var v = prep.rows[i][s.key];
          if (v != null && !isNaN(v)) {
            endLabelReserve = Math.max(endLabelReserve, ctx.measureText(fmtVal(v, prep.y)).width + 26);
            break;
          }
        }
      });
    }

    var plotLeft = F.left + maxYLabW + 18;
    var plotRight = F.right - Math.max(14, endLabelReserve);
    var plotW = Math.max(120, plotRight - plotLeft);
    var plotH = Math.max(120, plotBottom - plotTop);

    var n = prep.rows.length;
    var isBarChart = prep.type === "column" || prep.type === "stacked_column" || prep.type === "grouped_column";
    var slotW = n > 0 ? plotW / n : plotW;
    var xAt = function (i) {
      if (isBarChart) return plotLeft + (i + 0.5) * slotW;
      return n > 1 ? plotLeft + (i / (n - 1)) * plotW : plotLeft + plotW / 2;
    };
    var yAt = function (v) {
      return plotBottom - ((v - prep.yLo) / (prep.yHi - prep.yLo)) * plotH;
    };

    // 5. Shaded bands
    if (n > 0 && prep.type === "line" && Array.isArray(spec.bands)) {
      var firstD = prep.rows[0].date, lastD = prep.rows[n - 1].date;
      spec.bands.forEach(function (b) {
        if (!b || !b.start) return;
        var bStart = b.start, bEnd = b.end || lastD;
        if (bEnd < firstD || bStart > lastD) return;
        var i0 = 0, i1 = n - 1;
        for (var i = 0; i < n; i++) { if (prep.rows[i].date >= bStart) { i0 = i; break; } }
        for (var j = n - 1; j >= 0; j--) { if (prep.rows[j].date <= bEnd) { i1 = j; break; } }
        var bx1 = xAt(i0), bx2 = xAt(i1);
        ctx.fillStyle = P.dark ? "rgba(255,255,255,0.08)" : "rgba(22,25,29,0.06)";
        ctx.fillRect(bx1, plotTop, Math.max(2, bx2 - bx1), plotH);
      });
    }

    // 6. Y gridlines, zero baseline, and Y tick labels
    ctx.font = "500 " + F.axisPx + "px Jost, Arial, sans-serif";
    ctx.textAlign = "right";
    prep.yTicks.forEach(function (v) {
      var gy = yAt(v);
      if (gy < plotTop - 4 || gy > plotBottom + 4) return;
      var isZero = Math.abs(v) < 1e-9;
      ctx.fillStyle = isZero ? P.ink : P.grid;
      ctx.fillRect(plotLeft, gy - (isZero ? 1.5 : 1), plotW, isZero ? 3 : 2);
      ctx.fillStyle = P.muted;
      ctx.fillText(fmtVal(v, tyFmt), plotLeft - 14, gy + F.axisPx * 0.34);
    });
    if (prep.yLo < 0 && prep.yHi > 0 && !prep.yTicks.some(function (v) { return Math.abs(v) < 1e-9; })) {
      var zy = yAt(0);
      ctx.fillStyle = P.ink;
      ctx.fillRect(plotLeft, zy - 1.5, plotW, 3);
    }

    // 7. Horizontal ref_lines & vertical vlines
    (spec.ref_lines || []).forEach(function (rl) {
      if (!rl || rl.value == null) return;
      var ry = yAt(rl.value);
      if (ry < plotTop || ry > plotBottom) return;
      ctx.save();
      ctx.strokeStyle = rl.solid ? P.ink : P.muted;
      ctx.lineWidth = rl.solid ? 2.5 : 2;
      if (!rl.solid) ctx.setLineDash([6, 6]);
      ctx.beginPath();
      ctx.moveTo(plotLeft, ry);
      ctx.lineTo(plotRight, ry);
      ctx.stroke();
      ctx.restore();
      if (rl.label) {
        ctx.font = "600 " + Math.max(18, F.axisPx - 4) + "px Jost, Arial, sans-serif";
        ctx.fillStyle = P.muted;
        var atStart = rl.label_at === "start";
        ctx.textAlign = atStart ? "left" : "right";
        var nearBottom = (ry - plotBottom) > -36;
        ctx.fillText(rl.label, atStart ? plotLeft + 8 : plotRight - 6, nearBottom ? ry - 10 : ry + 24);
      }
    });

    (spec.vlines || []).forEach(function (vl) {
      if (!vl || !vl.date) return;
      var idx = -1;
      for (var i = 0; i < n; i++) {
        if (prep.rows[i].date >= vl.date) { idx = i; break; }
      }
      if (idx < 0) return;
      var vx = xAt(idx);
      ctx.save();
      ctx.strokeStyle = P.adaptColor(vl.color || "#d55e00", 1);
      ctx.lineWidth = 2;
      ctx.setLineDash([4, 6]);
      ctx.beginPath();
      ctx.moveTo(vx, plotTop);
      ctx.lineTo(vx, plotBottom);
      ctx.stroke();
      ctx.restore();
      if (vl.label) {
        ctx.font = "600 " + Math.max(18, F.axisPx - 4) + "px Jost, Arial, sans-serif";
        ctx.fillStyle = P.adaptColor(vl.color || "#d55e00", 1);
        ctx.textAlign = vx > plotRight - 140 ? "right" : "left";
        ctx.fillText(vl.label, vx + (vx > plotRight - 140 ? -8 : 8), plotTop + 22);
      }
    });

    // 8. Bottom X-axis ticks & labels
    var xRuleY = plotBottom;
    ctx.fillStyle = P.rule;
    ctx.fillRect(plotLeft, xRuleY - 1, plotW, 2);

    ctx.font = "500 " + F.axisPx + "px Jost, Arial, sans-serif";
    ctx.textAlign = "center";
    var minTickGap = (spec.annual ? 95 : 130);
    var maxLabels = Math.max(2, Math.floor(plotW / minTickGap));
    var tickStep = Math.max(1, Math.ceil(n / maxLabels));
    var tickIndices = [];
    for (var ti = n - 1; ti >= 0; ti -= tickStep) tickIndices.push(ti);
    tickIndices.reverse();
    tickIndices.forEach(function (idx) {
      var tx = xAt(idx);
      ctx.fillStyle = P.ink;
      ctx.fillRect(tx - 1, xRuleY, 2, 10);
      ctx.fillStyle = P.muted;
      ctx.fillText(fmtDateShort(prep.rows[idx].date, spec.annual, spec.quarterly), tx, xRuleY + 14 + F.axisPx * 0.85);
    });

    // 9. Animated plot data
    var prog = clamp01((t - DRAW_START) / (DRAW_END - DRAW_START));
    var pos = prog * Math.max(0, n - 1);
    var yZero = Math.max(plotTop, Math.min(plotBottom, yAt(0)));

    if (prep.type === "column" || prep.type === "stacked_column") {
      var bw = Math.max(3, slotW * 0.76);
      for (var ci = 0; ci < n; ci++) {
        var barProg = prog >= 1 ? 1 : easeOut(clamp01((pos - ci + 0.85) / 1.1));
        if (barProg <= 0) continue;
        var cx = xAt(ci) - bw / 2;
        var posAcc = 0, negAcc = 0;
        prep.series.forEach(function (s, sIdx) {
          var rawV = prep.rows[ci][s.key];
          if (rawV == null || isNaN(rawV)) return;
          var v = +rawV * barProg;
          var col = P.adaptColor(s.color, sIdx);
          if (prep.type === "column" && spec.diverging_colors && rawV < 0) {
            col = P.adaptColor(spec.diverging_colors[1], 1);
          }
          var y0, y1;
          if (v >= 0) {
            y0 = yAt(posAcc);
            posAcc += v;
            y1 = yAt(posAcc);
          } else {
            y0 = yAt(negAcc);
            negAcc += v;
            y1 = yAt(negAcc);
          }
          var topY = Math.min(y0, y1);
          var barH = Math.max(1, Math.abs(y0 - y1));
          ctx.fillStyle = col;
          ctx.fillRect(cx, topY, bw, barH);
        });
      }
    } else if (prep.type === "grouped_column") {
      var kSer = prep.series.length;
      var groupW = slotW * 0.80;
      var subW = Math.max(3, (groupW - (kSer - 1) * 3) / kSer);
      for (var gi = 0; gi < n; gi++) {
        var gProg = prog >= 1 ? 1 : easeOut(clamp01((pos - gi + 0.85) / 1.1));
        if (gProg <= 0) continue;
        var gx0 = xAt(gi) - groupW / 2;
        prep.series.forEach(function (s, sIdx) {
          var rawV = prep.rows[gi][s.key];
          if (rawV == null || isNaN(rawV)) return;
          var v = +rawV * gProg;
          var gy = yAt(v);
          ctx.fillStyle = P.adaptColor(s.color, sIdx);
          ctx.fillRect(gx0 + sIdx * (subW + 3), Math.min(gy, yZero), subW, Math.max(1, Math.abs(yZero - gy)));
        });
      }
    } else {
      // "line" (with optional mark:"bar" series underneath)
      var ubw = Math.max(3, (n > 1 ? plotW / n : plotW) * 0.62);
      prep.series.forEach(function (s, sIdx) {
        if (s.mark !== "bar") return;
        var col = P.adaptColor(s.color, sIdx);
        ctx.save();
        ctx.fillStyle = col;
        ctx.globalAlpha = 0.28;
        for (var bi = 0; bi < n; bi++) {
          var bProg = prog >= 1 ? 1 : easeOut(clamp01((pos - bi + 0.85) / 1.1));
          if (bProg <= 0) continue;
          var rv = prep.rows[bi][s.key];
          if (rv == null || isNaN(rv)) continue;
          var by = yAt(+rv * bProg);
          ctx.fillRect(xAt(bi) - ubw / 2, Math.min(by, yZero), ubw, Math.max(1, Math.abs(yZero - by)));
        }
        ctx.restore();
      });
    }

    // Draw line series (for "line" charts AND "overlay_lines" on stacked columns)
    var linesToDraw = (prep.type === "line" ? prep.series.filter(function (s) { return s.mark !== "bar"; }) : []).concat(prep.overlays);
    var lineW = Math.max(4, Math.min(8, Math.round(W / 240)));

    linesToDraw.forEach(function (s, sIdx) {
      var col = P.adaptColor(s.color, prep.series.indexOf(s) >= 0 ? prep.series.indexOf(s) : sIdx);
      // Build continuous runs respecting bridge_dates vs null breaks
      var pts = [];
      for (var i = 0; i < n; i++) {
        var v = prep.rows[i][s.key];
        if ((v == null || isNaN(v)) && prep.bridgeSet[prep.rows[i].date]) continue;
        pts.push({ idx: i, val: (v == null || isNaN(v)) ? null : +v });
      }
      var runs = [], run = [];
      for (var p = 0; p < pts.length; p++) {
        var pt = pts[p];
        if (pt.val == null) {
          if (run.length) runs.push(run);
          run = [];
          continue;
        }
        if (pt.idx <= pos) {
          run.push([xAt(pt.idx), yAt(pt.val)]);
        } else {
          var prev = p > 0 ? pts[p - 1] : null;
          if (prev && prev.val != null && prev.idx <= pos && pos < pt.idx) {
            var frac = (pos - prev.idx) / Math.max(1e-6, pt.idx - prev.idx);
            run.push([
              xAt(prev.idx) + (xAt(pt.idx) - xAt(prev.idx)) * frac,
              yAt(prev.val + (pt.val - prev.val) * frac)
            ]);
          }
          break;
        }
      }
      if (run.length) runs.push(run);

      var strokeRuns = function (strokeCol, width, dash) {
        ctx.save();
        ctx.strokeStyle = strokeCol;
        ctx.lineWidth = width;
        ctx.lineJoin = "round";
        ctx.lineCap = "round";
        if (dash) {
          ctx.setLineDash(String(dash).split(/[\s,]+/).map(function (d) { return Number(d) * 2.5 || 8; }));
        }
        runs.forEach(function (r) {
          if (r.length < 2) return;
          ctx.beginPath();
          r.forEach(function (xy, k) { if (k) ctx.lineTo(xy[0], xy[1]); else ctx.moveTo(xy[0], xy[1]); });
          ctx.stroke();
        });
        ctx.restore();
      };

      if (!s.dash) strokeRuns(P.bg, lineW + 6, null);
      strokeRuns(col, lineW, s.dash);

      var tip = runs.length ? runs[runs.length - 1][runs[runs.length - 1].length - 1] : null;
      if (tip && prog > 0 && prog < 1) {
        ctx.fillStyle = col;
        ctx.beginPath();
        ctx.arc(tip[0], tip[1], lineW + 2, 0, Math.PI * 2);
        ctx.fill();
      }
    });

    // 10. Endpoint rings & collision-avoided labels after draw finishes
    var lastA = clamp01((t - LATEST_IN) / LATEST_DUR);
    if (lastA > 0 && prep.showEndLabels) {
      var e = easeOut(lastA);
      var ends = [];
      linesToDraw.forEach(function (s, sIdx) {
        for (var i = n - 1; i >= 0; i--) {
          var v = prep.rows[i][s.key];
          if (v != null && !isNaN(v)) {
            ends.push({
              s: s,
              col: P.adaptColor(s.color, prep.series.indexOf(s) >= 0 ? prep.series.indexOf(s) : sIdx),
              x: xAt(i),
              y: yAt(+v),
              val: +v
            });
            break;
          }
        }
      });
      ends.sort(function (a, b) { return a.y - b.y; });
      var minGap = F.labelPx + 8;
      for (var k = 1; k < ends.length; k++) {
        if (ends[k].y - ends[k - 1].y < minGap) {
          ends[k].y = ends[k - 1].y + minGap;
        }
      }
      if (ends.length && ends[ends.length - 1].y > plotBottom - 4) {
        var shift = ends[ends.length - 1].y - (plotBottom - 4);
        ends.forEach(function (item) { item.y -= shift; });
      }

      ctx.save();
      ctx.globalAlpha = e;
      ctx.font = "600 " + F.labelPx + "px Jost, Arial, sans-serif";
      ctx.textAlign = "left";
      ends.forEach(function (item) {
        var trueY = yAt(item.val);
        ctx.fillStyle = P.bg;
        ctx.beginPath(); ctx.arc(item.x, trueY, lineW + 5, 0, Math.PI * 2); ctx.fill();
        ctx.fillStyle = item.col;
        ctx.beginPath(); ctx.arc(item.x, trueY, lineW + 1.5, 0, Math.PI * 2); ctx.fill();
        ctx.fillStyle = item.col;
        ctx.fillText(fmtVal(item.val, prep.y), item.x + 14, item.y + F.labelPx * 0.34);
      });
      ctx.restore();
    }

    // 11. Footer rule, caption, and optional Mike Konczal signature
    var footRuleY = F.bottom - footH + 10;
    ctx.fillStyle = P.rule;
    ctx.fillRect(F.left, footRuleY, maxW, 1.5);

    var capY = footRuleY + F.sourcePx + 14;
    ctx.font = "400 " + F.sourcePx + "px Jost, Arial, sans-serif";
    ctx.fillStyle = P.muted;
    ctx.textAlign = "left";
    capLines.forEach(function (ln, idx) {
      ctx.fillText(ln, F.left, capY + idx * (F.sourcePx * 1.26));
    });

    if (opts.credit) {
      ctx.textAlign = "right";
      ctx.font = "600 " + F.sigPx + "px Newsreader, Georgia, serif";
      ctx.fillStyle = P.sig;
      ctx.fillText("Mike Konczal", F.right, capY);
    }

    if (opts.safeOverlay && F.overlay) {
      drawSafeOverlay(ctx, P.ink, W, H);
    }
    ctx.restore();
  }

  function drawSafeOverlay(ctx, ink, W, H) {
    ctx.save();
    ctx.fillStyle = "rgba(213, 94, 0, 0.20)";
    ctx.fillRect(0, 0, W, ROOM.top);
    ctx.fillRect(0, H - ROOM.bottom, W, ROOM.bottom);
    ctx.fillRect(W - ROOM.right, ROOM.top, ROOM.right, H - ROOM.top - ROOM.bottom);
    ctx.fillStyle = ink;
    ctx.font = "500 28px Jost, Arial, sans-serif";
    ctx.textAlign = "left";
    ctx.fillText("App tabs and search", 36, 120);
    ctx.fillText("Caption, account name and controls", 36, H - ROOM.bottom + 84);
    ctx.translate(W - ROOM.right / 2, (ROOM.top + H - ROOM.bottom) / 2);
    ctx.rotate(Math.PI / 2);
    ctx.textAlign = "center";
    ctx.fillText("Like, comment and share", 0, 10);
    ctx.restore();
  }

  function el(tag, attrs, children) {
    var n = global.document.createElement(tag);
    Object.keys(attrs || {}).forEach(function (k) {
      if (k === "text") n.textContent = attrs[k];
      else if (k === "class") n.className = attrs[k];
      else n.setAttribute(k, attrs[k]);
    });
    (children || []).forEach(function (c) { if (c) n.appendChild(c); });
    return n;
  }

  function slug(s) {
    return String(s || "chart").toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "").slice(0, 50) || "chart";
  }

  function openVideoDialog(spec, opts) {
    opts = opts || {};
    var doc = global.document;
    var prep = prepareChart(spec);
    var defaultTitle = opts.title || spec.title || spec.png_title || "";
    var defaultSubtitle = opts.subtitle !== undefined ? opts.subtitle : (spec.subtitle || "");

    var defaultTotal = DEFAULT_DRAW_SEC + DEFAULT_HOLD_SEC;
    var state = {
      title: defaultTitle,
      subtitle: defaultSubtitle,
      bg: "#ffffff",
      format: "horizontal",
      drawDuration: DEFAULT_DRAW_SEC,
      holdDuration: DEFAULT_HOLD_SEC,
      duration: defaultTotal,
      credit: true,
      safeOverlay: false,
      now: defaultTotal,
      playing: false,
      playStart: 0,
      rafId: 0
    };

    var titleInput = el("input", { type: "text", name: "vd-title", maxlength: "90" });
    titleInput.value = state.title;
    var subtitleInput = el("input", { type: "text", name: "vd-subtitle", maxlength: "240" });
    subtitleInput.value = state.subtitle;

    var swWrap = el("div", { class: "vd-swatches" });
    var swRadios = [];
    SWATCHES.forEach(function (pair, k) {
      var radio = el("input", { type: "radio", name: "vd-bg", value: pair[1] });
      if (k === 0) radio.checked = true;
      var chip = el("span", { class: "vd-chip" });
      chip.style.background = pair[1];
      var lbl = el("label", { class: "vd-swatch" }, [radio, chip, document.createTextNode(pair[0])]);
      swRadios.push(radio);
      swWrap.appendChild(lbl);
    });
    var customColor = el("input", { type: "color", value: "#f2f6f6", "aria-label": "Custom background color" });
    var contrastNote = el("p", { class: "vd-hint vd-contrast", role: "status" });

    var fmtRadios = [
      ["horizontal", "Horizontal 16:9", "1920 × 1080 for X, Bluesky, LinkedIn, Substack, and slides.", true],
      ["vertical-room", "Vertical 9:16, app-safe", "1080 × 1920 keeping text clear of TikTok, Reels, and Shorts buttons.", false],
      ["vertical-full", "Vertical 9:16, full frame", "1080 × 1920 filling the frame for editing or clean feeds.", false]
    ].map(function (item) {
      var r = el("input", { type: "radio", name: "vd-fmt", value: item[0] });
      if (item[3]) r.checked = true;
      var l = el("label", { class: "vd-radio" }, [r, document.createTextNode(item[1])]);
      var h = el("p", { class: "vd-hint vd-radio-hint", text: item[2] });
      return { radio: r, wrap: el("div", {}, [l, h]) };
    });

    var drawInput = el("input", {
      type: "number", name: "vd-draw",
      min: String(MIN_DRAW_SEC), max: String(MAX_DRAW_SEC), step: "1", inputmode: "numeric",
      value: String(DEFAULT_DRAW_SEC)
    });
    var holdInput = el("input", {
      type: "number", name: "vd-hold",
      min: String(MIN_HOLD_SEC), max: String(MAX_HOLD_SEC), step: "1", inputmode: "numeric",
      value: String(DEFAULT_HOLD_SEC)
    });
    var totalOut = el("span", { class: "vd-timing-total", text: defaultTotal + "s total" });
    var timingField = el("div", { class: "vd-field vd-timing" }, [
      el("div", { class: "vd-timing-head" }, [
        el("span", { class: "vd-lbl", text: "Timing" }),
        totalOut
      ]),
      el("div", { class: "vd-timing-grid" }, [
        el("label", { class: "vd-num-field" }, [
          el("span", { class: "vd-num-lbl", text: "Animate across" }),
          el("span", { class: "vd-num-wrap" }, [drawInput, el("span", { class: "vd-num-unit", "aria-hidden": "true", text: "s" })])
        ]),
        el("label", { class: "vd-num-field" }, [
          el("span", { class: "vd-num-lbl", text: "Hold at end" }),
          el("span", { class: "vd-num-wrap" }, [holdInput, el("span", { class: "vd-num-unit", "aria-hidden": "true", text: "s" })])
        ])
      ])
    ]);

    var creditCb = el("input", { type: "checkbox" });
    creditCb.checked = true;
    var creditLbl = el("label", { class: "vd-check" }, [creditCb, document.createTextNode("Include “Mike Konczal” credit")]);

    var safeCb = el("input", { type: "checkbox" });
    var safeWrap = el("label", { class: "vd-check" }, [safeCb, document.createTextNode("Show app button safe zones (preview only)")]);
    safeWrap.hidden = true;

    var dlBtn = el("button", { type: "button", class: "vd-primary", text: "Download video" });
    var replayBtn = el("button", { type: "button", class: "vd-btn", text: "Replay" });
    var buttonsWrap = el("div", { class: "vd-buttons" }, [dlBtn, replayBtn]);
    var statusEl = el("p", { class: "vd-status", role: "status", "aria-live": "polite" });
    var readyExport = null;
    var shareReadyBtn = null;
    var saveFileBtn = null;

    var timeOut = el("span", { text: defaultTotal.toFixed(1) });
    var scrubInput = el("input", { type: "range", min: "0", max: String(defaultTotal), step: "0.0333", value: String(defaultTotal) });
    var scrubWrap = el("div", { class: "vd-scrub" }, [
      el("label", {}, [document.createTextNode("Preview time: "), timeOut, document.createTextNode(" s")]),
      scrubInput
    ]);

    var closeX = el("button", { type: "button", class: "vd-close", "aria-label": "Close video export", text: "×" });
    var controls = el("div", { class: "vd-controls" }, [
      el("div", { class: "vd-head" }, [el("h2", { text: "Export animated video" }), closeX]),
      el("p", { class: "vd-lede", text: "Creates a crisp MP4 in your browser matching your active window and series. Nothing is uploaded." }),
      el("div", { class: "vd-field" }, [el("label", { text: "Title" }), titleInput]),
      el("div", { class: "vd-field" }, [el("label", { text: "Subtitle" }), subtitleInput]),
      el("fieldset", { class: "vd-fieldset" }, [
        el("legend", { text: "Format" })
      ].concat(fmtRadios.map(function (f) { return f.wrap; }))),
      timingField,
      el("fieldset", { class: "vd-fieldset" }, [
        el("legend", { text: "Background" }),
        swWrap,
        el("div", { class: "vd-custom" }, [customColor, el("span", { text: "Custom color" })]),
        contrastNote
      ]),
      creditLbl,
      safeWrap,
      buttonsWrap,
      statusEl,
      scrubWrap
    ]);

    var canvas = el("canvas", { class: "vd-canvas wide", width: "1920", height: "1080", "aria-label": "Animated chart video preview" });
    var ctx = canvas.getContext("2d");
    var stage = el("div", { class: "vd-stage" }, [canvas]);
    var body = el("div", { class: "vd-layout" }, [controls, stage]);
    var dialog = el("dialog", { class: "video-dialog", "aria-label": "Export animated video" }, [body]);
    doc.body.appendChild(dialog);

    function currentOptions(forExport) {
      return {
        title: state.title,
        subtitle: state.subtitle,
        palette: paletteFor(state.bg),
        format: state.format,
        drawDuration: state.drawDuration,
        holdDuration: state.holdDuration,
        duration: state.duration,
        credit: state.credit,
        safeOverlay: !forExport && state.safeOverlay
      };
    }

    function refresh() {
      var o = currentOptions(false);
      var F = FORMATS[o.format] || FORMATS.horizontal;
      if (canvas.width !== F.W || canvas.height !== F.H) {
        canvas.width = F.W;
        canvas.height = F.H;
      }
      canvas.classList.toggle("wide", F.W > F.H);
      safeWrap.hidden = !F.overlay;
      contrastNote.textContent = o.palette.weak
        ? "Low contrast background; adjust to a lighter or darker shade for sharp text."
        : "";
      drawFrame(ctx, state.now, o, prep, spec);
      scrubInput.max = String(state.duration);
      scrubInput.value = String(state.now);
      timeOut.textContent = Number(state.now).toFixed(1);
    }

    function play() {
      state.playing = true;
      state.playStart = global.performance.now();
      function tick(ms) {
        if (!state.playing || !dialog.open) return;
        state.now = Math.min(state.duration, (ms - state.playStart) / 1000);
        refresh();
        if (state.now < state.duration) state.rafId = global.requestAnimationFrame(tick);
        else state.playing = false;
      }
      state.rafId = global.requestAnimationFrame(tick);
    }

    function triggerBlobDownload(blob, filename) {
      var url = URL.createObjectURL(blob);
      var a = doc.createElement("a");
      a.href = url;
      a.download = filename;
      doc.body.appendChild(a);
      a.click();
      a.remove();
      setTimeout(function () { URL.revokeObjectURL(url); }, 10000);
      statusEl.textContent = "Saved " + filename + " (" + (blob.size / 1e6).toFixed(1) + " MB).";
    }

    function clearReadyExport(clearStatus) {
      if (!readyExport && !shareReadyBtn && !saveFileBtn) return;
      readyExport = null;
      if (shareReadyBtn) { shareReadyBtn.remove(); shareReadyBtn = null; }
      if (saveFileBtn) { saveFileBtn.remove(); saveFileBtn = null; }
      dlBtn.hidden = false;
      if (clearStatus) statusEl.textContent = "";
    }

    function showReadyExport(entry) {
      clearReadyExport(false);
      readyExport = entry;
      shareReadyBtn = el("button", { type: "button", class: "vd-share-primary", text: "Share video", "data-vd-action": "share" });
      saveFileBtn = el("button", { type: "button", class: "vd-btn", text: "Save file", "data-vd-action": "save-file" });
      buttonsWrap.insertBefore(shareReadyBtn, replayBtn);
      buttonsWrap.insertBefore(saveFileBtn, replayBtn);
      dlBtn.hidden = true;

      shareReadyBtn.addEventListener("click", async function () {
        if (!readyExport) return;
        var current = readyExport;
        shareReadyBtn.disabled = true;
        try {
          await global.navigator.share({ files: [current.file] });
          statusEl.textContent = "Opened the share sheet for " + current.filename + ".";
        } catch (shareErr) {
          if (shareErr && shareErr.name === "AbortError") {
            statusEl.textContent = "Share canceled. Tap Share video to try again, or Save file.";
          } else {
            triggerBlobDownload(current.blob, current.filename);
            clearReadyExport(false);
          }
        } finally {
          if (shareReadyBtn) shareReadyBtn.disabled = false;
        }
      });

      saveFileBtn.addEventListener("click", function () {
        if (!readyExport) return;
        triggerBlobDownload(readyExport.blob, readyExport.filename);
      });
    }

    titleInput.addEventListener("input", function () {
      state.title = titleInput.value;
      if (typeof opts.onTitleChange === "function") opts.onTitleChange(state.title);
      clearReadyExport(true);
      refresh();
    });
    subtitleInput.addEventListener("input", function () {
      state.subtitle = subtitleInput.value;
      if (typeof opts.onSubtitleChange === "function") opts.onSubtitleChange(state.subtitle);
      clearReadyExport(true);
      refresh();
    });
    swWrap.addEventListener("change", function (ev) {
      if (ev.target && ev.target.value) {
        state.bg = ev.target.value;
        clearReadyExport(true);
        refresh();
      }
    });
    customColor.addEventListener("input", function () {
      state.bg = customColor.value;
      swRadios.forEach(function (r) { r.checked = false; });
      clearReadyExport(true);
      refresh();
    });
    fmtRadios.forEach(function (f) {
      f.radio.addEventListener("change", function () {
        if (f.radio.checked) {
          state.format = f.radio.value;
          clearReadyExport(true);
          refresh();
        }
      });
    });
    function syncTiming(commitInputs) {
      var prevDraw = state.drawDuration;
      var prevHold = state.holdDuration;
      var rawDraw = drawInput.value.trim();
      var rawHold = holdInput.value.trim();
      if (commitInputs) {
        state.drawDuration = clampInt(rawDraw, MIN_DRAW_SEC, MAX_DRAW_SEC, DEFAULT_DRAW_SEC);
        state.holdDuration = clampInt(rawHold, MIN_HOLD_SEC, MAX_HOLD_SEC, DEFAULT_HOLD_SEC);
        drawInput.value = String(state.drawDuration);
        holdInput.value = String(state.holdDuration);
      } else {
        if (rawDraw !== "") {
          state.drawDuration = clampInt(rawDraw, MIN_DRAW_SEC, MAX_DRAW_SEC, state.drawDuration);
        }
        if (rawHold !== "") {
          state.holdDuration = clampInt(rawHold, MIN_HOLD_SEC, MAX_HOLD_SEC, state.holdDuration);
        }
      }
      if (state.drawDuration !== prevDraw || state.holdDuration !== prevHold) {
        clearReadyExport(true);
      }
      state.duration = state.drawDuration + state.holdDuration;
      totalOut.textContent = state.duration + "s total";
      if (!state.playing) state.now = state.duration;
      else state.now = Math.min(state.now, state.duration);
      refresh();
    }
    drawInput.addEventListener("input", function () { syncTiming(false); });
    holdInput.addEventListener("input", function () { syncTiming(false); });
    drawInput.addEventListener("change", function () { syncTiming(true); });
    holdInput.addEventListener("change", function () { syncTiming(true); });
    drawInput.addEventListener("blur", function () { syncTiming(true); });
    holdInput.addEventListener("blur", function () { syncTiming(true); });
    creditCb.addEventListener("change", function () { state.credit = creditCb.checked; clearReadyExport(true); refresh(); });
    safeCb.addEventListener("change", function () { state.safeOverlay = safeCb.checked; refresh(); });
    scrubInput.addEventListener("input", function () {
      state.playing = false;
      state.now = +scrubInput.value;
      refresh();
    });
    replayBtn.addEventListener("click", play);
    closeX.addEventListener("click", function () { dialog.close(); });
    dialog.addEventListener("click", function (ev) {
      if (ev.target === dialog) dialog.close();
    });
    dialog.addEventListener("close", function () {
      state.playing = false;
      if (state.rafId) global.cancelAnimationFrame(state.rafId);
      clearReadyExport(false);
      dialog.remove();
      if (opts.triggerBtn && opts.triggerBtn.focus) opts.triggerBtn.focus();
    });

    if (!("VideoEncoder" in global)) {
      dlBtn.disabled = true;
      statusEl.textContent = "This browser cannot encode MP4 video. Try current Chrome, Edge, or Safari.";
    }

    dlBtn.addEventListener("click", async function () {
      if (global.location && global.location.protocol === "file:") {
        statusEl.textContent = "MP4 encoding requires HTTPS or the local editor (browsers block ES modules on file://). Preview works offline.";
        return;
      }
      syncTiming(true);
      clearReadyExport(false);
      dlBtn.disabled = true;
      statusEl.textContent = "Loading video encoder…";
      try {
        var mb = await import(mediabunnyUrl());
        var o = currentOptions(true);
        var timing = resolveTiming(o);
        var F = FORMATS[o.format] || FORMATS.horizontal;
        var bitrate = 6e6;
        var ok = await mb.canEncodeVideo("avc", { width: F.W, height: F.H, bitrate: bitrate });
        if (!ok) {
          bitrate = 4e6;
          ok = await mb.canEncodeVideo("avc", { width: F.W, height: F.H, bitrate: bitrate });
        }
        if (!ok) throw new Error("no-avc");

        var off = doc.createElement("canvas");
        off.width = F.W;
        off.height = F.H;
        var octx = off.getContext("2d");
        var output = new mb.Output({
          format: new mb.Mp4OutputFormat({ fastStart: "in-memory" }),
          target: new mb.BufferTarget()
        });
        var source = new mb.CanvasSource(off, { codec: "avc", bitrate: bitrate, keyFrameInterval: 1 });
        output.addVideoTrack(source, { frameRate: FPS });
        await output.start();

        var totalFrames = Math.max(1, Math.round(FPS * timing.total));
        var staticDrawn = false;
        for (var f = 0; f < totalFrames; f++) {
          var t = f / FPS;
          if (!staticDrawn) {
            drawFrame(octx, t, o, prep, spec);
            if (t >= timing.staticAfter) staticDrawn = true;
          }
          await source.add(t, 1 / FPS);
          if (f % 10 === 0) statusEl.textContent = "Making video: " + Math.round((100 * f) / totalFrames) + "%";
        }
        await output.finalize();
        var blob = new Blob([output.target.buffer], { type: "video/mp4" });
        var filename = slug(state.title || spec.id) + "-" + F.suffix + ".mp4";
        var info = {
          filename: filename,
          width: F.W,
          height: F.H,
          duration: timing.total,
          drawDuration: timing.drawSec,
          holdDuration: timing.holdSec,
          blob: blob
        };
        global.MacroDeskVideo._lastExport = info;

        var phone = Boolean(global.matchMedia && global.matchMedia("(pointer: coarse)").matches);
        var file = typeof File === "function" ? new File([blob], filename, { type: "video/mp4" }) : null;
        var canShareFile = Boolean(
          phone &&
          file &&
          global.navigator &&
          typeof global.navigator.share === "function" &&
          global.navigator.canShare &&
          global.navigator.canShare({ files: [file] })
        );
        if (canShareFile) {
          try {
            await global.navigator.share({ files: [file] });
            statusEl.textContent = "Opened the share sheet for " + filename + ".";
            return;
          } catch (shareErr) {
            showReadyExport({ file: file, blob: blob, filename: filename });
            if (shareErr && shareErr.name === "AbortError") {
              statusEl.textContent = "Share canceled. Tap Share video to try again, or Save file.";
            } else {
              statusEl.textContent = "Video ready (" + (blob.size / 1e6).toFixed(1) + " MB). Tap Share video to open in Photos, TikTok, or other apps, or Save file.";
            }
            return;
          }
        }
        triggerBlobDownload(blob, filename);
      } catch (err) {
        statusEl.textContent = (err && err.message === "no-avc")
          ? "This browser cannot encode H.264 video. Try current Chrome, Edge, or Safari."
          : "Video export failed; nothing was saved.";
      } finally {
        if ("VideoEncoder" in global) dlBtn.disabled = false;
      }
    });

    dialog.showModal();
    var fontsReady = (doc.fonts && doc.fonts.ready) ? doc.fonts.ready.catch(function () {}) : Promise.resolve();
    fontsReady.then(function () {
      if (!dialog.open) return;
      refresh();
      var reduced = global.matchMedia && global.matchMedia("(prefers-reduced-motion: reduce)").matches;
      if (!reduced) play();
    });
  }

  global.MacroDeskVideo = {
    openVideoDialog: openVideoDialog,
    drawFrame: drawFrame,
    resolveTiming: resolveTiming,
    isEligible: isEligible,
    prepareChart: prepareChart,
    paletteFor: paletteFor,
    _lastExport: null
  };
})(window);
