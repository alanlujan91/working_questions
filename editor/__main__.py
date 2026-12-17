"""python3 -m editor <command>   (run from the repository root, inside editor/.venv for the Markdown/YAML dependencies)

  preview --page jobs [--out DIR]   static preview of the saved story into DIR (default .editor-work/preview/<page>)
  seed --page jobs                  one-time story seed from the curated edition (never overwrites)
  rollover --page cpi               new reference month: archive the story, keep section order and chart IDs, blank the prose; same month: no change
  [serve] [PAGE] [--open] [--port N]  local browser editor; PAGE (e.g. jobs) opens that page, none opens the main page (all releases and questions)
  pointer --build <build-id>        write collections/jobs/work/released.json for a validated build (used by release.sh)
  publish-graphics --page jobs      publish the newest validated build to public/releases/<slug>/ (briefing, All graphics, homepage date) with no
                                    draft step; a new month rolls the story over and goes out as charts only (used by release.sh)
  questions list|add|current|archive   the question registry (content/questions/questions.yml); each change regenerates public/questions/index.json and the archive
  lab publish <slug>|list           Data Visualization Lab: publish content/lab/<slug>/ as public/lab/<slug>/<today>/ (or, with versions: single in lab.yml, straight to public/lab/<slug>/) and refresh the picker
  about publish|edit                About this page: render content/about/about.md to public/about/index.html; `edit` opens the file
  rebuild-site                      regenerate every published page in public/ from the frozen editions in content/releases/, rewrite the
                                    redirects and releases/index.json, delete unreferenced public/assets/<hash>/ (offline, reproducible)
"""
import argparse
import sys
from pathlib import Path



def _ensure_venv():
    """`python3 -m editor` from the repo root works without activating the venv: re-exec inside editor/.venv if needed."""
    import importlib.util, os
    venv_py = Path(__file__).resolve().parent / ".venv" / "bin" / "python"
    if importlib.util.find_spec("markdown_it") is None or importlib.util.find_spec("yaml") is None or importlib.util.find_spec("PIL") is None:
        if venv_py.exists() and Path(sys.executable).resolve() != venv_py.resolve():
            os.execv(str(venv_py), [str(venv_py), "-m", "editor", *sys.argv[1:]])
        sys.exit("Missing dependencies. One-time setup:  python3 -m venv editor/.venv && editor/.venv/bin/pip install -r editor/requirements.txt")


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(prog="python3 -m editor")
    sub = ap.add_subparsers(dest="cmd")
    for name in ("preview", "seed", "rollover"):
        p = sub.add_parser(name); p.add_argument("--page", required=True); p.add_argument("--out")
    p = sub.add_parser("serve"); p.add_argument("page_name", nargs="?", metavar="PAGE"); p.add_argument("--page"); p.add_argument("--port", type=int, default=8767); p.add_argument("--open", action="store_true", help="open the browser (reuses a running editor)")
    p = sub.add_parser("pointer"); p.add_argument("--build", required=True)
    sub.add_parser("rebuild-site")
    sub.add_parser("publish-graphics").add_argument("--page", required=True)
    sub.add_parser("status", help="show published vs local release status, credentials, and stale questions")
    rp = sub.add_parser("release", help="run a monthly/quarterly release (refresh, build, publish graphics/Lab/questions)")
    rp.add_argument("collection", choices=["jobs", "cpi", "pce", "jolts", "gdp", "eci"])
    rp.add_argument("reference_month", metavar="YYYY-MM")
    rp.add_argument("--estimate", choices=["advance", "second", "third"], help="required for GDP")
    rp.add_argument("--release-date", help="optional release date YYYY-MM-DD (Jobs)")
    rp.add_argument("--rehearsal", action="store_true", help="practice pull; cannot be published")
    rp.add_argument("--skip-preview", action="store_true", help="skip preview assembly")
    rp.add_argument("--dry-run", action="store_true", help="print commands without executing")
    rp.add_argument("--wait", action="store_true", help="retry refresh until complete (for release-morning posting stagger)")
    rp.add_argument("--wait-minutes", type=int, default=10, help="max minutes to wait when --wait is set (default: 10)")
    rp.add_argument("--no-questions", action="store_true", help="skip automatic refresh of stale questions")
    sub.add_parser("about").add_argument("acmd", nargs="?", choices=["publish", "edit"], default="publish")
    lb = sub.add_parser("lab").add_subparsers(dest="lcmd", required=True)
    p = lb.add_parser("publish"); p.add_argument("slug")
    lb.add_parser("list")
    q = sub.add_parser("questions").add_subparsers(dest="qcmd", required=True)
    q.add_parser("list")
    p = q.add_parser("add"); p.add_argument("slug"); p.add_argument("--title", required=True); p.add_argument("--summary"); p.add_argument("--answer", help="one sentence shown when the question is hovered on the homepage"); p.add_argument("--first-published", help="YYYY-MM-DD (default: today, New York)")
    p = q.add_parser("current"); p.add_argument("slug"); p.add_argument("--position", type=int); p.add_argument("--allow-more", action="store_true", help="no longer needed: the homepage holds any number of questions")
    p = q.add_parser("archive"); p.add_argument("slug")
    p = q.add_parser("answer", help="set the one-sentence answer shown when a question is hovered on the homepage (blank or --clear removes it)")
    p.add_argument("slug"); p.add_argument("text", nargs="?", default=""); p.add_argument("--clear", action="store_true")
    p = q.add_parser("refresh", help="update a question's graphics to the newest validated builds; the text is carried forward unchanged")
    p.add_argument("slug", nargs="?"); p.add_argument("--all-stale", action="store_true", help="refresh every question that has newer data")
    q.add_parser("notify", help="print how many questions have newer data (used by the release scripts)")
    argv = list(sys.argv[1:] if argv is None else argv)
    if not argv or (argv[0] not in ("preview", "seed", "rollover", "serve", "pointer", "rebuild-site", "publish-graphics", "status", "release", "questions", "lab", "about", "-h", "--help")):
        argv = ["serve"] + argv        # `python3 -m editor [--page jobs]` serves the editor
    a = ap.parse_args(argv)
    if a.cmd not in ("pointer",):
        _ensure_venv()           # pointer uses only the standard library (release.sh may call it without the venv)
        from . import registry
    if a.cmd == "pointer":
        from .adapters import jobs
        try:
            print(jobs.write_pointer(a.build)); return 0
        except jobs.BuildError as e:
            print(f"pointer NOT written: {e}", file=sys.stderr); return 1
    if a.cmd == "serve":
        from . import server
        page = a.page_name or a.page
        if page and page not in registry.load()[0]:
            print(f"unknown page {page!r}; registered: {', '.join(registry.load()[0])}", file=sys.stderr); return 2
        server.serve(a.port, page, a.open); return 0
    from . import service
    pages, _ = registry.load()
    if a.cmd == "questions":
        return _questions(a, pages, service)
    if a.cmd == "lab":
        return _lab(a)
    if a.cmd == "about":
        from . import about
        try:
            if a.acmd == "edit":
                return about.edit()
            print(f"published {about.publish().relative_to(about.ROOT)}"); return 0
        except about.AboutError as e:
            print(f"about: {e}", file=sys.stderr); return 1
    if a.cmd == "status":
        from . import release
        return release.print_status()
    if a.cmd == "release":
        from . import release
        return release.run_release(
            a.collection,
            a.reference_month,
            estimate=a.estimate,
            release_date=a.release_date,
            rehearsal=a.rehearsal,
            skip_preview=a.skip_preview,
            dry_run=a.dry_run,
            wait=a.wait,
            wait_minutes=a.wait_minutes,
            refresh_questions=not a.no_questions,
        )
    if a.cmd == "rebuild-site":
        res = service.rebuild_site(pages)
        print(f"rebuilt {len(res['rebuilt'])} edition(s): {', '.join(res['rebuilt']) or 'none'}; Lab versions repointed: {', '.join(res['lab_repointed']) or 'none'}; pruned assets: {', '.join(res['pruned_assets']) or 'none'}"); return 0
    if a.page not in pages:
        print(f"unknown page {a.page!r}; registered: {', '.join(pages)}", file=sys.stderr); return 2
    page = pages[a.page]
    if a.cmd == "publish-graphics":
        from .adapters.base import BuildError
        try:
            res = service.publish_graphics(page, registry.ROOT / ".editor-work" / "stage")
        except BuildError as e:
            print(f"publish-graphics: NOT published: {e}", file=sys.stderr); return 1
        if res["status"] == "current":
            print(f"{page.id}: {res['reference_month']} already published from build {res['build_id']}; nothing to do"); return 0
        print(f"{page.id}: published {res['reference_month']} from build {res['build_id']} ({res['action']}) -> public/{page.route}/"); return 0
    if a.cmd == "rollover":
        import yaml
        adapter = service.ADAPTERS[page.collections[0]]
        ref = adapter.resolve_build()
        d = registry.ROOT / "collections" / page.collections[0] / "briefing_default.yml"
        ids = (yaml.safe_load(d.read_text()) or {}).get("charts", []) if d.exists() else []
        print(service.rollover_story(page, ref, ids)); return 0
    if a.cmd == "seed":
        from .adapters import jobs
        ref = jobs.resolve_build()
        if not ref.edition:
            print("no curated edition matches the selected build", file=sys.stderr); return 1
        print(service.seed_story(page, Path(ref.edition))); return 0
    out = Path(a.out) if a.out else registry.ROOT / ".editor-work" / "preview" / page.id
    s = service.render_files(page, service.read_story(page), out)
    print(f"preview written: {out}/index.html  (reference {s['meta']['reference_month']}, build {s['meta']['build_id']}, {s['charts']} charts)")
    for d in s["diagnostics"]:
        print(f"  line {d['line']}: {d['level']}: {d['message']}")
    return 0



def _vintage(x) -> str:
    return f"{x['reference_month']} (build {x['build_id']})"


def _refresh(a, pages, service) -> int:
    from .adapters.base import BuildError
    from . import editions
    if bool(a.slug) == bool(a.all_stale):
        print("questions refresh: give one question slug or --all-stale", file=sys.stderr); return 2
    if a.slug:
        page = pages.get(a.slug) if a.slug in pages and editions.is_question(pages[a.slug]) else next((p for p in pages.values() if editions.question_slug(p) == a.slug), None)
        if page is None:
            print(f"questions refresh: no question page {a.slug!r}; question pages: {', '.join(editions.question_slug(p) for p in pages.values() if editions.is_question(p)) or 'none'}", file=sys.stderr); return 2
        targets = [page]
    else:
        stale = service.stale_questions(pages)
        targets = [p for p in pages.values() if editions.is_question(p) and editions.question_slug(p) in stale]
        if not targets:
            print("No question has newer data."); return 0
    failed = 0
    for page in targets:
        slug = editions.question_slug(page)
        try:
            res = service.refresh_question(page)
        except BuildError as e:
            print(f"{slug}: REFUSED: {e}", file=sys.stderr); failed += 1; continue
        if res["status"] == "current":
            print(f"{slug}: graphics already use the newest builds (snapshot {res['snapshot']}); nothing published"); continue
        print(f"{slug}: published snapshot {res['snapshot']}; text unchanged (text last updated {res['record']['text_updated_at']})")
        for c in res["changes"]:
            print(f"  {c['collection']}: {_vintage(c['old'])} -> {_vintage(c['new'])}")
    return 1 if failed else 0


def _lab(a) -> int:
    import datetime
    from zoneinfo import ZoneInfo
    from . import lab, registry
    public = registry.ROOT / "public"
    if a.lcmd == "list":
        pieces = lab.published_pieces(public)
        for p in pieces:
            print(f"{p['slug']:28} latest {p['date']} ({len(p['versions'])} version(s){', single' if p.get('layout') == 'single' else ''})  | {p['title']}")
        if not pieces: print("No Lab pieces published.")
        return 0
    now = datetime.datetime.now(ZoneInfo("America/New_York"))
    try:
        rec = lab.publish(a.slug, now.date().isoformat(), now.isoformat(timespec="seconds"))
    except lab.LabError as e:
        print(f"lab publish: {e}", file=sys.stderr); return 1
    if rec.get("layout") == "single": print(f"published public/lab/{a.slug}/ (single version; data: {', '.join(rec['data'])}); picker refreshed")
    else: print(f"published public/lab/{a.slug}/{rec['date']}/ (data: {', '.join(rec['data'])}); bare URL and picker refreshed")
    return 0


def _questions(a, pages, service) -> int:
    import datetime
    from zoneinfo import ZoneInfo
    from . import editions, questions, registry
    public = registry.ROOT / "public"
    if a.qcmd == "refresh":
        return _refresh(a, pages, service)
    if a.qcmd == "notify":
        n = len(service.stale_questions(pages))
        if n: print(f"{n} question(s) now have newer data: run python3 -m editor questions refresh --all-stale")
        return 0
    try:
        if a.qcmd == "add":
            first = a.first_published or datetime.datetime.now(ZoneInfo("America/New_York")).date().isoformat()
            questions.add(a.slug, a.title, first, a.summary)
            if a.answer: questions.set_answer(a.slug, a.answer)
        elif a.qcmd == "current":
            questions.set_current(a.slug, a.position, a.allow_more)
        elif a.qcmd == "archive":
            questions.archive(a.slug)
        elif a.qcmd == "answer":
            questions.set_answer(a.slug, "" if a.clear else a.text)
            questions.sync_homepage(public)
        titles = {editions.question_slug(p): p.title for p in pages.values() if editions.question_slug(p)}
        index = questions.write_index(public, titles=titles)
    except questions.QuestionsError as e:
        print(f"questions: {e}", file=sys.stderr); return 1
    for w in questions.homepage_warnings(questions.load(), public):
        print(f"WARNING: {w}", file=sys.stderr)
    stale = {q["slug"]: service.question_staleness(pages[q["slug"]]) for q in index["questions"] if q["slug"] in pages}
    for q in index["questions"]:
        pos = f"#{q['order']}" if q["status"] == "current" else "  "
        snap = f"latest {q['latest']} ({len(q['snapshots'])} snapshot(s))" if q["latest"] else "no snapshot"
        flag = "; newer data available: " + ", ".join(f"{s['collection']} {s['snapshot_reference_month']} -> {s['latest_reference_month']}" for s in stale.get(q["slug"], [])) if stale.get(q["slug"]) else ""
        print(f"{pos:3} {q['status']:9} {q['slug']:28} {snap}{flag}  | {q['title']}")
        if q["status"] == "current": print(f"{'':44}answer: {q.get('answer') or '(none; set with: questions answer ' + q['slug'] + ' \"...\")'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
