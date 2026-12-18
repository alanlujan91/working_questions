"""Local editor service. Loopback only; serves registered pages, allowed charts, editor assets, thumbnails and previews.

Safety: Host and Origin are checked (DNS rebinding / cross-site writes); page ids are looked up in the registry; file paths
and subprocess arguments are built server-side from validated ids, never from request text.
"""
import dataclasses
import datetime
import subprocess
import hashlib
import html
import json
import mimetypes
mimetypes.add_type("text/javascript", ".mjs")
import os
import re
import secrets
import shutil
import socket
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

from . import assemble, editions, frontmatter, history, homeedit, questions, registry, service, thumbs as thumbs_mod
from .adapters.base import BuildError
from .story import parse

ROOT = registry.ROOT
WORK = ROOT / ".editor-work"
WEB = ROOT / "editor" / "web"
READER_ASSETS = {n: p for n, p in assemble.ASSET_FILES}
VENDOR_ASSETS = {n for n, _ in assemble.VENDOR_FILES}
PUBLIC = ROOT / "public"
KEY_RE = re.compile(r"^[0-9a-f]{24}$")
TOKEN_RE = re.compile(r"^[0-9a-f]{12}$")
REV_RE = re.compile(r"^[0-9a-f]{16}$")


def split_for_editor(page, text: str) -> dict:
    """What the editor shows: a question's title and answer as fields, the rest as the story body."""
    if not editions.is_question(page): return {"text": text, "meta": None}
    meta, body = frontmatter.split(text)
    return {"text": body, "meta": {"title": meta.get("title") or page.title, "answer": meta.get("answer") or ""}}


def compose(page, d: dict) -> str:
    """The full story file from an editor payload: {"text": body, "meta": {"title","answer"}} for a question, {"text": file} otherwise."""
    m = d.get("meta")
    if not (m and editions.is_question(page)): return d["text"]
    answer = questions.clean_answer(m.get("answer") or "") or ""         # one sentence; too long is refused, not cut
    title = " ".join(str(m.get("title") or "").split())
    if not title: raise ValueError("The title cannot be empty.")
    return frontmatter.join({"title": title, "answer": answer}, d["text"])


def git(args):
    return subprocess.run(["git", "-c", "core.quotepath=off", *args], cwd=ROOT, capture_output=True, text=True, timeout=60)


def commit_paths(page) -> list:
    """What a page's Commit button commits: its own content folder (draft, PNG titles, frozen editions) and its own public folder.
    Shared files (questions.yml, the homepage, index.json files) are left for an ordinary commit, so one page never sweeps up another's work."""
    return [page.story_path.parent.relative_to(ROOT).as_posix(), page.out_dir.relative_to(ROOT).as_posix()]


def commit_files(page) -> list:
    r = git(["status", "--porcelain", "--untracked-files=all", "--", *commit_paths(page)])
    return [{"status": l[:2].strip(), "path": l[3:]} for l in r.stdout.splitlines() if l.strip()]


def revision_of(text: str) -> str:
    return hashlib.sha256(text.encode()).hexdigest()[:16]


class State:
    def __init__(self, port: int, pages=None):
        self.port = port
        self.pages = pages if pages is not None else registry.load()[0]
        self.thumbs = thumbs_mod.Thumbs(WORK / "thumbs", lambda: self.port)
        self.library_cache: dict[str, dict] = {}
        self.pin_errors: dict[str, dict] = {}        # page id -> {collection: "collection: reason"} from the last pin()
        self.pins: dict[str, dict] = {}              # page id -> {collection: BuildRef}; the build a draft is pinned to while open
        self.lock = __import__("threading").Lock()

    # ---- data pinning and "what changed" notices
    def pin(self, page, refresh: bool = False):
        if refresh or page.id not in self.pins:
            pins, errors = {}, {}
            for c in page.collections:
                try:
                    pins[c] = service.ADAPTERS[c].resolve_build()
                except BuildError as e:
                    errors[c] = f"{c}: {e}"          # name the collection: a multi-collection page must say WHICH one has no eligible build
            self.pin_errors[page.id] = errors
            if errors:
                self.pins.pop(page.id, None); return {}      # no eligible build: the story stays editable and the failure is shown
            self.pins[page.id] = pins
        return self.pins[page.id]

    def latest_differs(self, page):
        pinned = self.pins.get(page.id) or {}
        out = {}
        for c in page.collections:
            try:
                cur = service.ADAPTERS[c].resolve_build()
            except BuildError as e:
                out[c] = {"error": str(e)}; continue
            old = pinned.get(c)
            if old and cur.build_id != old.build_id:
                out[c] = {"build_id": cur.build_id, "reference_month": cur.reference_month, "old_build_id": old.build_id, "old_reference_month": old.reference_month}
        return out

    def _seen_path(self, page): return WORK / "state" / f"{page.id}.json"

    def _seen(self, page) -> dict | None:
        """What this draft last acknowledged, per collection: {collection: {build_id, reference_month}}. None before the first open.
        Older state files hold one record at the top level (the page's first collection); both shapes are read."""
        try: raw = json.loads(self._seen_path(page).read_text())
        except Exception: return None
        if isinstance(raw.get("collections"), dict): return raw["collections"]
        return {page.collections[0]: {"build_id": raw["build_id"], "reference_month": raw["reference_month"]}} if "build_id" in raw else None

    def change_notice(self, page, refs):
        """Compare the data this draft last acknowledged with what it now resolves to, collection by collection (a new build of ANY of the page's
        collections raises it). First open records silently. The notice keeps its single-collection shape (old/new/same_month/message) for the first
        changed collection and adds "collection" and "changes" (all of them)."""
        if not refs: return None
        seen = self._seen(page)
        if seen is None:
            self.ack(page, refs); return None
        changes = []
        for c, ref in refs.items():
            old = seen.get(c)
            if old is None:                                   # a collection added to the page since the last open: record it, no notice
                continue
            if old["build_id"] != ref.build_id:
                changes.append({"collection": c, "old": old, "new": {"build_id": ref.build_id, "reference_month": ref.reference_month}, "same_month": old["reference_month"] == ref.reference_month})
        if not changes:
            if any(c not in seen for c in refs): self.ack(page, refs)
            return None
        ch = changes[0]; old, new, c = ch["old"], ch["new"], ch["collection"]
        who = f"{c}: " if len(page.collections) > 1 else ""
        return {"old": old, "new": new, "same_month": ch["same_month"], "collection": c, "changes": changes,
                "message": (f"{who}Data was rebuilt for {new['reference_month']} (build {old['build_id']} -> {new['build_id']}). Review figures and release-specific headlines before publishing."
                            if ch["same_month"] else f"{who}New data: reference month {old['reference_month']} -> {new['reference_month']} (build {old['build_id']} -> {new['build_id']}). "
                                                     "Prose and chart choices were kept. Revise the story for the new month; last month's headlines do not carry forward.")
                           + (f" ({len(changes)} collections changed.)" if len(changes) > 1 else "")}

    def ack(self, page, refs):
        """Record every collection's build as seen. Also writes the first collection at the top level, the shape older state files used."""
        p = self._seen_path(page); p.parent.mkdir(parents=True, exist_ok=True)
        recs = {c: {"build_id": r.build_id, "reference_month": r.reference_month} for c, r in refs.items()}
        first = next(iter(recs.values()))
        p.write_text(json.dumps({**first, "collections": recs}))

    def page(self, pid: str):
        p = self.pages.get(pid)
        if not p: raise KeyError(pid)
        return p

    # ---- story file
    def read(self, page):
        text = page.story_path.read_text() if page.story_path.exists() else ""
        return text, revision_of(text)

    def save(self, page, text: str, base: str):
        with self.lock:
            cur, rev = self.read(page)
            if base != rev:
                return False, cur, rev
            page.story_path.parent.mkdir(parents=True, exist_ok=True)
            tmp = page.story_path.with_name(f".{page.story_path.name}.tmp")
            tmp.write_text(text); os.replace(tmp, page.story_path)       # same-directory atomic rename
            return True, text, revision_of(text)

    def after_save(self, page, old_text: str, new_text: str):
        """A question's title or answer changed: update the registry view of the page and the homepage/archive lists right away."""
        if not editions.is_question(page): return page
        old, new = frontmatter.split(old_text)[0], frontmatter.split(new_text)[0]
        if (old.get("title"), old.get("answer")) == (new.get("title"), new.get("answer")): return page
        if new.get("title"): page = self.pages[page.id] = dataclasses.replace(page, title=new["title"])
        slug = editions.question_slug(page)
        if any(e["slug"] == slug for e in questions.load()):
            questions.write_index(PUBLIC, titles={slug: page.title}); questions.sync_homepage(PUBLIC)
        return page

    def recover(self, page, text: str) -> str:
        d = WORK / "recovery"; d.mkdir(parents=True, exist_ok=True)
        p = d / f"{page.id}-{time.strftime('%Y%m%dT%H%M%S')}.md"; p.write_text(text); return str(p.relative_to(ROOT))

    # ---- chart info
    def library(self, ref, collection="jobs"):
        ref = ref  # pinned build for this draft
        ck = f"{collection}:{ref.build_id}"
        c = self.library_cache.get(ck)
        if c: return c
        import copy
        adapter = service.ADAPTERS[collection]
        lib_ref = copy.copy(ref); lib_ref.edition = None          # neutral titles in the picker
        listing = adapter.run_resolver(lib_ref, [], library=True)["library"]
        built = [x["id"] for x in listing if x["status"] == "built"]
        res = adapter.run_resolver(lib_ref, [{"occurrence": i, "chart_id": i} for i in built])["results"]
        for x in listing:
            x["collection"] = collection                           # the picker inserts {{chart <collection>/<id>}}
            r = res.get(x["id"])
            if r and r.get("status") == "built":
                key = thumbs_mod.thumb_key(ref.build_id, r["spec"]); self.thumbs.register(key, r["spec"]); x["thumb"] = key
        self.library_cache[ck] = {"charts": listing}
        return self.library_cache[ck]

    def _card_info_from_resolved(self, page, r: dict, titles: dict | None = None) -> dict:
        """Format resolved chart placements and register thumbnails without re-running R."""
        info = {}
        titles = service.read_png_titles(page) if titles is None else titles
        for c in r["parsed"].charts:
            res = r["resolved"].get(c.occurrence, {})
            k = f"{c.collection}/{c.chart_id}|{c.window or ''}"
            entry = {"status": res.get("status"), "reason": res.get("reason"), "title": res.get("title"), "windows": res.get("windows", []),
                     "default_window": res.get("default_window"), "window_ok": res.get("window_ok", True), "window_reason": res.get("window_reason"),
                     "headline_status": res.get("headline_status"), "png_title_override": titles.get(c.chart_id, "")}
            if res.get("status") == "built":
                ref = r["builds"][c.collection]
                spec = {**res["spec"], "title": c.title or titles.get(c.chart_id) or res["spec"].get("title", "")}   # the thumbnail shows the rewritten title, as the page will
                entry["title"] = spec["title"]
                tk = thumbs_mod.thumb_key(ref.build_id, spec)
                self.thumbs.register(tk, spec); entry["thumb"] = tk
            info[k] = entry
        meta = r["meta"]
        notes = [n for ref in r["builds"].values() for n in ref.notes]
        return {"cards": info, "meta": meta, "errors": r["errors"], "diagnostics": r["parsed"].diagnostics, "notes": notes}

    def card_info(self, page, text: str):
        """Resolve each distinct (chart, window) used by the story. Returns info keyed by 'collection/chart|window'."""
        return self._card_info_from_resolved(page, service.resolve_page(page, text, self.pin(page)))

    def publish(self, page, token: str):
        """Publish exactly the previewed draft. Refuses (409) if the draft or the active data changed since that preview."""
        pdir = WORK / "preview" / page.id / token
        try: rec = json.loads((pdir / "preview.json").read_text()); text = (pdir / "story.md").read_text()
        except Exception: return 404, {"error": "preview not found; preview again"}
        cur_text, cur_rev = self.read(page)
        if cur_rev != rec["story_revision"]:
            return 409, {"reason": "draft_changed", "error": "The draft changed after this preview. Preview again, then publish."}
        pinned = self.pin(page)
        diff = self.latest_differs(page)
        if diff:
            return 409, {"reason": "data_changed", "error": "A newer data build arrived after this preview. Refresh data, preview, then publish that version.", "latest": diff}
        # Each collection's pinned build must be the one previewed (older previews recorded only the first build_id).
        if any(ref.build_id != (rec.get("builds") or {}).get(c, rec["build_id"]) for c, ref in pinned.items()):
            return 409, {"reason": "data_changed", "error": "The draft is pinned to different data than this preview. Preview again."}
        resolved = service.resolve_page(page, text, pinned)
        problems = service.publish_problems(page, text, pinned, resolved=resolved)      # shared with graphics refresh (service.refresh_question)
        if problems:
            return 409, {"reason": "blocked", "error": "Fix these before publishing.", "problems": problems}
        titles = service.read_png_titles(page)
        if titles != rec.get("png_titles", {}):
            return 409, {"reason": "titles_changed", "error": "A PNG title changed. Preview again before publishing."}
        record = service.publish(page, text, pinned, rec["story_revision"], WORK / "stage", png_titles=titles, resolved=resolved)
        return 200, {"record": record}

    def publish_direct(self, page, revision: str, confirmed: bool = False):
        """Publish the current saved draft in a single resolution pass without staging an intermediate preview."""
        cur_text, cur_rev = self.read(page)
        if cur_rev != revision:
            return 409, {"reason": "draft_changed", "error": "The draft changed after it was saved. Try Publish again."}
        pinned = self.pin(page)
        diff = self.latest_differs(page)
        if diff:
            return 409, {"reason": "data_changed", "error": "A newer data build arrived. Refresh data, review the draft, then publish.", "latest": diff}
        resolved = service.resolve_page(page, cur_text, pinned)
        problems = service.publish_problems(page, cur_text, pinned, resolved=resolved)
        if problems:
            return 409, {"reason": "blocked", "error": "Fix these before publishing.", "problems": problems}
        titles = service.read_png_titles(page)
        info = self._card_info_from_resolved(page, resolved, titles=titles)
        if not confirmed:
            proposed = [k.split("|")[0] for k, c in info["cards"].items() if c.get("headline_status") == "proposed"]
            held = [f"{k.split('|')[0]} ({c['status']})" for k, c in info["cards"].items() if c.get("status") and c["status"] != "built"]
            if proposed or held:
                return 409, {"reason": "needs_confirm", "proposed": proposed, "held": held, "info": info}
        record = service.publish(page, cur_text, pinned, cur_rev, WORK / "stage", png_titles=titles, resolved=resolved)
        return 200, {"record": record, "info": info}

    def update_graphics(self, page):
        """The editor's "Update graphics" button: service.refresh_question for the open question. The story the editor holds is neither read nor published."""
        if not editions.is_question(page):
            return 400, {"error": "Only question pages have graphics to update."}
        try:
            res = service.refresh_question(page)
        except BuildError as e:
            return 409, {"reason": "refused", "error": str(e)}
        self.pins.pop(page.id, None); self.library_cache.clear()
        rec = res.get("record") or {}
        return 200, {"status": res["status"], "changes": res["changes"], "snapshot": res["snapshot"], "text_updated_at": rec.get("text_updated_at"), "graphics_updated_at": rec.get("graphics_updated_at"), "record": rec or None}

    def preview(self, page, text: str, revision: str, source_lines: bool = False):
        token = secrets.token_hex(6)
        out = WORK / "preview" / page.id / token
        refs = self.pin(page)
        titles = service.read_png_titles(page)
        s = service.render_files(page, text, out, mode="draft", refs=refs, png_titles=titles, editor_preview=True, source_lines=source_lines)
        (out / "story.md").write_text(text)
        (out / "preview.json").write_text(json.dumps({"page": page.id, "png_titles": titles, "story_revision": revision, "meta": s["meta"], "assets": s["assets"], "build_id": s["meta"]["build_id"],
                                                      "builds": {c: r.build_id for c, r in s["builds"].items()},
                                                      "created_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}, indent=2))
        # keep only the newest few previews; an open preview stays pinned to its own directory
        dirs = sorted((WORK / "preview" / page.id).iterdir(), key=lambda d: d.stat().st_mtime)
        for d in dirs[:-6]: shutil.rmtree(d, ignore_errors=True)
        return token, s


class Handler(BaseHTTPRequestHandler):
    server_version = "WQEditor/1"
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *a):
        if os.environ.get("EDITOR_VERBOSE"): super().log_message(fmt, *a)

    @property
    def st(self) -> State: return self.server.state

    # ---- plumbing
    def _allowed_hosts(self):
        p = self.st.port; return {f"127.0.0.1:{p}", f"localhost:{p}", f"[::1]:{p}"}

    def _send(self, code, body=b"", ctype="application/json", extra=None):
        if isinstance(body, (dict, list)): body = json.dumps(body).encode()
        elif isinstance(body, str): body = body.encode()
        self.send_response(code); self.send_header("Content-Type", ctype); self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store"); self.send_header("X-Content-Type-Options", "nosniff")
        for k, v in (extra or {}).items(): self.send_header(k, v)
        self.end_headers()
        if self.command != "HEAD": self.wfile.write(body)

    def _body(self) -> bytes:
        n = int(self.headers.get("Content-Length") or 0)
        if n > 5_000_000: raise ValueError("body too large")
        return self.rfile.read(n)

    def _json(self): return json.loads(self._body() or b"{}")

    def _guard(self, write: bool) -> bool:
        if (self.headers.get("Host") or "") not in self._allowed_hosts():
            self._send(403, {"error": "bad host"}); return False
        if write:
            o = self.headers.get("Origin")
            if o not in {f"http://{h}" for h in self._allowed_hosts()}:
                self._send(403, {"error": "write requests must come from the editor origin"}); return False
        return True

    def _file(self, path: Path, ctype=None):
        if not path.is_file(): return self._send(404, {"error": "not found"})
        ctype = ctype or mimetypes.guess_type(path.name)[0] or "application/octet-stream"
        if ctype.startswith("text/") or ctype in ("application/javascript",): ctype += "; charset=utf-8"
        self._send(200, path.read_bytes(), ctype)

    def _page(self, pid):
        try: return self.st.page(pid)
        except KeyError: self._send(404, {"error": "unknown page"}); return None

    # ---- routing
    def do_GET(self):
        if not self._guard(False): return
        u = urlparse(self.path); p = u.path
        try:
            if p == "/": return self._file(WEB / "pages.html", "text/html")
            # Reader previews link back to the public site. Keep the editor at / and
            # serve only its public navigation targets and explicitly named assets.
            if p in {"/index.html", "/calendar/index.html", "/calendar/assets/calendar.js",
                     "/site/home.css", "/site/home.js", "/site/theme.css", "/site/calendar.css",
                     "/site/calendar-date.js", "/site/calendar.js", "/site/working-questions.svg",
                     "/site/wide-collaboration.png", "/site/mike-workbench.png"} or re.fullmatch(r"/site/fonts/[a-z0-9-]+\.ttf", p):
                return self._file(ROOT / "public" / p[1:])
            # Published reader pages. Allow-listed shapes only: the releases index, a release's redirect, an edition's three files,
            # the shared asset directory and the vendor libraries.
            if p in {"/lab/index.html", "/site/lab.css",
                     "/site/labor-flows-preview.svg", "/site/labor-flows-preview-static.svg",
                     "/site/gdp-gdi-preview.svg", "/site/gdp-gdi-preview-static.svg",
                     "/site/labor-share-preview.svg", "/site/labor-share-preview-static.svg"} or re.fullmatch(
                    r"/lab/[a-z0-9-]+/(?:\d{4}-\d{2}-\d{2}/)?(?:index\.html|piece\.css|piece\.js|thumb\.png)", p):
                return self._file(PUBLIC / p[1:])
            if p in {"/questions/index.json", "/questions/index.js", "/questions/index.html", "/site/questions.css", "/site/questions.js"} or re.fullmatch(
                    r"/questions/[a-z0-9-]+/(?:\d{4}-\d{2}-\d{2}/)?index\.html", p):
                return self._file(PUBLIC / p[1:])
            if p in {"/releases/index.json", "/releases/index.js"}:
                return self._file(PUBLIC / p[1:])
            m = re.fullmatch(r"/releases/([a-z0-9][a-z0-9-]*)/(\d{4}-\d{2}/)?(index\.html|library\.html|status\.json)?", p)
            if m and ((m.group(2) or "") or (m.group(3) or "index.html") in {"index.html", "library.html"}):     # the release folder serves the latest edition (index, library); status.json only inside a month
                return self._file(PUBLIC / "releases" / m.group(1) / (m.group(2) or "") / (m.group(3) or "index.html"))
            m = re.fullmatch(r"/assets/([0-9a-f]{10})/((?:fonts/)?[^/]+)", p)
            if m and m.group(2) in READER_ASSETS:
                return self._file(PUBLIC / "assets" / m.group(1) / m.group(2))
            m = re.fullmatch(r"/site/vendor/([^/]+)", p)
            if m and m.group(1) in VENDOR_ASSETS:
                return self._file(PUBLIC / "site/vendor" / m.group(1))
            if p.startswith("/p/") and re.fullmatch(r"/p/[a-z0-9-]+", p):
                return self._file(WEB / "editor.html", "text/html") if p[3:] in self.st.pages else self._send(404, {"error": "unknown page"})
            if p == "/about": return self._file(WEB / "about.html", "text/html")
            m = re.fullmatch(r"/edit/([a-z0-9-]+)", p)
            if m: return self._get_edit_view(m.group(1))
            m = re.fullmatch(r"/api/page/([a-z0-9-]+)/source", p)
            if m:
                page = self._page(m.group(1))
                if not page: return
                text, rev = self.st.read(page)
                return self._send(200, {"text": text, "revision": rev})
            if p == "/home-edit":         # the homepage with in-page editing; exists only here, never in public/
                return self._send(200, homeedit.annotate((PUBLIC / "index.html").read_text(encoding="utf-8")), "text/html; charset=utf-8")
            if p == "/api/about":
                from . import about
                raw = about.source_path().read_text(encoding="utf-8") if about.source_path().is_file() else ""
                title, body = about.split(raw)
                return self._send(200, {"title": title, "text": body, "raw": raw})
            if p == "/worker.html": return self._file(WEB / "worker.html", "text/html")
            if p.startswith("/static/editor/"):
                n = p.rsplit("/", 1)[1]
                return self._file(WEB / n) if n in ("pages.js", "app.js", "editor.css", "app.js.map", "png-title.js", "about.js", "home-edit.js", "home-edit.css", "page-edit.js") else self._send(404, {"error": "not found"})
            if p.startswith("/static/reader/"):
                n = p[len("/static/reader/"):]
                return self._file(READER_ASSETS[n]) if n in READER_ASSETS else self._send(404, {"error": "not found"})
            if p == "/api/homepage-questions":
                return self._send(200, questions.load())
            if p == "/api/pages":
                return self._send(200, [{"id": x.id, "title": x.title, "route": x.route, "kind": x.kind} for x in self.st.pages.values()])
            m = re.fullmatch(r"/api/page/([a-z0-9-]+)/png-titles", p)
            if m:
                page = self._page(m.group(1))
                if page: self._send(200, service.read_png_titles(page))
                return
            m = re.fullmatch(r"/api/page/([a-z0-9-]+)/answer", p)
            if m:
                page = self._page(m.group(1))
                if not page: return
                slug = editions.question_slug(page)
                cur = next((e for e in questions.load() if e["slug"] == slug), None) if slug else None
                return self._send(200, {"applies": bool(slug), "registered": cur is not None, "answer": (cur or {}).get("answer") or "", "max": questions.ANSWER_MAX})
            m = re.fullmatch(r"/api/page/([a-z0-9-]+)/commit", p)
            if m:
                page = self._page(m.group(1))
                return self._send(200, {"files": commit_files(page), "message": f"Update {page.title}"}) if page else None
            m = re.fullmatch(r"/api/page/([a-z0-9-]+)/history", p)
            if m: return self._get_history(m.group(1))
            m = re.fullmatch(r"/api/page/([a-z0-9-]+)/diff", p)
            if m: return self._get_diff(m.group(1), (parse_qs(u.query).get("source") or [""])[0])
            m = re.fullmatch(r"/api/page/([a-z0-9-]+)", p)
            if m: return self._get_page(m.group(1))
            m = re.fullmatch(r"/api/page/([a-z0-9-]+)/latest", p)
            if m:
                page = self._page(m.group(1))
                return self._send(200, {"newer": self.st.latest_differs(page)}) if page else None
            m = re.fullmatch(r"/api/page/([a-z0-9-]+)/library", p)
            if m: return self._get_library(m.group(1))
            m = re.fullmatch(r"/thumb/([0-9a-f]{24})\.png", p)
            if m: return self._get_thumb(m.group(1), parse_qs(u.query))
            m = re.fullmatch(r"/api/job/([0-9a-f]{12})", p)
            if m:
                j = self.st.thumbs.jobs.get(m.group(1)); return self._send(200, j) if j is not None else self._send(404, {"error": "no such job"})
            m = re.fullmatch(r"/preview/([a-z0-9-]+)/([0-9a-f]{12})/(.*)", p)
            if m:
                if m.group(1) not in self.st.pages: return self._send(404, {})
                base = (WORK / "preview" / m.group(1) / m.group(2)).resolve(); f = (base / (m.group(3) or "index.html")).resolve()
                if base not in f.parents and f != base: return self._send(403, {})
                q = parse_qs(u.query)
                if "edit" in q and m.group(3) in ("", "index.html") and (base / "index.html").is_file():     # the subpage edit view (from /edit/<id>)
                    page = self.st.page(m.group(1))
                    info = {"page": page.id, "title": page.title, "kind": page.kind, "route": page.route, "revision": q["edit"][0]}
                    return self._send(200, homeedit.inject_page((base / "index.html").read_text(encoding="utf-8"), info), "text/html; charset=utf-8")
                return self._file(f if f.is_file() else base / "index.html") if m.group(3) in ("", "index.html") else self._file(f)
            self._send(404, {"error": "not found"})
        except Exception as e:
            self._send(500, {"error": str(e)})

    def do_PUT(self):
        if not self._guard(True): return
        if urlparse(self.path).path == "/api/about":
            try:
                from . import about
                data = self._json(); src = about.source_path()
                with self.st.lock:
                    cur = src.read_text(encoding="utf-8") if src.is_file() else ""
                    if cur != data.get("previous", ""):
                        cur_title, cur_body = about.split(cur)
                        return self._send(409, {"error": "The About text changed on disk. Reload to review it.", "title": cur_title, "text": cur_body, "raw": cur})
                    if "title" in data:
                        title = " ".join(str(data.get("title") or "").split()) or about.TITLE
                        body = data["text"]
                        if not body.strip(): return self._send(400, {"error": "Refusing to publish a blank About page."})
                        raw_out = about.join(title, body)
                    else:
                        raw_out = data["text"]
                        title, body = about.split(raw_out)
                        if not body.strip(): return self._send(400, {"error": "Refusing to publish a blank About page."})
                    src.parent.mkdir(parents=True, exist_ok=True)
                    src.write_text(raw_out, encoding="utf-8")
                    about.publish()
                return self._send(200, {"title": title, "text": body, "raw": raw_out})
            except Exception as e:
                return self._send(400, {"error": str(e)})
        if urlparse(self.path).path == "/api/home-edit/text":
            try:
                data = self._json()
                with self.st.lock:
                    saved = homeedit.save_text(PUBLIC / "index.html", int(data["key"]), str(data["previous"]), str(data["text"]))
                return self._send(200, {"text": saved})
            except homeedit.Conflict as e:
                return self._send(409, {"error": str(e)})
            except Exception as e:
                return self._send(400, {"error": str(e)})
        if urlparse(self.path).path == "/api/home-edit/question":
            try:
                data = self._json()
                with self.st.lock: saved = self._save_question_text(data)
                return self._send(200, {"text": saved})
            except homeedit.Conflict as e:
                return self._send(409, {"error": str(e)})
            except Exception as e:
                return self._send(400, {"error": str(e)})
        if urlparse(self.path).path == "/api/homepage-questions":
            try:
                data = self._json()
                with self.st.lock:
                    entries = questions.load()
                    if entries != data["previous"]:
                        return self._send(409, {"error": "The question registry changed. Reload to review the latest selection."})
                    entries = questions.select_homepage(entries, data["selected"], PUBLIC)
                return self._send(200, entries)
            except Exception as e:
                return self._send(400, {"error": str(e)})
        m = re.fullmatch(r"/api/page/([a-z0-9-]+)/(lines|meta)", urlparse(self.path).path)
        if m:
            page = self._page(m.group(1))
            if not page: return
            try:
                data = self._json()
                with self.st.lock:
                    text, rev = self.st.read(page)
                    if data.get("base_revision") != rev:
                        return self._send(409, {"error": "The story changed on disk since this view loaded (the full editor may have saved it). Reload to edit the current version."})
                    if m.group(2) == "meta":
                        new = self._edit_meta(page, text, data)
                    else:
                        new = homeedit.splice_lines(text, int(data["start"]), int(data["end"]), str(data["previous"]), str(data["text"]))
                if new is not None:                 # lines, or meta on an unregistered question: a story save (its own lock and revision check)
                    ok, saved, new_rev = self.st.save(page, new, rev)
                    if not ok: return self._send(409, {"error": "The story changed on disk. Reload to edit the current version."})
                    self.st.after_save(page, text, saved)
                return self._send(200, {"revision": self.st.read(page)[1]})
            except homeedit.Conflict as e:
                return self._send(409, {"error": str(e)})
            except Exception as e:
                return self._send(400, {"error": str(e)})
        m = re.fullmatch(r"/api/page/([a-z0-9-]+)/answer", urlparse(self.path).path)
        if m:
            page = self._page(m.group(1))
            if not page: return
            try:
                slug = editions.question_slug(page)
                if not slug: return self._send(400, {"error": "Only question pages have a homepage answer."})
                data = self._json()
                with self.st.lock:
                    cur = next((e for e in questions.load() if e["slug"] == slug), None)
                    if cur is None: return self._send(400, {"error": f"{slug} is not in the question registry (python3 -m editor questions add)."})
                    if (cur.get("answer") or "") != data.get("previous", ""):
                        return self._send(409, {"error": "This answer changed elsewhere. Reload to review it.", "answer": cur.get("answer") or ""})
                    questions.set_answer(slug, data.get("answer", ""))
                    questions.write_index(PUBLIC, titles={slug: page.title})
                    questions.sync_homepage(PUBLIC)
                    saved = next(e for e in questions.load() if e["slug"] == slug).get("answer") or ""
                return self._send(200, {"answer": saved})
            except Exception as e:
                return self._send(400, {"error": str(e)})
        m = re.fullmatch(r"/api/page/([a-z0-9-]+)/png-titles/([A-Za-z0-9][A-Za-z0-9_.-]*)", urlparse(self.path).path)
        if m:
            page = self._page(m.group(1))
            if not page: return
            try:
                data = self._json()
                key = m.group(2)
                title = data["title"].strip()
                with self.st.lock:
                    titles = service.read_png_titles(page)
                    if titles.get(key, "") != data["previous"]:
                        return self._send(409, {"error": "This title changed in another editor. Reopen the field to review it."})
                    if title:
                        titles[key] = title
                    else:
                        titles.pop(key, None)
                    path = page.story_path.with_name("png-titles.json")
                    tmp = path.with_suffix(".tmp")
                    tmp.write_text(json.dumps(titles, indent=2, ensure_ascii=False, sort_keys=True) + "\n")
                    os.replace(tmp, path)
                return self._send(200, titles)
            except Exception as e:
                return self._send(400, {"error": str(e)})
        m = re.fullmatch(r"/api/page/([a-z0-9-]+)/story", urlparse(self.path).path)
        if not m: return self._send(404, {})
        page = self._page(m.group(1))
        if not page: return
        try:
            d = self._json(); full = compose(page, d); before = self.st.read(page)[0]
            ok, text, rev = self.st.save(page, full, d["base_revision"])
            if ok:
                self.st.after_save(page, before, text)
                return self._send(200, {"revision": rev, "saved_at": time.strftime("%H:%M:%S"), "title": self.st.page(page.id).title})
            return self._send(409, {"error": "stale", "revision": rev, **split_for_editor(page, text), "recovery": self.st.recover(page, full)})
        except Exception as e:
            self._send(400, {"error": str(e)})

    def do_POST(self):
        if not self._guard(True): return
        p = urlparse(self.path).path
        try:
            m = re.fullmatch(r"/api/page/([a-z0-9-]+)/commit", p)
            if m:
                page = self._page(m.group(1))
                if not page: return
                msg = str(self._json().get("message") or "").strip()
                if not msg: return self._send(400, {"error": "Write a commit message."})
                with self.st.lock:
                    if not commit_files(page): return self._send(409, {"error": "Nothing to commit for this page."})
                    paths = commit_paths(page)
                    for args in (["add", "-A", "--", *paths], ["commit", "-q", "-m", msg, "--", *paths]):
                        r = git(args)
                        if r.returncode: return self._send(409, {"error": (r.stderr or r.stdout).strip() or "git " + args[0] + " failed"})
                    sha = git(["log", "-1", "--format=%h %s"]).stdout.strip()
                return self._send(200, {"commit": sha, "files": commit_files(page)})
            m = re.fullmatch(r"/api/page/([a-z0-9-]+)/(refresh|ack|publish|update-graphics)", p)
            if m:
                page = self._page(m.group(1))
                if not page: return
                d = self._json()
                if m.group(2) == "publish":
                    if "token" in d or "revision" not in d:
                        code, body = self.st.publish(page, d.get("token", "")) if TOKEN_RE.match(d.get("token", "")) else (400, {"error": "bad token"})
                    else:
                        rev = str(d.get("revision") or "")
                        code, body = self.st.publish_direct(page, rev, confirmed=bool(d.get("confirmed"))) if REV_RE.match(rev) else (400, {"error": "bad revision"})
                    return self._send(code, body)
                if m.group(2) == "update-graphics":
                    code, body = self.st.update_graphics(page); return self._send(code, body)
                refs = self.st.pin(page, refresh=(m.group(2) == "refresh"))
                if m.group(2) == "ack":
                    if refs: self.st.ack(page, refs)
                    return self._send(200, {})
                notice = self.st.change_notice(page, refs)
                self.st.library_cache.clear()
                return self._send(200, {"notice": notice})
            m = re.fullmatch(r"/api/page/([a-z0-9-]+)/(resolve|preview)", p)
            if m:
                page = self._page(m.group(1))
                if not page: return
                d = self._json()
                if m.group(2) == "resolve": return self._send(200, self.st.card_info(page, d["text"]))
                full = compose(page, d); before = self.st.read(page)[0]
                ok, text, rev = self.st.save(page, full, d["base_revision"])      # flush before preview
                if not ok: return self._send(409, {"error": "stale", "revision": rev, **split_for_editor(page, text), "recovery": self.st.recover(page, full)})
                page = self.st.after_save(page, before, text)
                token, s = self.st.preview(page, full, rev)
                return self._send(200, {"url": f"/preview/{page.id}/{token}/", "revision": rev, "meta": s["meta"], "diagnostics": s["diagnostics"]})
            m = re.fullmatch(r"/api/thumb/([0-9a-f]{12})/([0-9a-f]{24})(/error)?", p)
            if m:
                if m.group(1) not in self.st.thumbs.jobs: return self._send(403, {})
                body = self._body().decode()
                if m.group(3): self.st.thumbs.errors[m.group(2)] = body[:200]; return self._send(200, {})
                self.st.thumbs.store(m.group(2), body); return self._send(200, {})
            m = re.fullmatch(r"/api/thumb/([0-9a-f]{24})/retry", p)
            if m: self.st.thumbs.retry(m.group(1)); return self._send(200, {"state": self.st.thumbs.want(m.group(1))})
            self._send(404, {})
        except Exception as e:
            self._send(400, {"error": str(e)})

    # ---- handlers
    def _save_question_text(self, data) -> str:
        """A homepage question's title or answer, edited on /home-edit. Saved where the homepage list is generated from (the story's front
        matter, or questions.yml for a question with no story), then the homepage and question index are regenerated. Caller holds the lock."""
        slug, field = str(data.get("slug") or ""), data.get("field")
        if field not in ("title", "answer"): raise ValueError("field must be title or answer")
        cur = next((e for e in questions.load() if e["slug"] == slug), None)
        if cur is None: raise ValueError(f"{slug!r} is not in the question registry.")
        if homeedit.norm(cur.get(field) or "") != homeedit.norm(data.get("previous")):
            raise homeedit.Conflict(f"This question's {field} changed elsewhere. Reload to edit the current version.")
        text = homeedit.norm(data.get("text"))
        if field == "answer":
            questions.set_answer(slug, text)
        else:
            if not text: raise ValueError("The title cannot be empty.")
            if questions.story_path(slug).is_file():
                questions.set_story_meta(slug, title=text)
            else:
                entries = questions.load()
                next(e for e in entries if e["slug"] == slug)["title"] = text
                questions.save(entries)
            for pid, page in list(self.st.pages.items()):           # keep open editor tabs' page titles in step, as after_save does
                if editions.question_slug(page) == slug: self.st.pages[pid] = dataclasses.replace(page, title=text)
        questions.write_index(PUBLIC, titles={slug: text} if field == "title" else None)
        questions.sync_homepage(PUBLIC)
        return next(e for e in questions.load() if e["slug"] == slug).get(field) or ""

    def _edit_meta(self, page, text: str, data):
        """A question's title or answer edited on its subpage. A registered question goes through the homepage path (front matter, registry,
        homepage list); returns None because that already saved. Otherwise returns the story text with new front matter. Caller holds the lock."""
        field = data.get("field")
        slug = editions.question_slug(page)
        if not slug or field not in ("title", "answer"): raise ValueError("Only a question's title and answer can be edited here.")
        if any(e["slug"] == slug for e in questions.load()):
            self._save_question_text({"slug": slug, "field": field, "previous": data.get("previous"), "text": data.get("text")})
            return None
        meta, body = frontmatter.split(text)
        if homeedit.norm(meta.get(field) or (page.title if field == "title" else "")) != homeedit.norm(data.get("previous")):
            raise homeedit.Conflict(f"This question's {field} changed elsewhere. Reload to edit the current version.")
        meta = {"title": meta.get("title") or page.title, "answer": meta.get("answer") or "", **meta}
        meta[field] = homeedit.norm(data.get("text"))
        if field == "answer": meta["answer"] = questions.clean_answer(meta["answer"]) or ""
        if not meta["title"]: raise ValueError("The title cannot be empty.")
        return frontmatter.join(meta, body)

    def _get_edit_view(self, pid):
        """/edit/<page-id>: render the current draft with source line ranges and send the browser to it in edit mode."""
        page = self._page(pid)
        if not page: return
        if not editions.page_slug(page): return self._send(404, {"error": "Only question and release pages have an edit view."})
        text, rev = self.st.read(page)
        try:
            token, _ = self.st.preview(page, text, rev, source_lines=True)
        except Exception as e:
            msg = html.escape(str(e))
            body = (f'<!doctype html><meta charset="utf-8"><title>Cannot render {html.escape(page.title)}</title>'
                    f'<p>The draft of {html.escape(page.title)} could not be rendered: {msg}</p><p><a href="/p/{page.id}">Open it in the full editor</a> or <a href="/home-edit">go back to the homepage</a>.</p>')
            return self._send(500, body, "text/html; charset=utf-8")
        return self._send(303, b"", extra={"Location": f"/preview/{page.id}/{token}/index.html?edit={rev}"})

    def _get_page(self, pid):
        page = self._page(pid)
        if not page: return
        text, rev = self.st.read(page)
        refs = self.st.pin(page, refresh=True)               # opening a draft adopts the newest eligible build
        notice = self.st.change_notice(page, refs)
        info = self.st.card_info(page, split_for_editor(page, text)["text"])   # line numbers relative to what the editor shows
        if editions.is_question(page):                                       # a question's record is today's snapshot (keyed by date); it may not exist yet
            month = service.today_snapshot_date()
        else:
            month = next((r.reference_month for r in refs.values()), None)      # the record of the month this draft will publish
        try: published = json.loads((page.out_dir / month / "status.json").read_text()) if month else None
        except Exception: published = None
        self._send(200, {"notice": notice, "published": published, "page": {"id": page.id, "title": page.title, "route": page.route}, **split_for_editor(page, text), "revision": rev,
                         "info": info, "chrome": bool(thumbs_mod.chrome_path()),
                         "newer_data": service.question_staleness(page) if editions.is_question(page) else [],
                         "pin_errors": list(self.st.pin_errors.get(page.id, {}).values())})   # "newer data available" for a question page

    def _get_history(self, pid):
        page = self._page(pid)
        if not page: return
        srcs = history.sources(page); d = history.default_source(srcs)
        self._send(200, {"sources": [{"id": s["id"], "kind": s["kind"], "label": s["label"]} for s in srcs], "default": d and d["id"]})

    def _get_diff(self, pid, sid):
        page = self._page(pid)
        if not page: return
        src = next((s for s in history.sources(page) if s["id"] == sid), None)    # the id is only matched, never used as a path
        if not src: return self._send(404, {"error": "unknown comparison point"})
        segments, counts = history.word_diff(page, src)
        text, rev = self.st.read(page)                  # the saved draft, so the panel can offer to load an agent's save into the editor
        self._send(200, {"source": {"id": src["id"], "label": src["label"]}, "segments": segments, "counts": counts,
                         "old_text": history.old_text(page, src), **split_for_editor(page, text), "revision": rev})

    def _get_library(self, pid):
        page = self._page(pid)
        if not page: return
        try:
            pins = self.st.pin(page)
            if not pins: raise BuildError("no eligible build found")
            coll, ref = next(iter(pins.items())); self._send(200, self.st.library(ref, coll))
        except BuildError as e:
            self._send(200, {"charts": [], "error": str(e)})

    def _get_thumb(self, key, q):
        s = self.st.thumbs.want(key)
        if s == "ready": return self._send(200, self.st.thumbs.path(key).read_bytes(), "image/png", {"Cache-Control": "max-age=31536000, immutable"})
        return self._send(404 if s != "error" else 500, {"state": s, "error": self.st.thumbs.errors.get(key)})


def free_port(start: int) -> int:
    for p in range(start, start + 50):
        with socket.socket() as s:
            s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)   # same option the server uses; ignores TIME_WAIT
            try: s.bind(("127.0.0.1", p)); return p
            except OSError: continue
    raise OSError("no free port")


def _running():
    """URL of an editor already running for this checkout, or None. Lets the launcher reuse it instead of starting a second."""
    try:
        info = json.loads((WORK / "server.json").read_text())
        os.kill(info["pid"], 0)
        import urllib.request
        urllib.request.urlopen(f"http://127.0.0.1:{info['port']}/api/homepage-questions", timeout=1)
        return info["port"]
    except Exception:
        return None


def serve(port: int = 8767, open_page: str | None = None, open_browser: bool = False):
    if open_browser and (live := _running()):
        import webbrowser
        url = f"http://127.0.0.1:{live}/" + (f"p/{open_page}" if open_page else "")
        print(f"Editor already running: {url}"); webbrowser.open(url); return
    actual = free_port(port)
    srv = ThreadingHTTPServer(("127.0.0.1", actual), Handler)
    srv.state = State(actual)
    url = f"http://127.0.0.1:{actual}/" + (f"p/{open_page}" if open_page else "")
    print(f"Working Macro editor: {url}" + ("" if actual == port else f"  (port {port} was busy)"), flush=True)
    WORK.mkdir(exist_ok=True); (WORK / "server.json").write_text(json.dumps({"pid": os.getpid(), "port": actual}))
    if open_browser:
        import webbrowser, threading
        threading.Timer(0.6, lambda: webbrowser.open(url)).start()
    try: srv.serve_forever()
    except KeyboardInterrupt: print("\nstopped")
