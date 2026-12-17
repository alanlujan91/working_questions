#!/usr/bin/env python3
"""Safe disk-hygiene tool for Working Questions.

Defaults strictly to --dry-run (never deletes anything unless --apply is passed).
Never deletes real release runs (rehearsal != true) or anything under content/lab/labor-share/runs/.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import stat
import time
from pathlib import Path

ID_PATTERN = re.compile(r"\b(?:run|revrun|build)-\d{8}T\d{6}Z-[0-9a-f]{4}\b")


def find_repo_root(start: Path | None = None) -> Path:
    cur = (start or Path(__file__).resolve()).resolve()
    for p in [cur, *cur.parents]:
        if (p / "collections" / "dependencies.yml").is_file():
            return p
    raise RuntimeError("Repository root not found")


def dir_size(path: Path) -> int:
    total = 0
    for root, _dirs, files in os.walk(path):
        for fn in files:
            fp = Path(root) / fn
            try:
                total += fp.lstat().st_size
            except OSError:
                pass
    return total


def fmt_bytes(n: int) -> str:
    val = float(n)
    for unit in ("B", "KB", "MB", "GB"):
        if val < 1024.0 or unit == "GB":
            return f"{val:.1f} {unit}" if unit != "B" else f"{int(val)} B"
        val /= 1024.0
    return f"{n} B"


def collect_protected_ids(root: Path) -> set[str]:
    """Scan latest pointers, published editions, chart YAMLs (prior_run), and test suites for referenced IDs."""
    protected: set[str] = set()
    scan_paths: list[Path] = []

    collections_dir = root / "collections"
    if collections_dir.is_dir():
        for cdir in collections_dir.iterdir():
            if not cdir.is_dir() or cdir.name.startswith("_"):
                continue
            for rel in ("work/latest.txt", "work/released.json"):
                p = cdir / rel
                if p.is_file():
                    scan_paths.append(p)
            for sub in ("charts", "tests"):
                sdir = cdir / sub
                if sdir.is_dir():
                    for f in sdir.rglob("*"):
                        if f.is_file() and f.suffix in (".yml", ".yaml", ".R", ".r", ".py", ".json", ".txt"):
                            scan_paths.append(f)

    content_dir = root / "content"
    if content_dir.is_dir():
        for f in content_dir.rglob("*"):
            if f.is_file() and f.name in ("edition.json", "manifest.json", "lab.yml") or (
                f.is_file() and f.suffix == ".json" and "editions" in f.parts
            ):
                scan_paths.append(f)

    for p in scan_paths:
        try:
            txt = p.read_text(encoding="utf-8", errors="ignore")
        except OSError:
            continue
        protected.update(ID_PATTERN.findall(txt))
    return protected


def find_candidates(
    root: Path,
    *,
    rehearsals: bool = False,
    old_builds: bool = False,
    staging: bool = False,
    keep_builds: int = 2,
    staging_age_hours: float = 1.0,
    now: float | None = None,
) -> list[dict]:
    """Identify removable directories without touching disk."""
    protected = collect_protected_ids(root)
    now_ts = time.time() if now is None else now
    min_age_secs = max(0.0, staging_age_hours) * 3600.0
    candidates: list[dict] = []
    collections_dir = root / "collections"
    if not collections_dir.is_dir():
        return candidates

    for cdir in sorted(p for p in collections_dir.iterdir() if p.is_dir() and not p.name.startswith("_")):
        coll = cdir.name
        runs_dir = cdir / "data" / "runs"
        if runs_dir.is_dir():
            for entry in sorted(runs_dir.iterdir()):
                if not entry.is_dir():
                    continue
                if entry.name.startswith(".staging"):
                    if staging:
                        try:
                            age = now_ts - entry.stat().st_mtime
                        except OSError:
                            continue
                        if age >= min_age_secs:
                            candidates.append(
                                {
                                    "category": "staging",
                                    "collection": coll,
                                    "path": entry,
                                    "size_bytes": dir_size(entry),
                                    "reason": f"orphaned staging dir ({age / 3600:.1f}h old)",
                                }
                            )
                    continue
                if not rehearsals or entry.name in protected:
                    continue
                mf = entry / "manifest.json"
                if not mf.is_file():
                    continue
                try:
                    manifest = json.loads(mf.read_text(encoding="utf-8"))
                except (OSError, json.JSONDecodeError):
                    continue
                if manifest.get("rehearsal") is True:
                    candidates.append(
                        {
                            "category": "rehearsal",
                            "collection": coll,
                            "path": entry,
                            "size_bytes": dir_size(entry),
                            "reason": f"rehearsal run ({manifest.get('reference_month', 'unknown')})",
                        }
                    )

        builds_dir = cdir / "work" / "builds"
        if builds_dir.is_dir():
            real_builds: list[Path] = []
            for entry in sorted(builds_dir.iterdir()):
                if not entry.is_dir():
                    continue
                if entry.name.startswith(".staging"):
                    if staging:
                        try:
                            age = now_ts - entry.stat().st_mtime
                        except OSError:
                            continue
                        if age >= min_age_secs:
                            candidates.append(
                                {
                                    "category": "staging",
                                    "collection": coll,
                                    "path": entry,
                                    "size_bytes": dir_size(entry),
                                    "reason": f"orphaned build staging dir ({age / 3600:.1f}h old)",
                                }
                            )
                    continue
                if entry.name.startswith("build-"):
                    real_builds.append(entry)
            if old_builds and len(real_builds) > max(0, keep_builds):
                stale_builds = real_builds[: len(real_builds) - max(0, keep_builds)]
                for entry in stale_builds:
                    if entry.name in protected:
                        continue
                    candidates.append(
                        {
                            "category": "old_build",
                            "collection": coll,
                            "path": entry,
                            "size_bytes": dir_size(entry),
                            "reason": f"build older than newest {keep_builds}",
                        }
                    )
    return candidates


def unlock_and_remove(path: Path, repo_root: Path) -> None:
    """Safely chmod read-only locked directories (lock_dir) top-down and delete."""
    resolved = path.resolve()
    root_resolved = repo_root.resolve()
    if resolved == root_resolved or root_resolved not in resolved.parents:
        raise ValueError(f"Refusing to delete outside repository: {resolved}")
    # Extra guard: never touch non-rehearsal runs or labor-share runs
    if "labor-share" in resolved.parts and "runs" in resolved.parts:
        raise ValueError(f"Refusing to delete protected labor-share run: {resolved}")
    if resolved.parent.name == "runs" and not resolved.name.startswith(".staging"):
        mf = resolved / "manifest.json"
        data = json.loads(mf.read_text(encoding="utf-8"))
        if data.get("rehearsal") is not True:
            raise ValueError(f"Refusing to delete non-rehearsal run: {resolved}")

    def _chmod_writable(p: Path) -> None:
        try:
            mode = p.lstat().st_mode
            if stat.S_ISLNK(mode):
                return
            want = mode | stat.S_IWUSR | stat.S_IRUSR | (stat.S_IXUSR if stat.S_ISDIR(mode) else 0)
            if want != mode:
                os.chmod(p, want)
        except OSError:
            pass

    _chmod_writable(resolved)
    for cur, dirs, files in os.walk(resolved, topdown=True):
        cur_p = Path(cur)
        _chmod_writable(cur_p)
        for d in dirs:
            _chmod_writable(cur_p / d)
        for fn in files:
            _chmod_writable(cur_p / fn)
    shutil.rmtree(resolved)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Safe disk cleanup for Working Questions (dry-run by default).")
    ap.add_argument("--rehearsals", action="store_true", help="Include unreferenced rehearsal runs (manifest.rehearsal == true).")
    ap.add_argument("--old-builds", action="store_true", help="Include unreferenced builds beyond --keep-builds.")
    ap.add_argument("--staging", action="store_true", help="Include orphaned .staging-* dirs older than --staging-age-hours.")
    ap.add_argument("--keep-builds", type=int, default=2, help="Number of newest builds to keep per collection (default: 2).")
    ap.add_argument("--staging-age-hours", type=float, default=1.0, help="Minimum age in hours before removing .staging-* (default: 1.0).")
    ap.add_argument("--apply", action="store_true", help="Actually delete selected directories (default is dry-run).")
    ap.add_argument("--json", action="store_true", help="Output report as JSON.")
    args = ap.parse_args(argv)

    if not (args.rehearsals or args.old_builds or args.staging):
        args.rehearsals = True
        args.old_builds = True
        args.staging = True

    root = find_repo_root()
    candidates = find_candidates(
        root,
        rehearsals=args.rehearsals,
        old_builds=args.old_builds,
        staging=args.staging,
        keep_builds=args.keep_builds,
        staging_age_hours=args.staging_age_hours,
    )

    total_bytes = sum(c["size_bytes"] for c in candidates)
    mode = "apply" if args.apply else "dry-run"
    if args.apply:
        for c in candidates:
            unlock_and_remove(c["path"], root)

    if args.json:
        payload = {
            "mode": mode,
            "count": len(candidates),
            "total_bytes": total_bytes,
            "items": [
                {
                    "category": c["category"],
                    "collection": c["collection"],
                    "path": str(c["path"].relative_to(root)),
                    "size_bytes": c["size_bytes"],
                    "reason": c["reason"],
                }
                for c in candidates
            ],
        }
        print(json.dumps(payload, indent=2))
    else:
        print(f"Cleanup ({mode}): {len(candidates)} item(s), {fmt_bytes(total_bytes)} total")
        for c in candidates:
            rel = c["path"].relative_to(root)
            print(f"  [{c['category']:9s}] {fmt_bytes(c['size_bytes']):>9s}  {rel}  ({c['reason']})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
