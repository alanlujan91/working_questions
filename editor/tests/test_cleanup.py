"""Tests for scripts/cleanup.py: dry-run default, protected refs, lock_dir chmod, and real-run safety."""
from __future__ import annotations

import json
import os
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import cleanup  # noqa: E402


def _write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")


def _lock_tree(path: Path) -> None:
    for cur, _dirs, files in os.walk(path, topdown=False):
        cp = Path(cur)
        for fn in files:
            os.chmod(cp / fn, 0o444)
        os.chmod(cp, 0o555)


def _unlock_tree(path: Path) -> None:
    if not path.exists():
        return
    os.chmod(path, 0o755)
    for cur, dirs, files in os.walk(path, topdown=True):
        cp = Path(cur)
        os.chmod(cp, 0o755)
        for d in dirs:
            os.chmod(cp / d, 0o755)
        for fn in files:
            os.chmod(cp / fn, 0o644)


class CleanupTests(unittest.TestCase):
    def _make_fake_repo(self, tmp: Path) -> Path:
        _write(tmp / "collections" / "dependencies.yml", "# stub\n")
        # Collection A: 1 real run, 1 unreferenced rehearsal, 1 test-referenced rehearsal, 1 prior_run rehearsal, 1 old staging
        runs = tmp / "collections" / "gdp" / "data" / "runs"
        _write(runs / "run-20261101T000000Z-1111" / "manifest.json", json.dumps({"rehearsal": False}))
        _write(runs / "run-20261102T000000Z-2222" / "manifest.json", json.dumps({"rehearsal": True, "reference_month": "2026-10"}))
        _write(runs / "run-20261103T000000Z-3333" / "manifest.json", json.dumps({"rehearsal": True}))
        _write(runs / "run-20261104T000000Z-4444" / "manifest.json", json.dumps({"rehearsal": True}))
        _write(runs / "run-20261107T000000Z-7777" / "manifest.json", json.dumps({"rehearsal": True}))
        _write(runs / "run-20261105T000000Z-5555" / "data.txt", "no manifest")
        _write(runs / ".staging-run-20261106T000000Z-6666" / "tmp.txt", "stale staging")
        old_ts = time.time() - 7200
        os.utime(runs / ".staging-run-20261106T000000Z-6666", (old_ts, old_ts))

        # Protect 3333 via test fixture, 4444 via chart YAML prior_run, and 7777 via content/**/manifest.json only
        _write(tmp / "collections" / "gdp" / "tests" / "run_tests.R", 'FIX <- "run-20261103T000000Z-3333"\n')
        _write(tmp / "collections" / "gdp" / "charts" / "c.yml", "params:\n  prior_run: run-20261104T000000Z-4444\n")
        _write(tmp / "content" / "releases" / "gdp" / "2026-09" / "build" / "manifest.json", json.dumps({"run": "run-20261107T000000Z-7777"}))

        # Builds: 4 builds, keep 2 -> oldest 2 eligible unless referenced
        builds = tmp / "collections" / "gdp" / "work" / "builds"
        for i in range(1, 5):
            _write(builds / f"build-2026110{i}T000000Z-aaa{i}" / "manifest.json", "{}")
        _write(tmp / "collections" / "gdp" / "work" / "latest.txt", "run=run-20261101T000000Z-1111 build=build-20261101T000000Z-aaa1\n")

        # Lock the unreferenced rehearsal run read-only like lock_dir()
        _lock_tree(runs / "run-20261102T000000Z-2222")
        return tmp

    def test_dry_run_protects_real_runs_and_references(self):
        with tempfile.TemporaryDirectory() as td:
            root = self._make_fake_repo(Path(td))
            try:
                cands = cleanup.find_candidates(root, rehearsals=True, old_builds=True, staging=True, keep_builds=2)
                names = {c["path"].name for c in cands}
                self.assertEqual(
                    names,
                    {
                        "run-20261102T000000Z-2222",
                        ".staging-run-20261106T000000Z-6666",
                        "build-20261102T000000Z-aaa2",
                    },
                )
                # Real run, missing-manifest run, test-referenced, prior_run-referenced, and latest.txt build are all untouched
                self.assertTrue((root / "collections/gdp/data/runs/run-20261101T000000Z-1111").exists())
                self.assertTrue((root / "collections/gdp/data/runs/run-20261102T000000Z-2222").exists())
                self.assertTrue((root / "collections/gdp/data/runs/run-20261107T000000Z-7777").exists())
            finally:
                _unlock_tree(root)

    def test_apply_deletes_locked_rehearsal_and_old_build_safely(self):
        with tempfile.TemporaryDirectory() as td:
            root = self._make_fake_repo(Path(td))
            try:
                cands = cleanup.find_candidates(root, rehearsals=True, old_builds=True, staging=True, keep_builds=2)
                for c in cands:
                    cleanup.unlock_and_remove(c["path"], root)
                self.assertFalse((root / "collections/gdp/data/runs/run-20261102T000000Z-2222").exists())
                self.assertFalse((root / "collections/gdp/data/runs/.staging-run-20261106T000000Z-6666").exists())
                self.assertFalse((root / "collections/gdp/work/builds/build-20261102T000000Z-aaa2").exists())
                self.assertTrue((root / "collections/gdp/data/runs/run-20261101T000000Z-1111").exists())
                self.assertTrue((root / "collections/gdp/data/runs/run-20261103T000000Z-3333").exists())
                self.assertTrue((root / "collections/gdp/data/runs/run-20261104T000000Z-4444").exists())
                self.assertTrue((root / "collections/gdp/data/runs/run-20261107T000000Z-7777").exists())
                self.assertTrue((root / "collections/gdp/work/builds/build-20261101T000000Z-aaa1").exists())
                # Attempting to remove a non-rehearsal run directly must raise
                with self.assertRaises(ValueError):
                    cleanup.unlock_and_remove(root / "collections/gdp/data/runs/run-20261101T000000Z-1111", root)
            finally:
                _unlock_tree(root)


if __name__ == "__main__":
    unittest.main()
