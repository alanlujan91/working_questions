"""Open Graph / Twitter Card metadata and 1200x630 PNG social card generation."""
import hashlib
import html
import io
import json
import math
import os
import re
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

from . import assemble

ROOT = Path(__file__).resolve().parent.parent
SITE_URL = "https://workingmacro.org/"
SITE_NAME = "Working Macro"
SITE_DESCRIPTION = "U.S. macroeconomic data, release briefings, and interactive charts by Mike Konczal."

FONT_DIR = ROOT / "public" / "site" / "fonts"
ART_PATH = ROOT / "public" / "site" / "mike-workbench.png"

# Palette from public/site/theme.css
BG = "#ffffff"
INK = "#16191d"
MUTED = "#4e5c5e"
ACCENT = "#0f5c66"
RULE = "#d2dfe0"

CARD_W = 1200
CARD_H = 630

# Headline stats for each release card (<= 3 per release). Missing/null latest values are skipped cleanly.
RELEASE_STATS: dict[str, tuple[dict, ...]] = {
    "jobs": (
        {"chart": "jobs-payroll-revisions", "key": "sa_1st", "label": "Payrolls (1st est.)", "decimals": 0, "suffix": "k", "signed": True},
        {"chart": "jobs-unemployment-rate", "key": "unrate", "label": "Unemployment rate", "decimals": 1, "suffix": "%"},
        {"chart": "jobs-prime-age", "key": "epop", "label": "Prime-age EPOP", "decimals": 1, "suffix": "%"},
    ),
    "cpi": (
        {"chart": "cpi-core-momentum", "key": "m1", "label": "Core CPI, 1-month ann.", "decimals": 1, "suffix": "%"},
        {"chart": "cpi-core-momentum", "key": "m3", "label": "Core CPI, 3-month ann.", "decimals": 1, "suffix": "%"},
        {"chart": "cpi-breadth-all", "key": "pct", "label": "Items rising 3% or more", "decimals": 0, "suffix": "%"},
    ),
    "pce": (
        {"chart": "pce-core-momentum", "key": "m1", "label": "Core PCE, 1-month ann.", "decimals": 1, "suffix": "%"},
        {"chart": "pce-core-momentum", "key": "m3", "label": "Core PCE, 3-month ann.", "decimals": 1, "suffix": "%"},
        {"chart": "pce-core-momentum", "key": "m6", "label": "Core PCE, 6-month ann.", "decimals": 1, "suffix": "%"},
    ),
    "jolts": (
        {"chart": "jolts-three-measures-2017-18", "key": "Job openings", "label": "Job openings rate", "decimals": 1, "suffix": "%"},
        {"chart": "jolts-three-measures-2017-18", "key": "Hires", "label": "Hires rate", "decimals": 1, "suffix": "%"},
        {"chart": "jolts-three-measures-2017-18", "key": "Quits", "label": "Quits rate", "decimals": 1, "suffix": "%"},
    ),
    "gdp": (
        {"chart": "gdp-growth-overview", "key": "Real GDP", "label": "Real GDP (Q/Q ann.)", "decimals": 1, "suffix": "%"},
        {"chart": "gdp-growth-overview", "key": "Final sales to private domestic purchasers", "label": "Private final sales", "decimals": 1, "suffix": "%"},
        {"chart": "gdp-revisions-measures", "row_name": "GDI", "label": "Real GDI (Q/Q ann.)", "decimals": 1, "suffix": "%"},
    ),
    "eci": (
        {"chart": "eci-four-measures", "key": "Wages and salaries, private industry workers", "label": "Private wages (Q/Q ann.)", "decimals": 1, "suffix": "%"},
        {"chart": "eci-four-measures", "key": "Total compensation, private industry workers", "label": "Private comp. (Q/Q ann.)", "decimals": 1, "suffix": "%"},
        {"chart": "eci-wages-vs-cpi-yoy", "key": "wages", "label": "Private wages (YoY)", "decimals": 1, "suffix": "%"},
    ),
    "productivity": (
        {"chart": "prod-quarterly", "key": "qq", "label": "Productivity (Q/Q ann.)", "decimals": 1, "suffix": "%"},
        {"chart": "prod-quarterly", "key": "yoy", "label": "Productivity (YoY)", "decimals": 1, "suffix": "%"},
        {"chart": "ulc-growth", "key": "qq", "label": "Unit labor costs (Q/Q ann.)", "decimals": 1, "suffix": "%"},
    ),
    "ipums": (
        {"chart": "ipums-young-college-unemployment", "key": "s1", "label": "Young BA unemp. rate", "decimals": 1, "suffix": "%"},
        {"chart": "ipums-young-unemployment-relative", "key": "s2", "label": "Young BA relative unemp.", "decimals": 2, "suffix": "×"},
        {"chart": "ipums-mothers-participation", "key": "s1", "label": "Mothers of under-6 LFPR", "decimals": 1, "suffix": "%"},
    ),
}

_OG_BLOCK_RE = re.compile(r"<!--og:start-->.*?<!--og:end-->", re.S)


def meta_tags(
    *,
    title: str,
    description: str,
    url: str,
    image_url: str,
    image_alt: str,
    og_type: str = "website",
    include_description_meta: bool = True,
) -> str:
    """Build Open Graph and Twitter Card <meta> tags."""
    esc = lambda v: html.escape(str(v), quote=True)
    tags = []
    if include_description_meta and description:
        tags.append(f'<meta name="description" content="{esc(description)}">')
    tags.extend([
        f'<meta property="og:site_name" content="{esc(SITE_NAME)}">',
        f'<meta property="og:type" content="{esc(og_type)}">',
        f'<meta property="og:title" content="{esc(title)}">',
        f'<meta property="og:description" content="{esc(description)}">',
        f'<meta property="og:url" content="{esc(url)}">',
        f'<meta property="og:image" content="{esc(image_url)}">',
        '<meta property="og:image:width" content="1200">',
        '<meta property="og:image:height" content="630">',
        f'<meta property="og:image:alt" content="{esc(image_alt)}">',
        '<meta name="twitter:card" content="summary_large_image">',
        f'<meta name="twitter:title" content="{esc(title)}">',
        f'<meta name="twitter:description" content="{esc(description)}">',
        f'<meta name="twitter:image" content="{esc(image_url)}">',
    ])
    return "".join(tags)


def image_url_with_version(rel_path: str, png_bytes: bytes) -> str:
    ver = hashlib.sha256(png_bytes).hexdigest()[:8]
    return f"{SITE_URL}{rel_path.lstrip('/')}?v={ver}"


def site_image_url(public_root: Path | None = None) -> str:
    candidates = []
    if public_root is not None:
        candidates.append(public_root / "site" / "og-site.png")
    candidates.append(ROOT / "public" / "site" / "og-site.png")
    for p in candidates:
        if p.is_file():
            return image_url_with_version("site/og-site.png", p.read_bytes())
    return f"{SITE_URL}site/og-site.png"


def inject_meta(html_text: str, meta_block: str) -> str:
    """Idempotently replace any managed <!--og:start-->...<!--og:end--> block right after </title>."""
    cleaned = _OG_BLOCK_RE.sub("", html_text)
    wrapped = f"<!--og:start-->{meta_block}<!--og:end-->"
    m = re.search(r"</title>", cleaned, re.I)
    if m:
        return cleaned[:m.end()] + wrapped + cleaned[m.end():]
    m = re.search(r"</head>", cleaned, re.I)
    if m:
        return cleaned[:m.start()] + wrapped + cleaned[m.start():]
    return wrapped + cleaned


def _load_spec(chart_id: str, build_dir: Path | None, resolved_specs: dict | None) -> dict | None:
    if build_dir is not None:
        p = build_dir / "charts" / chart_id / "spec.json"
        if p.is_file():
            try:
                return json.loads(p.read_text(encoding="utf-8"))
            except (OSError, ValueError):
                pass
    if resolved_specs:
        for sp in resolved_specs.values():
            if isinstance(sp, dict) and sp.get("id") == chart_id:
                return sp
    return None


def _is_valid_num(val) -> bool:
    return isinstance(val, (int, float)) and not isinstance(val, bool) and not (math.isnan(val) or math.isinf(val))


def extract_release_stats(slug: str, build_dir: Path | None, resolved_specs: dict | None = None) -> list[tuple[str, str]]:
    """Extract up to 3 formatted (label, value) pairs from the collection build; skip missing/null latest values."""
    items = RELEASE_STATS.get(slug) or ()
    out: list[tuple[str, str]] = []
    cache: dict[str, dict | None] = {}
    for item in items:
        cid = item["chart"]
        if cid not in cache:
            cache[cid] = _load_spec(cid, build_dir, resolved_specs)
        sp = cache[cid]
        if not isinstance(sp, dict):
            continue
        data = sp.get("data")
        if not isinstance(data, list) or not data:
            continue
        val = None
        if item.get("row_name"):
            target = item["row_name"]
            for row in data:
                if isinstance(row, dict) and row.get("name") == target:
                    val = row.get("value")
                    break
        else:
            last = data[-1]
            if isinstance(last, dict):
                val = last.get(item["key"])
        if not _is_valid_num(val):
            continue
        fmt = assemble._fmt_value(
            val,
            {"decimals": item.get("decimals", 1), "suffix": item.get("suffix", ""), "signed": item.get("signed", False)},
        )
        out.append((item["label"], fmt))
    return out


def release_description(stats: list[tuple[str, str]], heading: str) -> str:
    if not stats:
        return f"{heading} charts and data from Working Macro."
    summary = "; ".join(f"{lbl}: {val}" for lbl, val in stats)
    return f"{summary}. Charts and data from Working Macro."


# ---------------------------------------------------------------------------
# Card rendering (Pillow, deterministic PNG bytes, thread-safe per-call fonts)
# ---------------------------------------------------------------------------

def _load_newsreader(size: int, weight_name: bytes) -> ImageFont.FreeTypeFont:
    font = ImageFont.truetype(str(FONT_DIR / "newsreader.ttf"), size)
    try:
        if weight_name in font.get_variation_names():
            font.set_variation_by_name(weight_name)
    except Exception:
        pass
    return font


def _load_jost(size: int, weight: int = 400) -> ImageFont.FreeTypeFont:
    path = FONT_DIR / f"jost-{weight}.ttf"
    if not path.exists():
        path = FONT_DIR / "jost-400.ttf"
    return ImageFont.truetype(str(path), size)


def _wrap_text(text: str, font: ImageFont.FreeTypeFont, max_width: int) -> list[str]:
    words = " ".join(str(text or "").split()).split()
    if not words:
        return []
    lines: list[str] = []
    current = ""
    for word in words:
        candidate = word if not current else f"{current} {word}"
        if font.getlength(candidate) <= max_width:
            current = candidate
        else:
            if current:
                lines.append(current)
            current = word
    if current:
        lines.append(current)
    return lines


def _clamp_lines(lines: list[str], max_lines: int, font: ImageFont.FreeTypeFont, max_width: int) -> list[str]:
    if len(lines) <= max_lines:
        return lines
    kept = lines[:max_lines]
    last = kept[-1]
    while last and font.getlength(last + "…") > max_width:
        last = last.rsplit(" ", 1)[0] if " " in last else last[:-1]
    kept[-1] = (last.rstrip(".,;: ") + "…") if last else "…"
    return kept


def _draw_wrapped(draw: ImageDraw.ImageDraw, x: int, y: int, lines: list[str], font: ImageFont.FreeTypeFont, fill: str, line_height: int) -> int:
    cur_y = y
    for line in lines:
        draw.text((x, cur_y), line, font=font, fill=fill)
        cur_y += line_height
    return cur_y


def _scale_width(path: Path, target_width: int) -> Image.Image:
    img = Image.open(path).convert("RGBA")
    w, h = img.size
    return img.resize((target_width, round(h * target_width / w)), Image.Resampling.LANCZOS)


def _fit_within(path: Path, max_w: int, max_h: int) -> Image.Image:
    img = Image.open(path).convert("RGBA")
    w, h = img.size
    scale = min(max_w / w, max_h / h)
    return img.resize((max(1, round(w * scale)), max(1, round(h * scale))), Image.Resampling.LANCZOS)


def _new_card_with_masthead(section_label: str) -> tuple[Image.Image, ImageDraw.ImageDraw]:
    img = Image.new("RGB", (CARD_W, CARD_H), BG)
    draw = ImageDraw.Draw(img)
    draw.rectangle((0, 0, CARD_W, 10), fill=ACCENT)

    left, right = 76, 1124
    art_y = 44
    mini_art = _scale_width(ART_PATH, 76)
    img.paste(mini_art, (left, art_y), mini_art)

    brand_font = _load_newsreader(30, b"Medium")
    brand_x = left + mini_art.width + 16
    bb = brand_font.getbbox(SITE_NAME)
    brand_y = art_y + (mini_art.height - (bb[3] - bb[1])) // 2 - bb[1] + 2
    draw.text((brand_x, brand_y), SITE_NAME, font=brand_font, fill=INK)

    cat_font = _load_jost(21, 500)
    cw = cat_font.getlength(section_label)
    cb = cat_font.getbbox(section_label)
    cat_y = art_y + (mini_art.height - (cb[3] - cb[1])) // 2 - cb[1] + 2
    draw.text((right - cw, cat_y), section_label, font=cat_font, fill=ACCENT)

    draw.line((left, 124, right, 124), fill=RULE, width=1)
    return img, draw


def _draw_footer_right(draw: ImageDraw.ImageDraw, text: str, y: int = 552) -> None:
    if not text:
        return
    font = _load_jost(21, 500)
    draw.text((1124 - font.getlength(text), y), text, font=font, fill=MUTED)


def _png_bytes(img: Image.Image) -> bytes:
    buf = io.BytesIO()
    img.save(buf, "PNG", optimize=True)
    return buf.getvalue()


def _write_png_if_changed(out_path: Path, img: Image.Image) -> bytes:
    data = _png_bytes(img)
    if out_path.is_file() and out_path.read_bytes() == data:
        return data
    out_path.parent.mkdir(parents=True, exist_ok=True)
    tmp = out_path.with_name(f".{out_path.name}.tmp.{os.getpid()}")
    tmp.write_bytes(data)
    os.replace(tmp, out_path)
    return data


def render_site_card(out_path: Path) -> bytes:
    img = Image.new("RGB", (CARD_W, CARD_H), BG)
    draw = ImageDraw.Draw(img)
    draw.rectangle((0, 0, CARD_W, 10), fill=ACCENT)

    art = _scale_width(ART_PATH, 490)
    img.paste(art, (646, (CARD_H - art.height) // 2 + 4), art)

    x, max_w = 76, 528
    title_font = _load_newsreader(76, b"SemiBold")
    deck_font = _load_jost(28, 400)
    title_lines = _wrap_text(SITE_NAME, title_font, max_w)
    deck_lines = _wrap_text(SITE_DESCRIPTION, deck_font, max_w)
    title_lh, deck_lh = 82, 40
    block_h = len(title_lines) * title_lh + 24 + 4 + 28 + len(deck_lines) * deck_lh
    start_y = max(110, (CARD_H - block_h) // 2 - 14)

    y_after = _draw_wrapped(draw, x, start_y, title_lines, title_font, INK, title_lh)
    rule_y = y_after + 14
    draw.rectangle((x, rule_y, x + 52, rule_y + 4), fill=ACCENT)
    _draw_wrapped(draw, x, rule_y + 4 + 28, deck_lines, deck_font, MUTED, deck_lh)
    return _write_png_if_changed(out_path, img)


def ensure_site_card(public_root: Path) -> Path | None:
    site_dir = public_root / "site"
    if site_dir.is_symlink() or not site_dir.is_dir():
        return None
    out = site_dir / "og-site.png"
    render_site_card(out)
    return out


def render_question_card(title: str, answer: str | None, out_path: Path) -> bytes:
    img, draw = _new_card_with_masthead("Question")
    left = 76

    chosen_size, title_lines = 44, []
    for size in (60, 52, 44):
        font = _load_newsreader(size, b"SemiBold")
        lines = _wrap_text(title, font, 1048)
        chosen_size, title_lines = size, lines
        if len(lines) <= 2:
            break
    title_font = _load_newsreader(chosen_size, b"SemiBold")
    title_lines = _clamp_lines(title_lines, 3, title_font, 1048)
    title_lh = round(chosen_size * 1.16)
    y_after_head = _draw_wrapped(draw, left, 166, title_lines, title_font, INK, title_lh)

    clean_ans = " ".join(str(answer or "").split())
    if clean_ans:
        ans_size = 29
        ans_font = _load_jost(ans_size, 400)
        ans_lines = _wrap_text(clean_ans, ans_font, 940)
        if len(ans_lines) > 3:
            ans_size = 26
            ans_font = _load_jost(ans_size, 400)
            ans_lines = _wrap_text(clean_ans, ans_font, 940)
        ans_lines = _clamp_lines(ans_lines, 4, ans_font, 940)
        ans_lh = round(ans_size * 1.44)
        ans_y = y_after_head + 26
        first_bb = ans_font.getbbox(ans_lines[0])
        last_bb = ans_font.getbbox(ans_lines[-1])
        bar_top = ans_y + first_bb[1]
        bar_bottom = ans_y + (len(ans_lines) - 1) * ans_lh + last_bb[3]
        draw.rectangle((left, bar_top, left + 4, bar_bottom), fill=ACCENT)
        _draw_wrapped(draw, left + 26, ans_y, ans_lines, ans_font, MUTED, ans_lh)

    _draw_footer_right(draw, "Mike Konczal", y=552)
    return _write_png_if_changed(out_path, img)


def render_release_card(heading: str, stats: list[tuple[str, str]], updated_label: str, out_path: Path) -> bytes:
    img, draw = _new_card_with_masthead("Data release")
    left = 76

    chosen_size, title_lines = 40, []
    for size in (54, 46, 40):
        font = _load_newsreader(size, b"SemiBold")
        lines = _wrap_text(heading, font, 1048)
        chosen_size, title_lines = size, lines
        if len(lines) <= 2:
            break
    title_font = _load_newsreader(chosen_size, b"SemiBold")
    title_lines = _clamp_lines(title_lines, 2, title_font, 1048)
    title_lh = round(chosen_size * 1.18)
    y_after_title = _draw_wrapped(draw, left, 166, title_lines, title_font, INK, title_lh)

    if stats:
        shown = stats[:3]
        if len(shown) == 3:
            col_xs, col_w = (76, 436, 796), 320
        elif len(shown) == 2:
            col_xs, col_w = (76, 520), 420
        else:
            col_xs, col_w = (76,), 600
        stat_y = max(298, y_after_title + 44)
        num_font = _load_jost(56, 600)
        lbl_font = _load_jost(21, 400)
        for cx, (lbl, val) in zip(col_xs, shown):
            draw.rectangle((cx, stat_y, cx + 32, stat_y + 3), fill=ACCENT)
            draw.text((cx, stat_y + 18), val, font=num_font, fill=INK)
            lbl_lines = _clamp_lines(_wrap_text(lbl, lbl_font, col_w), 2, lbl_font, col_w)
            _draw_wrapped(draw, cx, stat_y + 92, lbl_lines, lbl_font, MUTED, 28)
    else:
        rule_y = y_after_title + 26
        draw.rectangle((left, rule_y, left + 48, rule_y + 3), fill=ACCENT)
        sub_font = _load_jost(26, 400)
        draw.text((left, rule_y + 24), "Charts and data from Working Macro.", font=sub_font, fill=MUTED)

    _draw_footer_right(draw, updated_label, y=552)
    return _write_png_if_changed(out_path, img)


def render_lab_card(title: str, description: str, thumb_path: Path | None, out_path: Path) -> bytes:
    img, draw = _new_card_with_masthead("Data Visualization Lab")
    left = 76

    thumb = None
    if thumb_path is not None and thumb_path.is_file():
        try:
            thumb = _fit_within(thumb_path, 560, 356)
        except Exception:
            thumb = None

    if thumb is not None:
        col_w = 448
        chosen_size, title_lines = 36, []
        for size in (48, 42, 36):
            font = _load_newsreader(size, b"SemiBold")
            lines = _wrap_text(title, font, col_w)
            chosen_size, title_lines = size, lines
            if len(lines) <= 3:
                break
        title_font = _load_newsreader(chosen_size, b"SemiBold")
        title_lines = _clamp_lines(title_lines, 3, title_font, col_w)
        title_lh = round(chosen_size * 1.16)

        desc_size = 24
        desc_font = _load_jost(desc_size, 400)
        desc_lines = _wrap_text(description, desc_font, col_w)
        if len(desc_lines) > 4:
            desc_size = 22
            desc_font = _load_jost(desc_size, 400)
            desc_lines = _wrap_text(description, desc_font, col_w)
        desc_lines = _clamp_lines(desc_lines, 4, desc_font, col_w)
        desc_lh = round(desc_size * 1.44)

        block_h = len(title_lines) * title_lh + 18 + 3 + 22 + len(desc_lines) * desc_lh
        start_y = max(154, 158 + (362 - block_h) // 2 - 6)
        y_after = _draw_wrapped(draw, left, start_y, title_lines, title_font, INK, title_lh)
        rule_y = y_after + 12
        draw.rectangle((left, rule_y, left + 44, rule_y + 3), fill=ACCENT)
        _draw_wrapped(draw, left, rule_y + 24, desc_lines, desc_font, MUTED, desc_lh)

        tx = 564 + (560 - thumb.width) // 2
        ty = 158 + (362 - thumb.height) // 2
        img.paste(thumb, (tx, ty), thumb)
        draw.rectangle((tx, ty, tx + thumb.width - 1, ty + thumb.height - 1), outline=RULE, width=1)
    else:
        chosen_size, title_lines = 44, []
        for size in (56, 48, 44):
            font = _load_newsreader(size, b"SemiBold")
            lines = _wrap_text(title, font, 1020)
            chosen_size, title_lines = size, lines
            if len(lines) <= 2:
                break
        title_font = _load_newsreader(chosen_size, b"SemiBold")
        title_lines = _clamp_lines(title_lines, 3, title_font, 1020)
        y_after = _draw_wrapped(draw, left, 174, title_lines, title_font, INK, round(chosen_size * 1.16))
        rule_y = y_after + 18
        draw.rectangle((left, rule_y, left + 48, rule_y + 3), fill=ACCENT)
        desc_font = _load_jost(28, 400)
        desc_lines = _clamp_lines(_wrap_text(description, desc_font, 940), 4, desc_font, 940)
        _draw_wrapped(draw, left, rule_y + 26, desc_lines, desc_font, MUTED, 40)

    _draw_footer_right(draw, "Mike Konczal", y=556)
    return _write_png_if_changed(out_path, img)
