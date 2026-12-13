# Productivity and Costs release runbook

Run everything from the `working_questions` root. `BLS_KEY` must be available for refresh only (environment or `~/.Renviron`; read with
`Sys.getenv`, never printed, never written to a run). Build, preview and editing work offline from a saved run.

BLS publishes each quarter **twice**: a preliminary estimate about five weeks after the quarter ends and a revised estimate about a month later
(the release calendar lists both as `productivity-and-costs`, stages P and R). A quarter is keyed by its last month: 2026 Q3 is `2026-09`, the edition
key (`releases/productivity/2026-09/`). Both estimates share that key. The preliminary release starts the quarter's edition (rollover); the revised
release rebuilds it and republishes the existing text with the new numbers, as a GDP second estimate does. Captions name the estimate ("Through 2026 Q3
(revised)").

## Release day, one command

```sh
scripts/release.sh productivity 2026-Q4 --estimate preliminary --wait-timeout 600     # 2027-02-04
scripts/release.sh productivity 2026-Q4 --estimate revised --wait-timeout 600         # 2027-03-04
```

`--estimate` is required: the BLS API does not say which release it is serving. The refresh waits for BLS before downloading:

- **preliminary**: ready when nonfarm business productivity (PRS85006092) has the quarter.
- **revised**: the quarter is already there, so it is ready when any of five headline values for the quarter (productivity, unit labor costs, hourly
  compensation, output, hours) differs from the newest saved run of that quarter. Compensation and unit labor costs usually revise. If BLS
  revised none of the five, the wait times out (exit 75): confirm on bls.gov, then re-run with `--no-wait`.

Everything after the refresh (build, publish, handoff, commit) is `scripts/release.py`; see the update-data skill.

## The split

| Step | Script | Network | Output |
|---|---|---|---|
| Refresh | `collections/productivity/scripts/refresh.R --reference-month YYYY-MM --estimate preliminary\|revised` | yes (BLS API v2) | new immutable run in `data/runs/<run-id>/` |
| Build | `collections/productivity/scripts/build.R --run-id <run-id>` | no | new immutable build in `work/builds/<build-id>/`, with `report.md` |
| Preview | `collections/productivity/scripts/preview.sh` | no | `work/preview/index.html` (briefing) and `library.html` (All productivity graphics) |
| Edit | `python3 -m editor --open productivity` | no | `content/releases/productivity/story.md` |

## What refresh pulls

17 series pinned by ID in `config.yml`, 1947 to the present, in four API requests (20 years each):

- **Nonfarm business** (PRS85006…): productivity (quarterly change and index), output, hours, hourly compensation, real hourly compensation, unit
  labor costs (quarterly change and index), output price deflator, labor share.
- **Nonfinancial corporations** (PRS88003…): unit labor costs, unit nonlabor costs, unit profits, output price deflator, labor share.
- **For the wage benchmark**: ECI private wages and salaries index (CIS2020000000000I) and average hourly earnings, total private (CES0500000003,
  monthly, averaged to complete quarters).

LPC series IDs are `PRS` + sector + measure (two digits) + duration (1 = change from a year ago, 2 = change from the previous quarter at an annual
rate, 3 = index, 2017 = 100). Every ID was checked against the API's catalog titles on 2026-12-13.

The run keeps the raw JSON, the long table (`series_long.csv`, quarters dated by their last month), `manifest.json` (estimate, coverage, checks, the
headline values) and `SHA256SUMS`. `status` is `complete` only when no series has an error; otherwise `stale`, which the editor will not publish.

## Charts

| seq | Chart | Section |
|---|---|---|
| 1 | `prod-quarterly`: productivity growth, quarterly (bars) and from a year earlier (line) | Productivity |
| 2 | `prod-eras`: average annual growth by era, including 2019 Q4 to now and 2022 Q4 to now | Productivity |
| 3 | `prod-vs-trend`: productivity against its 2007 Q4 to 2019 Q4 trend | Productivity |
| 4 | `ulc-growth`: unit labor cost growth against 2 percent | Labor costs and prices |
| 5 | `wages-vs-benchmark`: compensation, ECI and AHE against 2 percent plus productivity | Labor costs and prices |
| 6 | `ulc-vs-prices`: unit labor costs and prices, 2019 Q4 = 100 (after Furman and Powell) | Labor costs and prices |
| 7 | `nfc-price-decomposition`: labor costs, nonlabor costs and profits in nonfinancial corporate price growth | Labor costs and prices |
| 8 | `labor-share`: nonfarm business and nonfinancial corporate labor share indexes | Who gets the gains |
| 9 | `prod-vs-pay`: productivity and pay deflated two ways, 1973 Q4 = 100 | Who gets the gains |

Definitions are in each chart's YAML and in `R/charts.R`; choices and open questions are in `DECISIONS.md`.

## Tests

```sh
Rscript collections/productivity/tests/run_tests.R
```

Offline. Synthetic tables cover quarterly dating, the monthly-to-quarterly average, structural failures, growth arithmetic, the price
decomposition identity and the chart-text standard for every builder. The saved-run block checks the builders against BLS's printed 2026 Q3 revised
figures (productivity 4.9 and 2.4, unit labor costs -2.0 and 1.8) and skips when the run is not on disk.

## If something fails

- **"--estimate preliminary|revised is required"**: name the release you are running.
- **Revised wait times out**: BLS may have revised none of the five probe series. Check the release, then re-run with `--no-wait`.
- **`nfc-price-decomposition` PENDING, "The price identity does not hold"**: the three BLS components no longer add to the price at the 2017 shares.
  BLS has likely rebased the indexes or changed a definition. Do not loosen the tolerance; read the BLS technical note first.
- **"... is not contiguous quarter by quarter"**: BLS skipped a quarter. Confirm on bls.gov before adding it to `known_gaps`.
