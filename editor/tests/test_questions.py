"""Question pages: dated snapshots over several collections, the registry (questions.yml + CLI), the archive, staleness, and the guarantee that
release editions still rebuild byte-for-byte. The snapshot tests use the committed frozen builds under content/releases/ (jobs 2026-10, jolts 2026-09),
so they run on a fresh clone; none of them needs the gitignored work/builds."""
import filecmp, json, shutil, sys, tempfile, unittest
from unittest import mock
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from editor import assemble, editions, questions, registry, service
from editor.adapters.base import BuildError, BuildRef, verify_hashes

REAL = Path(__file__).resolve().parents[2]


def frozen_ref(release, month=None):
    """A BuildRef over a committed frozen edition's build/ folder (what rebuild-site does), never over the gitignored work/builds."""
    if month is None:
        month = editions.months(REAL / "content/releases" / release)[-1]
    fz = REAL / "content/releases" / release / month; rec = json.loads((fz / "edition.json").read_text())
    ref = BuildRef(rec["build_id"], rec["run_id"], rec["reference_month"], rec.get("built_at", ""), edition_id=rec.get("edition_id"), retrieved_at=rec.get("retrieved_at"), dir=str(fz / "build"))
    ref.edition = str(fz / "headlines.yml") if (fz / "headlines.yml").is_file() else None
    ref.rehearsal = False; ref.preview_only = False
    return ref


def frozen_builds():
    return {"jobs": frozen_ref("jobs"), "jolts": frozen_ref("jolts")}


PAGES = """
collections: {jobs: {adapter: jobs}, jolts: {}}
pages:
  - {id: test-q, title: Test question, kind: question, route: questions/test-q, story: content/questions/test-q/story.md, collections: [jobs, jolts]}
"""
STORY = "Both sources.\n\n{{chart jobs/jobs-unemployment-rate}}\n\n{{chart jolts/jolts-matching-efficiency}}\n"


class RegistryTests(unittest.TestCase):
    def setUp(self):
        self.t = tempfile.TemporaryDirectory(); self.root = Path(self.t.name); self.content = self.root / "content"
        for slug in "abcdefg":
            questions.add(slug, f"Question {slug}?", "2026-11-01", content_root=self.content)
    def tearDown(self): self.t.cleanup()

    def test_current_orders_with_no_cap(self):
        for s in "abcde": questions.set_current(s, content_root=self.content)
        self.assertEqual([e["slug"] for e in questions.current(questions.load(self.content))], list("abcde"))
        questions.set_current("f", position=1, content_root=self.content)                          # a sixth needs no override: the homepage has no cap
        cur = questions.current(questions.load(self.content))
        self.assertEqual([e["slug"] for e in cur], list("fabcde")); self.assertEqual([e["order"] for e in cur], [1, 2, 3, 4, 5, 6])

    def test_archive_closes_the_gap_and_keeps_the_entry(self):
        for s in "abc": questions.set_current(s, content_root=self.content)
        questions.archive("b", content_root=self.content)
        es = {e["slug"]: e for e in questions.load(self.content)}
        self.assertEqual((es["b"]["status"], es["b"]["order"]), ("archived", None)); self.assertEqual((es["a"]["order"], es["c"]["order"]), (1, 2))

    def test_unknown_and_duplicate_slugs_are_refused(self):
        with self.assertRaises(questions.QuestionsError): questions.set_current("nope", content_root=self.content)
        with self.assertRaises(questions.QuestionsError): questions.add("a", "Again?", "2026-11-02", content_root=self.content)

    def test_archive_omits_unpublished_drafts_and_keeps_current_placeholders(self):
        questions.set_current("a", content_root=self.content)
        public = self.root / "public"; questions.write_index(public, self.content)
        h = (public / "questions/index.html").read_text()
        self.assertEqual(h.count('class="q"'), 1); self.assertIn('id="find"', h); self.assertNotIn("<a href=\"a/index.html\"", h)   # no snapshot yet: plain text
        idx = json.loads((public / "questions/index.json").read_text()); self.assertEqual(idx["current"], ["a"])

    def test_categories_validate_and_render_in_index_and_archive(self):
        with self.assertRaises(questions.QuestionsError):
            questions.add("bad-cat", "Bad category?", "2026-11-02", category="unknown", content_root=self.content)
        questions.add("cat-a", "Jobs question?", "2026-11-02", category="labor", content_root=self.content)
        questions.set_current("cat-a", content_root=self.content)
        public = self.root / "public"; questions.write_index(public, self.content)
        idx = json.loads((public / "questions/index.json").read_text())
        self.assertEqual([c["id"] for c in idx["categories"]], [cid for cid, _ in questions.CATEGORIES])
        self.assertEqual(next(q for q in idx["questions"] if q["slug"] == "cat-a")["category"], "labor")
        arch = (public / "questions/index.html").read_text()
        self.assertIn('id="qtabs"', arch)
        self.assertIn('data-category="labor"', arch)
        self.assertIn("Labor Market", arch)

    def test_every_real_question_has_a_valid_category(self):
        entries = questions.load()
        self.assertTrue(entries)
        for e in entries:
            self.assertIn(e.get("category"), questions.CATEGORY_LABELS, e["slug"])


class AnswerTests(unittest.TestCase):
    """The one-sentence homepage answer: stored in the registry, one clean line, never counted as a question title."""
    def setUp(self):
        self.t = tempfile.TemporaryDirectory(); self.root = Path(self.t.name); self.content = self.root / "content"
        questions.add("a", "Question a?", "2026-11-01", content_root=self.content)
    def tearDown(self): self.t.cleanup()
    def test_set_collapses_whitespace_and_blank_clears(self):
        questions.set_answer("a", "  One   sentence.\n", self.content)
        self.assertEqual(questions.load(self.content)[0]["answer"], "One sentence.")
        questions.set_answer("a", "   ", self.content)
        self.assertIsNone(questions.load(self.content)[0]["answer"])
    def test_too_long_is_refused_not_cut(self):
        with self.assertRaises(questions.QuestionsError): questions.set_answer("a", "x" * (questions.ANSWER_MAX + 1), self.content)
    def test_unknown_slug_is_refused(self):
        with self.assertRaises(questions.QuestionsError): questions.set_answer("nope", "Hi.", self.content)
    def test_baked_list_carries_the_answer_and_titles_ignore_it(self):
        pub = self.root / "public"; pub.mkdir()
        entries = [{"slug": "a", "title": "Is <b> real?", "answer": "Yes & no."}]
        pub.joinpath("index.html").write_text("<ul class=\"question-list\">\n" + questions.homepage_items(entries, pub).split("\n", 1)[1])
        text = pub.joinpath("index.html").read_text()
        self.assertIn('<p class="ans"><span>Yes &amp; no.</span></p>', text)
        self.assertEqual(questions.baked_titles(pub), ["Is <b> real?"])


class SnapshotTests(unittest.TestCase):
    def setUp(self):
        self.t = tempfile.TemporaryDirectory(); self.tmp = Path(self.t.name)
        (self.tmp / "p.yml").write_text(PAGES)
        self.pages, _ = registry.load(self.tmp / "p.yml", self.tmp); self.page = self.pages["test-q"]
        (self.tmp / "public/site/vendor").mkdir(parents=True)
        for n, src in assemble.VENDOR_FILES: shutil.copyfile(src, self.tmp / "public/site/vendor" / n)
        self.public, self.content = self.tmp / "public", self.tmp / "content"
        questions.add("test-q", "Does the test pass?", "2026-11-11", "A fixture question.", content_root=self.content)
        questions.set_current("test-q", content_root=self.content)
        self.refs = frozen_builds()
    def tearDown(self): self.t.cleanup()

    def publish(self, text=STORY, rev="r1"):
        return service.publish(self.page, text, self.refs, rev, self.tmp / "stage", self.public, self.content)

    def test_publish_freezes_one_build_per_collection_and_keys_by_date(self):
        rec = self.publish(); day = rec["snapshot_date"]
        out = self.public / "questions/test-q" / day
        idx = (out / "index.html").read_text()
        self.assertEqual(idx.count('class="mount" data-occ='), 2); self.assertNotIn("DRAFT preview", idx)
        self.assertIn('<p class="page-kicker">The Big Questions</p>', idx)
        self.assertNotIn("library.html", idx)
        fz = self.content / "questions/test-q" / day
        self.assertEqual((fz / "story.md").read_text(), STORY)
        ed = json.loads((fz / "edition.json").read_text()); self.assertEqual({s["collection"] for s in ed["sources"]}, {"jobs", "jolts"})
        for c in ("jobs", "jolts"): verify_hashes(fz / "build" / c); self.assertTrue(any((fz / "build" / c / "charts").iterdir()))
        self.assertEqual(json.loads((out / "status.json").read_text()), rec)
        root = (self.public / "questions/test-q/index.html").read_text()                                  # bare URL IS the newest snapshot, not a redirect
        self.assertNotIn("http-equiv", root); self.assertNotIn("../../../", root); self.assertIn('href="../../assets/', root)

    def test_republish_same_day_replaces_that_snapshot_and_keeps_first_time(self):
        a = self.publish(); b = self.publish(STORY + "\nMore.\n", "r2")
        self.assertEqual(a["snapshot_date"], b["snapshot_date"]); self.assertEqual(a["first_published_at"], b["first_published_at"])
        self.assertEqual(editions.snapshots(self.content / "questions/test-q"), [a["snapshot_date"]])
        self.assertIn("More.", (self.public / "questions/test-q" / a["snapshot_date"] / "index.html").read_text())

    def test_rebuild_is_reproducible_and_prunes_older_public_snapshots(self):
        rec = self.publish(); day = rec["snapshot_date"]
        old = "2026-01-05"                                    # an older snapshot in content/ and public/
        shutil.copytree(self.content / "questions/test-q" / day, self.content / "questions/test-q" / old)
        e = self.content / "questions/test-q" / old / "edition.json"; r = json.loads(e.read_text())
        r.update(snapshot_date=old, published_at="2026-01-05T15:00:00Z", first_published_at="2026-01-05T15:00:00Z"); e.write_text(json.dumps(r))
        (self.public / "questions/test-q" / old).mkdir(parents=True)
        (self.public / "questions/test-q" / old / "index.html").write_text("stale")
        res = service.rebuild_site(self.pages, self.public, self.content)
        self.assertEqual(res["rebuilt"], [f"test-q/{day}"])
        self.assertFalse((self.public / "questions/test-q" / old).exists())
        before = {p: (self.public / "questions/test-q" / p).read_bytes() for p in (f"{day}/index.html", f"{day}/status.json", "index.html")}
        service.rebuild_site(self.pages, self.public, self.content)
        for p, b in before.items(): self.assertEqual((self.public / "questions/test-q" / p).read_bytes(), b, p)   # times from edition.json, not the clock
        new = (self.public / "questions/test-q" / day / "index.html").read_text()
        self.assertNotIn("edition-select", new)                                                          # question pages intentionally omit the header edition dropdown
        index = json.loads((self.public / "questions/index.json").read_text())["questions"][0]
        self.assertEqual((index["latest"], index["snapshots"]), (day, [day]))
        arch = (self.public / "questions/index.html").read_text(); self.assertIn('href="test-q/index.html"', arch); self.assertIn("Does the test pass?", arch); self.assertIn("Current", arch)
        self.assertEqual(res["pruned_assets"], [])                                                       # question pages' assets are not pruned

    def _latest(self, **kw):
        """What the adapters would report as the newest eligible build, without touching work/builds."""
        def make(c):
            r = frozen_ref(c)
            for k, v in kw.get(c, {}).items(): setattr(r, k, v)
            return r
        return {c: mock.patch.object(service.ADAPTERS[c], "select_build", lambda root, notes, c=c: make(c)) for c in ("jobs", "jolts")}

    def test_newer_build_is_flagged_but_nothing_republishes(self):
        self.publish()
        ps = self._latest(); [p.start() for p in ps.values()]; self.addCleanup(lambda: [p.stop() for p in ps.values()])
        self.assertEqual(service.question_staleness(self.page, content_root=self.content), [])            # same build: not stale
        for p in ps.values(): p.stop()
        ps = self._latest(jobs={"build_id": "build-20300101T000000Z-aaaa"}); [p.start() for p in ps.values()]; self.addCleanup(lambda: [p.stop() for p in ps.values()])
        stale = service.question_staleness(self.page, content_root=self.content)
        self.assertEqual([s["collection"] for s in stale], ["jobs"])
        self.assertEqual(editions.snapshots(self.content / "questions/test-q"), [service.today_snapshot_date()])   # flagged only: no new snapshot appeared

    def test_a_rehearsal_or_draft_only_build_is_never_newer_data(self):
        self.publish()
        for flag in ("rehearsal", "preview_only"):
            ps = self._latest(jobs={"build_id": "build-20300101T000000Z-bbbb", flag: True}); [p.start() for p in ps.values()]
            try: self.assertEqual(service.question_staleness(self.page, content_root=self.content), [], flag)
            finally: [p.stop() for p in ps.values()]


class HomepageGuardTests(unittest.TestCase):
    def test_the_real_registry_and_the_baked_homepage_list_match_exactly(self):
        """The homepage list comes from questions.yml once it has a current question, and public/index.html bakes the same list as the fallback (file://, fetch failure)."""
        baked = questions.baked_titles(REAL / "public")
        entries = questions.load()
        self.assertTrue(baked, "public/index.html should print the homepage questions")
        self.assertEqual(questions.homepage_warnings(entries, REAL / "public"), [])
        self.assertEqual([e["title"] for e in questions.current(entries)], baked, "current questions and the baked list: same questions, same order")
        self.assertNotIn("tariffs", [e["slug"] for e in entries])                                  # removed entirely, not archived

    def test_the_guard_warns_on_an_extra_a_missing_or_reordered_baked_question(self):
        with tempfile.TemporaryDirectory() as t:
            pub = Path(t)
            def page(*titles): (pub / "index.html").write_text('<ul class="question-list">' + "".join(f"<li>{x}</li>" for x in titles) + "</ul>")
            def cur(*titles): return [{"slug": f"q{i}", "title": x, "first_published": "2026-11-11", "status": "current", "order": i + 1, "summary": None} for i, x in enumerate(titles)]
            page("First?", "Second & third?"); w = questions.homepage_warnings(cur("First?"), pub)
            self.assertEqual(len(w), 1); self.assertIn("Second & third?", w[0]); self.assertIn("not a current question", w[0])           # baked but not current
            page("First?"); w = questions.homepage_warnings(cur("First?", "Second?"), pub)
            self.assertEqual(len(w), 1); self.assertIn("missing from the list baked", w[0])                                            # current but not baked
            page("Second?", "First?"); w = questions.homepage_warnings(cur("First?", "Second?"), pub)
            self.assertEqual(len(w), 1); self.assertIn("different order", w[0])                                                        # same set, different order
            page("First?", "Second?"); self.assertEqual(questions.homepage_warnings(cur("First?", "Second?"), pub), [])
            self.assertEqual(questions.homepage_warnings([], pub), [])          # an empty registry leaves the baked list in charge: nothing to warn about

    def test_five_current_questions_need_no_allow_more(self):
        with tempfile.TemporaryDirectory() as t:
            c = Path(t) / "content"
            for slug in "abcde": questions.add(slug, f"Question {slug}?", "2026-11-01", content_root=c); questions.set_current(slug, content_root=c)
            questions.set_current("e", position=1, content_root=c)                                    # reordering five does not trip the cap
            self.assertEqual([e["slug"] for e in questions.current(questions.load(c))], list("eabcd"))


def variant_ref(ref, new_id, tmp, mutate=None):
    """The same frozen build under a new build id (a stand-in for 'the collection published a newer build'): copies the folder, rewrites the manifest's
    build_id and regenerates SHA256SUMS, so it validates like a real build."""
    dst = Path(tmp) / new_id
    shutil.copytree(ref.dir, dst)
    for f in dst.rglob("*"):
        if f.is_file(): f.chmod(0o644)
    m = json.loads((dst / "manifest.json").read_text()); m["build_id"] = new_id
    if mutate: mutate(m)
    (dst / "manifest.json").write_text(json.dumps(m))
    editions.write_sums(dst)
    out = BuildRef(new_id, ref.run_id, ref.reference_month, ref.built_at, edition_id=ref.edition_id, retrieved_at=ref.retrieved_at, dir=str(dst)); out.edition = ref.edition
    out.rehearsal = False; out.preview_only = False
    return out


class RefreshTests(unittest.TestCase):
    """Graphics refresh: new data, same text. Collections are pinned through mocks over committed frozen builds."""
    D1, D2, D3 = "2026-11-11T15:00:00Z", "2026-11-12T15:00:00Z", "2026-11-13T15:00:00Z"

    def setUp(self):
        self.t = tempfile.TemporaryDirectory(); self.tmp = Path(self.t.name)
        (self.tmp / "p.yml").write_text(PAGES); self.pages, _ = registry.load(self.tmp / "p.yml", self.tmp); self.page = self.pages["test-q"]
        (self.tmp / "public/site/vendor").mkdir(parents=True)
        for n, src in assemble.VENDOR_FILES: shutil.copyfile(src, self.tmp / "public/site/vendor" / n)
        self.public, self.content = self.tmp / "public", self.tmp / "content"; self.ed = self.content / "questions/test-q"
        self.old = frozen_builds(); self.new_jolts = variant_ref(self.old["jolts"], "build-20300101T000000Z-dddd", self.tmp / "variants")
        self.working = self.tmp / "content/questions/test-q/story.md"; self.working.parent.mkdir(parents=True); self.working.write_text("A DRAFT EDIT NOT YET PUBLISHED\n")

    def tearDown(self):
        self.t.cleanup()

    def publish(self, text=STORY, now=None, refs=None):
        return service.publish(self.page, text, refs or self.old, "rev-1", self.tmp / "stage", self.public, self.content, now=now or self.D1)

    def adapters(self, jobs=None, jolts=None, scan=None):
        """Patch what each collection reports as its newest build (and the rejected list)."""
        ps = [mock.patch.object(service.ADAPTERS["jobs"], "resolve_build", return_value=jobs or self.old["jobs"]),
              mock.patch.object(service.ADAPTERS["jolts"], "resolve_build", return_value=jolts or self.old["jolts"])]
        ps += [mock.patch.object(service.ADAPTERS[c], "rejected_builds", return_value=scan or []) for c in ("jobs", "jolts")]
        for x in ps: x.start()
        self.addCleanup(lambda: [x.stop() for x in ps])

    def refresh(self, now):
        return service.refresh_question(self.page, self.public, self.content, self.tmp / "stage", now=now)

    def test_refresh_publishes_a_new_snapshot_with_the_story_byte_identical_and_text_date_carried_forward(self):
        first = self.publish(); self.assertEqual(first["text_updated_at"], self.D1); self.assertEqual(first["graphics_updated_at"], self.D1)
        first_story = (self.ed / "2026-11-11/story.md").read_bytes()
        self.adapters(jolts=self.new_jolts)
        res = self.refresh(self.D2)
        self.assertEqual(res["status"], "published"); self.assertEqual(res["snapshot"], "2026-11-12")
        self.assertEqual([(c["collection"], c["old"]["build_id"], c["new"]["build_id"]) for c in res["changes"]], [("jolts", self.old["jolts"].build_id, self.new_jolts.build_id)])
        self.assertEqual(editions.snapshots(self.ed), ["2026-11-12"])
        self.assertEqual((self.ed / "2026-11-12/story.md").read_bytes(), first_story)                                                # story byte-identical
        rec = json.loads((self.ed / "2026-11-12/edition.json").read_text())
        self.assertEqual(rec["text_updated_at"], self.D1); self.assertEqual(rec["graphics_updated_at"], self.D2)                    # text date NOT moved by a graphics refresh
        self.assertEqual(rec["story_sha256"], first["story_sha256"])
        self.assertEqual({s["collection"]: s["build_id"] for s in rec["sources"]}, {"jobs": self.old["jobs"].build_id, "jolts": self.new_jolts.build_id})
        page = (self.public / "questions/test-q/2026-11-12/index.html").read_text()
        self.assertIn('<p class="dateline">Last updated <time datetime="2026-11-12">November 12, 2026</time></p>', page)
        self.assertEqual(self.working.read_text(), "A DRAFT EDIT NOT YET PUBLISHED\n")                                              # the working draft is not published or touched
        self.assertNotIn("DRAFT EDIT", (self.ed / "2026-11-12/story.md").read_text())

    def test_editing_the_text_moves_the_text_date_but_a_later_refresh_does_not(self):
        self.publish(now=self.D1); b = self.publish(STORY + "\nA new paragraph.\n", now=self.D2)
        self.assertEqual(b["text_updated_at"], self.D2)                                                                             # changed content: new text date
        self.adapters(jolts=self.new_jolts); self.refresh(self.D3)
        rec = json.loads((self.ed / "2026-11-13/edition.json").read_text()); self.assertEqual((rec["text_updated_at"], rec["graphics_updated_at"]), (self.D2, self.D3))
        self.assertIn("A new paragraph.", (self.ed / "2026-11-13/story.md").read_text())

    def test_same_day_republish_of_identical_text_keeps_the_text_date(self):
        self.publish(now=self.D1); again = self.publish(now="2026-11-11T20:00:00Z")
        self.assertEqual(again["text_updated_at"], self.D1)

    def test_same_day_refresh_replaces_that_days_snapshot(self):
        self.publish(now=self.D1); self.adapters(jolts=self.new_jolts)
        res = self.refresh("2026-11-11T22:00:00Z"); self.assertEqual(res["snapshot"], "2026-11-11"); self.assertEqual(editions.snapshots(self.ed), ["2026-11-11"])
        self.assertEqual(json.loads((self.ed / "2026-11-11/edition.json").read_text())["text_updated_at"], self.D1)

    def test_nothing_newer_publishes_nothing(self):
        self.publish(); self.adapters()
        res = self.refresh(self.D2); self.assertEqual((res["status"], res["changes"]), ("current", [])); self.assertEqual(editions.snapshots(self.ed), ["2026-11-11"])

    def test_refusals_publish_nothing(self):
        self.publish()
        # 1) a collection has no eligible build
        with mock.patch.object(service.ADAPTERS["jobs"], "resolve_build", return_value=self.old["jobs"]), \
             mock.patch.object(service.ADAPTERS["jolts"], "resolve_build", side_effect=BuildError("no eligible jolts build found")), \
             mock.patch.object(service.ADAPTERS["jobs"], "rejected_builds", return_value=[]):
            with self.assertRaisesRegex(BuildError, "jolts: no eligible"): self.refresh(self.D2)
        # 2) the newest build is a rehearsal (or draft-only) build
        for flag in ("rehearsal", "preview_only"):
            bad = variant_ref(self.old["jolts"], "build-20300101T000000Z-" + ("e" if flag == "rehearsal" else "9") * 4, self.tmp / "variants"); setattr(bad, flag, True)
            with mock.patch.object(service.ADAPTERS["jobs"], "resolve_build", return_value=self.old["jobs"]), mock.patch.object(service.ADAPTERS["jolts"], "resolve_build", return_value=bad), \
                 mock.patch.object(service.ADAPTERS["jobs"], "rejected_builds", return_value=[]), mock.patch.object(service.ADAPTERS["jolts"], "rejected_builds", return_value=[]):
                with self.assertRaisesRegex(BuildError, "rehearsal or draft-only"): self.refresh(self.D2)
        # 3) a NEWER build exists but failed validation: do not silently refresh onto the older valid one
        with mock.patch.object(service.ADAPTERS["jobs"], "resolve_build", return_value=self.old["jobs"]), mock.patch.object(service.ADAPTERS["jolts"], "resolve_build", return_value=self.new_jolts), \
             mock.patch.object(service.ADAPTERS["jobs"], "rejected_builds", return_value=[]), \
             mock.patch.object(service.ADAPTERS["jolts"], "rejected_builds", return_value=[("build-20300202T000000Z-ffff", "hash mismatch: charts/x/spec.json")]):
            with self.assertRaisesRegex(BuildError, "failed validation"): self.refresh(self.D2)
        # 4) a failed rehearsal build newer than the chosen one does NOT block (practice pulls are normal)
        with mock.patch.object(service.ADAPTERS["jobs"], "resolve_build", return_value=self.old["jobs"]), mock.patch.object(service.ADAPTERS["jolts"], "resolve_build", return_value=self.new_jolts), \
             mock.patch.object(service.ADAPTERS["jobs"], "rejected_builds", return_value=[]), \
             mock.patch.object(service.ADAPTERS["jolts"], "rejected_builds", return_value=[("build-20300202T000000Z-ffff", "rehearsal build")]):
            self.assertEqual(self.refresh(self.D2)["status"], "published")
        # the refusals left nothing behind; only the allowed refresh survives (latest-only)
        self.assertEqual(editions.snapshots(self.ed), ["2026-11-12"])

    def test_the_publish_gate_blocks_a_refresh_when_a_used_chart_is_not_built_in_the_new_build(self):
        """Refresh must not bypass the editor's publish gate: a chart the story uses that is pending, held or absent in the newer build would otherwise go live as a
        'PENDING' card. Each chart and reason is named, nothing is published."""
        self.publish()
        def mutate(kind):
            def f(m): m["results"]["jolts-matching-efficiency"] = {"status": kind, "reason": "needs a decision (test)"}
            return f
        for n, kind in enumerate(("pending", "held"), start=1):
            bad = variant_ref(self.old["jolts"], f"build-20300101T00000{n}Z-aaaa", self.tmp / "variants", mutate(kind))
            self.adapters(jolts=bad)
            with self.assertRaises(BuildError) as cm: self.refresh(self.D2)
            msg = str(cm.exception); self.assertIn("jolts/jolts-matching-efficiency", msg); self.assertIn("needs a decision (test)", msg); self.assertIn("nothing was published", msg)
        self.assertEqual(editions.snapshots(self.ed), ["2026-11-11"])

    def test_publish_problems_lists_blocking_statuses_and_bad_windows(self):
        absent = variant_ref(self.old["jolts"], "build-20300101T000009Z-bbbb", self.tmp / "variants", lambda m: m["results"].pop("jolts-matching-efficiency"))
        refs = {"jobs": self.old["jobs"], "jolts": absent}
        self.assertEqual(service.publish_problems(self.page, STORY, self.old), [])
        msgs = [p["message"] for p in service.publish_problems(self.page, STORY, refs)]
        self.assertTrue(any("jolts/jolts-matching-efficiency" in m and "absent" in m for m in msgs), msgs)
        win = "{{chart jobs/jobs-unemployment-rate window=99y}}\n"
        self.assertTrue(any("jobs/jobs-unemployment-rate" in p["message"] for p in service.publish_problems(self.page, win, self.old)))
        pend = variant_ref(self.old["jolts"], "build-20300101T000008Z-cccc", self.tmp / "variants", lambda m: m["results"].__setitem__("jolts-matching-efficiency", {"status": "pending", "reason": "x"}))
        refs2 = {"jobs": self.old["jobs"], "jolts": pend}
        self.assertEqual(service.publish_problems(self.page, STORY, refs2), [])                                   # the editor asks about pending charts rather than blocking
        self.assertEqual(len(service.publish_problems(self.page, STORY, refs2, strict=True)), 1)                  # a refresh has no one to ask

    def test_refusing_leaves_the_existing_snapshot_untouched(self):
        self.publish(); before = {p.name: p.read_bytes() for p in (self.public / "questions/test-q/2026-11-11").iterdir() if p.is_file()}
        with mock.patch.object(service.ADAPTERS["jobs"], "resolve_build", side_effect=BuildError("boom")), mock.patch.object(service.ADAPTERS["jolts"], "resolve_build", return_value=self.old["jolts"]):
            with self.assertRaises(BuildError): self.refresh(self.D2)
        self.assertEqual({p.name: p.read_bytes() for p in (self.public / "questions/test-q/2026-11-11").iterdir() if p.is_file()}, before)

    def test_refresh_needs_a_snapshot_and_a_question_page(self):
        with self.assertRaisesRegex(BuildError, "no published snapshot"): self.refresh(self.D1)
        rel = registry.load()[0]["jobs"]
        with self.assertRaisesRegex(BuildError, "only question pages"): service.refresh_question(rel)


class SourceLabelTests(unittest.TestCase):
    def test_labels_come_from_collection_config_and_never_nest_parentheses(self):
        self.assertEqual(assemble.source_label("jobs", "2026-10"), "BLS jobs report through October 2026")
        self.assertEqual(assemble.source_label("gdp", "2026-09"), "BEA GDP through 2026 Q3")                       # quarterly: the quarter, not the quarter-end month
        self.assertEqual(assemble.source_label("eci", "2026-12"), "BLS ECI through 2026 Q4")
        imm = assemble.source_label("immigration", "2026-09")
        self.assertEqual(imm, "BLS CES through September 2026; Census ACS 2024 shares")                            # the ACS shares are 2024, whatever the CES month
        self.assertEqual(assemble.source_label("no-such-collection", "2026-Q3"), "no-such-collection through 2026-Q3")
        for c in ("jobs", "cpi", "pce", "jolts", "gdp", "eci", "immigration"):
            lab = assemble.source_label(c, "2026-09"); self.assertNotIn("(", lab); self.assertNotIn(")", lab); self.assertIn("through", lab)

    def test_question_dateline_shows_single_latest_date(self):
        meta = {"graphics_updated_at": "2026-11-12T15:00:00Z", "text_updated_at": "2026-11-11T15:00:00Z", "published_at": "2026-11-12T15:00:00Z",
                "sources": [{"collection": "gdp", "reference_month": "2026-09"}, {"collection": "immigration", "reference_month": "2026-09"}]}
        h = assemble.question_dateline(meta)
        self.assertEqual(h, '<p class="dateline">Last updated <time datetime="2026-11-12">November 12, 2026</time></p>')


class RefreshCliTests(unittest.TestCase):
    """The refresh and notify commands: messages, exit codes, and that --all-stale only touches stale questions."""
    def setUp(self):
        import io
        from contextlib import redirect_stdout, redirect_stderr
        self.t = tempfile.TemporaryDirectory(); root = Path(self.t.name); (root / "p.yml").write_text(PAGES.replace("test-q", "test-q"))
        self.pages, _ = registry.load(root / "p.yml", root)
        self.run_cli = lambda *argv: self._run(argv)
    def tearDown(self): self.t.cleanup()

    def _run(self, argv):
        import io
        from contextlib import redirect_stdout, redirect_stderr
        from editor import __main__ as cli
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(registry, "load", return_value=(self.pages, {})), redirect_stdout(out), redirect_stderr(err):
            code = cli.main(list(argv))
        return code, out.getvalue(), err.getvalue()

    def test_notify_prints_the_count_and_the_command_only_when_something_is_stale(self):
        with mock.patch.object(service, "stale_questions", return_value={"test-q": [{"collection": "jolts"}]}):
            code, out, _ = self.run_cli("questions", "notify")
        self.assertEqual((code, out.strip()), (0, "1 question(s) now have newer data: run python3 -m editor questions refresh --all-stale"))
        with mock.patch.object(service, "stale_questions", return_value={}):
            self.assertEqual(self.run_cli("questions", "notify")[1], "")

    def test_refresh_reports_each_collection_change_and_the_unchanged_text(self):
        res = {"status": "published", "snapshot": "2026-11-12", "changes": [{"collection": "jolts", "old": {"build_id": "build-A", "reference_month": "2026-09"}, "new": {"build_id": "build-B", "reference_month": "2026-10"}}],
               "record": {"text_updated_at": "2026-11-11T15:00:00Z"}}
        with mock.patch.object(service, "refresh_question", return_value=res):
            code, out, _ = self.run_cli("questions", "refresh", "test-q")
        self.assertEqual(code, 0); self.assertIn("published snapshot 2026-11-12; text unchanged (text last updated 2026-11-11T15:00:00Z)", out)
        self.assertIn("jolts: 2026-09 (build build-A) -> 2026-10 (build build-B)", out)

    def test_refresh_refusal_exits_nonzero_and_says_why(self):
        with mock.patch.object(service, "refresh_question", side_effect=BuildError("jolts: build X failed validation")):
            code, out, err = self.run_cli("questions", "refresh", "test-q")
        self.assertEqual(code, 1); self.assertIn("test-q: REFUSED: jolts: build X failed validation", err); self.assertEqual(out, "")

    def test_all_stale_refreshes_only_stale_questions_and_argument_errors(self):
        with mock.patch.object(service, "stale_questions", return_value={}), mock.patch.object(service, "refresh_question") as rq:
            code, out, _ = self.run_cli("questions", "refresh", "--all-stale")
        self.assertEqual((code, out.strip()), (0, "No question has newer data.")); rq.assert_not_called()
        with mock.patch.object(service, "stale_questions", return_value={"test-q": [{}]}), mock.patch.object(service, "refresh_question", return_value={"status": "current", "changes": [], "snapshot": "2026-11-11"}) as rq:
            self.assertEqual(self.run_cli("questions", "refresh", "--all-stale")[0], 0); rq.assert_called_once()
        self.assertEqual(self.run_cli("questions", "refresh")[0], 2)                             # neither a slug nor --all-stale
        self.assertEqual(self.run_cli("questions", "refresh", "test-q", "--all-stale")[0], 2)    # both
        self.assertEqual(self.run_cli("questions", "refresh", "nope")[0], 2)                     # unknown question


class ReleasesUnchangedTests(unittest.TestCase):
    def test_every_release_edition_rebuilds_byte_identical(self):
        """Rebuild all release editions into a copy of public/ and compare with the files on disk (the release path must not change)."""
        pages, _ = registry.load()
        releases = {k: p for k, p in pages.items() if editions.release_slug(p)}
        if not releases: self.skipTest("no releases")
        with tempfile.TemporaryDirectory() as t:
            tmp = Path(t) / "public"; shutil.copytree(REAL / "public", tmp)
            res = service.rebuild_site(releases, tmp)
            self.assertTrue(res["rebuilt"])
            cmp = filecmp.dircmp(REAL / "public/releases", tmp / "releases")
            def walk(c, rel=""):
                self.assertEqual((c.left_only, c.right_only, c.diff_files), ([], [], []), f"{rel}: differs from rebuilt output")
                for n, sub in c.subdirs.items(): walk(sub, f"{rel}/{n}")
            walk(filecmp.dircmp(REAL / "public/releases", tmp / "releases", ignore=[]))
            self.assertEqual(sorted(p.name for p in (REAL / "public/assets").iterdir()), sorted(p.name for p in (tmp / "assets").iterdir()))


if __name__ == "__main__":
    unittest.main()
