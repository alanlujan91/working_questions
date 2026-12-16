"""public/llms.txt: a plain-Markdown map of the site for AI agents (https://llmstxt.org). Rebuilt from releases/index.json,
questions/index.json and the Lab records every time one of those indexes is rewritten, so it always points at the latest editions.
Links are absolute because agents read this file as text, outside any page that could resolve a relative URL."""
import json
from pathlib import Path

SITE_URL = "https://workingmacro.org/"
MONTHS = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]


def _read(path: Path) -> dict:
    try:
        return json.loads(path.read_text())
    except (OSError, ValueError):
        return {}


def _period(key: str, frequency: str) -> str:
    y, m = key[:4], int(key[5:7])
    return f"{y} Q{(m - 1) // 3 + 1}" if frequency == "quarterly" else f"{MONTHS[m - 1]} {y}"


def _line(title: str, href: str, note: str = "") -> str:
    return f"- [{title}]({SITE_URL}{href})" + (f": {note}" if note else "")


def render(public_root: Path) -> str:
    rel = _read(public_root / "releases" / "index.json").get("collections", {})
    qs = _read(public_root / "questions" / "index.json").get("questions", [])
    try:
        from .lab import published_pieces
        lab = published_pieces(public_root)
    except Exception:          # a malformed Lab record must not block a release or question publish
        lab = []
    out = ["# Working Macro", "",
           "> Mike Konczal's desk for U.S. macroeconomic data: briefings on each major data release (jobs, CPI, PCE, JOLTS, GDP, ECI and more), "
           "ongoing questions on current economic debates, and interactive data tools.", "",
           "Charts are drawn with JavaScript. Each chart's title, subtitle, source line and latest values are also in the page HTML as plain text, "
           "and the full chart data sit in the page's `<script id=\"specs\" type=\"application/json\">` block. "
           "Each URL below is the latest edition; dated editions live in subfolders (for example `releases/cpi/2026-11/`).", ""]
    current = [q for q in qs if q.get("status") == "current" and q.get("latest") and not q.get("href")]
    if current:
        out += ["## Questions", ""] + [_line(q["title"], f"questions/{q['slug']}/index.html", q.get("answer") or q.get("summary") or "") for q in current] + [""]
    if rel:
        out += ["## Data release briefings", ""]
        out += [_line(f"{c.get('title') or slug}, {_period(c['latest'], c.get('frequency') or 'monthly')}", f"releases/{slug}/index.html")
                for slug, c in rel.items() if c.get("latest")] + [""]
    if lab:
        # A dated piece's bare URL is a meta-refresh redirect, which many agents do not follow: link its newest version directly.
        out += ["## Data tools", ""] + [_line(p.get("title") or p["slug"], f"lab/{p['slug']}/" + ("" if p.get("layout") == "single" else f"{p['versions'][0]}/") + "index.html",
                                              p.get("description") or "") for p in lab if p.get("listed", True)] + [""]
    out += ["## About", "", _line("About Working Macro", "about/index.html"), _line("Release calendar", "calendar/index.html"), ""]
    archived = [q for q in qs if q.get("status") != "current" and q.get("latest") and not q.get("href")]
    if archived:
        out += ["## Optional", ""] + [_line(q["title"] + " (archived)", f"questions/{q['slug']}/index.html", q.get("answer") or q.get("summary") or "") for q in archived] + [""]
    return "\n".join(out)


def write(public_root: Path) -> None:
    """Rewrite public/llms.txt. Skipped for a public root with neither index (unit-test scratch roots)."""
    if not (public_root / "releases" / "index.json").is_file() and not (public_root / "questions" / "index.json").is_file():
        return
    target = public_root / "llms.txt"
    tmp = target.with_suffix(".txt.tmp")
    tmp.write_text(render(public_root))
    tmp.replace(target)
