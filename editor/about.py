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
    '<svg viewBox="0 0 900 390" role="img" aria-label="Ten concrete tasks in a 4-4-2 split flowing into a fixed working week across Before AI, Automation, and Productivity and New Tasks">'
    '<text x="18" y="18" font-size="11.5" font-weight="600" fill="#4e5c5e">Routine / codifiable</text>'
    '<text x="881" y="18" font-size="11.5" font-weight="600" fill="#0f5c66" text-anchor="end">Judgment &amp; new territory</text>'
    '<line id="ab-base-line" x1="16" y1="88" x2="884" y2="88" stroke="#8b95a0" stroke-width="1" stroke-dasharray="4 4" opacity="1"/>'
    '<text id="ab-base-lbl" x="18" y="81" font-size="11" fill="#4e5c5e" opacity="1">Pre-AI output / hr</text>'
    '<g id="ab-aug-brk" opacity="1">'
    '<path d="M 366 49 V 42 H 707 V 49" fill="none" stroke="#0f5c66" stroke-width="1.6"/>'
    '<text x="536.5" y="35" font-size="11.5" font-weight="600" fill="#0f5c66" text-anchor="middle">New choke point + higher output / hr (augmentation bet)</text>'
    '</g>'
    '<g id="ab-new-brk" opacity="1">'
    '<path d="M 714 59 V 52 H 881 V 59" fill="none" stroke="#d55e00" stroke-width="1.6"/>'
    '<text x="797.5" y="45" font-size="11.5" font-weight="600" fill="#d55e00" text-anchor="middle">Reinstatement (new work)</text>'
    '</g>'
    '<g id="ab-tiles"></g>'
    '<g id="ab-edge" transform="translate(362.5, 0)">'
    '<line x1="0" y1="68" x2="0" y2="178" stroke="#16191d" stroke-width="1.8" stroke-dasharray="3 3"/>'
    '<text id="ab-edge-lbl" x="0" y="192" font-size="11.5" font-weight="600" fill="#16191d" text-anchor="middle">AI edge (I)</text>'
    '</g>'
    '<g id="ab-ribbons"></g>'
    '<text x="136" y="276" font-size="13.5" font-weight="600" fill="#16191d" text-anchor="end">Work week</text>'
    '<text x="136" y="293" font-size="11.5" fill="#4e5c5e" text-anchor="end">Fixed hours (100%)</text>'
    '<rect id="ab-w-mine" x="150" y="262" width="390" height="34" fill="#0f5c66"/>'
    '<rect id="ab-w-new" x="540" y="262" width="210" height="34" fill="#d55e00"/>'
    '<rect id="ab-w-freed" x="750" y="262" width="0" height="34" fill="#8b95a0"/>'
    '<rect x="150" y="262" width="600" height="34" fill="none" stroke="#16191d" stroke-width="1.2"/>'
    '<text id="ab-wl-mine" x="345" y="284" font-size="13" font-weight="600" fill="#ffffff" text-anchor="middle">Judgment &amp; monitoring (65%)</text>'
    '<text id="ab-wl-new" x="645" y="284" font-size="13" font-weight="600" fill="#ffffff" text-anchor="middle">New tasks (35%)</text>'
    '<text id="ab-wl-freed" x="645" y="284" font-size="13" font-weight="600" fill="#16191d" text-anchor="middle" opacity="0">Freed hours (43%)</text>'
    '<g id="ab-risk-note" opacity="0">'
    '<line x1="150" y1="318" x2="150" y2="364" stroke="#d55e00" stroke-width="3"/>'
    '<text x="164" y="335" font-size="13" font-weight="600" fill="#d55e00">Displacement risk at Step 1:</text>'
    '<text x="164" y="354" font-size="12.5" fill="#16191d">If nothing absorbs these freed hours, pay can fall, I could lose the job, or fewer people do this work.</text>'
    '</g>'
    '<g id="ab-aug-note" opacity="1">'
    '<line x1="150" y1="318" x2="150" y2="364" stroke="#0f5c66" stroke-width="3"/>'
    '<text x="164" y="335" font-size="13" font-weight="600" fill="#0f5c66">The catch even in the best case:</text>'
    '<text x="164" y="354" font-size="12.5" fill="#16191d">Box height above the dashed line is the augmentation bet—and whether this means more jobs or fewer still depends on demand.</text>'
    '</g>'
    '</svg>'
    '<div class="ab-ctrl">'
    '<div class="ab-btns" role="group" aria-label="Task model steps">'
    '<button type="button" class="ab-step" data-ab-task="0" aria-pressed="false">Before AI</button>'
    '<button type="button" class="ab-step" data-ab-task="1" aria-pressed="false">1. Automation</button>'
    '<button type="button" class="ab-step" data-ab-task="2" aria-pressed="true">2. Productivity &amp; new tasks</button>'
    '</div>'
    '<p class="ab-status" id="ab-task-status"><strong>2. Productivity &amp; new tasks:</strong> Macro monitoring upgrades into living data systems alongside judgment, political reality, and public argument (rising above the pre-AI output/hr line), while stress-testing ideas and cross-domain models enter on the right.</p>'
    '<button type="button" class="ab-replay" id="ab-task-replay">Replay</button>'
    '</div>'
    '<figcaption>Based on Acemoglu and Restrepo (2019), "Automation and New Tasks." Plays once automatically when you scroll here; click any step or Replay to inspect.</figcaption>'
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


def render(markdown_text: str, title: str | None = None) -> str:
    parsed_title, body_md = split(markdown_text)
    heading = " ".join(str(title if title is not None else parsed_title).split()) or TITLE
    body = _add_heading_ids(render_prose(body_md))
    has_task_model = f"<p>{TASK_MODEL_MARKER}</p>" in body
    if has_task_model:
        body = body.replace(f"<p>{TASK_MODEL_MARKER}</p>", TASK_MODEL_HTML)
    script_tag = '<script src="../site/about-task-model.js?v=1" defer></script>' if has_task_model else ""
    return (
        '<!doctype html>\n<html lang="en"><head><meta charset="utf-8">'
        '<meta name="viewport" content="width=device-width,initial-scale=1">'
        '<meta name="robots" content="noindex">'
        f'<title>{html.escape(heading)}</title>'
        '<link rel="stylesheet" href="../site/theme.css?v=8"><link rel="stylesheet" href="../site/about.css?v=2"></head>\n'
        '<body><header class="site"><div class="wrap"><a class="brand" href="../index.html"><img class="brand-mark" src="../site/mike-workbench.png?v=3" width="72" height="53" alt=""><span class="brand-name">Macro Desk</span></a>'
        '<nav class="site-nav" aria-label="Site"><a href="../questions/index.html">Questions</a><a href="../index.html#t-monthly">Releases</a><a href="../index.html#t-lab">Data Viz</a><a href="../calendar/index.html">Calendar</a><a href="index.html" aria-current="page">About</a></nav></div></header>'
        '<main class="about">'
        f'<h1>{html.escape(heading)}</h1>'
        f'<div class="prose">{body}</div>'
        f'</main>{script_tag}</body></html>\n'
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
    tmp.write_text(render(text), encoding="utf-8")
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
