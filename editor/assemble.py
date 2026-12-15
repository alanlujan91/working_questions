"""Reader page assembly (shared shell). Owns prose rendering, chart mounts keyed by OCCURRENCE, header/footer and
draft-vs-published wording. Chart specs arrive already resolved (headline + window) from the collection adapter."""
import hashlib
import html
import json
import os
import re
import shutil
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

from markdown_it import MarkdownIt

from .story import Chart, Embed, Prose, Parsed

ROOT = Path(__file__).resolve().parent.parent
SITE = ROOT / "public" / "site"
SHARED_ASSET_FILES = [("mike-workbench.png", SITE / "mike-workbench.png"), ("working-questions.svg", SITE / "working-questions.svg"), ("chartbook.js", SITE / "chartbook.js"), ("theme.css", SITE / "theme.css"),
                      ("style.css", SITE / "style.css"), ("png-export.js", SITE / "png-export.js"), ("video-export.js", SITE / "video-export.js"), ("renderer.js", SITE / "renderer.js"), ("editions.js", SITE / "editions.js")]
# theme.css declares @font-face as url(fonts/<file>), so the font files travel with it: assets/<hash>/fonts/<file>.
FONT_FILES = [(f"fonts/{p.name}", p) for p in sorted((SITE / "fonts").glob("*.ttf"))]
SHARED_ASSET_FILES += FONT_FILES
VENDOR_FILES = [("d3-7.9.0.min.js", SITE / "vendor" / "d3-7.9.0.min.js"), ("plot-0.6.16.umd.min.js", SITE / "vendor" / "plot-0.6.16.umd.min.js"), ("mediabunny.min.mjs", SITE / "vendor" / "mediabunny.min.mjs")]
ASSET_FILES = SHARED_ASSET_FILES + VENDOR_FILES        # a draft preview copies all of these next to itself
VERSION = "3"   # bump to invalidate caches when assembly markup changes


def data_source(collection, root: Path = ROOT) -> str:
    """Agency named in the page footer: collections/<name>/config.yml `editor.data_source`, default "BLS"."""
    import yaml
    p = root / "collections" / str(collection) / "config.yml"
    try:
        cfg = yaml.safe_load(p.read_text()) if p.is_file() else {}
    except (OSError, yaml.YAMLError):
        cfg = {}
    return str(((cfg or {}).get("editor") or {}).get("data_source") or "BLS")


def editor_config(collection, root: Path = ROOT) -> dict:
    """collections/<name>/config.yml `editor:` block ({} when the collection or file is absent)."""
    import yaml
    p = root / "collections" / str(collection) / "config.yml"
    try:
        cfg = yaml.safe_load(p.read_text()) if p.is_file() else {}
    except (OSError, yaml.YAMLError):
        cfg = {}
    return (cfg or {}).get("editor") or {}


def source_label(collection, reference_month, root: Path = ROOT) -> str:
    """Public label of one collection's data and its own period for a question page's header and footer: collections/<name>/config.yml
    editor.header_source with {period} replaced (the month, or "2026 Q3" for editor.period: quarterly). A collection without a label reads "<name> through <period>".
    The label never contains parentheses (the header wraps all of them in one pair)."""
    ed = editor_config(collection, root)
    if re.fullmatch(r"\d{4}-\d{2}", reference_month or ""):
        period = ed.get("period")
        when = (reference_month[:4] if period == "annual" else
                quarter_label(reference_month) if period == "quarterly" else month_label(reference_month))
    else:
        when = reference_month
    return str(ed.get("header_source") or f"{collection} through {{period}}").replace("{period}", when)


def _md() -> MarkdownIt:
    # Supported subset: paragraphs, headings, emphasis, links, lists, blockquotes, code. Raw HTML off; images off.
    md = MarkdownIt("commonmark", {"html": False, "linkify": False, "typographer": False})
    md.disable("image")

    def underline_rule(state, silent):
        """++text++ renders as <u>text</u> (Markdown has no underline; the editor's U button writes this). No whitespace just inside the marks, one line only."""
        src, pos = state.src, state.pos
        if src[pos:pos + 2] != "++" or src[pos + 2:pos + 3] in ("", " ", "\t", "\n", "+"):
            return False
        end = src.find("++", pos + 2)
        if end < 0 or "\n" in src[pos:end] or src[end - 1] in (" ", "\t"):
            return False
        if not silent:
            state.push("u_open", "u", 1)
            old_max = state.posMax
            state.pos, state.posMax = pos + 2, end
            state.md.inline.tokenize(state)         # nested emphasis, links and code inside the underline
            state.posMax = old_max
            state.push("u_close", "u", -1)
        state.pos = end + 2
        return True

    md.inline.ruler.before("emphasis", "underline", underline_rule)

    def math_block_rule(state, start, end, silent):
        """A display equation: `$$ ... $$` on its own lines (or all on one line). Rendered as MathML by editor/mathml.py; a mistake is shown as a visible error."""
        pos, mx = state.bMarks[start] + state.tShift[start], state.eMarks[start]
        if state.sCount[start] - state.blkIndent >= 4 or state.src[pos:pos + 2] != "$$":
            return False
        first = state.src[pos + 2:mx]
        if first.rstrip().endswith("$$") and len(first.strip()) >= 2:
            body, line = first.rstrip()[:-2], start
        else:
            parts, line = [first], start + 1
            while line < end:
                text = state.src[state.bMarks[line]:state.eMarks[line]]
                if text.strip().endswith("$$"):
                    parts.append(text.rstrip()[:-2]); break
                parts.append(text); line += 1
            else:
                return False
            body = "\n".join(parts)
        if silent:
            return True
        token = state.push("math_block", "math", 0)
        token.content, token.block, token.map = body.strip(), True, [start, line + 1]
        state.line = line + 1
        return True

    def render_math(tokens, index, options, env):
        from .mathml import MathError, to_mathml
        try:
            return f'<div class="equation">{to_mathml(tokens[index].content)}</div>\n'
        except MathError as e:
            return f'<p class="equation-error">Formula error: {html.escape(str(e))}</p>\n'

    md.block.ruler.before("fence", "math_block", math_block_rule, {"alt": ["paragraph", "reference", "blockquote", "list"]})
    md.renderer.rules["math_block"] = render_math
    standard_fence = md.renderer.rules["fence"]

    def render_fence(tokens, index, options, env):
        token = tokens[index]
        if token.info.startswith("theory "):
            title = html.escape(token.info[7:].strip())
            return (f'<details class="theory" style="border-block:1px solid #b8c5cc;padding:.55em 0">'
                    f'<summary style="cursor:pointer"><strong>{title}</strong></summary>'
                    f'{md.render(token.content)}</details>\n')
        return standard_fence(tokens, index, options, env)

    md.renderer.rules["fence"] = render_fence
    return md


def render_prose(text: str) -> str:
    return _md().render(text)


def asset_version(files=None) -> str:
    h = hashlib.sha256(VERSION.encode())
    for name, p in (ASSET_FILES if files is None else files):
        h.update(name.encode()); h.update(p.read_bytes())
    return h.hexdigest()[:10]


def public_asset_version() -> str:
    """Version of the site-level asset directory (public/assets/<hash>/): shared files only; d3 and Plot load from public/site/vendor/."""
    return asset_version(SHARED_ASSET_FILES)


def copy_assets(out_dir: Path, shared: bool = False) -> str:
    """Immutable, versioned asset directory: assets/<hash>/. Re-copying the same version is a no-op.
    A draft preview (shared=False) copies every file, vendor libraries included, next to itself. shared=True copies only the files
    that live in public/assets/<hash>/."""
    files = SHARED_ASSET_FILES if shared else ASSET_FILES
    ver = asset_version(files)
    dest = out_dir / "assets" / ver
    if not dest.exists():
        tmp = out_dir / "assets" / f".{ver}.tmp"
        shutil.rmtree(tmp, ignore_errors=True); tmp.mkdir(parents=True)
        for name, p in files:
            (tmp / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(p, tmp / name)
        tmp.rename(dest)
    return ver


esc = html.escape


def _json(obj) -> str:
    return json.dumps(obj, ensure_ascii=False, separators=(",", ":")).replace("</", "<\\/")


def _fmt_value(v, y: dict) -> str:
    """Python twin of renderer.js fmtValue, so the static text matches the numbers the chart shows."""
    if v is None or (isinstance(v, float) and v != v):
        return "no data"
    d = 1 if y.get("decimals") is None else y["decimals"]
    s = f"{abs(v):,.{d}f}"
    sign = "" if float(s.replace(",", "")) == 0 else ("−" if v < 0 else ("+" if y.get("signed") and v > 0 else ""))
    return sign + (y.get("prefix") or "") + s + (y.get("suffix") or "")


def _period_label(date: str, neighbor: str | None) -> str:
    """Label an observation date by the data's own spacing (days to an adjacent observation): quarterly -> "2026 Q3" (dates are the quarter's
    last month), monthly -> "November 2026", else the ISO date."""
    try:
        cur = datetime.fromisoformat(date[:10])
        gap = abs((cur - datetime.fromisoformat(neighbor[:10])).days) if neighbor else 30
    except ValueError:
        return date
    if 80 <= gap <= 100 and cur.day == 1:
        return f"{cur.year} Q{(cur.month - 1) // 3 + 1}"
    if 27 <= gap <= 32 and cur.day == 1:
        return f"{cur:%B} {cur.year}"
    return cur.date().isoformat()


def _chart_text(sp: dict, title: str) -> str:
    """Plain-HTML stand-in for a JS chart, for readers that do not run scripts (AI agents, text browsers). It sits inside .mount, which the
    renderer clears when it draws, and is visually hidden (.chart-text in style.css) so it never flashes. Title always; for dated series the
    latest non-missing value of each series; for tables every cell. Values use the chart's own format (y, per-series and per-column overrides)."""
    parts = [f"<p>Chart: {esc(title)}</p>"] if title else []
    y = sp.get("y") if isinstance(sp.get("y"), dict) else {}
    y = {**y, "decimals": y["tip_decimals"]} if y.get("tip_decimals") is not None else y
    data, series = sp.get("data"), sp.get("series")
    if sp.get("type") == "table" and isinstance(sp.get("rows"), list) and isinstance(sp.get("columns"), list):
        cols, rk = sp["columns"], sp.get("row_key") or "industry"
        def cell(c, v):
            if v is None or (isinstance(v, float) and v != v): return ""
            if c.get("format") == "text" or isinstance(v, str): return str(v)
            if c.get("format") == "percent1": return _fmt_value(v * 100, {"decimals": 1, "suffix": "%"})
            return _fmt_value(v, {"decimals": c.get("decimals") or 0, "suffix": c.get("suffix"), "signed": c.get("signed")})
        head = "".join(f"<th>{esc(str(c.get('label', c.get('key', ''))))}</th>" for c in cols)
        body = "".join(f"<tr><th>{esc(str(r.get(rk, '')))}</th>" + "".join(f"<td>{esc(cell(c, r.get(c.get('key'))))}</td>" for c in cols) + "</tr>"
                       for r in sp["rows"] if isinstance(r, dict))
        parts.append(f"<table><thead><tr><th>{esc(sp.get('row_header') or '')}</th>{head}</tr></thead><tbody>{body}</tbody></table>")
    elif isinstance(series, list) and isinstance(data, list) and data and isinstance(data[0], dict) and "date" in data[0]:
        items = []
        for s in series:
            if not isinstance(s, dict) or not s.get("key"):
                continue
            pts = [(row["date"], row[s["key"]]) for row in data if isinstance(row.get(s["key"]), (int, float)) and not isinstance(row.get(s["key"]), bool)]
            if not pts:
                continue
            sy = {**y, **{k: s[k] for k in ("suffix", "decimals", "signed") if s.get(k) is not None}}
            prev = pts[-2][0] if len(pts) > 1 else None
            items.append(f"<li>{esc(str(s.get('label') or s['key']))}: {esc(_fmt_value(pts[-1][1], sy))} ({esc(_period_label(pts[-1][0], prev))})</li>")
        if items:
            first = _period_label(str(data[0]["date"]), str(data[1].get("date")) if len(data) > 1 and data[1].get("date") else None)
            parts.append(f"<p>Data from {esc(first)}. Latest values:</p><ul>{''.join(items)}</ul>")
    return f'<div class="chart-text">{"".join(parts)}</div>' if parts else ""


def _card(b: Chart, r: dict, png_title: str) -> str:
    occ = b.occurrence
    if r.get("status") != "built":
        label = (r.get("status") or "unknown").upper()
        title = r.get("title") or f"{b.collection}/{b.chart_id}"
        return (f'<section class="chart-card pending" id="c-{occ}"><h2>{esc(title)}<span class="status">{esc(label)}</span></h2>'
                f'<p>{esc(r.get("reason") or "Not available in this build.")}</p></section>')
    sp = r["spec"]
    note = ""
    if r.get("window_ok") is False:
        note = f'<p class="cap warn">{esc(r.get("window_reason") or "Saved window is not available.")} Showing the chart default.</p>'
    figure_class = "briefing-figure wide" if len(sp.get("facets") or []) > 2 else "briefing-figure"
    tag = '<span class="status">PROPOSED HEADLINE</span>' if r.get("headline_status") == "proposed" else ""
    headline = f'<h3>{esc(png_title)}{tag}</h3>' if b.show_title else ""
    return (f'<figure class="{figure_class}" id="c-{occ}"><figcaption>{headline}'
            f'<p class="sub">{esc(sp.get("subtitle", ""))}</p></figcaption>'
            f'<div class="mount" data-occ="{occ}">{_chart_text(sp, png_title)}</div>{note}<p class="cap">{esc(sp.get("caption", ""))}</p></figure>')


MOUNT_JS = ('<script>(function(){var S=JSON.parse(document.getElementById("specs").textContent);'
            'document.querySelectorAll(".mount").forEach(function(m){var s=S[m.dataset.occ];if(s)JobsChart.render(m,s)})})()</script>')


def _site_nav(home_href: str) -> str:
    prefix = home_href[:-len("index.html")] if home_href.endswith("index.html") else ""
    return (f'<nav class="site-nav" aria-label="Site">'
            f'<a href="{esc(prefix)}questions/index.html">Questions</a>'
            f'<a href="{esc(prefix)}index.html#t-monthly">Releases</a>'
            f'<a href="{esc(prefix)}index.html#t-lab">Data Viz</a>'
            f'<a href="{esc(prefix)}calendar/index.html">Calendar</a>'
            f'<a href="{esc(prefix)}about/index.html">About</a></nav>')


def _embed_card(b: Embed, home_href: str) -> str:
    import yaml
    prefix = home_href[:-len("index.html")] if home_href.endswith("index.html") else ""
    yml = ROOT / "content" / "lab" / b.slug / "lab.yml"
    title = b.slug.replace("-", " ").title()
    if yml.is_file():
        try:
            title = str((yaml.safe_load(yml.read_text()) or {}).get("title") or title)
        except Exception:
            pass
    page_href = f"{prefix}lab/{b.slug}/index.html"
    # No "open in its own page" link: the piece reads as part of the story. The embedded page reports its height (postMessage) and the frame
    # grows to fit, so nothing scrolls inside a box. 760px (CSS) is the fallback if scripts are off.
    return (f'<section class="lab-embed" aria-label="{esc(title)}">'
            f'<div class="lab-embed-bar"><span class="lab-embed-title">Interactive: {esc(title)}</span></div>'
            f'<iframe src="{esc(page_href)}?embed=1" title="{esc(title)}" loading="lazy" scrolling="no"></iframe></section>'
            + EMBED_FIT_JS)


EMBED_FIT_JS = ('<script>if(!window.wqEmbedFit){window.wqEmbedFit=1;addEventListener("message",function(e){var h=e.data&&e.data.wqEmbedHeight;if(!h)return;'
                'document.querySelectorAll(".lab-embed iframe").forEach(function(f){if(f.contentWindow===e.source)f.style.height=Math.ceil(h)+"px"})})}</script>')


RELEASE_LABELS = {
    "jobs": "Employment Situation",
    "cpi": "Consumer Price Index",
    "pce": "Personal Income & Outlays",
    "jolts": "JOLTS",
    "gdp": "Gross Domestic Product",
    "eci": "Employment Cost Index",
    "ipums": "IPUMS",
}


def _related_briefings(page, home_href: str) -> str:
    if page.kind != "question":
        return ""
    prefix = home_href[:-len("index.html")] if home_href.endswith("index.html") else ""
    links = [f'<a href="{esc(prefix)}releases/{esc(c)}/index.html">{esc(RELEASE_LABELS[c])}</a>'
             for c in (page.collections or []) if c in RELEASE_LABELS]
    if not links:
        return ""
    return '<p class="related-briefings"><span>Related briefings:</span> ' + " &middot; ".join(links) + "</p>"


def _shell(*, title, body, ver, mode, home_href, footer, scripts, rehearsal=False, asset_href=None, vendor_href=None, libs=True, editions=None) -> str:
    banner = ('<div class="banner rehearsal">DRAFT preview, not reviewed or published.' + (" REHEARSAL data: a practice pull, not a release vintage." if rehearsal else "") + "</div>") if mode != "published" else ""
    robots = '<meta name="robots" content="noindex">' if mode != "published" else ""
    a = asset_href or f"assets/{ver}"          # draft: assets next to the page; published: the site-level public/assets/<hash>/
    v = vendor_href or a                       # published pages load d3 and Plot straight from public/site/vendor/
    return (f'<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">{robots}'
            f'<title>{esc(title)}</title><link rel="stylesheet" href="{a}/theme.css"><link rel="stylesheet" href="{a}/style.css"></head><body>{banner}'
            f'<header class="site"{edition_attrs(editions)}><div class="wrap"><a class="brand" href="{esc(home_href)}"><img class="brand-mark" src="{a}/mike-workbench.png" width="72" height="53" alt=""><span class="brand-name">Macro Desk</span></a>{_site_nav(home_href)}{edition_select(editions)}'
            f'</div></header><main class="wrap">{body}</main>'
            + (f'<footer class="site"><div class="wrap">{footer}</div></footer>' if footer else '')
            + (f'<script src="{v}/d3-7.9.0.min.js"></script><script src="{v}/plot-0.6.16.umd.min.js"></script><script src="{a}/png-export.js"></script><script src="{a}/video-export.js"></script><script src="{a}/renderer.js"></script>' if libs else '') + (f'<script src="{a}/editions.js"></script>' if editions and editions.get("section") != "questions" else '') + f'{scripts}</body></html>')


def _date(stamp):
    return datetime.fromisoformat(stamp.replace("Z", "+00:00")).astimezone(ZoneInfo("America/New_York")).date()


def _last_updated(stamp):
    if not stamp:
        return ""
    date = _date(stamp)
    return f'<p class="dateline">Last updated <time datetime="{date.isoformat()}">{date:%B} {date.day}, {date.year}</time></p>'


MONTHS = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]


def month_label(ym: str) -> str:
    return f"{MONTHS[int(ym[5:7]) - 1]} {ym[:4]}"


def date_label(ymd: str) -> str:
    """A question snapshot's key, YYYY-MM-DD -> "November 11, 2026"."""
    return f"{MONTHS[int(ymd[5:7]) - 1]} {int(ymd[8:10])}, {ymd[:4]}"


def quarter_label(ym: str) -> str:
    """The edition key of a quarterly release is the last month of the quarter: 2026-09 -> "2026 Q3"."""
    return f"{ym[:4]} Q{(int(ym[5:7]) - 1) // 3 + 1}"


def edition_attrs(ed) -> str:
    """Data attributes on <header class="site"> read by editions.js (published pages only). ed: {"slug","months" (newest first),"current","kind",
    optional "frequency"}. The frequency attribute is written only for a quarterly release, so a monthly page's markup is unchanged."""
    if not ed or ed.get("section") == "questions":
        return ""
    freq = ' data-edition-frequency="quarterly"' if ed.get("frequency") == "quarterly" else ""
    freq += ' data-edition-section="questions"' if ed.get("section") == "questions" else ""     # dated snapshots: keys are YYYY-MM-DD, index is questions/index.json
    return (f' data-edition-slug="{esc(ed["slug"])}" data-edition-months="{esc(",".join(ed["months"]))}" '
            f'data-edition-current="{esc(ed["current"])}" data-edition-kind="{esc(ed["kind"])}"{freq}')


def edition_select(ed) -> str:
    """Edition dropdown for the site header: every published month, newest first, the page's own month selected, the newest marked (latest).
    Navigates to the same kind of page (index.html or library.html) of the chosen month. None when there is nothing to choose between;
    editions.js refreshes the list from releases/index.json and re-applies that rule."""
    if not ed or ed.get("section") == "questions" or len(ed["months"]) < 2:
        return ""
    label = date_label if ed.get("section") == "questions" else quarter_label if ed.get("frequency") == "quarterly" else month_label
    opts = "".join(f'<option value="{esc(m)}"{" selected" if m == ed["current"] else ""}>{esc(label(m))}{" (latest)" if i == 0 else ""}</option>'
                   for i, m in enumerate(ed["months"]))
    return f'<select class="edition-select" aria-label="Edition">{opts}</select>'


def page_heading(page, meta) -> str:
    """The H1 of a briefing. A release page with a `heading` template in pages.yml names the period it covers ("October 2026 Employment Situation"):
    {period} is the edition's reference month ("October 2026"), or "2026 Q3" for a quarterly page. Otherwise the page title."""
    tpl, ref = getattr(page, "heading", None), (meta or {}).get("reference_month") or ""
    if not tpl or not re.fullmatch(r"\d{4}-\d{2}", ref):
        return page.title
    return tpl.replace("{period}", quarter_label(ref) if page.frequency == "quarterly" else month_label(ref))


def question_dateline(meta) -> str:
    """Under a question page's title: a clean Last updated date (most recent of graphics, text, or published)."""
    stamps = [meta.get(k) for k in ("graphics_updated_at", "text_updated_at", "published_at") if meta.get(k)]
    if not stamps:
        return ""
    d = max(_date(s) for s in stamps)
    return f'<p class="dateline">Last updated <time datetime="{d.isoformat()}">{d:%B} {d.day}, {d.year}</time></p>'


_FN_DEF = re.compile(r"^\[\^([A-Za-z0-9_-]+)\]:\s*(.*)$")
_FN_REF = re.compile(r"\[\^([A-Za-z0-9_-]+)\]")


def _extract_footnotes(blocks):
    """Collect Markdown footnote definitions `[^id]: text` across prose blocks and return (cleaned_texts, defs)."""
    defs = {}
    cleaned = {}
    for idx, b in enumerate(blocks):
        if not isinstance(b, Prose):
            continue
        out_lines = []
        lines = b.text.split("\n")
        i = 0
        while i < len(lines):
            m = _FN_DEF.match(lines[i])
            if m:
                key, first = m.group(1), m.group(2)
                buf = [first]
                i += 1
                while i < len(lines) and (lines[i].startswith("    ") or lines[i].startswith("\t") or (lines[i].strip() == "" and i + 1 < len(lines) and (lines[i + 1].startswith("    ") or lines[i + 1].startswith("\t")))):
                    buf.append(lines[i].strip())
                    i += 1
                defs[key] = "\n".join(buf).strip()
                continue
            out_lines.append(lines[i])
            i += 1
        cleaned[idx] = "\n".join(out_lines).strip()
    return cleaned, defs


def build_briefing(page, parsed: Parsed, meta: dict, resolved: dict, *, mode: str, home_href: str, ver: str, library_href: str = "library.html", library_label: str = "All graphics", png_titles=None,
                   asset_href=None, vendor_href=None, editions=None, answer=None, page_title=None, source_lines=False) -> str:
    """meta: {"reference_month","build_id","run_id","edition_id","edition_status","built_at"}; resolved: occurrence -> result.
    source_lines (the editor's in-page edit view only, never published): each top-level prose element carries data-src="<first>-<last>", its
    1-based line range in story.md, and a question's title and answer carry data-fm="title" / data-fm="answer"."""
    parts, specs = [], {}
    md = _md()
    cleaned_prose, fn_defs = _extract_footnotes(parsed.blocks)
    fn_order, fn_num = [], {}

    def _sub_fn_refs(rendered_html: str) -> str:
        if not fn_defs:
            return rendered_html
        def repl(m):
            key = m.group(1)
            if key not in fn_defs:
                return m.group(0)
            if key not in fn_num:
                fn_order.append(key)
                fn_num[key] = len(fn_order)
            n = fn_num[key]
            return f'<sup class="fn-ref" id="fnref-{n}"><a href="#fn-{n}">{n}</a></sup>'
        return _FN_REF.sub(repl, rendered_html)

    for idx, b in enumerate(parsed.blocks):
        if isinstance(b, Prose):
            text = cleaned_prose.get(idx, "")
            if not text:
                continue
            tokens = md.parse(text)
            span = ""
            if source_lines:
                if text == b.text.strip():          # no footnote definitions were lifted out, so token line maps match the file
                    for t in tokens:
                        if t.level == 0 and t.map and t.nesting >= 0 and t.type != "inline":
                            t.attrSet("data-src", f"{b.line + t.map[0]}-{b.line + t.map[1] - 1}")
                else:                               # edit the whole block, definitions included
                    span = f' data-src="{b.line}-{b.line + b.text.count(chr(10))}"'
            rendered = _sub_fn_refs(md.renderer.render(tokens, md.options, {}))
            parts.append(f'<div class="prose"{span}>{rendered}</div>')
        elif isinstance(b, Embed):
            parts.append(_embed_card(b, home_href))
        else:
            r = resolved.get(b.occurrence) or {"status": "unknown", "reason": "Not resolved."}
            # The title lives in the graphic: a title in the story tag, else a saved rewrite, else the chart's own title. Never the section subhead above it.
            sp = r.get("spec") or {}
            title = b.title or (png_titles or {}).get(b.chart_id) or sp.get("title", "")
            parts.append(_card(b, r, title))
            if r.get("status") == "built":
                specs[b.occurrence] = {**sp, "title": title, "png_title": title}
    if fn_order:
        items = []
        for n, key in enumerate(fn_order, start=1):
            fn_html = md.renderer.render(md.parse(fn_defs[key]), md.options, {}).strip()
            back = f' <a class="fn-back" href="#fnref-{n}" aria-label="Back to text">\u21a9</a>'
            if fn_html.endswith("</p>"):
                fn_html = fn_html[:-4] + back + "</p>"
            else:
                fn_html += back
            items.append(f'<li id="fn-{n}">{fn_html}</li>')
        parts.append('<section class="footnotes" role="doc-endnotes" aria-label="Footnotes"><ol>' + "".join(items) + "</ol></section>")
    kicker = '<p class="page-kicker">The Big Questions</p>' if page.kind == "question" else ""
    fm_title, fm_answer = (' data-fm="title"', ' data-fm="answer"') if source_lines and page.kind == "question" else ("", "")
    body = (f'<article class="briefing">{kicker}<h1{fm_title}>{esc(page_title or page_heading(page, meta))}</h1>'
            + (f'<p class="answer-deck"{fm_answer}>{esc(answer or "")}</p>' if answer or fm_answer else "") + (question_dateline(meta) if page.kind == "question" else _last_updated(meta.get("published_at"))) + "\n".join(parts)
            + f'</article><script id="specs" type="application/json">{_json(specs)}</script>')
    if library_href:
        body += f'<p class="all-graphics-link briefing"><a href="{esc(library_href)}">{esc(library_label)}</a></p>'
    ed = esc(meta.get("edition_id") or "none (neutral titles)")
    tail = (f"Published {esc(meta['published_at'])}." if mode == "published" and meta.get("published_at")
            else f"Edition {ed} ({esc(meta.get('edition_status') or 'n/a')}).")
    srcs = meta.get("sources") or []
    if len(srcs) > 1 or page.kind == "question":       # cross-collection or question page: show every source's own period
        data = "Data: " + "; ".join(f"{esc(source_label(x['collection'], x['reference_month']))} (build <code>{esc(x['build_id'])}</code>)" for x in srcs) + ". "
    else:
        source = data_source(srcs[0]["collection"] if srcs else (page.collections[0] if page.collections else ""))
        data = f"Data: {esc(source)}. Run <code>{esc(meta['run_id'])}</code> (reference {esc(meta['reference_month'])}). Build <code>{esc(meta['build_id'])}</code>. "
    if page.kind == "question":          # keep question pages clean without build-ID footer clutter
        footer = ""
    else:
        footer = data + (f"Edition {ed}. " if mode == "published" else "") + tail
    return _shell(title=page_title or page_heading(page, meta), body=body, ver=ver, mode=mode, home_href=home_href,
                  footer=footer, scripts=MOUNT_JS, rehearsal=bool(meta.get("rehearsal")), asset_href=asset_href, vendor_href=vendor_href, editions=editions)


def build_library(meta, body, *, mode, home_href, ver, title="All graphics", rehearsal=False, png_titles=None, editor_page=None, asset_href=None, vendor_href=None, editions=None, source="BLS"):
    footer = f"Data: {esc(source)}. Build <code>{esc(meta['build_id'])}</code> (reference {esc(meta['reference_month'])})."
    editor_script = (f'<script src="/static/editor/png-title.js" data-editor-page="{esc(editor_page)}"></script>' if editor_page else "")
    back = '<p class="back-to-briefing"><a href="index.html">&larr; Back to briefing</a></p>'
    return _shell(title=title, body=back + body, ver=ver, mode=mode, home_href=home_href,
                  footer=footer, scripts=editor_script + f'<script id="png-titles" type="application/json">{_json(png_titles or {})}</script>' + MOUNT_JS + f'<script src="{asset_href or f"assets/{ver}"}/chartbook.js"></script>', rehearsal=rehearsal, asset_href=asset_href, vendor_href=vendor_href, editions=editions)


def relhome(out_dir: Path) -> str:
    return os.path.relpath(ROOT / "public" / "index.html", out_dir).replace(os.sep, "/")
