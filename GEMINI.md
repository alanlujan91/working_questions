# GEMINI.md (Working Questions workspace)

See `AGENTS.md` for repository architecture, invariants, and project skills.

## Local Preview Policy

- **Do not start background HTTP servers or local preview server tasks** (e.g., `python3 -m http.server`) in this repository.
- Mike inspects the site directly through `public/index.html` in the directory.

## Skills (repository workflows)

Project skills live in `.agents/skills/<name>/SKILL.md` (identical copies in `.claude/skills/`). When Mike's request matches one, read that file first and follow it:

- `update-data`: release day. Mike names a release ("jobs", "CPI", "JOLTS", "PCE", "GDP", "ECI"); pull, build, publish every graphic/Lab/question with no draft step, check numbers, commit and push.
- `monthly-data-writeup`: write the release briefing text from Mike's notes and publish it.
- `chart-text`: titles, subtitles and captions for any chart.
- `add-question`: add a Working Questions editorial question.
- `local-data`: query, inspect, and extract local economic series already saved on disk before downloading from FRED, BLS, or BEA.
