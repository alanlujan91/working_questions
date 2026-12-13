"""Release-day orchestrator: graphics only, no LLM step. Entry point: scripts/release.sh <collection> <period> [flags].

Order (every step is timed in the log and the handoff):
  0. inputs   input_refresh_cmds: third-party downloads that save dated inputs (month-end sweep). Non-fatal: a failed one leaves that
              source's previous files in place, the builds use them, and the handoff says so. Skipped in a rehearsal.
  1. refresh  primary collection (the refresh script polls the agency itself unless --no-wait or --rehearsal)
  2. build    primary collection (offline); collections/<name>/work/latest.txt is written only for a real release
  3. publish  the primary briefing first (pre-publish hooks, rollover, publish-graphics), so no downstream failure can hold it back
  4. lab      Lab artifacts fed by this release (skipped in a rehearsal: they overwrite tracked last-good data)
  5. downstream builds from collections/dependencies.yml, in order, passing the new run id where the builder takes one. A failure is
              reported (and fails the exit code) but never stops the release: questions keep that collection's last-good build.
     then `questions refresh --all-stale` (skipped in a rehearsal)
  6. verify   every new build resolves through collections/_shared/scripts/resolve.R; published HTML references only existing assets
  7. handoff  work/release_handoff/<collection>-<period>[-<estimate>].md (…-rehearsal.md for a rehearsal) for the separate AI text pass
  8. git      add only the release paths, commit "Release: <collection> <period> (graphics)", push (not with --rehearsal or --no-push)

There is no separate site build: GitHub Pages (.github/workflows/deploy-pages.yml) uploads public/ verbatim on a push that touches it, and
publish-graphics / lab publish / questions refresh are what write public/. `python3 -m editor rebuild-site` regenerates every edition and
prunes assets; it is a maintenance command, not part of a release.

Two-phase hook (not implemented): a future `--phase fast|full` would run steps 1-8 on the fast agency product and re-enter at step 1 for the
full product (jobs CES flat files). Today every release is single-phase.
"""
from __future__ import annotations

import argparse
import datetime as dt
import fcntl
import json
import re
import shlex
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
import yaml  # noqa: E402  (editor/.venv provides it)
from editor.release import load_env, _missing_asset_refs  # noqa: E402

RUN_RE = re.compile(r"\bRun(?: ID)?:?\s+(run-\d{8}T\d{6}Z-[0-9a-f]{4})\b")      # "Run: run-…" (most), "Run ID: run-…" (jobs)
BUILD_RE = re.compile(r"\bBuild:\s*(build-\d{8}T\d{6}Z-[0-9a-f]{4})\b")
BUILD_DIR_RE = re.compile(r"^build-\d{8}T\d{6}Z-[0-9a-f]{4}$")
PERIOD_RE = {
    "monthly": re.compile(r"^\d{4}-(0[1-9]|1[0-2])$"),
    "quarterly": re.compile(r"^\d{4}-(Q[1-4]|03|06|09|12)$"),
    "annual": re.compile(r"^\d{4}$"),
    "ad_hoc": re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$"),
}
EXIT_WAIT_TIMEOUT = 75          # collections/_shared/R/poll.R: the agency had not posted the period before the timeout
# Exit codes: 0 done; 1 a step failed or warnings (see handoff); 2 bad arguments or configuration; 3 another release holds the lock;
# 4 git pre-flight refused (behind origin); 5 a rehearsal wrote a PUBLISHABLE downstream build (see handoff; nothing was published);
# 75 the agency had not posted before the wait timed out.


def utc_now() -> str:
    return dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def period_month(period: str, frequency: str) -> str:
    """The month key collections use: 2026-Q3 -> 2026-09, an annual 2026 -> 2026-12, YYYY-MM unchanged."""
    m = re.match(r"^(\d{4})-Q([1-4])$", period)
    if m:
        return f"{m.group(1)}-{3 * int(m.group(2)):02d}"
    return f"{period}-12" if re.match(r"^\d{4}$", period) else period


def latest_run_of(collection: str) -> str:
    """run= id from collections/<name>/work/latest.txt (either format), or ''."""
    f = ROOT / "collections" / collection / "work" / "latest.txt"
    m = re.search(r"\brun=(run-\S+)", f.read_text()) if f.is_file() else None
    return m.group(1) if m else ""


def newest_real_month(collection: str) -> str:
    """Reference month of the newest releasable build: latest.txt when present, else the newest build whose build or run manifest is not a
    rehearsal (the editor's rule). '' when there is none."""
    f = ROOT / "collections" / collection / "work" / "latest.txt"
    m = re.search(r"\b(?:ref|reference_month)=(\S+)", f.read_text()) if f.is_file() else None
    if m:
        return m.group(1)
    best = ""
    for mf in (ROOT / "collections" / collection / "work" / "builds").glob("build-*/manifest.json"):
        try:
            bm = json.loads(mf.read_text())
            rm_path = ROOT / "collections" / collection / "data" / "runs" / str(bm.get("run_id")) / "manifest.json"
            rm = json.loads(rm_path.read_text()) if rm_path.is_file() else {}
        except (OSError, ValueError):
            continue
        reh = bm["rehearsal"] if "rehearsal" in bm else rm.get("rehearsal", "REHEARSAL" in (bm.get("run_note") or ""))
        if not reh and bm.get("reference_month"):
            best = max(best, str(bm["reference_month"]))
    return best


def write_atomic(path: Path, text: str) -> None:
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(text, encoding="utf-8")
    tmp.replace(path)


class Release:
    def __init__(self, a, spec: dict):
        self.a, self.spec, self.c = a, spec, a.collection
        self.coll = spec.get("collection", a.collection)   # the collection directory; differs from the release name for month-end
        self.inputs: dict[str, str] = {}
        self.freq = spec.get("frequency", "monthly")
        self.month = period_month(a.period, self.freq)
        self.env = load_env(ROOT)
        self.env.setdefault("NO_OPEN", "1")
        self.env["GIT_TERMINAL_PROMPT"] = "0"
        self.steps: list[dict] = []
        self.warnings: list[str] = []
        self.unsafe = False                      # set when a rehearsal wrote a publishable build (exit 5)
        self.started = utc_now()
        stamp = dt.datetime.now(dt.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
        logs = ROOT / "collections" / self.coll / "work" / "release_logs"
        logs.mkdir(parents=True, exist_ok=True)
        self.log = logs / f"release-{self.c}-{a.period}-{stamp}{'-rehearsal' if a.rehearsal else ''}.log"
        self.run_id, self.build_id = a.run_id, None
        self.artifact = self.aux_run_id = None
        self.builds: dict[str, list[str]] = {}            # collection -> new build ids from this release
        self.lab: dict[str, str] = {}
        self.questions: dict[str, str] = {}
        self.pages: dict[str, str] = {}

    # ---- process plumbing ------------------------------------------------------------------------------------------------------
    def say(self, msg: str) -> None:
        print(msg, flush=True)
        with self.log.open("a", encoding="utf-8") as f:
            f.write(msg + "\n")

    def argv(self, cmd: str) -> list[str]:
        """Split a dependencies.yml command and fill its placeholders. "--flag={name}" is an optional pair; empty tokens are dropped."""
        vals = {"period": self.a.period, "period_month": self.month, "run_id": self.run_id or "", "build_id": self.build_id or "",
                "rehearsal": "--rehearsal" if self.a.rehearsal else "", "input": self.a.input or "", "artifact": self.artifact or "",
                "estimate": self.a.estimate or "", "release_date": self.a.release_date or "", "aux_run_id": self.aux_run_id or ""}
        def fill(tok: str) -> str:
            tok = re.sub(r"\{latest_run:([a-z0-9_-]+)\}", lambda m: latest_run_of(m.group(1)), tok)
            return tok.format(**vals)
        out: list[str] = []
        for tok in shlex.split(cmd):
            pair = re.match(r"^(--[a-z0-9-]+)=(\{[a-z_]+\})$", tok)
            if pair:
                v = fill(pair.group(2))
                out += [pair.group(1), v] if v else []
            else:
                v = fill(tok)
                if v != "":
                    out.append(v)
        if out and out[0] in ("python3", "python"):
            out[0] = sys.executable
        return out

    def step(self, name: str, argv: list[str], *, record: bool = True) -> tuple[int, str]:
        self.say(f"\n== {name}: {' '.join(argv)}")
        if self.a.dry_run:
            self.steps.append({"step": name, "seconds": 0, "rc": 0, "note": "dry run"})
            return 0, ""
        t0 = time.monotonic()
        proc = subprocess.Popen(argv, cwd=ROOT, env=self.env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        lines = []
        with self.log.open("a", encoding="utf-8") as log:
            for line in proc.stdout:                                     # type: ignore[union-attr]
                if "built under R" in line or line.startswith("Warning message"):
                    continue
                sys.stdout.write(line); log.write(line); lines.append(line)
        rc = proc.wait()
        secs = round(time.monotonic() - t0, 1)
        self.say(f"== {name}: {secs}s (exit {rc})")
        if record:
            self.steps.append({"step": name, "seconds": secs, "rc": rc})
        return rc, "".join(lines)

    def skip(self, name: str, why: str) -> None:
        self.say(f"\n== {name}: SKIPPED ({why})")
        self.steps.append({"step": name, "seconds": 0, "rc": None, "note": f"skipped: {why}"})

    def builds_dir(self, collection: str) -> Path:
        return ROOT / "collections" / collection / "work" / "builds"

    def build_ids(self, collection: str) -> set[str]:
        d = self.builds_dir(collection)
        return {p.name for p in d.iterdir() if BUILD_DIR_RE.match(p.name)} if d.is_dir() else set()

    # ---- steps -----------------------------------------------------------------------------------------------------------------
    def uses(self, placeholder: str) -> bool:
        cmds = [self.spec.get("build_cmd") or ""] + [d.get("build_cmd", "") for d in self.spec.get("downstream_collections") or []]
        cmds += [lab.get("cmd", "") for lab in self.spec.get("lab_artifacts") or []] + list(self.spec.get("verify_cmds") or [])
        return any("{" + placeholder + "}" in c for c in cmds)

    def run_manifest(self, collection: str, run_id: str | None) -> dict:
        f = ROOT / "collections" / collection / "data" / "runs" / str(run_id) / "manifest.json"
        return json.loads(f.read_text()) if run_id and f.is_file() else {}

    def input_refresh(self) -> None:
        for item in self.spec.get("input_refresh_cmds") or []:
            name = item["name"]
            if self.a.rehearsal:
                self.inputs[name] = "skipped (rehearsal: inputs are tracked files, so the saved ones are reused)"
                self.skip(f"0. inputs {name}", "rehearsal"); continue
            rc, out = self.step(f"0. inputs {name}", self.argv(item["cmd"]))
            if rc != 0:
                msg = f"input refresh {name} FAILED (exit {rc}); its previous files are kept and the builds use them"
                self.inputs[name] = "FAILED; previous files kept"
                self.say("WARNING: " + msg); self.warnings.append(msg); continue
            summary = [ln.strip() for ln in out.splitlines() if re.match(r"^\s*(saved|unchanged)\b|.*\b\d+ saved, \d+ unchanged", ln)]
            self.inputs[name] = "ok" + ("" if not summary else ": " + summary[-1])
            if item.get("artifact_regex"):
                arts = re.findall(item["artifact_regex"], out, re.MULTILINE)
                if arts:
                    self.artifact = arts[-1].strip()
                else:
                    self.warnings.append(f"input refresh {name} printed no path matching its artifact_regex; builds reuse the last saved copy")

    def refresh(self) -> int:
        self.input_refresh()
        cmd_text = self.spec.get("refresh_cmd")
        if self.a.run_id:
            self.skip("1. refresh " + self.c, f"--run-id {self.a.run_id}: building an existing run")
        elif not cmd_text:
            self.skip("1. refresh " + self.c, "no network refresh for this collection (manual import or frozen inputs)")
        elif self.a.rehearsal and "{rehearsal}" not in cmd_text:
            self.skip("1. refresh " + self.c, "rehearsal: this refresh cannot mark its output as practice, so the saved inputs are reused")
        else:
            cmd = self.argv(cmd_text)
            if self.spec.get("wait") and self.a.no_wait and not self.a.rehearsal:
                cmd.append("--no-wait")
            if self.spec.get("wait") and self.a.wait_timeout is not None:
                cmd += ["--wait-timeout", str(self.a.wait_timeout)]
            rc, out = self.step("1. refresh " + self.c, cmd)
            if rc == EXIT_WAIT_TIMEOUT:
                self.say(f"STOP: {self.c} {self.a.period} is not posted yet (wait timed out). Nothing was saved; latest.txt and last-good builds are untouched.")
                return rc
            if rc != 0:
                self.say(f"STOP: refresh failed (exit {rc}); no new run was saved and the previous snapshot is untouched. Log: {self.log}")
                return rc
            runs = RUN_RE.findall(out)
            self.run_id = runs[-1] if runs else ("run-00000000T000000Z-dry0" if self.a.dry_run else None)
            if self.spec.get("artifact_regex"):
                arts = re.findall(self.spec["artifact_regex"], out, re.MULTILINE)
                self.artifact = arts[-1] if arts else None
                if not self.artifact and not self.a.dry_run:
                    self.say("STOP: refresh did not print the file it saved."); return 1
        if self.uses("run_id") and not self.run_id:
            self.say("STOP: no run id (the refresh printed none; pass --run-id for a manual import)."); return 1
        man = self.run_manifest(self.coll, self.run_id)
        if man and man.get("status") != "complete":
            self.say(f"STOP: run {self.run_id} has status {man.get('status')!r}, not complete (the agency may still be posting). Nothing was built; "
                     f"re-run without --no-wait, or build it anyway with --run-id after checking the log.")
            return 1
        if man and self.a.rehearsal and not man.get("rehearsal"):
            self.say(f"STOP: --rehearsal was given but run {self.run_id} is not a rehearsal run; refusing to build a publishable build in a rehearsal.")
            return 1
        if self.spec.get("aux_refresh_cmd") and not self.a.run_id:
            if self.a.rehearsal:
                self.skip("1b. aux refresh " + self.c, "rehearsal")
            else:
                rc, out = self.step("1b. aux refresh " + self.c, self.argv(self.spec["aux_refresh_cmd"]))
                ids = re.findall(self.spec.get("aux_id_regex") or r"$^", out)
                usable = ids and (rc == 0 or re.search(r"status:\s*(complete|stale)\b", out))
                self.aux_run_id = ids[-1] if usable else None
                if not usable:
                    self.warnings.append(f"aux refresh for {self.c} gave no usable id (exit {rc}); the build runs without it")
        return 0

    def build(self) -> int:
        before = self.build_ids(self.coll)
        rc, out = self.step("2. build " + self.c, self.argv(self.spec["build_cmd"]))
        if rc != 0:
            self.say(f"STOP: build failed (exit {rc}); latest.txt still names the previous build. Log: {self.log}")
            return rc
        ids = BUILD_RE.findall(out) or sorted(self.build_ids(self.coll) - before)
        self.build_id = ids[-1] if ids else ("build-00000000T000000Z-dry0" if self.a.dry_run else None)
        if not self.build_id:
            self.say("STOP: build did not print its build id ('Build: build-...').")
            return 1
        self.builds[self.coll] = [self.build_id]
        if self.a.rehearsal and not self.a.dry_run and not self.is_rehearsal_build(self.coll, self.build_id):
            self.say(f"STOP: rehearsal produced {self.build_id}, which is NOT marked as a rehearsal; it could be published. Investigate before releasing.")
            return 1
        for v in self.spec.get("verify_cmds") or []:
            vrc, _ = self.step("2b. verify " + self.c, self.argv(v))
            if vrc != 0:
                self.say(f"STOP: verification failed (exit {vrc}); latest.txt still names the previous build."); return vrc
        self.write_latest(self.coll, self.build_id, primary=True)
        return 0

    def build_manifest(self, collection: str, build_id: str) -> dict:
        f = self.builds_dir(collection) / build_id / "manifest.json"
        return json.loads(f.read_text()) if f.is_file() else {}

    def is_rehearsal_build(self, collection: str, build_id: str) -> bool:
        """The editor's rule (editor/adapters/base.py is_rehearsal): the build manifest's flag, else its run's."""
        bm = self.build_manifest(collection, build_id)
        if "rehearsal" in bm:
            return bool(bm["rehearsal"])
        return bool(self.run_manifest(collection, bm.get("run_id")).get("rehearsal")) or "REHEARSAL" in (bm.get("run_note") or "")

    def write_latest(self, collection: str, build_id: str, primary: bool = False) -> None:
        """latest.txt names the newest releasable build: never for a rehearsal or a dry run. Written atomically after the build succeeded."""
        if self.a.dry_run or self.a.rehearsal or self.is_rehearsal_build(collection, build_id):
            if primary:
                self.say("latest.txt not written (rehearsal or dry run); it still names the last real build.")
            return
        bm = self.build_manifest(collection, build_id)
        run_id, ref = bm.get("run_id") or (self.run_id if primary else ""), bm.get("reference_month") or (self.month if primary else "")
        latest = ROOT / "collections" / collection / "work" / "latest.txt"
        latest.parent.mkdir(parents=True, exist_ok=True)
        if primary and self.spec.get("latest_format") == "jobs":
            status = self.run_manifest(collection, run_id).get("status", "unknown")
            text = (f"run={run_id}\nrevisions_run={self.aux_run_id or 'none'}\nbuild={build_id}\nreference_month={ref}\n"
                    f"log={self.log.relative_to(ROOT)}\nstatus={status}\n")
        else:
            text = f"run={run_id} build={build_id} ref={ref}\n"
        write_atomic(latest, text)
        self.say(f"Wrote {latest.relative_to(ROOT)}: run={run_id} build={build_id} ref={ref}")

    def labs(self) -> None:
        for lab in self.spec.get("lab_artifacts") or []:
            slug = lab["slug"]
            if self.a.rehearsal:
                self.lab[slug] = "skipped (rehearsal: the Lab data files are tracked last-good artifacts)"
                self.skip(f"4. lab {slug}", "rehearsal")
                continue
            rc, _ = self.step(f"4. lab {slug}", self.argv(lab["cmd"]))
            if rc != 0:
                self.lab[slug] = f"FAILED (exit {rc}); last-good data kept"
                users = [d["name"] for d in self.spec.get("downstream_collections") or [] if slug in (d.get("uses_lab") or [])]
                msg = f"Lab update {slug} FAILED (exit {rc}). Non-fatal: the release continues."
                if users:
                    msg += f" Downstream {', '.join(users)} will read the LAST-GOOD {slug} data, so charts built from it stay at the previous vintage."
                self.say("WARNING: " + msg); self.warnings.append(msg)
                continue
            prc, _ = self.step(f"4. lab publish {slug}", [sys.executable, "-m", "editor", "lab", "publish", slug])
            self.lab[slug] = "updated and published" if prc == 0 else f"updated; publish FAILED (exit {prc})"
            if prc != 0:
                self.warnings.append(f"lab publish {slug} failed (exit {prc})")

    def downstream(self) -> None:
        for d in self.spec.get("downstream_collections") or []:
            name = d["name"]
            if self.a.rehearsal and not d.get("rehearsal_safe"):
                self.skip(f"5. downstream {name}", "rehearsal: this builder reads the newest non-rehearsal vintage and could write a publishable build")
                continue
            before = self.build_ids(name)
            rc, out = self.step(f"5. downstream {name}", self.argv(d["build_cmd"]))
            new = sorted(self.build_ids(name) - before)
            if new:
                self.builds[name] = new
                if rc == 0:
                    self.write_latest(name, new[-1])
            if rc != 0:
                msg = (f"downstream {name} FAILED (exit {rc}); questions keep its last-good build"
                       + (" — it is marked required (fatal) in collections/dependencies.yml" if d.get("fatal") else ""))
                self.say("WARNING: " + msg); self.warnings.append(msg)
            elif self.a.rehearsal and new and not self.is_rehearsal_build(name, new[-1]):
                # Never deleted (AGENTS.md); stop the rest of the rehearsal and exit 5 so it cannot pass unnoticed.
                msg = (f"STOP: rehearsal wrote a PUBLISHABLE {name} build {new[-1]}. The editor can publish it. Fix that builder's rehearsal "
                       f"handling, and ask Mike whether to keep or set aside {new[-1]} before the next real release.")
                self.say(msg); self.warnings.append(msg); self.unsafe = True
                return
            elif not new and not self.a.dry_run:
                self.say(f"{name}: no new build (inputs unchanged).")

    def publish_primary(self) -> None:
        pages = self.spec.get("editor_pages") or []
        if self.a.rehearsal:
            for p in pages:
                self.pages[p] = "skipped (rehearsal builds are never published)"
            if pages:
                self.skip("3. publish " + ", ".join(pages), "rehearsal")
            return
        for cmd in self.spec.get("pre_publish_cmds") or []:
            prc, _ = self.step("3. pre-publish", self.argv(cmd))
            if prc != 0:
                self.warnings.append(f"pre-publish step failed (exit {prc}): {cmd}; graphics not published")
                for p in pages:
                    self.pages[p] = "NOT published (pre-publish step failed)"
                return
        for p in pages:
            self.step(f"3. rollover {p}", [sys.executable, "-m", "editor", "rollover", "--page", p])
            rc, out = self.step(f"3. publish-graphics {p}", [sys.executable, "-m", "editor", "publish-graphics", "--page", p])
            self.pages[p] = "published" if rc == 0 else f"NOT published (exit {rc})"
            if rc != 0:
                self.warnings.append(f"publish-graphics {p} failed (exit {rc}): {out.strip().splitlines()[-1] if out.strip() else ''}")
            elif not self.a.dry_run:
                # publish-graphics publishes the newest VALIDATED build, not necessarily ours: say so if they differ.
                try:
                    from editor import service
                    got = service.ADAPTERS[self.coll].resolve_build(ROOT).build_id
                    if got != self.build_id:
                        self.warnings.append(f"{p}: the editor resolved build {got}, not this release's {self.build_id}")
                        self.pages[p] = f"published build {got} (NOT this release's {self.build_id})"
                except Exception as e:                                   # noqa: BLE001  (a check, never a crash)
                    self.warnings.append(f"{p}: could not confirm which build was published: {e}")

    def questions_refresh(self) -> None:
        if self.a.rehearsal:
            self.skip("5. questions refresh --all-stale", "rehearsal")
            return
        if self.a.no_questions:
            self.skip("5. questions refresh --all-stale", "--no-questions")
            return
        rc, out = self.step("5. questions refresh --all-stale", [sys.executable, "-m", "editor", "questions", "refresh", "--all-stale"])
        for line in out.splitlines():
            m = re.match(r"^([a-z0-9-]+): (REFUSED: .*|published snapshot \S+|graphics already use the newest builds.*)", line)
            if m:
                self.questions[m.group(1)] = m.group(2)
        if rc != 0:
            self.warnings.append("one or more questions were REFUSED during refresh (see log)")

    def verify(self) -> None:
        """Every new build must resolve through the shared R resolver (the editor's own path), with a library listing."""
        if self.a.dry_run:
            return
        for coll, ids in self.builds.items():
            for bid in ids:
                with tempfile.TemporaryDirectory() as td:
                    req, res = Path(td) / "req.json", Path(td) / "res.json"
                    req.write_text(json.dumps({"build_id": bid, "placements": [], "library": True}))
                    rc, _ = self.step(f"6. resolve {coll} {bid}", ["Rscript", "collections/_shared/scripts/resolve.R", "--collection", coll,
                                                                  "--request", str(req), "--out", str(res)])
                    if rc != 0 or not res.is_file():
                        self.warnings.append(f"resolve.R failed for {coll} {bid}")
                        continue
                    lib = json.loads(res.read_text()).get("library") or []
                    bad = [x["id"] for x in lib if x.get("status") not in ("built", "held", "pending")]
                    if bad:
                        self.warnings.append(f"{coll} {bid}: charts not in build: {', '.join(bad)}")
        if not self.a.rehearsal and not self.a.dry_run:
            missing = _missing_asset_refs(ROOT / "public")
            for m in missing:
                self.warnings.append(f"missing asset reference: {m}")

    # ---- handoff ---------------------------------------------------------------------------------------------------------------
    def affected_questions(self) -> list[tuple[str, str, list[str]]]:
        """Question pages that show a chart from any collection this release rebuilt: (slug, story path, collections touched)."""
        from editor import registry, editions
        touched = set(self.builds) | {self.coll}
        out = []
        for p in registry.load()[0].values():
            if editions.is_question(p) and touched & set(p.collections):
                out.append((editions.question_slug(p), p.story, sorted(touched & set(p.collections))))
        return sorted(out)

    def chart_rows(self, coll: str, bid: str) -> list[tuple[str, str, str]]:
        man = self.builds_dir(coll) / bid / "manifest.json"
        if not man.is_file():
            return []
        res = json.loads(man.read_text()).get("results") or {}
        return [(cid, r.get("status", "?"), str((r.get("summary") or {}).get("latest_observation") or r.get("reason") or ""))
                for cid, r in res.items()]

    def handoff(self, rc: int) -> Path:
        out_dir = ROOT / "work" / "release_handoff"
        out_dir.mkdir(parents=True, exist_ok=True)
        suffix = "-dryrun" if self.a.dry_run else "-rehearsal" if self.a.rehearsal else ""
        est = f"-{self.a.estimate}" if self.a.estimate else ""     # GDP: advance, second and third share a period
        path = out_dir / f"{self.c}-{self.a.period}{est}{suffix}.md"
        L = [f"# Release handoff: {self.c} {self.a.period}{' (' + self.a.estimate + ' estimate)' if self.a.estimate else ''}" + (" (REHEARSAL: nothing published)" if self.a.rehearsal else ""), ""]
        L += [f"- Status: {'complete' if rc == 0 else f'STOPPED (exit {rc})'}{'; warnings below' if self.warnings else ''}",
              f"- Started {self.started}, finished {utc_now()} (UTC)",
              f"- Primary run: `{self.run_id}`  build: `{self.build_id}`  reference period: {self.a.period}",
              f"- Log: `{self.log.relative_to(ROOT)}`", ""]
        L += ["## Builds and charts", ""]
        for coll, ids in self.builds.items():
            for bid in ids:
                man = self.builds_dir(coll) / bid / "manifest.json"
                meta = json.loads(man.read_text()) if man.is_file() else {}
                L.append(f"### {coll} `{bid}` (reference {meta.get('reference_month', '?')}, run `{meta.get('run_id', '?')}`, built {meta.get('built_at', '?')})")
                if meta.get("vintage_rule"):
                    L.append(f"Vintage rule: {meta['vintage_rule']}")
                L += ["", "| Chart | Status | Latest observation / reason |", "|---|---|---|"]
                L += [f"| {cid} | {st} | {lo} |" for cid, st, lo in self.chart_rows(coll, bid)]
                L.append("")
        if self.inputs:
            L += ["## Input downloads", ""] + [f"- {k}: {v}" for k, v in self.inputs.items()] + [""]
        if self.spec.get("annual_inputs"):
            L += self.annual_section()
        if self.lab:
            L += ["## Lab", ""] + [f"- {k}: {v}" for k, v in self.lab.items()] + [""]
        L += ["## Prose to review (AI text pass)", ""]
        for p in self.spec.get("editor_pages") or []:
            story = ROOT / "content" / "releases" / p / "story.md"
            L.append(f"- Briefing `{p}`: graphics {self.pages.get(p, 'not run')}. Story: `{story.relative_to(ROOT)}` (write with the monthly-data-writeup skill).")
        for slug, story, colls in self.affected_questions():
            L.append(f"- Question `{slug}` (uses {', '.join(colls)}): {self.questions.get(slug, 'not refreshed in this run' if not self.a.rehearsal else 'rehearsal: not refreshed')}. Story: `{story}`")
        L.append("")
        L += ["## Step timings", "", "| Step | Seconds | Exit |", "|---|---|---|"]
        L += [f"| {s['step']} | {s['seconds']} | {s['rc'] if s['rc'] is not None else s.get('note', '')} |" for s in self.steps]
        total = round(sum(s["seconds"] for s in self.steps), 1)
        L += [f"| **total** | **{total}** | |", ""]
        if self.warnings:
            L += ["## Warnings", ""] + [f"- {w}" for w in self.warnings] + [""]
        write_atomic(path, "\n".join(L))
        return path

    def annual_section(self) -> list[str]:
        """Hand-updated annual inputs with no stable download: when each last changed in git. DUE when that is more than 330 days ago."""
        today = dt.date.today()
        L = ["## Annual inputs (updated by hand)", "", "| Input | Last changed | Usually out | Files |", "|---|---|---|---|"]
        for item in self.spec["annual_inputs"]:
            dates = [self.git("log", "-1", "--format=%cs", "--", p).stdout.strip() for p in item["paths"]]
            last = max((d for d in dates if d), default="")
            due = not last or (today - dt.date.fromisoformat(last)).days > 330
            L.append(f"| {'**DUE** ' if due else ''}{item['name']} | {last or 'never committed'} | {item.get('usually', 'unknown')} | "
                     + ", ".join(f"`{p}`" for p in item["paths"]) + " |")
        return L + [""]

    # ---- git -------------------------------------------------------------------------------------------------------------------
    def publish_paths(self) -> list[str]:
        paths = ["public", "content/questions"] + [f"content/releases/{p}" for p in self.spec.get("editor_pages") or []]
        paths += list(self.spec.get("commit_paths") or [])
        paths += [f"content/lab/{lab['slug']}" for lab in self.spec.get("lab_artifacts") or []]
        return [p for p in paths if (ROOT / p).exists()]

    def git(self, *args) -> subprocess.CompletedProcess:
        return subprocess.run(["git", *args], cwd=ROOT, capture_output=True, text=True, env=self.env)   # GIT_TERMINAL_PROMPT=0: never hang

    def dirty(self) -> list[str]:
        return [ln for ln in self.git("status", "--porcelain", "--", *self.publish_paths()).stdout.splitlines() if ln.strip()]

    def commit_push(self, dirty_before: list[str]) -> int:
        if self.a.rehearsal or self.a.no_push or self.a.dry_run:
            self.skip("8. git commit/push", "rehearsal" if self.a.rehearsal else "--no-push" if self.a.no_push else "dry run")
            return 0
        if dirty_before:
            msg = ("NOT committed: these release paths had uncommitted changes before the run, so a commit would sweep them in: "
                   + "; ".join(dirty_before[:10]) + ". Everything is built and published locally; commit by hand.")
            self.say("WARNING: " + msg); self.warnings.append(msg)
            return 1
        paths = self.publish_paths()
        add = self.git("add", "-A", "--", *paths)
        if add.returncode != 0:
            self.warnings.append("git add failed: " + add.stderr.strip()); return 1
        if self.git("diff", "--cached", "--quiet", "--", *paths).returncode == 0:
            self.say("git: nothing to commit (published output unchanged).")
            return 0
        t0 = time.monotonic()
        cm = self.git("commit", "-m", f"Release: {self.c} {self.a.period} ({'graphics and inputs' if self.spec.get('commit_paths') else 'graphics'})", "--", *paths)   # only these paths, whatever else is staged
        if cm.returncode != 0:
            self.warnings.append("git commit failed: " + cm.stderr.strip()); return 1
        branch = self.git("rev-parse", "--abbrev-ref", "HEAD").stdout.strip()
        ps = self.git("push", "origin", branch)
        self.steps.append({"step": "8. git commit/push", "seconds": round(time.monotonic() - t0, 1), "rc": ps.returncode})
        self.say(cm.stdout.strip().splitlines()[0] if cm.stdout.strip() else "committed")
        if ps.returncode != 0:
            self.warnings.append("git push failed: " + ps.stderr.strip()); return 1
        self.say(f"Pushed to origin/{branch}; GitHub Pages deploys public/.")
        return 0

    # ---- main ------------------------------------------------------------------------------------------------------------------
    def preflight(self) -> tuple[list[str], int]:
        """Git state before anything runs. Returns (release paths already dirty, exit code). Only a real, pushing release checks origin."""
        dirty = self.dirty()
        if self.a.rehearsal or self.a.no_push or self.a.dry_run:
            return dirty, 0
        staged = [ln for ln in self.git("diff", "--cached", "--name-only").stdout.splitlines() if ln.strip()]
        if staged:
            self.warnings.append("files were already staged before the release (" + ", ".join(staged[:5]) + "); the commit takes only release paths")
        branch = self.git("rev-parse", "--abbrev-ref", "HEAD").stdout.strip()
        if branch != "main":
            self.warnings.append(f"on branch {branch!r}, not main: GitHub Pages deploys only from main")
        if self.git("fetch", "--quiet", "origin", branch).returncode == 0:
            behind = self.git("rev-list", "--count", f"HEAD..origin/{branch}").stdout.strip()
            if behind.isdigit() and int(behind) > 0:
                self.say(f"STOP: {branch} is {behind} commit(s) behind origin/{branch}; the push would be rejected after publishing. Pull first.")
                return dirty, 4
        else:
            self.warnings.append("git fetch failed; could not check whether the branch is behind origin")
        return dirty, 0

    def run(self) -> int:
        self.say(f"Release {self.c} {self.a.period}{' [REHEARSAL]' if self.a.rehearsal else ''} started {self.started}. Log: {self.log.relative_to(ROOT)}")
        rc = 1
        try:
            dirty_before, rc = self.preflight()
            if rc == 0:
                rc = self.refresh() or self.build()
            if rc == 0:
                self.publish_primary()
                self.labs()
                self.downstream()
                self.questions_refresh()
                self.verify()
                rc = self.commit_push(dirty_before)
        finally:
            path = self.handoff(rc)
            total = round(sum(s["seconds"] for s in self.steps), 1)
            self.say(f"\nHandoff: {path.relative_to(ROOT)}\nTotal step time: {total}s")
            for w in self.warnings:
                self.say(f"WARNING: {w}")
        if self.unsafe:
            return 5
        return rc or (1 if self.warnings else 0)


ESTIMATES = {"gdp": ("advance", "second", "third"), "productivity": ("preliminary", "revised")}   # releases published more than once per period


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(prog="scripts/release.sh", description="Release-day graphics pipeline (no text step).")
    ap.add_argument("collection")
    ap.add_argument("period", help="YYYY-MM (monthly), YYYY-Qn or quarter-end YYYY-MM (quarterly), YYYY (annual)")
    ap.add_argument("--rehearsal", action="store_true", help="practice pull: never waits, publishes, writes latest.txt, commits or pushes")
    ap.add_argument("--no-wait", action="store_true", help="do not poll the agency before refreshing")
    ap.add_argument("--wait-timeout", type=int, help="seconds to poll before giving up (refresh default: 300)")
    ap.add_argument("--no-push", action="store_true", help="publish locally but do not commit or push")
    ap.add_argument("--no-questions", action="store_true", help="skip questions refresh --all-stale")
    ap.add_argument("--dry-run", action="store_true", help="print the commands without running them")
    ap.add_argument("--run-id", help="build this existing run instead of refreshing (manual imports, re-runs)")
    ap.add_argument("--input", help="input path for manual imports ({input} in dependencies.yml)")
    ap.add_argument("--estimate", choices=["advance", "second", "third", "preliminary", "revised"],
                    help="GDP: advance|second|third; productivity: preliminary|revised")
    ap.add_argument("--release-date", help="agency release date YYYY-MM-DD (jobs)")
    a = ap.parse_args(argv)
    deps = yaml.safe_load((ROOT / "collections" / "dependencies.yml").read_text()) or {}
    if a.collection not in deps:
        print(f"release: {a.collection!r} is not in collections/dependencies.yml; known: {', '.join(deps)}", file=sys.stderr); return 2
    spec = deps[a.collection]
    freq = spec.get("frequency", "monthly")
    if freq not in PERIOD_RE or not PERIOD_RE[freq].match(a.period):
        print(f"release: {a.collection} is {freq}; period {a.period!r} has the wrong shape", file=sys.stderr); return 2
    if a.rehearsal and not any("{rehearsal}" in (spec.get(k) or "") for k in ("refresh_cmd", "build_cmd")):
        print(f"release: {a.collection} cannot rehearse: neither its refresh nor its build marks output as practice, so a rehearsal "
              "would write a publishable build. Run the build by hand in a scratch copy instead.", file=sys.stderr); return 2
    if a.rehearsal and a.run_id and "{rehearsal}" not in (spec.get("build_cmd") or ""):
        print("release: --rehearsal with --run-id needs a build that takes {rehearsal}; this one marks rehearsal from its run only.", file=sys.stderr)
        return 2
    if a.run_id and not a.rehearsal:
        rm = ROOT / "collections" / spec.get("collection", a.collection) / "data" / "runs" / a.run_id / "manifest.json"
        if rm.is_file() and json.loads(rm.read_text()).get("rehearsal"):
            print(f"release: {a.run_id} is a REHEARSAL run; a real release cannot be built from it. Add --rehearsal or name a real run.", file=sys.stderr)
            return 2
    if "{estimate}" in (spec.get("refresh_cmd") or "") and not a.run_id and not a.estimate:
        print(f"release: {a.collection} needs --estimate {'|'.join(ESTIMATES.get(a.collection, ESTIMATES['gdp']))} "
              "(the agency's data do not say which estimate they hold).", file=sys.stderr)
        return 2
    if a.estimate and a.collection in ESTIMATES and a.estimate not in ESTIMATES[a.collection]:
        print(f"release: {a.collection} estimates are {', '.join(ESTIMATES[a.collection])}, not {a.estimate!r}.", file=sys.stderr)
        return 2
    if a.rehearsal:
        # A rehearsal of a month newer than the newest real build would become that collection's "newest" build in the editor, and every
        # question refresh using it would refuse until the real release. Rehearse the already-published period instead.
        real = newest_real_month(spec.get("collection", a.collection))
        if real and period_month(a.period, freq) > real:
            print(f"release: {a.collection} {a.period} is newer than the newest real build ({real}). Rehearse {real} instead, "
                  "or run the real release.", file=sys.stderr)
            return 2
    env = load_env(ROOT)
    missing = [k for k in spec.get("needs_env") or [] if not env.get(k)]
    if missing:
        print(f"release: missing {', '.join(missing)} (environment, .env or ~/.Renviron); nothing was run.", file=sys.stderr); return 2
    lock_path = ROOT / "work" / "release.lock"
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    with lock_path.open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print("release: another release is running (work/release.lock); nothing was run.", file=sys.stderr); return 3
        return Release(a, spec).run()


if __name__ == "__main__":
    sys.exit(main())
