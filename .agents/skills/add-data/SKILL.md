---
name: add-data
description: Add a new recurring data release to Working Questions (add_data), from pinned agency series through a collection, a briefing page, the release-day pipeline and the release calendar. Use when Mike asks for a new data release, briefing or release-day graphics for a source this repo does not cover yet (for example Productivity and Costs, Retail Sales, Industrial Production), or asks how the data releases are wired together.
---

# Add a data release

Work from the repository root. Identical copies live in `.claude/skills/add-data/` and `.agents/skills/add-data/`; edit both together. Read `AGENTS.md`, `collections/_template/README.md` and the closest existing collection before writing anything. The current code, tests and published pages are the contract; this skill is a map of them.

## How a data release works here

```
agency API/files ──refresh.R──> collections/<c>/data/runs/<run-id>/      (network, immutable, hashed, raw responses kept)
                 ──build.R────> collections/<c>/work/builds/<build-id>/   (offline: charts/<id>/{spec,data,metadata}, manifest, report.md)
content/releases/<c>/story.md ──editor──> public/releases/<c>/<YYYY-MM>/  (briefing + "All graphics" library; publish freezes an edition)
scripts/release.sh <c> <period>   runs all of it on release day, driven by collections/dependencies.yml
calendar/config/coverage.csv      links the agency's calendar events to the published briefing
```

- `refresh.R` is the only step that touches the network. It waits for the agency (`collections/_shared/R/poll.R`), saves the raw responses verbatim, proves the long table replays from them, and writes `manifest.json` + `SHA256SUMS`. A failed pull writes nothing.
- `build.R` reads one run, dispatches each chart YAML's `calc` to a builder in `R/charts.R`, enforces `check_chart_text()`, and records `built`, `pending` (with the reason) or `held`. A builder that cannot honestly produce a figure calls `stop()`: that becomes PENDING, never a stale chart.
- Charts are JSON specs for the shared renderer (`public/site/renderer.js`): `line` (series may set `mark: "bar"`, `dash`, `width`), `column`, `stacked_column` and `grouped_column` (with `overlay_lines`), `category_bar`, `table`, `scatter` and a few bespoke types. Read the renderer for the fields a type takes. The harmonizer remaps colors to the brand palette: two colors in the same slot (e.g. navy and blue) get split, `#222` is ink and `#8b95a0` is muted.
- Quarterly releases are keyed by the quarter's last month (2026 Q3 = `2026-09`) and set `frequency: quarterly` on the page. The renderer labels dates as months, so captions say "Through 2026 Q3" and window buttons count quarters.
- A release published more than once per period (GDP advance/second/third, Productivity preliminary/revised) takes `--estimate`; `scripts/release.py` keeps the allowed values per collection in `ESTIMATES`. Same-period re-runs republish that edition's existing text with the new build.

## Closest examples

| New source looks like | Copy from |
|---|---|
| BLS API, monthly | `collections/jolts/` |
| BLS API, quarterly | `collections/eci/` or `collections/productivity/` (two estimates per quarter, mixed monthly/quarterly series) |
| BEA flat files | `collections/pce/`, `collections/gdp/` (estimates) |
| Manual or frozen input | `collections/cex/`, `collections/genderjobs/` |

Do not source R files across collections: copy the helper (`bls_api.R`, `snapshot.R`, `checks.R`) and note where it came from.

## Steps

1. **Agree the graphics first.** List candidate charts with Mike and get the cut. Note any reference periods he names (eras, base quarters, trend windows); they become chart `params` or `config.yml` `periods`, never hard-coded in a title.
2. **Pin the series.** Find each ID and confirm it against the agency before writing config. For BLS, ask the API for `catalog: true` titles for candidate IDs (a throwaway script in the scratchpad; key from `Sys.getenv("BLS_KEY")`, never printed). Record the decoding of the ID scheme in `config.yml` comments.
3. **Scaffold `collections/<c>/`:** `config.yml` (series by family, `known_gaps`, palette, byline, `library.sections`, `editor:` block with `period: quarterly` and `header_source` where relevant), `briefing_default.yml`, `R/{bls_api,snapshot,checks,calc,charts}.R`, `charts/<id>.yml` (one per chart, with `calc`, `basket` naming the IDs, `horizon`, `section`, `seq`), `scripts/{refresh.R,build.R,preview.sh}`.
4. **Refresh once, build offline, iterate on the build.** Check headline values against the agency's printed release (and say which ones you checked). Two independent routes to the same number make good tests (e.g. labor share index change = ULC / price change).
5. **Chart text.** Apply the `chart-text` skill: neutral titles, subtitle as y-axis label with no years or values, one-line caption with source, latest period and byline (120 characters max; the build fails otherwise).
6. **Tests** in `collections/<c>/tests/run_tests.R`: offline synthetic tables for dating, gaps, duplicates, arithmetic and every builder's chart text; a saved-run block that checks printed agency figures and skips when the run is absent.
7. **Register.** `editor/pages.yml` (collection + page: `heading`, `route: releases/<c>`, `library_title`, `frequency`), `collections/dependencies.yml` (refresh/build commands, `needs_env`, `wait`, downstream), `scripts/release.py` `ESTIMATES` if the release has estimates. Dry-run: `editor/.venv/bin/python scripts/release.py <c> <period> [--estimate X] --dry-run --no-push`.
8. **Story.** `content/releases/<c>/story.md`: `##` section heads, a few sentences of Mike's-voice prose before each `{{chart <c>/<id>}}` saying what the chart shows, with every number taken from the build's `report.md` or `data.csv`. Apply `anti-slop` and `~/.claude/guides/voice.md`. Flag where the argument is most open to criticism.
9. **Preview and look.** `collections/<c>/scripts/preview.sh`, then open `collections/<c>/work/preview/index.html` through the `working-questions-preview` server in `.claude/launch.json`. A new page is a design change, so a visual check is required: legends, end labels, reference-line labels, default windows.
10. **Docs.** `collections/<c>/README.md` (runbook: release-day command, what refresh pulls, charts table, failures) and `DECISIONS.md` (choices most open to criticism). Add the collection to the root `README.md` lists and to the `update-data` skill's release table (both copies).

## Publishing and the calendar (only when Mike says to publish)

Publication is an editorial action; preparing or previewing is not a request to publish.

1. Publish through the editor (`python3 -m editor --open <c>`) or `python3 -m editor publish-graphics --page <c>`. This writes `public/releases/<c>/` and freezes `content/releases/<c>/<YYYY-MM>/`.
2. Homepage: add the release to the "Data Release Analysis" list in `public/index.html` (hand-written).
3. Calendar: add a row to `calendar/config/coverage.csv` (`agency,release_type,display_name,analysis_url,analysis_period,analysis_status`). `release_type` must match the event IDs in `public/calendar/assets/calendar.json` (e.g. `productivity-and-costs`). The build refuses a row whose `analysis_url` does not exist yet, which is why this waits for publishing. Rebuild from the current snapshots without re-importing: `Rscript calendar/scripts/build.R --snapshot-id <the snapshot ids in the newest calendar/work/builds/*/build.json>`. Update the "Currently covered" line in `calendar/README.md`. The page relabels events from `public/releases/index.json` at load, including quarters and estimate stages.
4. Run the editor tests, the collection tests and `Rscript calendar/tests/run_tests.R`. Commit and push only when asked.

## Checks before saying it's done

- `Built: N pending: 0` (or every PENDING explained), report figures match the agency release where checked, tests pass, the preview renders with no console errors.
- Never claim a check, publish, calendar rebuild or push that did not happen.
