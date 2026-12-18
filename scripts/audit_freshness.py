#!/usr/bin/env python3
"""Read-only freshness audit across Working Questions collections, dependencies, Lab pieces, releases, and questions.

Run with:
    editor/.venv/bin/python scripts/audit_freshness.py [--charts] [--json]
"""
from __future__ import annotations

import argparse
import csv
import hashlib
import json
import re
import sys
from pathlib import Path
from typing import Any

import yaml

ROOT = Path(__file__).resolve().parent.parent
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from editor import editions, questions, registry  # noqa: E402
from editor.adapters.base import CollectionAdapter  # noqa: E402
from editor.adapters.cpi import CpiAdapter  # noqa: E402
from editor.adapters.jobs import JobsAdapter  # noqa: E402

NA_STRINGS = {"", "NA", "NaN", "nan", "null", "None", "N/A", "."}

CLASSIFICATIONS: dict[str, str] = {
    "jobs": "scheduled_release",
    "cpi": "scheduled_release",
    "pce": "scheduled_release",
    "jolts": "scheduled_release",
    "gdp": "scheduled_release",
    "eci": "scheduled_release",
    "productivity": "scheduled_release",
    "immigration": "scheduled_release",
    "rates": "market_month_end",
    "month-end": "market_month_end",
    "ipums": "manual_microdata",
    "cex": "frozen_historical",
    "genderjobs": "frozen_historical",
    "deportations": "frozen_historical",
    "completed-fertility": "frozen_historical",
    "inflation": "downstream_derived",
    "affordability": "downstream_derived",
    "wageprices": "downstream_derived",
    "labormarket": "downstream_derived",
    "aieffects": "downstream_derived",
}

DATE_COL_CANDIDATES = ("date", "end_date", "latest_date", "end_month", "as_of", "observation_date")
NON_VALUE_COLS = {
    "date", "end_date", "latest_date", "end_month", "start_month", "base_date", "as_of",
    "year", "month", "quarter", "period", "series", "series_id", "group", "category",
    "basket", "panel", "name", "label", "window", "level", "tip", "order", "order_top_to_bottom",
    "show", "chart_type", "tone", "verdict", "test", "theory", "abb", "state_name",
    "industry_name", "industry_code", "supersector_name", "demographic", "nc_quintile",
    "education", "comparison", "grp", "q", "from", "to", "color", "latest_label",
}
DATE_LIKE_RE = re.compile(r"^\d{4}-\d{2}(?:-\d{2})?$")
QUARTER_LIKE_RE = re.compile(r"^\d{4}[- ]?Q[1-4]$")


def make_adapter(name: str) -> CollectionAdapter:
    if name == "cpi":
        return CpiAdapter("cpi")
    if name == "jobs":
        return JobsAdapter("jobs")
    return CollectionAdapter(name)


def parse_latest_txt(path: Path) -> dict[str, str]:
    if not path.is_file():
        return {}
    text = path.read_text(encoding="utf-8", errors="replace").strip()
    out: dict[str, str] = {}
    for tok in re.split(r"\s+", text):
        if "=" in tok:
            k, v = tok.split("=", 1)
            out[k.strip()] = v.strip()
    return out


def sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def normalize_date_key(val: str) -> tuple[int, str] | None:
    s = (val or "").strip()
    if DATE_LIKE_RE.match(s):
        return (1, s)
    if QUARTER_LIKE_RE.match(s):
        return (1, s)
    if re.fullmatch(r"\d{4}", s):
        return (1, s)
    return None


def is_deliberate_oct_cpi_na(collection: str, chart_id: str, date_str: str, na_cols: list[str]) -> bool:
    """Oct 2025 CPI was omitted by BLS, making Oct 2026 YoY CPI (and Oct 2025 monthly diffs) deliberately NA."""
    if not date_str:
        return False
    if collection == "cpi" and date_str.startswith("2025-10"):
        return True
    if collection == "inflation" and chart_id == "inflation-cpi-pce-gap" and date_str.startswith("2026-10"):
        return set(na_cols).issubset({"core_cpi", "spread"})
    return False


def inspect_chart_files(collection: str, chart_dir: Path, manifest_summary: dict[str, Any]) -> dict[str, Any]:
    cid = chart_dir.name
    dcsv = chart_dir / "data.csv"
    sjson = chart_dir / "spec.json"
    spec = json.loads(sjson.read_text(encoding="utf-8")) if sjson.is_file() else {}
    manifest_lo = manifest_summary.get("latest_observation")

    result: dict[str, Any] = {
        "chart_id": cid,
        "manifest_latest_obs": manifest_lo,
        "raw_max_date": None,
        "effective_max_date": None,
        "date_source": None,
        "partial_na_at_max": [],
        "all_na_tail_dates": [],
        "title": spec.get("title"),
        "subtitle": spec.get("subtitle"),
    }

    if not dcsv.is_file():
        result["date_source"] = "missing_csv"
        return result

    with dcsv.open(encoding="utf-8", newline="") as f:
        reader = csv.DictReader(f)
        fields = reader.fieldnames or []
        rows = list(reader)

    if not rows:
        result["date_source"] = "empty_csv"
        return result

    date_col = next((c for c in DATE_COL_CANDIDATES if c in fields), None)
    # Special cases like jobs-native-unemployment-by-month (year, month) or deportations (education, month, y2023..y2026)
    val_cols = [c for c in fields if c != date_col and c not in NON_VALUE_COLS]

    if date_col:
        dated_rows: list[tuple[str, dict[str, str]]] = []
        for row in rows:
            raw_d = (row.get(date_col) or "").strip()
            if normalize_date_key(raw_d):
                dated_rows.append((raw_d, row))
        if dated_rows:
            all_dates = sorted({d for d, _ in dated_rows})
            raw_max = all_dates[-1]
            result["raw_max_date"] = raw_max
            result["date_source"] = f"csv:{date_col}"

            # Walk backward from newest date to find effective non-NA date and detect silent all-NA tails
            effective_max = None
            all_na_tails: list[str] = []
            for d in reversed(all_dates):
                d_rows = [r for dt_s, r in dated_rows if dt_s == d]
                if not val_cols:
                    effective_max = d
                    break
                any_non_na = any(
                    (r.get(c) or "").strip() not in NA_STRINGS
                    for r in d_rows
                    for c in val_cols
                )
                if any_non_na:
                    effective_max = d
                    break
                if not is_deliberate_oct_cpi_na(collection, cid, d, val_cols):
                    all_na_tails.append(d)

            result["effective_max_date"] = effective_max
            result["all_na_tail_dates"] = sorted(all_na_tails)

            if effective_max:
                eff_rows = [r for dt_s, r in dated_rows if dt_s == effective_max]
                na_cols = [
                    c for c in val_cols
                    if all((r.get(c) or "").strip() in NA_STRINGS for r in eff_rows)
                ]
                if na_cols and not is_deliberate_oct_cpi_na(collection, cid, effective_max, na_cols):
                    result["partial_na_at_max"] = na_cols
            return result

    # Year + numeric month columns (e.g., jobs-native-unemployment-by-month)
    if "year" in fields and "month" in fields:
        ym_pairs = []
        for r in rows:
            y = (r.get("year") or "").strip()
            m = (r.get("month") or "").strip()
            if y.isdigit() and m.isdigit():
                ym_pairs.append((f"{int(y):04d}-{int(m):02d}", r))
        if ym_pairs:
            all_ym = sorted({ym for ym, _ in ym_pairs})
            result["raw_max_date"] = all_ym[-1]
            result["date_source"] = "csv:year+month"
            for ym in reversed(all_ym):
                ym_rows = [r for k, r in ym_pairs if k == ym]
                if any((r.get(c) or "").strip() not in NA_STRINGS for r in ym_rows for c in val_cols):
                    result["effective_max_date"] = ym
                    break
                result["all_na_tail_dates"].append(ym)
            result["all_na_tail_dates"].sort()
            return result

    # Wide year columns (e.g., deportations dep-education-unrate: education, month, y2023..y2026)
    year_cols = sorted(c for c in fields if re.fullmatch(r"y\d{4}", c))
    if year_cols and "month" in fields:
        ym_vals = []
        for r in rows:
            m = (r.get("month") or "").strip()
            if not m.isdigit():
                continue
            for yc in year_cols:
                if (r.get(yc) or "").strip() not in NA_STRINGS:
                    ym_vals.append(f"{yc[1:]}-{int(m):02d}")
        if ym_vals:
            max_ym = max(ym_vals)
            result["raw_max_date"] = max_ym
            result["effective_max_date"] = max_ym
            result["date_source"] = "csv:month+yYYYY"
            return result

    # Fallback: quarter / year column or manifest summary
    if "quarter" in fields:
        qs = sorted({(r.get("quarter") or "").strip() for r in rows if (r.get("quarter") or "").strip()})
        if qs:
            result["raw_max_date"] = qs[-1]
            result["effective_max_date"] = qs[-1]
            result["date_source"] = "csv:quarter"
            return result
    if "year" in fields:
        ys = sorted({(r.get("year") or "").strip() for r in rows if (r.get("year") or "").strip()})
        if ys:
            result["raw_max_date"] = ys[-1]
            result["effective_max_date"] = ys[-1]
            result["date_source"] = "csv:year"
            return result

    # Non-time-series table/bar chart: check manifest_lo and spec.json
    result["raw_max_date"] = str(manifest_lo) if manifest_lo is not None else None
    result["effective_max_date"] = result["raw_max_date"]
    result["date_source"] = "manifest:summary" if manifest_lo is not None else "spec_only"
    return result


def audit_collections(deps_cfg: dict[str, Any], pages_cfg: dict[str, Any]) -> dict[str, Any]:
    colls = list((pages_cfg.get("collections") or {}).keys())
    out: dict[str, Any] = {}

    for col in colls:
        ad = make_adapter(col)
        latest_txt = parse_latest_txt(ROOT / "collections" / col / "work" / "latest.txt")
        ok, rejected = ad._scan(ROOT)
        newest_valid = ad.pick_build(ok) if ok else None
        try:
            resolved = ad.resolve_build(ROOT)
        except Exception as e:
            resolved = None
            resolve_err = str(e)
        else:
            resolve_err = None

        # Check newest run on disk (even if not built yet)
        runs_dir = ROOT / "collections" / col / "data" / "runs"
        complete_runs = []
        if runs_dir.is_dir():
            for rdir in sorted(runs_dir.glob("run-*")):
                rm_file = rdir / "manifest.json"
                if not rm_file.is_file():
                    continue
                try:
                    rm = json.loads(rm_file.read_text(encoding="utf-8"))
                except Exception:
                    continue
                if rm.get("status") == "complete" and not rm.get("rehearsal"):
                    complete_runs.append({
                        "run_id": rdir.name,
                        "reference_month": rm.get("reference_month"),
                        "retrieved_utc": rm.get("retrieved_utc") or rm.get("finished_at"),
                    })
        newest_complete_run = complete_runs[-1] if complete_runs else None

        target_ref = resolved or newest_valid
        charts_info: list[dict[str, Any]] = []
        manifest_meta: dict[str, Any] = {}
        if target_ref:
            bdir = ad.build_dir(target_ref, ROOT)
            manifest_meta = json.loads((bdir / "manifest.json").read_text(encoding="utf-8"))
            results = manifest_meta.get("results") or {}
            croot = bdir / "charts"
            if croot.is_dir():
                for cdir in sorted(p for p in croot.iterdir() if p.is_dir()):
                    summary = (results.get(cdir.name) or {}).get("summary") or {}
                    charts_info.append(inspect_chart_files(col, cdir, summary))

        # Check latest.txt mismatch against newest valid build
        latest_mismatches: list[str] = []
        if latest_txt and newest_valid:
            lt_build = latest_txt.get("build")
            lt_ref = latest_txt.get("ref") or latest_txt.get("reference_month")
            if lt_build and lt_build != newest_valid.build_id:
                latest_mismatches.append(f"latest.txt build={lt_build} != newest_valid={newest_valid.build_id}")
            if lt_ref and lt_ref != newest_valid.reference_month:
                latest_mismatches.append(f"latest.txt ref={lt_ref} != newest_valid.ref={newest_valid.reference_month}")
        elif not latest_txt and newest_valid and col in deps_cfg:
            latest_mismatches.append("missing work/latest.txt")

        eff_dates = sorted({c["effective_max_date"] for c in charts_info if c.get("effective_max_date")})
        out[col] = {
            "classification": CLASSIFICATIONS.get(col, "unknown"),
            "latest_txt": latest_txt,
            "latest_mismatches": latest_mismatches,
            "newest_valid": {
                "build_id": newest_valid.build_id,
                "run_id": newest_valid.run_id,
                "reference_month": newest_valid.reference_month,
                "built_at": newest_valid.built_at,
                "retrieved_at": newest_valid.retrieved_at,
            } if newest_valid else None,
            "resolved_build": {
                "build_id": resolved.build_id,
                "source": resolved.source,
                "reference_month": resolved.reference_month,
                "built_at": resolved.built_at,
            } if resolved else None,
            "resolve_error": resolve_err,
            "newest_complete_run": newest_complete_run,
            "rejected_builds": [{"build_id": b, "reason": r} for b, r in rejected],
            "manifest_inputs": manifest_meta.get("inputs") or manifest_meta.get("upstream") or manifest_meta.get("vintages"),
            "charts": charts_info,
            "max_chart_obs_range": (eff_dates[0], eff_dates[-1]) if eff_dates else None,
            "na_tail_alerts": [
                {
                    "chart_id": c["chart_id"],
                    "all_na_tail_dates": c["all_na_tail_dates"],
                    "partial_na_at_max": c["partial_na_at_max"],
                    "raw_max_date": c["raw_max_date"],
                    "effective_max_date": c["effective_max_date"],
                }
                for c in charts_info
                if c["all_na_tail_dates"] or c["partial_na_at_max"]
            ],
        }

    # Build dependency freshness edges from collections/dependencies.yml
    dep_edges: list[dict[str, Any]] = []
    seen_edges: set[tuple[str, str]] = set()
    for upstream_key, spec in (deps_cfg or {}).items():
        if not isinstance(spec, dict):
            continue
        upstream_col = spec.get("collection", upstream_key)
        for d in spec.get("downstream_collections") or []:
            dn = d["name"]
            edge = (upstream_key, dn)
            if edge in seen_edges:
                continue
            seen_edges.add(edge)
            up_info = out.get(upstream_col, {})
            dn_info = out.get(dn, {})
            up_built = (up_info.get("newest_valid") or {}).get("built_at")
            up_run = (up_info.get("newest_complete_run") or {}).get("run_id")
            dn_built = (dn_info.get("newest_valid") or {}).get("built_at")
            dn_inputs = dn_info.get("manifest_inputs") or {}

            stale_reasons: list[str] = []
            if up_built and dn_built and dn_built < up_built:
                stale_reasons.append(f"downstream built_at ({dn_built}) < upstream built_at ({up_built})")

            # Check recorded upstream run_id/build_id inside downstream manifest if present
            if isinstance(dn_inputs, dict):
                if upstream_col in dn_inputs and isinstance(dn_inputs[upstream_col], dict):
                    used_run = dn_inputs[upstream_col].get("run_id")
                    if used_run and up_run and used_run != up_run:
                        stale_reasons.append(f"used {upstream_col} run {used_run} != newest complete run {up_run}")
                if upstream_col == "cpi" and "real_wages" in dn_inputs:
                    used_cpi_build = dn_inputs["real_wages"].get("cpi_build_id")
                    newest_cpi_build = (up_info.get("newest_valid") or {}).get("build_id")
                    if used_cpi_build and newest_cpi_build and used_cpi_build != newest_cpi_build:
                        stale_reasons.append(f"used cpi build {used_cpi_build} != newest {newest_cpi_build}")

            dep_edges.append({
                "upstream": upstream_key,
                "upstream_collection": upstream_col,
                "downstream": dn,
                "upstream_built_at": up_built,
                "downstream_built_at": dn_built,
                "upstream_newest_run": up_run,
                "stale": bool(stale_reasons),
                "reasons": stale_reasons,
            })

    return {"collections": out, "dependencies": dep_edges}


def inspect_lab_dates(slug: str, data_dir: Path) -> dict[str, Any]:
    dates: dict[str, Any] = {}
    if slug == "ai-occupations":
        d = json.loads((data_dir / "ai_occupations.json").read_text(encoding="utf-8"))
        meta = d.get("meta") or {}
        dates["latest_date"] = meta.get("latest_date")
        dates["generated_at"] = meta.get("generated_at")
        dates["max_dates_array"] = (d.get("dates") or [None])[-1]
    elif slug == "ces-industry-explorer":
        d = json.loads((data_dir / "ces_explorer.json").read_text(encoding="utf-8"))
        meta = d.get("meta") or {}
        dates["headline_date"] = meta.get("headline_date")
        dates["detail_date"] = meta.get("detail_date")
        dates["generated_at"] = meta.get("generated_at")
        dates["max_dates_array"] = (d.get("dates") or [None])[-1]
    elif slug == "completed-fertility":
        with (data_dir / "completed_fertility.csv").open(encoding="utf-8", newline="") as f:
            rows = list(csv.DictReader(f))
        years = sorted({int(r["YEAR"]) for r in rows if (r.get("YEAR") or "").isdigit()})
        dates["max_year"] = years[-1] if years else None
        dates["classification"] = "frozen_historical"
    elif slug == "gdp-gdi":
        cards = json.loads((data_dir / "cards.json").read_text(encoding="utf-8"))
        accounts = json.loads((data_dir / "accounts.json").read_text(encoding="utf-8"))
        periods = sorted({str(v.get("period")) for v in cards.values() if isinstance(v, dict) and v.get("period")})
        acc_quarters = []
        for v in accounts.values():
            if isinstance(v, dict) and isinstance(v.get("values"), dict):
                acc_quarters.extend(v["values"].keys())
        dates["cards_periods"] = periods
        dates["accounts_max_quarter"] = max(acc_quarters) if acc_quarters else None
    elif slug == "inflation-distribution":
        meta = json.loads((data_dir / "metadata.json").read_text(encoding="utf-8"))
        srcs = meta.get("sources") or {}
        dates["sources"] = {
            k: {"run_id": v.get("run_id"), "reference_month": v.get("reference_month"), "last_month": v.get("last_month")}
            for k, v in srcs.items()
        }
    elif slug == "labor-market":
        flows = json.loads((data_dir / "flows.json").read_text(encoding="utf-8"))
        ind = json.loads((data_dir / "industries.json").read_text(encoding="utf-8"))
        fmeta = flows.get("meta") or {}
        dates["flows_run_id"] = fmeta.get("run_id")
        dates["flows_reference_month"] = fmeta.get("reference_month")
        dates["flows_max_month"] = (flows.get("months") or [None])[-1]
        dates["industries_month"] = ind.get("month")
        dates["flows_built_at"] = fmeta.get("built_at")
    elif slug == "labor-share":
        meta = json.loads((data_dir / "metadata.json").read_text(encoding="utf-8"))
        q = json.loads((data_dir / "quarterly.json").read_text(encoding="utf-8"))
        bls = json.loads((data_dir / "bls-share.json").read_text(encoding="utf-8"))
        dates["run_id"] = meta.get("run_id")
        dates["bea_last_year"] = meta.get("bea_last_year")
        dates["quarterly_max"] = (q.get("quarters") or [None])[-1]
        bls_q = bls.get("quarterly") or []
        if bls_q:
            last_bq = bls_q[-1]
            dates["bls_max_quarter"] = f"{last_bq[0]}Q{last_bq[1]}" if isinstance(last_bq, list) and len(last_bq) >= 2 else str(last_bq)
        dates["bls_release"] = bls.get("release")
    return dates


def audit_labs() -> list[dict[str, Any]]:
    lab_root = ROOT / "content" / "lab"
    pub_lab = ROOT / "public" / "lab"
    out = []
    for d in sorted(p for p in lab_root.iterdir() if p.is_dir()):
        slug = d.name
        cfg = yaml.safe_load((d / "lab.yml").read_text(encoding="utf-8")) or {}
        files = (cfg.get("data") or {}).get("files") or []
        pub_dir = pub_lab / slug
        pub_meta = json.loads((pub_dir / "lab.json").read_text(encoding="utf-8")) if (pub_dir / "lab.json").is_file() else None
        if pub_meta is None and pub_dir.is_dir():
            vers = sorted(p for p in pub_dir.iterdir() if p.is_dir() and (p / "lab.json").is_file())
            if vers:
                pub_meta = json.loads((vers[-1] / "lab.json").read_text(encoding="utf-8"))
        src_hashes = {f: sha256_file(d / "data" / f) for f in files if (d / "data" / f).is_file()}
        pub_hashes = (pub_meta or {}).get("data") or {}
        data_synced = (src_hashes == pub_hashes) if pub_meta else False
        out.append({
            "slug": slug,
            "status": cfg.get("status"),
            "layout": cfg.get("versions", "dated"),
            "published_date": (pub_meta or {}).get("date"),
            "published_at": (pub_meta or {}).get("published_at"),
            "data_synced_with_public": data_synced,
            "data_dates": inspect_lab_dates(slug, d / "data"),
        })
    return out


def audit_pages(collections_audit: dict[str, Any]) -> dict[str, list[dict[str, Any]]]:
    pages, _ = registry.load()
    q_meta = {q["slug"]: q for q in questions.load()}
    releases_out: list[dict[str, Any]] = []
    questions_out: list[dict[str, Any]] = []

    for pid, page in pages.items():
        ed_dir = editions.editions_dir(page)
        story_text = page.story_path.read_text(encoding="utf-8") if page.story_path.is_file() else ""
        if editions.is_question(page):
            snaps = editions.snapshots(ed_dir)
            latest = snaps[-1] if snaps else None
            ed_story = (ed_dir / latest / "story.md").read_text(encoding="utf-8") if latest and (ed_dir / latest / "story.md").is_file() else ""
            ed_json = json.loads((ed_dir / latest / "edition.json").read_text(encoding="utf-8")) if latest else {}
            stale_sources = []
            sources_summary = {}
            for src in ed_json.get("sources") or []:
                col = src["collection"]
                pub_bid = src.get("build_id")
                pub_ref = src.get("reference_month")
                loc_newest = (collections_audit.get(col) or {}).get("newest_valid") or {}
                loc_bid = loc_newest.get("build_id")
                loc_ref = loc_newest.get("reference_month")
                is_stale = bool(loc_bid and pub_bid != loc_bid)
                if is_stale:
                    stale_sources.append({"collection": col, "published_build": pub_bid, "local_build": loc_bid, "published_ref": pub_ref, "local_ref": loc_ref})
                sources_summary[col] = {"published_build": pub_bid, "published_ref": pub_ref, "local_build": loc_bid, "local_ref": loc_ref, "stale": is_stale}
            questions_out.append({
                "slug": pid,
                "status": (q_meta.get(pid) or {}).get("status"),
                "latest_snapshot": latest,
                "draft_diff": story_text != ed_story,
                "sources": sources_summary,
                "stale_sources": stale_sources,
            })
        else:
            ms = editions.months(ed_dir)
            latest = ms[-1] if ms else None
            ed_story = (ed_dir / latest / "story.md").read_text(encoding="utf-8") if latest and (ed_dir / latest / "story.md").is_file() else ""
            ed_json = json.loads((ed_dir / latest / "edition.json").read_text(encoding="utf-8")) if latest else {}
            col = page.collections[0] if page.collections else pid
            loc_newest = (collections_audit.get(col) or {}).get("newest_valid") or {}
            pub_bid = ed_json.get("build_id")
            loc_bid = loc_newest.get("build_id")
            releases_out.append({
                "slug": pid,
                "latest_edition": latest,
                "draft_diff": story_text != ed_story,
                "published_build": pub_bid,
                "published_ref": ed_json.get("reference_month"),
                "local_build": loc_bid,
                "local_ref": loc_newest.get("reference_month"),
                "build_stale": bool(loc_bid and pub_bid != loc_bid),
            })

    return {"releases": releases_out, "questions": questions_out}


def print_report(report: dict[str, Any], show_charts: bool = False) -> None:
    colls = report["collections"]
    deps = report["dependencies"]

    print("=== COLLECTIONS (18) ===")
    hdr = f"{'Collection':14s} {'Class':18s} {'Ref':7s} {'Newest Valid Build':27s} {'Built At (UTC)':20s} {'Obs Range':17s} Flags"
    print(hdr)
    print("-" * len(hdr))
    for col, info in colls.items():
        nv = info["newest_valid"] or {}
        rng = info["max_chart_obs_range"]
        rng_s = f"{rng[0]}..{rng[1]}" if rng and rng[0] != rng[1] else (rng[0] if rng else "-")
        flags = list(info["latest_mismatches"])
        if info["na_tail_alerts"]:
            flags.append(f"{len(info['na_tail_alerts'])} NA-tail alert(s)")
        if info["rejected_builds"]:
            flags.append(f"{len(info['rejected_builds'])} rejected")
        print(
            f"{col:14s} {info['classification']:18s} {str(nv.get('reference_month') or '-'):7s} "
            f"{str(nv.get('build_id') or '-'):27s} {str(nv.get('built_at') or '-'):20s} "
            f"{rng_s:17s} {'; '.join(flags) if flags else 'ok'}"
        )
        if info["na_tail_alerts"]:
            for al in info["na_tail_alerts"]:
                print(f"    NA ALERT [{al['chart_id']}]: raw_max={al['raw_max_date']} eff_max={al['effective_max_date']} all_na={al['all_na_tail_dates']} partial_na={al['partial_na_at_max']}")

    print("\n=== DEPENDENCY FRESHNESS ===")
    for e in deps:
        st = "STALE" if e["stale"] else "ok"
        why = f" ({'; '.join(e['reasons'])})" if e["reasons"] else ""
        print(f"  {e['upstream']:12s} -> {e['downstream']:14s}: {st:5s} up={e['upstream_built_at']} dn={e['downstream_built_at']}{why}")

    if show_charts:
        print("\n=== PER-CHART MAX OBSERVATIONS ===")
        for col, info in colls.items():
            print(f"\n[{col}] ({len(info['charts'])} charts)")
            for c in info["charts"]:
                na_note = ""
                if c["all_na_tail_dates"]:
                    na_note += f" ALL_NA={c['all_na_tail_dates']}"
                if c["partial_na_at_max"]:
                    na_note += f" PARTIAL_NA={c['partial_na_at_max']}"
                print(f"  {c['chart_id']:36s} eff={str(c['effective_max_date']):10s} raw={str(c['raw_max_date']):10s} man={str(c['manifest_latest_obs']):10s} ({c['date_source']}){na_note}")

    print("\n=== LAB PIECES (7) ===")
    for lab in report["labs"]:
        sync = "synced" if lab["data_synced_with_public"] else "OUT_OF_SYNC"
        print(f"  {lab['slug']:22s} pub={str(lab['published_date']):10s} {sync:11s} dates={lab['data_dates']}")

    print("\n=== RELEASES (8) ===")
    for r in report["releases"]:
        st = "BUILD_STALE" if r["build_stale"] else "ok"
        df = "DRAFT_DIFF" if r["draft_diff"] else "clean"
        print(f"  {r['slug']:14s} ed={str(r['latest_edition']):7s} {st:11s} {df:10s} pub={r['published_build']} loc={r['local_build']}")

    print("\n=== QUESTIONS (12) ===")
    for q in report["questions"]:
        st = f"STALE({','.join(s['collection'] for s in q['stale_sources'])})" if q["stale_sources"] else "ok"
        df = "DRAFT_DIFF" if q["draft_diff"] else "clean"
        print(f"  {q['slug']:28s} [{str(q['status']):8s}] snap={str(q['latest_snapshot']):10s} {df:10s} {st}")


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Audit Working Questions freshness across collections, Lab, releases, and questions.")
    ap.add_argument("--charts", action="store_true", help="Print per-chart max observation dates for all 18 collections.")
    ap.add_argument("--json", action="store_true", help="Output full report as JSON.")
    args = ap.parse_args(argv)

    deps_cfg = yaml.safe_load((ROOT / "collections" / "dependencies.yml").read_text(encoding="utf-8")) or {}
    pages_cfg = yaml.safe_load((ROOT / "editor" / "pages.yml").read_text(encoding="utf-8")) or {}

    coll_audit = audit_collections(deps_cfg, pages_cfg)
    labs_audit = audit_labs()
    pages_audit = audit_pages(coll_audit["collections"])

    report = {
        "collections": coll_audit["collections"],
        "dependencies": coll_audit["dependencies"],
        "labs": labs_audit,
        "releases": pages_audit["releases"],
        "questions": pages_audit["questions"],
    }
    if args.json:
        print(json.dumps(report, indent=2))
    else:
        print_report(report, show_charts=args.charts)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
