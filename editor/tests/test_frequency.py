"""A page may carry `frequency: quarterly` (default monthly). The registry validates it, the code that writes public/releases/index.json carries it for
every collection, and nothing else in index.json changes for a monthly collection."""
import json, sys, tempfile, unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from editor import editions, registry

PAGES = """
collections: {a: {}, q: {}}
pages:
  - {id: a, title: Monthly A, kind: update, route: releases/a, story: content/releases/a/story.md, collections: [a]}
  - {id: q, title: Quarterly Q, kind: update, route: releases/q, story: content/releases/q/story.md, collections: [q], frequency: quarterly}
"""


def publish_fixture(root: Path, slug: str, months: list):
    for m in months:
        d = root / "releases" / slug / m; d.mkdir(parents=True)
        (d / "status.json").write_text(json.dumps({"published_at": f"{m}-15T12:00:00Z"}))


class FrequencyTests(unittest.TestCase):
    def setUp(self):
        self.t = tempfile.TemporaryDirectory(); self.root = Path(self.t.name)

    def tearDown(self):
        self.t.cleanup()

    def load(self, text):
        p = self.root / "pages.yml"; p.write_text(text); return registry.load(p, self.root)[0]

    def test_registry_default_is_monthly_and_quarterly_is_read(self):
        pages = self.load(PAGES)
        self.assertEqual(pages["a"].frequency, "monthly"); self.assertEqual(pages["q"].frequency, "quarterly")

    def test_registry_rejects_an_unknown_frequency(self):
        with self.assertRaisesRegex(ValueError, "frequency must be one of"):
            self.load(PAGES.replace("quarterly}", "weekly}"))

    def test_index_json_default_and_quarterly(self):
        pub = self.root / "public"; publish_fixture(pub, "a", ["2026-09", "2026-10"]); publish_fixture(pub, "q", ["2026-09"])
        pages = self.load(PAGES)
        out = editions.refresh_indexes(pub, {"a": "Monthly A", "q": "Quarterly Q"}, {p.route.split("/")[-1]: p.frequency for p in pages.values()})
        idx = json.loads((pub / "releases" / "index.json").read_text())["collections"]
        self.assertEqual(idx["a"]["frequency"], "monthly"); self.assertEqual(idx["q"]["frequency"], "quarterly"); self.assertEqual(out, idx)
        # a monthly collection carries exactly the old fields plus the new one, in the old order
        self.assertEqual(list(idx["a"]), ["title", "latest", "last_published_at", "months", "frequency"])
        self.assertEqual({k: v for k, v in idx["a"].items() if k != "frequency"},
                         {"title": "Monthly A", "latest": "2026-10", "last_published_at": "2026-10-15T12:00:00Z", "months": ["2026-10", "2026-09"]})

    def test_a_slug_not_named_keeps_its_frequency_and_defaults_to_monthly(self):
        pub = self.root / "public"; publish_fixture(pub, "q", ["2026-09"]); publish_fixture(pub, "a", ["2026-10"])
        editions.refresh_indexes(pub, None, {"q": "quarterly"})
        editions.refresh_indexes(pub, None, None)                                                   # a later call that names nothing keeps what index.json already says
        idx = json.loads((pub / "releases" / "index.json").read_text())["collections"]
        self.assertEqual((idx["q"]["frequency"], idx["a"]["frequency"]), ("quarterly", "monthly"))

    def test_real_pages(self):
        pages = registry.load()[0]
        self.assertEqual({k: v.frequency for k, v in pages.items() if v.kind == "update"}, {"jobs": "monthly", "cpi": "monthly", "pce": "monthly", "jolts": "monthly", "gdp": "quarterly", "eci": "quarterly", "productivity": "quarterly", "ipums": "monthly"})


if __name__ == "__main__":
    unittest.main()
