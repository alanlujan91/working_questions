"""Data Visualization Lab: hand-written interactive pieces, each its own page.

Source (edited by hand):  content/lab/<slug>/
    lab.yml         title, description, status (published | draft), thumbnail, data binding, versions (dated | single; default dated)
    index.html      the page, with tokens {{title}} {{description}} {{assets}} {{vendor}} and data placeholders <!--lab-data:FILE-->
    piece.js, piece.css
    data/           static inputs plus PROVENANCE.md
Published (versions: dated, the default):
                    public/lab/<slug>/<YYYY-MM-DD>/   (frozen; a second publish on the same day replaces that day's folder)
                    public/lab/<slug>/index.html      redirect to the newest version
                    public/lab/index.html             the picker: every published piece, in editorial order
Published (versions: single, opt-in in lab.yml; a piece with exactly one current version):
                    public/lab/<slug>/index.html      the page itself, with piece.js, piece.css, data/, thumb.png and lab.json beside it. No date folder, no redirect.
                    A publish stages a complete new folder and swaps it in, so a failed publish leaves the previous page intact; it also removes any old dated
                    folders for that slug. The picker links straight to the page.
Only the `static` data mode exists. `frozen` and `tracking` (data copied from a collection's newest validated build) are specified in
docs/QUESTIONS_LAB_PLAN.md but deliberately not built yet; lab.yml naming either is refused with that message.

Pages reference the site-level public/assets/<hash>/theme.css (the same copy question pages use) and the vendored d3/Plot in public/site/vendor/.
A published version's CONTENT is frozen (piece.js, piece.css, data, thumbnail); its STYLING follows the site: rebuild() repoints the page at the current
assets hash, so a later theme change reaches old versions too. Nothing in this module reads the clock: the caller passes
the date and the publish time, so tests and rebuilds stay deterministic.
"""
import hashlib
import html
import json
import os
import re
import shutil
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
SLUG_RE = re.compile(r"^[a-z0-9][a-z0-9-]*$")
DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
STATUSES = ("published", "draft")
REQUIRED = ("lab.yml", "index.html", "piece.js", "piece.css")
PLACEHOLDER_RE = re.compile(r"<!--lab-data:([A-Za-z0-9_.-]+)-->")
VENDOR_PATH = "../../../site/vendor"            # from public/lab/<slug>/<date>/
VENDOR_PATH_SINGLE = "../../site/vendor"        # from public/lab/<slug>/
LAYOUTS = ("dated", "single")

# Mike chooses the Lab index order. Change these lists only at his direction.
# Publishing, updating data, and rebuilding must never change a piece’s placement.
LAB_INDEX_FIRST = ("labor-market", "gdp-gdi", "inflation-distribution")
LAB_INDEX_LAST = ("labor-share", "completed-fertility")


class LabError(Exception):
    pass


def source_dir(slug: str, content_root: Path | None = None) -> Path:
    return (content_root or ROOT / "content") / "lab" / slug


def sha256(p: Path) -> str:
    return hashlib.sha256(p.read_bytes()).hexdigest()


def load_piece(slug: str, content_root: Path | None = None) -> dict:
    """Validated lab.yml plus the source folder. Raises LabError with the reason."""
    if not SLUG_RE.match(slug): raise LabError(f"bad piece slug {slug!r}")
    src = source_dir(slug, content_root)
    if not src.is_dir(): raise LabError(f"no Lab piece {slug!r}: {src} does not exist")
    for name in REQUIRED:
        if not (src / name).is_file(): raise LabError(f"{slug}: missing {name}")
    cfg = yaml.safe_load((src / "lab.yml").read_text()) or {}
    title, desc = str(cfg.get("title") or "").strip(), str(cfg.get("description") or "").strip()
    if not title: raise LabError(f"{slug}: lab.yml needs a title")
    if not desc: raise LabError(f"{slug}: lab.yml needs a one-line description")
    if re.search(r"tracker", " ".join([slug, title, desc]), re.I): raise LabError(f"{slug}: a Lab piece is never called a 'tracker' (slug, title or description)")
    layout = cfg.get("versions", "dated")
    if layout not in LAYOUTS: raise LabError(f"{slug}: versions must be one of {', '.join(LAYOUTS)}, not {layout!r}")
    status = cfg.get("status", "published")
    if status not in STATUSES: raise LabError(f"{slug}: status must be one of {', '.join(STATUSES)}")
    data = cfg.get("data") or {}
    mode = data.get("mode")
    if mode in ("frozen", "tracking"):
        raise LabError(f"{slug}: data mode {mode!r} is not built yet (see docs/QUESTIONS_LAB_PLAN.md, Architecture D). Only 'static' works.")
    if mode != "static": raise LabError(f"{slug}: data.mode must be 'static', not {mode!r}")
    files = data.get("files") or []
    if not files: raise LabError(f"{slug}: a static piece lists its data files under data.files")
    for f in files:
        if "/" in str(f) or str(f).startswith("."): raise LabError(f"{slug}: data file {f!r} must be a plain file name under data/")
        if not (src / "data" / f).is_file(): raise LabError(f"{slug}: data file {f!r} not found under data/")
    if not (src / "data" / "PROVENANCE.md").is_file(): raise LabError(f"{slug}: a static piece needs data/PROVENANCE.md")
    thumb = cfg.get("thumbnail")
    if thumb and not (src / str(thumb)).is_file(): raise LabError(f"{slug}: thumbnail {thumb!r} not found")
    listed = bool(cfg.get("listed", True))
    return {"slug": slug, "src": src, "title": title, "description": desc, "status": status, "mode": mode, "files": [str(f) for f in files], "thumbnail": str(thumb) if thumb else None, "layout": layout, "listed": listed}


def _atomic(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f".{path.name}.tmp"); tmp.write_text(text); os.replace(tmp, path)


def render_page(piece: dict, assets_ver: str) -> str:
    """index.html with its tokens and data placeholders filled. The data is inlined so the page works from disk (no fetch)."""
    text = (piece["src"] / "index.html").read_text()
    single = piece.get("layout") == "single"
    up = "../../" if single else "../../../"                         # public/lab/<slug>/ is two levels below public/; a dated folder is three
    for token, value in (("{{title}}", html.escape(piece["title"])), ("{{description}}", html.escape(piece["description"], quote=True)),
                         ("{{assets}}", f"{up}assets/{assets_ver}"), ("{{vendor}}", VENDOR_PATH_SINGLE if single else VENDOR_PATH)):
        text = text.replace(token, value)
    def inline(m):
        name = m.group(1)
        if name not in piece["files"]: raise LabError(f"{piece['slug']}: index.html inlines {name!r}, which is not listed under data.files")
        body = (piece["src"] / "data" / name).read_text(encoding="utf-8")
        if "</" in body: raise LabError(f"{piece['slug']}: {name} contains '</' and cannot be inlined in a script tag")
        return body
    text = PLACEHOLDER_RE.sub(inline, text)
    left = re.findall(r"\{\{[a-z]+\}\}", text)
    if left: raise LabError(f"{piece['slug']}: index.html still has tokens {sorted(set(left))}")
    return text


def _stage_files(piece: dict, staging: Path, page: str, ver: str, date: str, published_at: str) -> dict:
    """Write one complete version (page, piece.js/css, data, optional thumbnail, og.png, lab.json) into `staging`. Returns the record."""
    from . import social
    (staging / "data").mkdir(parents=True)
    for name in ("piece.js", "piece.css"): shutil.copyfile(piece["src"] / name, staging / name)
    for name in piece["files"] + ["PROVENANCE.md"]: shutil.copyfile(piece["src"] / "data" / name, staging / "data" / name)
    thumb_src = (piece["src"] / piece["thumbnail"]) if piece["thumbnail"] else None
    if thumb_src: shutil.copyfile(thumb_src, staging / "thumb.png")
    png_bytes = social.render_lab_card(piece["title"], piece["description"], thumb_src, staging / "og.png")
    rel_dir = f"lab/{piece['slug']}" if piece["layout"] == "single" else f"lab/{piece['slug']}/{date}"
    meta_block = social.meta_tags(
        title=piece["title"],
        description=piece["description"],
        url=f"{social.SITE_URL}{rel_dir}/",
        image_url=social.image_url_with_version(f"{rel_dir}/og.png", png_bytes),
        image_alt=piece["title"],
        og_type="article",
        include_description_meta=('name="description"' not in page),
    )
    (staging / "index.html").write_text(social.inject_meta(page, meta_block))
    record = {"slug": piece["slug"], "title": piece["title"], "description": piece["description"], "date": date, "published_at": published_at, "data_mode": piece["mode"],
              "thumbnail": "thumb.png" if piece["thumbnail"] else None, "assets": ver,
              "data": {n: sha256(staging / "data" / n) for n in piece["files"]}}
    if piece["layout"] == "single": record["layout"] = "single"
    if not piece.get("listed", True): record["listed"] = False
    (staging / "lab.json").write_text(json.dumps(record, indent=2) + "\n")
    return record


def publish(slug: str, date: str, published_at: str, public_root: Path | None = None, content_root: Path | None = None) -> dict:
    """Dated piece: write public/lab/<slug>/<date>/, the bare-URL redirect and the picker. Single-version piece (lab.yml versions: single): replace
    public/lab/<slug>/ with the page itself, staged and swapped so a failure keeps the previous page; remove old dated folders; refresh the picker. Returns the record."""
    from . import assemble
    public_root = public_root or ROOT / "public"
    if not DATE_RE.match(date): raise LabError(f"date must be YYYY-MM-DD, not {date!r}")
    piece = load_piece(slug, content_root)
    if piece["status"] != "published": raise LabError(f"{slug}: status is {piece['status']!r}; set it to 'published' in lab.yml to publish")
    ver = assemble.copy_assets(public_root, shared=True)            # public/assets/<hash>/ (a no-op when it already exists)
    page = render_page(piece, ver)
    base = public_root / "lab" / slug
    if piece["layout"] == "single":
        labdir = base.parent; labdir.mkdir(parents=True, exist_ok=True)
        staging, old = labdir / f".{slug}.tmp", labdir / f".{slug}.old"
        shutil.rmtree(staging, ignore_errors=True); shutil.rmtree(old, ignore_errors=True)
        try:
            staging.mkdir(); record = _stage_files(piece, staging, page, ver, date, published_at)
            if base.exists(): os.replace(base, old)                  # the previous page (and any old dated folders) steps aside ...
            try: os.replace(staging, base)                           # ... and the complete new one takes its place
            except OSError:
                if old.exists(): os.replace(old, base)
                raise
        finally:
            shutil.rmtree(staging, ignore_errors=True)
        shutil.rmtree(old, ignore_errors=True)
        write_index(public_root)
        return record
    final, staging = base / date, base / f".{date}.tmp"
    shutil.rmtree(staging, ignore_errors=True); staging.mkdir(parents=True)
    record = _stage_files(piece, staging, page, ver, date, published_at)
    shutil.rmtree(final, ignore_errors=True); os.replace(staging, final)
    write_index(public_root)
    return record


ASSET_REF = re.compile(r"assets/[0-9a-f]{10}/")


def rebuild(public_root: Path) -> list:
    """Repoint every published Lab version's page at the current site-level public/assets/<hash>/ (the one rebuild-site keeps), refresh its og.png/social tags, then rewrite the redirects and picker.
    Only the shared theme path and social metadata change: a version's piece, data and thumbnail are never touched, so a published version's content stays frozen while its styling follows the site
    (the page is repointed at the current shared assets, because rebuild-site deletes the assets no page references). A public root without a lab folder is left alone. Returns the versions repointed."""
    from . import assemble, social
    labdir = public_root / "lab"
    if not labdir.is_dir(): return []
    ver = assemble.copy_assets(public_root, shared=True)
    done = []
    for d in sorted(p for p in labdir.iterdir() if p.is_dir() and not p.name.startswith(".")):
        single = _is_single(d)
        for v, vdir in _version_dirs(d):
            page = vdir / "index.html"; text = page.read_text(); new = ASSET_REF.sub(f"assets/{ver}/", text)
            rec = json.loads((vdir / "lab.json").read_text())
            thumb_path = (vdir / rec["thumbnail"]) if rec.get("thumbnail") else None
            png_bytes = social.render_lab_card(rec["title"], rec["description"], thumb_path, vdir / "og.png")
            rel_dir = f"lab/{d.name}" if single else f"lab/{d.name}/{v}"
            meta_block = social.meta_tags(
                title=rec["title"],
                description=rec["description"],
                url=f"{social.SITE_URL}{rel_dir}/",
                image_url=social.image_url_with_version(f"{rel_dir}/og.png", png_bytes),
                image_alt=rec["title"],
                og_type="article",
                include_description_meta=('name="description"' not in social._OG_BLOCK_RE.sub("", new)),
            )
            new = social.inject_meta(new, meta_block)
            if new != text:
                _atomic(page, new)
                if rec.get("assets") != ver:
                    rec["assets"] = ver; _atomic(vdir / "lab.json", json.dumps(rec, indent=2) + "\n")
                done.append(f"{d.name}/{v}" if vdir != d else d.name)
    write_index(public_root)
    return done


def _is_single(slug_dir: Path) -> bool:
    """A single-version piece keeps its lab.json (with layout: single) directly in public/lab/<slug>/."""
    f = slug_dir / "lab.json"
    return f.is_file() and json.loads(f.read_text()).get("layout") == "single"


def _version_dirs(slug_dir: Path) -> list:
    """[(version name, folder)] of one piece, newest first. A single-version piece has one: (its publish date, the slug folder itself)."""
    if _is_single(slug_dir): return [(json.loads((slug_dir / "lab.json").read_text())["date"], slug_dir)]
    return [(v, slug_dir / v) for v in versions(slug_dir)]


def versions(slug_dir: Path) -> list:
    """Published version dates of one piece, newest first (a dated version counts when its lab.json exists; a single-version piece has one: its publish date)."""
    if _is_single(slug_dir): return [json.loads((slug_dir / "lab.json").read_text())["date"]] if slug_dir.is_dir() else []
    return sorted((d.name for d in slug_dir.iterdir() if d.is_dir() and DATE_RE.match(d.name) and (d / "lab.json").is_file()), reverse=True) if slug_dir.is_dir() else []


def published_pieces(public_root: Path) -> list:
    """Published pieces in Lab order, with the latest version of each piece."""
    out = []
    lab = public_root / "lab"
    for d in sorted(p for p in lab.iterdir() if p.is_dir() and not p.name.startswith(".")) if lab.is_dir() else []:
        vs = versions(d)
        if vs:
            single = _is_single(d)
            rec = json.loads(((d if single else d / vs[0]) / "lab.json").read_text())
            out.append({**rec, "versions": vs, "layout": "single" if single else "dated"})
    by_slug = {piece["slug"]: piece for piece in out}
    # Unplaced pieces appear alphabetically between the two editorial groups.
    middle = sorted(by_slug.keys() - set(LAB_INDEX_FIRST) - set(LAB_INDEX_LAST))
    order = (*LAB_INDEX_FIRST, *middle, *LAB_INDEX_LAST)
    return [by_slug[slug] for slug in order if slug in by_slug]


def _redirect(latest: str) -> str:
    return ('<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
            f'<title>Latest version</title><meta http-equiv="refresh" content="0; url={latest}/index.html"></head>'
            f'<body><p><a href="{latest}/index.html">Latest version: {latest}</a></p></body></html>\n')


def picker_html(pieces: list, public_root: Path | None = None) -> str:
    from . import social
    esc = html.escape
    cards = []
    for p in pieces:
        href = f'{esc(p["slug"])}/index.html'
        where = esc(p["slug"]) if p.get("layout") == "single" else f'{esc(p["slug"])}/{esc(p["date"])}'      # a single-version piece has no date folder
        thumb = (f'<img src="{where}/{esc(p["thumbnail"])}" alt="" width="320" height="200" loading="lazy">' if p.get("thumbnail")
                 else "")
        cards.append(f'<li class="piece-card"><a href="{href}">{thumb}<span class="piece-title">{esc(p["title"])}</span></a>'
                     f'<p>{esc(p["description"])}</p><p class="meta">Published {esc(p["date"])}</p></li>')
    body = f'<ul class="piece-list">{"".join(cards)}</ul>' if cards else "<p>No pieces published yet.</p>"
    social_meta = social.meta_tags(
        title="Data Visualization Lab · Working Macro",
        description="Interactive U.S. macroeconomic visualizations and data tools by Mike Konczal.",
        url=f"{social.SITE_URL}lab/",
        image_url=social.site_image_url(public_root),
        image_alt=social.SITE_NAME,
    )
    return ('<!doctype html>\n<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
            f'<title>Data Visualization Lab</title>{social_meta}<link rel="stylesheet" href="../site/theme.css?v=8"><link rel="stylesheet" href="../site/lab.css"></head>\n'
            '<body><main class="wrap lab-index"><p class="back"><a href="../index.html">Working Macro</a></p><h1>Data Visualization Lab</h1>'
            f'{body}</main></body></html>\n')


def write_index(public_root: Path) -> list:
    """Rewrite each dated piece's bare-URL redirect and the picker. A single-version piece's index.html is the page itself and is never touched. Returns the pieces listed."""
    pieces = published_pieces(public_root)
    for p in pieces:
        if p["layout"] != "single": _atomic(public_root / "lab" / p["slug"] / "index.html", _redirect(p["versions"][0]))
    _atomic(public_root / "lab" / "index.html", picker_html([p for p in pieces if p.get("listed", True)], public_root))
    from . import llms
    llms.write(public_root)
    return pieces
