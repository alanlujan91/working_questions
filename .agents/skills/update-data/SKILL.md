---
name: update-data
description: Release-day data update for Working Questions. Mike names a scheduled release ("jobs", "CPI", "JOLTS", "PCE", "GDP", "ECI", "productivity", or the "month-end" sweep of third-party inputs) and the agent runs scripts/release.sh, which pulls the new numbers, builds every graphic and its downstream collections, publishes immediately with no draft step (briefing, All graphics, homepage date, Lab pieces, stale questions), commits and pushes, and writes a handoff for the text pass. The agent then checks the headline figures and reports. Use for "update jobs", "update the CPI numbers", "new numbers are out", "run the jobs numbers", or a bare release name on release day. Briefing prose is a separate later step (monthly-data-writeup).
metadata:
  version: "0.3"
---

# Update data

Mike names the release, often right around release time. Do not ask what to run: this file says. Identical copies live in `.agents/skills/update-data/` and `.claude/skills/update-data/`; edit both together.

The goal is one connected flow: pull the new data, publish every graphic/Lab/question update immediately with **no draft step**, and **commit and push right away** (git rollback is the safety net). `scripts/release.sh` does all of that in one command; `collections/dependencies.yml` says what each release feeds. Writing the briefing prose is separate (`monthly-data-writeup`).

Run everything from `/Users/mtkonczal/Documents/GitHub/working_questions`. Credentials live in `~/.Renviron`; the CLI loads them automatically. Never print them.

## 1. Pin the release

Run `python3 -m editor status` and `TZ=America/New_York date` to see what is currently published and confirm today's date.

| Say | Collection | Period | Extra flags | Posts (ET) | Lab piece (auto) | Downstream rebuilt (auto) |
|---|---|---|---|---|---|---|
| jobs | `jobs` | previous month, `YYYY-MM` | `--release-date YYYY-MM-DD` | 8:30 | `labor-market` | labormarket, aieffects |
| cpi | `cpi` | previous month, `YYYY-MM` | — | 8:30 | `inflation-distribution` | inflation, affordability, wageprices, labormarket |
| pce | `pce` | previous month, `YYYY-MM` | — | 8:30 | `inflation-distribution` | inflation, affordability, wageprices |
| jolts | `jolts` | two months back, `YYYY-MM` | — | 10:00 | none | none |
| eci | `eci` | quarter, `YYYY-Qn` | — | 8:30 | none | inflation, wageprices, labormarket |
| gdp | `gdp` | quarter, `YYYY-Qn` | `--estimate advance\|second\|third` | 8:30 | none | none |
| productivity | `productivity` | quarter, `YYYY-Qn` | `--estimate preliminary\|revised` | 8:30 | none | none |
| month-end | `month-end` | current month, `YYYY-MM` | — | PCE afternoon or a few days after | none | affordability |

- Confirm the reference month against `calendar/` if anything looks ambiguous. Never pull a reference month older than the currently published month.
- `month-end` is the sweep of third-party monthly inputs: FRED (Fed funds, unemployment, NROU, productivity, Dallas trimmed mean), Cleveland, Atlanta, SF Fed and NY Fed measures, the BLS electricity price and median house price, and the Michigan survey. It rebuilds inflation (primary) and affordability, refreshes stale questions, and commits the new input files with the pages. Run it on PCE afternoon or a few days after; it is safe to re-run, since an unchanged source saves nothing. Its handoff also lists hand-updated annual inputs and marks any not touched in 330 days as DUE: tell Mike which are due.
- Never pass `--rehearsal` on a real release day. (A rehearsal must target the already-published period; `release.sh` refuses a newer one.)

## 2. Pull, build, publish, commit and push (one command)

Run it with `run_in_background` and wait for the exit notification (do not poll): the agency wait alone can use the full `--wait-timeout`, so a run can pass the 10-minute foreground limit. Keep the Mac awake and the lid open; a sleeping Mac pauses the release.

```bash
scripts/release.sh <collection> <period> --wait-timeout 600
```

Add `--release-date <YYYY-MM-DD>` for `jobs`, `--estimate advance|second|third` for `gdp`, or `--estimate preliminary|revised` for `productivity`. Examples: `scripts/release.sh cpi 2026-11 --wait-timeout 600`, `scripts/release.sh gdp 2026-Q3 --estimate second --wait-timeout 600`.

In order, every step timed in the log:
1. **Refresh.** The refresh script polls the agency (capped backoff, up to `--wait-timeout` seconds, default 300) until the month is posted, including the 8:30–8:32 BLS stagger. A GDP second or third estimate also waits for a BEA file modified after 08:25 today, and stops if the download is identical to the earlier estimate's. A productivity revised estimate waits until a headline value for the quarter differs from the saved preliminary run.
2. **Build** the charts offline and write `collections/<collection>/work/latest.txt`.
3. **Publish the briefing first** (rollover, then `publish-graphics`), so no downstream failure can hold it back. On a same-month re-run (GDP second or third estimate), it republishes that edition's existing text with the new build.
4. **Lab pieces** fed by the release are updated and published.
5. **Downstream builds** from `collections/dependencies.yml` (inflation, affordability, wageprices, labormarket, aieffects). A failure is a warning, not a stop: questions keep that collection's last-good build. Then `questions refresh --all-stale`.
6. **Verify**: every new build passes `collections/_shared/scripts/resolve.R`, and published HTML references only assets on disk.
7. **Handoff**: `work/release_handoff/<collection>-<period>[-<estimate>].md` lists the IDs, every chart's latest observation, the stories to review, step timings and warnings.
8. **Commit and push** only the release paths (`public/`, `content/questions/`, `content/releases/<collection>/`, the Lab data), as `Release: <collection> <period> (graphics)`.

Exit codes: `0` done. `1` a step failed or warned (read the handoff). `2` bad arguments, missing key, or a refusal. `3` another release holds `work/release.lock`. `4` the branch is behind origin: tell Mike, do not pull or rebase on your own. `75` the agency had not posted before the timeout: re-run the same command.

If release paths were already dirty before the run, `release.sh` publishes but does not commit (exit 1, named in the handoff). Report which paths were dirty and ask Mike how to commit; do not stage his unrelated work.

If a chart in the story is `PENDING`, `HELD`, or unavailable, `publish-graphics` refuses to publish and says why. Fix the cause; do not delete the chart to force a publish.

If `scripts/release.sh` itself is broken (a code error, not a data problem), the older `python3 -m editor release <collection> <YYYY-MM> --wait --skip-preview` still works. It skips the inflation and affordability builds and writes no handoff; commit by hand as in section 4.

### Jobs Pass 2 (background flat files)

Right after `jobs` Pass 1 finishes, start Pass 2 in the background (3–10 min for CES flat files):

```bash
collections/jobs/scripts/release_flatfiles.sh <YYYY-MM>
```

Pass 1 (`release.sh`) has already committed and pushed; do **not** wait for Pass 2. When Pass 2 completes, it builds `immigration` (verifying `CROSS-CHECK PASSED`), rebuilds `content/lab/ces-industry-explorer/data/ces_explorer.json` (reusing the Pass 2 CES flat-file RDS or falling back to `--refresh`) and republishes `ces-industry-explorer` when `status: published`, and automatically runs `python3 -m editor questions refresh --all-stale`. Commit and push those updated question and Lab files as a second commit once notified (do not poll).

## 3. Check the data (no browser check needed)

Verify data presence and freshness from the handoff and the build report. Do **not** open browser pages to inspect visual layout:
- Confirm all expected charts built (zero unexpected `PENDING`/`HELD` charts), Lab updated (if applicable), downstream builds succeeded, no questions were `REFUSED`, and no asset links are missing. The handoff has all of this.
- Read the headline figures from `collections/<collection>/work/builds/<build>/report.md` and the build log. For `jobs`, pull payroll change, prior-two-month revision, unrounded unemployment rate, prime-age EPOP and LFPR, AHE growth (1-, 3-, and 6-month annualized), diffusion index, and Sahm.
- State clearly that numbers were not verified against the agency release unless you actually checked them.

## 4. Commit and push

Naming the release is authorization to commit and push. `release.sh` does it (section 2, step 8). Commit by hand only for Jobs Pass 2 or the fallback command:

1. Run `git status` first so unrelated dirty work is not swept in.
2. Stage the release-touched files under `content/` and `public/`:
   - `content/releases/<collection>/`
   - `public/releases/`, `public/assets/`, `public/index.html`
   - `content/lab/<slug>/data/`, `public/lab/` (if a Lab piece updated)
   - `content/questions/`, `public/questions/` (if questions refreshed)
   - Never force-add gitignored `collections/*/data/runs/` or `collections/*/work/`.
3. Commit with `Jobs <Month YYYY> Pass 2 (flat files)` for the follow-up (or `<Name> <Month YYYY> data update` for the fallback) and push to `origin main`.

## 5. Report (short)

1. **Run & build:** IDs, status, chart count (built vs pending/held), downstream builds, how long the wait took, and the handoff path.
2. **Headline numbers:** compact list from `report.md` (marked unverified against the agency release unless checked).
3. **Live & pushed:** commit hash and what updated (briefing, All graphics, homepage, Lab, questions).
4. **Warnings:** every warning in the handoff (NSA revisions, pending/held charts, Lab or downstream failure, refused questions, uncommitted dirty paths), and Jobs Pass 2 running in background.
5. **Next:** briefing prose (`monthly-data-writeup` / `python3 -m editor --open <collection>`), working from the handoff's "Prose to review" list.

Never claim a check, build, or push that did not happen. If a step failed, report which one and its exact retry command.
