"""Tests for scripts/local_data.py: inventory, search, multi-series extraction, and rehearsal skipping."""
from __future__ import annotations

import csv
import io
import json
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import local_data  # noqa: E402


class LocalDataUnitTests(unittest.TestCase):
    def test_resolve_run_skips_rehearsal_and_incomplete_and_prefers_latest(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "collections").mkdir(parents=True)
            (root / "collections" / "dependencies.yml").write_text("# stub\n")
            runs = root / "collections" / "jobs" / "data" / "runs"
            (runs / ".staging-run-20261205T000000Z-aaaa").mkdir(parents=True)
            for rid, body in [
                ("run-20261201T000000Z-1111", {"status": "complete", "rehearsal": False}),
                ("run-20261202T000000Z-2222", {"status": "partial", "rehearsal": False}),
                ("run-20261203T000000Z-3333", {"status": "complete", "rehearsal": True}),
            ]:
                d = runs / rid
                d.mkdir(parents=True)
                (d / "manifest.json").write_text(json.dumps(body))

            res = local_data.resolve_run(root, "jobs")
            self.assertIsNotNone(res)
            self.assertEqual(res["id"], "run-20261201T000000Z-1111")

            # latest.txt pointing to a rehearsal run is skipped in favor of complete non-rehearsal
            lt = root / "collections" / "jobs" / "work" / "latest.txt"
            lt.parent.mkdir(parents=True)
            lt.write_text("run=run-20261203T000000Z-3333\n")
            res2 = local_data.resolve_run(root, "jobs")
            self.assertEqual(res2["id"], "run-20261201T000000Z-1111")

    def test_live_repo_inventory_find_and_extract(self):
        inv = local_data.build_inventory(ROOT)
        colls = {item["collection"]: item for item in inv}
        for req in ("jobs", "cpi", "pce", "gdp", "jolts", "eci", "productivity", "inflation", "rates", "affordability", "ipums"):
            self.assertIn(req, colls)
        self.assertIn("lab/labor-share", colls)

        # Find queries
        hits_unrate = local_data.find_series(ROOT, "UNRATE")
        self.assertTrue(any(h["series_id"] == "LNS14000000" for h in hits_unrate))
        self.assertTrue(any(h["collection"] == "inflation" and h["series_id"] == "UNRATE" for h in hits_unrate))

        hits_dur = local_data.find_series(ROOT, "unemployment duration")
        self.assertTrue(any(h["series_id"] in ("LNS13008275", "LNS13008276") for h in hits_dur))

        hits_pce = local_data.find_series(ROOT, "PCEPILFE")
        self.assertTrue(any(h["collection"] == "pce" and h["series_id"] == "DPCCRG" for h in hits_pce))

        # Extract UNRATE (from inflation 1948+) and UEMPMEAN (from jobs 1967+)
        rows = local_data.extract_series(ROOT, ["UEMPMEAN"], date_from="1967-01-01")
        self.assertGreater(len(rows), 600)
        self.assertEqual(rows[0]["series_id"], "LNS13008275")

        rows_multi = local_data.extract_series(ROOT, ["UNRATE", "DPCCRG"], date_from="2020-01-01", date_to="2026-09-01")
        sids = {r["series_id"] for r in rows_multi}
        self.assertIn("LNS14000000", sids)
        self.assertIn("DPCCRG", sids)

        # Check CLI CSV output parses cleanly
        buf = io.StringIO()
        w = csv.DictWriter(buf, fieldnames=["series_id", "alias", "collection", "run_id", "date", "value", "label"])
        w.writeheader()
        w.writerows(rows_multi[:5])
        parsed = list(csv.DictReader(io.StringIO(buf.getvalue())))
        self.assertEqual(len(parsed), 5)

    def test_rates_mixed_zip_and_build_csv_no_silent_drop(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "collections").mkdir(parents=True)
            (root / "collections" / "dependencies.yml").write_text("# stub\n")
            dl = root / "collections" / "rates" / "work" / "downloads"
            dl.mkdir(parents=True)
            with zipfile.ZipFile(dl / "rates-20261216.zip", "w") as zf:
                zf.writestr("fred_yields.csv", "observation_date,DGS10,T10YIE\n2026-12-01,4.15,2.30\n")
            slope_csv = root / "collections" / "rates" / "work" / "builds" / "build-20261216T000000Z-aaaa" / "charts" / "rates-slope" / "data.csv"
            slope_csv.parent.mkdir(parents=True)
            slope_csv.write_text("date,s102\n2026-12-01,0.12\n", encoding="utf-8")

            rows = local_data.extract_series(root, ["DGS10", "T10YIE", "s102"], collection="rates")
            by_id = {r["series_id"]: r["value"] for r in rows}
            self.assertEqual(set(by_id.keys()), {"DGS10", "be10", "s102"})
            self.assertAlmostEqual(by_id["DGS10"], 4.15)
            self.assertAlmostEqual(by_id["be10"], 2.30)
            self.assertAlmostEqual(by_id["s102"], 0.12)


if __name__ == "__main__":
    unittest.main()
