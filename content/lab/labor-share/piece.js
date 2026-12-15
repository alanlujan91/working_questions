/* Labor's Share of Income — Working Questions Data Visualization Lab.
   Part 1: UMD engine (tested against R/measures.R via tests/measures.test.cjs).
   Part 2: Quarterly interactive visualization with Concept A explore strip, Pro/Con Q&A, and Quick Builder. */
(function (root, factory) {
  if (typeof module === 'object' && module.exports) module.exports = factory();
  else root.LaborShare = factory();
})(typeof self !== 'undefined' ? self : this, function () {
  'use strict';

  const DEFAULTS = {
    num: 'comp',
    scope: 'nonfin',
    props: 'share',
    corpadj: 'none',
    housing: 'in',
    dep: 'net',
    ipp: 'capitalized',
    taxes: 'capital',
    income: 'gdp'
  };

  const isProfit = ch => ch.num === 'profits_pre' || ch.num === 'profits_post';
  const isEconomyWide = ch => ch.scope === 'total' || ch.scope === 'private';

  const CHOICES = [
    {
      id: 'num',
      q: 'What slice of income are you measuring?',
      debate: 'Total compensation includes employer-paid health insurance, pensions, and payroll taxes alongside wages. Comparing total pay against cash wages—or switching to corporate profits before and after taxes—shows where the post-1980 shifts happened.',
      options: [
        {
          v: 'comp', label: 'Total worker compensation', who: 'Wages, salaries & employer benefits',
          pro: 'Counts everything employers pay for labor: paychecks plus employer-paid health insurance, retirement contributions, and payroll taxes.',
          con: 'Rising employer health care costs can prop up total compensation even when take-home paychecks lag behind output.'
        },
        {
          v: 'wages', label: 'Wages and salaries only', who: 'Excludes employer benefits & payroll taxes',
          pro: 'Tracks the cash paychecks workers actually receive, isolating wage trends from rising employer health insurance premiums.',
          con: 'Leaves out real non-wage compensation like health coverage, 401(k) matches, and employer Social Security taxes.'
        },
        {
          v: 'profits_pre', label: 'Corporate profits (before tax)', who: 'Domestic profits with IVA & CCAdj',
          pro: 'Shows how much of domestic income goes to corporate capital before tax-law changes—the direct profit-side counterpart to payroll.',
          con: 'Leaves out non-corporate capital income (rent, net interest, proprietors’ capital) and does not show how corporate tax cuts boosted retained earnings.'
        },
        {
          v: 'profits_post', label: 'Corporate profits (after tax)', who: 'Domestic profits after corporate income taxes',
          pro: 'Measures what corporations and shareholders actually keep after federal and state corporate taxes, capturing post-1980 tax reductions.',
          con: 'Blends shifts in market power or productivity with legislative changes in corporate tax rates.'
        }
      ]
    },
    {
      id: 'scope',
      q: 'Which part of the economy are we splitting?',
      debate: 'Measure the whole domestic economy, strip out general government (which books zero profit by accounting convention), or focus strictly on corporations to avoid guesses about self-employment and housing.',
      options: [
        {
          v: 'total', label: 'The whole economy', who: 'All domestic output',
          pro: 'Counts every worker and every sector, answering the economy-wide distribution question directly.',
          con: 'Mixes market businesses with government (which books no profit) and forces judgment calls on self-employment and housing.'
        },
        {
          v: 'private', label: 'Private economy only', who: 'Excludes general government',
          pro: 'Removes general government—whose output is valued at cost with zero profit—so public-sector expansions or contractions do not tilt the ratio.',
          con: 'Leaves out teachers, firefighters, and other public workers, and wartime government swings reshape 1940s baselines.'
        },
        {
          v: 'corporate', label: 'Corporations only', who: 'BEA Table 1.14 corporate value added',
          pro: 'No self-employed income to split and no imputed homeowner rent. Every dollar is cleanly recorded as payroll or corporate return.',
          con: 'Covers only half to three-fifths of GDP, and that share grew as businesses incorporated, so shifts in business form can move the line.'
        },
        {
          v: 'nonfin', label: 'Nonfinancial corporations only', who: 'Excludes banks & insurers',
          pro: 'Drops finance and insurance, whose output is largely interest margins and fees that are hard to measure cleanly.',
          con: 'Covers an even smaller slice of the economy and drops a sector where both very high pay and large profits are concentrated.'
        }
      ]
    },
    {
      id: 'props',
      q: 'A self-employed plumber owns her van. How much of her income is pay?',
      economyOnly: true,
      laborOnly: true,
      debate: 'Proprietors’ income blends an owner’s work with the return on their tools or business. Counting more of it as pay raises labor’s share today, but raises the 1940s and 1950s even more, when family farms and small shops were far more common.',
      options: [
        {
          v: 'share', label: 'Same split as everyone else', who: 'Proportional split (Karabarbounis 2024)',
          pro: 'Assumes self-employed businesses split income between labor and capital like the rest of the economy, avoiding arbitrary wage guesses.',
          con: 'Because proprietors drop out of the ratio, the long-run decline of family farms and independent shops cannot move the line.'
        },
        {
          v: 'wage', label: 'Same pay as payroll workers (annual)', who: 'Headcount approximation to BLS method',
          pro: 'Credits each unincorporated self-employed worker with average payroll pay, approximating the headline BLS imputation.',
          con: 'Uses headcounts rather than BLS’s hours-worked adjustment, and values 1948 farm work at factory pay. Uses annual CPS counts through 2025.'
        },
        {
          v: 'most', label: 'Three-quarters is pay', who: 'Smith, Yagan, Zidar & Zwick (2019)',
          pro: 'Tax-return research finds about three-quarters of pass-through business profit reflects the owner’s own work and human capital.',
          con: 'Critics (Bhandari & McGrattan 2021) argue much of that profit is a return on accumulated “sweat equity” business capital rather than current wages—and the 75% estimate comes from modern pass-through owners, not 1948 farms.'
        },
        {
          v: 'half', label: 'Half is pay, half is profit', who: '50/50 rule of thumb',
          pro: 'A transparent middle ground that avoids extreme assumptions in either direction.',
          con: 'Arbitrary: the true split is very different for a capital-heavy family farm than for a solo consulting practice.'
        },
        {
          v: 'capital', label: 'None: count it all as profit', who: 'Lower bound',
          pro: 'The strictest accounting rule: only formal employee paychecks count as labor income.',
          con: 'A plumber’s income is mostly her work, not her van. Counting none of it as pay understates labor’s share.'
        },
        {
          v: 'labor', label: 'All of it: count it all as pay', who: 'Upper bound',
          pro: 'Treats unincorporated self-employment as work, which most of it is.',
          con: 'Ignores the van, the farm, and the shop entirely, treating all sole-proprietor and partnership capital as wages.'
        }
      ]
    },
    {
      id: 'housing',
      q: 'Should the housing sector—including imputed homeowner rent—be in the denominator?',
      economyOnly: true,
      debate: 'National accounts count both landlord rent and the rent homeowners implicitly pay themselves as housing value added. Matthew Rognlie (2015) argued that rising housing values drove most of the long-run rise in capital’s net share.',
      options: [
        {
          v: 'in', label: 'Keep housing in', who: 'Standard national accounts',
          pro: 'A house is real capital earning a real return, and rising home equity is part of how capital’s slice of national income grew.',
          con: 'Most of housing value added is imputed homeowner rent that no one writes a check for, making it sensitive to BEA rent estimates.'
        },
        {
          v: 'out', label: 'Exclude housing sector (annual)', who: 'Rognlie (2015); BEA Table 7.4.5',
          pro: 'Strips out owner- and tenant-occupied housing so land scarcity and home prices do not obscure what is happening in the rest of the economy. Annual through 2025.',
          con: 'Leaves out a major share of household wealth and real housing costs that families actually pay.'
        }
      ]
    },
    {
      id: 'dep',
      q: 'Machines and software wear out. Subtract depreciation from the pie?',
      debate: 'Modern economies rely more on computers and software that wear out quickly than on factories that last decades. Subtracting depreciation (“net” income) shrinks the pie to what workers and owners can actually consume or save.',
      options: [
        {
          v: 'net', label: 'Net (subtract depreciation)', who: 'Piketty; Rognlie; Bridgman',
          pro: 'Nobody can spend worn-out equipment; net income is the pie that workers and owners actually divide.',
          con: 'Depreciation is modeled rather than directly observed, so net measures carry more estimation error.'
        },
        {
          v: 'gross', label: 'Gross (keep depreciation in)', who: 'Standard GDP denominator',
          pro: 'Worn-out equipment uses real resources, firms make decisions on gross output, and gross income avoids modeled depreciation rates.',
          con: 'Fast-depreciating computers and software inflate capital’s gross slice without making owners richer.'
        }
      ]
    },
    {
      id: 'ipp',
      q: 'Should software and R&D count as investment or a business cost?',
      economyOnly: true,
      debate: 'Before 1999, BEA treated software and R&D as routine business expenses. Today it counts them as capital investment, adding them to GDP and capital income. Koh, Santaeulàlia-Llopis, and Zheng (2020) showed that this revision explains a large share of the measured post-1980 drop.',
      options: [
        {
          v: 'capitalized', label: 'Investment (current BEA rules)', who: 'BEA since 1999/2013',
          pro: 'Software, patents, and research generate revenue for years just like physical machines, so they belong in capital.',
          con: 'Capitalizing in-house software and R&D adds the value of those created assets to GDP and gross operating surplus without changing recorded wages, mechanically diluting labor’s share.'
        },
        {
          v: 'expensed', label: 'Business cost (pre-1999 rules)', who: 'Koh, Santaeulàlia-Llopis & Zheng (2020)',
          pro: 'Shows how much of the measured drop came from an accounting revision rather than a change in paychecks.',
          con: 'Treating durable software platforms like office supplies hides real capital that companies built and profit from. Requires Gross income.'
        }
      ]
    },
    {
      id: 'taxes',
      q: 'Sales and property taxes sit on top of market prices. Keep them in the denominator?',
      debate: 'Taxes on production and imports (less subsidies)—mainly sales, excise, and property taxes—sit between market-price output and factor incomes paid to workers and owners.',
      options: [
        {
          v: 'capital', label: 'Keep in denominator (market prices)', who: 'Plain GDP / BEA net value added',
          pro: 'Simplest denominator—measures the share of total market-price output, and matches BEA’s published nonfinancial corporate net value added.',
          con: 'A state sales-tax or property-tax hike pushes the denominator up and lowers the measured share even if wages and profits did not budge.'
        },
        {
          v: 'split', label: 'Subtract off the top (factor cost)', who: 'Proportional split',
          pro: 'Sales and property taxes go to government rather than workers or owners, so removing them leaves the factor-income pie being split.',
          con: 'Assumes labor and capital effectively bear indirect taxes in exact proportion to their income shares.'
        }
      ]
    },
    {
      id: 'income',
      q: 'Measure total output by spending (GDP) or by incomes earned (GDI)?',
      economyOnly: true,
      quickOnly: true,
      debate: 'In theory, total spending (GDP) equals total income (GDI). In practice they differ by a small statistical discrepancy, which nudges the ratio slightly in individual quarters.',
      options: [
        {
          v: 'gdp', label: 'Spending side (GDP)', who: 'Headline denominator',
          pro: 'The standard denominator everyone recognizes and cites.',
          con: 'Pairs income-side pay or profits on top with spending-side output on the bottom, so the statistical discrepancy creeps in.'
        },
        {
          v: 'gdi', label: 'Income side (GDI)', who: 'Income-side purists',
          pro: 'Takes both numerator and denominator from the exact same income accounts.',
          con: 'In practice it barely moves the long-run trend.'
        }
      ]
    },
    {
      id: 'corpadj',
      q: 'Do tax rules and stock pay hide some corporate wages?',
      laborOnly: true,
      debate: 'Two common critiques from the academic literature: S-corp owner-managers can book labor pay as corporate profit to save on payroll taxes, and some stock-based pay sits outside W-2 payroll. Both lower measured payroll in corporations and in the economy as a whole. (Values are AI-estimated from the literature and public data.)',
      options: [
        {
          v: 'none', label: 'None (published BEA payroll)', who: 'Unadjusted national accounts',
          pro: 'Sticks strictly to observed national accounts without layering external microdata assumptions on top.',
          con: 'Leaves out any owner-manager pay booked as S-corp profit and any qualified or deferred equity grants missing from W-2 payroll.'
        },
        {
          v: 'scorp', label: 'Add estimated disguised S-corp wages', who: 'Smith, Yagan, Zidar & Zwick (2022)',
          pro: 'After the 1986 tax reform, S-corp owners had a strong incentive to label wages as profit; using confidential IRS tax records, Smith et al. (2022) estimate $99B in disguised wages by 2017.',
          con: 'C-corp owners have the opposite tax incentive to book profits as deductible wages, so C-to-S switchers reflect both distortions—and their IRS sample ends in 2017, before the corporate tax cut. Values here are a rough AI estimate extrapolating from their 2017 figure.'
        },
        {
          v: 'equity', label: 'Add estimated missing equity-based pay', who: 'Eisfeldt, Falato & Xiaolan (2022)',
          pro: 'Qualified stock options (ISOs) and deferred grants sit partly outside W-2 payroll; using public SEC and Compustat filings, Eisfeldt et al. (2022) estimate missing equity pay shrinks the post-1980 BEA manufacturing drop by 20%.',
          con: 'Covers public manufacturing firms only through 2019, and BEA already counts exercised non-qualified options and vested RSUs on W-2s. Values here are a rough AI estimate extrapolating from their paper.'
        },
        {
          v: 'both', label: 'Add both estimated adjustments', who: 'S-corp wages + missing equity pay',
          pro: 'Tests both critiques together—and even with both added, labor’s share still drops sharply after 2000 and after 2020.',
          con: 'Combines two external microdata adjustments—one from confidential IRS records (through 2017) and one from public manufacturing filings (through 2019)—as rough AI estimates rather than raw national accounts.'
        }
      ]
    }
  ];

  function blocked(ch) {
    if (isEconomyWide(ch) && ch.dep === 'net' && ch.ipp === 'expensed')
      return 'Net of depreciation with R&D expensed needs depreciation on intellectual property alone, which the NIPA flat files do not carry.';
    return null;
  }

  function active(ch, includeQuickOnly) {
    return CHOICES.filter(c => {
      if (c.quickOnly && !includeQuickOnly) return false;
      if (c.economyOnly && !isEconomyWide(ch)) return false;
      if (c.laborOnly && isProfit(ch)) return false;
      return true;
    }).map(c => c.id);
  }

  function applyCorpAdj(yearsOrX, baseR, effD, corpR, corpD, corpadj) {
    if (corpadj === 'none') return baseR;
    const out = baseR.slice();
    const meanInYear = (arr, yr) => {
      let sum = 0, cnt = 0;
      for (let i = 0; i < yearsOrX.length; i++) {
        if (Math.floor(yearsOrX[i]) === yr && Number.isFinite(arr[i])) { sum += arr[i]; cnt++; }
      }
      return cnt ? sum / cnt : NaN;
    };
    if (corpadj === 'scorp' || corpadj === 'both') {
      const d17 = meanInYear(corpD, 2017);
      if (Number.isFinite(d17) && d17 > 0) {
        const s17 = 99 / d17;
        for (let i = 0; i < out.length; i++) {
          if (!Number.isFinite(out[i])) continue;
          const scale = (corpD === effD) ? 1 : (corpD[i] / effD[i]);
          if (!Number.isFinite(scale)) continue;
          const ramp = Math.min(1, Math.max(0, (yearsOrX[i] - 1986) / (2017 - 1986)));
          out[i] += s17 * ramp * scale;
        }
      }
    }
    if (corpadj === 'equity' || corpadj === 'both') {
      const b80 = meanInYear(corpR, 1980), b19 = meanInYear(corpR, 2019);
      if (Number.isFinite(b80) && Number.isFinite(b19)) {
        const eq19 = 0.20 * Math.max(0, b80 - b19);
        for (let i = 0; i < out.length; i++) {
          if (!Number.isFinite(out[i])) continue;
          const scale = (corpD === effD) ? 1 : (corpD[i] / effD[i]);
          if (!Number.isFinite(scale)) continue;
          const ramp = Math.min(1, Math.max(0, (yearsOrX[i] - 1980) / (2019 - 1980)));
          out[i] += eq19 * ramp * scale;
        }
      }
    }
    return out;
  }

  function compute(data, choices) {
    const ch = Object.assign({}, DEFAULTS, choices || {});
    const why = blocked(ch); if (why) throw new Error(why);
    const S = data.series, n = data.years.length, out = new Array(n);
    const g = k => S[k];
    if (!isEconomyWide(ch)) {
      const p = ch.scope === 'corporate' ? 'c_' : 'nfc_';
      const baseR = new Array(n), baseD = new Array(n);
      for (let i = 0; i < n; i++) {
        const v = k => { const x = g(k)[i]; return x === null || x === undefined ? NaN : x; };
        let Y = v(p + 'gva');
        const Tx = v(p + 'tax'), CFC = v(p + 'cfc');
        if (ch.dep === 'net') Y -= CFC;
        const D = ch.taxes === 'split' ? Y - Tx : Y;
        const N = ch.num === 'comp' ? v(p + 'comp')
          : ch.num === 'wages' ? v(p + 'wages')
          : ch.num === 'profits_pre' ? v(p + 'prof_pre')
          : v(p + 'prof_post');
        baseD[i] = D;
        baseR[i] = N / D;
      }
      const adj = isProfit(ch) ? baseR : applyCorpAdj(data.years, baseR, baseD, baseR, baseD, ch.corpadj);
      for (let i = 0; i < n; i++) out[i] = Number.isFinite(adj[i]) ? adj[i] : null;
      return out;
    }
    const baseR = new Array(n), effD = new Array(n), corpR = new Array(n), corpD = new Array(n);
    for (let i = 0; i < n; i++) {
      const v = k => { const x = g(k)[i]; return x === null || x === undefined ? NaN : x; };
      let r;
      if (isProfit(ch)) {
        let Y = ch.income === 'gdp' ? v('gdp') : v('gdi');
        let P = ch.num === 'profits_pre' ? v('c_prof_pre') : v('c_prof_post');
        let Tx = v('tax') - v('sub'), CFC = v('cfc');
        if (ch.housing === 'out') { Y -= v('h_gva'); Tx -= v('h_tax') - v('h_sub'); CFC -= v('h_cfc'); P -= v('h_prof'); }
        if (ch.scope === 'private') { Y -= v('g_gva'); CFC -= v('g_gva') - v('g_comp'); }
        if (ch.ipp === 'expensed') Y -= v('ipp_priv');
        if (ch.dep === 'net') Y -= CFC;
        const D = ch.taxes === 'split' ? Y - Tx : Y;
        r = P / D;
        effD[i] = D;
      } else {
        let Y = ch.income === 'gdp' ? v('gdp') : v('gdi');
        let L = ch.num === 'comp' ? v('comp') : v('wages');
        let Tx = v('tax') - v('sub'), PI = v('prop'), CFC = v('cfc');
        let WS = v('ws_nonag') + v('ws_ag'); const SE = v('se_nonag') + v('se_ag');
        if (ch.housing === 'out') {
          Y -= v('h_gva');
          L -= ch.num === 'comp' ? v('h_comp') : v('h_comp') * (v('wages') / v('comp'));
          Tx -= v('h_tax') - v('h_sub');
          PI -= v('h_prop');
          CFC -= v('h_cfc');
        }
        if (ch.scope === 'private') {
          Y -= v('g_gva');
          L -= ch.num === 'comp' ? v('g_comp') : v('g_wages');
          CFC -= v('g_gva') - v('g_comp');
          WS -= v('ws_gov');
        }
        if (ch.ipp === 'expensed') Y -= v('ipp_priv');
        if (ch.dep === 'net') Y -= CFC;
        const D = ch.taxes === 'split' ? Y - Tx : Y;
        r = ch.props === 'share' ? L / (D - PI)
          : ch.props === 'wage' ? L * (1 + SE / WS) / D
          : ch.props === 'capital' ? L / D
          : ch.props === 'half' ? (L + 0.5 * PI) / D
          : ch.props === 'most' ? (L + 0.75 * PI) / D
          : (L + PI) / D;
        effD[i] = D;
        let cY = ch.dep === 'net' ? v('c_gva') - v('c_cfc') : v('c_gva');
        const cD = ch.taxes === 'split' ? cY - v('c_tax') : cY;
        const cN = ch.num === 'comp' ? v('c_comp') : v('c_wages');
        corpD[i] = cD;
        corpR[i] = cN / cD;
      }
      baseR[i] = r;
    }
    const adj = isProfit(ch) ? baseR : applyCorpAdj(data.years, baseR, effD, corpR, corpD, ch.corpadj);
    for (let i = 0; i < n; i++) out[i] = Number.isFinite(adj[i]) ? adj[i] : null;
    return out;
  }

  function window_(years, vals, from, to) {
    const xs = [], ys = [];
    years.forEach((y, i) => { if (y >= from && y <= to && vals[i] !== null) { xs.push(y); ys.push(vals[i]); } });
    return { xs, ys };
  }
  function linear(xs, ys) {
    const n = xs.length, mx = xs.reduce((a, b) => a + b, 0) / n, my = ys.reduce((a, b) => a + b, 0) / n;
    let sxy = 0, sxx = 0; for (let i = 0; i < n; i++) { sxy += (xs[i] - mx) * (ys[i] - my); sxx += (xs[i] - mx) ** 2; }
    const b = sxy / sxx; return { slope: b, intercept: my - b * mx, fit: xs.map(x => my + b * (x - mx)) };
  }
  function hp(ys, lambda) {
    const n = ys.length; if (n < 4) return ys.slice();
    const A = Array.from({ length: n }, () => new Float64Array(n));
    for (let i = 0; i < n; i++) A[i][i] = 1;
    for (let t = 0; t < n - 2; t++) { const idx = [t, t + 1, t + 2], w = [1, -2, 1];
      for (let a = 0; a < 3; a++) for (let b = 0; b < 3; b++) A[idx[a]][idx[b]] += lambda * w[a] * w[b]; }
    const y = Float64Array.from(ys);
    for (let c = 0; c < n; c++) { for (let r = c + 1; r < Math.min(n, c + 3); r++) { const f = A[r][c] / A[c][c]; if (!f) continue;
        for (let k = c; k < Math.min(n, c + 3); k++) A[r][k] -= f * A[c][k]; y[r] -= f * y[c]; } }
    const x = new Float64Array(n);
    for (let r = n - 1; r >= 0; r--) { let s = y[r]; for (let k = r + 1; k < Math.min(n, r + 3); k++) s -= A[r][k] * x[k]; x[r] = s / A[r][r]; }
    return Array.from(x);
  }
  function change(years, vals, from, to, method) {
    const { xs, ys } = window_(years, vals, from, to);
    if (xs.length < 2) return null;
    if (method === 'linear') { const l = linear(xs, ys); return (l.fit[l.fit.length - 1] - l.fit[0]) * 100; }
    if (method === 'hp') { const t = hp(ys, 100); return (t[t.length - 1] - t[0]) * 100; }
    return (ys[ys.length - 1] - ys[0]) * 100;
  }

  /* =========================================================
     Part 2: Browser Page (only runs when DOM is present)
     ========================================================= */
  if (typeof document !== 'undefined' && document.getElementById('ls-app')) {
    const COMP_A = JSON.parse(document.getElementById('components-data').textContent);
    const COMP_Q = JSON.parse(document.getElementById('quarterly-data').textContent);
    const META = JSON.parse(document.getElementById('metadata-data').textContent);
    const BLS = JSON.parse(document.getElementById('bls-data').textContent);

    const parseQuarter = qStr => {
      const y = +qStr.slice(0, 4), q = +qStr.slice(5);
      return { x: y + (q - 1) * 0.25, label: y + ' Q' + q };
    };

    const needsAnnual = ch => isEconomyWide(ch) && (ch.housing === 'out' || (!isProfit(ch) && ch.props === 'wage'));

    function resolveChoice(base, id, val) {
      const next = Object.assign({}, base, { [id]: val });
      let autoNote = null;
      if (blocked(next)) {
        if (id === 'ipp' && val === 'expensed') {
          next.dep = 'gross';
          autoNote = 'Switches to Gross';
        } else if (id === 'dep' && val === 'net') {
          next.ipp = 'capitalized';
          autoNote = 'Switches R&D to Investment';
        } else {
          next.ipp = 'capitalized';
        }
      }
      return { ch: next, autoNote };
    }

    function computeSeries(choices) {
      const ch = Object.assign({}, DEFAULTS, choices || {});
      if (blocked(ch)) ch.ipp = 'capitalized';

      if (!needsAnnual(ch)) {
        const S = COMP_Q.series, qs = COMP_Q.quarters, pts = [];
        if (!isEconomyWide(ch)) {
          const p = ch.scope === 'corporate' ? 'c_' : 'nfc_';
          const n = qs.length, xs = new Array(n), labels = new Array(n), baseR = new Array(n), baseD = new Array(n);
          for (let i = 0; i < n; i++) {
            const v = k => { const x = S[k][i]; return x === null || x === undefined ? NaN : x; };
            const pq = parseQuarter(qs[i]);
            xs[i] = pq.x; labels[i] = pq.label;
            let Y = v(p + 'gva');
            const Tx = v(p + 'tax'), CFC = v(p + 'cfc');
            if (ch.dep === 'net') Y -= CFC;
            const D = ch.taxes === 'split' ? Y - Tx : Y;
            const N = ch.num === 'comp' ? v(p + 'comp')
              : ch.num === 'wages' ? v(p + 'wages')
              : ch.num === 'profits_pre' ? v(p + 'prof_pre')
              : v(p + 'prof_post');
            baseD[i] = D;
            baseR[i] = N / D;
          }
          const adj = isProfit(ch) ? baseR : applyCorpAdj(xs, baseR, baseD, baseR, baseD, ch.corpadj);
          for (let i = 0; i < n; i++) {
            if (Number.isFinite(adj[i])) pts.push({ x: xs[i], y: adj[i] * 100, label: labels[i] });
          }
          return { pts, freq: 'quarterly' };
        }
        const n = qs.length, xs = new Array(n), labels = new Array(n);
        const baseR = new Array(n), effD = new Array(n), corpR = new Array(n), corpD = new Array(n);
        for (let i = 0; i < n; i++) {
          const v = k => { const x = S[k][i]; return x === null || x === undefined ? NaN : x; };
          const pq = parseQuarter(qs[i]);
          xs[i] = pq.x; labels[i] = pq.label;
          let r;
          if (isProfit(ch)) {
            let Y = ch.income === 'gdp' ? v('gdp') : v('gdi');
            const P = ch.num === 'profits_pre' ? v('c_prof_pre') : v('c_prof_post');
            let Tx = v('tax') - v('sub'), CFC = v('cfc');
            if (ch.scope === 'private') { Y -= v('g_gva'); CFC -= v('g_gva') - v('g_comp'); }
            if (ch.ipp === 'expensed') Y -= v('ipp_priv');
            if (ch.dep === 'net') Y -= CFC;
            const D = ch.taxes === 'split' ? Y - Tx : Y;
            r = P / D;
            effD[i] = D;
          } else {
            let Y = ch.income === 'gdp' ? v('gdp') : v('gdi');
            let L = ch.num === 'comp' ? v('comp') : v('wages');
            let Tx = v('tax') - v('sub'), PI = v('prop'), CFC = v('cfc');
            if (ch.scope === 'private') {
              Y -= v('g_gva');
              L -= ch.num === 'comp' ? v('g_comp') : v('g_wages');
              CFC -= v('g_gva') - v('g_comp');
            }
            if (ch.ipp === 'expensed') Y -= v('ipp_priv');
            if (ch.dep === 'net') Y -= CFC;
            const D = ch.taxes === 'split' ? Y - Tx : Y;
            r = ch.props === 'share' ? L / (D - PI)
              : ch.props === 'capital' ? L / D
              : ch.props === 'half' ? (L + 0.5 * PI) / D
              : ch.props === 'most' ? (L + 0.75 * PI) / D
              : (L + PI) / D;
            effD[i] = D;
            const cY = ch.dep === 'net' ? v('c_gva') - v('c_cfc') : v('c_gva');
            const cD = ch.taxes === 'split' ? cY - v('c_tax') : cY;
            const cN = ch.num === 'comp' ? v('c_comp') : v('c_wages');
            corpD[i] = cD;
            corpR[i] = cN / cD;
          }
          baseR[i] = r;
        }
        const adj = isProfit(ch) ? baseR : applyCorpAdj(xs, baseR, effD, corpR, corpD, ch.corpadj);
        for (let i = 0; i < n; i++) {
          if (Number.isFinite(adj[i])) pts.push({ x: xs[i], y: adj[i] * 100, label: labels[i] });
        }
        return { pts, freq: 'quarterly' };
      }

      const vals = compute(COMP_A, ch);
      const pts = [];
      COMP_A.years.forEach((yr, i) => {
        if (vals[i] !== null) pts.push({ x: yr + 0.5, y: vals[i] * 100, label: String(yr) });
      });
      return { pts, freq: 'annual' };
    }

    const SERIES_BLS = BLS.quarterly.map(d => ({ x: d[0] + (d[1] - 1) * 0.25, y: d[2], label: d[0] + ' Q' + d[1] }));
    // BEA nonfinancial corporate net labor share (net of depreciation only: nfc_comp / (nfc_gva - nfc_cfc))
    const SERIES_NFC_NET = computeSeries({ num: 'comp', scope: 'nonfin', dep: 'net', taxes: 'capital' }).pts;

    const changeOver = (pts, startYear) => {
      const f = pts.filter(p => p.x >= startYear);
      if (f.length < 2) return null;
      return { first: f[0], last: f[f.length - 1], diff: f[f.length - 1].y - f[0].y };
    };
    const fmtSigned = n => (n >= 0 ? '+' : '−') + Math.abs(n).toFixed(1) + ' pp';
    const activeQs = (ch, includeQuickOnly) => {
      const ids = new Set(active(ch, includeQuickOnly));
      return CHOICES.filter(q => ids.has(q.id));
    };

    const ownMeasureName = (ch, freq) => {
      const base = ch.num === 'profits_pre' ? 'Corporate profits (pre-tax)'
        : ch.num === 'profits_post' ? 'Corporate profits (after-tax)'
        : ch.num === 'wages' ? 'Your measure (wages only)'
        : 'Your measure';
      return freq === 'annual' ? `${base} (annual)` : base;
    };

    const activeAnims = new WeakMap();

    function computeYDomain(series, startYear) {
      const visible = series.filter(s => s.show !== false);
      const allPts = [];
      visible.forEach(s => s.pts.forEach(p => { if (p.x >= startYear) allPts.push(p.y); }));

      let yMin, yMax;
      if (allPts.length) {
        const rawMin = Math.min(...allPts), rawMax = Math.max(...allPts);
        const spanY = rawMax - rawMin;
        const roundStep = spanY <= 14 ? 2 : 5;
        yMin = Math.floor((rawMin - (spanY <= 14 ? 1 : 2.5)) / roundStep) * roundStep;
        if (rawMin >= 0 && yMin < 0) yMin = 0;
        yMax = Math.ceil((rawMax + (spanY <= 14 ? 1 : 2.5)) / roundStep) * roundStep;
        if (yMax - yMin < (spanY <= 14 ? 8 : 15)) { yMax += roundStep; }
      } else {
        yMin = 50; yMax = 75;
      }
      const rangeY = yMax - yMin;
      const step = rangeY > 30 ? 10 : (rangeY <= 14 ? 2 : 5);
      return { yMin, yMax, step };
    }

    function drawChart(svgEl, opts) {
      if (activeAnims.has(svgEl)) {
        cancelAnimationFrame(activeAnims.get(svgEl));
        activeAnims.delete(svgEl);
      }

      const W = 960, H = 370;
      const pad = { top: 20, right: 190, bottom: 32, left: 44 };
      const startYear = opts.startYear || 1980;
      const endYear = 2026.75;
      const plotW = W - pad.left - pad.right;
      const plotH = H - pad.top - pad.bottom;

      const visible = opts.series.filter(s => s.show !== false);
      const { yMin, yMax, step } = computeYDomain(opts.series, startYear);

      const sx = x => pad.left + ((x - startYear) / (endYear - startYear)) * plotW;
      const sy = y => pad.top + ((yMax - y) / (yMax - yMin)) * plotH;

      const NS = svgEl.namespaceURI;
      const el = (tag, attrs, text) => {
        const n = document.createElementNS(NS, tag);
        if (attrs) Object.keys(attrs).forEach(k => n.setAttribute(k, attrs[k]));
        if (text !== undefined) n.textContent = text;
        return n;
      };

      svgEl.setAttribute('viewBox', `0 0 ${W} ${H}`);
      svgEl.replaceChildren();

      const clipId = 'clip-ls-main';
      const defs = el('defs');
      const clip = el('clipPath', { id: clipId });
      const clipRect = el('rect', {
        x: pad.left, y: pad.top - 8,
        width: opts.animate ? 0 : plotW + 10,
        height: plotH + 16
      });
      clip.appendChild(clipRect);
      defs.appendChild(clip);
      svgEl.appendChild(defs);

      for (let y = Math.ceil(yMin / step) * step; y <= yMax; y += step) {
        const py = sy(y);
        svgEl.appendChild(el('line', { x1: pad.left, y1: py, x2: W - pad.right, y2: py, stroke: '#e6eeee', 'stroke-width': 1 }));
        svgEl.appendChild(el('text', { x: pad.left - 8, y: py + 4, 'text-anchor': 'end', fill: '#4e5c5e', 'font-size': 12.5, 'font-family': 'Jost, Arial, sans-serif' }, y + '%'));
      }

      const span = 2026 - startYear;
      const xStep = span > 20 ? 10 : 5;
      const firstTick = Math.ceil(startYear / xStep) * xStep;
      for (let yr = firstTick; yr <= 2025; yr += xStep) {
        const px = sx(yr);
        svgEl.appendChild(el('line', { x1: px, y1: H - pad.bottom, x2: px, y2: H - pad.bottom + 5, stroke: '#4e5c5e', 'stroke-width': 1 }));
        svgEl.appendChild(el('text', { x: px, y: H - pad.bottom + 20, 'text-anchor': 'middle', fill: '#4e5c5e', 'font-size': 12.5, 'font-family': 'Jost, Arial, sans-serif' }, String(yr)));
      }
      svgEl.appendChild(el('line', { x1: pad.left, y1: H - pad.bottom, x2: W - pad.right, y2: H - pad.bottom, stroke: '#16191d', 'stroke-width': 1.2 }));

      // Two-step plateau averages: {startYear}–00 (startYear..end) and 06–19 (2006..end),
      // both extending to the right edge with compact right-margin labels so the plot area stays completely clear.
      const avgFrom = startYear < 2000 ? startYear : 1980;
      const shortYr = y => String(y).slice(-2);
      const rightItems = [];
      const addPlateau = (s, xStart, sampleFrom, sampleTo, labelText, dash, opacity) => {
        const sample = s.pts.filter(p => p.x >= sampleFrom && p.x < sampleTo + 1);
        if (sample.length < 2) return;
        const avg = sample.reduce((acc, p) => acc + p.y, 0) / sample.length;
        const py = sy(avg);
        if (py < pad.top || py > H - pad.bottom) return;
        const x1 = sx(Math.max(startYear, xStart));
        const x2 = W - pad.right;
        if (x2 <= x1 + 8) return;
        svgEl.appendChild(el('line', {
          x1, y1: py, x2, y2: py,
          stroke: s.color, 'stroke-width': 2.0, 'stroke-dasharray': dash, 'stroke-opacity': opacity
        }));
        rightItems.push({
          kind: 'avg',
          rawY: py,
          y: py,
          halfTop: 8,
          halfBot: 8,
          x: W - pad.right + 12,
          color: s.color,
          text: `${labelText}: ${avg.toFixed(1)}%`
        });
      };

      visible.forEach(s => {
        if (!s.showAvg) return;
        if (startYear < 2000) {
          addPlateau(s, startYear, avgFrom, 2000, `${shortYr(avgFrom)}–00`, '3 4', 0.72);
        } else {
          addPlateau(s, startYear, 1980, 2000, '80–00', '3 4', 0.72);
        }
        if (startYear <= 2018) {
          addPlateau(s, Math.max(startYear, 2006), 2006, 2019, '06–19', '6 4', 0.78);
        }
      });

      const lineGroup = el('g', { 'clip-path': `url(#${clipId})` });
      svgEl.appendChild(lineGroup);

      const labels = [];
      visible.forEach(s => {
        const pts = s.pts.filter(p => p.x >= startYear);
        if (!pts.length) return;
        const d = pts.map((p, i) => (i ? 'L' : 'M') + sx(p.x).toFixed(1) + ',' + sy(p.y).toFixed(1)).join(' ');
        lineGroup.appendChild(el('path', {
          d, fill: 'none', stroke: s.color,
          'stroke-width': s.bold ? 3.0 : (s.muted ? 2.0 : 2.8),
          'stroke-opacity': s.muted ? 0.4 : 1,
          'stroke-linejoin': 'round', 'stroke-linecap': 'round'
        }));

        const last = pts[pts.length - 1];
        const endX = sx(last.x);
        const endDot = el('circle', {
          cx: endX, cy: sy(last.y), r: s.bold ? 4 : (s.muted ? 3 : 4),
          fill: s.color, 'fill-opacity': s.muted ? 0.5 : 1,
          opacity: opts.animate ? 0 : 1
        });
        if (opts.animate) endDot.classList.add('fade-end');
        svgEl.appendChild(endDot);

        const item = {
          kind: 'series',
          rawY: sy(last.y),
          y: sy(last.y),
          halfTop: 15,
          halfBot: 17,
          x: W - pad.right + 12,
          endX,
          name: s.label,
          val: last.y.toFixed(1) + '%',
          color: s.color,
          bold: !!s.bold,
          muted: !!s.muted,
          endDot,
          shown: !opts.animate
        };
        labels.push(item);
        rightItems.push(item);
      });

      // Unified collision resolution across all right-margin labels (series endpoints + plateau averages)
      rightItems.sort((a, b) => a.rawY - b.rawY);
      const padGap = 4;
      for (let i = 1; i < rightItems.length; i++) {
        const prev = rightItems[i - 1], cur = rightItems[i];
        const minSep = prev.halfBot + cur.halfTop + padGap;
        if (cur.y - prev.y < minSep) cur.y = prev.y + minSep;
      }
      const maxRightY = H - pad.bottom - 10;
      if (rightItems.length && rightItems[rightItems.length - 1].y + rightItems[rightItems.length - 1].halfBot > maxRightY) {
        rightItems[rightItems.length - 1].y = maxRightY - rightItems[rightItems.length - 1].halfBot;
        for (let i = rightItems.length - 2; i >= 0; i--) {
          const cur = rightItems[i], next = rightItems[i + 1];
          const minSep = cur.halfBot + next.halfTop + padGap;
          if (next.y - cur.y < minSep) cur.y = next.y - minSep;
        }
      }

      rightItems.forEach(item => {
        if (item.kind === 'avg') {
          if (Math.abs(item.y - item.rawY) > 5) {
            svgEl.appendChild(el('path', {
              d: `M${W - pad.right + 1},${item.rawY.toFixed(1)} L${W - pad.right + 9},${item.y.toFixed(1)}`,
              fill: 'none', stroke: item.color, 'stroke-width': 1, 'stroke-opacity': 0.55
            }));
          }
          svgEl.appendChild(el('text', {
            x: item.x, y: item.y + 4, fill: item.color,
            'font-size': 11.5, 'font-weight': 500, 'fill-opacity': 0.88,
            'font-family': 'Jost, Arial, sans-serif'
          }, item.text));
        } else {
          const targetOpacity = item.muted ? 0.55 : 1;
          const g = el('g', { opacity: opts.animate ? 0 : targetOpacity });
          if (opts.animate) g.classList.add('fade-end');
          g.appendChild(el('text', {
            x: item.x, y: item.y - 1, fill: item.color,
            'font-size': item.bold ? 13 : 12.5, 'font-weight': item.bold ? 700 : 600,
            'font-family': 'Jost, Arial, sans-serif'
          }, item.name));
          g.appendChild(el('text', {
            x: item.x, y: item.y + 14, fill: item.bold ? '#16191d' : '#4e5c5e',
            'font-size': item.bold ? 13 : 12, 'font-weight': item.bold ? 600 : 400,
            'font-family': 'Jost, Arial, sans-serif'
          }, item.val));
          svgEl.appendChild(g);
          item.labelGroup = g;
          item.targetOpacity = targetOpacity;
        }
      });

      if (opts.animate) {
        const reduced = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
        const finishAll = () => {
          clipRect.setAttribute('width', plotW + 10);
          labels.forEach(lb => {
            lb.endDot.setAttribute('opacity', '1');
            lb.labelGroup.setAttribute('opacity', String(lb.targetOpacity));
            lb.shown = true;
          });
          if (opts.yearLiveEl) opts.yearLiveEl.textContent = `${startYear} Q1 – 2026 Q3`;
        };
        if (reduced) {
          finishAll();
        } else {
          const duration = 950;
          const startTime = performance.now();
          const tick = now => {
            const raw = Math.max(0, Math.min(1, (now - startTime) / duration));
            const eased = 1 - Math.pow(1 - raw, 2.0);
            const curW = Math.max(0, eased * (plotW + 10));
            clipRect.setAttribute('width', curW.toFixed(1));
            const curX = pad.left + curW;
            const curYr = Math.min(2026, Math.round(startYear + eased * (2026 - startYear)));
            if (opts.yearLiveEl) opts.yearLiveEl.textContent = raw < 1 ? String(curYr) : `${startYear} Q1 – 2026 Q3`;
            labels.forEach(lb => {
              if (!lb.shown && curX >= lb.endX - 2) {
                lb.endDot.setAttribute('opacity', '1');
                lb.labelGroup.setAttribute('opacity', String(lb.targetOpacity));
                lb.shown = true;
              }
            });
            if (raw < 1) activeAnims.set(svgEl, requestAnimationFrame(tick));
            else { finishAll(); activeAnims.delete(svgEl); }
          };
          activeAnims.set(svgEl, requestAnimationFrame(tick));
        }
      } else if (opts.yearLiveEl) {
        opts.yearLiveEl.textContent = `${startYear} Q1 – 2026 Q3`;
      }

      if (opts.readoutEl) {
        const guide = el('line', { x1: 0, y1: pad.top, x2: 0, y2: H - pad.bottom, stroke: '#16191d', 'stroke-width': 1, 'stroke-dasharray': '3 3', visibility: 'hidden' });
        svgEl.appendChild(guide);
        const hit = el('rect', { x: pad.left, y: pad.top, width: plotW, height: plotH, fill: 'transparent', style: 'cursor:crosshair' });
        svgEl.appendChild(hit);
        hit.addEventListener('mousemove', ev => {
          const rect = svgEl.getBoundingClientRect();
          const mx = ((ev.clientX - rect.left) / rect.width) * W;
          const rawX = startYear + ((mx - pad.left) / plotW) * (endYear - startYear);
          const snappedQ = Math.round(rawX * 4) / 4;
          const clamped = Math.max(startYear, Math.min(2026.5, snappedQ));
          const px = sx(clamped);
          guide.setAttribute('x1', px); guide.setAttribute('x2', px); guide.setAttribute('visibility', 'visible');
          const yr = Math.floor(clamped), qNum = Math.round((clamped - yr) * 4) + 1;
          const parts = [];
          visible.forEach(s => {
            let best = null, bestDist = 999;
            for (let i = 0; i < s.pts.length; i++) {
              const dist = Math.abs(s.pts[i].x - clamped);
              if (dist < bestDist) { bestDist = dist; best = s.pts[i]; }
            }
            if (best && bestDist <= 0.6) parts.push(`${s.label}: <strong>${best.y.toFixed(1)}%</strong>`);
          });
          opts.readoutEl.innerHTML = parts.length ? `<strong>${yr} Q${qNum}</strong> &nbsp; ${parts.join(' &nbsp; ')}` : '';
        });
        hit.addEventListener('mouseleave', () => {
          guide.setAttribute('visibility', 'hidden');
          opts.readoutEl.textContent = 'Hover across the chart to inspect quarterly values.';
        });
        opts.readoutEl.textContent = 'Hover across the chart to inspect quarterly values.';
      }
    }

    const state = {
      startYear: 1980,
      show: { bls: true, corp: true, own: false },
      panel: 'none',
      qaStep: 0,
      qaDone: false,
      choices: Object.assign({}, DEFAULTS)
    };

    const sel = document.getElementById('start-year');
    [1947, 1948, 1950, 1960, 1970, 1975, 1980, 1985, 1990, 1995, 2000, 2005, 2010, 2015, 2020].forEach(y => {
      const opt = document.createElement('option');
      opt.value = String(y); opt.textContent = String(y);
      if (y === 1980) opt.selected = true;
      sel.appendChild(opt);
    });

    function currentChartSeries() {
      const ownRes = computeSeries(state.choices);
      const ownActive = state.show.own;
      const profitMode = ownActive && isProfit(state.choices);
      const ownLabel = ownMeasureName(state.choices, ownRes.freq);
      return {
        ownRes, ownActive, profitMode, ownLabel,
        series: [
          { id: 'bls', label: 'BLS nonfarm business', color: '#0f5c66', pts: SERIES_BLS, show: !profitMode && state.show.bls, muted: ownActive, showAvg: !ownActive },
          { id: 'corp', label: 'BEA nonfin. corporate (net)', color: '#d55e00', pts: SERIES_NFC_NET, show: !profitMode && state.show.corp, muted: ownActive, showAvg: !ownActive },
          { id: 'own', label: ownLabel, color: '#16191d', pts: ownRes.pts, show: ownActive, bold: true, showAvg: ownActive }
        ]
      };
    }

    function buildExportMeta(ctx) {
      const ch = state.choices;
      const { ownRes, ownActive, profitMode, series } = ctx;
      const visible = series.filter(s => s.show !== false);

      let title;
      if (ownActive && ch.num === 'profits_pre') {
        title = ch.scope === 'nonfin' ? 'Nonfinancial Corporate Profits Share (Before Tax)'
          : ch.scope === 'corporate' ? 'Corporate Profits Share of Corporate Income (Before Tax)'
          : ch.scope === 'private' ? 'Corporate Profits Share of Private Income (Before Tax)'
          : 'Corporate Profits Share of Income (Before Tax)';
      } else if (ownActive && ch.num === 'profits_post') {
        title = ch.scope === 'nonfin' ? 'Nonfinancial Corporate Profits Share (After Tax)'
          : ch.scope === 'corporate' ? 'Corporate Profits Share of Corporate Income (After Tax)'
          : ch.scope === 'private' ? 'Corporate Profits Share of Private Income (After Tax)'
          : 'Corporate Profits Share of Income (After Tax)';
      } else if (ownActive && ch.num === 'wages') {
        title = 'Wages and Salaries Share of Income';
      } else if (ownActive) {
        title = 'Labor’s Share of Income';
      } else if (state.show.bls && !state.show.corp) {
        title = 'Labor’s Share of Income: BLS Nonfarm Business';
      } else if (!state.show.bls && state.show.corp) {
        title = 'Labor’s Share of Income: Nonfinancial Corporations';
      } else {
        title = 'Labor’s Share of Income';
      }

      let subtitle;
      if (!ownActive) {
        if (state.show.bls && !state.show.corp) {
          subtitle = 'Labor compensation as a percent of nonfarm business output, quarterly.';
        } else if (!state.show.bls && state.show.corp) {
          subtitle = 'Employee compensation as a percent of nonfinancial corporate net value added, quarterly.';
        } else {
          subtitle = 'Labor compensation as a percent of income, quarterly.';
        }
      } else {
        const numStr = ch.num === 'profits_pre' ? 'Before-tax corporate profits'
          : ch.num === 'profits_post' ? 'After-tax corporate profits'
          : ch.num === 'wages' ? 'Wages and salaries'
          : (isEconomyWide(ch) && ch.props !== 'capital') ? 'Labor compensation' : 'Employee compensation';

        let denomStr = ch.scope === 'nonfin'
          ? (ch.dep === 'net' ? 'nonfinancial corporate net' : 'nonfinancial corporate gross') + ' value added'
          : ch.scope === 'corporate'
          ? (ch.dep === 'net' ? 'corporate net' : 'corporate gross') + ' value added'
          : ch.scope === 'private'
          ? (ch.dep === 'net' ? 'net private ' : 'private ') + (ch.income === 'gdi' ? 'GDI' : 'GDP')
          : (ch.dep === 'net' ? 'net ' : '') + (ch.income === 'gdi' ? 'GDI' : 'GDP');
        if (ch.taxes === 'split') denomStr += ' at factor cost';

        const mods = [];
        if (isEconomyWide(ch) && ch.housing === 'out') mods.push('ex. housing');
        if (isEconomyWide(ch) && ch.ipp === 'expensed') mods.push('R&D expensed');
        if (isEconomyWide(ch) && !isProfit(ch)) {
          const propsMap = {
            share: 'proportional split',
            wage: 'payroll-wage self-emp.',
            most: '75% proprietors pay',
            half: '50% proprietors pay',
            capital: 'proprietors as profit',
            labor: 'proprietors as pay'
          };
          if (propsMap[ch.props]) mods.push(propsMap[ch.props]);
        }
        if (!isProfit(ch) && ch.corpadj !== 'none') {
          const adjMap = {
            scorp: '+ S-corp wages',
            equity: '+ equity pay',
            both: '+ S-corp & equity'
          };
          if (adjMap[ch.corpadj]) mods.push(adjMap[ch.corpadj]);
        }
        const modStr = mods.length ? ` (${mods.join(', ')})` : '';
        if (!profitMode && (state.show.bls || state.show.corp)) {
          const numLower = numStr.charAt(0).toLowerCase() + numStr.slice(1);
          subtitle = ownRes.freq === 'annual'
            ? `Your measure (annual): ${numLower} as a percent of ${denomStr}${modStr}.`
            : `Your measure: ${numLower} as a percent of ${denomStr}${modStr}, quarterly.`;
        } else {
          subtitle = `${numStr} as a percent of ${denomStr}${modStr}, ${ownRes.freq}.`;
        }
        if (subtitle.length > 118) {
          subtitle = subtitle
            .replace(/^Your measure(?: \(annual\))?: /i, m => m.includes('annual') ? 'Custom (annual): ' : 'Custom: ')
            .replace(' as a percent of ', ', % of ');
        }
      }

      const sources = [];
      const addSource = s => { if (sources.indexOf(s) < 0) sources.push(s); };
      if (!profitMode && state.show.bls) addSource('BLS Major Sector Productivity');
      if (ownActive && isEconomyWide(ch)) {
        addSource(ch.housing === 'out' ? 'BEA NIPA (incl. Table 7.4.5)' : 'BEA NIPA');
        if (!isProfit(ch) && ch.props === 'wage') addSource('BLS CPS');
      } else if ((!profitMode && state.show.corp) || (ownActive && !isEconomyWide(ch))) {
        addSource('BEA NIPA Table 1.14');
      }
      if (!sources.length) {
        addSource('BLS Major Sector Productivity');
        addSource('BEA NIPA Table 1.14');
      }
      const sourcesStr = sources.length === 1 ? sources[0]
        : sources.length === 2 ? `${sources[0]} and ${sources[1]}`
        : `${sources.slice(0, -1).join(', ')}, and ${sources[sources.length - 1]}`;

      const adjStr = (ownActive && ownRes.freq === 'annual')
        ? (!profitMode && (state.show.bls || state.show.corp)
          ? 'quarterly series seasonally adjusted; custom series annual through 2025'
          : 'annual through 2025')
        : 'seasonally adjusted';

      let caveat = '';
      if (ownActive && !isProfit(ch) && ch.corpadj !== 'none') {
        caveat = ch.corpadj === 'scorp' ? 'Includes estimated disguised S-corp wages.'
          : ch.corpadj === 'equity' ? 'Includes estimated missing equity pay.'
          : 'Includes estimated S-corp and equity pay adjustments.';
      }

      const baseCap = `${sourcesStr}, ${adjStr}.${caveat ? ' ' + caveat : ''}`;
      const hasAvg = visible.some(s => s.showAvg);
      const captionVideo = `${baseCap} Mike Konczal.`;
      const captionPng = `${baseCap}${hasAvg ? ' Dashed lines show period averages.' : ''} Mike Konczal.`;
      const captionPage = captionPng;

      const filenameBase = profitMode
        ? `corporate-profits-share_${state.startYear}${ownRes.freq === 'annual' ? '_annual' : ''}`
        : `labor-share_${state.startYear}${ownRes.freq === 'annual' && ownActive ? '_annual' : ''}`;

      const contextKey = !ownActive
        ? `bench:${state.show.bls ? 1 : 0}:${state.show.corp ? 1 : 0}`
        : `own:${ch.num}:${ch.scope}:${state.show.bls ? 1 : 0}:${state.show.corp ? 1 : 0}`;

      return { title, subtitle, captionPage, captionPng, captionVideo, filenameBase, contextKey };
    }

    function buildVideoSpec(title) {
      const ctx = currentChartSeries();
      const visible = ctx.series.filter(s => s.show !== false);
      if (!visible.length) return null;

      const meta = buildExportMeta(ctx);
      const { yMin, yMax, step } = computeYDomain(ctx.series, state.startYear);
      const y = {
        suffix: '%',
        decimals: 1,
        tick_decimals: 0,
        domain: [yMin, yMax],
        ticks: Math.round((yMax - yMin) / step) + 1
      };
      const series = visible.map(s => ({ key: s.id, label: s.label, color: s.color }));

      const allAnnual = visible.every(s => s.id === 'own') && ctx.ownRes.freq === 'annual';
      if (allAnnual) {
        const data = ctx.ownRes.pts
          .filter(p => Math.floor(p.x) >= state.startYear)
          .map(p => ({ date: `${Math.floor(p.x)}-01-01`, own: p.y }));
        return {
          id: meta.filenameBase,
          type: 'line',
          title: title || meta.title,
          subtitle: meta.subtitle,
          caption: meta.captionVideo,
          annual: true,
          quarterly: false,
          series,
          data,
          y
        };
      }

      const qToIso = x => {
        const yr = Math.floor(x + 1e-6);
        const q = Math.round((x - yr) * 4) + 1;
        const m = String((q - 1) * 3 + 1).padStart(2, '0');
        return `${yr}-${m}-01`;
      };

      const rowMap = new Map();
      const ensureRow = (x, iso) => {
        if (!rowMap.has(iso)) rowMap.set(iso, { x, row: { date: iso } });
        return rowMap.get(iso).row;
      };

      visible.forEach(s => {
        if (s.id === 'own' && ctx.ownRes.freq === 'annual') return;
        s.pts.forEach(p => {
          if (p.x < state.startYear) return;
          const iso = qToIso(p.x);
          ensureRow(p.x, iso)[s.id] = p.y;
        });
      });

      const hasAnnualOwn = visible.some(s => s.id === 'own') && ctx.ownRes.freq === 'annual';
      let maxAnnualIso = '';
      if (hasAnnualOwn) {
        ctx.ownRes.pts.forEach(p => {
          const yr = Math.floor(p.x);
          if (yr < state.startYear) return;
          const iso = `${yr}-07-01`;
          if (iso > maxAnnualIso) maxAnnualIso = iso;
          ensureRow(yr + 0.5, iso).own = p.y;
        });
      }

      const sortedEntries = Array.from(rowMap.values()).sort((a, b) => a.x - b.x);
      const data = sortedEntries.map(entry => {
        visible.forEach(s => {
          if (entry.row[s.id] === undefined) entry.row[s.id] = null;
        });
        return entry.row;
      });

      const spec = {
        id: meta.filenameBase,
        type: 'line',
        title: title || meta.title,
        subtitle: meta.subtitle,
        caption: meta.captionVideo,
        annual: false,
        quarterly: true,
        series,
        data,
        y
      };
      if (hasAnnualOwn) {
        spec.bridge_dates = data
          .map(r => r.date)
          .filter(d => (!maxAnnualIso || d <= maxAnnualIso) && d.slice(5, 7) !== '07');
      }
      return spec;
    }

    let exportBar = null;

    function renderChart(animate) {
      const ctx = currentChartSeries();
      const { profitMode, ownLabel, series } = ctx;
      const meta = buildExportMeta(ctx);

      const chkBls = document.getElementById('chk-bls');
      const chkCorp = document.getElementById('chk-corp');
      const lblBls = document.getElementById('lbl-bls');
      const lblCorp = document.getElementById('lbl-corp');
      const hiddenNote = document.getElementById('bench-hidden-note');
      const ownToggleLbl = document.getElementById('own-toggle-label');
      if (chkBls) chkBls.disabled = profitMode;
      if (chkCorp) chkCorp.disabled = profitMode;
      if (lblBls) lblBls.classList.toggle('is-dimmed', profitMode);
      if (lblCorp) lblCorp.classList.toggle('is-dimmed', profitMode);
      if (hiddenNote) hiddenNote.hidden = !profitMode;
      if (ownToggleLbl) ownToggleLbl.textContent = ownLabel;

      drawChart(document.getElementById('main-chart'), {
        series,
        startYear: state.startYear,
        animate: !!animate,
        readoutEl: document.getElementById('main-readout'),
        yearLiveEl: document.getElementById('chart-year-live')
      });

      const bBls = changeOver(SERIES_BLS, state.startYear);
      const bCorp = changeOver(SERIES_NFC_NET, state.startYear);
      document.getElementById('stat-bls').textContent = `${bBls.last.y.toFixed(1)}%`;
      document.getElementById('delta-bls').textContent = `${fmtSigned(bBls.diff)} since ${bBls.first.label}`;
      document.getElementById('stat-corp').textContent = `${bCorp.last.y.toFixed(1)}%`;
      document.getElementById('delta-corp').textContent = `${fmtSigned(bCorp.diff)} since ${bCorp.first.label}`;

      const capEl = document.getElementById('chart-caption');
      if (capEl) capEl.textContent = meta.captionPage;
      if (exportBar) exportBar.setVideoVisible(series.some(s => s.show !== false));
    }

    function renderPanels() {
      const qaBtn = document.getElementById('btn-qa');
      const expBtn = document.getElementById('btn-expert');
      const qaPanel = document.getElementById('qa-panel');
      const expPanel = document.getElementById('expert-panel');
      qaBtn.setAttribute('aria-expanded', String(state.panel === 'qa'));
      expBtn.setAttribute('aria-expanded', String(state.panel === 'expert'));
      qaPanel.hidden = state.panel !== 'qa';
      expPanel.hidden = state.panel !== 'expert';
      if (state.panel === 'qa') renderQA();
      if (state.panel === 'expert') renderExpert();
    }

    function renderQA() {
      const panel = document.getElementById('qa-panel');
      const qs = activeQs(state.choices, false);
      if (state.qaStep >= qs.length) state.qaStep = qs.length - 1;
      const ownRes = computeSeries(state.choices);
      const ownChg = changeOver(ownRes.pts, state.startYear);
      const periodNote = ownRes.freq === 'annual' ? 'in 2025 (annual)' : 'in 2026 Q3';
      const profitMode = isProfit(state.choices);

      if (state.qaDone) {
        const bBls = changeOver(SERIES_BLS, state.startYear);
        const bCorp = changeOver(SERIES_NFC_NET, state.startYear);
        const listHtml = qs.map(q => {
          const chosen = q.options.find(o => o.v === state.choices[q.id]);
          return `<li><strong>${q.q.split('?')[0]}:</strong> ${chosen ? chosen.label : ''}</li>`;
        }).join('');
        const measurePhrase = state.choices.num === 'profits_pre' ? 'before-tax corporate profits'
          : state.choices.num === 'profits_post' ? 'after-tax corporate profits'
          : state.choices.num === 'wages' ? 'wages and salaries'
          : 'labor’s share';
        const benchText = profitMode
          ? `Under your choices, ${measurePhrase} moved from ${ownChg.first.y.toFixed(1)}% to ${ownChg.last.y.toFixed(1)}% of income between ${ownChg.first.label} and ${ownChg.last.label}.`
          : `Under your choices, ${measurePhrase} moved from ${ownChg.first.y.toFixed(1)}% to ${ownChg.last.y.toFixed(1)}%. Over the same span, BLS nonfarm business moved ${fmtSigned(bBls.diff)} and BEA nonfinancial corporate (net) moved ${fmtSigned(bCorp.diff)}.`;
        panel.innerHTML = `
          <div class="qa-top">
            <span class="qa-step-label">Walkthrough complete</span>
            <span class="qa-live-stat">${ownMeasureName(state.choices, ownRes.freq)}: ${ownChg.last.y.toFixed(1)}% ${periodNote} <span>(${fmtSigned(ownChg.diff)} since ${state.startYear})</span></span>
          </div>
          <div class="qa-summary-grid">
            <div>
              <h2 class="qa-q">Where your definition lands</h2>
              <div class="qa-summary-big">${fmtSigned(ownChg.diff)}</div>
              <p class="qa-debate">${benchText}</p>
            </div>
            <div class="qa-procon">
              <div class="qa-procon-head">Your accounting choices</div>
              <ul class="qa-summary-list">${listHtml}</ul>
            </div>
          </div>
          <div class="qa-nav">
            <button type="button" class="btn-ghost" id="qa-edit">Edit answers</button>
            <div class="qa-nav-right">
              <button type="button" class="btn-ghost" id="qa-unfold">Unfold my measure</button>
              <button type="button" class="btn-link" id="qa-to-expert">Switch to quick builder</button>
            </div>
          </div>
        `;
        document.getElementById('qa-edit').onclick = () => { state.qaDone = false; state.qaStep = 0; renderQA(); };
        document.getElementById('qa-unfold').onclick = () => renderChart(true);
        document.getElementById('qa-to-expert').onclick = () => { state.panel = 'expert'; renderPanels(); };
        return;
      }

      const q = qs[state.qaStep];
      const currentOpt = q.options.find(o => o.v === state.choices[q.id]) || q.options[0];
      const baseDiff = ownChg.diff;
      const prog = qs.map((_, i) => `<span class="${i < state.qaStep ? 'done' : i === state.qaStep ? 'now' : ''}"></span>`).join('');
      const optsHtml = q.options.map(o => {
        const res = resolveChoice(state.choices, q.id, o.v);
        const testPts = computeSeries(res.ch).pts;
        const testChg = changeOver(testPts, state.startYear);
        const isSelected = state.choices[q.id] === o.v;
        let shiftLabel;
        if (isSelected) {
          shiftLabel = 'Selected';
        } else if (q.id === 'num' && (isProfit(res.ch) !== profitMode)) {
          shiftLabel = `${testChg.last.y.toFixed(1)}% (${fmtSigned(testChg.diff)})`;
        } else {
          const shift = testChg.diff - baseDiff;
          shiftLabel = Math.abs(shift) < 0.05 ? '0.0 pp' : (shift > 0 ? '+' : '−') + Math.abs(shift).toFixed(1) + ' pp';
        }
        const noteHtml = res.autoNote ? `<span class="qa-opt-note">${res.autoNote}</span>` : '';
        return `<button type="button" class="qa-opt" data-val="${o.v}" aria-pressed="${isSelected}">
          <span><span class="qa-opt-main">${o.label}</span><span class="qa-opt-who">${o.who}</span></span>
          <span class="qa-opt-shift">${shiftLabel}${noteHtml}</span>
        </button>`;
      }).join('');

      panel.innerHTML = `
        <div class="qa-top">
          <span class="qa-step-label">Question ${state.qaStep + 1} of ${qs.length}</span>
          <span class="qa-live-stat">${ownMeasureName(state.choices, ownRes.freq)}: ${ownChg.last.y.toFixed(1)}% ${periodNote} <span>(${fmtSigned(ownChg.diff)} since ${state.startYear})</span></span>
        </div>
        <div class="qa-progress" aria-hidden="true">${prog}</div>
        <div class="qa-grid">
          <div>
            <h2 class="qa-q">${q.q}</h2>
            <p class="qa-debate">${q.debate}</p>
            <div class="qa-options">${optsHtml}</div>
          </div>
          <div class="qa-procon" aria-live="polite">
            <div class="qa-procon-head">${currentOpt.label}</div>
            <div class="qa-pc-block">
              <span class="qa-pc-label is-pro">The case for</span>
              <p class="qa-pc-text">${currentOpt.pro}</p>
            </div>
            <div class="qa-pc-block">
              <span class="qa-pc-label is-con">The case against</span>
              <p class="qa-pc-text">${currentOpt.con}</p>
            </div>
          </div>
        </div>
        <div class="qa-nav">
          <button type="button" class="btn-ghost" id="qa-prev">${state.qaStep === 0 ? 'Close' : 'Previous question'}</button>
          <div class="qa-nav-right">
            <button type="button" class="btn-link" id="qa-to-expert">Switch to quick builder</button>
            <button type="button" class="btn-primary" id="qa-next">${state.qaStep === qs.length - 1 ? 'See your result' : 'Next question'}</button>
          </div>
        </div>
      `;

      panel.querySelectorAll('.qa-opt').forEach(btn => {
        btn.onclick = () => {
          state.choices = resolveChoice(state.choices, q.id, btn.dataset.val).ch;
          state.show.own = true;
          document.getElementById('chk-own').checked = true;
          renderChart(false);
          renderQA();
        };
      });
      document.getElementById('qa-prev').onclick = () => {
        if (state.qaStep === 0) { state.panel = 'none'; renderPanels(); }
        else { state.qaStep--; renderQA(); }
      };
      document.getElementById('qa-next').onclick = () => {
        if (state.qaStep === qs.length - 1) state.qaDone = true;
        else state.qaStep++;
        renderQA();
      };
      document.getElementById('qa-to-expert').onclick = () => { state.panel = 'expert'; renderPanels(); };
    }

    function renderExpert() {
      const ownRes = computeSeries(state.choices);
      const ownChg = changeOver(ownRes.pts, state.startYear);
      const periodNote = ownRes.freq === 'annual' ? 'in 2025 (annual)' : 'in 2026 Q3';
      document.getElementById('expert-delta').textContent =
        `${ownMeasureName(state.choices, ownRes.freq)}: ${ownChg.last.y.toFixed(1)}% ${periodNote} (${fmtSigned(ownChg.diff)} since ${state.startYear})`;

      const grid = document.getElementById('expert-grid');
      grid.replaceChildren();
      activeQs(state.choices, true).forEach(q => {
        const grp = document.createElement('div');
        grp.className = 'expert-group';
        const lbl = document.createElement('span');
        lbl.className = 'expert-q'; lbl.textContent = q.q;
        grp.appendChild(lbl);
        const wrap = document.createElement('div');
        wrap.className = 'expert-radios';
        q.options.forEach(o => {
          const b = document.createElement('button');
          b.type = 'button'; b.className = 'expert-radio';
          const res = resolveChoice(state.choices, q.id, o.v);
          b.textContent = res.autoNote ? `${o.label} (${res.autoNote.toLowerCase()})` : o.label;
          b.setAttribute('aria-pressed', String(state.choices[q.id] === o.v));
          b.onclick = () => {
            state.choices = res.ch;
            state.show.own = true;
            document.getElementById('chk-own').checked = true;
            renderChart(false);
            renderExpert();
          };
          wrap.appendChild(b);
        });
        grp.appendChild(wrap);
        grid.appendChild(grp);
      });
    }

    sel.onchange = ev => { state.startYear = Number(ev.target.value); renderChart(true); renderPanels(); };
    ['bls', 'corp', 'own'].forEach(k => {
      document.getElementById('chk-' + k).onchange = ev => { state.show[k] = ev.target.checked; renderChart(false); };
    });
    document.getElementById('btn-replay').onclick = () => renderChart(true);
    exportBar = MacroDeskPng.attachExportBar({
      toolsEl: document.getElementById('chart-footer-tools'),
      copyBtnId: 'btn-copy',
      pngBtnId: 'btn-png',
      videoBtnId: 'btn-video',
      statusEl: document.getElementById('chart-status'),
      getDefaultTitle: () => buildExportMeta(currentChartSeries()).title,
      getContextKey: () => buildExportMeta(currentChartSeries()).contextKey,
      onExport: ({ title, mode }) => {
        const ctx = currentChartSeries();
        const visible = ctx.series.filter(s => s.show !== false);
        const meta = buildExportMeta(ctx);
        const opts = {
          title,
          subtitle: meta.subtitle,
          caption: meta.captionPng,
          legend: visible.length > 1 ? visible.map(s => ({ label: s.label, color: s.color })) : [],
          buildSvg: () => {
            const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
            drawChart(svg, { series: ctx.series, startYear: state.startYear, animate: false });
            svg.setAttribute('width', '960');
            svg.setAttribute('height', '370');
            return svg;
          },
          scaleToPlotWidth: true,
          filename: `${meta.filenameBase}.png`
        };
        return mode === 'copy' ? MacroDeskPng.copyPng(opts) : MacroDeskPng.exportPng(opts);
      },
      onVideo: ({ title, triggerBtn, onTitleChange }) => {
        if (!window.MacroDeskVideo) return;
        const spec = buildVideoSpec(title);
        if (spec && MacroDeskVideo.isEligible(spec)) {
          MacroDeskVideo.openVideoDialog(spec, { title, triggerBtn, onTitleChange });
        }
      }
    });
    document.getElementById('btn-qa').onclick = () => {
      state.panel = state.panel === 'qa' ? 'none' : 'qa';
      if (state.panel === 'qa') {
        state.qaDone = false;
        state.show.own = true;
        document.getElementById('chk-own').checked = true;
        renderChart(false);
      }
      renderPanels();
    };
    document.getElementById('btn-expert').onclick = () => {
      state.panel = state.panel === 'expert' ? 'none' : 'expert';
      if (state.panel === 'expert') {
        state.show.own = true;
        document.getElementById('chk-own').checked = true;
        renderChart(false);
      }
      renderPanels();
    };
    document.getElementById('expert-unfold').onclick = () => renderChart(true);
    document.getElementById('expert-reset').onclick = () => { state.choices = Object.assign({}, DEFAULTS); renderChart(false); renderExpert(); };
    document.getElementById('expert-to-qa').onclick = () => { state.panel = 'qa'; state.qaDone = false; renderPanels(); };

    const vintageEl = document.getElementById('vintage');
    if (vintageEl && META) {
      vintageEl.textContent = `BLS Major Sector Productivity release: ${BLS.release}. BEA NIPA quarterly data through 2026 Q3; annual components run ${META.run_id || ''}.`;
    }

    renderChart(true);
  }

  return { DEFAULTS, CHOICES, blocked, active, compute, change, hp, linear };
});
