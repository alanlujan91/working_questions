"""Open Graph / Twitter Card metadata and 1200x630 PNG social card tests."""
import json
import re
import sys
import tempfile
import unittest
from pathlib import Path

from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from editor import editions, social

ROOT = Path(__file__).resolve().parents[2]
PUBLIC = ROOT / "public"
OG_IMAGE_RE = re.compile(r'<meta\s+property="og:image"\s+content="([^"]+)"')
OG_URL_RE = re.compile(r'<meta\s+property="og:url"\s+content="([^"]+)"')


class SocialCardsTests(unittest.TestCase):
    def test_option1_static_and_index_pages_have_site_card_tags(self):
        site_png = PUBLIC / "site" / "og-site.png"
        self.assertTrue(site_png.is_file())
        with Image.open(site_png) as im:
            self.assertEqual(im.size, (1200, 630))

        expected_pages = [
            (PUBLIC / "index.html", "https://workingmacro.org/"),
            (PUBLIC / "calendar" / "index.html", "https://workingmacro.org/calendar/"),
            (PUBLIC / "about" / "index.html", "https://workingmacro.org/about/"),
            (PUBLIC / "questions" / "index.html", "https://workingmacro.org/questions/"),
            (PUBLIC / "lab" / "index.html", "https://workingmacro.org/lab/"),
        ]
        for page, expected_url in expected_pages:
            html_text = page.read_text(encoding="utf-8")
            self.assertIn('name="twitter:card" content="summary_large_image"', html_text, str(page))
            self.assertIn(f'property="og:url" content="{expected_url}"', html_text, str(page))
            m = OG_IMAGE_RE.search(html_text)
            self.assertIsNotNone(m, str(page))
            self.assertTrue(m.group(1).startswith("https://workingmacro.org/site/og-site.png?v="), m.group(1))

    def test_release_stat_extraction_across_all_eight_releases(self):
        for slug in ("jobs", "cpi", "pce", "jolts", "gdp", "eci", "productivity", "ipums"):
            eds = sorted((ROOT / "content" / "releases" / slug).glob("20*"))
            self.assertTrue(eds, f"no frozen edition for {slug}")
            bdir = eds[-1] / "build"
            stats = social.extract_release_stats(slug, bdir)
            self.assertEqual(len(stats), 3, f"{slug} stats: {stats}")
            for lbl, val in stats:
                self.assertTrue(lbl and val and "NA" not in val and "no data" not in val, (slug, lbl, val))

    def test_release_stat_extraction_skips_null_latest_and_unknown_release(self):
        with tempfile.TemporaryDirectory() as td:
            bdir = Path(td) / "build"
            cdir = bdir / "charts" / "jobs-payroll-revisions"
            cdir.mkdir(parents=True)
            # Latest row has null sa_1st while earlier row is non-null: must NOT leak stale value
            (cdir / "spec.json").write_text(json.dumps({
                "id": "jobs-payroll-revisions",
                "data": [
                    {"date": "2025-09-01", "sa_1st": 119},
                    {"date": "2025-10-01", "sa_1st": None},
                ],
            }))
            self.assertEqual(social.extract_release_stats("jobs", bdir), [])
            self.assertEqual(social.extract_release_stats("unknown-release", bdir), [])

            out = Path(td) / "fallback.png"
            social.render_release_card("November 2026 Unknown Release", [], "Updated December 16, 2026", out)
            with Image.open(out) as im:
                self.assertEqual(im.size, (1200, 630))

    def test_question_card_long_title_and_blank_answer(self):
        with tempfile.TemporaryDirectory() as td:
            p1 = Path(td) / "q1.png"
            social.render_question_card(
                "Why Is Everyone Discontented about the Economy and Affordability?",
                "Real wages have fallen over the past year, but even before that, some key elements of modern life have gotten quite unaffordable.",
                p1,
            )
            with Image.open(p1) as im:
                self.assertEqual(im.size, (1200, 630))

            p2 = Path(td) / "q2.png"
            social.render_question_card("Short Question Without Answer", None, p2)
            with Image.open(p2) as im:
                self.assertEqual(im.size, (1200, 630))

    def test_lab_card_corrupt_thumbnail_fallback_and_inject_meta_idempotent(self):
        with tempfile.TemporaryDirectory() as td:
            bad_thumb = Path(td) / "thumb.png"
            bad_thumb.write_bytes(b"\x89PNG fake")
            out = Path(td) / "og.png"
            social.render_lab_card("Test Piece", "A short description.", bad_thumb, out)
            with Image.open(out) as im:
                self.assertEqual(im.size, (1200, 630))

        base = '<!doctype html><title>Piece</title><link rel="stylesheet" href="x.css">'
        block = social.meta_tags(
            title="Piece",
            description="Desc",
            url="https://workingmacro.org/lab/x/",
            image_url="https://workingmacro.org/lab/x/og.png?v=12345678",
            image_alt="Piece",
        )
        once = social.inject_meta(base, block)
        twice = social.inject_meta(once, block)
        self.assertEqual(once, twice)
        self.assertEqual(once.count('property="og:image"'), 1)

    def test_latest_root_html_rewrites_og_url_and_keeps_dated_og_image(self):
        dated_html = (
            '<!doctype html><html lang="en"><head><title>Test</title>'
            '<meta property="og:url" content="https://workingmacro.org/releases/jobs/2026-11/">'
            '<meta property="og:image" content="https://workingmacro.org/releases/jobs/2026-11/og.png?v=abc12345">'
            '</head><body><header class="site" data-edition-kind="index.html">'
            '<a href="../../../index.html">Home</a></header></body></html>'
        )
        root_html = editions.latest_root_html(dated_html)
        self.assertIn('property="og:url" content="https://workingmacro.org/releases/jobs/"', root_html)
        self.assertIn('property="og:image" content="https://workingmacro.org/releases/jobs/2026-11/og.png?v=abc12345"', root_html)

        lib_html = (
            '<!doctype html><html lang="en"><head><title>Lib</title>'
            '<meta property="og:url" content="https://workingmacro.org/releases/jobs/2026-11/library.html">'
            '<meta property="og:image" content="https://workingmacro.org/releases/jobs/2026-11/og.png?v=abc12345">'
            '</head><body><header class="site" data-edition-kind="library.html"></header></body></html>'
        )
        root_lib = editions.latest_root_html(lib_html)
        self.assertIn('property="og:url" content="https://workingmacro.org/releases/jobs/library.html"', root_lib)

    def test_every_published_page_og_image_exists_on_disk_as_1200x630_png(self):
        checked = 0
        for html_file in sorted(PUBLIC.rglob("*.html")):
            rel_parts = html_file.relative_to(PUBLIC).parts
            if rel_parts[0] in ("assets", "site"):
                continue
            text = html_file.read_text(encoding="utf-8")
            if 'http-equiv="refresh"' in text:
                continue
            m = OG_IMAGE_RE.search(text)
            self.assertIsNotNone(m, f"missing og:image in {html_file.relative_to(PUBLIC)}")
            url = m.group(1)
            self.assertTrue(url.startswith(social.SITE_URL), url)
            img_rel = url[len(social.SITE_URL):].split("?", 1)[0]
            img_path = PUBLIC / img_rel
            self.assertTrue(img_path.is_file(), f"{html_file.relative_to(PUBLIC)} -> missing {img_rel}")
            with Image.open(img_path) as im:
                self.assertEqual(im.size, (1200, 630), str(img_path))
            self.assertIsNotNone(OG_URL_RE.search(text), str(html_file.relative_to(PUBLIC)))
            checked += 1
        self.assertGreater(checked, 20)


if __name__ == "__main__":
    unittest.main()
