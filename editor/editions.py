"""Frozen editions and the site-level indexes.

An EDITION is one published month of a release page. It is frozen under content/releases/<slug>/<YYYY-MM>/:
  story.md          exact published text
  png-titles.json   PNG title overrides in force at publication
  edition.json      the status record (reference month, run and build ids, first and last published times, story revision, ...)
  headlines.yml     the edition file the adapter used, when it used one
  build/            the build's manifest.json and charts/ plus a fresh SHA256SUMS over exactly those copied files
The site no longer depends on collections/*/work/builds/ or data/runs/: chart data, specs, manifest, story and headlines are regenerated
from this folder (service.rebuild_site). It is NOT self-contained, though. Rebuilding also reads, from the working tree: the CURRENT collections/<name>/charts/*.yml (seq, section, title_neutral and, for jobs, the series and seasonal fields that jobs_credit turns into the caption), the CURRENT collections/<name>/config.yml library labels, collections/jobs/R/hooks.R, and public/site/ and assemble.py for markup and assets.
Editing any of those changes an older edition the next time the site is rebuilt. Readers see public/releases/<slug>/<YYYY-MM>/, the newest edition itself at public/releases/<slug>/ and
public/releases/index.json. Nothing here reads the clock: published times come from the record.
"""
import hashlib
import json
import os
import re
import shutil
from pathlib import Path

MONTH_RE = re.compile(r"^\d{4}-\d{2}$")
DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
ROUTE_SLUG_RE = re.compile(r"^releases/([a-z0-9][a-z0-9-]*)$")
QUESTION_SLUG_RE = re.compile(r"^questions/([a-z0-9][a-z0-9-]*)$")


def release_slug(page) -> str | None:
    m = ROUTE_SLUG_RE.match(page.route)
    return m.group(1) if m else None


def question_slug(page) -> str | None:
    """Slug of a questions/<slug> page (a dated-snapshot page), else None. Subroutes such as questions/<slug>/<sub> are not snapshot pages."""
    m = QUESTION_SLUG_RE.match(page.route)
    return m.group(1) if m else None


def is_question(page) -> bool:
    return question_slug(page) is not None


def page_slug(page) -> str | None:
    """The slug of any page that publishes frozen editions: releases/<slug> (month key) or questions/<slug> (date key)."""
    return release_slug(page) or question_slug(page)


def edition_key_re(page):
    return DATE_RE if is_question(page) else MONTH_RE


def editions_dir(page, content_root: Path | None = None) -> Path:
    """Folder holding the frozen edition folders: content/releases/<slug>/ or content/questions/<slug>/ (or the same path under another content root)."""
    slug = release_slug(page)
    if slug:
        return (content_root / "releases" / slug) if content_root else page.story_path.parent
    return (content_root / "questions" / question_slug(page)) if content_root else page.story_path.parent


def months(ed_dir: Path) -> list:
    """Frozen months, oldest first. A month counts only if its edition.json exists."""
    if not ed_dir.is_dir():
        return []
    return sorted(d.name for d in ed_dir.iterdir() if d.is_dir() and MONTH_RE.match(d.name) and (d / "edition.json").is_file())


def snapshots(ed_dir: Path) -> list:
    """Frozen question snapshots (YYYY-MM-DD folders), oldest first. A snapshot counts only if its edition.json exists."""
    if not ed_dir.is_dir():
        return []
    return sorted(d.name for d in ed_dir.iterdir() if d.is_dir() and DATE_RE.match(d.name) and (d / "edition.json").is_file())


def _sha256(p: Path) -> str:
    return hashlib.sha256(p.read_bytes()).hexdigest()


def write_sums(build_dir: Path) -> None:
    """SHA256SUMS over exactly the files in build_dir (manifest.json and charts/**), '<sha256> <relative path>' per line."""
    files = sorted(p for p in build_dir.rglob("*") if p.is_file() and p.name != "SHA256SUMS")
    (build_dir / "SHA256SUMS").write_text("".join(f"{_sha256(p)} {p.relative_to(build_dir).as_posix()}\n" for p in files))


def copy_tree(src: Path, dst: Path) -> None:
    """Copy file contents only. Source builds are read-only on disk; the copies must not inherit that (copytree would copy the modes)."""
    for d, _, files in os.walk(src):
        target = dst / Path(d).relative_to(src); target.mkdir(parents=True, exist_ok=True)
        for f in files:
            shutil.copyfile(Path(d) / f, target / f)


def stage_frozen(dest: Path, *, text: str, png_titles: dict, record: dict, source_build_dir: Path, headlines: Path | None) -> Path:
    """Write a complete frozen edition into `dest` (which must not exist). Copies, never moves: the source build is untouched."""
    dest.mkdir(parents=True)
    (dest / "story.md").write_text(text)
    (dest / "png-titles.json").write_text(json.dumps(png_titles or {}, indent=2, ensure_ascii=False) + "\n")
    (dest / "edition.json").write_text(json.dumps(record, indent=2, ensure_ascii=False) + "\n")
    if headlines is not None and Path(headlines).is_file():
        shutil.copyfile(headlines, dest / "headlines.yml")
    build = dest / "build"; build.mkdir()
    shutil.copyfile(source_build_dir / "manifest.json", build / "manifest.json")
    copy_tree(source_build_dir / "charts", build / "charts")
    write_sums(build)
    return dest


def stage_frozen_question(dest: Path, *, text: str, png_titles: dict, record: dict, builds: dict) -> Path:
    """Like stage_frozen, for a question snapshot that uses several collections. `builds` maps collection -> (source build dir, headlines file or None).
    Each collection gets its own frozen folder build/<collection>/ (manifest.json, charts/, a fresh SHA256SUMS) and, when an edition file was used,
    headlines/<collection>.yml."""
    dest.mkdir(parents=True)
    (dest / "story.md").write_text(text)
    (dest / "png-titles.json").write_text(json.dumps(png_titles or {}, indent=2, ensure_ascii=False) + "\n")
    (dest / "edition.json").write_text(json.dumps(record, indent=2, ensure_ascii=False) + "\n")
    for coll, (src, headlines) in builds.items():
        b = dest / "build" / coll; b.mkdir(parents=True)
        shutil.copyfile(src / "manifest.json", b / "manifest.json")
        copy_tree(src / "charts", b / "charts")
        write_sums(b)
        if headlines is not None and Path(headlines).is_file():
            (dest / "headlines").mkdir(exist_ok=True)
            shutil.copyfile(headlines, dest / "headlines" / f"{coll}.yml")
    return dest


def place_frozen(staged: Path, final: Path) -> None:
    """Replace ONE month folder. Other months are never touched."""
    final.parent.mkdir(parents=True, exist_ok=True)
    tmp = final.with_name(f".{final.name}.tmp"); old = final.with_name(f".{final.name}.old")
    shutil.rmtree(tmp, ignore_errors=True); shutil.rmtree(old, ignore_errors=True)
    copy_tree(staged, tmp)
    if final.exists():
        os.replace(final, old)
    os.replace(tmp, final)
    shutil.rmtree(old, ignore_errors=True)


def prune_old_editions(parent_dir: Path, keep_key: str, key_re) -> list:
    """Delete edition folders in `parent_dir` matching `key_re` other than `keep_key`. Returns pruned folder names."""
    if not parent_dir.is_dir():
        return []
    gone = []
    for d in sorted(parent_dir.iterdir()):
        if d.is_dir() and key_re.match(d.name) and d.name != keep_key:
            shutil.rmtree(d)
            gone.append(d.name)
    return gone


def read_json(p: Path):
    try:
        return json.loads(p.read_text())
    except Exception:
        return None


def _atomic_write(path: Path, text: str) -> None:
    tmp = path.with_name(f".{path.name}.tmp"); tmp.write_text(text); os.replace(tmp, path)


def redirect_html(month: str) -> str:
    """Questions only now (releases serve the latest edition at the slug root): public/questions/<slug>/index.html, a minimal redirect to the newest edition (meta refresh plus a plain link).
    The key is a month (releases) or a YYYY-MM-DD date (questions)."""
    from .assemble import date_label, month_label
    label = date_label(month) if DATE_RE.match(month) else month_label(month)
    return ('<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
            f'<title>Latest edition</title><meta http-equiv="refresh" content="0; url={month}/index.html"></head>'
            f'<body><p><a href="{month}/index.html">Latest edition: {label}</a></p></body></html>\n')


def latest_root_html(html: str) -> str:
    """The newest edition's page re-homed one directory up, at public/releases/<slug>/, so a reader's URL for "the latest" never contains a month.
    Every site-level path in a published page starts with ../../../ (releases/<slug>/<YYYY-MM>/); from the slug folder it is ../../.
    Rewrites og:url to the slug root while keeping og:image pointing at the dated folder's og.png?v=<hash> for cache busting.
    data-edition-root tells editions.js the page lives at the slug root (its edition links go down into month folders, its index.json is one level up)."""
    html = re.sub(r'((?:href|src)=")\.\./\.\./\.\./', r'\1../../', html)
    html = re.sub(
        r'(<meta\s+property="og:url"\s+content="https://workingmacro\.org/(?:releases|questions)/[^/]+/)(?:\d{4}-\d{2}(?:-\d{2})?)/(index\.html|library\.html)?(")',
        lambda m: m.group(1) + (m.group(2) if m.group(2) == "library.html" else "") + m.group(3),
        html,
    )
    return html.replace('data-edition-kind=', 'data-edition-root="1" data-edition-kind=', 1)


def refresh_indexes(public_root: Path, titles: dict | None = None, frequencies: dict | None = None) -> dict:
    """Rewrite each release's redirect public/releases/<slug>/index.html (to its newest published month) and public/releases/index.json for
    every release that has a published month. `titles` maps slug -> page title; a slug not named keeps the title already in index.json.
    `frequencies` maps slug -> "monthly" | "quarterly" (pages.yml `frequency`); a slug not named keeps the value already in index.json, else "monthly".
    Every collection's entry carries the field; the homepage and calendar scripts print a quarter instead of a month for "quarterly"."""
    rel = public_root / "releases"
    old = (read_json(rel / "index.json") or {}).get("collections", {})
    out = {}
    for d in sorted(p for p in rel.iterdir() if p.is_dir()) if rel.is_dir() else []:
        published = sorted(m.name for m in d.iterdir() if m.is_dir() and MONTH_RE.match(m.name) and (m / "status.json").is_file())
        if not published:
            continue
        latest = published[-1]
        status = read_json(d / latest / "status.json") or {}
        out[d.name] = {"title": (titles or {}).get(d.name) or old.get(d.name, {}).get("title") or d.name,
                       "latest": latest, "last_published_at": status.get("published_at"), "months": list(reversed(published)),
                       "frequency": (frequencies or {}).get(d.name) or old.get(d.name, {}).get("frequency") or "monthly"}
        # The slug root is the newest edition itself (not a redirect): releases/<slug>/ and releases/<slug>/library.html always show the latest.
        page = d / latest / "index.html"
        if page.is_file():
            _atomic_write(d / "index.html", latest_root_html(page.read_text()))
            lib = d / latest / "library.html"
            if lib.is_file():
                _atomic_write(d / "library.html", latest_root_html(lib.read_text()))
            elif (d / "library.html").exists():
                (d / "library.html").unlink()
        else:
            _atomic_write(d / "index.html", redirect_html(latest))
    if out or rel.is_dir():
        rel.mkdir(parents=True, exist_ok=True)
        text = json.dumps({"collections": out}, indent=2, ensure_ascii=False) + "\n"
        _atomic_write(rel / "index.json", text)
        # Same data as a script, so the homepage status block also works when opened from file:// (where fetch fails).
        _atomic_write(rel / "index.js", "window.RELEASES_INDEX = " + text.rstrip("\n") + ";\n")
    from . import llms
    llms.write(public_root)
    return out


def prune_assets(public_root: Path) -> list:
    """Delete public/assets/<hash>/ folders that no published page references (releases, questions and Lab pieces). Only rebuild-site calls this."""
    assets = public_root / "assets"
    if not assets.is_dir():
        return []
    used = set()
    for section in ("releases", "questions", "lab"):
        for f in (public_root / section).rglob("*.html") if (public_root / section).is_dir() else []:
            used.update(re.findall(r"assets/([0-9a-f]{10})/", f.read_text()))
    gone = []
    for d in assets.iterdir():
        if d.is_dir() and re.fullmatch(r"[0-9a-f]{10}", d.name) and d.name not in used:
            shutil.rmtree(d); gone.append(d.name)
    return gone
