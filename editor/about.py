"""About page: content/about/about.md is the source of truth; `python3 -m editor about publish` renders it to public/about/index.html.

The file is plain Markdown (paragraphs, ## headings, emphasis, links, lists, blockquotes). The page title, the link back home and the
look come from the template here and public/site/about.css, so editing the text never touches layout. Raw HTML and images are disabled,
the same as story pages. Nothing here reads the clock or the network.
"""
import html
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

from . import frontmatter
from .assemble import render_prose

ROOT = Path(__file__).resolve().parent.parent
TITLE = "About this page"
SOURCE = Path("content") / "about" / "about.md"
OUTPUT = Path("public") / "about" / "index.html"

TASK_MODEL_MARKER = "[[figure:labor-augmenting-model]]"

TASK_MODEL_HTML = (
    '<figure class="about-fig about-fig-wide" id="wq-labor-model">'
    '<div class="tm-legend" aria-label="Color key">'
    '<span class="tm-leg-item"><span class="tm-sw tm-sw-ai"></span>Automated / AI</span>'
    '<span class="tm-leg-item"><span class="tm-sw tm-sw-me"></span>My work</span>'
    '<span class="tm-leg-item"><span class="tm-sw tm-sw-new"></span>New work (reinstatement)</span>'
    '<span class="tm-leg-item"><span class="tm-sw tm-sw-offload"></span>Offloaded to AI</span>'
    '</div>'
    '<div class="tm-grid">'
    '<div class="tm-spectrum"><span class="tm-spectrum-left">Routine / codifiable</span><span class="tm-spectrum-right">Judgment &amp; new territory</span></div>'
    # Stage 1: Before AI (8 tasks)
    '<div class="tm-row">'
    '<div class="tm-rail">'
    '<div><h3 class="tm-title">1. Before AI</h3><p class="tm-desc">Scripts pull raw data; seven tasks from cleaning to public argument fill the work week.</p></div>'
    '<div class="tm-week"><div class="tm-week-lbl"><span>Work week</span><span>100% existing</span></div><div class="tm-bar"><span class="tm-seg-me" style="width:100%"></span></div></div>'
    '</div>'
    '<div class="tm-stage">'
    '<svg viewBox="0 0 685 88" role="img" aria-label="Stage 1 Before AI: 1 automated task and 7 human tasks">'
    '<rect x="1" y="6" width="80" height="58" rx="2" fill="#16191d"/>'
    '<text x="41" y="31" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">API pulls</text>'
    '<text x="41" y="46" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">&amp; scripts</text>'
    '<rect x="87.2" y="6" width="80" height="58" rx="2" fill="#0f5c66"/>'
    '<text x="127.2" y="31" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">Clean &amp;</text>'
    '<text x="127.2" y="46" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">merge data</text>'
    '<rect x="173.4" y="6" width="80" height="58" rx="2" fill="#0f5c66"/>'
    '<text x="213.4" y="31" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">Build new</text>'
    '<text x="213.4" y="46" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">charts</text>'
    '<rect x="259.6" y="6" width="80" height="58" rx="2" fill="#0f5c66"/>'
    '<text x="299.6" y="31" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">Policy</text>'
    '<text x="299.6" y="46" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">summaries</text>'
    '<rect x="345.8" y="6" width="80" height="58" rx="2" fill="#0f5c66"/>'
    '<text x="385.8" y="31" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">Macro</text>'
    '<text x="385.8" y="46" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">monitoring</text>'
    '<rect x="432" y="6" width="80" height="58" rx="2" fill="#0f5c66"/>'
    '<text x="472" y="31" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">Judgment</text>'
    '<text x="472" y="46" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">&amp; tradeoffs</text>'
    '<rect x="518.2" y="6" width="80" height="58" rx="2" fill="#0f5c66"/>'
    '<text x="558.2" y="31" font-size="10.4" font-weight="600" fill="#ffffff" text-anchor="middle">Real-world &amp;</text>'
    '<text x="558.2" y="46" font-size="10.4" font-weight="600" fill="#ffffff" text-anchor="middle">political reality</text>'
    '<rect x="604.4" y="6" width="80" height="58" rx="2" fill="#0f5c66"/>'
    '<text x="644.4" y="31" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">Public</text>'
    '<text x="644.4" y="46" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">argument</text>'
    '<line x1="84.1" y1="1" x2="84.1" y2="70" stroke="#16191d" stroke-width="1.8" stroke-dasharray="3 3"/>'
    '<text x="84.1" y="84" font-size="10.5" font-weight="600" fill="#16191d" text-anchor="middle">Automated edge (I)</text>'
    '</svg>'
    '</div>'
    '</div>'
    # Stage 2: Automation / displacement (same 8 tasks aligned 1-to-1)
    '<div class="tm-row">'
    '<div class="tm-rail">'
    '<div><h3 class="tm-title tm-title-warn">2. Automation (displacement)</h3><p class="tm-desc">AI takes cleaning, charts, and policy summaries. Over 40% of the week opens up—if nothing fills it, pay or jobs shrink.</p></div>'
    '<div class="tm-week"><div class="tm-week-lbl"><span>Work week</span><span class="tm-week-warn">57% me, 43% freed</span></div><div class="tm-bar"><span class="tm-seg-me" style="width:57%"></span><span class="tm-seg-freed" style="width:43%"></span></div></div>'
    '</div>'
    '<div class="tm-stage">'
    '<svg viewBox="0 0 685 98" role="img" aria-label="Stage 2 Automation: AI takes 3 more tasks, leaving 4 human tasks and 43 percent freed hours">'
    '<text x="213.4" y="13" font-size="10.8" font-weight="600" fill="#16191d" text-anchor="middle">3 tasks shift to AI →</text>'
    '<rect x="1" y="21" width="80" height="58" rx="2" fill="#16191d"/>'
    '<text x="41" y="46" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">API pulls</text>'
    '<text x="41" y="61" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">&amp; scripts</text>'
    '<rect x="87.2" y="21" width="80" height="58" rx="2" fill="#16191d"/>'
    '<text x="127.2" y="46" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">Clean &amp;</text>'
    '<text x="127.2" y="61" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">merge data</text>'
    '<rect x="173.4" y="21" width="80" height="58" rx="2" fill="#16191d"/>'
    '<text x="213.4" y="46" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">Build new</text>'
    '<text x="213.4" y="61" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">charts</text>'
    '<rect x="259.6" y="21" width="80" height="58" rx="2" fill="#16191d"/>'
    '<text x="299.6" y="46" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">Policy</text>'
    '<text x="299.6" y="61" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">summaries</text>'
    '<rect x="345.8" y="21" width="80" height="58" rx="2" fill="#0f5c66"/>'
    '<text x="385.8" y="46" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">Macro</text>'
    '<text x="385.8" y="61" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">monitoring</text>'
    '<rect x="432" y="21" width="80" height="58" rx="2" fill="#0f5c66"/>'
    '<text x="472" y="46" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">Judgment</text>'
    '<text x="472" y="61" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">&amp; tradeoffs</text>'
    '<rect x="518.2" y="21" width="80" height="58" rx="2" fill="#0f5c66"/>'
    '<text x="558.2" y="46" font-size="10.4" font-weight="600" fill="#ffffff" text-anchor="middle">Real-world &amp;</text>'
    '<text x="558.2" y="61" font-size="10.4" font-weight="600" fill="#ffffff" text-anchor="middle">political reality</text>'
    '<rect x="604.4" y="21" width="80" height="58" rx="2" fill="#0f5c66"/>'
    '<text x="644.4" y="46" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">Public</text>'
    '<text x="644.4" y="61" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">argument</text>'
    '<line x1="342.7" y1="15" x2="342.7" y2="85" stroke="#16191d" stroke-width="1.8" stroke-dasharray="3 3"/>'
    '<text x="342.7" y="96" font-size="10.5" font-weight="600" fill="#16191d" text-anchor="middle">AI edge (I)</text>'
    '</svg>'
    '</div>'
    '</div>'
    # Stage 3: Augmentation & new tasks (collapsed AI stub + 4 augmented + 2 flat new work)
    '<div class="tm-row">'
    '<div class="tm-rail">'
    '<div><h3 class="tm-title tm-title-teal">3. Augmentation &amp; new tasks</h3><p class="tm-desc">Freed hours deepen human choke points (higher output/hr) and open genuinely new work on the right.</p></div>'
    '<div class="tm-week"><div class="tm-week-lbl"><span>Work week</span><span class="tm-week-teal">65% deeper, 35% new</span></div><div class="tm-bar"><span class="tm-seg-me" style="width:65%"></span><span class="tm-seg-new" style="width:35%"></span></div></div>'
    '</div>'
    '<div class="tm-stage">'
    '<svg viewBox="0 0 685 138" role="img" aria-label="Stage 3 Augmentation and new tasks: 4 automated tasks offloaded to AI on the left, 4 human choke points rising above pre-AI output per hour, and 2 new tasks at baseline height on the right">'
    '<path d="M 110 21 V 15 H 491 V 21" fill="none" stroke="#0f5c66" stroke-width="1.5"/>'
    '<text x="300.5" y="10" font-size="11" font-weight="600" fill="#0f5c66" text-anchor="middle">Higher output / hr (augmentation bet)</text>'
    '<path d="M 498 46 V 40 H 684 V 46" fill="none" stroke="#d55e00" stroke-width="1.5"/>'
    '<text x="591" y="34" font-size="11.5" font-weight="600" fill="#d55e00" text-anchor="middle">New work (reinstatement)</text>'
    '<line x1="1" y1="52" x2="493" y2="52" stroke="#8b95a0" stroke-width="1.1" stroke-dasharray="4 3"/>'
    '<text x="1" y="45" font-size="10" fill="#4e5c5e">Pre-AI output / hr</text>'
    '<rect x="1" y="56" width="94" height="54" rx="2" fill="#f2f6f6" stroke="#d2dfe0" stroke-width="1.2"/>'
    '<text x="48" y="79" font-size="10.5" font-weight="600" fill="#4e5c5e" text-anchor="middle">4 tasks</text>'
    '<text x="48" y="94" font-size="10.2" fill="#4e5c5e" text-anchor="middle">run by AI</text>'
    '<line x1="102.5" y1="24" x2="102.5" y2="117" stroke="#16191d" stroke-width="1.8" stroke-dasharray="3 3"/>'
    '<text x="102.5" y="131" font-size="10.5" font-weight="600" fill="#16191d" text-anchor="middle">AI edge (I)</text>'
    '<rect x="110" y="28" width="90" height="24" rx="2" fill="#e3f0f1" stroke="#0f5c66" stroke-width="1.2"/>'
    '<text x="155" y="44" font-size="10.5" font-weight="600" fill="#0f5c66" text-anchor="middle">↑ More / hr</text>'
    '<rect x="110" y="52" width="90" height="58" rx="2" fill="#0f5c66"/>'
    '<text x="155" y="77" font-size="11.5" font-weight="600" fill="#ffffff" text-anchor="middle">Macro</text>'
    '<text x="155" y="92" font-size="11.5" font-weight="600" fill="#ffffff" text-anchor="middle">monitoring</text>'
    '<rect x="207" y="28" width="90" height="24" rx="2" fill="#e3f0f1" stroke="#0f5c66" stroke-width="1.2"/>'
    '<text x="252" y="44" font-size="10.5" font-weight="600" fill="#0f5c66" text-anchor="middle">↑ More / hr</text>'
    '<rect x="207" y="52" width="90" height="58" rx="2" fill="#0f5c66"/>'
    '<text x="252" y="77" font-size="11.5" font-weight="600" fill="#ffffff" text-anchor="middle">Judgment</text>'
    '<text x="252" y="92" font-size="11.5" font-weight="600" fill="#ffffff" text-anchor="middle">&amp; tradeoffs</text>'
    '<rect x="304" y="28" width="90" height="24" rx="2" fill="#e3f0f1" stroke="#0f5c66" stroke-width="1.2"/>'
    '<text x="349" y="44" font-size="10.5" font-weight="600" fill="#0f5c66" text-anchor="middle">↑ More / hr</text>'
    '<rect x="304" y="52" width="90" height="58" rx="2" fill="#0f5c66"/>'
    '<text x="349" y="77" font-size="10.8" font-weight="600" fill="#ffffff" text-anchor="middle">Real-world &amp;</text>'
    '<text x="349" y="92" font-size="10.8" font-weight="600" fill="#ffffff" text-anchor="middle">political reality</text>'
    '<rect x="401" y="28" width="90" height="24" rx="2" fill="#e3f0f1" stroke="#0f5c66" stroke-width="1.2"/>'
    '<text x="446" y="44" font-size="10.5" font-weight="600" fill="#0f5c66" text-anchor="middle">↑ More / hr</text>'
    '<rect x="401" y="52" width="90" height="58" rx="2" fill="#0f5c66"/>'
    '<text x="446" y="77" font-size="11.5" font-weight="600" fill="#ffffff" text-anchor="middle">Public</text>'
    '<text x="446" y="92" font-size="11.5" font-weight="600" fill="#ffffff" text-anchor="middle">argument</text>'
    '<rect x="498" y="52" width="90" height="58" rx="2" fill="#d55e00"/>'
    '<text x="543" y="77" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">Stress-testing</text>'
    '<text x="543" y="92" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">ideas</text>'
    '<rect x="595" y="52" width="90" height="58" rx="2" fill="#d55e00"/>'
    '<text x="640" y="77" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">Cross-domain</text>'
    '<text x="640" y="92" font-size="11.2" font-weight="600" fill="#ffffff" text-anchor="middle">models</text>'
    '</svg>'
    '</div>'
    '</div>'
    '</div>'
    '<figcaption>Based on Acemoglu and Restrepo (2019), "Automation and New Tasks."</figcaption>'
    '</figure>'
)


class AboutError(Exception):
    pass


def source_path(root: Path = ROOT) -> Path:
    return root / SOURCE


def split(markdown_text: str) -> tuple[str, str]:
    """Return (title, body) from about.md; missing or blank front-matter title falls back to TITLE."""
    meta, body = frontmatter.split(markdown_text or "")
    title = " ".join(str(meta.get("title") or "").split()) or TITLE
    return title, body


def join(title: str, body: str) -> str:
    """Serialize (title, body) to about.md with YAML front matter when title is set."""
    clean_title = " ".join(str(title or "").split())
    if not clean_title:
        return body
    return frontmatter.join({"title": clean_title}, body)


def _slug(text: str) -> str:
    return re.sub(r"[^a-z0-9]+", "-", html.unescape(text).lower()).strip("-")


def _add_heading_ids(rendered_html: str) -> str:
    def repl(m: re.Match[str]) -> str:
        inner = m.group(1)
        sid = _slug(re.sub(r"<[^>]+>", "", inner))
        return f'<h2 id="{sid}">{inner}</h2>' if sid else m.group(0)
    return re.sub(r"<h2>(.*?)</h2>", repl, rendered_html)


def render(markdown_text: str, title: str | None = None, public_root: Path | None = None) -> str:
    from . import social
    parsed_title, body_md = split(markdown_text)
    heading = " ".join(str(title if title is not None else parsed_title).split()) or TITLE
    body = _add_heading_ids(render_prose(body_md))
    has_task_model = f"<p>{TASK_MODEL_MARKER}</p>" in body
    if has_task_model:
        body = body.replace(f"<p>{TASK_MODEL_MARKER}</p>", TASK_MODEL_HTML)
    social_meta = social.meta_tags(
        title=heading,
        description="About Working Macro, Mike Konczal's desk for U.S. macroeconomic data and analysis.",
        url=f"{social.SITE_URL}about/",
        image_url=social.site_image_url(public_root),
        image_alt=social.SITE_NAME,
    )
    return (
        '<!doctype html>\n<html lang="en"><head><meta charset="utf-8">'
        '<meta name="viewport" content="width=device-width,initial-scale=1">'
        f'<title>{html.escape(heading)}</title>'
        f'{social_meta}'
        '<link rel="stylesheet" href="../site/theme.css?v=8"><link rel="stylesheet" href="../site/about.css?v=3"></head>\n'
        '<body><header class="site"><div class="wrap"><a class="brand" href="../index.html"><img class="brand-mark" src="../site/mike-workbench.png?v=3" width="72" height="53" alt=""><span class="brand-name">Working Macro</span></a>'
        '<nav class="site-nav" aria-label="Site"><a href="../questions/index.html">Questions</a><a href="../index.html#t-monthly">Releases</a><a href="../index.html#t-lab">Data Viz</a><a href="../calendar/index.html">Calendar</a><a href="index.html" aria-current="page">About</a></nav></div></header>'
        '<main class="about">'
        f'<h1>{html.escape(heading)}</h1>'
        f'<div class="prose">{body}</div>'
        '</main></body></html>\n'
    )


def publish(root: Path = ROOT) -> Path:
    src = source_path(root)
    if not src.is_file():
        raise AboutError(f"{SOURCE} not found")
    text = src.read_text(encoding="utf-8")
    _, body = split(text)
    if not body.strip():
        raise AboutError(f"{SOURCE} is empty; refusing to publish a blank page")
    out = root / OUTPUT
    out.parent.mkdir(parents=True, exist_ok=True)
    tmp = out.with_name(out.name + ".tmp")
    tmp.write_text(render(text, public_root=root / "public"), encoding="utf-8")
    os.replace(tmp, out)          # atomic: a failed render never leaves a half-written page
    return out


def edit(root: Path = ROOT) -> int:
    """Open the source in $VISUAL/$EDITOR (waits, then publishes), else the system text editor (does not wait)."""
    src = source_path(root)
    if not src.is_file():
        raise AboutError(f"{SOURCE} not found")
    cmd = os.environ.get("VISUAL") or os.environ.get("EDITOR")
    if cmd:
        import shlex
        rc = subprocess.call(shlex.split(cmd) + [str(src)])
        if rc == 0:
            print(f"published {publish(root).relative_to(root)}")
        return rc
    opener = ["open", "-t"] if sys.platform == "darwin" else [shutil.which("xdg-open") or "xdg-open"]
    subprocess.call(opener + [str(src)])
    print(f"opened {SOURCE}; when you save, run: python3 -m editor about publish")
    return 0
