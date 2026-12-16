"""Unified release-day CLI: `python3 -m editor release <collection> <YYYY-MM>` and `python3 -m editor status`.

Wraps the per-collection R refresh/build scripts cleanly into one end-to-end command:
- Loads credentials (BLS_KEY, BLS_CONTACT_EMAIL) from environment, repo `.env`, or `~/.Renviron` (never prints values).
- Optional `--wait` retries on partial/not-yet-posted releases (e.g., 8:30 BLS stagger).
- Captures explicit run-... and build-... IDs from command output (never `ls | sort | tail -1`).
- Publishes graphics (briefing, All graphics, homepage date), Lab pieces, wage-price updates, and stale questions
  automatically with no draft step, then verifies asset references.
"""
from __future__ import annotations

import datetime
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MONTH_RE = re.compile(r"^\d{4}-\d{2}$")
RUN_RE = re.compile(r"\b(run-[0-9]{8}T[0-9]{6}Z-[0-9a-f]{4,})\b")
REV_RE = re.compile(r"\b(revrun-[0-9]{8}T[0-9]{6}Z-[0-9a-f]{4,})\b")
BUILD_RE = re.compile(r"\b(build-[0-9]{8}T[0-9]{6}Z-[0-9a-f]{4,})\b")
ASSET_REF_RE = re.compile(r"assets/([0-9a-f]{10})/")

COLLECTIONS = {
    "jobs": {"needs": ["BLS_KEY"], "frequency": "monthly", "lab": "labor-market", "wageprices": False, "labormarket": True, "aieffects": True},
    "cpi": {"needs": ["BLS_CONTACT_EMAIL"], "frequency": "monthly", "lab": "inflation-distribution", "wageprices": True, "labormarket": True, "aieffects": False},
    "pce": {"needs": [], "frequency": "monthly", "lab": "inflation-distribution", "wageprices": True, "labormarket": False, "aieffects": False},
    "jolts": {"needs": ["BLS_KEY"], "frequency": "monthly", "lab": None, "wageprices": False, "labormarket": False, "aieffects": False},
    "gdp": {"needs": [], "frequency": "quarterly", "lab": None, "wageprices": False, "labormarket": False, "aieffects": False},
    "eci": {"needs": ["BLS_KEY"], "frequency": "quarterly", "lab": None, "wageprices": True, "labormarket": True, "aieffects": False},
}


def _parse_env_file(path: Path) -> dict[str, str]:
    out: dict[str, str] = {}
    try:
        if not path.is_file():
            return out
        text = path.read_text(encoding="utf-8", errors="ignore")
    except OSError:
        return out
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        k = k.strip()
        v = v.strip().strip('"').strip("'")
        if k and v:
            out[k] = v
    return out


def load_env(root: Path = ROOT) -> dict[str, str]:
    """Merge `~/.Renviron`, `<repo>/.env`, and current os.environ (os.environ wins)."""
    env = {}
    env.update(_parse_env_file(Path.home() / ".Renviron"))
    env.update(_parse_env_file(root / ".env"))
    env.update(os.environ)
    return env


def _run_step(name: str, cmd: list[str], env: dict[str, str], log_path: Path, dry_run: bool = False) -> tuple[int, str]:
    print(f"\n== {name} ==")
    if dry_run:
        print("  [dry-run]", " ".join(cmd))
        return 0, ""
    t0 = datetime.datetime.now(datetime.timezone.utc)
    proc = subprocess.Popen(cmd, cwd=str(ROOT), env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    lines: list[str] = []
    assert proc.stdout is not None
    with log_path.open("a", encoding="utf-8") as log:
        log.write(f"\n== {name} ==\n")
        for line in proc.stdout:
            if "built under R" in line or line.startswith("Warning message"):
                continue
            sys.stdout.write(line)
            log.write(line)
            lines.append(line)
        rc = proc.wait()
        dt = int((datetime.datetime.now(datetime.timezone.utc) - t0).total_seconds())
        footer = f"== {name}: {dt}s (exit {rc})\n"
        sys.stdout.write(footer)
        log.write(footer)
    return rc, "".join(lines)


def _jobs_run_status(out: str) -> str:
    m = re.search(r"^Run\s+\S+\s+status:\s*(\S+)", out, re.MULTILINE)
    return m.group(1) if m else "unknown"


def _missing_asset_refs(public: Path) -> list[str]:
    out: list[str] = []
    if not public.is_dir():
        return out
    for f in sorted(public.rglob("*.html")):
        if "assets" in f.relative_to(public).parts[:1]:
            continue
        for h in sorted(set(ASSET_REF_RE.findall(f.read_text(encoding="utf-8", errors="ignore")))):
            if not (public / "assets" / h).is_dir():
                out.append(f"{f.relative_to(public)} -> assets/{h}/")
    return out


def run_release(
    collection: str,
    reference_month: str,
    *,
    estimate: str | None = None,
    release_date: str | None = None,
    rehearsal: bool = False,
    skip_preview: bool = False,
    dry_run: bool = False,
    wait: bool = False,
    wait_minutes: int = 10,
    wait_interval: int = 30,
    refresh_questions: bool = True,
) -> int:
    if collection not in COLLECTIONS:
        print(f"release: unknown collection {collection!r}; choose from: {', '.join(COLLECTIONS)}", file=sys.stderr)
        return 2
    if not MONTH_RE.match(reference_month):
        print(f"release: reference month must be YYYY-MM, not {reference_month!r}", file=sys.stderr)
        return 2
    if collection == "gdp" and estimate not in ("advance", "second", "third"):
        print("release: GDP requires --estimate advance|second|third", file=sys.stderr)
        return 2

    cfg = COLLECTIONS[collection]
    env = load_env()
    env.setdefault("NO_OPEN", "1")
    missing = [k for k in cfg["needs"] if not env.get(k)]
    if missing:
        print(f"release: missing required credential(s) {', '.join(missing)} (set in environment, .env, or ~/.Renviron).", file=sys.stderr)
        return 2

    stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    log_dir = ROOT / "collections" / collection / "work" / "release_logs"
    log_dir.mkdir(parents=True, exist_ok=True)
    log_path = log_dir / f"{collection}-{reference_month}-{stamp}.log"

    # 1. Refresh (with optional --wait retry loop for release-morning posting stagger)
    refresh_cmd = ["Rscript", f"collections/{collection}/scripts/refresh.R", "--reference-month", reference_month]
    if collection == "gdp" and estimate:
        refresh_cmd += ["--estimate", estimate]
    if collection == "jobs" and release_date:
        refresh_cmd += ["--release-date", release_date]
    if rehearsal:
        refresh_cmd += ["--rehearsal"]

    deadline = time.monotonic() + max(0, wait_minutes) * 60
    attempt = 0
    rc = 1
    out = ""
    jobs_status = "complete"
    while True:
        attempt += 1
        label = "1. Refresh data" if attempt == 1 else f"1. Refresh data (attempt {attempt})"
        rc, out = _run_step(label, refresh_cmd, env, log_path, dry_run=dry_run)
        if dry_run:
            break
        jobs_status = _jobs_run_status(out) if collection == "jobs" else "complete"
        ready = (rc == 0) and (collection != "jobs" or jobs_status == "complete")
        if ready:
            break
        if not wait or time.monotonic() >= deadline:
            if rc != 0:
                print("STOP: refresh failed; previous snapshot is untouched.", file=sys.stderr)
                return rc
            print(f"STOP: jobs run status is '{jobs_status}' (BLS may still be posting). Re-run with --wait.", file=sys.stderr)
            return 1
        reason = f"status={jobs_status}" if rc == 0 else f"exit {rc}"
        print(f"   Data not complete yet ({reason}); retrying in {wait_interval}s...")
        time.sleep(wait_interval)

    runs = RUN_RE.findall(out)
    run_id = runs[-1] if runs else ("run-DRYRUN" if dry_run else "")
    if not run_id:
        print(f"STOP: refresh did not report a run ID. See {log_path}", file=sys.stderr)
        return 1

    # 1b. Jobs revisions scrape (non-fatal; accept both complete and stale so SA checks still build)
    aux_args: list[str] = []
    rev_id = "none"
    if collection == "jobs":
        rev_cmd = ["Rscript", "collections/jobs/scripts/refresh_revisions.R", "--reference-month", reference_month]
        r_rc, r_out = _run_step("1b. Fetch CES revisions", rev_cmd, env, log_path, dry_run=dry_run)
        revs = REV_RE.findall(r_out)
        rev_usable = bool(revs) and (r_rc == 0 or bool(re.search(r"status:\s*(complete|stale)\b", r_out)))
        if dry_run:
            rev_id = "revrun-DRYRUN"
            aux_args = ["--aux-run", rev_id]
        elif rev_usable:
            rev_id = revs[-1]
            aux_args = ["--aux-run", rev_id]
            if r_rc != 0:
                print("NOTE: revisions run marked stale (check NSA warnings in log); SA checks will still build.")
        else:
            print("NOTE: revisions scrape incomplete; revisions chart will show PENDING.")

    # 2. Offline build
    build_cmd = ["Rscript", f"collections/{collection}/scripts/build.R", "--run-id", run_id, *aux_args]
    rc, b_out = _run_step("2. Build charts (offline)", build_cmd, env, log_path, dry_run=dry_run)
    if rc != 0:
        print(f"STOP: build failed. See {log_path}", file=sys.stderr)
        return rc
    builds = BUILD_RE.findall(b_out)
    build_id = builds[-1] if builds else ("build-DRYRUN" if dry_run else "")
    if not build_id:
        print(f"STOP: build did not report a build ID. See {log_path}", file=sys.stderr)
        return 1

    if not dry_run:
        latest_txt = ROOT / "collections" / collection / "work" / "latest.txt"
        if collection == "jobs":
            # Multiline format matches collections/jobs/scripts/release_flatfiles.sh (Pass 2) and print_status().
            latest_txt.write_text(
                f"run={run_id}\nrevisions_run={rev_id}\nbuild={build_id}\n"
                f"reference_month={reference_month}\nlog={log_path.relative_to(ROOT)}\nstatus={jobs_status}\n",
                encoding="utf-8",
            )
        else:
            extra = f" estimate={estimate}" if estimate else ""
            latest_txt.write_text(f"run={run_id} build={build_id} ref={reference_month}{extra}\n", encoding="utf-8")

    # 3. Pointer (jobs), rollover, and immediate publish (no draft step)
    pub_rc = 0
    if not rehearsal:
        if collection == "jobs":
            ptr_rc, _ = _run_step("3a. Register Jobs pointer", [sys.executable, "-m", "editor", "pointer", "--build", build_id], env, log_path, dry_run=dry_run)
            if ptr_rc != 0:
                print(f"STOP: could not register build {build_id} with the editor. See {log_path}", file=sys.stderr)
                return ptr_rc
        _run_step("3b. Rollover story", [sys.executable, "-m", "editor", "rollover", "--page", collection], env, log_path, dry_run=dry_run)
        pub_rc, _ = _run_step("3c. Publish graphics", [sys.executable, "-m", "editor", "publish-graphics", "--page", collection], env, log_path, dry_run=dry_run)
        if pub_rc != 0:
            print(f"STOP: publish-graphics failed for {collection}. See {log_path}", file=sys.stderr)
            return pub_rc

    # 4. Optional preview
    if not skip_preview:
        prev_sh = ROOT / "collections" / collection / "scripts" / "preview.sh"
        prev_r = ROOT / "collections" / collection / "scripts" / "preview.R"
        if prev_sh.is_file():
            _run_step("4. Assemble preview", [str(prev_sh)], env, log_path, dry_run=dry_run)
        elif prev_r.is_file():
            _run_step("4. Assemble preview", ["Rscript", str(prev_r), "--build-id", build_id], env, log_path, dry_run=dry_run)

    # 5. Downstream non-rehearsal hooks (Lab, wage-price question, stale questions)
    lab_updated = False
    lab_failed = False
    if not rehearsal and cfg["lab"]:
        lab_cmd = ["Rscript", f"content/lab/{cfg['lab']}/scripts/update.R", "--collection", collection, "--run-id", run_id]
        lrc, _ = _run_step(f"5a. Update {cfg['lab']} artifact", lab_cmd, env, log_path, dry_run=dry_run)
        if lrc == 0:
            lab_updated = True
            lpub_rc, _ = _run_step(f"5a'. Publish {cfg['lab']}", [sys.executable, "-m", "editor", "lab", "publish", cfg["lab"]], env, log_path, dry_run=dry_run)
            if lpub_rc != 0:
                lab_failed = True
        else:
            lab_failed = True
            print(f"WARNING: collection build succeeded, but {cfg['lab']} update failed (exit {lrc}).")

    if not rehearsal and cfg["wageprices"]:
        _run_step("5b. Refresh wage-price question", [sys.executable, "collections/wageprices/scripts/build.py", "--refresh"], env, log_path, dry_run=dry_run)

    if not rehearsal and cfg["labormarket"]:
        _run_step("5b'. Rebuild labor-market wages-vs-CPI", [sys.executable, "collections/labormarket/scripts/build.py"], env, log_path, dry_run=dry_run)

    if not rehearsal and cfg["aieffects"]:
        _run_step("5b''. Rebuild AI-effects misses", ["Rscript", "collections/aieffects/scripts/build.R"], env, log_path, dry_run=dry_run)

    q_failed = False
    if not rehearsal and refresh_questions:
        qrc, _ = _run_step("5c. Refresh stale questions", [sys.executable, "-m", "editor", "questions", "refresh", "--all-stale"], env, log_path, dry_run=dry_run)
        if qrc != 0:
            q_failed = True
            print("WARNING: one or more questions were refused during refresh (see above).")

    missing_assets = [] if dry_run else _missing_asset_refs(ROOT / "public")
    if missing_assets:
        print("WARNING: missing asset reference(s) in public/:", file=sys.stderr)
        for m in missing_assets:
            print(f"  - {m}", file=sys.stderr)

    # 6. End-of-run summary
    built_n = len(re.findall(r": built\b", b_out))
    pending_n = len(re.findall(r": (?:PENDING|HELD)\b", b_out))
    report_path = ROOT / "collections" / collection / "work" / "builds" / build_id / "report.md"

    print("\n================ RELEASE SUMMARY ================")
    print(f"Collection: {collection} ({reference_month})  |  Run: {run_id}  |  Build: {build_id}")
    if not dry_run and (built_n or pending_n):
        print(f"Charts:     {built_n} built, {pending_n} pending/held")
    if report_path.is_file():
        print(f"Report:     {report_path.relative_to(ROOT)}")
    print(f"Log:        {log_path.relative_to(ROOT)}")
    if lab_updated and cfg["lab"]:
        print(f"Lab:        {cfg['lab']} updated and published")
    if collection == "jobs":
        print(f"Pass 2:     collections/jobs/scripts/release_flatfiles.sh {reference_month}")
    print(f"Writeup:    python3 -m editor --open {collection}")
    print("=================================================")
    return 1 if (lab_failed or q_failed or missing_assets) else 0


def print_status() -> int:
    from . import registry, service
    env = load_env()
    pages, _ = registry.load()
    rel_idx_path = ROOT / "public" / "releases" / "index.json"
    rel_idx = json.loads(rel_idx_path.read_text()) if rel_idx_path.is_file() else {"collections": {}}
    colls = rel_idx.get("collections", {})

    print("Working Macro — Release Status")
    print("Credentials:", ", ".join(f"{k}={'set' if env.get(k) else 'MISSING'}" for k in ("BLS_KEY", "BLS_CONTACT_EMAIL")))
    print()
    print(f"{'Collection':12} {'Published':12} {'Local latest':14} {'Needs':20}")
    print("-" * 62)
    for name, cfg in COLLECTIONS.items():
        pub = (colls.get(name) or {}).get("latest") or "none"
        latest_file = ROOT / "collections" / name / "work" / "latest.txt"
        loc = "-"
        if latest_file.is_file():
            m = re.search(r"(?:ref|reference_month)=(\d{4}-\d{2})", latest_file.read_text())
            if m:
                loc = m.group(1)
        needs = ", ".join(cfg["needs"]) or "(public)"
        print(f"{name:12} {pub:12} {loc:14} {needs:20}")

    stale = service.stale_questions(pages)
    print()
    if stale:
        print(f"Stale questions ({len(stale)}): {', '.join(stale)}")
        print("  Run: python3 -m editor questions refresh --all-stale")
    else:
        print("Questions: all published questions match their newest local builds.")
    return 0
