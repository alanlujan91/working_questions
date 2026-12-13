"""Homepage edit view: which elements are editable, and that a text save lands on the right element, keeps the file's formatting, and refuses stale
or blank edits. The real public/index.html is only read, never written."""
import tempfile
import unittest
from pathlib import Path

from editor import homeedit

PAGE = """<!doctype html><html><head><title>T</title></head><body>
<header><h1>Outside main</h1></header>
<main>
  <h1>Working Questions</h1>
  <p>Deck &amp; more</p>
  <ul class="question-list">
    <li class="q"><a href="questions/x/index.html"><span class="t">Generated title</span></a><p class="ans"><span>Generated answer</span></p></li>
  </ul>
  <ul class="releases"><li class="live">
      <a href="releases/jobs/index.html">Employment Situation</a>
      <span class="status">October 2026</span>
  </li></ul>
  <a class="viz-item" href="lab/x/index.html"><img src="a.svg" alt=""><span class="viz-title">Labor’s Share</span></a>
  <p>Has <a href="x">a link</a> inside</p>
  <h3 id="mini-label"></h3>
</main>
</body></html>
"""


def texts(src):
    import html
    return [homeedit.norm(html.unescape(src[a:b])) for a, b in homeedit.spans(src)]


class SpansTest(unittest.TestCase):
    def test_editable_set(self):
        # inside <main>, plain text only, not the generated question list, not the JS-filled release status, not empty
        self.assertEqual(texts(PAGE), ["Working Questions", "Deck & more", "Employment Situation", "Labor’s Share", "a link"])

    def test_real_homepage_parses_and_skips_the_question_list(self):
        src = (Path(__file__).resolve().parents[2] / "public" / "index.html").read_text()
        found = texts(src)
        self.assertIn("The Big Questions", found)
        self.assertIn("Data Release Analysis", found)
        q = src[src.index('<ul class="question-list">'):src.index("</ul>", src.index('<ul class="question-list">'))]
        for (a, b) in homeedit.spans(src):
            self.assertFalse(src.index('<ul class="question-list">') <= a < src.index('<ul class="question-list">') + len(q))

    def test_annotate_tags_each_element_and_adds_assets(self):
        out = homeedit.annotate(PAGE)
        self.assertIn('<h1 data-wq-edit="0">Working Questions</h1>', out)
        self.assertIn('<span class="viz-title" data-wq-edit="3">', out)
        self.assertIn("/static/editor/home-edit.js", out)
        self.assertNotIn('data-wq-edit', out[out.index('<ul class="question-list">'):out.index('<ul class="releases">')])


class ReplaceTest(unittest.TestCase):
    def test_replaces_only_that_element_and_escapes(self):
        out = homeedit.replace_text(PAGE, 2, "Employment Situation", "Jobs <Report> & More")
        self.assertIn('<a href="releases/jobs/index.html">Jobs &lt;Report&gt; &amp; More</a>', out)
        self.assertEqual(out.replace("Jobs &lt;Report&gt; &amp; More", "Employment Situation"), PAGE)

    def test_previous_compared_after_entity_decoding(self):
        out = homeedit.replace_text(PAGE, 1, "Deck & more", "Deck and more")
        self.assertIn("<p>Deck and more</p>", out)

    def test_unchanged_text_leaves_the_file_alone(self):
        self.assertEqual(homeedit.replace_text(PAGE, 1, "Deck & more", "  Deck   &  more "), PAGE)

    def test_stale_and_blank_edits_are_refused(self):
        with self.assertRaises(homeedit.Conflict): homeedit.replace_text(PAGE, 1, "Something else", "New")
        with self.assertRaises(homeedit.Conflict): homeedit.replace_text(PAGE, 99, "x", "New")
        with self.assertRaises(ValueError): homeedit.replace_text(PAGE, 1, "Deck & more", "   ")

    def test_save_text_writes_atomically(self):
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / "index.html"; f.write_text(PAGE)
            self.assertEqual(homeedit.save_text(f, 0, "Working Questions", "Open Questions"), "Open Questions")
            self.assertIn("<h1>Open Questions</h1>", f.read_text())
            self.assertEqual(sorted(p.name for p in Path(d).iterdir()), ["index.html"])


STORY = """---
title: A Question?
answer: An answer.
---
First paragraph
runs two lines.

## A heading

- one
- two

{{chart jobs/payrolls}}

Last paragraph.[^a]

[^a]: A note.
"""


class SpliceTest(unittest.TestCase):
    def test_replaces_a_range_and_keeps_the_blank_line_after_it(self):
        out = homeedit.splice_lines(STORY, 5, 7, "First paragraph\nruns two lines.\n", "One line now.")
        self.assertIn("---\nOne line now.\n\n## A heading", out)

    def test_new_text_can_be_several_paragraphs(self):
        out = homeedit.splice_lines(STORY, 8, 8, "## A heading", "## New heading\n\nAn added paragraph.")
        self.assertIn("runs two lines.\n\n## New heading\n\nAn added paragraph.\n\n- one", out)

    def test_empty_text_deletes_the_block_and_one_blank_line(self):
        out = homeedit.splice_lines(STORY, 8, 8, "## A heading", "   ")
        self.assertIn("runs two lines.\n\n- one", out)
        self.assertNotIn("A heading", out)

    def test_stale_range_is_refused(self):
        with self.assertRaises(homeedit.Conflict): homeedit.splice_lines(STORY, 8, 8, "## Other heading", "x")
        with self.assertRaises(homeedit.Conflict): homeedit.splice_lines(STORY, 90, 91, "", "x")


class SourceLinesTest(unittest.TestCase):
    """The ranges build_briefing tags (data-src) must point at the right lines of story.md, so a splice lands where the reader clicked."""
    def render(self, text, source_lines=True):
        from types import SimpleNamespace
        from editor import assemble
        from editor.story import parse
        page = SimpleNamespace(kind="question", title="T", heading=None, frequency="monthly", route="questions/t", collections=["jobs"])
        meta = {"reference_month": "2026-10", "build_id": "b", "run_id": "r", "sources": []}
        return assemble.build_briefing(page, parse(text), meta, {}, mode="draft", home_href="index.html", ver="v", library_href=None,
                                       answer="An answer.", page_title="A Question?", source_lines=source_lines)

    def test_ranges_match_the_file(self):
        import re
        out, lines = self.render(STORY), STORY.split("\n")
        ranges = re.findall(r'data-src="(\d+)-(\d+)"', out)
        got = ["\n".join(lines[int(a) - 1:int(b)]).strip() for a, b in ranges]
        self.assertEqual(got[:3], ["First paragraph\nruns two lines.", "## A heading", "- one\n- two"])
        self.assertEqual(got[3], "Last paragraph.[^a]\n\n[^a]: A note.")      # a block with a footnote definition is edited whole
        self.assertIn('<h1 data-fm="title">A Question?</h1>', out)
        self.assertIn('<p class="answer-deck" data-fm="answer">An answer.</p>', out)

    def test_published_render_has_no_tags(self):
        out = self.render(STORY, source_lines=False)
        self.assertNotIn("data-src", out); self.assertNotIn("data-fm", out)


if __name__ == "__main__":
    unittest.main()
