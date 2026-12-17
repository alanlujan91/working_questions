# AGENTS.md (Working Questions)

Instructions for coding agents (Codex/GPT, Gemini, Claude, others) working in this repository.

## Architecture & Invariants

- **Data flow:** `collections/<name>/` (R refresh + offline build -> frozen chart specs/CSVs) -> `content/` (editable `story.md` and frozen dated editions/snapshots) -> `editor/` (Python assembler & publisher) -> `public/` (deployed static site).
- **Never hand-edit generated pages in `public/`.** Edit source files in `content/` or `public/site/` and run `python3 -m editor rebuild-site` (or publish via `editor/`) to regenerate `public/releases/`, `public/questions/`, `public/lab/`, `public/about/`, and `public/assets/<hash>/`. The hand-written files in `public/` are `public/index.html`, `public/calendar/index.html`, `public/robots.txt`, and `public/site/*`.
- **Keep links relative in `public/`.** The site deploys to GitHub Pages (project URL) and is also opened from disk; do not introduce root-absolute `/...` links or `fetch('/...')` calls inside `public/`.
- **Styling source of truth:** `public/site/theme.css` holds design tokens (colors, fonts, chart palette). After editing `public/site/`, run `python3 -m editor rebuild-site` to refresh fingerprinted `public/assets/<hash>/`.
- **Saved data vintages:** `collections/*/data/runs/` and `content/lab/labor-share/runs/` are gitignored and not disposable; never delete them.
- **Verification:** Run `editor/.venv/bin/python -m unittest discover -s editor/tests -t .` after editor/site changes, and the relevant `Rscript collections/<name>/tests/run_tests.R` after collection changes.
- **No browser checks for data or question updates:** release-day updates, question refreshes, briefing rebuilds and chart-text edits are verified from build output, `resolve.R`, the handoff and the generated files on disk. Do not open a browser, take screenshots or run headless Chrome for them. A visual check is for changes to the renderer, site templates or page design.

## Skills

Project skills live in `.agents/skills/<name>/SKILL.md`, with identical copies in `.claude/skills/<name>/` for Claude Code. When a request matches one, read its `SKILL.md` before running anything and follow it. Edit both copies together.

- `update-data`: release day. Mike names a release ("jobs", "CPI", "JOLTS", "PCE", "GDP", "ECI"); pull, build, publish every graphic/Lab/question with no draft step, check numbers, commit and push.
- `monthly-data-writeup`: write the release briefing text from Mike's notes and publish it.
- `chart-text`: titles, subtitles and captions for any chart.
- `add-question`: add a Working Questions editorial question.
- `add-data`: add a new recurring data release (collection, briefing page, release-day pipeline, calendar link), and the map of how releases are wired.
- `local-data`: query, inspect, and extract local economic series already saved on disk before downloading from FRED, BLS, or BEA.

Gemini also reads `GEMINI.md` (which adds the local preview policy).
