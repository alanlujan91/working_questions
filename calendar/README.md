# Release calendar

Static calendar of BLS and BEA releases. This folder is the pipeline only. The site pages are `public/calendar/index.html` and the
homepage agenda, which read only `public/calendar/assets/calendar.json` (build.R also writes `calendar.js` beside it). They never contact an agency. See `PLAN.md` for the agreed design.

## Commands (run from the repository root)

    # Annual import, or the same command for a manual refresh. Writes a candidate snapshot; changes nothing live.
    CALENDAR_CONTACT_EMAIL=you@example.org Rscript calendar/scripts/import.R --year 2026 --agencies bls,bea

    # After reading the report and diff.txt, build from those exact snapshots.
    Rscript calendar/scripts/build.R --snapshot-id snap-<ts>-bls-2026,snap-<ts>-bea-2026

    # Offline regression checks (no network).
    Rscript calendar/tests/run_tests.R

    # Preview.
    python3 -m http.server 8766 --bind 127.0.0.1 --directory public      # open /calendar/index.html

`CALENDAR_CONTACT_EMAIL` is needed only for BLS, which rejects scripted requests whose User-Agent has no contact.
The address is read from the environment and never written to the repository. BEA needs no credentials.

## Sources

| Agency | Primary | Cross-check |
| --- | --- | --- |
| BLS | `https://www.bls.gov/schedule/<year>/home.htm` (whole-year list view; has reference periods) | `bls.ics` |
| BEA | `https://www.bea.gov/news/schedule/full` (current year), `/next-year`, `/full-<year>` | `apps.bea.gov/API/signup/release_dates.json` |

Findings from the 2026 import (November 6, 2026):

- The BLS ICS feed spans 2025 to 2026 and had 165 events for 2026; the annual page has 167 releases plus 11
  holidays. The feed is missing 2 releases the annual page lists, so the annual page is primary and the feed is advisory.
- BEA's plan URL `/news/schedule/` lists only upcoming releases (it began at November 17). The full year is at
  `/news/schedule/full`; the importer checks the "Year YYYY" header and refuses a page for another year.
- BEA publishes combined titles (for example "GDP (Third Estimate), Industries, Corporate Profits, State GDP ...").
  Each stays one event.

## Import, refresh, rollover

Each (agency, year) import creates `work/snapshots/<snap-id>/` containing `raw/` (UTC-stamped responses, with
URL, status, SHA-256 in `manifest.json`), `events.csv`, `report.json` (validation), and `diff.txt`. Snapshots are never
overwritten, and failed attempts are kept. Validation covers year and month coverage, parseable dates/times,
unique identities, duplicate rows, empty titles, and count loss over 20% against the current calendar.

A refresh shows added, changed, and missing events. Missing is not canceled. Missing events or ambiguous
identity matches set `review_required`; `build.R` refuses such a snapshot until you read `diff.txt` and pass `--accept-review`.
`build.R` keeps every agency-year not named on the command line from the current `calendar.json`, writes to a temp
file, validates it, then renames it into place. On any failure the previous calendar is untouched.

At rollover, import the next year (`--year 2027`) and build with its snapshot ids; 2026 stays for navigation. If an
agency has not published the year, the import fails with that message and nothing is substituted.

## Data model

`event_id` is `agency:release_type:reference-period[:estimate-stage]`, independent of the scheduled date, so
rescheduling keeps identity. Neither agency's annual page supplies a UID (the BLS ICS has them but is not primary).
Publication date is separate from reference period. Missing times stay empty, TBA stays TBA, and no event is marked
"released". An undated TBA row keeps the agency's stated target month in `target_month` (`YYYY-MM`, first seen on BEA's 2027
page as "To Be Announced, November 2027"); it is never turned into a date, and the calendar page lists the event only in that month. `starts_at_utc` is derived from `America/New_York`.

## Coverage

`config/coverage.csv` (hand edited, keyed by agency and release type; paths are relative to `public/`). "Covered here"
requires a usable analysis page in this repository (a path under `public/`, e.g. `releases/jobs/`); build fails if it is missing. Coverage describes a release
family, so the link reads "Latest available analysis: <period> · <status>". Changing the file needs only a rebuild from
the same snapshots.

Currently covered: BLS Employment Situation (`releases/jobs/index.html`), Consumer Price Index (`releases/cpi/index.html`) and Job Openings and Labor Turnover Survey (`releases/jolts/index.html`), and BEA Personal Income and Outlays (`releases/pce/index.html`) Gross Domestic Product (`releases/gdp/index.html`) the BLS Employment Cost Index (`releases/eci/index.html`) and BLS Productivity and Costs (`releases/productivity/index.html`, preliminary and revised estimates). Those links redirect to each release's newest edition. The label shown to readers comes from `public/releases/index.json` at page load; the period and status in the CSV are the fallback.

## Version control

`work/snapshots/*/raw/` is large and reproducible from a manifest but not from the web later; keep it out of git
and back it up if provenance matters. Manifests, `events.csv`, reports, diffs, and `work/builds/` records are small
and tracked. `public/calendar/assets/calendar.json` is the deployed artifact and is tracked.
