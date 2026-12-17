"""Question registry: content/questions/questions.yml is the source of truth for which questions exist and which are current.

Each entry: slug, title (the question as the homepage prints it), first_published (YYYY-MM-DD), status (current | archived | draft),
order (position among current questions, 1 = first), optional one-line summary, optional answer (the one sentence shown
when a reader hovers the question on the homepage; set it with `questions answer SLUG "..."` or the "Homepage answer" box in the question editor).

Every change goes through the CLI (python3 -m editor questions ...), which edits questions.yml and then regenerates the two files readers use:
  public/questions/index.json   the registry plus each question's published snapshots (the homepage and the edition dropdown read it)
  public/questions/index.html   the archive: every question, newest first, with a title/summary filter. The list is baked into the page, so it works
                                when opened from disk (no fetch) and the filter is plain DOM code.
Nothing in this module reads the clock: `add` takes first_published from its caller.
"""
import html
import json
import os
import re
from pathlib import Path

import yaml

from . import frontmatter

ROOT = Path(__file__).resolve().parent.parent
SLUG_RE = re.compile(r"^[a-z0-9][a-z0-9-]*$")
DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
STATUSES = ("current", "archived", "draft")
CATEGORIES = (
    ("labor", "Labor Market"),
    ("inflation", "Macro & Inflation"),
    ("households", "Households & Demographics"),
)
CATEGORY_LABELS = dict(CATEGORIES)
ANSWER_MAX = 240
HEADER = ("# Question registry. Edit with `python3 -m editor questions ...` (it also regenerates public/questions/index.json and the archive).\n"
          "# status: current (shown on the homepage, ordered by `order`), archived (archive page only), draft (no page yet).\n")


class QuestionsError(Exception):
    pass


def clean_answer(text) -> str | None:
    """One sentence on one line (whitespace collapsed); blank clears it. Longer than ANSWER_MAX characters is refused, not cut."""
    t = " ".join(str(text or "").split())
    if len(t) > ANSWER_MAX: raise QuestionsError(f"the answer is {len(t)} characters; keep it to one sentence of {ANSWER_MAX} or fewer")
    return t or None


def registry_path(content_root: Path | None = None) -> Path:
    return (content_root or ROOT / "content") / "questions" / "questions.yml"


def story_path(slug: str, content_root: Path | None = None) -> Path:
    return (content_root or ROOT / "content") / "questions" / slug / "story.md"


def story_meta(slug: str, content_root: Path | None = None) -> dict:
    """Title and answer from the question's story front matter ({} when the story has none). These win over questions.yml."""
    return {k: v for k, v in frontmatter.read(story_path(slug, content_root)).items() if k in frontmatter.KEYS and str(v).strip()}


def set_story_meta(slug: str, content_root: Path | None = None, **changes) -> None:
    """Write title/answer into the story front matter, leaving the body untouched."""
    p = story_path(slug, content_root)
    meta, body = frontmatter.split(p.read_text() if p.is_file() else "")
    meta.update(changes)
    _atomic(p, frontmatter.join(meta, body))


def load(content_root: Path | None = None) -> list:
    """Validated entries, in file order. A missing file is an empty registry. Title and answer come from the story front matter when it has them."""
    p = registry_path(content_root)
    cfg = yaml.safe_load(p.read_text()) if p.is_file() else None
    entries, seen = [], set()
    for e in (cfg or {}).get("questions") or []:
        slug = e.get("slug", "")
        if not SLUG_RE.match(str(slug)): raise QuestionsError(f"bad question slug {slug!r}")
        if slug in seen: raise QuestionsError(f"duplicate question slug {slug!r}")
        seen.add(slug)
        e = {**e, **story_meta(slug, content_root)}
        if e.get("status") not in STATUSES: raise QuestionsError(f"{slug}: status must be one of {', '.join(STATUSES)}, not {e.get('status')!r}")
        if not str(e.get("title") or "").strip(): raise QuestionsError(f"{slug}: title is required")
        if not DATE_RE.match(str(e.get("first_published") or "")): raise QuestionsError(f"{slug}: first_published must be YYYY-MM-DD")
        category = str(e["category"]).strip() if e.get("category") else None
        if category is not None and category not in CATEGORY_LABELS:
            raise QuestionsError(f"{slug}: category must be one of {', '.join(CATEGORY_LABELS)}, not {category!r}")
        entries.append({"slug": slug, "title": str(e["title"]).strip(), "first_published": str(e["first_published"]), "status": e["status"],
                        "order": e.get("order"), "category": category,
                        "summary": (str(e["summary"]).strip() if e.get("summary") else None),
                        "answer": (clean_answer(e["answer"]) if e.get("answer") else None),
                        "href": (str(e["href"]).strip() if e.get("href") else None)})
    return entries


def save(entries: list, content_root: Path | None = None) -> None:
    p = registry_path(content_root); p.parent.mkdir(parents=True, exist_ok=True)
    # Title and answer that live in a story's front matter are not copied back into questions.yml (one source of truth per question).
    rows = [{k: v for k, v in e.items() if v is not None and k not in story_meta(e["slug"], content_root)} for e in entries]
    tmp = p.with_name(f".{p.name}.tmp")
    tmp.write_text(HEADER + yaml.safe_dump({"questions": rows}, sort_keys=False, allow_unicode=True, width=120)); os.replace(tmp, p)


def current(entries: list) -> list:
    return sorted((e for e in entries if e["status"] == "current"), key=lambda e: (e["order"] or 0, e["slug"]))


def _renumber(entries: list) -> None:
    for i, e in enumerate(current(entries), start=1):
        e["order"] = i
    for e in entries:
        if e["status"] != "current":
            e["order"] = None


def add(slug: str, title: str, first_published: str, summary: str | None = None, content_root: Path | None = None, category: str | None = None) -> list:
    """Register a new question as a draft (not on the homepage until `current`)."""
    entries = load(content_root)
    if any(e["slug"] == slug for e in entries): raise QuestionsError(f"question {slug!r} already exists")
    if not SLUG_RE.match(slug): raise QuestionsError(f"bad question slug {slug!r}")
    if category is not None and category not in CATEGORY_LABELS:
        raise QuestionsError(f"{slug}: category must be one of {', '.join(CATEGORY_LABELS)}, not {category!r}")
    entries.append({"slug": slug, "title": title.strip(), "first_published": first_published, "status": "draft", "order": None, "category": category, "summary": summary})
    save(entries, content_root); load(content_root)      # load re-validates what was written
    return entries


def set_current(slug: str, position: int | None = None, allow_more: bool = False, content_root: Path | None = None) -> list:
    """Make `slug` a current question at `position` (1-based; default last). The homepage holds any number of current questions.
    `allow_more` is accepted and ignored: it was the override for the old five-question cap (removed 2026-11-16)."""
    entries = load(content_root)
    e = next((x for x in entries if x["slug"] == slug), None)
    if e is None: raise QuestionsError(f"unknown question {slug!r}; registered: {', '.join(x['slug'] for x in entries) or 'none'}")
    others = [x for x in current(entries) if x is not e]
    if position is not None and position < 1: raise QuestionsError("--position starts at 1")
    at = len(others) if position is None else min(position - 1, len(others))
    e["status"] = "current"
    others.insert(at, e)
    for i, x in enumerate(others, start=1):
        x["order"] = i
    _renumber(entries); save(entries, content_root)
    return entries


def set_answer(slug: str, text, content_root: Path | None = None) -> list:
    """Set (or, with blank text, clear) the one-sentence answer shown when the question is hovered on the homepage."""
    entries = load(content_root)
    e = next((x for x in entries if x["slug"] == slug), None)
    if e is None: raise QuestionsError(f"unknown question {slug!r}; registered: {', '.join(x['slug'] for x in entries) or 'none'}")
    e["answer"] = clean_answer(text)
    if story_path(slug, content_root).is_file(): set_story_meta(slug, content_root, answer=e["answer"] or "")
    save(entries, content_root)
    return load(content_root)


def archive(slug: str, content_root: Path | None = None) -> list:
    entries = load(content_root)
    e = next((x for x in entries if x["slug"] == slug), None)
    if e is None: raise QuestionsError(f"unknown question {slug!r}")
    e["status"] = "archived"
    _renumber(entries); save(entries, content_root)
    return entries


def baked_titles(public_root: Path) -> list:
    """The questions printed in public/index.html's <ul class="question-list"> (the fallback shown when questions/index.json cannot load)."""
    f = public_root / "index.html"
    m = re.search(r'<ul class="question-list">(.*?)</ul>', f.read_text() if f.is_file() else "", re.S)
    lis = re.findall(r"<li[^>]*>(.*?)</li>", m.group(1), re.S) if m else []
    return [html.unescape(re.sub(r"<[^>]+>", "", re.sub(r'<p class="ans">.*?</p>', "", li, flags=re.S))).strip() for li in lis]


def homepage_items(ordered: list, public_root: Path) -> str:
    """The homepage's baked <ul class="question-list"> for `ordered` entries (the fallback when questions/index.json cannot load). Each row is one link
    (the whole row is clickable), with the one-sentence answer, when there is one, in a <p class="ans"> that home.css reveals on hover or focus."""
    items = []
    for e in ordered:
        title = f'<span class="t">{html.escape(e["title"])}</span>'
        if e.get("href"):
            title = f'<a href="{html.escape(e["href"], quote=True)}">{title}</a>'
        elif snapshots_of(e["slug"], public_root):
            title = f'<a href="questions/{e["slug"]}/index.html">{title}</a>'
        ans = f'<p class="ans"><span>{html.escape(e["answer"])}</span></p>' if e.get("answer") else ""
        items.append(f'        <li class="q">{title}{ans}</li>')
    return '<ul class="question-list">\n' + "\n".join(items) + '\n      </ul>'


def homepage_warnings(entries: list, public_root: Path) -> list:
    """Once the registry has any current question the homepage list comes from it, so the list baked into public/index.html (the fallback shown when
    questions/index.json cannot load, e.g. from file://) must match it: the same questions in the same order. One warning per difference. Changing the
    homepage set means editing questions.yml (through the CLI) and public/index.html in the same change."""
    cur = [e["title"] for e in current(entries)]
    if not cur: return []
    baked = baked_titles(public_root); out = []
    out += [f"homepage question {t!r} is printed in public/index.html but is not a current question in questions.yml" for t in baked if t not in cur]
    out += [f"current question {t!r} is missing from the list baked into public/index.html (the fallback shown when questions/index.json cannot load)" for t in cur if t not in baked]
    if not out and baked != cur:
        out.append("public/index.html lists the current questions in a different order than questions.yml: baked " + " | ".join(baked) + " vs current " + " | ".join(cur))
    return out


def snapshots_of(slug: str, public_root: Path) -> list:
    """Published snapshot dates, newest first. A snapshot counts when its public status.json exists."""
    d = public_root / "questions" / slug
    return sorted((m.name for m in d.iterdir() if m.is_dir() and DATE_RE.match(m.name) and (m / "status.json").is_file()), reverse=True) if d.is_dir() else []


def _read(p: Path):
    try: return json.loads(p.read_text())
    except Exception: return None


def build_index(public_root: Path, content_root: Path | None = None, titles: dict | None = None) -> dict:
    """The registry joined with what is published. `titles` (slug -> page title) names a published question that has no registry entry yet;
    such a question is listed with status "draft" so it is visible rather than silently missing."""
    entries = load(content_root)
    known = {e["slug"] for e in entries}
    qdir = public_root / "questions"
    for d in sorted(p for p in qdir.iterdir() if p.is_dir()) if qdir.is_dir() else []:
        if d.name not in known and snapshots_of(d.name, public_root):
            first = sorted(snapshots_of(d.name, public_root))[0]
            entries.append({"slug": d.name, "title": (titles or {}).get(d.name) or d.name, "first_published": first, "status": "draft", "order": None, "summary": None})
    out = []
    for e in entries:
        if e.get("href"):
            target = public_root / e["href"]
            lab_meta = _read(target.parent / "lab.json") if target.parent.is_dir() else None
            latest = (lab_meta or {}).get("date") or (e["first_published"] if target.is_file() else None)
            pub_at = (lab_meta or {}).get("published_at")
            out.append({**e, "latest": latest, "last_published_at": pub_at, "snapshots": [latest] if latest else []})
            continue
        snaps = snapshots_of(e["slug"], public_root)
        status = _read(qdir / e["slug"] / snaps[0] / "status.json") if snaps else None
        out.append({**e, "latest": snaps[0] if snaps else None, "last_published_at": (status or {}).get("published_at"), "snapshots": snaps})
    return {"questions": out, "current": [e["slug"] for e in current(entries)],
            "categories": [{"id": cid, "label": label} for cid, label in CATEGORIES]}


def _atomic(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f".{path.name}.tmp"); tmp.write_text(text); os.replace(tmp, path)


def _redirect(latest: str) -> str:
    from .editions import redirect_html
    return redirect_html(latest)


def latest_root_html(html: str) -> str:
    from .editions import latest_root_html as f
    return f(html)


def _fmt(ymd: str | None) -> str:
    from .assemble import date_label
    return date_label(ymd) if ymd else ""


def archive_html(index: dict, public_root: Path | None = None) -> str:
    from . import social
    esc = html.escape
    rows = sorted(index["questions"], key=lambda q: (q["last_published_at"] or q["first_published"], q["slug"]), reverse=True)    # newest first
    visible = [q for q in rows if not (q["status"] == "draft" and not q["latest"])]
    items = []
    counts = {}
    for q in visible:
        cat = q.get("category") or ""
        if cat:
            counts[cat] = counts.get(cat, 0) + 1
        href = f'../{esc(q["href"])}' if q.get("href") else f'{esc(q["slug"])}/index.html'
        linked = bool(q["latest"] or q.get("href"))
        tag = {"current": "Current", "archived": "Archived", "draft": "Draft"}[q["status"]] + ("" if linked else " &middot; no page yet")
        cat_label = CATEGORY_LABELS.get(cat, "")
        cat_span = f'<span class="cat-label">{esc(cat_label)}</span>' if cat_label else ""
        ans_text = q.get("answer") or q.get("summary") or ""
        answer = f'<div class="answer"><span>{esc(ans_text)}</span></div>' if ans_text else ""
        text = esc((q["title"] + " " + (q.get("summary") or "") + " " + (q.get("answer") or "") + " " + cat_label).lower(), quote=True)
        inner = f'<strong class="t">{esc(q["title"])}</strong>{answer}<small class="meta"><span class="tag {esc(q["status"])}">{tag}</span>{cat_span}</small>'
        row = f'<a class="result" href="{href}">{inner}</a>' if linked else f'<div class="result">{inner}</div>'
        items.append(f'<li class="q" data-category="{esc(cat, quote=True)}" data-text="{text}">{row}</li>')
    tabs_html = ""
    if counts:
        tab_btns = [f'<button type="button" role="tab" class="q-tab" data-cat="all" aria-selected="true">All questions<span class="tab-n">{len(items)}</span></button>']
        for cid, label in CATEGORIES:
            if counts.get(cid):
                tab_btns.append(f'<button type="button" role="tab" class="q-tab" data-cat="{esc(cid, quote=True)}" aria-selected="false">{esc(label)}<span class="tab-n">{counts[cid]}</span></button>')
        tabs_html = f'<div class="q-tabs" id="qtabs" role="tablist" aria-label="Question topics">{"".join(tab_btns)}</div>'
    social_meta = social.meta_tags(
        title="All questions · Working Macro",
        description="Ongoing briefings on the U.S. economic debates that matter right now.",
        url=f"{social.SITE_URL}questions/",
        image_url=social.site_image_url(public_root),
        image_alt=social.SITE_NAME,
    )
    return ('<!doctype html>\n<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
            f'<title>All questions · Working Macro</title>{social_meta}<link rel="stylesheet" href="../site/theme.css?v=8"><link rel="stylesheet" href="../site/questions.css?v=2"></head>\n'
            '<body><header class="site"><div class="wrap"><a class="brand" href="../index.html"><img class="brand-mark" src="../site/mike-workbench.png?v=3" width="72" height="53" alt=""><span class="brand-name">Working Macro</span></a>'
            '<nav class="site-nav" aria-label="Site"><a href="index.html" aria-current="page">Questions</a><a href="../index.html#t-monthly">Releases</a><a href="../index.html#t-lab">Data Viz</a><a href="../calendar/index.html">Calendar</a><a href="../about/index.html">About</a></nav></div></header>'
            '<main class="wrap archive"><h1>All questions</h1>'
            f'{tabs_html}'
            '<div class="search-field"><i aria-hidden="true"></i><input id="find" type="search" aria-label="Search questions" autocomplete="off" placeholder="Search questions"></div>'
            f'<p id="count" role="status">{len(items)} {"question" if len(items) == 1 else "questions"}</p>'
            f'<ul class="q-list" id="qlist">{"".join(items)}</ul><p id="none" hidden>Try a broader term, such as “prices” or “jobs”.</p></main>'
            '<script src="../site/questions.js?v=2"></script></body></html>\n')


def _write_index_files(qdir: Path, index: dict) -> None:
    """index.json for fetch, plus index.js (same data as a script) so the homepage's question search also works when opened from file://."""
    text = json.dumps(index, indent=2, ensure_ascii=False) + "\n"
    _atomic(qdir / "index.json", text)
    _atomic(qdir / "index.js", "window.QUESTIONS_INDEX = " + text.rstrip("\n") + ";\n")


def write_index(public_root: Path, content_root: Path | None = None, titles: dict | None = None) -> dict:
    """Regenerate public/questions/index.json, the archive page and each question's slug page, which IS its newest snapshot (re-homed one level up, no redirect)."""
    index = build_index(public_root, content_root, titles)
    qdir = public_root / "questions"
    for q in index["questions"]:
        if q.get("href"):
            continue
        if q["latest"]:
            page = qdir / q["slug"] / q["latest"] / "index.html"
            _atomic(qdir / q["slug"] / "index.html", latest_root_html(page.read_text()) if page.is_file() else _redirect(q["latest"]))
    _write_index_files(qdir, index)
    _atomic(qdir / "index.html", archive_html(index, public_root))
    from . import llms
    llms.write(public_root)
    return index


def sync_homepage(public_root: Path, content_root: Path | None = None) -> None:
    """Rewrite the homepage's baked question list from the registry (current questions in order, with their answers). Run after an answer changes."""
    homepage = public_root / "index.html"
    if not homepage.is_file(): return
    cur = current(load(content_root))
    if not cur: return
    updated, count = re.subn(r'<ul class="question-list">.*?</ul>', lambda _: homepage_items(cur, public_root), homepage.read_text(), flags=re.S)
    if count != 1: raise QuestionsError("Could not locate the homepage question list.")
    _atomic(homepage, updated)


def select_homepage(entries, selected, public_root, content_root=None):
    """Apply the picker selection and refresh both the fetched and offline homepages."""
    by_slug = {e["slug"]: e for e in entries}
    if (not isinstance(selected, list) or any(not isinstance(s, str) or s not in by_slug for s in selected)
            or len(set(selected)) != len(selected)):
        raise QuestionsError("Choose each registered question at most once.")
    homepage = public_root / "index.html"
    source = homepage.read_text()
    replacement = homepage_items([by_slug[s] for s in selected], public_root)
    updated, count = re.subn(r'<ul class="question-list">.*?</ul>', lambda _: replacement, source, flags=re.S)
    if count != 1:
        raise QuestionsError("Could not locate the homepage question list.")
    for entry in entries:
        if entry["slug"] in selected:
            entry.update(status="current", order=selected.index(entry["slug"]) + 1)
        elif entry["status"] == "current":
            entry.update(status="archived", order=None)
    # Write the registry last so the same request can be retried after a failed output write.
    index = build_index(public_root, content_root)
    for q in index["questions"]:
        if q["slug"] in by_slug:
            q.update(by_slug[q["slug"]])
    index["current"] = selected
    _atomic(public_root / "questions/index.html", archive_html(index, public_root))
    _write_index_files(public_root / "questions", index)
    _atomic(homepage, updated)
    save(entries, content_root)
    return entries
