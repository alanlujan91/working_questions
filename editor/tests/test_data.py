"""Build selection, pointer validation, effective-edition review marking, and staged publish. Synthetic fixtures; the publish
tests also use the real October build when it is present locally (skipped on a clean clone)."""
import hashlib, json, shutil, sys, tempfile, unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from editor.adapters import jobs

REAL_ROOT = Path(__file__).resolve().parents[2]


def mk_build(root: Path, bid, run, month, *, status="complete", note=None, run_status="complete", spec=None, corrupt=False):
    b = root / "collections/jobs/work/builds" / bid; (b / "charts/a").mkdir(parents=True)
    (b / "charts/a/spec.json").write_text(json.dumps(spec or {"title": "A"}))
    (b / "manifest.json").write_text(json.dumps({"build_id": bid, "run_id": run, "run_status": status, "run_note": note, "built_at": "2026-11-0%sT00:00:00Z" % bid[-1], "results": {}}))
    lines = [f"{hashlib.sha256((b / n).read_bytes()).hexdigest()} {n}" for n in ("manifest.json", "charts/a/spec.json")]
    (b / "SHA256SUMS").write_text("\n".join(lines) + "\n")
    if corrupt: (b / "charts/a/spec.json").write_text("{}")
    r = root / "collections/jobs/data/runs" / run; r.mkdir(parents=True, exist_ok=True)
    (r / "manifest.json").write_text(json.dumps({"status": run_status, "reference_month": month}))


def bid(n): return f"build-20261106T00000{n}Z-aaa{n}"
def rid(n): return f"run-20261106T00000{n}Z-bbb{n}"


class SelectionTests(unittest.TestCase):
    def setUp(self): self.t = tempfile.TemporaryDirectory(); self.root = Path(self.t.name)
    def tearDown(self): self.t.cleanup()

    def test_newest_reference_month_wins_over_build_time_and_rehearsal_is_rejected(self):
        mk_build(self.root, bid(1), rid(1), "2026-10"); mk_build(self.root, bid(2), rid(2), "2026-09")
        mk_build(self.root, bid(3), rid(3), "2026-11", note="REHEARSAL: not a release"); mk_build(self.root, bid(4), rid(4), "2026-11", run_status="partial", status="partial")
        self.assertEqual(jobs.resolve_build(self.root).build_id, bid(1))

    def test_corrupt_hash_missing_manifest_and_no_eligible_build(self):
        mk_build(self.root, bid(1), rid(1), "2026-10", corrupt=True)
        with self.assertRaises(jobs.BuildError): jobs.resolve_build(self.root)
        with self.assertRaises(jobs.BuildError): jobs.validate_build("build-20261106T000009Z-aaa9", self.root)

    def test_stale_or_absolute_pointer_falls_back_to_scan_with_a_note(self):
        mk_build(self.root, bid(1), rid(1), "2026-10")
        (self.root / "collections/jobs/work").mkdir(parents=True, exist_ok=True)
        (self.root / "collections/jobs/work/released.json").write_text(json.dumps({"build": "/Users/old/Dashboard_project/jobs/work/builds/x", "run": "r", "reference_month": "2026-10"}))
        ref = jobs.resolve_build(self.root); self.assertEqual((ref.build_id, ref.source), (bid(1), "scan")); self.assertTrue(ref.notes)

    def test_valid_pointer_is_used_and_must_agree_with_manifests(self):
        mk_build(self.root, bid(1), rid(1), "2026-10"); jobs.write_pointer(bid(1), self.root)
        self.assertEqual(jobs.resolve_build(self.root).source, "pointer")
        p = self.root / "collections/jobs/work/released.json"; d = json.loads(p.read_text()); d["reference_month"] = "2026-12"; p.write_text(json.dumps(d))
        self.assertEqual(jobs.resolve_build(self.root).source, "scan")

    def test_no_regression_below_minimum_month(self):
        mk_build(self.root, bid(1), rid(1), "2026-10")
        with self.assertRaises(jobs.BuildError): jobs.resolve_build(self.root, min_reference_month="2026-11")

    def test_pointer_refuses_rehearsal(self):
        mk_build(self.root, bid(1), rid(1), "2026-10", note="REHEARSAL")
        with self.assertRaises(jobs.BuildError): jobs.write_pointer(bid(1), self.root)


class EditionTests(unittest.TestCase):
    def test_same_month_rebuild_marks_changed_headlines_for_review_and_keeps_curated_file(self):
        import yaml
        with tempfile.TemporaryDirectory() as t:
            root = Path(t)
            mk_build(root, bid(1), rid(1), "2026-10", spec={"title": "old"}); mk_build(root, bid(2), rid(2), "2026-10", spec={"title": "NEW"})
            (root / "collections/jobs/work/builds" / bid(1) / "charts/b").mkdir(); (root / "collections/jobs/work/builds" / bid(2) / "charts/b").mkdir()
            for b in (1, 2): (root / "collections/jobs/work/builds" / bid(b) / "charts/b/spec.json").write_text('{"same":1}')
            ed = root / "collections/jobs/work/editions"; ed.mkdir(parents=True)
            cur = {"release_id": "jobs-2026-10", "build_id": bid(1), "run_id": rid(1), "status": "draft", "charts": [
                {"id": "a", "headline": "H-a", "headline_status": "accepted"}, {"id": "b", "headline": "H-b", "headline_status": "accepted"}]}
            (ed / "jobs-2026-10.yml").write_text(yaml.safe_dump(cur)); before = (ed / "jobs-2026-10.yml").read_text()
            ref = jobs.resolve_build(root)
            self.assertEqual(ref.build_id, bid(2)); self.assertTrue(ref.edition and ".editor-work" in ref.edition)
            eff = yaml.safe_load(Path(ref.edition).read_text()); st = {c["id"]: c["headline_status"] for c in eff["charts"]}
            self.assertEqual(st, {"a": "proposed", "b": "accepted"})        # figures changed for a only
            self.assertEqual(eff["build_id"], bid(2)); self.assertEqual((ed / "jobs-2026-10.yml").read_text(), before)

    def test_month_rollover_uses_neutral_titles_and_says_so(self):
        with tempfile.TemporaryDirectory() as t:
            root = Path(t); mk_build(root, bid(1), rid(1), "2026-11")
            (root / "collections/jobs/work/editions").mkdir(parents=True)
            (root / "collections/jobs/work/editions/jobs-2026-10.yml").write_text("release_id: jobs-2026-10\nbuild_id: x\ncharts: []\n")
            ref = jobs.resolve_build(root); self.assertIsNone(ref.edition)


@unittest.skipUnless((REAL_ROOT / "collections/jobs/work/builds/build-20261106T133612Z-967a/manifest.json").exists(), "real October build not present")
class PublishTests(unittest.TestCase):
    def setUp(self):
        from editor import registry, service
        self.service = service; self.page = registry.load()[0]["jobs"]
        self.t = tempfile.TemporaryDirectory(); self.tmp = Path(self.t.name)
        from editor import assemble
        (self.tmp / "public/site/vendor").mkdir(parents=True)                       # published pages load d3 and Plot from here
        for n, src in assemble.VENDOR_FILES: shutil.copyfile(src, self.tmp / "public/site/vendor" / n)
        self.refs = {"jobs": jobs.resolve_build()}
        self.month = self.refs["jobs"].reference_month
        self.text = "Intro.\n\n{{chart jobs/jobs-unemployment-rate window=12m}}\n\n{{chart jobs/jobs-unemployment-rate}}\n"
    def tearDown(self): self.t.cleanup()

    def publish(self, text=None, rev="rev1", **kw):
        return self.service.publish(self.page, text or self.text, self.refs, rev, self.tmp / "stage", self.tmp / "public", self.tmp / "content", **kw)

    def month_dir(self): return self.tmp / "public/releases/jobs" / self.month

    def test_publish_is_published_mode_and_writes_status(self):
        rec = self.publish(); out = self.month_dir()
        idx = (out / "index.html").read_text()
        self.assertNotIn("DRAFT preview", idx); self.assertNotIn('name="robots"', idx)
        self.assertEqual(idx.count('class="mount" data-occ='), 2)
        self.assertIn('href="../../../assets/', idx); self.assertIn('src="../../../site/vendor/d3-7.9.0.min.js"', idx)   # shared assets, vendor libraries straight from site/
        self.assertFalse((out / "assets").exists())
        st = json.loads((out / "status.json").read_text()); self.assertEqual((st["state"], st["reference_month"]), ("published", self.month))
        self.assertEqual(st["content_hash"], hashlib.sha256((out / "index.html").read_bytes()).hexdigest())
        self.assertEqual(st, rec)

    def test_publish_freezes_the_edition_and_updates_the_indexes(self):
        from editor.adapters.base import verify_hashes
        self.publish(); fz = self.tmp / "content/releases/jobs" / self.month
        self.assertEqual((fz / "story.md").read_text(), self.text)
        ed = json.loads((fz / "edition.json").read_text()); self.assertEqual((ed["reference_month"], ed["build_id"], ed["collection"]), (self.month, self.refs["jobs"].build_id, "jobs"))
        verify_hashes(fz / "build")                                              # fresh SHA256SUMS over exactly the copied files
        self.assertTrue((fz / "build/manifest.json").is_file()); self.assertTrue(any((fz / "build/charts").iterdir()))
        pub = self.tmp / "public/releases"
        idx = json.loads((pub / "index.json").read_text())["collections"]["jobs"]
        self.assertEqual((idx["latest"], idx["months"]), (self.month, [self.month]))
        d = (pub / "jobs/index.html").read_text()                                      # the newest month itself, re-homed one level up: no redirect
        self.assertNotIn("http-equiv", d); self.assertIn('data-edition-root="1"', d); self.assertIn(f'data-edition-current="{self.month}"', d)
        self.assertNotIn("../../../", d); self.assertIn('href="../../assets/', d)
        page = (pub / "jobs" / self.month / "index.html").read_text()
        self.assertEqual(d, page.replace("../../../", "../../").replace('data-edition-kind=', 'data-edition-root="1" data-edition-kind=', 1))
        self.assertEqual((pub / "jobs/library.html").read_text(), (pub / "jobs" / self.month / "library.html").read_text().replace("../../../", "../../").replace('data-edition-kind=', 'data-edition-root="1" data-edition-kind=', 1))
        self.assertNotIn("Previous edition", page); self.assertNotIn("Next edition", page); self.assertNotIn("All editions", page)   # no footer edition links
        self.assertNotIn("<select", page)                                                # latest-only site: no edition dropdown or script
        self.assertNotIn("/editions.js", page)

    def test_publishing_a_month_prunes_older_months_and_omits_dropdown(self):
        old = self.tmp / "public/releases/jobs/2026-09"; old.mkdir(parents=True)
        (old / "index.html").write_text("old page"); (old / "status.json").write_text(json.dumps({"published_at": "2026-10-02T00:00:00Z"}))
        old_content = self.tmp / "content/releases/jobs/2026-09"; old_content.mkdir(parents=True); (old_content / "edition.json").write_text("{}")
        self.publish(); self.publish(self.text + "\nMore.\n", "rev2")
        self.assertFalse(old.exists())
        self.assertFalse(old_content.exists())
        for kind in ("index.html", "library.html"):
            h = (self.month_dir() / kind).read_text()
            self.assertNotIn("edition-select", h)
            self.assertNotIn("/editions.js", h)
            self.assertNotIn("Previous edition", h); self.assertNotIn("Next edition", h); self.assertNotIn("All editions", h)
        self.assertEqual(json.loads((self.tmp / "public/releases/index.json").read_text())["collections"]["jobs"]["months"], [self.month])
        self.assertIn(f'data-edition-current="{self.month}"', (self.tmp / "public/releases/jobs/index.html").read_text())

    def test_draft_output_has_no_dropdown(self):
        out = self.tmp / "draft"; self.service.render_files(self.page, self.text, out, mode="draft", refs=self.refs)
        for n in ("index.html", "library.html"):
            h = (out / n).read_text(); self.assertNotIn("edition-select", h); self.assertNotIn("data-edition", h); self.assertNotIn("editions.js", h)

    def test_rebuild_site_regenerates_pages_from_the_frozen_edition_alone(self):
        self.publish(); out = self.month_dir()
        before = {n: (out / n).read_bytes() for n in ("index.html", "library.html", "status.json")}
        (self.tmp / "public/assets/0123456789").mkdir()                               # an asset directory no page references
        res = self.service.rebuild_site({"jobs": self.page}, self.tmp / "public", self.tmp / "content")
        self.assertEqual(res["rebuilt"], [f"jobs/{self.month}"]); self.assertEqual(res["pruned_assets"], ["0123456789"])
        for n, b in before.items(): self.assertEqual((out / n).read_bytes(), b, n)    # reproducible: times come from edition.json, not the clock

    def test_failed_publish_leaves_previous_page_and_assets_usable(self):
        self.publish(); out = self.month_dir()
        before = {p.name: p.read_bytes() for p in (out).iterdir() if p.is_file()}
        with self.assertRaises(RuntimeError):
            self.publish(self.text + "\nMore.\n", "rev2", _fail_before_entry=True)
        self.assertEqual(before["index.html"], (out / "index.html").read_bytes()); self.assertEqual(before["status.json"], (out / "status.json").read_bytes())
        ver = json.loads((out / "status.json").read_text())["assets"]; self.assertTrue((self.tmp / "public/assets" / ver / "renderer.js").exists())
        self.assertFalse(list((self.tmp / "stage").glob("*")))                   # staging cleaned up


if __name__ == "__main__":
    unittest.main()
