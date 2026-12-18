"""Generalized resolver and publish-path optimizations: patch_only parity, 0-chart skip, resolved reuse, and publish_direct."""
import copy
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from editor import editions, registry, server, service
from editor.adapters.base import BuildError, BuildRef

ROOT = Path(__file__).resolve().parents[2]


class PatchOnlyResolverTests(unittest.TestCase):
    def _legacy_resolve(self, coll: str, ref, placements: list) -> dict:
        bdir = service.ADAPTERS[coll].build_dir(ref)
        with tempfile.TemporaryDirectory() as td:
            req, out = Path(td) / "req.json", Path(td) / "out.json"
            req.write_text(json.dumps({
                "build_id": ref.build_id,
                "build_dir": str(bdir),
                "reference_month": ref.reference_month,
                "edition": ref.edition,
                "library": False,
                "chartbook": False,
                "placements": placements,
            }))
            r = subprocess.run(
                ["Rscript", str(ROOT / "collections/_shared/scripts/resolve.R"), "--collection", coll, "--request", str(req), "--out", str(out)],
                capture_output=True, text=True, cwd=ROOT,
            )
            self.assertEqual(r.returncode, 0, r.stderr)
            return json.loads(out.read_text())

    def test_patch_only_matches_legacy_for_inflation_and_jobs(self):
        for coll, placements in (
            ("inflation", [
                {"occurrence": "o1", "chart_id": "inflation-breadth", "window": "5y"},
                {"occurrence": "o2", "chart_id": "inflation-breadth", "window": None},
                {"occurrence": "o3", "chart_id": "inflation-cpi-pce-gap", "window": None},
            ]),
            ("jobs", [
                {"occurrence": "o1", "chart_id": "jobs-unemployment-rate", "window": "dec2024"},
                {"occurrence": "o2", "chart_id": "jobs-payroll-revisions", "window": None},
            ]),
        ):
            try:
                ref = service.ADAPTERS[coll].resolve_build()
            except BuildError:
                self.skipTest(f"no build for {coll}")
            patched = service.ADAPTERS[coll].run_resolver(ref, placements)
            legacy = self._legacy_resolve(coll, ref, placements)
            self.assertEqual(patched["results"], legacy["results"], f"mismatch for {coll}")
            self.assertEqual(patched["edition_id"], legacy.get("edition_id"))
            self.assertEqual(patched["edition_status"], legacy.get("edition_status"))


class ResolvePageOptimizationTests(unittest.TestCase):
    def test_skips_run_resolver_for_zero_chart_collections_and_preserves_metadata(self):
        pages, _ = registry.load()
        page = pages["inflation-control"]
        text = "{{chart inflation/inflation-measures}}\n"
        refs = {c: service.ADAPTERS[c].resolve_build() for c in page.collections}

        called = []
        orig_inflation = service.ADAPTERS["inflation"].run_resolver
        with mock.patch.object(service.ADAPTERS["inflation"], "run_resolver", side_effect=lambda *a, **kw: (called.append("inflation"), orig_inflation(*a, **kw))[1]), \
             mock.patch.object(service.ADAPTERS["cpi"], "run_resolver", side_effect=AssertionError("cpi should not run")), \
             mock.patch.object(service.ADAPTERS["pce"], "run_resolver", side_effect=AssertionError("pce should not run")), \
             mock.patch.object(service.ADAPTERS["rates"], "run_resolver", side_effect=AssertionError("rates should not run")):
            r = service.resolve_page(page, text, refs)

        self.assertEqual(called, ["inflation"])
        self.assertEqual(tuple(r["builds"].keys()), tuple(page.collections))
        self.assertEqual([s["collection"] for s in r["sources"]], list(page.collections))
        self.assertEqual(r["resolved"]["o1"]["status"], "built")

    def test_reusing_resolved_avoids_re_resolving_and_does_not_mutate_caller_data(self):
        pages, _ = registry.load()
        page = pages["inflation-control"]
        text = service.read_story(page)
        refs = {c: service.ADAPTERS[c].resolve_build() for c in page.collections}
        resolved = service.resolve_page(page, text, refs)
        snapshot = copy.deepcopy(resolved["resolved"])

        with tempfile.TemporaryDirectory() as td, \
             mock.patch.object(service, "resolve_page", side_effect=AssertionError("should not re-resolve")):
            td = Path(td)
            self.assertEqual(service.publish_problems(page, text, refs, resolved=resolved), [])
            pub = td / "public"; content = td / "content"
            (content / "questions" / "inflation-control").mkdir(parents=True)
            (content / "questions" / "questions.yml").write_text("questions: []\n")
            service.render_files(page, text, td / "stage", mode="published", refs=refs, published_at="2026-12-18T12:00:00Z", public_root=pub, content_root=content, resolved=resolved)

        self.assertEqual(resolved["resolved"], snapshot)


class PublishDirectTests(unittest.TestCase):
    def setUp(self):
        self.t = tempfile.TemporaryDirectory()
        self.root = Path(self.t.name)
        (self.root / "p.yml").write_text(
            "collections: {jobs: {adapter: jobs}}\n"
            "pages:\n"
            "  - {id: zz-pub-test, title: Pub Test, kind: question, route: questions/zz-pub-test, story: content/questions/zz-pub-test/story.md, collections: [jobs]}\n"
        )
        self.pages, _ = registry.load(self.root / "p.yml", self.root)
        self.page = self.pages["zz-pub-test"]
        self.st = server.State(0, pages=self.pages)
        self.story = "---\ntitle: Pub Test\nanswer: Short answer.\n---\nBody.\n\n{{chart jobs/jobs-unemployment-rate}}\n"
        self.page.story_path.parent.mkdir(parents=True, exist_ok=True)
        self.page.story_path.write_text(self.story)
        self.rev = server.revision_of(self.story)

    def tearDown(self):
        (server.WORK / "state" / f"{self.page.id}.json").unlink(missing_ok=True)
        self.t.cleanup()

    def test_publish_direct_resolves_once_and_enforces_confirm_and_stale_guards(self):
        ref = BuildRef("build-20260101T000001Z-aaaa", "run-20260101T000000Z-aaaa", "2026-10", "2026-01-01T00:00:00Z")
        ref.rehearsal = False; ref.preview_only = False
        spec = {"id": "jobs-unemployment-rate", "title": "U3", "subtitle": "", "caption": "", "series": [], "data": [], "windows": []}
        fake_resolved = {
            "parsed": service.parse(self.story),
            "meta": {"reference_month": "2026-10", "build_id": ref.build_id, "run_id": ref.run_id, "edition_id": None, "edition_status": None, "built_at": ref.built_at, "retrieved_at": None},
            "resolved": {"o1": {"status": "built", "title": "U3", "windows": [], "default_window": None, "window_ok": True, "headline_status": "proposed", "spec": spec}},
            "errors": [],
            "builds": {"jobs": ref},
            "sources": [{"collection": "jobs", "reference_month": "2026-10", "build_id": ref.build_id, "run_id": ref.run_id}],
        }

        with mock.patch.object(self.st, "pin", return_value={"jobs": ref}), \
             mock.patch.object(self.st, "latest_differs", return_value={}), \
             mock.patch.object(service, "resolve_page", return_value=fake_resolved) as rp, \
             mock.patch.object(service, "publish", return_value={"snapshot_date": "2026-12-18", "published_at": "2026-12-18T12:00:00Z", "sources": []}) as pub:
            # 1. Stale revision is rejected immediately without calling resolve_page
            code, body = self.st.publish_direct(self.page, "0" * 16, confirmed=False)
            self.assertEqual((code, body["reason"]), (409, "draft_changed"))
            rp.assert_not_called()

            # 2. Proposed headline prompts confirmation before publishing
            code, body = self.st.publish_direct(self.page, self.rev, confirmed=False)
            self.assertEqual((code, body["reason"]), (409, "needs_confirm"))
            self.assertEqual(body["proposed"], ["jobs/jobs-unemployment-rate"])
            self.assertEqual(rp.call_count, 1)
            pub.assert_not_called()

            # 3. Confirmed publishes in a single resolve_page call and passes resolved= to service.publish
            rp.reset_mock()
            code, body = self.st.publish_direct(self.page, self.rev, confirmed=True)
            self.assertEqual(code, 200)
            self.assertEqual(rp.call_count, 1)
            self.assertIs(pub.call_args.kwargs["resolved"], fake_resolved)

            # 4. Blocking problem stops publication with 409 blocked
            with mock.patch.object(service, "publish_problems", return_value=[{"line": 5, "message": "bad chart"}]):
                code, body = self.st.publish_direct(self.page, self.rev, confirmed=True)
                self.assertEqual((code, body["reason"]), (409, "blocked"))

        # 5. Newer data stops publication with 409 data_changed
        with mock.patch.object(self.st, "pin", return_value={"jobs": ref}), \
             mock.patch.object(self.st, "latest_differs", return_value={"jobs": {"build_id": "build-20260201T000001Z-bbbb"}}):
            code, body = self.st.publish_direct(self.page, self.rev, confirmed=False)
            self.assertEqual((code, body["reason"]), (409, "data_changed"))

        # 6. Legacy token-based publish still resolves once and passes resolved= to service.publish
        tok = "abcdef012345"
        pdir = server.WORK / "preview" / self.page.id / tok
        pdir.mkdir(parents=True, exist_ok=True)
        try:
            (pdir / "story.md").write_text(self.story)
            (pdir / "preview.json").write_text(json.dumps({"story_revision": self.rev, "build_id": ref.build_id, "builds": {"jobs": ref.build_id}, "png_titles": {}}))
            with mock.patch.object(self.st, "pin", return_value={"jobs": ref}), \
                 mock.patch.object(self.st, "latest_differs", return_value={}), \
                 mock.patch.object(service, "resolve_page", return_value=fake_resolved) as rp, \
                 mock.patch.object(service, "publish", return_value={"snapshot_date": "2026-12-18"}) as pub:
                code, body = self.st.publish(self.page, tok)
                self.assertEqual(code, 200)
                self.assertEqual(rp.call_count, 1)
                self.assertIs(pub.call_args.kwargs["resolved"], fake_resolved)
        finally:
            import shutil
            shutil.rmtree(server.WORK / "preview" / self.page.id, ignore_errors=True)


if __name__ == "__main__":
    unittest.main()
