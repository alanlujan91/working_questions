"""The Edition dropdown lists a quarterly release by quarter ("2026 Q4", "2026 Q3") and a monthly one by month, exactly as before."""
import sys, unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from editor import assemble


def ed(months, current, frequency=None):
    d = {"slug": "x", "months": months, "current": current, "kind": "index.html"}
    if frequency: d["frequency"] = frequency
    return d


class EditionDropdownTests(unittest.TestCase):
    def test_dropdown_is_always_omitted(self):
        self.assertEqual(assemble.edition_select(ed(["2026-12", "2026-09"], "2026-09", "quarterly")), "")
        self.assertEqual(assemble.edition_select(ed(["2026-10", "2026-09"], "2026-09")), "")
        self.assertEqual(assemble.edition_select(ed(["2026-10", "2026-09"], "2026-09", "monthly")), "")
        self.assertEqual(assemble.edition_select(ed(["2026-09"], "2026-09", "quarterly")), "")

    def test_all_four_quarter_ends(self):
        self.assertEqual([assemble.quarter_label(m) for m in ("2026-03", "2026-06", "2026-09", "2026-12")], ["2026 Q1", "2026 Q2", "2026 Q3", "2026 Q4"])

    def test_header_attributes_carry_frequency_only_when_quarterly(self):
        base = ' data-edition-slug="x" data-edition-months="2026-12,2026-09" data-edition-current="2026-09" data-edition-kind="index.html"'
        self.assertEqual(assemble.edition_attrs(ed(["2026-12", "2026-09"], "2026-09")), base)
        self.assertEqual(assemble.edition_attrs(ed(["2026-12", "2026-09"], "2026-09", "monthly")), base)
        self.assertEqual(assemble.edition_attrs(ed(["2026-12", "2026-09"], "2026-09", "quarterly")), base + ' data-edition-frequency="quarterly"')
        self.assertEqual(assemble.edition_attrs(None), "")


if __name__ == "__main__":
    unittest.main()
