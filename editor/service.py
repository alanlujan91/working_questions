"""Orchestration: story text + registry + collection adapters -> reader files. Shared by the CLI and the (step 4) web service."""
import concurrent.futures
import hashlib
import importlib
import json
import os
import re
import shutil
import threading
from pathlib import Path

from . import frontmatter, assemble, editions, questions, registry, social
from .adapters.base import BuildError, CollectionAdapter, _edition_field
from .story import Chart, directive_text, parse

ROOT = registry.ROOT
_ASSETS_LOCK = threading.Lock()


def build_adapters(collections: dict) -> dict:
    """One adapter per collection in editor/pages.yml. An entry with an `adapter:` key loads editor/adapters/<key>.py (a subclass with
    that collection's special rules); an entry without one gets the plain CollectionAdapter. That is the path a new release takes."""
    out = {}
    for name, spec in collections.items():
        key = (spec or {}).get("adapter")
        out[name] = importlib.import_module(f".adapters.{key}", __package__).ADAPTER if key else CollectionAdapter(name)
    return out


ADAPTERS = build_adapters(registry.load()[1])


def read_story(page) -> str:
    return page.story_path.read_text() if page.story_path.exists() else ""


def read_png_titles(page):
    path = page.story_path.with_name("png-titles.json")
    return json.loads(path.read_text()) if path.exists() else {}


def _resolve_empty_collection(ref) -> dict:
    """Resolve metadata for a collection with zero placed charts without spawning R."""
    ed_id = ref.edition_id
    ed_status = None
    if ref.edition and Path(ref.edition).is_file():
        ed_path = Path(ref.edition)
        ed_build = _edition_field(ed_path, "build_id")
        if ed_build != ref.build_id:
            raise BuildError(f"Edition references build {ed_build}, not {ref.build_id}")
        ed_id = ed_id or _edition_field(ed_path, "release_id")
        ed_status = _edition_field(ed_path, "status")
    return {"results": {}, "edition_id": ed_id, "edition_status": ed_status}


def resolve_page(page, text: str, refs: dict | None = None, min_reference_month: str | None = None) -> dict:
    """Parse the story and resolve every placement against its collection's selected build. No files written."""
    parsed = parse(text)
    result = {"parsed": parsed, "meta": None, "resolved": {}, "errors": [], "builds": {}}
    per_coll = {}
    active = []
    for coll in page.collections:
        adapter = ADAPTERS[coll]
        mine = [c for c in parsed.charts if c.collection == coll]
        try:
            ref = (refs or {}).get(coll) or adapter.resolve_build(ROOT, min_reference_month)
        except BuildError as e:
            per_coll[coll] = ("error", e, mine)
            continue
        if not mine:
            try:
                per_coll[coll] = ("ok", ref, _resolve_empty_collection(ref))
            except BuildError as e:
                per_coll[coll] = ("error", e, mine)
        else:
            active.append((coll, adapter, ref, mine))
    if len(active) == 1:
        coll, adapter, ref, mine = active[0]
        try:
            out = adapter.run_resolver(ref, [{"occurrence": c.occurrence, "chart_id": c.chart_id, "window": c.window} for c in mine])
            per_coll[coll] = ("ok", ref, out)
        except BuildError as e:
            per_coll[coll] = ("error", e, mine)
    elif len(active) > 1:
        def _run_one(item):
            coll, adapter, ref, mine = item
            return coll, ref, adapter.run_resolver(ref, [{"occurrence": c.occurrence, "chart_id": c.chart_id, "window": c.window} for c in mine])
        with concurrent.futures.ThreadPoolExecutor(max_workers=len(active)) as pool:
            futs = {item[0]: pool.submit(_run_one, item) for item in active}
            for item in active:
                coll, _, _, mine = item
                try:
                    _, ref, out = futs[coll].result()
                    per_coll[coll] = ("ok", ref, out)
                except BuildError as e:
                    per_coll[coll] = ("error", e, mine)
    for coll in page.collections:
        entry = per_coll[coll]
        if entry[0] == "error":
            _, e, mine = entry
            result["errors"].append(f"{coll}: {e}")
            for c in mine:
                result["resolved"][c.occurrence] = {"status": "unavailable", "reason": f"No eligible {coll} build: {e}"}
            continue
        _, ref, out = entry
        result["builds"][coll] = ref
        result["resolved"].update(out["results"])
        result.setdefault("sources", []).append({"collection": coll, "reference_month": ref.reference_month, "build_id": ref.build_id, "run_id": ref.run_id})
        result["meta"] = result["meta"] or {"reference_month": ref.reference_month, "build_id": ref.build_id, "run_id": ref.run_id,
                                            "edition_id": out.get("edition_id"), "edition_status": out.get("edition_status"), "built_at": ref.built_at, "retrieved_at": ref.retrieved_at}
        if getattr(ref, "rehearsal", False): result["meta"]["rehearsal"] = True
    for c in parsed.charts:
        if c.collection not in page.collections:
            result["resolved"][c.occurrence] = {"status": "unknown", "reason": f"Collection '{c.collection}' is not allowed on page '{page.id}'."}
            parsed.diagnostics.append({"line": c.line, "level": "error", "message": f"collection '{c.collection}' not allowed on this page"})
    return result


def utc_now() -> str:
    """The one clock read for publication: a UTC stamp. publish() takes its time from here (or an injected `now`), and so does the date the editor
    shows for today's snapshot, so the two cannot disagree about which New York day it is."""
    import datetime
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def today_snapshot_date() -> str:
    return snapshot_date(utc_now())


def snapshot_date(published_at: str) -> str:
    """The date key (America/New_York, like the page's "Last updated" line) of a question snapshot published at `published_at` (UTC stamp)."""
    return assemble._date(published_at).isoformat()


def _copy_resolved(r: dict) -> dict:
    """Shallow-copy a resolved page dict (and each chart spec) so render_files never mutates a caller's cached result."""
    return {
        **r,
        "meta": dict(r["meta"]) if r.get("meta") is not None else None,
        "resolved": {k: ({**v, "spec": dict(v["spec"])} if isinstance(v.get("spec"), dict) else dict(v)) for k, v in r["resolved"].items()},
    }


def render_files(page, text: str, out_dir: Path, mode: str = "draft", refs: dict | None = None, published_at: str | None = None, png_titles=None, editor_preview=False, prior_publication=None,
                 public_root: Path | None = None, content_root: Path | None = None, text_updated_at: str | None = None, source_lines: bool = False, resolved: dict | None = None) -> dict:
    """Write index.html, library.html and the asset directory into out_dir (created if needed). Returns a summary.

    draft:     assets/<hash>/ (everything, vendor libraries included) is copied next to the pages, so a preview is self-contained.
    published: out_dir is a staging folder. Its pages reference the site-level public/assets/<hash>/ and public/site/vendor/ by paths
               relative to their FINAL home, public/releases/<slug>/<YYYY-MM>/, and carry the edition dropdown data."""
    if png_titles is None:
        png_titles = read_png_titles(page)
    r = _copy_resolved(resolved) if resolved is not None else resolve_page(page, text, refs)
    if r["meta"] is None:
        raise BuildError("; ".join(r["errors"]) or "no data build available")
    question = editions.is_question(page)
    # A release edition is keyed by its reference month; a question snapshot by its publication date (None for a draft: it has no prior record).
    month = (snapshot_date(published_at) if published_at else None) if question else r["meta"]["reference_month"]
    published = mode == "published"
    pub = public_root or page.root / "public"
    release_dir = (public_root / page.route) if public_root else page.out_dir          # public/releases/<slug>
    # The record of the month being published: first and last published times (rebuilds and republishing keep the original first time).
    prior = prior_publication if prior_publication is not None else ((_read_json(release_dir / month / "status.json") or {}) if month else {})
    first = prior.get("first_published_at") or prior.get("published_at")
    r["meta"]["first_published_at"] = first or published_at
    r["meta"]["published_at"] = published_at or prior.get("published_at")
    r["meta"]["sources"] = r.get("sources", [])           # every collection's period is displayed, not just the first
    r["meta"]["graphics_updated_at"] = r["meta"]["published_at"]        # question pages print both dates under the title: graphics (publish) and text (last content change)
    r["meta"]["text_updated_at"] = text_updated_at or r["meta"]["published_at"]
    out_dir.mkdir(parents=True, exist_ok=True)
    if published:
        slug = editions.page_slug(page)
        if not slug: raise BuildError(f"page {page.id}: only releases/<slug> and questions/<slug> pages are published as editions")
        if month is None: raise BuildError(f"page {page.id}: a published question snapshot needs a publication time")
        ver = assemble.copy_assets(out_dir, shared=True)
        final = pub / page.route / month
        asset_href = os.path.relpath(pub / "assets" / ver, final).replace(os.sep, "/")
        vendor_href = os.path.relpath(pub / "site" / "vendor", final).replace(os.sep, "/")
        home = os.path.relpath(pub / "index.html", final).replace(os.sep, "/")
        known = [month]
        ed_info = {"slug": slug, "months": known, "current": month, "frequency": page.frequency, **({"section": "questions"} if question else {})}
    else:
        ver = assemble.copy_assets(out_dir)
        asset_href = vendor_href = ed_info = None
        home = assemble.relhome(out_dir)
    index = None
    fm = frontmatter.split(text)[0] if question else {}       # the title and answer this text carries (a frozen edition carries its own)
    q_entry = next((e for e in questions.load(content_root) if e["slug"] == page.route.split("/")[-1]), None) if question else None
    answer = (fm.get("answer") or None) if "answer" in fm else ((q_entry or {}).get("answer") or None if question else None)   # the homepage's one-sentence answer, shown as the italic deck under the title
    social_meta = lib_social_meta = ""
    if published:
        if question:
            q_title = fm.get("title") or page.title
            card_desc = answer or (q_entry or {}).get("summary")
            png_bytes = social.render_question_card(q_title, card_desc, out_dir / "og.png")
            img_url = social.image_url_with_version(f"questions/{slug}/{month}/og.png", png_bytes)
            social_meta = social.meta_tags(
                title=q_title,
                description=card_desc or social.SITE_DESCRIPTION,
                url=f"{social.SITE_URL}questions/{slug}/{month}/",
                image_url=img_url,
                image_alt=q_title,
                og_type="article",
            )
        else:
            heading = assemble.page_heading(page, r["meta"])
            coll = next(iter(r["builds"]))
            build_dir = ADAPTERS[coll].build_dir(r["builds"][coll])
            resolved_specs = {occ: res["spec"] for occ, res in r["resolved"].items() if res.get("status") == "built" and isinstance(res.get("spec"), dict)}
            stats = social.extract_release_stats(slug, build_dir, resolved_specs)
            pub_stamp = r["meta"].get("published_at")
            updated_label = ""
            if pub_stamp:
                d = assemble._date(pub_stamp)
                updated_label = f"Updated {d:%B} {d.day}, {d.year}"
            png_bytes = social.render_release_card(heading, stats, updated_label, out_dir / "og.png")
            img_url = social.image_url_with_version(f"releases/{slug}/{month}/og.png", png_bytes)
            social_meta = social.meta_tags(
                title=heading,
                description=social.release_description(stats, heading),
                url=f"{social.SITE_URL}releases/{slug}/{month}/",
                image_url=img_url,
                image_alt=heading,
                og_type="article",
            )
            lib_social_meta = social.meta_tags(
                title=page.library_title,
                description=f"All charts for {heading} on Working Macro.",
                url=f"{social.SITE_URL}releases/{slug}/{month}/library.html",
                image_url=img_url,
                image_alt=heading,
                og_type="article",
            )
    # Library: neutral titles for every registered chart of the first collection that offers one (none => no library page).
    lib_coll = None if question else next((c for c in page.collections if getattr(ADAPTERS[c], "HAS_LIBRARY", False) and c in r["builds"]), None)   # question pages have no chartbook
    pairs = [("index.html", index)]
    if lib_coll:
        ref = r["builds"][lib_coll]
        body = ADAPTERS[lib_coll].run_resolver(ref, [], root=ROOT, chartbook=True)["chartbook"]
        library = assemble.build_library(ref.public(), body, mode=mode, home_href=home, ver=ver, title=page.library_title, png_titles=png_titles, editor_page=page.id if editor_preview else None,
                                         rehearsal=bool(r["meta"].get("rehearsal")), asset_href=asset_href, vendor_href=vendor_href, editions=ed_info and {**ed_info, "kind": "library.html"}, source=assemble.data_source(lib_coll),
                                         social_meta=lib_social_meta)
        pairs.insert(0, ("library.html", library))
    # Bundle the frozen build CSV so reader downloads also work on local file URLs.
    for placement in r["parsed"].charts:
        chart = r["resolved"].get(placement.occurrence, {})
        read_csv = getattr(ADAPTERS.get(placement.collection), "chart_csv", None)
        if read_csv and chart.get("status") == "built":
            chart["spec"]["csv"] = read_csv(r["builds"][placement.collection], placement.chart_id)
    index = assemble.build_briefing(page, r["parsed"], r["meta"], r["resolved"], answer=answer, page_title=fm.get("title") or None, source_lines=source_lines and not published, mode=mode, home_href=home, ver=ver, library_href="library.html" if lib_coll else None, library_label=page.library_title, png_titles=png_titles,
                                    asset_href=asset_href, vendor_href=vendor_href, editions=ed_info and {**ed_info, "kind": "index.html"}, social_meta=social_meta)
    pairs[-1] = ("index.html", index)
    for name, content in pairs:   # entry file last: it is the commit point
        tmp = out_dir / f".{name}.tmp"
        tmp.write_text(content); os.replace(tmp, out_dir / name)
    return {"out": str(out_dir), "meta": r["meta"], "diagnostics": r["parsed"].diagnostics, "assets": ver,
            "charts": len(r["parsed"].charts), "errors": r["errors"], "builds": r["builds"]}


def seed_story(page, edition_path: Path) -> str:
    """One-time seed from the curated edition: chart order only (assessment/findings are empty in Oct). Refuses to overwrite."""
    import yaml
    if page.story_path.exists():
        raise FileExistsError(f"{page.story} already exists; seeding never overwrites an existing story")
    ed = yaml.safe_load(edition_path.read_text())
    parts = []
    if (ed.get("assessment") or "").strip():
        parts.append(ed["assessment"].strip())
    if ed.get("findings"):
        parts.append("\n".join("- " + f for f in ed["findings"]))
    parts += [directive_text(page.collections[0], c["id"]) for c in ed["charts"]]
    text = "\n\n".join(parts) + "\n"
    page.story_path.parent.mkdir(parents=True, exist_ok=True)
    page.story_path.write_text(text)
    return text


def story_edition_path(page) -> Path:
    return page.story_path.with_name("edition.json")


def _read_json(p: Path):
    try: return json.loads(p.read_text())
    except Exception: return None


def rollover_story(page, ref, default_ids: list | None = None) -> dict:
    """Editorial rollover for a page that follows a monthly release (CPI).

    Same reference month as the story's edition marker: nothing changes (in-progress prose survives every rebuild of that edition).
    New month: archive the story, then write a fresh one that keeps the previous section order, chart IDs and windows
    (chart directives and Markdown headings) with ALL other prose blank. First time with no story: seed from default_ids.
    Never overwrites an archive. A rehearsal build rolls over like any other, so the rehearsal story is archived, not lost."""
    marker = story_edition_path(page); cur = _read_json(marker)
    coll = page.collections[0]
    def write_marker(rolled_from):
        rec = {"reference_month": ref.reference_month, "build_id": ref.build_id, "rehearsal": bool(getattr(ref, "rehearsal", False)), "rolled_from": rolled_from,
               "rolled_at": __import__("datetime").datetime.now(__import__("datetime").timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")}
        page.story_path.parent.mkdir(parents=True, exist_ok=True); marker.write_text(json.dumps(rec, indent=2) + "\n"); return rec
    if cur and cur.get("reference_month") == ref.reference_month and page.story_path.exists():
        return {"action": "preserved", "reference_month": ref.reference_month}
    if not page.story_path.exists():
        ids = default_ids or []
        page.story_path.parent.mkdir(parents=True, exist_ok=True)
        page.story_path.write_text("\n\n".join(directive_text(coll, i) for i in ids) + ("\n" if ids else ""))
        write_marker(None); return {"action": "seeded", "charts": len(ids), "reference_month": ref.reference_month}
    old = page.story_path.read_text(); parsed = parse(old)
    tag = (cur or {}).get("reference_month") or "unknown"
    arch = page.story_path.parent / "archive"; arch.mkdir(exist_ok=True)
    dest = arch / f"story-{tag}.md"; n = 2
    while dest.exists(): dest = arch / f"story-{tag}-{n}.md"; n += 1
    dest.write_text(old)
    parts = []
    for b in parsed.blocks:
        if isinstance(b, Chart): parts.append(directive_text(b.collection, b.chart_id, b.window, b.show_title))
        else:
            heads = [ln for ln in b.text.split("\n") if ln.startswith("#")]
            if heads: parts.append("\n".join(heads))
    page.story_path.write_text("\n\n".join(parts) + ("\n" if parts else ""))
    write_marker(tag); return {"action": "rolled", "archived_to": str(dest.relative_to(page.root)), "charts": len(parsed.charts), "reference_month": ref.reference_month, "rolled_from": tag}


def _atomic_copy(src: Path, dst: Path):
    tmp = dst.with_name(f".{dst.name}.tmp"); shutil.copyfile(src, tmp); os.replace(tmp, dst)


def validate_candidate(stage: Path, expect_charts: int, public_root: Path | None = None):
    """A complete candidate must have both pages, its shared asset directory, parseable specs and one mount per built chart.
    The vendor libraries it references are loaded from public/site/vendor/, so they must exist there."""
    public_root = public_root or ROOT / "public"
    idx = (stage / "index.html").read_text()
    m = re.search(r'<script id="specs" type="application/json">(.*?)</script>', idx, re.S)
    if not m: raise ValueError("candidate has no spec block")
    specs = json.loads(m.group(1).replace("<\\/", "</"))
    mounts = len(re.findall(r'class="mount" data-occ="', idx))
    if mounts != len(specs): raise ValueError(f"{mounts} mounts but {len(specs)} specs")
    ver = re.search(r'assets/([0-9a-f]{10})/theme.css', idx).group(1)
    for n, _ in assemble.SHARED_ASSET_FILES:
        if not (stage / "assets" / ver / n).is_file(): raise ValueError(f"missing asset {n}")
    for n, _ in assemble.VENDOR_FILES:
        if not (public_root / "site" / "vendor" / n).is_file(): raise ValueError(f"missing vendor library {n}")
    if 'href="library.html"' in idx and not (stage / "library.html").is_file(): raise ValueError("missing library.html")
    return ver


def _activate(stage: Path, public_root: Path, month_dir: Path, ver: str, record: dict, _fail_before_entry: bool = False) -> None:
    """Add the shared assets (immutable, added first), then replace library.html and, as the commit point, index.html; status.json last.
    A failure before the commit point leaves the previous pages untouched."""
    assets = public_root / "assets"; assets.mkdir(parents=True, exist_ok=True)
    with _ASSETS_LOCK:
        if not (assets / ver).exists():
            tmp = assets / f".{ver}.tmp"; shutil.rmtree(tmp, ignore_errors=True)
            shutil.copytree(stage / "assets" / ver, tmp); os.replace(tmp, assets / ver)
    if _fail_before_entry: raise RuntimeError("injected failure before the commit point")
    month_dir.mkdir(parents=True, exist_ok=True)
    library = month_dir / "library.html"
    updating_library = (stage / "library.html").is_file()
    backup = stage / "previous-library.html"
    if updating_library:
        if library.is_file():
            shutil.copyfile(library, backup)
        _atomic_copy(stage / "library.html", library)
    if (stage / "og.png").is_file():
        _atomic_copy(stage / "og.png", month_dir / "og.png")
    try:
        _atomic_copy(stage / "index.html", month_dir / "index.html")
    except OSError:
        if updating_library:
            if backup.exists():
                _atomic_copy(backup, library)
            else:
                library.unlink(missing_ok=True)
        raise
    tmp = month_dir / ".status.json.tmp"; tmp.write_text(json.dumps(record, indent=2) + "\n"); os.replace(tmp, month_dir / "status.json")


BLOCKING_STATUSES = ("unknown", "unavailable", "absent")


def publish_problems(page, text: str, refs: dict, strict: bool = False, resolved: dict | None = None) -> list:
    """The publish gate, shared by the editor's Publish (server.State.publish) and graphics refresh: resolve `text` against `refs` and list what must stop a
    publication, as [{"line", "message"}]. Always blocking: story syntax errors, a collection with no eligible build, a chart that is unknown, unavailable or
    absent in its build, and a saved window the chart does not offer. `strict` (refresh: no human is there to click through a confirmation) also blocks charts
    that are pending or held in the build, which the editor only asks about."""
    r = resolved if resolved is not None else resolve_page(page, text, refs)
    problems = [d for d in r["parsed"].diagnostics if d["level"] == "error"] + [{"line": 0, "message": e} for e in r["errors"]]
    bad = BLOCKING_STATUSES + (("pending", "held") if strict else ())
    for c in r["parsed"].charts:
        res = r["resolved"].get(c.occurrence, {}); name = f"{c.collection}/{c.chart_id}"
        if res.get("status") in bad:
            problems.append({"line": c.line, "message": f"{name}: {res.get('reason') or res.get('status')} ({res.get('status')})"})
        if res.get("window_ok") is False:
            problems.append({"line": c.line, "message": f"{name}: {res.get('window_reason')}"})
    return problems


def story_sha256(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def text_updated_at(page, text: str, key: str, now: str, content_root: Path | None = None) -> str:
    """When the story's content last CHANGED, for a question snapshot about to be frozen under date `key`. Compared by hash with the snapshot this one
    replaces (the same date) or follows (the newest earlier one): identical text carries that snapshot's text_updated_at forward, so a graphics refresh does not
    move it; changed text, or a first snapshot, gets `now`. Never derived from the publish time alone."""
    ed = editions.editions_dir(page, content_root); snaps = editions.snapshots(ed)
    prev = key if key in snaps else next((k for k in reversed(snaps) if k < key), None)
    if prev:
        fz = ed / prev; rec = _read_json(fz / "edition.json") or {}
        prev_sha = rec.get("story_sha256") or story_sha256((fz / "story.md").read_text())
        if prev_sha == story_sha256(text):
            return rec.get("text_updated_at") or rec.get("published_at") or now
    return now


def publish(page, text: str, refs: dict, story_revision: str, stage_root: Path, public_root: Path | None = None, content_root: Path | None = None,
            _fail_before_entry: bool = False, png_titles=None, now: str | None = None, resolved: dict | None = None) -> dict:
    """Publish a releases/<slug> page (reference month YYYY-MM) or a questions/<slug> page (snapshot date YYYY-MM-DD, any number of collections;
    a question freezes content/questions/<slug>/<date>/ with one build folder per collection and rewrites public/questions/index.json and archive).
    Release flow: Stage a complete candidate, validate it, then activate:
      public/releases/<slug>/<YYYY-MM>/{index.html, library.html, status.json}   (commit point = atomic replace of index.html)
      content/releases/<slug>/<YYYY-MM>/                                          the frozen edition (see editions.py)
      public/releases/<slug>/index.html and library.html (the newest edition, re-homed one level up) and public/releases/index.json
    Republishing a month overwrites that month only; a new month never touches an older one. Assets are immutable and added first,
    so a failure at any earlier step leaves the previous page and its assets untouched. status.json is written after the commit."""
    import secrets
    public_root = public_root or ROOT / "public"
    slug = editions.page_slug(page)
    question = editions.is_question(page)
    if not slug:
        raise BuildError(f"page {page.id}: only releases/<slug> and questions/<slug> pages are published as editions (route {page.route})")
    now = now or utc_now()
    for coll, ref in (refs or {}).items():       # a rehearsal pull is practice data: previewable, never publishable
        if getattr(ref, "preview_only", False):
            raise BuildError(f"{coll} build {ref.build_id} is DRAFT ONLY; validation review is required before publication")
        if getattr(ref, "rehearsal", False):
            raise BuildError(f"{coll} build {ref.build_id} is a REHEARSAL build and cannot be published")
    titles = png_titles if png_titles is not None else read_png_titles(page)
    stage = stage_root / secrets.token_hex(6)
    txt_updated = text_updated_at(page, text, snapshot_date(now), now, content_root) if question else None
    try:
        s = render_files(page, text, stage, mode="published", refs=refs, published_at=now, png_titles=titles, public_root=public_root, content_root=content_root, text_updated_at=txt_updated, resolved=resolved)
        ver = validate_candidate(stage, s["charts"], public_root)
        meta = s["meta"]
        if question:
            # A question snapshot freezes one build per collection it uses, keyed by publication date. Same-day republish replaces that day.
            key = snapshot_date(now)
            sources = [{"collection": c, "reference_month": r.reference_month, "run_id": r.run_id, "build_id": r.build_id, "built_at": r.built_at, "retrieved_at": r.retrieved_at,
                        "edition_id": r.edition_id} for c, r in s["builds"].items()]
            record = {"page": page.id, "kind": "question", "state": "published", "snapshot_date": key, "first_published_at": meta["first_published_at"], "published_at": now,
                      "sources": sources, "story_revision": story_revision, "story_sha256": story_sha256(text), "graphics_updated_at": now, "text_updated_at": txt_updated,
                      "assets": ver, "content_hash": hashlib.sha256((stage / "index.html").read_bytes()).hexdigest()}
            frozen = editions.stage_frozen_question(stage / "_frozen", text=text, png_titles=titles, record=record,
                                                    builds={c: (ADAPTERS[c].build_dir(r), Path(r.edition) if r.edition else None) for c, r in s["builds"].items()})
        else:
            if len(s["builds"]) != 1:
                raise BuildError("a release edition freezes exactly one collection's build")
            coll, ref = next(iter(s["builds"].items()))
            key = meta["reference_month"]
            record = {"page": page.id, "collection": coll, "state": "published", "reference_month": key, "first_published_at": meta["first_published_at"], "published_at": now,
                      "run_id": meta["run_id"], "build_id": meta["build_id"], "edition_id": meta.get("edition_id"), "story_revision": story_revision, "assets": ver,
                      "content_hash": hashlib.sha256((stage / "index.html").read_bytes()).hexdigest(), "built_at": ref.built_at, "retrieved_at": ref.retrieved_at}
            frozen = editions.stage_frozen(stage / "_frozen", text=text, png_titles=titles, record=record, source_build_dir=ADAPTERS[coll].build_dir(ref),
                                           headlines=Path(ref.edition) if ref.edition else None)
        month_dir = public_root / page.route / key
        _activate(stage, public_root, month_dir, ver, record, _fail_before_entry)
        ed_dir = editions.editions_dir(page, content_root)
        editions.place_frozen(frozen, ed_dir / key)
        key_re = editions.edition_key_re(page)
        editions.prune_old_editions(public_root / page.route, key, key_re)
        editions.prune_old_editions(ed_dir, key, key_re)
        if question:
            questions.write_index(public_root, content_root, titles={slug: page.title})
            questions.sync_homepage(public_root, content_root)      # the title/answer in the published text reach the homepage list
        else:
            editions.refresh_indexes(public_root, {slug: page.title}, {slug: page.frequency})
        return record
    finally:
        shutil.rmtree(stage, ignore_errors=True)


def graphics_text(text: str) -> str:
    """The chart directives of a story, in order, with every heading and paragraph dropped: the text of a graphics-only edition.
    Headings go too, because a rolled-over story's headings still describe the previous month."""
    return "\n\n".join(directive_text(c.collection, c.chart_id, c.window, c.show_title, c.title) for c in parse(text).charts) + "\n"


def publish_graphics(page, stage_root: Path, public_root: Path | None = None, content_root: Path | None = None, now: str | None = None) -> dict:
    """Release day with no draft step: publish the release page's newest validated build as soon as it exists.

    New reference month: roll the editor's story over (archive last month's text, keep section order and chart IDs, blank the prose) and publish
    an edition of the chart directives alone, so last month's prose and headings never sit over this month's charts. The briefing text is
    written later in the editor; publishing it replaces this edition.
    Month already published from an older build (a re-run after a late revisions page, say): republish that edition's own frozen text with the new build.
    Same build already published: nothing happens.
    Any chart in the text that is pending, held or unavailable in the build blocks the publication (strict gate: no human is there to confirm)."""
    if not editions.release_slug(page):
        raise BuildError(f"page {page.id}: graphics publishing applies to releases/<slug> pages only")
    if len(page.collections) != 1:
        raise BuildError(f"page {page.id}: a release edition freezes exactly one collection's build")
    coll = page.collections[0]
    ref = ADAPTERS[coll].resolve_build()
    month = ref.reference_month
    ed_dir = editions.editions_dir(page, content_root)
    frozen = ed_dir / month
    if (frozen / "edition.json").is_file():
        rec = json.loads((frozen / "edition.json").read_text())
        if rec.get("build_id") == ref.build_id:
            return {"status": "current", "reference_month": month, "build_id": ref.build_id}
        text, action = (frozen / "story.md").read_text(), "republished with the published text"
    else:
        # The rollover names its archive after the story's edition marker; with no marker yet, the story is the newest frozen month's text.
        marker = story_edition_path(page)
        prior = editions.months(ed_dir)
        if not marker.is_file() and prior:
            last = json.loads((ed_dir / prior[-1] / "edition.json").read_text())
            marker.write_text(json.dumps({"reference_month": last["reference_month"], "build_id": last.get("build_id"), "rehearsal": False, "rolled_from": None,
                                          "rolled_at": None}, indent=2) + "\n")
        rolled = rollover_story(page, ref)
        text = graphics_text(read_story(page))
        action = "new month, graphics only" + (f" (story rolled over; {rolled['archived_to']})" if rolled.get("archived_to") else "")
    if not parse(text).charts:
        raise BuildError(f"page {page.id}: the story names no charts; nothing to publish")
    resolved = resolve_page(page, text, {coll: ref})
    problems = publish_problems(page, text, {coll: ref}, strict=True, resolved=resolved)
    if problems:
        raise BuildError("; ".join(p["message"] for p in problems))
    record = publish(page, text, {coll: ref}, story_sha256(text)[:16], stage_root, public_root=public_root, content_root=content_root, now=now, resolved=resolved)
    return {"status": "published", "action": action, "reference_month": month, "build_id": ref.build_id, "record": record}


def rebuild_site(pages: dict, public_root: Path | None = None, content_root: Path | None = None) -> dict:
    """Regenerate the latest published reader page for each release and question from its newest frozen edition, prune older dated folders
    from public/, rewrite the redirects and indexes, and delete unreferenced public/assets/<hash>/ folders. Published times come from
    edition.json, never the clock, so a rebuild is reproducible. Nothing under content/ is modified."""
    import tempfile
    from .adapters.base import BuildRef, verify_hashes
    public_root = public_root or ROOT / "public"
    social.ensure_site_card(public_root)
    jobs = []
    for page in pages.values():
        slug = editions.page_slug(page)
        if not slug: continue
        question = editions.is_question(page)
        ed_dir = editions.editions_dir(page, content_root)
        keys = (editions.snapshots if question else editions.months)(ed_dir)
        if not keys: continue
        jobs.append((page, slug, question, ed_dir, keys[-1]))

    def _rebuild_one(job):
        page, slug, question, ed_dir, key = job
        fz = ed_dir / key
        rec = json.loads((fz / "edition.json").read_text())
        if question:
            refs = {}
            for src in rec["sources"]:
                c = src["collection"]; verify_hashes(fz / "build" / c)
                ref = BuildRef(src["build_id"], src["run_id"], src["reference_month"], src.get("built_at", ""), edition_id=src.get("edition_id"),
                               retrieved_at=src.get("retrieved_at"), dir=str(fz / "build" / c))
                ref.edition = str(fz / "headlines" / f"{c}.yml") if (fz / "headlines" / f"{c}.yml").is_file() else None
                ref.rehearsal = False; ref.preview_only = False
                refs[c] = ref
        else:
            verify_hashes(fz / "build")
            ref = BuildRef(rec["build_id"], rec["run_id"], rec["reference_month"], rec.get("built_at", ""), edition_id=rec.get("edition_id"),
                           retrieved_at=rec.get("retrieved_at"), dir=str(fz / "build"))
            ref.edition = str(fz / "headlines.yml") if (fz / "headlines.yml").is_file() else None
            ref.rehearsal = False; ref.preview_only = False
            refs = {rec["collection"]: ref}
        text = (fz / "story.md").read_text(); titles = _read_json(fz / "png-titles.json") or {}
        with tempfile.TemporaryDirectory() as td:
            stage = Path(td) / "stage"
            s = render_files(page, text, stage, mode="published", refs=refs, published_at=rec["published_at"], png_titles=titles,
                             prior_publication={"first_published_at": rec.get("first_published_at"), "published_at": rec["published_at"]},
                             public_root=public_root, content_root=content_root, text_updated_at=rec.get("text_updated_at") if question else None)
            ver = validate_candidate(stage, s["charts"], public_root)
            status = {**rec, "assets": ver, "content_hash": hashlib.sha256((stage / "index.html").read_bytes()).hexdigest()}
            _activate(stage, public_root, public_root / page.route / key, ver, status)
        editions.prune_old_editions(public_root / page.route, key, editions.edition_key_re(page))
        return f"{slug}/{key}"

    max_workers = min(len(jobs) or 1, min(8, os.cpu_count() or 4))
    if max_workers <= 1:
        done = [_rebuild_one(j) for j in jobs]
    else:
        with concurrent.futures.ThreadPoolExecutor(max_workers=max_workers) as pool:
            done = list(pool.map(_rebuild_one, jobs))
    titles = {editions.release_slug(p): p.title for p in pages.values() if editions.release_slug(p)}
    editions.refresh_indexes(public_root, titles, {editions.release_slug(p): p.frequency for p in pages.values() if editions.release_slug(p)})
    questions.write_index(public_root, content_root, titles={editions.question_slug(p): p.title for p in pages.values() if editions.question_slug(p)})
    from . import lab as lab_mod
    lab_done = lab_mod.rebuild(public_root)          # Lab pages keep their content; only their shared theme path follows the current assets
    return {"rebuilt": done, "lab_repointed": lab_done, "pruned_assets": editions.prune_assets(public_root)}


def question_staleness(page, root: Path | None = None, content_root: Path | None = None) -> list:
    """Collections whose newest eligible build differs from the build the question's latest snapshot froze. Empty when current or never published.
    Read-only (no edition staging). The editor shows these as "newer data available"; nothing republishes on its own."""
    ed_dir = editions.editions_dir(page, content_root)
    snaps = editions.snapshots(ed_dir)
    if not snaps:
        return []
    rec = _read_json(ed_dir / snaps[-1] / "edition.json") or {}
    out = []
    for src in rec.get("sources", []):
        c = src["collection"]
        try:
            latest = ADAPTERS[c].select_build(root or ROOT, [])
        except BuildError:
            continue
        if getattr(latest, "rehearsal", False) or getattr(latest, "preview_only", False):
            continue                                     # practice and draft-only builds are never "newer data": they cannot be published
        if latest.build_id != src["build_id"]:
            out.append({"collection": c, "snapshot": snaps[-1], "snapshot_build_id": src["build_id"], "snapshot_reference_month": src["reference_month"],
                        "latest_build_id": latest.build_id, "latest_reference_month": latest.reference_month})
    return out


def refresh_question(page, public_root: Path | None = None, content_root: Path | None = None, stage_root: Path | None = None, now: str | None = None) -> dict:
    """Update a question's GRAPHICS without touching its text. Re-pins each collection of the latest snapshot to its newest validated, non-rehearsal build,
    carries that snapshot's story and PNG titles forward byte-identical (the working draft in content/questions/<slug>/story.md is NOT published), and
    publishes a new dated snapshot (same-day replaces). text_updated_at is carried forward by the story-hash comparison in publish().
    Returns {"status": "published"|"current", "changes": [{collection, old, new}], "record"}. Raises BuildError, publishing nothing, if any collection has no
    eligible build, its newest build is a rehearsal or draft-only build, or a NEWER build failed validation (refreshing onto older data would mislead)."""
    if not editions.is_question(page):
        raise BuildError(f"page {page.id}: only question pages refresh their graphics")
    ed_dir = editions.editions_dir(page, content_root); snaps = editions.snapshots(ed_dir)
    if not snaps:
        raise BuildError(f"{page.id} has no published snapshot yet; publish it once from the editor first")
    last = snaps[-1]; rec = _read_json(ed_dir / last / "edition.json") or {}
    text = (ed_dir / last / "story.md").read_text(); titles = _read_json(ed_dir / last / "png-titles.json") or {}
    refs, changes = {}, []
    for src in rec.get("sources", []):
        c = src["collection"]; adapter = ADAPTERS[c]
        try:
            ref = adapter.resolve_build(ROOT)
        except BuildError as e:
            raise BuildError(f"{c}: {e}")
        if getattr(ref, "rehearsal", False) or getattr(ref, "preview_only", False):
            raise BuildError(f"{c}: the newest build {ref.build_id} is a rehearsal or draft-only build and cannot be published")
        rejected = adapter.rejected_builds(ROOT)
        newer_bad = [(n, why) for n, why in rejected if n > ref.build_id and "rehearsal" not in why]      # build ids sort by time
        if newer_bad:
            raise BuildError(f"{c}: build {newer_bad[-1][0]} is newer than {ref.build_id} but failed validation ({newer_bad[-1][1]}); not refreshing onto older data")
        refs[c] = ref
        if ref.build_id != src["build_id"]:
            changes.append({"collection": c, "old": {"build_id": src["build_id"], "reference_month": src["reference_month"]},
                            "new": {"build_id": ref.build_id, "reference_month": ref.reference_month}})
    if not changes:
        return {"status": "current", "changes": [], "snapshot": last}
    resolved = resolve_page(page, text, refs)
    problems = publish_problems(page, text, refs, strict=True, resolved=resolved)         # the same gate as the editor's Publish, stricter: no one is here to confirm a pending or held chart
    if problems:
        raise BuildError("the story cannot be published on the newest data; nothing was published. " + "; ".join(p["message"] for p in problems))
    record = publish(page, text, refs, rec.get("story_revision", ""), stage_root or ROOT / ".editor-work" / "stage", public_root, content_root, png_titles=titles, now=now, resolved=resolved)
    return {"status": "published", "changes": changes, "record": record, "snapshot": record["snapshot_date"]}


def stale_questions(pages: dict, content_root: Path | None = None) -> dict:
    """slug -> question_staleness(...) for every question page whose newest snapshot froze an older build of some collection."""
    out = {}
    for p in pages.values():
        if editions.is_question(p):
            st = question_staleness(p, content_root=content_root)
            if st: out[editions.question_slug(p)] = st
    return out
