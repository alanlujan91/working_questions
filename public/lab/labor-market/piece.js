window.LM = JSON.parse(document.getElementById('flows-data').textContent);
// Shared data layer for the labor-flows hub mockups. Rendering lives in each mockup;
// every number a mockup shows should come from here so all twelve agree.
// Requires data.js (window.LM) loaded first. Exposes window.Hub.
(function () {
  const D = window.LM;
  if (!D) throw new Error("data.js not loaded");
  const M = D.months;
  const L = M.indexOf(D.meta.reference_month);
  const ix = (m) => M.indexOf(m);
  const MONTHS = ["January","February","March","April","May","June","July","August","September","October","November","December"];
  const MON = ["Jan","Feb","Mar","Apr","May","Jun","Jul","Aug","Sep","Oct","Nov","Dec"];
  const monthLabel = (m, short) => { const [y, mo] = m.split("-").map(Number); return (short ? MON : MONTHS)[mo - 1] + " " + y; };

  const get = (key) => D.series[key] || D.hazard[key.replace(/^h_/, "")] || null;
  const mean = (a) => { const v = a.filter((x) => x != null && isFinite(x)); return v.length ? v.reduce((s, x) => s + x, 0) / v.length : null; };
  const window_ = (arr, i, k) => arr.slice(Math.max(0, i - k + 1), i + 1);
  const avgK = (arr, i, k) => mean(window_(arr, i, k));             // trailing k-month mean, nulls skipped
  const yearMean = (arr, y) => mean(arr.slice(ix(y + "-01"), ix(y + "-12") + 1));
  // Null-safe arithmetic. JS coerces null to 0 (163615 - null = 163615), which would turn the
  // October 2025 survey gap into a fake "12-month change" equal to the level. Never do that.
  const ok = (x) => x != null && isFinite(x);
  const sub = (a, b) => (ok(a) && ok(b) ? a - b : null);
  // Year-ago base that survives the gap: month i-12 if present, else the nearest earlier month
  // with data (September 2025 when October 2025 is missing). Callers must label `from`.
  const yearBase = (arr, i) => { for (let j = i - 12; j >= i - 14; j--) if (ok(arr[j])) return { v: arr[j], from: M[j], exact: j === i - 12 }; return { v: null, from: null, exact: false }; };
  const yr = (arr, i) => { const b = yearBase(arr, i); return { chg: sub(arr[i], b.v), from: b.from, exact: b.exact }; };
  const ts = (arr, from = "2019-01", to = D.meta.reference_month) =>
    M.slice(ix(from), ix(to) + 1).map((m, j) => ({ m, date: new Date(+m.slice(0, 4), +m.slice(5) - 1, 1), v: arr[ix(from) + j] }));

  // Formatting. Inputs in thousands of people unless noted.
  const nf1 = new Intl.NumberFormat("en-US", { maximumFractionDigits: 1, minimumFractionDigits: 1 });
  const nf0 = new Intl.NumberFormat("en-US", { maximumFractionDigits: 0 });
  const fmt = {
    // Half-up rounding on exact integers: (1865/1000).toFixed(2) gives "1.86" because of binary floating point.
    people: (k) => k == null ? "n/a" : Math.abs(k) >= 1000 ? (Math.abs(k) >= 100000 ? (Math.round(k / 100) / 10).toFixed(1) : (Math.round(k / 10) / 100).toFixed(2)) + "m" : nf0.format(k) + "k",
    k: (k) => k == null ? "n/a" : nf0.format(k) + "k",
    signedK: (k) => k == null ? "n/a" : (k > 0 ? "+" : k < 0 ? "−" : "") + nf0.format(Math.abs(k)) + "k",
    pct: (x, d = 1) => x == null ? "n/a" : (x).toFixed(d) + "%",
    rate: (x, d = 1) => x == null ? "n/a" : (100 * x).toFixed(d) + "%",          // fraction -> %
    pp: (x, d = 2) => x == null ? "n/a" : (x > 0 ? "+" : x < 0 ? "−" : "") + Math.abs(x).toFixed(d) + " pp",
    signed: (x, d = 1) => x == null ? "n/a" : (x > 0 ? "+" : x < 0 ? "−" : "") + Math.abs(x).toFixed(d),
    month: monthLabel,
  };

  const NODES = {
    E: { key: "E", label: "Employed", short: "Employed" },
    U: { key: "U", label: "Unemployed", short: "Unemployed" },
    N: { key: "N", label: "Not in the labor force", short: "Not in labor force" },
  };
  const FLOWS = {
    EU: { from: "E", to: "U", label: "Employed to unemployed", plain: "Lost or left a job and started looking" },
    UE: { from: "U", to: "E", label: "Unemployed to employed", plain: "Found a job" },
    UN: { from: "U", to: "N", label: "Unemployed to not in labor force", plain: "Stopped looking" },
    NU: { from: "N", to: "U", label: "Not in labor force to unemployed", plain: "Started looking" },
    EN: { from: "E", to: "N", label: "Employed to not in labor force", plain: "Left work and stopped looking (retired, school, caregiving)" },
    NE: { from: "N", to: "E", label: "Not in labor force to employed", plain: "Went straight into a job without a search spell" },
  };
  const EDGES = {
    EU: { key: "EU", a: "E", b: "U", fwd: "EU", back: "UE", label: "Employed ↔ Unemployed" },
    UN: { key: "UN", a: "U", b: "N", fwd: "UN", back: "NU", label: "Unemployed ↔ Not in labor force" },
    EN: { key: "EN", a: "E", b: "N", fwd: "EN", back: "NE", label: "Employed ↔ Not in labor force" },
  };

  // Conditional on remaining in the CPS universe in both months. Use the observed
  // stayers as well as the movers, excluding flows into and out of scope.
  const probabilities = {};
  for (const from of Object.keys(NODES)) {
    const keys = Object.keys(NODES).map(to => from + to);
    const totals = M.map((_, i) => {
      const counts = keys.map(k => D.series[k][i]);
      return counts.every(v => Number.isFinite(v) && v >= 0) ? counts.reduce((a, b) => a + b) : null;
    });
    for (const k of keys) probabilities[k] = totals.map((total, i) => total > 0 ? D.series[k][i] / total : null);
  }
  // Use the same observed months for all nine cells in the annual window.
  function completeMatrixMonths(i, length) {
    return M.slice(Math.max(0, i - length + 1), i + 1)
      .map(m => ix(m)).filter(j => Object.values(probabilities).every(row => ok(row[j])));
  }
  function transitionAverage(k, i, months) {
    if (months === 12) return mean(completeMatrixMonths(i, months).map(j => probabilities[k][j]));
    const values = window_(probabilities[k], i, months);
    return values.length === months && values.every(ok) ? mean(values) : null;
  }

  function flowStats(k, i = L) {
    const lvl = D.series[k], hz = probabilities[k], c = D.contrib[k];
    return {
      key: k, ...FLOWS[k],
      level: lvl[i], level3: avgK(lvl, i, 3), level2019: yearMean(lvl, 2019), level12ago: lvl[i - 12] ?? null, levelYrBase: yearBase(lvl, i),
      rate: hz[i], rate3: transitionAverage(k, i, 3), rate2019: yearMean(hz, 2019), rate12ago: hz[i - 12] ?? null, rateYrBase: yearBase(hz, i),
      contrib: c[i], contrib3: avgK(c, i, 3), contrib2019: yearMean(c, 2019),
      levelSeries: (from) => ts(lvl, from), rateSeries: (from) => ts(hz, from), contribSeries: (from) => ts(c, from),
    };
  }

  function nodeStats(n, i = L) {
    const s = D.series[n];
    const inflows = Object.keys(FLOWS).filter((k) => FLOWS[k].to === n).map((k) => flowStats(k, i));
    const outflows = Object.keys(FLOWS).filter((k) => FLOWS[k].from === n).map((k) => flowStats(k, i));
    const stay = D.series[n + n][i];
    const tot = (fs) => (fs.every((f) => ok(f.level)) ? fs.reduce((a, f) => a + f.level, 0) : null);
    const inSum = tot(inflows), outSum = tot(outflows);
    const pop = D.series.E[i] + D.series.U[i] + D.series.N[i];
    return {
      ...NODES[n], stock: s[i], chg1: sub(s[i], s[i - 1]), chg12: sub(s[i], s[i - 12]), chgYr: yr(s, i), share: s[i] / pop,
      stock2019: yearMean(s, 2019), stockSeries: (from) => ts(s, from),
      inflows, outflows, inSum, outSum, netFlow: sub(inSum, outSum),
      stayRate: probabilities[n + n][i], stayRate2019: yearMean(probabilities[n + n], 2019),
      // Stock change not explained by matched flows: population controls, sample rotation, attrition.
      margin: ok(s[i]) && ok(s[i - 1]) && ok(inSum) && ok(outSum) ? (s[i] - s[i - 1]) - (inSum - outSum) : null,
    };
  }

  function edgeStats(e, i = L) {
    const E = EDGES[e], f = flowStats(E.fwd, i), b = flowStats(E.back, i);
    return { ...E, fwdStats: f, backStats: b, net: sub(f.level, b.level), net3: sub(f.level3, b.level3), net2019: sub(f.level2019, b.level2019),
             contribNet: ok(f.contrib) && ok(b.contrib) ? f.contrib + b.contrib : null, contribNet3: ok(f.contrib3) && ok(b.contrib3) ? f.contrib3 + b.contrib3 : null };
  }

  function headline(i = L) {
    const S = D.series, pay = S.PAYROLLS, ahe = S.AHE;
    const E = S.E[i], U = S.U[i], N = S.N[i], LF = E + U, POP = LF + N;
    const rev = D.revisions && D.revisions.rows;
    let revisions = null;
    if (rev) {
      const r = Object.fromEntries(rev.map((x) => [x.date.slice(0, 7), x]));
      const m1 = M[i - 1], m2 = M[i - 2];
      const a = r[m1] && r[m1].sa_rev_2nd_minus_1st, b = r[m2] && r[m2].sa_rev_3rd_minus_2nd;
      revisions = { prior: { month: m1, rev: a, now: r[m1] && r[m1].sa_2nd }, prior2: { month: m2, rev: b, now: r[m2] && r[m2].sa_3rd },
                    net: (a ?? 0) + (b ?? 0), firstPrint: r[M[i]] && r[M[i]].sa_1st, build_id: D.revisions.build_id };
    }
    const chg = (k) => pay[i - k + 1] != null && pay[i - k] != null ? pay[i - k + 1] - pay[i - k] : null;
    return {
      payrolls: pay[i], payrollsChg: sub(pay[i], pay[i - 1]), payrolls3: ok(pay[i]) && ok(pay[i - 3]) ? (pay[i] - pay[i - 3]) / 3 : null, payrolls12: ok(pay[i - 12]) ? (pay[i] - pay[i - 12]) / 12 : null,
      payrollsChgSeries: (from = "2023-01") => ts(pay.map((v, j) => (j > 0 && v != null && pay[j - 1] != null ? v - pay[j - 1] : null)), from),
      ur: S.UR[i], urChg: sub(S.UR[i], S.UR[i - 1]), ur12ago: S.UR[i - 12] ?? null, urYr: yr(S.UR, i), urUnrounded: 100 * U / LF,
      urMin12: Math.min(...S.UR.slice(i - 12, i).filter((x) => x != null)),
      lfpr: 100 * LF / POP, epop: 100 * E / POP,
      primeEpop: S.PRIME_EPOP[i], primeEpopChg: sub(S.PRIME_EPOP[i], S.PRIME_EPOP[i - 1]), primeEpop12ago: S.PRIME_EPOP[i - 12] ?? null, primeEpopYr: yr(S.PRIME_EPOP, i),
      primeLfpr: S.PRIME_LFPR[i],
      ahe: ahe[i], aheYoY: ok(ahe[i - 12]) ? 100 * (ahe[i] / ahe[i - 12] - 1) : null, ahe3moAnn: 100 * (Math.pow(ahe[i] / ahe[i - 3], 4) - 1),
      aheMoM: 100 * (ahe[i] / ahe[i - 1] - 1),
      diffusion: S.DIFFUSION[i],
      durMean: S.DUR_MEAN[i], durMedian: S.DUR_MEDIAN[i],
      reasons: ["R_TEMP", "R_PERM", "R_LEAVE", "R_REENT", "R_NEW"].map((k) => ({ key: k, label: D.context_meta[k].label, level: S[k][i], chg12: sub(S[k][i], S[k][i - 12]), chgYr: yr(S[k], i), share: S[k][i] / U })),
      revisions,
    };
  }

  function industries(i = L) {
    return D.industries.map((x) => ({ label: x.label, series_id: x.series_id, level: x.level[i],
      chg1: sub(x.level[i], x.level[i - 1]), chg3: ok(x.level[i - 3]) ? (x.level[i] - x.level[i - 3]) / 3 : null, chg12: sub(x.level[i], x.level[i - 12]),
      series: (from) => ts(x.level, from) }));
  }
  function groups(i = L) {
    return D.groups.map((g) => ({ ...g, latest: g.rate[i], chg12: sub(g.rate[i], g.rate[i - 12]), chgYr: yr(g.rate, i), min24: Math.min(...g.rate.slice(i - 24, i + 1).filter((x) => x != null)),
      series: (from) => ts(g.rate, from) }));
  }

  // Sahm-rule style indicator: 3-mo avg UR minus min of 3-mo avg over prior 12 months.
  function sahm(i = L) {
    const ur = D.series.UR, a3 = (j) => avgK(ur, j, 3);
    const prior = []; for (let j = i - 12; j < i; j++) prior.push(a3(j));
    return a3(i) - Math.min(...prior.filter((x) => x != null));
  }

  window.Hub = {
    sub, yr, yearBase, probabilities, transitionAverage, completeMatrixMonths,
    data: D, meta: D.meta, months: M, latest: L, ix, ts, mean, avgK, yearMean, fmt, monthLabel,
    NODES, FLOWS, EDGES, flowStats, nodeStats, edgeStats, headline, industries, groups, sahm,
    gaps: { flows: D.meta.flow_gaps, stocks: D.meta.stock_gaps },
    // Convenience: everything for the current release in one object.
    snapshot(i = L) {
      return { month: M[i], monthLabel: monthLabel(M[i]), release: D.meta.release_date, run: D.meta.run_id,
               headline: headline(i), sahm: sahm(i),
               nodes: { E: nodeStats("E", i), U: nodeStats("U", i), N: nodeStats("N", i) },
               edges: { EU: edgeStats("EU", i), UN: edgeStats("UN", i), EN: edgeStats("EN", i) },
               industries: industries(i), groups: groups(i) };
    },
  };
})();


(function(){
"use strict";
const S = Hub.snapshot(), F = Hub.fmt, D = Hub.data, L = Hub.latest, M = Hub.months, H = S.headline, R = H.revisions;
const COL = {E:'#0f5c66', U:'#d55e00', N:'#2f7eb2'};
const INK = '#16191d', SUB = '#4e5c5e', GRID = '#d2dfe0';
const NAME = {E:'Employed', U:'Unemployed', N:'Not in labor force'};
const LOWER = {E:'employed', U:'unemployed', N:'not in the labor force'};
const MONTH = S.monthLabel, PREV = Hub.monthLabel(M[L-1]);
const mon = (m) => Hub.monthLabel(m, true);
const fix = (x, d) => { const r = +(+x).toFixed(d); return Object.is(r, -0) ? 0 : r; };
const sgn = (x, d = 0) => { const r = fix(x, d); return (r > 0 ? '+' : r < 0 ? '−' : '') + Math.abs(r).toLocaleString('en-US', {minimumFractionDigits:d, maximumFractionDigits:d}); };
const pp = (x, d = 1) => fix(x, d) === 0 ? (0).toFixed(d) + ' pp' : sgn(x, d) + ' pp';
const kk = (x) => F.k(Math.round(x));
const sk = (x) => sgn(x, 0) + 'k';
const dec = (f) => f.rate2019 < 0.1 ? 2 : 1;
const rt = (x, d) => x == null ? 'n/a' : (100 * x).toFixed(d) + '%';
// Year-earlier base from Hub.yearBase: falls back to an earlier month (Sep 2025) when October 2025 was not surveyed; callers label it.
function yearAgo(arr){ const b = Hub.yearBase(arr, L); return {v: b.v, when: b.from ? mon(b.from) : 'n/a', exact: b.exact}; }
const yrGap = (ya) => ya.exact ? '' : ' (no October 2025 survey)';
const gapFlows = Hub.gaps.flows, gapStocks = Hub.gaps.stocks;
const GAPNOTE = 'No October 2025 household survey: stocks are missing for ' + gapStocks.map(mon).join(', ') + ' and flows for ' + gapFlows.map(mon).join(' and ') +
  '. The shaded band in each chart marks the gap; nothing is filled in.';
const relDate = new Date(S.release + 'T12:00:00').toLocaleDateString('en-US', {month:'long', day:'numeric', year:'numeric'});
const fetched = new Date(Hub.meta.fetched_at);
const fetchedTxt = fetched.toLocaleDateString('en-US', {month:'short', day:'numeric', year:'numeric', timeZone:'UTC'}) + ', ' + fetched.toISOString().slice(11, 16) + ' UTC';
const reduced = matchMedia('(prefers-reduced-motion: reduce)').matches;

// ---------- side column ----------
const pageTitle = document.getElementById('page-title');
if (pageTitle) pageTitle.textContent = pageTitle.textContent.replace(/,.*$/, '') + ', ' + MONTH;
const pageCue = document.getElementById('page-cue');
if (pageCue) pageCue.textContent = `Released ${relDate}`;
document.getElementById('title').textContent = 'Labor flows, ' + MONTH;
document.getElementById('rel').innerHTML = `Employment Situation released ${relDate}. Data vintage <code>${Hub.meta.run_id}</code>, fetched ${fetchedTxt}; the plant is rebuilt from each release.`;
const heads = [
  ['Payrolls', sk(H.payrollsChg), 'Nonfarm jobs, ' + mon(S.month) + ', SA'],
  ['3-month average', sk(H.payrolls3), 'Jobs a month'],
  ['Revisions', sk(R.net), mon(R.prior2.month) + ' ' + sk(R.prior2.rev) + ', ' + mon(R.prior.month) + ' ' + sk(R.prior.rev)],
  ['Unemployment rate', H.ur.toFixed(1) + '%', H.urUnrounded.toFixed(2) + '% unrounded; ' + pp(H.urChg)],
  ['Prime-age employment', H.primeEpop.toFixed(1) + '%', 'Ratio, ages 25–54; ' + pp(H.primeEpopChg)],
  ['Hourly earnings', sgn(H.aheYoY, 1) + '%', 'Nominal, 12 months; ' + sgn(H.ahe3moAnn, 1) + '% 3-mo annualized'],
];
document.getElementById('heads').innerHTML = heads.map(([a, b, c]) => `<div><dt>${a}</dt><dd>${b}<small>${c}</small></dd></div>`).join('');
const keyHTML = `<p>Pool surface area is proportional to people: every pool is the same shallow depth, so the radius grows with the square root of the stock (thousands, SA).</p>
  <p>Each channel carries two lanes, one per direction, colored by where people end up: <span class="sw" style="background:${COL.E}"></span>into employed, <span class="sw" style="background:${COL.U}"></span>into unemployed, <span class="sw" style="background:${COL.N}"></span>into not in labor force. Lane width and particle stream density are proportional to people moving in the month; particles travel toward the destination.</p>
  <p class="gapn">${GAPNOTE}</p>`;
document.getElementById('key-desk').innerHTML = keyHTML;
// ---------- isometric shallow pools & particle channels ----------
const C30 = Math.cos(Math.PI / 6), S30 = 0.5;
const iso = (x, y, z = 0) => [(x - y) * C30, (x + y) * S30 - z];
const DIST = 390, POOL_H = 26;
const POS = {U: [0, 0], E: [0, DIST], N: [DIST, 0]};
const rk = 105 / Math.sqrt(S.nodes.E.stock);            // world units per sqrt(thousand people)
const RAD = {
  E: rk * Math.sqrt(S.nodes.E.stock),
  U: Math.max(30, rk * Math.sqrt(S.nodes.U.stock)),
  N: rk * Math.sqrt(S.nodes.N.stock)
};
const SHADES = {
  E: { base: '#0f5c66', light: '#3f8a94', top: '#24747e', dark: '#083b42' },
  U: { base: '#d55e00', light: '#ed8c42', top: '#e07019', dark: '#8f3d00' },
  N: { base: '#2f7eb2', light: '#69a8d4', top: '#4792c4', dark: '#1c5275' }
};
const WK = 0.0092;                                      // channel width, world units per thousand people a month
const RIB_H = 10, GAP = 7;
const svg = d3.select('#scene');
const flowCanvas = document.getElementById('flow-canvas');
let mobile = false, FS = 15, callouts = [], obstacles = [], VIS = null;
let particleLanes = [], particles = [], hoveredTarget = null;
let sceneMetrics = { vb: [-570, -245, 1140, 680], scaleF: 1, offX: 0, offY: 0, w: 1, h: 1 };
let animStarted = false;

function rebuildParticles(){
  particles = [];
  let seed = 202611;
  const rand = () => { seed = (seed * 1664525 + 1013904223) % 4294967296; return seed / 4294967296; };
  for (const ln of particleLanes){
    const count = Math.max(9, Math.round(ln.level / 120));
    for (let i = 0; i < count; i++){
      particles.push({
        ln,
        t: (i / count + rand() * 0.08) % 1,
        speed: 0.0028 + rand() * 0.0014,
        lanePos: (rand() - 0.5) * 2,
        r: 2.2 + rand() * 1.35
      });
    }
  }
}

function paintParticles(){
  if (!flowCanvas) return;
  const { vb, scaleF, offX, offY, w, h } = sceneMetrics;
  if (w < 2 || h < 2) return;
  const dpr = Math.min(2, window.devicePixelRatio || 1);
  const cw = Math.round(w * dpr), ch = Math.round(h * dpr);
  if (flowCanvas.width !== cw || flowCanvas.height !== ch){ flowCanvas.width = cw; flowCanvas.height = ch; }
  const ctx = flowCanvas.getContext('2d');
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ctx.clearRect(0, 0, w, h);

  const isPaused = document.body.classList.contains('flow-paused');
  const selected = document.body.classList.contains('sel') ? location.hash.slice(1).replace('=', '-') : null;
  const focusId = hoveredTarget || selected;

  for (const p of particles){
    const ln = p.ln;
    const match = !focusId || focusId === ln.edgeId || focusId === ln.fromId || focusId === ln.toId;
    if (!isPaused) p.t = (p.t + p.speed * (focusId && match ? 1.35 : 1)) % 1;
    const sx = ln.sx + (ln.ex - ln.sx) * p.t + ln.wx * p.lanePos;
    const sy = ln.sy + (ln.ey - ln.sy) * p.t + ln.wy * p.lanePos;
    const px = offX + (sx - vb[0]) * scaleF;
    const py = offY + (sy - vb[1]) * scaleF;
    const alpha = Math.sin(p.t * Math.PI) * (match ? 0.92 : 0.14);
    if (alpha <= 0.01) continue;
    ctx.beginPath();
    ctx.arc(px, py, Math.max(1.6, p.r * Math.min(1.15, Math.max(0.75, scaleF * 1.15))), 0, Math.PI * 2);
    ctx.fillStyle = ln.col;
    ctx.globalAlpha = alpha;
    ctx.fill();
  }
  ctx.globalAlpha = 1;
}

function startParticleLoop(){
  if (animStarted) return;
  animStarted = true;
  const step = () => { paintParticles(); requestAnimationFrame(step); };
  requestAnimationFrame(step);
}

function drawScene(){
  const stage = document.getElementById('stage');
  mobile = stage.clientWidth < 520;
  svg.selectAll('*').remove();
  particleLanes = [];
  const VB = mobile ? [-520, -260, 1040, 700] : [-570, -235, 1140, 680];
  svg.attr('viewBox', VB.join(' ')).attr('preserveAspectRatio', 'xMidYMid meet');
  const w = Math.max(1, stage.clientWidth), h = Math.max(1, stage.clientHeight);
  const scaleF = Math.min(w / VB[2], h / VB[3]);
  const offX = (w - VB[2] * scaleF) / 2, offY = (h - VB[3] * scaleF) / 2;
  sceneMetrics = { vb: VB, scaleF, offX, offY, w, h };
  FS = Math.min(24, Math.max(14.5, 13 / scaleF));
  const sc = (px) => px / scaleF;

  // Defs for smooth studio shading & ambient contact shadow
  const defs = svg.append('defs');
  defs.append('filter').attr('id', 'pool-shadow').attr('x', '-30%').attr('y', '-30%').attr('width', '160%').attr('height', '160%')
    .append('feGaussianBlur').attr('stdDeviation', 6);
  for (const k of ['E', 'U', 'N']){
    const sh = SHADES[k];
    const gSide = defs.append('linearGradient').attr('id', 'pool-side-' + k).attr('x1', '0%').attr('y1', '0%').attr('x2', '100%').attr('y2', '0%');
    gSide.append('stop').attr('offset', '0%').attr('stop-color', sh.dark);
    gSide.append('stop').attr('offset', '24%').attr('stop-color', sh.base);
    gSide.append('stop').attr('offset', '48%').attr('stop-color', sh.light);
    gSide.append('stop').attr('offset', '80%').attr('stop-color', sh.base);
    gSide.append('stop').attr('offset', '100%').attr('stop-color', sh.dark);

    const gTop = defs.append('linearGradient').attr('id', 'pool-top-' + k).attr('x1', '0%').attr('y1', '0%').attr('x2', '100%').attr('y2', '100%');
    gTop.append('stop').attr('offset', '0%').attr('stop-color', sh.light);
    gTop.append('stop').attr('offset', '55%').attr('stop-color', sh.top);
    gTop.append('stop').attr('offset', '100%').attr('stop-color', sh.base);
  }

  // Crisp architectural drafting floor with fine coordinate crosshairs
  const P0 = -165, P1 = DIST + 165;
  const plane = svg.append('g').attr('aria-hidden', 'true');
  plane.append('path').attr('d', 'M' + [iso(P0, P0), iso(P1, P0), iso(P1, P1), iso(P0, P1)].join('L') + 'Z')
    .attr('fill', '#ffffff').attr('stroke', '#d2dfe0').attr('stroke-width', 1.2);
  for (let gx = -100; gx <= DIST + 100; gx += 75){
    for (let gy = -100; gy <= DIST + 100; gy += 75){
      const [px, py] = iso(gx, gy, 0);
      plane.append('path').attr('d', `M${px - 4},${py}H${px + 4}M${px},${py - 2.3}V${py + 2.3}`)
        .attr('stroke', '#c2d2d4').attr('stroke-width', 1);
    }
  }

  // Draw order by depth: U (back), recessed channels, then E and N (front).
  callouts = [];
  drawTank('U', sc);
  for (const e of ['EU', 'UN', 'EN']) drawPipe(e, sc);
  drawTank('E', sc); drawTank('N', sc);
  rebuildParticles();
  paintParticles();
  startParticleLoop();

  // Obstacles for callout placement: whole pools with their labels, and the channel bodies.
  obstacles = [];
  svg.selectAll('.tank').each(function(){ obstacles.push(this.getBBox()); });
  svg.selectAll('.pipe .lanes').each(function(){ obstacles.push(this.getBBox()); });
  VIS = {x0: VB[0] - offX / scaleF + sc(8), x1: VB[0] + VB[2] + offX / scaleF - sc(8), y0: VB[1] - offY / scaleF + sc(8), y1: VB[1] + VB[3] + offY / scaleF - sc(8)};
  callouts.forEach(fn => fn());

  svg.selectAll('[data-go]').on('click', function(){ const t = this.dataset.go.split('-'); setState(t[0], t[1]); })
    .on('mouseenter', function(){ hoveredTarget = this.dataset.go; })
    .on('mouseleave', function(){ hoveredTarget = null; });

  svg.selectAll('[data-hub-target]').on('click', function(){
    const t = this.getAttribute('data-hub-target').split('-');
    setState(t[0], t[1]);
  }).on('mouseenter', function(){
    hoveredTarget = this.getAttribute('data-hub-target');
  }).on('mouseleave', function(){
    hoveredTarget = null;
  }).on('focus', function(){
    hoveredTarget = this.getAttribute('data-hub-target');
  }).on('blur', function(){
    hoveredTarget = null;
  }).on('keydown', function(ev){
    if (ev.key === 'Enter' || ev.key === ' '){ ev.preventDefault(); this.dispatchEvent(new MouseEvent('click', {bubbles: true})); }
  });
}

function drawTank(k, sc){
  const n = S.nodes[k], [wx, wy] = POS[k], r = RAD[k];
  const [bx, by] = iso(wx, wy, 0), ty = by - POOL_H;
  const rx = r * Math.SQRT2 * C30, ry = r * Math.SQRT2 * S30;
  const g = svg.append('g').attr('class', 'tank').attr('data-hub-target', 'node-' + k).attr('data-k', k)
    .attr('tabindex', 0).attr('role', 'button')
    .attr('aria-label', `${n.label}: ${F.people(n.stock)} people, ${sk(n.chg1)} on the month. Open pool details.`);
  g.append('ellipse').attr('class', 'focus').attr('cx', bx).attr('cy', by).attr('rx', rx + 13).attr('ry', ry + 8.5).attr('fill', 'none').attr('stroke', INK).attr('stroke-width', 2.5).attr('stroke-dasharray', '6 4');
  const shell = g.append('g').attr('class', 'shell');
  // Soft ambient shadow on drafting floor
  shell.append('ellipse').attr('cx', bx + 6).attr('cy', by + 7).attr('rx', rx + 5).attr('ry', ry + 3.5).attr('fill', INK).attr('opacity', 0.11).attr('filter', 'url(#pool-shadow)');
  // Shallow shaded exterior wall
  shell.append('path').attr('d', `M${bx - rx},${ty}L${bx - rx},${by}A${rx},${ry} 0 0 0 ${bx + rx},${by}L${bx + rx},${ty}Z`).attr('fill', `url(#pool-side-${k})`);
  // Crisp white ceramic rim
  shell.append('ellipse').attr('cx', bx).attr('cy', ty).attr('rx', rx).attr('ry', ry).attr('fill', '#ffffff').attr('stroke', COL[k]).attr('stroke-width', 1.4);
  // Flush-filled pool surface
  const irx = Math.max(8, rx - 5), iry = Math.max(5, ry - 3);
  shell.append('ellipse').attr('cx', bx).attr('cy', ty).attr('rx', irx).attr('ry', iry).attr('fill', `url(#pool-top-${k})`);
  shell.append('ellipse').attr('cx', bx).attr('cy', ty).attr('rx', irx).attr('ry', iry).attr('fill', 'none').attr('stroke', '#ffffff').attr('stroke-opacity', 0.35).attr('stroke-width', 1);
  // Editorial label above the pool
  const lx = bx, ly = ty - ry - sc(14);
  const t = g.append('text').attr('x', lx).attr('text-anchor', 'middle').attr('fill', INK).attr('stroke-width', sc(4));
  const f1 = FS * 1.05, f2 = FS * 1.72, f3 = FS * 0.90;
  t.append('tspan').attr('x', lx).attr('y', ly - f2 - f3 - sc(5)).attr('font-size', f1).attr('font-weight', 600).text(k === 'N' ? 'Not in labor force' : n.label);
  t.append('tspan').attr('x', lx).attr('y', ly - f3 - sc(3)).attr('font-size', f2).attr('font-weight', 600).attr('font-family', "'Newsreader',Georgia,serif").attr('fill', COL[k]).text(F.people(n.stock));
  t.append('tspan').attr('x', lx).attr('y', ly).attr('font-size', f3).attr('fill', SUB).text(sk(n.chg1) + ' on month');
  const bb = g.node().getBBox();
  g.insert('rect', ':first-child').attr('x', bb.x).attr('y', bb.y).attr('width', bb.width).attr('height', bb.height).attr('fill', 'transparent');
}

function drawPipe(e, sc){
  const E = S.edges[e], A = E.a, B = E.b, pa = POS[A], pb = POS[B];
  const len = Math.hypot(pb[0] - pa[0], pb[1] - pa[1]);
  const u = [(pb[0] - pa[0]) / len, (pb[1] - pa[1]) / len], v = [-u[1], u[0]];
  const f = E.fwdStats, b = E.backStats, wf = Math.max(10, f.level * WK), wb = Math.max(10, b.level * WK);
  const g = svg.append('g').attr('class', 'pipe').attr('data-hub-target', 'edge-' + e).attr('data-e', e)
    .attr('tabindex', 0).attr('role', 'button')
    .attr('aria-label', `Channel between ${E.label}: ${f.label.toLowerCase()} ${F.people(f.level)}, ${b.label.toLowerCase()} ${F.people(b.level)} in ${MONTH}. Open channel details.`);
  const lanes = [
    {fl: f, w: wf, off: (wf + GAP) / 2, dir: 1},
    {fl: b, w: wb, off: -(wb + GAP) / 2, dir: -1},
  ];
  const half = Math.max(wf, wb) + GAP;
  const t0 = RAD[A] * 0.9, t1 = len - RAD[B] * 0.9;
  const P = (t, o, z = 0) => iso(pa[0] + u[0] * t + v[0] * o, pa[1] + u[1] * t + v[1] * o, z);
  g.append('path').attr('class', 'focus').attr('d', 'M' + [P(t0, half + 10, 0), P(t1, half + 10, 0), P(t1, -half - 10, 0), P(t0, -half - 10, 0)].join('L') + 'Z')
    .attr('fill', 'none').attr('stroke', INK).attr('stroke-width', 2.5).attr('stroke-dasharray', '6 4');
  const lg = g.append('g').attr('class', 'lanes');
  lanes.sort((p, q) => ((v[0] + v[1]) * p.off) - ((v[0] + v[1]) * q.off));
  for (const ln of lanes){
    const o0 = ln.off - ln.w / 2, o1 = ln.off + ln.w / 2;
    const wall = (r, o) => Math.sqrt(Math.max(0, r * r - o * o));
    const s0 = Math.max(wall(RAD[A], o0), wall(RAD[A], o1)) - 2, s1 = len - Math.max(wall(RAD[B], o0), wall(RAD[B], o1)) + 2;
    const c = COL[ln.fl.to];
    // Soft floor shadow under channel
    lg.append('path').attr('d', 'M' + [P(s0, o0, -2), P(s1, o0, -2), P(s1, o1, -2), P(s0, o1, -2)].join('L') + 'Z')
      .attr('fill', INK).attr('opacity', 0.06);
    // Side bevel
    const sideFace = (v[0] + v[1] > 0)
      ? [P(s0, o1, 0), P(s1, o1, 0), P(s1, o1, RIB_H), P(s0, o1, RIB_H)]
      : [P(s0, o0, 0), P(s1, o0, 0), P(s1, o0, RIB_H), P(s0, o0, RIB_H)];
    lg.append('path').attr('d', 'M' + sideFace.join('L') + 'Z').attr('fill', c).attr('fill-opacity', 0.24);
    // Recessed translucent channel surface for particles
    const topFace = [P(s0, o0, RIB_H), P(s1, o0, RIB_H), P(s1, o1, RIB_H), P(s0, o1, RIB_H)];
    lg.append('path').attr('d', 'M' + topFace.join('L') + 'Z')
      .attr('fill', c).attr('fill-opacity', 0.14).attr('stroke', c).attr('stroke-opacity', 0.45).attr('stroke-width', 1);
    // Subtle directional chevron near destination
    const origin = ln.dir > 0 ? s0 + 4 : s1 - 4, destination = ln.dir > 0 ? s1 - 8 : s0 + 8;
    const tip = destination - ln.dir * 5, tail = tip - ln.dir * 8;
    const arrow = [P(tail, ln.off - 3.5, RIB_H), P(tip, ln.off, RIB_H), P(tail, ln.off + 3.5, RIB_H)];
    lg.append('path').attr('d', 'M' + arrow.join('L')).attr('fill', 'none').attr('stroke', c).attr('stroke-opacity', 0.75).attr('stroke-width', 1.8).attr('stroke-linecap', 'round').attr('stroke-linejoin', 'round');

    if (ln.fl.level > 0){
      const sp = P(origin, ln.off, RIB_H), ep = P(destination, ln.off, RIB_H);
      const ea = P((s0 + s1) / 2, o0, RIB_H), eb = P((s0 + s1) / 2, o1, RIB_H);
      particleLanes.push({
        edgeId: 'edge-' + e,
        fromId: 'node-' + ln.fl.from,
        toId: 'node-' + ln.fl.to,
        col: c,
        level: ln.fl.level,
        sx: sp[0], sy: sp[1],
        ex: ep[0], ey: ep[1],
        wx: (eb[0] - ea[0]) * 0.34,
        wy: (eb[1] - ea[1]) * 0.34
      });
    }
    ln.mid = (s0 + s1) / 2;
  }
  g.insert('path', ':first-child').attr('d', 'M' + [P(t0, half + 8, 0), P(t1, half + 8, 0), P(t1, half + 8, RIB_H), P(t1, -half - 8, RIB_H), P(t1, -half - 8, 0), P(t0, -half - 8, 0), P(t0, -half - 8, RIB_H), P(t0, half + 8, RIB_H)].join('L') + 'Z').attr('fill', 'transparent');
  if (!mobile) callouts.push(() => {
    const g = svg.append('g').attr('class', 'pipe callout').attr('data-e', e).attr('data-go', 'edge-' + e).attr('aria-hidden', 'true');
    const mid = P((t0 + t1) / 2, 0, RIB_H);
    const anchor = e === 'EU' ? 'end' : e === 'UN' ? 'start' : 'middle';
    const leader = g.append('path').attr('stroke', '#8b95a0').attr('stroke-width', 1.1).attr('stroke-dasharray', '2 3').attr('fill', 'none');
    g.append('circle').attr('cx', mid[0]).attr('cy', mid[1]).attr('r', 3).attr('fill', INK);
    const block = g.append('g');
    [f, b].forEach((fl, i) => {
      const t = block.append('text').attr('x', 0).attr('y', i * FS * 1.32).attr('text-anchor', anchor).attr('font-size', FS * 0.96).attr('fill', INK).attr('stroke-width', sc(4));
      t.append('tspan').attr('fill', COL[fl.to]).attr('font-weight', 600).text(`${fl.from}→${fl.to} ${F.people(fl.level)}`);
      t.append('tspan').attr('fill', SUB).text(` (${rt(fl.rate, dec(fl))})`);
    });
    const net = b.level - f.level;
    const netDest = net >= 0 ? NAME[b.to] : NAME[f.to];
    block.append('text').attr('x', 0).attr('y', 2 * FS * 1.30).attr('text-anchor', anchor).attr('font-size', FS * 0.82).attr('fill', SUB).attr('stroke-width', sc(4))
      .text(`Net ${sk(Math.abs(net))} into ${netDest}`);

    const bb = block.node().getBBox(), pad = sc(8);
    const hit = (r) => obstacles.some(o => r.x < o.x + o.width + pad && r.x + r.width + pad > o.x && r.y < o.y + o.height + pad && r.y + r.height + pad > o.y);
    const inside = (r) => r.x >= VIS.x0 && r.x + r.width <= VIS.x1 && r.y >= VIS.y0 && r.y + r.height <= VIS.y1;
    const sx = e === 'EU' ? -1 : e === 'UN' ? 1 : 0;
    const cands = [];
    if (sx){
      for (const dy of [-170, -210, -135, -250, -100, -290]) for (const dx of [75, 30, 120, -15, 165]) cands.push([sx * dx, dy]);
    } else {
      for (const dy of [86, 118, 152, 188, 224]) for (const dx of [0, -110, 110, -220, 220]) cands.push([dx, dy]);
    }
    cands.sort((p, q) => Math.hypot(p[0], p[1] * 1.25) - Math.hypot(q[0], q[1] * 1.25));
    let pick = null;
    for (const [dx, dy] of cands){
      const ox = mid[0] + dx, oy = mid[1] + dy;
      const r = {x: ox + bb.x, y: oy + bb.y, width: bb.width, height: bb.height};
      if (!hit(r) && inside(r)){ pick = [ox, oy, r]; break; }
    }
    if (!pick){ const [dx, dy] = cands[0]; const ox = mid[0] + dx, oy = mid[1] + dy; pick = [ox, oy, {x: ox + bb.x, y: oy + bb.y, width: bb.width, height: bb.height}]; }
    block.attr('transform', `translate(${pick[0]},${pick[1]})`);
    const r = pick[2];
    const ex = Math.max(r.x - 4, Math.min(mid[0], r.x + r.width + 4)), ey = Math.max(r.y - 2, Math.min(mid[1], r.y + r.height + 2));
    leader.attr('d', `M${mid[0]},${mid[1]}L${ex},${ey}`);
    obstacles.push(r);
  });
}

// ---------- camera ----------

function setState(type,key){ location.hash = type+'='+key; }
function sceneState(ev){
  if (!svg.node().childNodes.length || (ev && ev.detail === 'resize')) drawScene();
  const selected = location.hash.slice(1).replace('=','-');
  svg.classed('scene-dim',document.body.classList.contains('sel'));
  svg.selectAll('.tank,.pipe').classed('on',function(){return (this.dataset.hubTarget || this.dataset.go) === selected;});
  paintParticles();
}
window.addEventListener('wall-layout',sceneState);
})();


(function(){
"use strict";
const S = Hub.snapshot(), L = Hub.latest, D = Hub.data, M = Hub.months, F = Hub.fmt, H = S.headline;
const C = { text: "#16191d", muted: "#4e5c5e", accent: "#0f5c66", comp: "#d55e00", grid: "#d2dfe0", page: "#f2f6f6" };
const reduce = matchMedia("(prefers-reduced-motion: reduce)").matches;
const FROM = "2019-01";
const prevMonth = Hub.monthLabel(M[L - 1]).split(" ")[0];
const refMonth = Hub.monthLabel(M[L]).split(" ")[0];
const fin = (x) => (x == null || !isFinite(x) ? null : x);
// 12-month (or k-month) change that refuses to treat a missing month as zero.
const chgK = (arr, i, k) => (arr[i] != null && arr[i - k] != null ? arr[i] - arr[i - k] : null);
const gapNote = "n/a (no Oct 2025 survey)";
const isGap = (arr, i, k) => arr[i - k] == null && Hub.gaps.stocks.concat(Hub.gaps.flows).includes(M[i - k]);
const dateFmt = (iso, time) => {
  const d = new Date(iso + (iso.length === 10 ? "T12:00:00Z" : ""));
  const s = d.toLocaleDateString("en-US", { month: "long", day: "numeric", year: "numeric", timeZone: "UTC" });
  return time ? s + ", " + d.toLocaleTimeString("en-US", { hour: "2-digit", minute: "2-digit", hour12: false, timeZone: "UTC" }) + " UTC" : s;
};
const seriesFrom = (fn, from = FROM) => { const out = []; for (let i = Hub.ix(from); i <= L; i++) out.push({ m: M[i], date: new Date(+M[i].slice(0, 4), +M[i].slice(5) - 1, 1), v: fin(fn(i)) }); return out; };
const sign = (x, d) => F.signed(x, d);


document.getElementById("foot").innerHTML =
  `<b>Gap.</b> There was no household survey for October 2025, so stocks are missing that month and flows are missing for October and November 2025 (a flow needs two consecutive survey months). Lines break there and nothing is interpolated; 12-month comparisons that land on October 2025 show n/a. ` +
  `<b>Units.</b> Stocks and flows in thousands of people, seasonally adjusted. Each transition rate divides the seasonally adjusted flow by the total of the three destinations from that origin. This conditions on being in the survey universe in both months. Diagonal cells use the published counts of people staying in the same status. The three-month matrix requires three complete months. The 12-month view averages available monthly rates equally and reports its coverage. Contribution is percentage points of the month’s change in the unemployment rate. Wages are nominal. Source: ${Hub.meta.source}; the wall rebuilds from each release’s saved run.`;

// ---------- chart primitives ----------
function frame(el, m) {
  const w = Math.max(80, el.clientWidth), h = Math.max(60, el.clientHeight);
  const svg = d3.select(el).append("svg").attr("viewBox", `0 0 ${w} ${h}`).attr("aria-hidden", "true");
  return { svg, w, h, m, iw: w - m.l - m.r, ih: h - m.t - m.b };
}
function gapBands(g, x, data, ih, includeLeading = false) {
  let started = includeLeading;
  data.forEach((d, j) => {
    if (d.v != null) { started = true; return; }
    if (!started) return;
    const later = data.slice(j).some((e) => e.v != null);
    if (!later) return;
    const x0 = x(d.date), x1 = x(new Date(d.date.getFullYear(), d.date.getMonth() + 1, 1));
    g.append("rect").attr("class", "gapband").attr("x", x0).attr("width", Math.max(2, x1 - x0)).attr("y", 0).attr("height", ih);
  });
}
// Robust y-domain: if a short 2020 spike would flatten everything else, clip it and say so.
function domainOf(all, robust, pad, zero) {
  let [lo, hi] = d3.extent(all); let [rlo, rhi] = d3.extent(robust.length ? robust : all);
  if (!Number.isFinite(lo) || !Number.isFinite(hi)) return {d:[0,1],clipHi:false,clipLo:false};
  const span = (rhi - rlo) || Math.abs(rhi) || 1;
  let clipHi = hi > rhi + span * 0.9, clipLo = lo < rlo - span * 0.9;
  let dlo = clipLo ? rlo - span * 0.35 : lo, dhi = clipHi ? rhi + span * 0.35 : hi;
  if (zero) { dlo = Math.min(0, dlo); dhi = Math.max(0, dhi); }
  const p = (dhi - dlo || Math.abs(dhi) || 1) * pad; return { d: [dlo - (zero && dlo === 0 ? 0 : p), dhi + (zero && dhi === 0 ? 0 : p)], clipHi, clipLo, hi, lo };
}
const in2020 = (d) => d.date.getFullYear() === 2020 && d.date.getMonth() >= 2 && d.date.getMonth() <= 9;

function lineChart(el, o) {
  const f = frame(el, { t: 8, r: o.right ?? 46, b: 18, l: 36 });
  const all = o.series.flatMap((s) => s.data.filter((d) => d.v != null));
  const vals = all.map((d) => d.v).concat((o.refs || []).map((r) => r.v));
  const rob = all.filter((d) => !in2020(d)).map((d) => d.v).concat((o.refs || []).map((r) => r.v));
  const dom = domainOf(vals, o.fullScale ? vals : rob, 0.08, o.zero);
  const x = d3.scaleTime().domain(d3.extent(o.series[0].data, (d) => d.date)).range([0, f.iw]);
  const y = d3.scaleLinear().domain(dom.d).range([f.ih, 0]).nice(o.ticks || 4);
  const g = f.svg.append("g").attr("transform", `translate(${f.m.l},${f.m.t})`);
  gapBands(g, x, o.series[0].data, f.ih, o.monthlyAxis);
  const nt = o.ticks || 4;
  g.append("g").attr("class", "gl").call(d3.axisLeft(y).ticks(nt).tickSize(-f.iw).tickFormat("")).select(".domain").remove();
  g.append("g").attr("class", "ax").call(d3.axisLeft(y).ticks(nt).tickSize(0).tickPadding(6).tickFormat(o.yfmt || d3.format("~g")));
  const lastObs = [...o.series[0].data].reverse().find((d) => d.v != null) || o.series[0].data.at(-1);
  const lastDate = lastObs ? lastObs.date : null;
  const shortMonYr = d3.timeFormat("%b ’%y");
  const historyTicks = o.historyAxis && o.series[0].data.filter((d, i, rows) =>
    i % Math.max(1, Math.ceil(rows.length / Math.max(2, Math.floor(f.iw / 72)))) === 0).map(d => d.date);
  let yrs = o.historyAxis ? historyTicks : o.monthlyAxis ? x.ticks(d3.timeMonth.every(3)) : x.ticks(d3.timeYear.every(f.iw < 260 ? 2 : 1));
  if (lastDate) {
    const lastX = x(lastDate);
    const minGap = f.iw < 220 ? 40 : 50;
    yrs = yrs.filter((d) => d.getTime() !== lastDate.getTime() && Math.abs(lastX - x(d)) >= minGap);
    yrs.push(lastDate);
  }
  const axX = g.append("g").attr("class", "ax").attr("transform", `translate(0,${f.ih})`).call(d3.axisBottom(x).tickValues(yrs).tickSize(0).tickPadding(6).tickFormat((d) => {
    if (lastDate && d.getTime() === lastDate.getTime()) return shortMonYr(d);
    return o.historyAxis ? shortMonYr(d) : o.monthlyAxis ? d3.timeFormat("%b")(d) : (f.iw < 200 ? "’" + d3.timeFormat("%y")(d) : d3.timeFormat("%Y")(d));
  }));
  if (lastDate) {
    const lastTick = axX.selectAll("text").filter((d) => d.getTime() === lastDate.getTime()).classed("last-tick", true);
    if (x(lastDate) + 24 > f.iw + f.m.r - 2) lastTick.attr("text-anchor", "end");
  }
  const cy = (v) => y(Math.max(y.domain()[0], Math.min(y.domain()[1], v)));
  (o.refs || []).forEach((r) => {
    g.append("line").attr("x1", 0).attr("x2", f.iw).attr("y1", y(r.v)).attr("y2", y(r.v)).attr("stroke", C.muted).attr("stroke-dasharray", "4 3").attr("stroke-width", 1.2);
    g.append("text").attr("class", "lbl").attr("x", 4).attr("y", y(r.v) - 4).text(r.label);
  });
  const ends = [];
  o.series.forEach((s) => {
    const line = d3.line().defined((d) => d.v != null).x((d) => x(d.date)).y((d) => cy(d.v));
    g.append("path").datum(s.data).attr("fill", "none").attr("stroke", s.color).attr("stroke-width", s.width || 2).attr("stroke-linejoin", "round").attr("d", line);
    const last = [...s.data].reverse().find((d) => d.v != null);
    if (last) {
      g.append("circle").attr("cx", x(last.date)).attr("cy", cy(last.v)).attr("r", 3.5).attr("fill", o.lastColor || C.accent);
      if (s.label !== false) ends.push({ y: cy(last.v), node: g.append("text").attr("class", "lbl " + (s.cls || "t")).attr("x", x(last.date) + 6).attr("dy", "0.35em").text(s.label ?? (o.vfmt || String)(last.v)) });
    }
  });
  // Keep direct end labels from colliding.
  ends.sort((a, b) => a.y - b.y);
  for (let j = 1; j < ends.length; j++) if (ends[j].y - ends[j - 1].y < 13) ends[j].y = ends[j - 1].y + 13;
  ends.forEach((e) => e.node.attr("y", e.y));
  if (dom.clipHi || dom.clipLo) {
    const pk = dom.clipHi ? d3.greatest(all, (d) => d.v) : d3.least(all, (d) => d.v);
    const yy = dom.clipHi ? 10 : f.ih - 4;
    const txt = o.short ? `2020 off scale` : `${d3.timeFormat("%b %Y")(pk.date)} ${(o.vfmt || String)(pk.v)}, off scale`;
    const tx = Math.min(x(pk.date) + 6, f.iw - (o.short ? 80 : 130));
    g.append("text").attr("class", "lbl").attr("x", tx).attr("y", yy).text(txt);
  }
  return { x, y, g, f };
}

function barChart(el, o) {
  const f = frame(el, { t: 8, r: o.right ?? 8, b: 18, l: 36 });
  const data = o.data;
  const vals = data.filter((d) => d.v != null).map((d) => d.v);
  const rob = data.filter((d) => d.v != null && !in2020(d)).map((d) => d.v);
  const allValues = vals.concat(o.overlay?.data.map(d=>d.v).filter(Number.isFinite) || []);
  const dom = domainOf(allValues, o.fullScale ? allValues : rob, 0.06, true);
  const x = d3.scaleBand().domain(data.map((d) => d.m)).range([0, f.iw]).padding(0.18);
  const y = d3.scaleLinear().domain(dom.d).range([f.ih, 0]).nice(4);
  const g = f.svg.append("g").attr("transform", `translate(${f.m.l},${f.m.t})`);
  g.append("g").attr("class", "gl").call(d3.axisLeft(y).ticks(4).tickSize(-f.iw).tickFormat("")).select(".domain").remove();
  g.append("g").attr("class", "ax").call(d3.axisLeft(y).ticks(4).tickSize(0).tickPadding(6).tickFormat(o.yfmt || d3.format("~s")));
  const cl = (v) => Math.max(y.domain()[0], Math.min(y.domain()[1], v));
  data.forEach((d, j) => {
    if (d.v == null) {
      g.append("rect").attr("class", "gapband").attr("x", x(d.m)).attr("width", x.bandwidth()).attr("y", 0).attr("height", f.ih);
      return;
    }
    const v = cl(d.v);
    g.append("rect").attr("x", x(d.m)).attr("width", x.bandwidth()).attr("y", y(Math.max(0, v))).attr("height", Math.abs(y(v) - y(0)))
      .attr("fill", j === data.length - 1 ? C.accent : (o.color || C.comp));
  });
  g.append("line").attr("x1", 0).attr("x2", f.iw).attr("y1", y(0)).attr("y2", y(0)).attr("stroke", C.muted);
  const lastObs = [...data].reverse().find((d) => d.v != null) || data.at(-1);
  const lastM = lastObs ? lastObs.m : null;
  const fmtMonYr = (m) => Hub.monthLabel(m, true).replace(/ (\d{2})(\d{2})$/, " ’$2");
  const years = data.filter(d=>d.m.endsWith("-01")).map(d=>d.m);
  let ticks = o.historyAxis ? data.filter((_,i)=>i % Math.max(1,Math.ceil(data.length/Math.max(2,Math.floor(f.iw/72))))===0).map(d=>d.m) :
    years.filter((_,i)=>i % (f.iw<260 && years.length>4 ? 2 : 1)===0);
  if (lastM) {
    const lastX = x(lastM) + x.bandwidth() / 2;
    const minGap = f.iw < 220 ? 40 : 50;
    ticks = ticks.filter((m) => m !== lastM && Math.abs(lastX - (x(m) + x.bandwidth() / 2)) >= minGap);
    ticks.push(lastM);
  }
  const axX = g.append("g").attr("class","ax").attr("transform",`translate(0,${f.ih})`).call(d3.axisBottom(x).tickValues(ticks)
    .tickSize(0).tickPadding(6).tickFormat(m => m === lastM ? fmtMonYr(m) : (o.historyAxis ? fmtMonYr(m) : m.slice(0,4))));
  if (lastM) {
    const lastTick = axX.selectAll("text").filter((m) => m === lastM).classed("last-tick", true);
    if (x(lastM) + x.bandwidth() / 2 + 24 > f.iw + f.m.r - 2) lastTick.attr("text-anchor", "end").attr("dx", x.bandwidth() / 2);
  }
  if (o.overlay) {
    const line = d3.line().defined((d) => d.v != null).x((d) => x(d.m) + x.bandwidth() / 2).y((d) => y(cl(d.v)));
    g.append("path").datum(o.overlay.data).attr("fill", "none").attr("stroke", C.text).attr("stroke-width", 1.6).attr("d", line);
    const last = [...o.overlay.data].reverse().find((d) => d.v != null);
    if (o.overlay.label) f.svg.append("text").attr("class", "lbl t").attr("x", f.m.l + 4).attr("y", 10).text(o.overlay.label);
  }
  if (dom.clipHi || dom.clipLo) {
    const pk = dom.clipHi ? d3.greatest(data, (d) => d.v) : d3.least(data.filter((d) => d.v != null), (d) => d.v);
    g.append("text").attr("class", "lbl").attr("x", Math.min(x(pk.m) + 8, f.iw - 120)).attr("y", dom.clipHi ? 10 : f.ih - 4).text(`${Hub.monthLabel(pk.m, true)} ${(o.vfmt || String)(pk.v)}, off scale`);
  }
  return {x,y,g,f};
}

// Horizontal bars: rows [{label, v, ref, txt, cls}] with optional reference tick (2019).
function hbars(el, rows, o = {}) {
  const lw = o.labelW ?? Math.min(150, el.clientWidth * 0.42);
  const f = frame(el, { t: o.top ?? 4, r: o.right ?? 58, b: 4, l: lw });
  const vals = rows.flatMap((r) => [r.v, r.ref]).filter((v) => v != null);
  const ext = d3.extent(vals.concat([0]));
  const x = d3.scaleLinear().domain(ext).range([0, f.iw]).nice();
  const y = d3.scaleBand().domain(rows.map((_, j) => j)).range([0, f.ih]).paddingInner(o.pad ?? 0.32);
  const g = f.svg.append("g").attr("transform", `translate(${f.m.l},${f.m.t})`);
  if (o.legend) {
    f.svg.append("text").attr("class", "lbl").attr("x", f.m.l).attr("y", 10).text(o.legend);
  }
  rows.forEach((r, j) => {
    const yy = y(j), bh = Math.min(y.bandwidth(), 16), yc = yy + y.bandwidth() / 2;
    g.append("text").attr("class", "lbl " + (r.lcls || "t")).attr("x", -8).attr("y", yc).attr("dy", "0.35em").attr("text-anchor", "end").text(r.label);
    if (r.v == null) { g.append("text").attr("class", "lbl").attr("x", 0).attr("y", yc).attr("dy", "0.35em").text("n/a"); return; }
    g.append("rect").attr("x", x(Math.min(0, r.v))).attr("width", Math.max(1, Math.abs(x(r.v) - x(0)))).attr("y", yc - bh / 2).attr("height", bh).attr("fill", r.color || C.comp);
    if (r.ref != null) g.append("line").attr("x1", x(r.ref)).attr("x2", x(r.ref)).attr("y1", yc - bh / 2 - 4).attr("y2", yc + bh / 2 + 4).attr("stroke", C.text).attr("stroke-width", 2);
    g.append("text").attr("class", "lbl t").attr("x", Math.max(x(r.v), x(0), r.ref != null ? x(r.ref) : 0) + 6).attr("y", yc).attr("dy", "0.35em").text(r.txt);
  });
  if (x.domain()[0] < 0) g.append("line").attr("x1", x(0)).attr("x2", x(0)).attr("y1", 0).attr("y2", f.ih).attr("stroke", C.muted);
}

// ---------- tile content builders ----------
const T = (title, big, sub, draw, opts = {}) => ({ title, big, sub, draw, ...opts });
const yPct = (d) => d3.format(".1f")(d) + "%";

const levelSeries = (k) => seriesFrom((i) => D.series[k][i]);

function payrollsTile() {
  const r = H.revisions;
  const data = H.payrollsChgSeries("2024-01").map((d) => ({ m: d.m, date: d.date, v: d.v }));
  const avg3 = data.map((d, j) => ({ m: d.m, v: j >= 2 ? fin((data[j].v + data[j - 1].v + data[j - 2].v) / 3) : null }));
  return timeTile("Payroll employment, monthly change", F.signedK(H.payrollsChg),
    `Nonfarm, SA. 3-mo avg <b>${F.signedK(H.payrolls3)}</b>; 12-mo avg ${F.signedK(H.payrolls12)}.`,
    "Payroll change (thousands of jobs)", barChart, { data, yfmt: (v) => d3.format("~s")(v * 1000).replace("G", "b"), vfmt: F.signedK, overlay: { data: avg3, label: "Line: 3-month average" } });
}
function revisionsTile() {
  const r = H.revisions, rows = D.revisions.rows;
  const byM = Object.fromEntries(rows.map((x) => [x.date.slice(0, 7), x]));
  const ms = [r.prior2.month, r.prior.month, S.month];
  const nowV = [r.prior2.now, r.prior.now, r.firstPrint];
  return T("Payroll revisions", F.signedK(r.net),
    `Prior two months, thousands, SA. ${Hub.monthLabel(r.prior2.month, true)} ${F.signedK(r.prior2.rev)}, ${Hub.monthLabel(r.prior.month, true)} ${F.signedK(r.prior.rev)}.`,
    (el) => {
      const f = frame(el, { t: 18, r: 8, b: 20, l: 36 });
      const x0 = d3.scaleBand().domain(ms).range([0, f.iw]).padding(0.14);
      const x1 = d3.scaleBand().domain(["first", "now"]).range([0, x0.bandwidth()]).padding(0.12);
      const vals = ms.flatMap((m, j) => [byM[m] && byM[m].sa_1st, nowV[j]]).filter((v) => v != null);
      const y = d3.scaleLinear().domain(d3.extent(vals.concat([0]))).range([f.ih, 0]).nice(4);
      const g = f.svg.append("g").attr("transform", `translate(${f.m.l},${f.m.t})`);
      g.append("g").attr("class", "gl").call(d3.axisLeft(y).ticks(4).tickSize(-f.iw).tickFormat("")).select(".domain").remove();
      g.append("g").attr("class", "ax").call(d3.axisLeft(y).ticks(4).tickSize(0).tickPadding(6).tickFormat((v) => v + "k"));
      ms.forEach((m, j) => {
        const first = byM[m] && byM[m].sa_1st, now = nowV[j];
        [["first", first, C.comp], ["now", now, C.accent]].forEach(([k, v, col]) => {
          if (v == null) return;
          if (k === "now" && j === 2) return; // current month has only a first print
          g.append("rect").attr("x", x0(m) + x1(k)).attr("width", x1.bandwidth()).attr("y", y(Math.max(0, v))).attr("height", Math.abs(y(v) - y(0))).attr("fill", col);
          g.append("text").attr("class", "lbl t").attr("x", x0(m) + x1(k) + x1.bandwidth() / 2).attr("y", y(Math.max(0, v)) - 4).attr("text-anchor", "middle").text(F.signedK(v));
        });
        g.append("text").attr("class", "lbl").attr("x", x0(m) + x0.bandwidth() / 2).attr("y", f.ih + 14).attr("text-anchor", "middle").text(Hub.monthLabel(m, true));
      });
      g.append("line").attr("x1", 0).attr("x2", f.iw).attr("y1", y(0)).attr("y2", y(0)).attr("stroke", C.muted);
      f.svg.append("text").attr("class", "lbl c").attr("x", f.m.l).attr("y", 11).text("First print");
      f.svg.append("text").attr("class", "lbl a").attr("x", f.m.l + 70).attr("y", 11).text("Latest estimate");
    }, {unit:"Change in nonfarm payrolls (thousands of jobs)", snapshot: () => ({columns:["Month","First estimate (k)","Latest estimate (k)"], rows:ms.map((m,i)=>[m,byM[m]?.sa_1st,nowV[i]])})});
}
function urTile() {
  const data = seriesFrom((i) => Hub.headline(i).urUnrounded);
  const urPrev = D.series.UR[L - 1];
  return timeTile("Unemployment rate", F.pct(H.ur),
    `SA. ${F.pp(H.urChg, 1)} from ${prevMonth}; <b>${F.pct(H.urUnrounded, 2)}</b> unrounded.`,
    "Unemployment rate (%)", lineChart, { series: [{ data, color: C.comp, name: "Unemployment rate" }], yfmt: yPct, vfmt: (v) => F.pct(v, 1),
      refs: [{ v: Hub.mean(data.filter((d) => d.m < "2020").map((d) => d.v)), label: "2019 average" }] });
}
function primeTile() {
  const data = seriesFrom((i) => D.series.PRIME_EPOP[i]);
  const c12 = chgK(D.series.PRIME_EPOP, L, 12);
  return timeTile("Prime-age employment rate", F.pct(H.primeEpop),
    `Ages 25–54, SA. ${H.primeEpopChg === 0 ? "Unchanged" : F.pp(H.primeEpopChg, 1)} from ${prevMonth}; 12-mo ${c12 == null ? "n/a" : F.pp(c12, 1)}.`,
    "Employment-population ratio (%)", lineChart, { series: [{ data, color: C.comp }], yfmt: yPct, vfmt: (v) => F.pct(v),
      refs: [{ v: Hub.yearMean(D.series.PRIME_EPOP, 2019), label: "2019 average" }] });
}
function wagesTile() {
  const yoy = seriesFrom((i) => D.series.AHE[i - 12] != null ? Hub.headline(i).aheYoY : null, "2021-01");
  const a3 = seriesFrom((i) => D.series.AHE[i - 3] != null ? Hub.headline(i).ahe3moAnn : null, "2021-01");
  return timeTile("Average hourly earnings, nominal", sign(H.aheYoY) + "%",
    `Private, 12-mo change. 3-mo ann. <b>${sign(H.ahe3moAnn)}%</b>; ${sign(H.aheMoM)}% on month.`,
    "Nominal hourly earnings growth (%)", lineChart, { series: [
      { data: a3, color: C.text, width: 1.4, label: "3-mo ann.", cls: "", dy: 8 },
      { data: yoy, color: C.comp, label: "12-mo", cls: "c", dy: -6 }], yfmt: (v) => v + "%", vfmt: (v) => F.pct(v), right: 58 }, {primary:1});
}
function contribTile() {
  const rows = ["EU", "UN", "EN"].flatMap((e) => { const x = S.edges[e]; return [x.fwdStats, x.backStats]; })
    .map((f) => ({ label: `${f.from}→${f.to} ${short[f.key]}`, v: f.contrib, ref: f.contrib2019, txt: F.pp(f.contrib), color: f.contrib > 0 ? C.accent : C.comp }));
  const pos = d3.sum(rows, (r) => (r.v > 0 ? r.v : 0)), neg = d3.sum(rows, (r) => (r.v < 0 ? r.v : 0));
  return T("What moved the unemployment rate", F.pp(pos + neg),
    `Contribution to monthly rate change, pp. Tick: 2019 avg.`,
    (el) => hbars(el, rows, { labelW: Math.min(170, el.clientWidth * 0.48), right: 50 }), {unit:"Contribution to the unemployment rate change (percentage points)", snapshot: () => ({columns:["Flow","Contribution (pp)","2019 mean (pp)"],rows:rows.map(r=>[r.label,r.v,r.ref])})});
}
function reasonsTile() {
  const tot = H.reasons;
  const rows = tot.map((r) => ({ label: r.label.replace("Job losers ", "Lost job, ").replace("not on temporary layoff", "not temporary").replace("on temporary layoff", "temporary layoff"), v: r.level, txt: `${F.k(r.level)}  ${F.rate(r.share, 0)}` }));
  return T("Why people are unemployed", F.people(S.nodes.U.stock),
    `Thousands and share of unemployed, SA.`,
    (el) => hbars(el, rows, { right: 78 }), {unit:"Unemployed people (thousands) and share of unemployment (%)", snapshot: () => ({columns:["Reason","Unemployed (k)","Share (%)"],rows:tot.map(r=>[r.label,r.level,100*r.share])})});
}
let matrixWindow = 3;
let pendingHistory = null;

function focusHistory(k) {
  const chart = document.querySelector(`[data-history="${k}"]`);
  if (chart) {
    chart.focus();
    chart.scrollIntoView({ block: "nearest" });
    pendingHistory = null;
  }
}

let matrixEnd;
function matrixSnapshot() {
  const states = Object.keys(Hub.NODES);
  const end = M.indexOf(matrixEnd);
  return {columns:["Previous month", ...states.map(k=>Hub.NODES[k].short+" (%)")],
    rows:states.map(from=>[Hub.NODES[from].short,...states.map(to=>{
      const rate=Hub.transitionAverage(from+to,end,matrixWindow);
      return rate==null ? null : rate*100;
    })])};
}
function matrixPeriod() {
  const i=M.indexOf(matrixEnd), count=Hub.completeMatrixMonths(i,matrixWindow).length;
  return Hub.monthLabel(M[Math.max(0,i-matrixWindow+1)],true)+" to "+Hub.monthLabel(matrixEnd,true)+" · "+count+"/"+matrixWindow+" months";
}
function drawMatrixDetail(el) {
  const grid=matrixSnapshot();
  el.innerHTML=`<table class="industry-table"><thead><tr>${grid.columns.map(c=>`<th scope="col">${c}</th>`).join("")}</tr></thead>
    <tbody>${grid.rows.map(row=>`<tr><th scope="row">${row[0]}</th>${row.slice(1).map(v=>`<td>${F.pct(v,2)}</td>`).join("")}</tr>`).join("")}</tbody></table>
    <p class="sub">${matrixPeriod()}</p>`;
}
function matrixTile(sel) {
  const states = Object.keys(Hub.NODES);
  const labels = {E: "Employed", U: '<span class="matrix-long">Unemployed</span><abbr class="matrix-short" title="Unemployed">Unemp.</abbr>', N: '<abbr title="Not in the labor force">Outside LF</abbr>'};
  return T("Labor market transition matrix", "",
    "Status last month (rows) and this month (columns), %.", el => {
      el.classList.add("matrix-body");
      el.innerHTML = `<div class="matrix-controls" role="group" aria-label="Average monthly transition rates">
        <button data-window="1">Latest month</button><button data-window="3">3-month avg.</button><button data-window="12">12-month avg.</button></div>
        <table class="matrix"><thead><tr><th scope="col">From ↓<br>To →</th>${states.map(to => `<th scope="col">${labels[to]}</th>`).join("")}</tr></thead>
        <tbody>${states.map(from => `<tr><th scope="row">${labels[from]}</th>${states.map(to => {
          const k = from + to;
          const selected = sel?.type === "node" ? from === sel.key : sel?.type === "edge" && [sel.key, [...sel.key].reverse().join("")].includes(k);
          return `<td><button data-cell="${k}" class="${from === to ? "stayer" : ""} ${selected ? "selected" : ""}"></button></td>`;
        }).join("")}</tr>`).join("")}</tbody></table>
        <p class="matrix-period"></p><p class="matrix-detail"></p>`;
      const detail = el.querySelector(".matrix-detail");
      function resetDetail() {
        detail.textContent = "";
      }
      function update() {
        resetDetail();
        const range = `${Hub.monthLabel(M[L - matrixWindow + 1], true)} to ${Hub.monthLabel(M[L], true)}`;
        const coverage = matrixWindow === 12 ? ` · ${Hub.completeMatrixMonths(L, 12).length}/12 months` : "";
        el.querySelector(".matrix-period").textContent = matrixWindow === 1 ? S.monthLabel : range + coverage;
        for (const button of el.querySelectorAll("[data-window]")) button.setAttribute("aria-pressed", Number(button.dataset.window) === matrixWindow);
        for (const button of el.querySelectorAll("[data-cell]")) {
          const k = button.dataset.cell;
          const rate = F.rate(Hub.transitionAverage(k, L, matrixWindow), 2);
          const comparison = F.rate(Hub.yearMean(Hub.probabilities[k], 2019), 2);
          button.textContent = rate;
          button.dataset.detail = `${k[0]} → ${k[1]} · 2019 average ${comparison}`;
          button.setAttribute("aria-label", `${Hub.NODES[k[0]].short} to ${Hub.NODES[k[1]].short}, ${rate}. 2019 average ${comparison}. Open ${k[0] === k[1] ? "state details" : "rate history"}.`);
        }
      }
      update();
      for (const b of el.querySelectorAll("[data-window]")) b.onclick = () => { matrixWindow = Number(b.dataset.window); update(); };
      for (const b of el.querySelectorAll("[data-cell]")) {
        const k = b.dataset.cell;
        b.onfocus = b.onmouseenter = () => { detail.textContent = b.dataset.detail; };
        b.onblur = b.onmouseleave = resetDetail;
        b.onclick = () => {
          if (k[0] === k[1]) { go({type: "node", key: k[0]}); return; }
          const edge = Hub.EDGES[k] ? k : k[1] + k[0];
          pendingHistory = k;
          go({type: "edge", key: edge});
          if (current === "edge" + edge) focusHistory(k);
        };
      }
    }, { noBig:true, matrix:true, snapshot:matrixSnapshot });
}
const industryData = JSON.parse(document.getElementById("industry-data").textContent);
function industryDetailTile() {
  return T("Payroll employment by industry", "",
    `Job changes in thousands, SA.`,
    (el) => {
      el.classList.add("industry-body");
      const rows = industryData.rows.map((r) => {
        const governmentLevel = r.code === "90" && r.id !== "CES9000000001";
        const depth = r.code === "00" ? 0 : ["05", "90"].includes(r.code) && !governmentLevel ? 1 :
          ["06", "08"].includes(r.code) || governmentLevel ? 2 : 3;
        const code = governmentLevel ? r.id.slice(3, 7) : r.code;
        const parent = ["00", "05", "06", "08"].includes(code) || code === "90";
        const jobs = (v) => d3.format("+,.1~f")(v).replace(/^\+0$/, "0");
        return `<tr class="${parent ? "subtotal" : ""}"><th scope="row" style="--depth:${depth}"><span class="industry-code">${code}</span> ${r.industry}</th>
          <td>${jobs(r.change)}</td><td>${jobs(r.avg3)}</td><td>${jobs(r.change12)}</td>
          <td>${r.share.toFixed(1)}%</td><td>${r.wage == null ? "N/A" : r.wage.toFixed(1) + "%"}</td></tr>`;
      });
      el.innerHTML = `<table class="industry-table" aria-label="Payroll employment by CES industry"><thead><tr>
        <th scope="col">CES industry</th><th scope="col">1 mo.</th><th scope="col">3 mo.<br>avg.</th>
        <th scope="col">12 mo.<br>total</th><th scope="col">Jobs<br>share</th><th scope="col">Wages<br>YoY</th>
        </tr></thead><tbody>${rows.join("")}</tbody></table><p class="sub">BLS, CES, seasonally adjusted. Earnings cover private payrolls. Mike Konczal.</p>`;
    }, { noBig:true, snapshot: () => ({columns:["Industry","CES series","1 month (k)","3-mo avg. (k)","12 months (k)","Jobs share (%)","Wages YoY (%)"],rows:industryData.rows.map(r=>[r.industry,r.id,r.change,r.avg3,r.change12,r.share,r.wage])}) });
}
const short = { EU: "lost or left a job", UE: "found a job", UN: "stopped looking", NU: "started looking", EN: "left work", NE: "straight to a job" };

// ----- node tiles -----
function stockTile(n) {
  const x = S.nodes[n], arr = D.series[n], c12 = chgK(arr, L, 12);
  const data = seriesFrom((i) => arr[i]);
  return timeTile(`${x.label}: stock since 2019`, F.people(x.stock),
    `Thousands, SA. <b>${F.signedK(x.chg1)}</b> on month; 12-mo ${c12 == null ? "n/a" : F.signedK(c12)}.`,
    "Population (thousands of people)", lineChart, { series: [{ data, color: C.comp }], yfmt: (v) => d3.format(".3~s")(v * 1000).replace("G", "b"), vfmt: F.people,
      refs: [{ v: x.stock2019, label: "2019 average" }] });
}
function flowsTile(n) {
  const x = S.nodes[n];
  const rows = [
    ...x.inflows.map((f) => ({ label: `In from ${Hub.NODES[f.from].short.toLowerCase()}`, v: 100 * f.rate, ref: 100 * f.rate2019, lvl: f.level })),
    ...x.outflows.map((f) => ({ label: `Out to ${Hub.NODES[f.to].short.toLowerCase()}`, v: 100 * f.rate, ref: 100 * f.rate2019, lvl: f.level, color: C.accent })),
  ];
  return T("Flows in and out, transition rates", F.signedK(x.netFlow),
    `Net flow, thousands. Bars: transition rate (own scale); tick: 2019 avg. Stayed: <b>${F.rate(x.stayRate)}</b>.`,
    (el) => {
      // Rates span different origin stocks; draw each row on its own scale so small rates stay visible.
      el.classList.add("flow");
      el.innerHTML = rows.map((r) => {
        const mx = Math.max(r.v, r.ref) * 1.15;
        return `<div style="display:grid;grid-template-columns:minmax(0,1.2fr) minmax(0,1fr) auto;gap:8px;align-items:center;margin:5px 0">
          <span style="font-size:12.5px">${r.label}</span>
          <span style="position:relative;height:14px;display:block">
            <span style="position:absolute;left:0;top:2px;height:10px;width:${(100 * r.v / mx).toFixed(1)}%;background:${r.color || C.comp}"></span>
            <span style="position:absolute;left:${(100 * r.ref / mx).toFixed(1)}%;top:-2px;height:18px;width:2px;background:${C.text}"></span>
          </span>
          <span style="font-size:12.5px;white-space:nowrap"><b style="font-weight:600">${F.rate(r.v / 100)}</b> <span style="color:${C.muted}">${F.k(r.lvl)}</span></span>
        </div>`;
      }).join("");
    }, {snapshot: () => ({columns:["Direction","Flow (k)","Rate (%)","2019 mean (%)"],rows:rows.map(r=>[r.label,r.lvl,r.v,r.ref])})});
}
function bridgeTile(n) {
  const x = S.nodes[n];
  const steps = [
    { label: "Inflows", v: x.inSum }, { label: "Outflows", v: -x.outSum }, { label: "Net flow", v: x.netFlow, total: true },
    { label: "Margin", v: x.margin }, { label: "Stock change", v: x.chg1, total: true }];
  return T(`${x.label}: ${prevMonth} to ${refMonth} bridge`, F.signedK(x.chg1),
    `Change in stock = inflows − outflows + margin. Margin (<b>${F.signedK(x.margin)}</b>) is the change matched flows don’t explain: population controls, sample rotation, attrition.`,
    (el) => {
      const f = frame(el, { t: 16, r: 6, b: 20, l: 6 });
      const xs = d3.scaleBand().domain(steps.map((s) => s.label)).range([0, f.iw]).padding(0.22);
      let run = 0; const bars = steps.map((s) => { let a, b; if (s.total) { a = 0; b = s.v; run = s.v; } else { a = run; b = run + s.v; run = b; } return { ...s, a, b }; });
      const y = d3.scaleLinear().domain(d3.extent(bars.flatMap((b) => [b.a, b.b]).concat([0]))).range([f.ih, 0]).nice();
      const g = f.svg.append("g").attr("transform", `translate(${f.m.l},${f.m.t})`);
      bars.forEach((b) => {
        g.append("rect").attr("x", xs(b.label)).attr("width", xs.bandwidth()).attr("y", y(Math.max(b.a, b.b))).attr("height", Math.max(1.5, Math.abs(y(b.a) - y(b.b))))
          .attr("fill", b.total ? C.accent : C.comp);
        g.append("text").attr("class", "lbl t").attr("x", xs(b.label) + xs.bandwidth() / 2).attr("y", y(Math.max(b.a, b.b)) - 4).attr("text-anchor", "middle").text(F.signedK(b.v));
        g.append("text").attr("class", "lbl").attr("x", xs(b.label) + xs.bandwidth() / 2).attr("y", f.ih + 14).attr("text-anchor", "middle").text(b.label);
      });
      g.append("line").attr("x1", 0).attr("x2", f.iw).attr("y1", y(0)).attr("y2", y(0)).attr("stroke", C.muted);
    });
}
function twinTile(title, big, sub, a, b) {
  const series = [a,b].map((panel,i) => ({
    name: panel.label.split(":")[0], label: panel.label.split(":")[0],
    color: i ? C.text : C.comp, data: panel.data
  }));
  const tile = timeTile(title,big,sub,"Employment-population ratio (%)",lineChart,{
    series, yfmt:a.yfmt, vfmt:a.vfmt, right:110
  });
  tile.model.renderCompact = false;
  tile.draw = el => {
    el.classList.add("paired-history");
    for (const panel of series) {
      const label = document.createElement("span");
      label.className = "sub";
      label.textContent = panel.name+" · "+formatValue(tile.model,panel.data.find(d=>d.m===rangeOf(tile.model)[1])?.v);
      const plot = document.createElement("div");
      plot.className = "paired-plot";
      el.append(label,plot);
      drawTime(plot,{...tile.model, series:[{...panel,label:false}], options:{...tile.model.options,right:8}},true,true);
      plot.onclick = null; // The tile handles opening either panel.
    }
  };
  return tile;
}
function epopTile() {
  return twinTile("Employment rates", F.pct(H.primeEpop),
    `Employment-population ratio, SA.`,
    { label: `Ages 25–54: <b>${F.pct(H.primeEpop)}</b>`, data: seriesFrom((i) => D.series.PRIME_EPOP[i]), yfmt: (v) => v + "%", vfmt: (v) => F.pct(v) },
    { label: `Ages 16 and over: <b>${F.pct(H.epop)}</b>`, data: seriesFrom((i) => Hub.headline(i).epop), yfmt: (v) => v + "%", vfmt: (v) => F.pct(v) });
}
function diffusionTile() {
  const data = seriesFrom((i) => D.series.DIFFUSION[i]);
  return timeTile("Diffusion index, private industries", String(H.diffusion),
    `1-month span, SA. Above 50 means more industries adding than cutting.`,
    "Diffusion index", lineChart, { series: [{ data, color: C.comp }], vfmt: (v) => d3.format(".1f")(v), refs: [{ v: 50, label: "50" }] });
}
function sahmTile() {
  const from = "2025-03"; // first month with 12 prior months of 3-month averages in this file (UR series starts 2024-01)
  const data = seriesFrom((i) => Hub.sahm(i), from);
  return timeTile("Sahm-style indicator", F.pp(S.sahm),
    `3-mo avg unemployment rate minus 12-mo low, pp.`,
    "Unemployment rate difference (percentage points)", lineChart, { series: [{ data, color: C.comp }], yfmt: (v) => d3.format(".2f")(v), vfmt: (v) => F.pp(v), refs: [{ v: 0.5, label: "0.50 pp rule" }] });
}
function durationTile() {
  const med = seriesFrom((i) => D.series.DUR_MEDIAN[i]), mn = seriesFrom((i) => D.series.DUR_MEAN[i]);
  return timeTile("How long unemployment lasts", H.durMedian + " wk",
    `Median spell, weeks, SA. Mean <b>${H.durMean} weeks</b>.`,
    "Unemployment duration (weeks)", lineChart, { series: [{ data: mn, color: C.text, width: 1.4, label: "Mean", cls: "" }, { data: med, color: C.comp, label: "Median", cls: "c" }], yfmt: (v) => v + "", vfmt:v=>v+" wk", right: 50 }, {primary:1});
}
function groupsTile() {
  const G = S.groups;
  return T("Unemployment rate by group", "",
    `Percent, SA. Tick: 24-month low.`,
    (el) => {
      el.classList.add("flow");
      const mx = d3.max(G, (g) => g.latest) * 1.05;
      const nm = { "Hispanic or Latino": "Hispanic", "Less than high school": "No HS diploma", "High school, no college": "HS, no college", "Some college or associate": "Some college", "Bachelor's or more": "Bachelor’s+" };
      const row = (g) => `<div style="display:grid;grid-template-columns:minmax(0,1fr) 46px 34px;gap:6px;align-items:center;font-size:12px;line-height:1.2;margin:2px 0">
        <span style="overflow:hidden;text-overflow:ellipsis;white-space:nowrap" title="${g.label}">${nm[g.label] || g.label}</span>
        <span style="position:relative;height:9px;display:block"><span style="position:absolute;left:0;top:1px;height:7px;width:${(100 * g.latest / mx).toFixed(1)}%;background:${C.comp}"></span><span style="position:absolute;left:${(100 * g.min24 / mx).toFixed(1)}%;top:-2px;width:2px;height:13px;background:${C.accent}"></span></span>
        <b style="font-weight:600;text-align:right">${F.pct(g.latest)}</b></div>`;
      el.innerHTML = `<div style="display:grid;grid-template-columns:1fr 1fr;gap:0 14px">${[0, 1].map((c) => `<div>${G.slice(c * 8, c * 8 + 8).map(row).join("")}</div>`).join("")}</div>`;
    }, { noBig:true, snapshot: () => ({columns:["Group","Population","Rate (%)","24-month low (%)"],rows:G.map(g=>[g.group,g.label,g.latest,g.min24])}) });
}
function partTile() {
  const data = seriesFrom((i) => Hub.headline(i).lfpr);
  return timeTile("Labor force participation rate", F.pct(H.lfpr),
    `Ages 16+, % of population, SA.`,
    "Labor force participation (%)", lineChart, { series: [{ data, color: C.comp }], yfmt: (v) => v + "%", vfmt: (v) => F.pct(v),
      refs: [{ v: Hub.mean(data.filter((d) => d.m < "2020").map((d) => d.v)), label: "2019 average" }] });
}
function primeLfprTile() {
  const data = seriesFrom((i) => D.series.PRIME_LFPR[i]);
  return timeTile("Prime-age participation", F.pct(H.primeLfpr),
    `Ages 25–54, % of population, SA.`,
    "Labor force participation (%)", lineChart, { series: [{ data, color: C.comp }], yfmt: (v) => v + "%", vfmt: (v) => F.pct(v),
      refs: [{ v: Hub.yearMean(D.series.PRIME_LFPR, 2019), label: "2019 average" }] });
}
function routesTile(kind) {
  const n = S.nodes.N, list = kind === "exit" ? n.outflows : n.inflows;
  const names = { NE: "Straight to a job", NU: "To job search", EN: "From a job", UN: "From job search" };
  const series = list.map((f, j) => ({ data: levelSeries(f.key), color: j ? C.text : C.comp, width: j ? 1.4 : 2, label: names[f.key], cls: j ? "" : "c" }));
  return timeTile(kind === "exit" ? "Leaving “not in the labor force”" : "Entering “not in the labor force”", "",
    `Thousands a month, SA. ` + list.map((f) => `${names[f.key]} <b>${F.k(f.level)}</b>`).join("; ") + ".",
    "Flow (thousands of people)", lineChart, { series, yfmt: (v) => d3.format("~s")(v * 1000), vfmt: F.k, right: 104 }, { noBig: true });
}
function entrantsTile() {
  const re = seriesFrom((i) => D.series.R_REENT[i]), nw = seriesFrom((i) => D.series.R_NEW[i]);
  const r = H.reasons.find((x) => x.key === "R_REENT"), w = H.reasons.find((x) => x.key === "R_NEW");
  return timeTile("Unemployed who came from outside the labor force", F.k(r.level + w.level),
    `Thousands, SA. Reentrants <b>${F.k(r.level)}</b>; new entrants <b>${F.k(w.level)}</b>.`,
    "Unemployed (thousands of people)", lineChart, { series: [{ data: re, color: C.comp, label: "Reentrants", cls: "c" }, { data: nw, color: C.text, width: 1.4, label: "New entrants", cls: "" }], yfmt: (v) => d3.format("~s")(v * 1000), vfmt: F.k, right: 84 });
}

// ----- edge tiles -----
function edgeTable(e) {
  const x = S.edges[e], a = x.fwdStats, b = x.backStats;
  const r12 = (f) => f.rate12ago == null ? "n/a" : F.rate(f.rate12ago, 2);
  return T("Both directions side by side", "", `<b>${a.from}→${a.to}</b>: ${a.plain.toLowerCase()}. <b>${b.from}→${b.to}</b>: ${b.plain.toLowerCase()}.`, (el) => {
    el.classList.add("flow");
    el.innerHTML = `<table class="t"><thead><tr><th></th><th>${a.from}→${a.to}</th><th>${b.from}→${b.to}</th></tr></thead><tbody>
      <tr><td>${refMonth}, thousands</td><td class="a">${F.k(a.level)}</td><td class="a">${F.k(b.level)}</td></tr>
      <tr><td>3-month average</td><td>${F.k(a.level3)}</td><td>${F.k(b.level3)}</td></tr>
      <tr><td>Transition rate</td><td class="a">${F.rate(a.rate, 2)}</td><td class="a">${F.rate(b.rate, 2)}</td></tr>
      <tr><td>2019 average rate</td><td>${F.rate(a.rate2019, 2)}</td><td>${F.rate(b.rate2019, 2)}</td></tr>
      <tr><td>Rate 12 months ago${a.rate12ago == null ? "<sup>*</sup>" : ""}</td><td>${r12(a)}</td><td>${r12(b)}</td></tr>
      <tr><td>Contribution to Δ rate</td><td>${F.pp(a.contrib)}</td><td>${F.pp(b.contrib)}</td></tr></tbody></table>${a.rate12ago == null ? `<p class="sub" style="margin-top:4px">* No October 2025 survey, so no flow that month.</p>` : ""}`;
  }, { noBig:true, snapshot: () => ({columns:["Measure",a.key,b.key],rows:[["Monthly flow (k)",a.level,b.level],["3-month mean flow (k)",a.level3,b.level3],["Transition rate (%)",100*a.rate,100*b.rate],["2019 mean rate (%)",100*a.rate2019,100*b.rate2019],["Year-ago rate (%)",a.rate12ago==null?null:100*a.rate12ago,b.rate12ago==null?null:100*b.rate12ago],["Contribution (pp)",a.contrib,b.contrib]]}) });
}
const inspector = document.getElementById("history-dialog");
const control = name => inspector.querySelector(`[name="${name}"]`);
const ranges = new Map();
let active, originalTile, historyScroll = 0;
function rangeOf(model) {
  return model.snapshot ? [S.month,S.month] : ranges.get(model.rangeKey) || model.initial;
}
function formatValue(model,v) {
  return Number.isFinite(v) ? (model.options.vfmt || d3.format(".2~f"))(v) : "No observation";
}
function timeTile(title,big,sub,unit,renderer,options,opts={}) {
  const series = renderer === barChart ? [{data:options.data,name:title}, ...(options.overlay ? [{...options.overlay,name:"3-month average"}] : [])] : options.series;
  const named = series.map(s=>({...s,name:s.name || (typeof s.label==="string" ? s.label : title)}));
  const data = named[0].data;
  const model = {title,unit,renderer,options,series:named,initial:opts.initial || [data[0].m,data.at(-1).m],
    primary:opts.primary || 0, rangeKey:opts.rangeKey || current+title, context:current, direction:opts.history, renderCompact:true};
  const range = rangeOf(model);
  if (opts.history || ranges.has(model.rangeKey)) {
    big = formatValue(model,named[model.primary].data.find(d=>d.m===range[1])?.v);
    sub = unit+" · "+range.map(m=>Hub.monthLabel(m,true)).join(" to ");
  }
  return T(title,big,sub,el=>drawTime(el,model,true,true),{...opts,model});
}
function clippedSeries(model) {
  const [start,end] = rangeOf(model);
  return model.series.map(s=>({...s,data:s.data.filter(d=>d.m>=start && d.m<=end)}));
}
function drawTime(el,model,interactive,compact=false) {
  const series = clippedSeries(model), data = series[0].data;
  const options = {...model.options,series,fullScale:!compact || !!model.direction,historyAxis:!compact || !!model.direction};
  let chart;
  if (model.renderer === barChart) {
    chart = barChart(el,{...options,data,overlay:series[1]});
  } else {
    chart = lineChart(el,options);
    if (data.length < 40) {
      for (const s of series) chart.g.selectAll(null).data(s.data.filter(d=>d.v!=null)).enter().append("circle")
        .attr("cx",d=>chart.x(d.date)).attr("cy",d=>chart.y(d.v)).attr("r",2.2).attr("fill",s.color);
    }
  }
  if (series.every(s=>s.data.every(d=>d.v==null))) chart.g.append("text").attr("class","lbl t").attr("x",chart.f.iw/2)
    .attr("y",chart.f.ih/3).attr("text-anchor","middle").text("No observations in this period");
  if (!interactive) return;
  const positions = data.map(d=>model.renderer===barChart ? chart.x(d.m)+chart.x.bandwidth()/2 : chart.x(d.date));
  const cursor = chart.g.append("line").attr("y2",chart.f.ih).attr("stroke",C.muted).attr("stroke-dasharray","2 3").style("display","none");
  const tip = document.createElement("output");
  tip.className = "history-tip"; tip.hidden = true;
  el.append(tip);
  el.tabIndex = 0;
  if (el.tagName !== "BUTTON") el.setAttribute("role","group");
  el.setAttribute("aria-label",model.title + ". Use the left and right arrows to inspect months.");
  let index = data.length - 1, pinned = false;
  function show(i) {
    index = Math.max(0, Math.min(data.length - 1, i));
    const d = data[index], x = positions[index];
    cursor.attr("x1",x).attr("x2",x).style("display",null);
    tip.textContent = [Hub.monthLabel(d.m,true), ...series.map(s => (series.length > 1 ? s.name + " " : "") + formatValue(model,s.data[index].v))].join(" · ");
    tip.hidden = false;
    tip.style.left = Math.max(0, Math.min(el.clientWidth - tip.offsetWidth,x + chart.f.m.l - tip.offsetWidth/2)) + "px";
  }
  function hide() { pinned = false; tip.hidden = true; cursor.style("display","none"); }
  function pointerIndex(e) {
    const x = d3.pointer(e,chart.g.node())[0];
    return d3.bisectCenter(positions,x);
  }
  el.onpointermove = e => { if (!pinned && e.pointerType !== "touch") show(pointerIndex(e)); };
  el.onpointerleave = () => { if (!pinned) hide(); };
  el.onclick = e => { e.stopPropagation(); pinned = true; show(pointerIndex(e)); };
  el.onfocus = () => show(index);
  el.onblur = hide;
  el.onkeydown = e => {
    if (e.key === "Escape" && !tip.hidden) { e.preventDefault(); e.stopPropagation(); hide(); }
    if (["ArrowLeft","ArrowRight","Home","End"].includes(e.key)) {
      e.preventDefault(); show(e.key === "Home" ? 0 : e.key === "End" ? data.length-1 : index + (e.key === "ArrowRight" ? 1 : -1));
    }
  };
}

function rateTile(f) {
  const data = f.rateSeries(M[0]).map(d=>({...d,v:d.v==null ? null : 100*d.v}));
  const start = data.findIndex(d=>d.v!=null);
  return timeTile(f.label,"","","Monthly transition probability (%)",lineChart,{
    series:[{data:data.slice(start),label:false,color:C.comp}],right:16,monthlyAxis:true,
    vfmt:v=>F.pct(v,2),yfmt:v=>d3.format(".3~f")(v)+"%",refs:[{v:100*f.rate2019,label:"2019 average"}]
  },{history:f.key,rangeKey:"transition-"+[f.from,f.to].sort().join(""),initial:[M[L-11],M[L]]});
}
function openChart(tile,model) {
  originalTile=tile; active=model; historyScroll=scrollY;
  if (model.matrix) matrixEnd=S.month;
  setHistoryDrawerOpen(false);
  historyExportBar?.close();
  historyExportBar?.setStatus("");
  inspector.showModal(); drawInspector();
}
function sourceLine(model) {
  const missing = model.snapshot ? 0 : clippedSeries(model)[0].data.filter(d=>d.v==null).length;
  const ces = /payroll|hourly earnings/i.test(model.title);
  return `BLS, ${ces ? "Current Employment Statistics" : "Current Population Survey"}, seasonally adjusted. ${missing ? missing+" missing month"+(missing===1?"":"s")+" in this series. " : ""}Mike Konczal.`;
}
function displayCell(value) {
  if (value == null) return "N/A";
  return typeof value === "number" ? d3.format(",.2~f")(value) : value;
}
const historyDrawer = document.getElementById("history-drawer");
const historyDrawerToggle = document.getElementById("history-drawer-toggle");
const historyDirectCsv = document.getElementById("history-direct-csv");
const historyFilterNote = document.getElementById("history-filter-note");
const historyResetBtn = document.getElementById("history-reset-btn");

function setHistoryDrawerOpen(open) {
  if (!historyDrawer || !historyDrawerToggle) return;
  historyDrawer.hidden = !open;
  historyDrawerToggle.setAttribute("aria-expanded", String(open));
  historyDrawerToggle.textContent = open ? "Hide options" : "Dates / CSV";
}

function drawRangeControls(model) {
  const host = inspector.querySelector("[data-range-controls]");
  host.replaceChildren();
  if (model.snapshot && !model.matrix) {
    host.hidden = true;
    historyFilterNote.hidden = true;
    historyResetBtn.hidden = true;
    return;
  }
  host.hidden = false;
  if (model.matrix) {
    const available = M.slice(matrixWindow - 1).slice().reverse();
    const sel = document.createElement("select");
    sel.className = "history-select";
    sel.setAttribute("aria-label", "Ending month");
    for (const m of available) sel.append(new Option("Ending " + Hub.monthLabel(m, true), m, false, m === matrixEnd));
    sel.onchange = () => applyHistoryRange([sel.value, sel.value]);
    host.append(sel);
    const isCustom = matrixEnd !== S.month;
    historyFilterNote.textContent = isCustom ? "Ending " + Hub.monthLabel(matrixEnd, true) : "";
    historyFilterNote.hidden = !isCustom;
    historyResetBtn.hidden = !isCustom;
    if (isCustom) {
      const reset = document.createElement("button");
      reset.type = "button"; reset.className = "history-reset"; reset.textContent = "Reset";
      reset.onclick = () => applyHistoryRange([S.month, S.month]);
      host.append(reset);
    }
    return;
  }
  const months = model.series[0].data.map(d => d.m);
  const end = months.at(-1);
  const [curStart, curEnd] = rangeOf(model);
  const [defStart, defEnd] = model.initial;
  const presets = [];
  if (months.length > 12) presets.push({ label: "1Y", start: months.at(-12) });
  if (months.length > 36) presets.push({ label: "3Y", start: months.at(-36) });
  if (months.length > 60) presets.push({ label: "5Y", start: months.at(-60) });
  presets.push({ label: "Max", start: months[0] });
  let matchedPreset = null;
  for (const p of presets) {
    const on = curStart === p.start && curEnd === end;
    if (on) matchedPreset = p.label;
    const b = document.createElement("button");
    b.type = "button"; b.className = "history-btn" + (on ? " on" : "");
    b.setAttribute("aria-pressed", String(on));
    b.textContent = p.label;
    b.onclick = () => applyHistoryRange([p.start, end]);
    host.append(b);
  }
  const years = [...new Set(months.map(m => m.slice(0, 4)))];
  const sel = document.createElement("select");
  sel.className = "history-select";
  sel.setAttribute("aria-label", "Start year");
  sel.append(new Option("Start year…", ""));
  for (const y of years) sel.append(new Option("Since " + y, y));
  if (!matchedPreset && curEnd === end) {
    const firstInYr = months.find(m => m.startsWith(curStart.slice(0, 4) + "-"));
    if (firstInYr === curStart) sel.value = curStart.slice(0, 4);
  }
  sel.onchange = () => {
    if (!sel.value) { ranges.delete(model.rangeKey); render("resize"); drawInspector(); return; }
    const start = months.find(m => m.startsWith(sel.value + "-"));
    if (start) applyHistoryRange([start, end]);
  };
  host.append(sel);
  const isCustom = curStart !== defStart || curEnd !== defEnd;
  const customLabel = matchedPreset || (sel.value ? "Since " + sel.value : `${Hub.monthLabel(curStart, true)} – ${Hub.monthLabel(curEnd, true)}`);
  historyFilterNote.textContent = isCustom ? customLabel : "";
  historyFilterNote.hidden = !isCustom;
  historyResetBtn.hidden = !isCustom;
  if (isCustom) {
    const reset = document.createElement("button");
    reset.type = "button"; reset.className = "history-reset"; reset.textContent = "Reset";
    reset.onclick = () => { ranges.delete(model.rangeKey); render("resize"); drawInspector(); };
    host.append(reset);
  }
}
function drawInspector() {
  const model = active, range = rangeOf(model);
  const plot = inspector.querySelector(".history-large");
  inspector.querySelector("h2").textContent = model.title;
  inspector.querySelector(".history-unit").textContent = model.unit;
  inspector.querySelector(".history-source").textContent = sourceLine(model);
  inspector.querySelector(".history-month").textContent = Hub.monthLabel(range[1]);
  drawRangeControls(model);
  const hasDrawer = !model.snapshot || Boolean(model.matrix);
  historyDrawerToggle.hidden = !hasDrawer;
  historyDirectCsv.hidden = hasDrawer;
  if (!hasDrawer) setHistoryDrawerOpen(false);
  historyExportBar?.setVideoVisible(!model.snapshot && Boolean(window.MacroDeskVideo));
  plot.replaceChildren(); plot.className = "body history-large";
  if (model.snapshot) {
    plot.removeAttribute("tabindex"); plot.removeAttribute("role"); plot.removeAttribute("aria-label");
    plot.onfocus=plot.onblur=plot.onkeydown=plot.onclick=plot.onpointermove=plot.onpointerleave=null;
    inspector.querySelector(".history-headline").textContent = "";
    inspector.querySelector(".history-unit").innerHTML = model.summary;
    plot.classList.add("snapshot-large");
    if (model.matrix) {
      inspector.querySelector(".history-month").textContent=Hub.monthLabel(matrixEnd);
      drawMatrixDetail(plot);
    } else model.draw(plot);
    return;
  }
  const visible = clippedSeries(model);
  const primary = visible[model.primary || 0];
  inspector.querySelector(".history-headline").textContent = formatValue(model,primary.data.at(-1).v);
  if (visible.length > 1) inspector.querySelector(".history-month").textContent = primary.name+" · "+Hub.monthLabel(range[1]);
  drawTime(plot,model,true);
}
function applyHistoryRange(range) {
  if (active.matrix) {
    if (M.indexOf(range[1]) < matrixWindow-1) {
      inspector.querySelector(".history-error").textContent="Choose an ending month within the available history.";
      return;
    }
    matrixEnd=range[1]; inspector.querySelector(".history-error").textContent=""; drawInspector(); return;
  }
  const months = active.series[0].data.map(d=>d.m);
  if (!range.every(m=>months.includes(m)) || range[0]>range[1]) {
    inspector.querySelector(".history-error").textContent = `Choose months from ${Hub.monthLabel(months[0],true)} to ${Hub.monthLabel(months.at(-1),true)}, with the start first.`;
    return;
  }
  inspector.querySelector(".history-error").textContent = "";
  ranges.set(active.rangeKey,range);
  render("resize"); drawInspector();
}
control("close").onclick = ()=>inspector.close();
inspector.onclose = ()=>{
  setHistoryDrawerOpen(false);
  historyExportBar?.close();
  historyExportBar?.setStatus("");
  originalTile?.querySelector(".history-open, .chart-title-open")?.focus({preventScroll:true});
  window.scrollTo({top:historyScroll,behavior:"instant"});
};
function exportName(model) {
  if (model.matrix) return "labor-transition-matrix_"+matrixEnd+"_"+matrixWindow+"mo";
  return ["labor",model.context,model.title.toLowerCase().replace(/[^a-z0-9]+/g,"-").replace(/-$/,""),...rangeOf(model)].filter(Boolean).join("_");
}
function saveHistory(blob,filename) {
  const a=document.createElement("a"),url=URL.createObjectURL(blob);
  a.href=url;a.download=filename;a.click();setTimeout(()=>URL.revokeObjectURL(url),1000);
}
function runHistoryCsvExport() {
  let columns,rows;
  if (active.snapshot) {
    ({columns,rows}=active.snapshot());
    if (active.matrix) {
      columns=[...columns,"ending_month","window_months","observed_months"];
      const count=Hub.completeMatrixMonths(M.indexOf(matrixEnd),matrixWindow).length;
      rows=rows.map(r=>[...r,matrixEnd,matrixWindow,count]);
    }
  } else {
    const series=clippedSeries(active);
    columns=["month",...series.map(s=>s.name+" · "+active.unit),...(active.options.refs || []).map(r=>r.label)];
    rows=series[0].data.map((d,i)=>[d.m,...series.map(s=>s.data[i].v),...(active.options.refs || []).map(r=>r.v)]);
    if (active.direction) {
      columns=["month","direction","monthly_transition_rate_pct_sa","mean_2019_pct"];
      rows=rows.map(r=>[r[0],active.direction,...r.slice(1)]);
    }
  }
  const csv=d3.csvFormatRows([[...columns,"release_month","run_id"],...rows.map(r=>[...r,S.month,Hub.meta.run_id])]);
  saveHistory(new Blob([csv+"\n"],{type:"text/csv"}),exportName(active)+".csv");
}
control("csv").onclick = runHistoryCsvExport;
historyDirectCsv.onclick = runHistoryCsvExport;
historyDrawerToggle.onclick = () => setHistoryDrawerOpen(historyDrawer.hidden);
historyResetBtn.onclick = () => {
  if (!active) return;
  if (active.matrix) {
    applyHistoryRange([S.month, S.month]);
  } else {
    ranges.delete(active.rangeKey);
    render("resize");
    drawInspector();
  }
};

function laborYSpec(model) {
  const unit = String(model.unit || "");
  if (model.direction) return { suffix: "%", decimals: 2, tick_decimals: 1 };
  if (/percentage points/i.test(unit)) return { suffix: " pp", decimals: 2, tick_decimals: 1, signed: true };
  if (/\(%\)/.test(unit)) {
    const isSigned = /growth|change/i.test(model.title + " " + unit);
    return { suffix: "%", decimals: 1, tick_decimals: isSigned ? 0 : 1, signed: isSigned };
  }
  if (/thousands/i.test(unit)) {
    const isSigned = /change|net/i.test(model.title + " " + unit);
    return { suffix: "k", decimals: 0, tick_decimals: 0, signed: isSigned, zero: model.renderer === barChart };
  }
  if (/weeks/i.test(unit)) return { suffix: " wk", decimals: 1, tick_decimals: 0 };
  return { decimals: 1, tick_decimals: 0 };
}

function buildLaborVideoSpec(model, titleOverride) {
  if (!model || model.snapshot) return null;
  const visible = clippedSeries(model);
  if (!visible.length || !visible[0].data.length) return null;
  const isBar = model.renderer === barChart;
  const hasOverlay = isBar && visible.length > 1;
  const type = (isBar && !hasOverlay) ? "column" : "line";
  const series = visible.map((s, idx) => ({
    key: "s" + idx,
    label: s.name || model.title,
    color: hasOverlay ? (idx === 0 ? "#0f5c66" : "#d55e00") : (s.color || (idx === 0 ? "#0f5c66" : "#16191d")),
    mark: (hasOverlay && idx === 0) ? "bar" : undefined
  }));
  const data = visible[0].data.map((d, i) => {
    const row = { date: d.m + "-01" };
    visible.forEach((s, idx) => { row["s" + idx] = s.data[i] ? s.data[i].v : null; });
    return row;
  });
  const range = rangeOf(model);
  const spec = {
    id: exportName(model),
    type,
    title: titleOverride || model.title,
    subtitle: `${model.unit} · ${range.map(m => Hub.monthLabel(m, true)).join(" to ")}`,
    caption: sourceLine(model),
    series,
    data,
    y: laborYSpec(model)
  };
  if (isBar && !hasOverlay) spec.diverging_colors = ["#0f5c66", "#d55e00"];
  if (model.options && Array.isArray(model.options.refs) && model.options.refs.length) {
    spec.ref_lines = model.options.refs.map(r => ({ value: r.v, label: r.label }));
  }
  return spec;
}

async function runHistoryPngExport(title, mode) {
  const model = active;
  const button = control("png");
  if (button) button.disabled = true;
  inspector.querySelector(".history-error").textContent = "";
  const snapshotGraphic = model.snapshot && inspector.querySelector(".history-large svg");
  const grid = model.snapshot && !snapshotGraphic ? model.snapshot() : null;
  const filename = exportName(model) + ".png";
  const period = rangeOf(model).map(m => Hub.monthLabel(m, true)).join(" to ");
  const caption = sourceLine(model);
  const subtitle = model.matrix
    ? "Average monthly transition probabilities · " + matrixPeriod()
    : model.unit + " · " + (model.snapshot ? S.monthLabel : period);
  const host = document.createElement("div");
  host.className = "history-export";
  document.body.append(host);
  try {
    let opts;
    if (grid) {
      const tableW = Math.max(1200, grid.columns.length * 165);
      const rowStep = 34;
      const bodyH = 44 + grid.rows.length * rowStep + 12;
      opts = {
        title,
        subtitle,
        caption,
        filename,
        width: tableW,
        bodyHeight: bodyH,
        drawBody(g, x, y, plotW) {
          const first = Math.min(plotW * 0.40, 380);
          const rest = (plotW - first) / Math.max(1, grid.columns.length - 1);
          [grid.columns, ...grid.rows].forEach((row, i) => {
            const ry = y + 26 + rowStep * i;
            g.font = (i === 0 ? "600 " : "400 ") + "15px Jost, Arial, sans-serif";
            g.fillStyle = i === 0 ? "#4e5c5e" : "#16191d";
            row.forEach((v, j) => {
              g.textAlign = j ? "right" : "left";
              const cx = j ? x + first + rest * j : x;
              g.fillText(displayCell(v), cx, ry, (j ? rest : first) - 10);
            });
            if (i === 0) {
              g.strokeStyle = "#d2dfe0";
              g.lineWidth = 1;
              g.beginPath();
              g.moveTo(x, ry + 10);
              g.lineTo(x + plotW, ry + 10);
              g.stroke();
            }
          });
          g.textAlign = "left";
        }
      };
    } else {
      if (snapshotGraphic) model.draw(host);
      else drawTime(host, model, false);
      const svg = host.querySelector("svg");
      if (!svg) throw new Error("No chart SVG");
      svg.setAttribute("width", host.clientWidth);
      svg.setAttribute("height", host.clientHeight);
      const legend = !model.snapshot && Array.isArray(model.series) && model.series.length > 1
        ? model.series.filter(s => s && s.label).map(s => ({ label: s.label, color: s.color }))
        : [];
      opts = {
        title,
        subtitle,
        caption,
        legend,
        svg,
        inlineStyles: true,
        scaleToPlotWidth: true,
        filename
      };
    }
    return await (mode === "copy" ? MacroDeskPng.copyPng(opts) : MacroDeskPng.exportPng(opts));
  } finally {
    host.remove();
    if (button) button.disabled = false;
  }
}

const historyExportBar = MacroDeskPng.attachExportBar({
  toolsEl: document.getElementById("history-footer-tools"),
  insertBefore: historyDrawerToggle,
  pngBtnName: "png",
  statusEl: inspector.querySelector(".history-error"),
  getDefaultTitle: () => active ? active.title : "",
  getContextKey: () => active ? active.context + "|" + active.title : "",
  onExport: ({ title, mode }) => runHistoryPngExport(title, mode),
  onVideo: ({ title, triggerBtn, onTitleChange }) => {
    if (!active || active.snapshot || !window.MacroDeskVideo) return;
    const spec = buildLaborVideoSpec(active, title);
    if (spec && MacroDeskVideo.isEligible(spec)) {
      MacroDeskVideo.openVideoDialog(spec, { title, triggerBtn, onTitleChange });
    }
  }
});


function levelsTile(e) {
  const x = S.edges[e], a = x.fwdStats, b = x.backStats;
  return timeTile("Monthly flows, both directions", "",
    `Thousands a month, SA. ${a.from}→${a.to} <b>${F.k(a.level)}</b>, ${b.from}→${b.to} <b>${F.k(b.level)}</b>.`,
    "Flow (thousands of people)", lineChart, { series: [{ data: levelSeries(a.key), color: C.comp, label: `${a.from}→${a.to}`, cls: "c" }, { data: levelSeries(b.key), color: C.text, width: 1.4, label: `${b.from}→${b.to}`, cls: "" }],
      yfmt: (v) => d3.format("~s")(v * 1000), vfmt: F.k, right: 50 }, { noBig: true });
}
function netTile(e) {
  const x = S.edges[e], a = x.fwdStats, b = x.backStats;
  const data = seriesFrom((i) => D.series[a.key][i] != null && D.series[b.key][i] != null ? D.series[a.key][i] - D.series[b.key][i] : null).map((d) => ({ ...d }));
  return timeTile(`Net flow, ${a.from}→${a.to} minus ${b.from}→${b.to}`, F.signedK(x.net),
    `Thousands, SA. 3-mo avg ${F.signedK(x.net3)}; 2019 avg ${F.signedK(x.net2019)}.`,
    "Net flow (thousands of people)", barChart, { data, yfmt: (v) => v + "k", vfmt: F.signedK });
}
function contribNowTile(e) {
  const x = S.edges[e], a = x.fwdStats, b = x.backStats;
  const rows = [
    { label: `${a.from}→${a.to}, ${refMonth}`, v: a.contrib, ref: a.contrib2019, txt: F.pp(a.contrib), color: C.accent },
    { label: "3-month average", v: a.contrib3, ref: a.contrib2019, txt: F.pp(a.contrib3), lcls: "" },
    { label: `${b.from}→${b.to}, ${refMonth}`, v: b.contrib, ref: b.contrib2019, txt: F.pp(b.contrib), color: C.accent },
    { label: "3-month average", v: b.contrib3, ref: b.contrib2019, txt: F.pp(b.contrib3), lcls: "" },
    { label: "Net of both", v: x.contribNet, txt: F.pp(x.contribNet), color: C.text },
  ];
  return T("Contribution to the change in unemployment rate", F.pp(x.contribNet),
    `Percentage points, SA. Tick: 2019 avg.`,
    (el) => hbars(el, rows, { labelW: Math.min(130, el.clientWidth * 0.4), right: 54 }), {unit:"Contribution to the unemployment rate change (percentage points)", snapshot: () => ({columns:["Flow","Contribution (pp)","2019 mean (pp)"],rows:rows.map((r,i)=>[i===1?a.key+" 3-month average":i===3?b.key+" 3-month average":r.label,r.v,r.ref])})});
}
function contribHistTile(e) {
  const x = S.edges[e], a = x.fwdStats, b = x.backStats;
  const net = seriesFrom((i) => D.contrib[a.key][i] != null && D.contrib[b.key][i] != null ? D.contrib[a.key][i] + D.contrib[b.key][i] : null);
  return timeTile("Net contribution since 2019", F.pp(x.contribNet),
    `Percentage points of monthly rate change, ${a.from}→${a.to} plus ${b.from}→${b.to}.`,
    "Contribution (percentage points)", lineChart, { series: [{ data: net, color: C.comp }], yfmt: (v) => d3.format("~f")(v), vfmt: (v) => F.pp(v), refs: [{ v: a.contrib2019 + b.contrib2019, label: "2019 average" }] });
}
function originTile(e) {
  const x = S.edges[e];
  const A = Hub.NODES[x.a], B = Hub.NODES[x.b];
  return twinTile("Origin pools", "", `Rates divide each flow by the origin stock the month before. Thousands, SA.`,
    { label: `${A.label}: <b>${F.people(S.nodes[x.a].stock)}</b>`, data: seriesFrom((i) => D.series[x.a][i]), yfmt: (v) => d3.format(".3~s")(v * 1000), vfmt: F.people },
    { label: `${B.label}: <b>${F.people(S.nodes[x.b].stock)}</b>`, data: seriesFrom((i) => D.series[x.b][i]), yfmt: (v) => d3.format(".3~s")(v * 1000), vfmt: F.people });
}

// Slot order: 0-2 left column (top to bottom), 3-4 under the triangle, 5-7 right column.
function tilesFor(sel) {
  if (!sel) return [payrollsTile(), revisionsTile(), reasonsTile(), contribTile(), matrixTile(sel), urTile(), primeTile(), wagesTile()];
  if (sel.type === "node") {
    const n = sel.key;
    if (n === "E") return [stockTile("E"), flowsTile("E"), industryDetailTile(), null, payrollsTile(), epopTile(), wagesTile(), matrixTile(sel)];
    if (n === "U") return [stockTile("U"), flowsTile("U"), matrixTile(sel), durationTile(), reasonsTile(), urTile(), sahmTile(), groupsTile()];
    return [stockTile("N"), flowsTile("N"), matrixTile(sel), routesTile("exit"), routesTile("entry"), partTile(), primeLfprTile(), entrantsTile()];
  }
  const x = S.edges[sel.key];
  return [edgeTable(sel.key), rateTile(x.fwdStats), rateTile(x.backStats), netTile(sel.key), matrixTile(sel), levelsTile(sel.key), contribHistTile(sel.key), contribNowTile(sel.key)];
}

function fillTile(tile, t) {
  const inner = tile.querySelector(".inner");
  inner.innerHTML = `<h2>${t.title}</h2>${t.noBig ? "" : `<div class="big">${t.big}</div>`}${t.noSub || !t.sub ? "" : `<p class="sub">${t.sub}</p>`}<div class="body"></div>`;
  tile.setAttribute("aria-label", t.title);
  const body = inner.querySelector(".body");
  tile.classList.remove("inspectable");
  delete tile.dataset.history;
  tile.removeAttribute("tabindex");
  if (t.history) {
    tile.dataset.history = t.history;
    tile.tabIndex = -1;
  }
  requestAnimationFrame(() => {
    if (!body.isConnected) return;
    if (t.model && !t.snapshot && t.model.renderCompact) {
      const button = document.createElement("button");
      button.type = "button"; button.className = "body history-open";
      body.replaceWith(button);
      drawTime(button,t.model,true,true);
      button.setAttribute("aria-label", "Open "+t.title.toLowerCase()+" chart. Use left and right arrows to inspect months.");
      button.onclick = () => openChart(tile,t.model);
    } else {
      t.draw(body);
    }
    if (t.model || t.snapshot) {
      const model = t.model || {title:t.title, matrix:t.matrix, snapshot:t.snapshot, draw:t.draw, summary:t.sub, unit:t.unit || "Release snapshot", context:current};
      tile.classList.add("inspectable");
      let opener = tile.querySelector(".history-open");
      if (!opener) {
        opener = document.createElement("button");
        tile.querySelector("h2").replaceChildren(opener);
        opener.className = "chart-title-open";
        opener.textContent = t.title;
        opener.onclick = () => openChart(tile,model);
      }
      opener.setAttribute("aria-haspopup","dialog");
      opener.setAttribute("aria-controls","history-dialog");
    }
    if (t.history && pendingHistory === t.history) focusHistory(t.history);
  });
}

const VALID = { node: ["E", "U", "N"], edge: ["EU", "UN", "EN"] };
function parse() {
  const m = location.hash.slice(1).match(/^(node|edge)=(\w+)$/);
  return m && VALID[m[1]].includes(m[2]) ? { type: m[1], key: m[2] } : null;
}
function go(sel) {
  if (sel) { const h = "#" + sel.type + "=" + sel.key; if (location.hash !== h) location.hash = h; else render(true); }
  else { history.pushState(null, "", location.pathname + location.search); render(true); }
}
let current = undefined;
function render(animate) {
  const sel = parse();
  const key = sel ? sel.type + sel.key : "";
  if (pendingHistory && (sel?.type !== "edge" || ![sel.key, sel.key[1] + sel.key[0]].includes(pendingHistory))) pendingHistory = null;
  document.body.classList.toggle("sel", !!sel);
  document.body.classList.toggle("employed", key === "nodeE");
  document.querySelector('#selection').textContent = sel ? (sel.type === 'node' ? S.nodes[sel.key].label : S.edges[sel.key].label) : S.monthLabel;
  window.dispatchEvent(new CustomEvent('wall-layout', { detail: animate }));
  if (sel && animate === true) document.querySelector('.stage').scrollIntoView({block:'nearest'});
  if (key === current && animate !== "resize") return;
  const changed = current !== undefined && key !== current;
  current = key;
  const tiles = [...document.querySelectorAll(".tile[data-slot]")];
  const content = tilesFor(sel);
  // Stagger by distance from the clicked element so the swap radiates outward from it.
  let origin = document.querySelector(".stage");
  const tgt = sel && document.querySelector(`[data-hub-target="${sel.type}-${sel.key}"]`);
  const ob = (tgt || origin).getBoundingClientRect(), ox = ob.left + ob.width / 2, oy = ob.top + ob.height / 2;
  const order = tiles.map((t) => { const b = t.getBoundingClientRect(); return Math.hypot(b.left + b.width / 2 - ox, b.top + b.height / 2 - oy); });
  const rank = order.map((d, j) => [d, j]).sort((a, b) => a[0] - b[0]).map((x) => x[1]);
  tiles.forEach((tile, j) => {
    clearTimeout(tile.fillTimer); clearTimeout(tile.endTimer); tile.classList.remove("swap");
    const t = content[+tile.dataset.slot];
    tile.hidden = !t;
    if (!t) return;
    if (!changed || reduce || animate === "resize") { fillTile(tile, t); return; }
    const d = rank.indexOf(j) * 70;
    tile.classList.remove("swap"); void tile.offsetWidth;
    tile.style.setProperty("--d", d + "ms");
    tile.classList.add("swap");
    tile.fillTimer = setTimeout(() => fillTile(tile, t), d + 170);
    tile.endTimer = setTimeout(() => tile.classList.remove("swap"), d + 560);
  });
}
const motionPreference = matchMedia("(prefers-reduced-motion: reduce)");
const motionButton = document.getElementById("motion");
function pauseFlow(paused) {
  document.body.classList.toggle("flow-paused", paused);
  motionButton.textContent = paused ? "Play flow" : "Pause flow";
}
pauseFlow(motionPreference.matches);
motionPreference.addEventListener("change", event => pauseFlow(event.matches));
motionButton.onclick = () => pauseFlow(!document.body.classList.contains("flow-paused"));
document.addEventListener('click', event => {
  if (event.target.closest('dialog, .history-open')) return;
  if (event.target.closest('[data-hub-target], [data-go], button, a, #release-details')) return;
  const chartButton = event.target.closest('.tile')?.querySelector('.history-open, .chart-title-open');
  if (chartButton) { chartButton.click(); return; }
  if (!parse() || window.getSelection()?.toString()) return;
  go(null);
});
window.addEventListener('hashchange', () => render(true));
window.addEventListener('keydown', e=>{if(e.key==='Escape' && !document.querySelector('dialog[open]') && parse() && !document.querySelector('#release-details:popover-open')) go(null);});
let rt; window.addEventListener("resize", () => { clearTimeout(rt); rt = setTimeout(() => { render("resize"); if (inspector.open) drawInspector(); }, 120); });
(document.fonts ? document.fonts.ready : Promise.resolve()).then(() => render(false));
})();
