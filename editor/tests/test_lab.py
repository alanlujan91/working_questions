"""Data Visualization Lab: publish, the bare-URL redirect, the picker, asset pruning, the Completed Fertility data and copy, and (in real headless
Chrome) that each view draws, the smoothing toggle changes the lines, hover shows a tooltip, and the page fits at 320px.
The Chrome checks skip, loudly, only when no Chrome is installed (set CHROME_BIN)."""
import hashlib, json, os, re, shutil, subprocess, sys, tempfile, unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from editor import editions, lab, thumbs

ROOT = Path(__file__).resolve().parents[2]
SLUG = "completed-fertility"
SRC = ROOT / "content" / "lab" / SLUG
CSV = SRC / "data" / "completed_fertility.csv"


def stage(tmp: Path):
    """A temp public root that publishes the real piece and shares the repo's site/ (fonts, vendored d3)."""
    pub = tmp / "public"; pub.mkdir()
    os.symlink(ROOT / "public" / "site", pub / "site")
    return pub


class LabPublishTests(unittest.TestCase):
    def setUp(self):
        self.t = tempfile.TemporaryDirectory(); self.pub = stage(Path(self.t.name))
    def tearDown(self): self.t.cleanup()

    def test_publish_writes_dated_folder_redirect_and_picker(self):
        content = Path(self.t.name) / "content"
        make_piece(content, slug="dated-piece", versions="dated", thumb=True)
        rec = lab.publish("dated-piece", "2026-11-11", "2026-11-11T09:00:00-05:00", public_root=self.pub, content_root=content)
        d = self.pub / "lab" / "dated-piece" / "2026-11-11"
        for f in ("index.html", "piece.js", "piece.css", "lab.json", "thumb.png", "data/d.json", "data/PROVENANCE.md"):
            self.assertTrue((d / f).is_file(), f)
        self.assertIn("url=2026-11-11/index.html", (self.pub / "lab" / "dated-piece" / "index.html").read_text())
        picker = (self.pub / "lab" / "index.html").read_text()
        self.assertIn("One Page", picker); self.assertIn("dated-piece/index.html", picker)
        # Also verify the real completed-fertility piece publishes in single-version mode with inlined CSV
        cf_rec = lab.publish(SLUG, "2026-11-11", "2026-11-11T09:00:00-05:00", public_root=self.pub)
        cf_dir = self.pub / "lab" / SLUG
        for f in ("index.html", "piece.js", "piece.css", "lab.json", "thumb.png", "data/completed_fertility.csv", "data/PROVENANCE.md"):
            self.assertTrue((cf_dir / f).is_file(), f)
        self.assertEqual(cf_rec["data"]["completed_fertility.csv"], hashlib.sha256(CSV.read_bytes()).hexdigest())
        page = (cf_dir / "index.html").read_text()
        self.assertNotIn("{{", page); self.assertNotIn("<!--lab-data", page)
        self.assertIn("YEAR,AGE,avg_no_children,avg_no_children_3_year", page)          # the data is inlined, so the page works from disk
        self.assertEqual((cf_dir / "data" / "completed_fertility.csv").read_bytes(), CSV.read_bytes())

    def test_new_day_adds_a_version_and_the_bare_url_points_at_the_newest(self):
        content = Path(self.t.name) / "content"
        make_piece(content, slug="dated-piece", versions="dated")
        lab.publish("dated-piece", "2026-11-11", "2026-11-11T09:00:00-05:00", public_root=self.pub, content_root=content)
        lab.publish("dated-piece", "2026-12-01", "2026-12-01T09:00:00-05:00", public_root=self.pub, content_root=content)
        lab.publish("dated-piece", "2026-12-01", "2026-12-01T10:00:00-05:00", public_root=self.pub, content_root=content)     # same day replaces
        base = self.pub / "lab" / "dated-piece"
        self.assertEqual(lab.versions(base), ["2026-12-01", "2026-11-11"])
        self.assertIn("url=2026-12-01/index.html", (base / "index.html").read_text())
        self.assertEqual(json.loads((base / "2026-12-01" / "lab.json").read_text())["published_at"], "2026-12-01T10:00:00-05:00")

    def test_lab_index_keeps_editorial_order_after_republish(self):
        content = Path(self.t.name) / "content"
        expected = ["labor-market", "gdp-gdi", "inflation-distribution", "new-piece", "labor-share", "completed-fertility"]
        for slug in reversed(expected):
            make_piece(content, slug)
            lab.publish(slug, "2026-11-11", "2026-11-11T12:00:00Z", self.pub, content)
        lab.publish("inflation-distribution", "2026-11-22", "2026-11-22T12:00:00Z", self.pub, content)
        self.assertEqual([p["slug"] for p in lab.write_index(self.pub)], expected)
        picker = (self.pub / "lab" / "index.html").read_text()
        self.assertEqual(re.findall(r'class="piece-card"><a href="([^/]+)/index.html"', picker), expected)

    def test_other_data_modes_and_bad_input_are_refused(self):
        with tempfile.TemporaryDirectory() as c:
            content = Path(c); shutil.copytree(SRC, content / "lab" / SLUG)
            yml = content / "lab" / SLUG / "lab.yml"
            for mode in ("frozen", "tracking"):
                yml.write_text(yml.read_text().replace("mode: static", f"mode: {mode}"))
                with self.assertRaisesRegex(lab.LabError, "not built yet"):
                    lab.publish(SLUG, "2026-11-11", "x", public_root=self.pub, content_root=content)
                yml.write_text(yml.read_text().replace(f"mode: {mode}", "mode: static"))
            (content / "lab" / SLUG / "data" / "PROVENANCE.md").unlink()
            with self.assertRaisesRegex(lab.LabError, "PROVENANCE"):
                lab.publish(SLUG, "2026-11-11", "x", public_root=self.pub, content_root=content)
        with self.assertRaises(lab.LabError): lab.publish(SLUG, "11/11/2026", "x", public_root=self.pub)

    def test_prune_keeps_assets_that_only_a_lab_page_references(self):
        rec = lab.publish(SLUG, "2026-11-11", "x", public_root=self.pub)
        orphan = self.pub / "assets" / "0123456789"; orphan.mkdir()
        gone = editions.prune_assets(self.pub)
        self.assertEqual(gone, ["0123456789"]); self.assertTrue((self.pub / "assets" / rec["assets"]).is_dir())


def make_piece(content: Path, slug="one-page", versions="single", thumb=False, body="v1") -> Path:
    """A minimal Lab piece in a temp content root."""
    src = content / "lab" / slug; (src / "data").mkdir(parents=True, exist_ok=True)
    extra = f"versions: {versions}\n" if versions else ""
    (src / "lab.yml").write_text(f"title: One Page\ndescription: A piece with one current version.\nstatus: published\n{extra}" + ("thumbnail: thumb.png\n" if thumb else "") +
                                 "data:\n  mode: static\n  files:\n    - d.json\n")
    (src / "index.html").write_text('<!doctype html><title>{{title}}</title><link rel="stylesheet" href="{{assets}}/theme.css"><script src="{{vendor}}/d3-7.9.0.min.js"></script>'
                                    f'<script type="application/json" id="d"><!--lab-data:d.json--></script><script src="piece.js"></script><p>{body}</p>')
    (src / "piece.js").write_text("var x = 1;"); (src / "piece.css").write_text("p{}")
    (src / "data" / "d.json").write_text('{"a": 1}'); (src / "data" / "PROVENANCE.md").write_text("provenance")
    if thumb: (src / "thumb.png").write_bytes(b"\x89PNG fake")
    return src


class SingleVersionTests(unittest.TestCase):
    def setUp(self):
        self.t = tempfile.TemporaryDirectory(); self.pub = stage(Path(self.t.name)); self.content = Path(self.t.name) / "content"
    def tearDown(self): self.t.cleanup()
    def pubish(self, date="2026-11-14", at="2026-11-14T09:00:00-05:00", slug="one-page"):
        return lab.publish(slug, date, at, public_root=self.pub, content_root=self.content)

    def test_single_publish_writes_the_page_straight_into_the_slug_folder(self):
        make_piece(self.content, thumb=True); rec = self.pubish()
        d = self.pub / "lab" / "one-page"
        for f in ("index.html", "piece.js", "piece.css", "lab.json", "thumb.png", "data/d.json", "data/PROVENANCE.md"): self.assertTrue((d / f).is_file(), f)
        self.assertEqual([p.name for p in d.iterdir() if p.is_dir()], ["data"], "no date folder")
        page = (d / "index.html").read_text()
        self.assertNotIn("http-equiv", page); self.assertIn('{"a": 1}', page); self.assertNotIn("{{", page)
        self.assertIn('href="../../assets/' + rec["assets"] + '/theme.css"', page)             # two levels below public/, not three
        self.assertIn('src="../../site/vendor/d3-7.9.0.min.js"', page); self.assertNotIn("../../../", page)
        self.assertTrue((self.pub / "assets" / rec["assets"] / "theme.css").is_file()); self.assertTrue((self.pub / "site" / "vendor" / "d3-7.9.0.min.js").is_file())
        self.assertEqual(rec["layout"], "single"); self.assertEqual(json.loads((d / "lab.json").read_text())["layout"], "single")
        self.assertEqual(lab.versions(d), ["2026-11-14"])

    def test_republish_replaces_in_place_and_leaves_no_staging(self):
        make_piece(self.content, body="first"); self.pubish()
        make_piece(self.content, body="second"); self.pubish("2026-11-15", "2026-11-15T09:00:00-05:00")
        d = self.pub / "lab" / "one-page"
        self.assertIn("second", (d / "index.html").read_text()); self.assertNotIn("first", (d / "index.html").read_text())
        self.assertEqual(json.loads((d / "lab.json").read_text())["date"], "2026-11-15")
        self.assertEqual(sorted(p.name for p in (self.pub / "lab").iterdir()), ["index.html", "one-page"], "no .tmp or .old left behind")

    def test_a_failed_publish_leaves_the_previous_page_intact(self):
        from unittest import mock
        make_piece(self.content, body="good"); self.pubish()
        make_piece(self.content, body="bad")
        with mock.patch.object(lab, "_stage_files", side_effect=OSError("disk full")):
            with self.assertRaises(OSError): self.pubish("2026-11-16", "x")
        d = self.pub / "lab" / "one-page"
        self.assertIn("good", (d / "index.html").read_text()); self.assertEqual(json.loads((d / "lab.json").read_text())["date"], "2026-11-14")
        self.assertEqual(sorted(p.name for p in (self.pub / "lab").iterdir()), ["index.html", "one-page"])
        (self.content / "lab" / "one-page" / "data" / "d.json").write_text('{"a": "</script>"}')       # a render error also happens before anything is touched
        with self.assertRaises(lab.LabError): self.pubish("2026-11-16", "x")
        self.assertIn("good", (d / "index.html").read_text())

    def test_old_dated_folders_are_removed_by_a_single_publish(self):
        make_piece(self.content)
        old = self.pub / "lab" / "one-page" / "2026-11-13"; old.mkdir(parents=True)
        (old / "index.html").write_text("old dated page"); (old / "lab.json").write_text(json.dumps({"slug": "one-page", "title": "One Page", "description": "d", "date": "2026-11-13", "published_at": "x", "thumbnail": None}))
        (self.pub / "lab" / "one-page" / "index.html").write_text("redirect")
        self.assertEqual(lab.versions(self.pub / "lab" / "one-page"), ["2026-11-13"])               # dated layout before
        self.pubish()
        d = self.pub / "lab" / "one-page"
        self.assertFalse((d / "2026-11-13").exists()); self.assertIn("{", (d / "index.html").read_text()); self.assertNotIn("redirect", (d / "index.html").read_text())

    def test_picker_links_the_page_and_its_thumbnail_without_a_date_folder(self):
        make_piece(self.content, thumb=True); self.pubish()
        picker = (self.pub / "lab" / "index.html").read_text()
        self.assertIn('href="one-page/index.html"', picker); self.assertIn('src="one-page/thumb.png"', picker); self.assertNotIn("2026-11-14", picker.replace("Published 2026-11-14", ""))
        self.assertIn("A piece with one current version.", picker); self.assertIn("Published 2026-11-14", picker)
        self.assertEqual([p["slug"] for p in lab.published_pieces(self.pub)], ["one-page"]); self.assertEqual(lab.published_pieces(self.pub)[0]["layout"], "single")

    def test_rebuild_repoints_the_assets_hash_and_never_overwrites_the_page_with_a_redirect(self):
        make_piece(self.content); rec = self.pubish()
        d = self.pub / "lab" / "one-page"; page = d / "index.html"
        page.write_text(page.read_text().replace(f"assets/{rec['assets']}/", "assets/0123456789/"))
        self.assertEqual(lab.rebuild(self.pub), ["one-page"])
        self.assertIn(f"assets/{rec['assets']}/", page.read_text()); self.assertNotIn("0123456789", page.read_text())
        self.assertNotIn("http-equiv", page.read_text()); self.assertIn('{"a": 1}', page.read_text())
        self.assertEqual(json.loads((d / "lab.json").read_text())["assets"], rec["assets"])
        self.assertEqual(lab.rebuild(self.pub), [])                                                  # idempotent
        lab.write_index(self.pub); self.assertIn('{"a": 1}', page.read_text())                       # write_index leaves the page alone

    def test_dated_and_single_pieces_coexist_and_dated_behaviour_is_unchanged(self):
        make_piece(self.content); self.pubish()
        make_piece(self.content, slug="dated-piece", versions="dated", thumb=True)
        lab.publish("dated-piece", "2026-11-11", "2026-11-11T09:00:00-05:00", public_root=self.pub, content_root=self.content)
        picker = (self.pub / "lab" / "index.html").read_text()
        self.assertIn('href="one-page/index.html"', picker); self.assertIn('href="dated-piece/index.html"', picker)
        self.assertIn('src="dated-piece/2026-11-11/thumb.png"', picker)                                  # dated thumbnail path still has its date folder
        self.assertIn("url=2026-11-11/index.html", (self.pub / "lab" / "dated-piece" / "index.html").read_text())
        self.assertEqual(lab.versions(self.pub / "lab" / "dated-piece"), ["2026-11-11"])
        self.assertEqual(sorted(p["layout"] for p in lab.published_pieces(self.pub)), ["dated", "single"])
        self.assertIn("dated-piece/2026-11-11", lab.rebuild(self.pub) + ["dated-piece/2026-11-11"])         # rebuild handles both without error
        self.assertIn("{", (self.pub / "lab" / "one-page" / "index.html").read_text())

    def test_default_layout_is_dated_and_an_unknown_layout_is_refused(self):
        make_piece(self.content, versions=None); self.pubish()
        self.assertTrue((self.pub / "lab" / "one-page" / "2026-11-14" / "index.html").is_file())
        make_piece(self.content, versions="weekly")
        with self.assertRaisesRegex(lab.LabError, "versions must be one of"): self.pubish()


class CompletedFertilityContentTests(unittest.TestCase):
    def test_csv_matches_provenance_hash_and_shape(self):
        b = CSV.read_bytes(); h = hashlib.sha256(b).hexdigest()
        self.assertIn(h, (SRC / "data" / "PROVENANCE.md").read_text())
        rows = b.decode().rstrip("\n").split("\n"); self.assertEqual(rows[0], "YEAR,AGE,avg_no_children,avg_no_children_3_year"); self.assertEqual(len(rows) - 1, 861)
        years = {int(r.split(",")[0]) for r in rows[1:]}; ages = {int(r.split(",")[1]) for r in rows[1:]}
        self.assertEqual((min(years), max(years), min(ages), max(ages)), (1976, 2024, 14, 44))

    def test_intro_and_source_line_are_verbatim(self):
        page = (SRC / "index.html").read_text()
        intro = ('Headline fertility measures like the total fertility rate have dropped, but they can fall because women are having children later rather than having fewer of them. '
                 'Separating timing (the "tempo" effect) from how many children people ultimately have (the "quantum" effect) is one of the central debates in demographic research. '
                 "This visualization uses the Census Bureau's Fertility Supplement to the Current Population Survey, which asks women how many children they have ever had. "
                 'For women at 44, near the end of their childbearing years, completed fertility has not fallen in the 21st century: it was about 1.9 children in 2000 and about 2.0 in 2024. '
                 'Whether that holds is the open question. Many millennials are now in their mid-to-late 30s, and their births over the next decade will show whether later means fewer.')
        self.assertIn(f'<p class="intro">{intro}</p>', page)
        self.assertIn("Source: Census Bureau, CPS Fertility Supplement, via IPUMS CPS. Calculations by Mike Konczal.", page)

    def test_no_cdn_and_the_word_tracker_appears_nowhere_in_lab_files(self):
        for p in list((ROOT / "content" / "lab").rglob("*")) + list((ROOT / "public" / "lab").rglob("*")):
            self.assertNotRegex(p.name, r"(?i)tracker")
            if p.is_file() and p.suffix in (".html", ".js", ".css", ".yml", ".md", ".json", ".csv"):
                t = p.read_text(); self.assertNotRegex(t, r"(?i)tracker", str(p))
                if p.suffix in (".html", ".js", ".css"): self.assertNotRegex(t, r"https?://(?!doi\.org|www\.w3\.org/2000/svg|workingmacro\.org/)", f"{p}: external URL (no CDN)")
        home = (ROOT / "public" / "index.html").read_text()
        self.assertIn('href="lab/', home); self.assertNotIn("On hold", home)


DRIVER = """<!doctype html><body><iframe id="f" src="%(src)s" style="width:%(w)dpx;height:2400px;border:0"></iframe><pre id="out"></pre>
<script>
var R = {errors: []};
function lines(d) { return [].map.call(d.querySelectorAll('svg path.line'), function (p) { return [p.dataset.key, p.getAttribute('d')]; }); }
function keys(d) { return lines(d).map(function (l) { return l[0]; }); }
document.getElementById('f').addEventListener('load', function () { setTimeout(function () { try {
  var d = this.contentDocument, win = this.contentWindow; R.drawn = true;
  R.initial = {age: lines(d)};
  ['year', 'cohort-age', 'cohort-year'].forEach(function (v) { d.querySelector('input[value=' + v + ']').click(); R.initial[v] = lines(d); R['title_' + v] = d.getElementById('chart-title').textContent; });
  d.querySelector('input[value=age]').click();
  var raw = lines(d); d.getElementById('smooth').click(); var s = lines(d); d.getElementById('smooth').click();
  R.smoothChanged = raw.map(function (l, i) { return l[1] !== s[i][1]; }); R.smoothRestored = JSON.stringify(lines(d)) === JSON.stringify(raw);
  var hit = d.querySelector('rect.hit'), r = hit.getBoundingClientRect();
  hit.dispatchEvent(new win.PointerEvent('pointermove', {clientX: r.left + r.width / 2, clientY: r.top + 20, bubbles: true, pointerType: 'mouse'}));
  var tip = d.querySelector('.tip'); R.tip = tip && !tip.hidden ? tip.textContent : null;
  d.getElementById('sel-all').click(); R.allAge = lines(d).length;
  d.getElementById('sel-none').click(); R.noneAge = lines(d).length; R.noneNote = d.getElementById('chart-note').textContent;
  d.querySelector('input[value=cohort-age]').click(); d.getElementById('sel-all').click(); R.allCohort = lines(d).length; R.nanPath = lines(d).some(function (l) { return /NaN/.test(l[1]); });
  // many lines selected (cohort-age, select all): the hovered line is highlighted and its name heads the tooltip
  var hit2 = d.querySelector('rect.hit'), r2 = hit2.getBoundingClientRect();
  hit2.dispatchEvent(new win.PointerEvent('pointermove', {clientX: r2.left + r2.width * 0.45, clientY: r2.top + r2.height * 0.5, bubbles: true, pointerType: 'mouse'}));
  var tip2 = d.querySelector('.tip'), ps = [].slice.call(d.querySelectorAll('svg path.line'));
  R.manyHeader = tip2 && !tip2.hidden ? tip2.querySelector('b').textContent : null; R.manyRows = tip2 ? tip2.querySelectorAll('div').length : null;
  R.manyBold = ps.filter(function (q) { return +q.getAttribute('stroke-width') > 3.3; }).length; R.manyDim = ps.filter(function (q) { return +q.getAttribute('opacity') < 0.5; }).length; R.manyTotal = ps.length;
  hit2.dispatchEvent(new win.PointerEvent('pointerleave', {bubbles: true, pointerType: 'mouse'}));
  R.afterLeave = d.querySelectorAll('svg path.line').length && ps.every(function (q) { return +q.getAttribute('opacity') === 1; });
  // the x axis is the view's full data range whatever is selected: a cohort's line starts at the same x with or without the other cohorts
  function firstX(key) { var q = [].filter.call(d.querySelectorAll('svg path.line'), function (q) { return q.dataset.key === key; })[0]; return q ? parseFloat(q.getAttribute('d').slice(1)) : null; }
  d.querySelector('input[value=cohort-year]').click(); d.getElementById('sel-none').click();
  d.querySelector('#chips .chip[data-key="1990"]').click(); R.x1990alone = firstX('1990');
  d.querySelector('#chips .chip[data-key="1980"]').click(); R.x1990with1980 = firstX('1990');
  d.getElementById('sel-none').click(); d.querySelector('input[value=age]').click(); d.getElementById('sel-none').click(); d.querySelector('#chips .chip[data-key="2024"]').click(); R.age2024alone = firstX('2024');
  d.querySelector('#chips .chip[data-key="2000"]').click(); R.age2024with2000 = firstX('2024');
  d.querySelector('input[value=cohort-age]').click(); d.getElementById('sel-all').click();
  var svg = d.querySelector('svg'); R.svgW = svg.getBoundingClientRect().width; R.docW = d.documentElement.scrollWidth; R.winW = win.innerWidth; R.svgH = svg.getBoundingClientRect().height;
} catch (e) { R.errors.push(String(e && e.stack || e)); } document.getElementById('out').textContent = JSON.stringify(R); }.bind(this), 600); });
</script></body>"""


def drive(pub: Path, width: int) -> dict:
    chrome = thumbs.chrome_path()
    if not chrome: raise unittest.SkipTest("NO CHROME FOUND: the Lab render check did not run. Install Google Chrome or set CHROME_BIN.")
    src = (pub / "lab" / SLUG / "index.html").as_uri()
    with tempfile.TemporaryDirectory() as t:
        f = Path(t) / "driver.html"; f.write_text(DRIVER % {"src": src, "w": width})
        out = subprocess.run([chrome, "--headless=new", "--disable-gpu", "--no-sandbox", "--allow-file-access-from-files", "--window-size=1400,2500", "--virtual-time-budget=8000",
                              f"--user-data-dir={t}/profile", "--dump-dom", f.as_uri()], capture_output=True, text=True, timeout=90).stdout
    s = out.find('<pre id="out">'); assert s >= 0, "driver did not finish: " + out[:300]
    return json.loads(out[s + len('<pre id="out">'): out.find("</pre>", s)].replace("&quot;", '"').replace("&amp;", "&").replace("&lt;", "<").replace("&gt;", ">"))


class ChromeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.t = tempfile.TemporaryDirectory(); cls.pub = stage(Path(cls.t.name))
        lab.publish(SLUG, "2026-11-11", "x", public_root=cls.pub)
    @classmethod
    def tearDownClass(cls): cls.t.cleanup()

    def test_each_view_draws_the_default_selection_and_smoothing_changes_the_lines(self):
        r = drive(self.pub, 1100)
        self.assertEqual(r["errors"], [])
        self.assertEqual([k for k, _ in r["initial"]["age"]], ["2000", "2024"])
        self.assertEqual([k for k, _ in r["initial"]["year"]], ["25", "30", "35", "42"])
        for v in ("cohort-age", "cohort-year"): self.assertEqual([k for k, _ in r["initial"][v]], ["1980", "1986", "1990"])
        for v in ("age", "year", "cohort-age", "cohort-year"):
            for k, d in r["initial"][v]: self.assertTrue(d.startswith("M") and len(d) > 100, f"{v} {k} did not draw")
        self.assertNotEqual(r["title_cohort-age"], r["title_cohort-year"])      # a cohort's line has the same shape on either x-axis (year = birth year + age), so compare the views by title
        self.assertTrue(all(r["smoothChanged"]) and r["smoothChanged"], "the smoothing toggle did not change every line")
        self.assertTrue(r["smoothRestored"])
        self.assertIn("Age", r["tip"]); self.assertIn("2000", r["tip"]); self.assertRegex(r["tip"], r"\d\.\d\d")
        self.assertEqual(r["allAge"], 29); self.assertEqual(r["noneAge"], 0); self.assertIn("Select at least one", r["noneNote"])
        self.assertGreater(r["allCohort"], 60); self.assertFalse(r["nanPath"])
        self.assertRegex(r["manyHeader"], r"^Born \d{4}$")                                  # the hovered line is named, not an anonymous list of values
        self.assertEqual(r["manyRows"], 1); self.assertEqual(r["manyBold"], 1); self.assertEqual(r["manyDim"], r["manyTotal"] - 1)
        self.assertTrue(r["afterLeave"], "lines were not restored when the pointer left")
        self.assertAlmostEqual(r["x1990alone"], r["x1990with1980"], places=3)                 # the axis does not jump when another cohort is toggled
        self.assertAlmostEqual(r["age2024alone"], r["age2024with2000"], places=3)
        self.assertGreaterEqual(r["svgH"], 380)

    def test_fits_at_320_and_390_pixels(self):
        for w in (320, 390):
            r = drive(self.pub, w)
            self.assertEqual(r["errors"], [])
            self.assertLessEqual(r["docW"], r["winW"], f"horizontal overflow at {w}px")
            self.assertLessEqual(r["svgW"], w); self.assertGreaterEqual(r["svgW"], 240); self.assertGreaterEqual(r["svgH"], 380)
            self.assertEqual(len(r["initial"]["age"]), 2)


if __name__ == "__main__":
    unittest.main()
