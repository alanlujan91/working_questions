"""About page: optional front-matter title, Markdown formatting (links, bold, italic, underline), and editor UI."""
import tempfile
import unittest
from pathlib import Path

from editor import about


class AboutRenderTest(unittest.TestCase):
    def test_default_title_without_front_matter(self):
        title, body = about.split("Hello **world**.\n")
        self.assertEqual(title, about.TITLE)
        self.assertEqual(body, "Hello **world**.\n")
        page = about.render("Hello **world**.\n")
        self.assertIn(f"<title>{about.TITLE}</title>", page)
        self.assertIn(f"<h1>{about.TITLE}</h1>", page)
        self.assertIn("<strong>world</strong>", page)

    def test_custom_title_from_front_matter_and_round_trip(self):
        raw = about.join("About Working Questions & Mike", "Read [more](https://example.com) and ++underline++ and *italic*.\n")
        title, body = about.split(raw)
        self.assertEqual(title, "About Working Questions & Mike")
        self.assertTrue(body.startswith("Read [more]"))
        page = about.render(raw)
        self.assertIn("<title>About Working Questions &amp; Mike</title>", page)
        self.assertIn("<h1>About Working Questions &amp; Mike</h1>", page)
        self.assertIn('<a href="https://example.com">more</a>', page)
        self.assertIn("<u>underline</u>", page)
        self.assertIn("<em>italic</em>", page)

    def test_publish_writes_html_and_rejects_blank_body(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            src = about.source_path(root)
            src.parent.mkdir(parents=True, exist_ok=True)
            src.write_text(about.join("My Custom Heading", "Some **bold** text.\n"), encoding="utf-8")
            out = about.publish(root)
            html = out.read_text(encoding="utf-8")
            self.assertIn("<h1>My Custom Heading</h1>", html)
            self.assertIn("<strong>bold</strong>", html)

            src.write_text("---\ntitle: Heading Only\n---\n   \n", encoding="utf-8")
            with self.assertRaises(about.AboutError):
                about.publish(root)

    def test_about_editor_html_has_heading_toolbar_and_link_dialog(self):
        html = (Path(__file__).resolve().parents[1] / "web" / "about.html").read_text(encoding="utf-8")
        self.assertIn('id="about-title"', html)
        self.assertIn('id="fmt-bar"', html)
        for fmt in ("link", "bold", "italic", "underline"):
            self.assertIn(f'data-fmt="{fmt}"', html)
        self.assertIn('id="link-dialog"', html)

    def test_labor_augmenting_figure_marker_renders_static_three_stages(self):
        plain = about.render("Just text.\n")
        self.assertNotIn('id="wq-labor-model"', plain)
        with_fig = about.render(f"Intro.\n\n{about.TASK_MODEL_MARKER}\n\nOutro.\n")
        self.assertIn('id="wq-labor-model"', with_fig)
        self.assertIn("1. Before AI", with_fig)
        self.assertIn("2. Automation (displacement)", with_fig)
        self.assertIn("3. Augmentation &amp; new tasks", with_fig)
        self.assertNotIn("about-task-model.js", with_fig)
        self.assertNotIn(about.TASK_MODEL_MARKER, with_fig)


if __name__ == "__main__":
    unittest.main()
