"""Collection adapter base: build selection, edition lookup, chart CSV and the batch call to the R resolver.

One class holds everything the collections share. A collection with no special rules needs no Python at all: its entry in
editor/pages.yml has no `adapter:` key and service.py gives it this class. Collection-specific rules live in small subclasses
(adapters/cpi.py, adapters/jobs.py). Reads saved artifacts only: no network, no recalculation, no build modification.
Spec resolution (headline and window) is owned by R (collections/_shared/scripts/resolve.R).

collections/<name>/config.yml may carry an `editor:` block: library_title, allow_rehearsal_preview.
"""
import hashlib
import json
import re
import subprocess
import tempfile
from dataclasses import dataclass, field
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent.parent
BUILD_RE = re.compile(r"^build-\d{8}T\d{6}Z-[0-9a-f]{4}$")
RUN_RE = re.compile(r"^run-\d{8}T\d{6}Z-[0-9a-f]{4}$")
MONTH_RE = re.compile(r"^\d{4}-\d{2}$")


class BuildError(Exception):
    pass


@dataclass
class BuildRef:
    build_id: str
    run_id: str
    reference_month: str
    built_at: str
    edition: str | None = None          # absolute path to the edition used (curated or effective), or None => neutral titles
    edition_id: str | None = None
    source: str = "scan"                # "pointer" | "scan"
    notes: list = field(default_factory=list)
    retrieved_at: str | None = None
    dir: str | None = None              # absolute path of the build directory (manifest.json, SHA256SUMS, charts/); None => the live build under work/builds

    def public(self):
        return {k: v for k, v in self.__dict__.items() if k not in ("edition", "dir")}


def _json(p: Path):
    return json.loads(p.read_text())


def _edition_field(path: Path, key: str):
    for line in path.read_text().splitlines():
        if line.startswith(key + ":"):
            return line.split(":", 1)[1].strip().strip("'\"")
    return None


def verify_hashes(bdir: Path) -> None:
    """Every file listed in SHA256SUMS must exist and match."""
    sums = bdir / "SHA256SUMS"
    if not sums.exists():
        raise BuildError("missing SHA256SUMS")
    for line in sums.read_text().splitlines():
        if not line.strip():
            continue
        digest, _, name = line.strip().partition(" ")   # R writes "<sha256> <relative path>"
        name = name.strip().lstrip("*")
        f = (bdir / name).resolve()
        if bdir.resolve() not in f.parents or not f.is_file():
            raise BuildError(f"hash entry points outside the build or is missing: {name}")
        if hashlib.sha256(f.read_bytes()).hexdigest() != digest.strip():
            raise BuildError(f"hash mismatch: {name}")


class CollectionAdapter:
    HAS_LIBRARY = True               # this collection can list every registered chart for the library page
    ALLOW_REHEARSAL_PREVIEW = False  # default when config.yml has no editor.allow_rehearsal_preview
    STAGED_PREFIX = None             # staged effective-edition file name prefix; None => "<name>-"
    label = ""                       # used in "no eligible <label> build found"

    def __init__(self, name: str):
        self.name = name
        self.NAME = name

    # ---- configuration -------------------------------------------------------------------------------------------
    def config(self, root: Path = ROOT) -> dict:
        p = root / "collections" / self.name / "config.yml"
        return (yaml.safe_load(p.read_text()) or {}) if p.is_file() else {}

    def editor_config(self, root: Path = ROOT) -> dict:
        return self.config(root).get("editor") or {}

    @property
    def LIBRARY_TITLE(self) -> str:
        return self.editor_config().get("library_title", "All graphics")

    def allow_rehearsal_preview(self, root: Path = ROOT) -> bool:
        return bool(self.editor_config(root).get("allow_rehearsal_preview", self.ALLOW_REHEARSAL_PREVIEW))

    def builds_dir(self, root: Path = ROOT) -> Path:
        return root / "collections" / self.name / "work" / "builds"

    def runs_dir(self, root: Path = ROOT) -> Path:
        return root / "collections" / self.name / "data" / "runs"

    def editions_dir(self, root: Path = ROOT) -> Path:
        return root / "collections" / self.name / "work" / "editions"

    # ---- build validation ----------------------------------------------------------------------------------------
    verify_hashes = staticmethod(verify_hashes)

    def is_rehearsal(self, manifest: dict, run: dict) -> bool:
        """Build manifest first, then the run manifest (older builds lack the field), then the REHEARSAL marker in the run note."""
        for m in (manifest, run):
            if "rehearsal" in m:
                return bool(m["rehearsal"])
        return "REHEARSAL" in (manifest.get("run_note") or "")

    def check_status(self, m: dict, run: dict, bdir: Path, root: Path):
        """Base rule: the build's run and the saved run must both be complete. Returns (preview_only, notes).
        Subclasses with a known-gap exception override this."""
        if m.get("run_status") != "complete":
            raise BuildError(f"run status is {m.get('run_status')!r}, not complete")
        if run.get("status") != "complete":
            raise BuildError("data run did not complete")
        return False, []

    def validate_build(self, build_id: str, root: Path = ROOT) -> BuildRef:
        """Raises BuildError unless the build is intact, eligible and complete. IDs resolve under THIS repo."""
        if not BUILD_RE.match(build_id or ""):
            raise BuildError(f"invalid build id {build_id!r}")
        bdir = self.builds_dir(root) / build_id
        mpath = bdir / "manifest.json"
        if not mpath.is_file():
            raise BuildError(f"missing manifest for {build_id}")
        self.verify_hashes(bdir)
        m = _json(mpath)
        if m.get("build_id") != build_id:
            raise BuildError("manifest build_id does not match its directory")
        run_id = m.get("run_id", "")
        if not RUN_RE.match(run_id):
            raise BuildError("invalid run id in manifest")
        rpath = self.runs_dir(root) / run_id / "manifest.json"
        if not rpath.is_file():
            raise BuildError(f"run manifest not available locally for {run_id}")
        run = _json(rpath)
        # Reference month, retrieval time and rehearsal flag: the build manifest when it records them, else the run manifest.
        month = m.get("reference_month") or run.get("reference_month")
        if not MONTH_RE.match(month or ""):
            raise BuildError("run has no reference month")
        preview_only, notes = self.check_status(m, run, bdir, root)
        rehearsal = self.is_rehearsal(m, run)
        if rehearsal and not self.allow_rehearsal_preview(root):
            raise BuildError("rehearsal build")
        retrieved = m.get("retrieved_utc") or run.get("retrieved_utc") or run.get("finished_at")
        ref = BuildRef(build_id, run_id, month, m.get("built_at", ""), retrieved_at=retrieved, dir=str(bdir))
        ref.rehearsal = rehearsal
        ref.preview_only = preview_only
        ref.notes.extend(notes)
        return ref

    def _scan(self, root: Path):
        ok, rejected = [], []
        for d in sorted(self.builds_dir(root).glob("build-*")):
            try:
                ok.append(self.validate_build(d.name, root))
            except BuildError as e:
                rejected.append((d.name, str(e)))
        return ok, rejected

    def rejected_builds(self, root: Path = ROOT) -> list:
        """[(build_id, reason)] for every build directory that failed validation (including rehearsal builds, whose reason is "rehearsal build")."""
        return self._scan(root)[1]

    # ---- editions ------------------------------------------------------------------------------------------------
    def find_edition(self, ref: BuildRef, root: Path = ROOT):
        """Curated edition for this release: <name>-<reference month>.yml, valid only if it references THIS build.
        Otherwise None (neutral titles); an effective edition for same-month rebuilds is staged by the editor, never overwritten here."""
        p = self.editions_dir(root) / f"{self.name}-{ref.reference_month}.yml"
        return p if p.is_file() and _edition_field(p, "build_id") == ref.build_id else None

    def _spec_hash(self, root: Path, build_id, chart_id):
        f = self.builds_dir(root) / str(build_id) / "charts" / chart_id / "spec.json"
        return hashlib.sha256(f.read_bytes()).hexdigest() if BUILD_RE.match(str(build_id)) and f.is_file() else None

    def stage_effective_edition(self, ref: BuildRef, root: Path = ROOT):
        """Same-month rebuild: the curated edition references an older build, so it cannot be used as is (its ID check stays intact).
        Stage a COPY for the new build under .editor-work/editions/. Accepted headlines whose chart spec changed (or whose old build
        is gone) are demoted to 'proposed' so they show as needing review. The curated edition is never modified."""
        cur = self.editions_dir(root) / f"{self.name}-{ref.reference_month}.yml"
        if not cur.is_file():
            return None, []
        ed = yaml.safe_load(cur.read_text())
        old = ed.get("build_id"); needs = []
        for item in ed.get("charts") or []:
            if item.get("headline") and item.get("headline_status") == "accepted":
                a, b = self._spec_hash(root, old, item["id"]), self._spec_hash(root, ref.build_id, item["id"])
                if a is None or a != b:
                    item["headline_status"] = "proposed"; item["review_note"] = f"figures changed after rebuild {old} -> {ref.build_id}; re-review"; needs.append(item["id"])
        ed.update(build_id=ref.build_id, run_id=ref.run_id, status="draft", release_id=f"{ed.get('release_id', cur.stem)}-rebuild-{ref.build_id[-4:]}")
        dest = root / ".editor-work" / "editions"; dest.mkdir(parents=True, exist_ok=True)
        prefix = f"{self.name}-" if self.STAGED_PREFIX is None else self.STAGED_PREFIX
        out = dest / f"{prefix}{ref.build_id}.yml"; out.write_text(yaml.safe_dump(ed, sort_keys=False, allow_unicode=True))
        return out, needs

    # ---- build selection -----------------------------------------------------------------------------------------
    def pick_build(self, ok: list):
        """Newest reference month, then a NON-rehearsal build over a rehearsal one for the same month, then build time, then id.
        Without the rehearsal rule, rehearsing an already-published month makes the practice build "newest", and question refreshes
        that use this collection refuse until the next real build."""
        return max(ok, key=lambda r: (r.reference_month, not r.rehearsal, r.built_at, r.build_id))

    def select_build(self, root: Path, notes: list) -> BuildRef:
        """Subclass hook: a pointer file may name the build before a scan is tried. Base: scan only."""
        ok, rejected = self._scan(root)
        if not ok:
            raise BuildError(f"no eligible {self.label or self.name + ' '}build found" + (": " + "; ".join(f"{b}: {r}" for b, r in rejected[-3:]) if rejected else ""))
        return self.pick_build(ok)

    def edition_notes(self, ref: BuildRef, staged, needs):
        if staged:
            ref.notes.append(f"Rebuild for {ref.reference_month}: the curated edition was applied to build {ref.build_id}."
                             + (f" {len(needs)} headline(s) whose figures changed are marked PROPOSED and need review." if needs else " No reviewed headline's figures changed."))

    def resolve_build(self, root: Path = ROOT, min_reference_month: str | None = None) -> BuildRef:
        notes: list = []
        ref = self.select_build(root, notes)
        if min_reference_month and ref.reference_month < min_reference_month:
            raise BuildError(f"resolved reference month {ref.reference_month} is older than {min_reference_month}")
        ref.notes = notes + ref.notes if notes else ref.notes
        if ref.rehearsal:
            ref.notes.append(f"REHEARSAL data for {ref.reference_month}: a practice pull, not a release vintage. It can be previewed but not published.")
        p = self.find_edition(ref, root)
        if p:
            ref.edition, ref.edition_id = str(p), _edition_field(p, "release_id")
            return ref
        try:
            staged, needs = self.stage_effective_edition(ref, root)
        except Exception as e:                        # a bad edition must not block writing; fall back to neutral titles
            staged, needs = None, []; ref.notes.append(f"edition could not be staged ({e}); neutral titles in use")
        if staged:
            ref.edition, ref.edition_id = str(staged), _edition_field(staged, "release_id")
        self.edition_notes(ref, staged, needs)
        return ref

    # ---- artifacts and resolver ----------------------------------------------------------------------------------
    def build_dir(self, ref: BuildRef, root: Path = ROOT) -> Path:
        return Path(ref.dir) if ref.dir else self.builds_dir(root) / ref.build_id

    def chart_csv(self, ref: BuildRef, chart_id: str) -> str:
        return (self.build_dir(ref) / "charts" / chart_id / "data.csv").read_text()

    def run_resolver(self, ref: BuildRef, placements: list, library: bool = False, root: Path = ROOT, *, chartbook: bool = False) -> dict:
        """placements: [{"occurrence","chart_id","window"}]. One batch call to R."""
        bdir = self.build_dir(ref, root)
        with tempfile.TemporaryDirectory() as td:
            req, out = Path(td) / "req.json", Path(td) / "out.json"
            req.write_text(json.dumps({"build_id": ref.build_id, "build_dir": str(bdir), "reference_month": ref.reference_month,
                                       "edition": ref.edition, "library": library, "chartbook": chartbook, "patch_only": True, "placements": placements}))
            r = subprocess.run(["Rscript", str(root / "collections/_shared/scripts/resolve.R"), "--collection", self.name, "--request", str(req), "--out", str(out)],
                               capture_output=True, text=True, cwd=root)
            if r.returncode != 0 or not out.exists():
                raise BuildError("resolver failed: " + (r.stderr.strip().splitlines() or ["unknown error"])[-1])
            data = _json(out)
        spec_cache = {}
        for res in (data.get("results") or {}).values():
            if res.get("status") == "built" and "spec_patch" in res:
                cid = res.pop("chart_id")
                patch = res.pop("spec_patch")
                drop = res.pop("spec_drop", []) or []
                if cid not in spec_cache:
                    spec_cache[cid] = _json(bdir / "charts" / cid / "spec.json")
                sp = dict(spec_cache[cid])
                for k in drop:
                    sp.pop(k, None)
                if isinstance(patch, dict):
                    sp.update(patch)
                res["spec"] = sp
        return data
