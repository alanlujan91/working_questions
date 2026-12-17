"""Facet and category-bar layout from the container width, in real headless Chrome: columns never make a panel narrower than ~220px (one column on a phone), a spec's
facet_columns caps the count, panel_height and row_height size question-page charts, and a spec that sets none of them keeps the old defaults (release charts unchanged)."""
import json, subprocess, sys, tempfile, unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from editor import thumbs

ROOT = Path(__file__).resolve().parents[2]; SITE = (ROOT / "public" / "site").as_uri()
DATES = ["2024-%02d-01" % m for m in range(1, 13)]
KEYS = ["A", "B", "C", "D", "E"]


def facet_spec(**extra):
    data = [{"date": d, **{k: i + j for j, k in enumerate(KEYS)}} for i, d in enumerate(DATES)]
    return {"schema": 1, "id": "fx-facets", "type": "line", "title": "T", "subtitle": "S", "caption": "C. Mike Konczal.", "series": [{"key": k, "label": k, "color": "#2c3254"} for k in KEYS],
            "facets": [{"id": k, "label": k, "series": [{"key": k, "label": k, "color": "#2c3254"}]} for k in KEYS], "legend": [], "y": {"decimals": 0},
            "windows": [{"id": "max", "label": "Max", "start": None}], "default_window": "max", "data": data, **extra}


def bar_spec(**extra):
    return {"schema": 1, "id": "fx-bars", "type": "category_bar", "title": "T", "subtitle": "S", "caption": "C. Mike Konczal.", "color": "#2c3254", "y": {"decimals": 1},
            "groups": [{"id": "g", "label": "G"}], "data": [{"group": "g", "name": "Q%d" % i, "value": i - 2.5, "order": i, "tip": "x"} for i in range(1, 6)], **extra}


PAGE = """<!doctype html><html><head><meta charset="utf-8"><link rel="stylesheet" href="%(site)s/theme.css"><link rel="stylesheet" href="%(site)s/style.css"></head><body>
<main class="briefing"><div id="boxes"></div></main>
<script src="%(site)s/vendor/d3-7.9.0.min.js"></script><script src="%(site)s/vendor/plot-0.6.16.umd.min.js"></script><script src="%(site)s/png-export.js"></script><script src="%(site)s/renderer.js"></script><pre id="out"></pre>
<script>
var R = {errors: [], out: []}; window.addEventListener("error", function (e) { R.errors.push(String(e.message)); });
var CASES = %(cases)s;
CASES.forEach(function (c) {
  var box = document.createElement("div"); box.style.width = c.width + "px"; document.getElementById("boxes").appendChild(box);
  var m = document.createElement("div"); m.className = "mount"; box.appendChild(m);
  try { JobsChart.render(m, c.spec); } catch (e) { R.errors.push(c.name + ": " + e.message); }
  var svgs = [].slice.call(m.querySelectorAll("svg"));
  var xs = {}, hs = {}; svgs.forEach(function (s) { if (s.getAttribute("x") != null) { xs[s.getAttribute("x")] = 1; hs[s.getAttribute("height")] = 1; } });
  var outer = svgs[0] ? svgs[0].getBoundingClientRect() : {width: 0, height: 0};
  R.out.push({name: c.name, columns: Object.keys(xs).length, panelHeights: Object.keys(hs), svgs: svgs.length, outerW: Math.round(outer.width), outerH: Math.round(outer.height)});
});
setTimeout(function () { document.getElementById("out").textContent = JSON.stringify(R); }, 1500);
</script></body></html>"""


def run(cases):
    chrome = thumbs.chrome_path()
    if not chrome:
        raise unittest.SkipTest("NO CHROME FOUND: the facet layout check did not run. Install Google Chrome or set CHROME_BIN.")
    with tempfile.TemporaryDirectory() as t:
        f = Path(t) / "p.html"; f.write_text(PAGE % {"site": SITE, "cases": json.dumps(cases).replace("</", "<\\/")})
        out = subprocess.run([chrome, "--headless", "--disable-gpu", "--no-sandbox", "--window-size=1400,3000", "--virtual-time-budget=6000", "--dump-dom", f.as_uri()], capture_output=True, text=True, timeout=60).stdout
    i = out.find('<pre id="out">'); assert i >= 0, out[:300]
    r = json.loads(out[i + 14: out.find("</pre>", i)].replace("&quot;", '"').replace("&amp;", "&"))
    assert r["errors"] == [], r["errors"]
    return {x["name"]: x for x in r["out"]}


class FacetLayoutTests(unittest.TestCase):
    def test_columns_follow_the_container_width_and_the_spec_caps_them(self):
        two = facet_spec(facet_columns=2, panel_height=250)
        cases = [{"name": f"two-{w}", "width": w, "spec": two} for w in (1000, 720, 560, 440, 390, 320)] + [{"name": f"default-{w}", "width": w, "spec": facet_spec()} for w in (1000, 720, 600, 390)]
        r = run(cases)
        self.assertEqual([r[f"two-{w}"]["columns"] for w in (1000, 720, 560, 440, 390, 320)], [2, 2, 2, 2, 1, 1])           # at most 2; one column on a phone; never panels under ~220px
        self.assertEqual([r[f"default-{w}"]["columns"] for w in (1000, 720, 600, 390)], [3, 2, 2, 1])                          # the old defaults at desktop widths, still capped by width

    def test_panel_height_comes_from_the_spec_and_the_default_is_unchanged(self):
        r = run([{"name": "tall", "width": 720, "spec": facet_spec(facet_columns=2, panel_height=250)}, {"name": "plain", "width": 720, "spec": facet_spec()}])
        self.assertTrue(all(float(h) >= 250 for h in r["tall"]["panelHeights"]), r["tall"])
        self.assertEqual(r["plain"]["panelHeights"], ["185"])                                                                    # the pre-existing default for a 3-column grid in a briefing

    def test_bar_rows_are_taller_with_row_height_and_default_otherwise(self):
        r = run([{"name": "default", "width": 720, "spec": bar_spec()}, {"name": "tall", "width": 720, "spec": bar_spec(row_height=66, bar_padding=0.2, font_size="14px", panel_columns=1)}])
        self.assertEqual(r["default"]["outerH"], 44 + 5 * 30); self.assertEqual(r["tall"]["outerH"], 44 + 5 * 66)

    def test_shared_facet_y_axis_matches_across_panels_and_rescales_with_window(self):
        chrome = thumbs.chrome_path()
        if not chrome:
            raise unittest.SkipTest("NO CHROME FOUND: the shared y-axis check did not run.")
        spec = {
            "schema": 1, "id": "fx-shared-y", "type": "column", "facet_type": "column", "title": "T", "subtitle": "S", "caption": "C. Mike Konczal.",
            "series": [{"key": "A", "label": "A", "color": "#2c3254"}, {"key": "B", "label": "B", "color": "#70ad8f"}],
            "facets": [
                {"id": "A", "label": "A", "series": [{"key": "A", "label": "A", "color": "#2c3254"}], "ref_lines": [{"value": 2.0, "label": "avg", "color": "#ff8361"}]},
                {"id": "B", "label": "B", "series": [{"key": "B", "label": "B", "color": "#70ad8f"}], "ref_lines": [{"value": 1.5, "label": "avg", "color": "#ff8361"}]},
            ],
            "legend": [], "y": {"decimals": 1, "suffix": "%", "shared": True},
            "windows": [{"id": "2023", "label": "Since 2023", "start": "2023-01-01"}, {"id": "max", "label": "Max", "start": None}],
            "default_window": "2023",
            "data": [
                {"date": "2020-06-01", "A": -28.0, "B": 1.0},
                {"date": "2023-03-01", "A": 2.5, "B": 1.2},
                {"date": "2024-03-01", "A": 3.0, "B": 0.8},
            ],
        }
        page = """<!doctype html><html><head><meta charset="utf-8"></head><body>
<div id="mount" style="width:720px"></div><pre id="out"></pre>
<script src="%(site)s/vendor/d3-7.9.0.min.js"></script><script src="%(site)s/vendor/plot-0.6.16.umd.min.js"></script>
<script src="%(site)s/png-export.js"></script><script src="%(site)s/renderer.js"></script>
<script>
var m = document.getElementById("mount");
JobsChart.render(m, %(spec)s);
function yTicks() {
  return [].slice.call(m.querySelectorAll('svg svg')).map(function (p) {
    return [].slice.call(p.querySelectorAll('g[aria-label="y-axis tick label"] text')).map(function (t) { return t.textContent; });
  });
}
var narrow = yTicks();
var maxBtn = [].slice.call(m.querySelectorAll('.chart-controls button')).filter(function (b) { return b.getAttribute('data-w') === 'max'; })[0];
maxBtn.click();
var wide = yTicks();
setTimeout(function () { document.getElementById("out").textContent = JSON.stringify({narrow: narrow, wide: wide}); }, 200);
</script></body></html>""" % {"site": SITE, "spec": json.dumps(spec).replace("</", "<\\/")}
        with tempfile.TemporaryDirectory() as t:
            f = Path(t) / "p.html"; f.write_text(page)
            out = subprocess.run([chrome, "--headless", "--disable-gpu", "--no-sandbox", "--window-size=1000,1000", "--virtual-time-budget=4000", "--dump-dom", f.as_uri()], capture_output=True, text=True, timeout=60).stdout
        i = out.find('<pre id="out">'); assert i >= 0, out[:300]
        r = json.loads(out[i + 14: out.find("</pre>", i)].replace("&quot;", '"'))
        self.assertEqual(len(r["narrow"]), 2)
        self.assertEqual(r["narrow"][0], r["narrow"][1])                 # both panels share identical y-axis ticks in default 2023 window
        self.assertEqual(r["wide"][0], r["wide"][1])                     # both panels share identical y-axis ticks in max window
        self.assertNotEqual(r["narrow"][0], r["wide"][0])                # switching to max rescales axis to include 2020 -28%
        self.assertTrue(any("-20" in t.replace("\u2212", "-") or "-30" in t.replace("\u2212", "-") for t in r["wide"][0]), r["wide"])
        self.assertFalse(any("-20" in t.replace("\u2212", "-") or "-30" in t.replace("\u2212", "-") for t in r["narrow"][0]), r["narrow"])


if __name__ == "__main__":
    unittest.main()
