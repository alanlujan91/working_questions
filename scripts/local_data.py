#!/usr/bin/env python3
"""Offline catalog, discovery, and extraction tool for Working Questions local data.

Resolves canonical complete non-rehearsal runs (mirroring collections/_shared/R/upstream.R),
searches across agency series IDs, FRED aliases, titles, and table labels, and extracts
tidy CSV/JSON time series without touching the network or ~/.Renviron.
"""
from __future__ import annotations

import argparse
import csv
import gzip
import io
import json
import re
import signal
import sys
import zipfile
from pathlib import Path
from typing import Any

RUN_ID_RE = re.compile(r"^run-\d{8}T\d{6}Z-[0-9a-f]{4}$")
BUILD_ID_RE = re.compile(r"^build-\d{8}T\d{6}Z-[0-9a-f]{4}$")

# Curated FRED/macro aliases -> canonical (collection, series_id_or_code, label, notes)
ALIASES: dict[str, dict[str, Any]] = {
    "UNRATE": {
        "collection": "jobs",
        "series_id": "LNS14000000",
        "label": "Civilian unemployment rate (published 1-decimal, SA)",
        "alt": [("inflation", "UNRATE")],
        "caveat": "CPS missing 2025-10-01. Unrounded rate = LNS13000000 / LNS11000000.",
    },
    "UNEMPLOY": {
        "collection": "jobs",
        "series_id": "LNS13000000",
        "label": "Unemployed level, thousands (SA)",
        "caveat": "CPS missing 2025-10-01.",
    },
    "CLF16OV": {
        "collection": "jobs",
        "series_id": "LNS11000000",
        "label": "Civilian labor force level, thousands (SA)",
        "caveat": "CPS missing 2025-10-01.",
    },
    "UEMPMEAN": {
        "collection": "jobs",
        "series_id": "LNS13008275",
        "label": "Average weeks unemployed (unemployment duration, SA)",
        "caveat": "CPS missing 2025-10-01.",
    },
    "UEMPMED": {
        "collection": "jobs",
        "series_id": "LNS13008276",
        "label": "Median weeks unemployed (unemployment duration, SA)",
        "caveat": "Starts 1967-07-01; CPS missing 2025-10-01.",
    },
    "PAYEMS": {
        "collection": "jobs",
        "series_id": "CES0000000001",
        "label": "Total nonfarm payroll employment, thousands (SA)",
        "caveat": "CES level; monthly change = diff.",
    },
    "USPRIV": {
        "collection": "jobs",
        "series_id": "CES0500000001",
        "label": "Total private payroll employment, thousands (SA)",
        "caveat": "",
    },
    "CES0500000003": {
        "collection": "jobs",
        "series_id": "CES0500000003",
        "label": "Average hourly earnings, all private employees, USD/hr (SA)",
        "alt": [("cpi", "CES0500000003")],
        "caveat": "Starts 2006-03-01.",
    },
    "AHETPI": {
        "collection": "cpi",
        "series_id": "CES0500000008",
        "label": "Average hourly earnings, production & nonsupervisory, USD/hr (SA)",
        "caveat": "Nominal USD/hr.",
    },
    "LNS12300060": {
        "collection": "jobs",
        "series_id": "LNS12300060",
        "label": "Prime-age (25-54) employment-population ratio (SA)",
        "caveat": "CPS missing 2025-10-01.",
    },
    "LNS11300060": {
        "collection": "jobs",
        "series_id": "LNS11300060",
        "label": "Prime-age (25-54) labor force participation rate (SA)",
        "caveat": "CPS missing 2025-10-01.",
    },
    "CPIAUCSL": {
        "collection": "cpi",
        "series_id": "CUSR0000SA0",
        "label": "CPI-U all items, U.S. city average (SA, 1982-84=100)",
        "alt": [("inflation", "CPIAUCSL")],
        "caveat": "cpi run starts 1997 (2025-10 published NA; value_interp available); inflation/inputs has FRED 1947+.",
    },
    "CPILFESL": {
        "collection": "cpi",
        "series_id": "CUSR0000SA0L1E",
        "label": "CPI-U all items less food and energy (SA, 1982-84=100)",
        "alt": [("inflation", "CPILFESL")],
        "caveat": "cpi run starts 1997; inflation/inputs has FRED 1957+.",
    },
    "PCEPI": {
        "collection": "pce",
        "series_id": "DPCERG",
        "label": "PCE chain-type price index (SA, 2017=100)",
        "alt": [("inflation", "PCEPI")],
        "caveat": "BEA monthly NIPA Table U20404 (1959+).",
    },
    "PCEPILFE": {
        "collection": "pce",
        "series_id": "DPCCRG",
        "label": "Core PCE price index (excl. food & energy, SA, 2017=100)",
        "alt": [("inflation", "PCEPILFE")],
        "caveat": "BEA monthly NIPA Table U20404 (1959+).",
    },
    "PCE": {
        "collection": "pce",
        "series_id": "DPCERC",
        "label": "Personal consumption expenditures, nominal $ millions SAAR",
        "alt": [("inflation", "PCE")],
        "caveat": "BEA monthly NIPA Table U20405 (1959+).",
    },
    "PCEC96": {
        "collection": "pce",
        "series_id": "DPCERX",
        "label": "Real PCE, chained dollars, $ millions SAAR",
        "alt": [("inflation", "PCEC96")],
        "caveat": "BEA monthly NIPA Table T20806.",
    },
    "GDPC1": {
        "collection": "gdp",
        "series_id": "A191RX",
        "label": "Real GDP, chained dollars, SAAR (quarterly, dated quarter-end)",
        "caveat": "Quarterly, dated at quarter-end month (Mar/Jun/Sep/Dec), 1947+.",
    },
    "A191RL": {
        "collection": "gdp",
        "series_id": "A191RL",
        "label": "Real GDP quarterly percent change, annual rate (SAAR)",
        "caveat": "Quarterly, dated at quarter-end month (Mar/Jun/Sep/Dec), 1947+.",
    },
    "GDPDEF": {
        "collection": "inflation",
        "series_id": "GDPDEF",
        "label": "GDP implicit price deflator (quarterly, SA)",
        "caveat": "Quarterly from FRED extra CSV, 1947+.",
    },
    "FEDFUNDS": {
        "collection": "inflation",
        "series_id": "FEDFUNDS",
        "label": "Effective federal funds rate, monthly (%)",
        "caveat": "FRED monthly, 1954+.",
    },
    "NROU": {
        "collection": "inflation",
        "series_id": "NROU",
        "label": "CBO noncyclical rate of unemployment (quarterly, %)",
        "caveat": "Quarterly CBO projection through 2036.",
    },
    "OPHNFB": {
        "collection": "productivity",
        "series_id": "PRS85006093",
        "label": "Nonfarm business labor productivity index (2017=100)",
        "alt": [("inflation", "OPHNFB")],
        "caveat": "Quarterly, dated at quarter-end month, 1947+.",
    },
    "ECIWAG": {
        "collection": "eci",
        "series_id": "CIS2020000000000I",
        "label": "ECI wages & salaries, private industry index (SA)",
        "alt": [("inflation", "ECIWAG")],
        "caveat": "Quarterly, dated at quarter-end month, 2001+.",
    },
    "JTSJOL": {
        "collection": "jolts",
        "series_id": "JTS000000000000000JOL",
        "label": "Job openings level, total nonfarm, thousands (SA)",
        "caveat": "Starts 2000-12-01.",
    },
    "JTSJOR": {
        "collection": "jolts",
        "series_id": "JTS000000000000000JOR",
        "label": "Job openings rate, total nonfarm (SA)",
        "caveat": "Starts 2000-12-01.",
    },
    "JTSHIR": {
        "collection": "jolts",
        "series_id": "JTS000000000000000HIR",
        "label": "Hires rate, total nonfarm (SA)",
        "caveat": "Starts 2000-12-01.",
    },
    "JTSQUR": {
        "collection": "jolts",
        "series_id": "JTS000000000000000QUR",
        "label": "Quits rate, total nonfarm (SA)",
        "caveat": "Starts 2000-12-01.",
    },
    "UMCSENT": {
        "collection": "affordability",
        "series_id": "ICS_ALL",
        "label": "University of Michigan Index of Consumer Sentiment",
        "caveat": "Historical starts 1951 (monthly from 1978).",
    },
    "MSPUS": {
        "collection": "affordability",
        "series_id": "MSPUS",
        "label": "Median sales price of houses sold, NSA (quarterly USD)",
        "caveat": "From affordability/support/median_home_price.csv.",
    },
    "APU000072610": {
        "collection": "affordability",
        "series_id": "APU000072610",
        "label": "Average electricity price per kWh, U.S. city average (NSA)",
        "caveat": "From affordability/support/electricity.csv.",
    },
    "DGS10": {
        "collection": "rates",
        "series_id": "DGS10",
        "label": "10-year Treasury constant maturity yield (%)",
        "caveat": "Daily business days from rates bundle/build.",
    },
    "DGS2": {
        "collection": "rates",
        "series_id": "DGS2",
        "label": "2-year Treasury constant maturity yield (%)",
        "caveat": "Daily business days from rates bundle/build.",
    },
    "DGS3MO": {
        "collection": "rates",
        "series_id": "DGS3MO",
        "label": "3-month Treasury constant maturity yield (%)",
        "caveat": "Daily business days from rates bundle/build.",
    },
    "DFII10": {
        "collection": "rates",
        "series_id": "DFII10",
        "label": "10-year TIPS real yield (%)",
        "caveat": "Daily business days from rates waterfall/build.",
    },
    "T10YIE": {
        "collection": "rates",
        "series_id": "be10",
        "label": "10-year Treasury breakeven inflation rate (%)",
        "caveat": "Daily business days from rates-breakevens.",
    },
    "PCETRIM12M159SFRBDAL": {
        "collection": "inflation",
        "series_id": "PCETRIM12M159SFRBDAL",
        "label": "Dallas Fed Trimmed Mean PCE inflation rate, 12m (%)",
        "caveat": "FRED monthly, 1978+.",
    },
    "MEDCPIM158SFRBCLE": {
        "collection": "inflation",
        "series_id": "MEDCPIM158SFRBCLE",
        "label": "Cleveland Fed Median CPI, 1-month annualized (%)",
        "caveat": "Cleveland Fed CSV in inflation/inputs/.",
    },
    "TRMMEANCPIM158SFRBCLE": {
        "collection": "inflation",
        "series_id": "TRMMEANCPIM158SFRBCLE",
        "label": "Cleveland Fed 16% Trimmed-Mean CPI, 1-month annualized (%)",
        "caveat": "Cleveland Fed CSV in inflation/inputs/.",
    },
    "STICKCPIM159SFRBATL": {
        "collection": "inflation",
        "series_id": "STICKCPIM159SFRBATL",
        "label": "Atlanta Fed Sticky Price CPI, 12-month (%)",
        "caveat": "FRED extra CSV in inflation/inputs/, 1968+.",
    },
    "CORESTICKM159SFRBATL": {
        "collection": "inflation",
        "series_id": "CORESTICKM159SFRBATL",
        "label": "Atlanta Fed Core Sticky Price CPI, 12-month (%)",
        "caveat": "FRED extra CSV in inflation/inputs/, 1968+.",
    },
}


def find_repo_root(start: Path | None = None) -> Path:
    cur = (start or Path(__file__).resolve()).resolve()
    for p in [cur, *cur.parents]:
        if (p / "collections" / "dependencies.yml").is_file():
            return p
    raise RuntimeError("Repository root not found")


def _read_manifest(run_dir: Path) -> dict | None:
    mf = run_dir / "manifest.json"
    if not mf.is_file():
        return None
    try:
        return json.loads(mf.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None


def resolve_run(root: Path, collection: str) -> dict | None:
    """Mirror collections/_shared/R/upstream.R: latest.txt -> newest complete non-rehearsal run."""
    cdir = root / "collections" / collection
    runs_dir = cdir / "data" / "runs"
    if not runs_dir.is_dir():
        return None

    def _usable(man: dict | None) -> bool:
        return man is not None and man.get("status") == "complete" and man.get("rehearsal") is not True

    lt = cdir / "work" / "latest.txt"
    if lt.is_file():
        txt = lt.read_text(encoding="utf-8", errors="ignore")
        m = re.search(r"\brun=(run-[0-9]{8}T[0-9]{6}Z-[0-9a-f]{4})\b", txt)
        if m:
            rid = m.group(1)
            rdir = runs_dir / rid
            man = _read_manifest(rdir)
            if _usable(man):
                return {"id": rid, "dir": rdir, "manifest": man, "source": "latest.txt"}

    for rdir in sorted(runs_dir.iterdir(), reverse=True):
        if not rdir.is_dir() or not RUN_ID_RE.match(rdir.name):
            continue
        man = _read_manifest(rdir)
        if _usable(man):
            return {"id": rdir.name, "dir": rdir, "manifest": man, "source": "newest_complete"}
    return None


def resolve_build(root: Path, collection: str) -> dict | None:
    cdir = root / "collections" / collection
    bdir = cdir / "work" / "builds"
    if not bdir.is_dir():
        return None
    lt = cdir / "work" / "latest.txt"
    if lt.is_file():
        txt = lt.read_text(encoding="utf-8", errors="ignore")
        m = re.search(r"\bbuild=(build-[0-9]{8}T[0-9]{6}Z-[0-9a-f]{4})\b", txt)
        if m:
            bd = bdir / m.group(1)
            if bd.is_dir():
                return {"id": m.group(1), "dir": bd, "source": "latest.txt"}
    for bd in sorted(bdir.iterdir(), reverse=True):
        if bd.is_dir() and BUILD_ID_RE.match(bd.name):
            return {"id": bd.name, "dir": bd, "source": "newest_build"}
    return None


def _newest_file(directory: Path, pattern: str) -> Path | None:
    if not directory.is_dir():
        return None
    hits = sorted(directory.glob(pattern))
    return hits[-1] if hits else None


def _series_long_summary(csv_path: Path) -> tuple[str | None, str | None, int]:
    if not csv_path.is_file():
        return None, None, 0
    sids: set[str] = set()
    mn = mx = None
    with csv_path.open("r", encoding="utf-8", newline="") as fh:
        rd = csv.DictReader(fh)
        for row in rd:
            val = row.get("value")
            if val in (None, "", "NA", "-"):
                continue
            sid = row.get("series_id")
            if sid:
                sids.add(sid)
            d = row.get("date")
            if d:
                if mn is None or d < mn:
                    mn = d
                if mx is None or d > mx:
                    mx = d
    return mn, mx, len(sids)


def _collection_inventory_entry(root: Path, coll: str) -> dict[str, Any]:
    run = resolve_run(root, coll)
    build = resolve_build(root, coll)
    entry: dict[str, Any] = {
        "collection": coll,
        "kind": "collection",
        "run_id": run["id"] if run else None,
        "run_source": run["source"] if run else None,
        "reference_month": run["manifest"].get("reference_month") if run else None,
        "build_id": build["id"] if build else None,
        "date_min": None,
        "date_max": None,
        "series_count": None,
        "storage": None,
        "caveat": "",
    }

    if coll in ("jobs", "jolts", "eci", "productivity"):
        if run:
            mn, mx, n = _series_long_summary(run["dir"] / "series_long.csv")
            entry.update(date_min=mn, date_max=mx, series_count=n, storage="series_long.csv")
        if coll == "jobs":
            entry["caveat"] = "CPS missing 2025-10-01; flows missing 2025-10 & 2025-11."
        elif coll == "eci":
            entry["caveat"] = "Quarterly (dated Mar/Jun/Sep/Dec). Frozen SIC 1980-2005 in support/eci_long.csv."
        elif coll == "productivity":
            entry["caveat"] = "Quarterly (dated Mar/Jun/Sep/Dec)."
    elif coll == "cpi":
        if run:
            entry["storage"] = "cpi_weighted.csv.gz + wages.csv"
            entry["date_min"] = "1997-01-01"
            entry["date_max"] = f"{entry['reference_month']}-01" if entry["reference_month"] else None
            entry["series_count"] = 7936
            entry["caveat"] = "2025-10-01 published value is NA (value_interp available); weights start 2012-03."
    elif coll == "pce":
        if run:
            entry["storage"] = "pce_tables.csv.gz"
            entry["date_min"] = "1959-01-01"
            entry["date_max"] = f"{entry['reference_month']}-01" if entry["reference_month"] else None
            entry["caveat"] = "BEA monthly NIPA tables U20404, U20405, T20806."
    elif coll == "gdp":
        if run:
            entry["storage"] = "gdp_tables.csv.gz"
            entry["date_min"] = "1947-03-01"
            entry["date_max"] = f"{entry['reference_month']}-01" if entry["reference_month"] else None
            entry["caveat"] = f"Quarterly (dated Mar/Jun/Sep/Dec), estimate={run['manifest'].get('estimate', 'unknown')}."
    elif coll == "immigration":
        if run:
            entry["storage"] = "employment.csv, aux.csv, aggregates.csv"
            entry["date_min"] = "2000-01-01"
            entry["date_max"] = run["manifest"].get("newest_month")
            entry["series_count"] = run["manifest"].get("industries")
            entry["caveat"] = "CES flat-file industry extract (raw multi-GB file discarded)."
    elif coll == "inflation":
        z = _newest_file(root / "collections/inflation/inputs", "fred-*.zip")
        entry["storage"] = z.name if z else "inputs/"
        entry["date_min"] = "1947-01-01"
        entry["date_max"] = f"{entry['reference_month']}-01" if entry["reference_month"] else None
        entry["caveat"] = "FRED zip + Cleveland/Atlanta/SF/NY Fed CSVs; CPI/PCE/ECI spliced from agency runs at build."
    elif coll == "affordability":
        entry["storage"] = "run indices.csv + support/{electricity,median_home_price,aca}.csv"
        entry["date_min"] = "1951-02-01"
        entry["date_max"] = f"{entry['reference_month']}-01" if entry["reference_month"] else None
        entry["caveat"] = "Michigan survey + FRED electricity & MSPUS + KFF ACA."
    elif coll == "rates":
        z = _newest_file(root / "collections/rates/work/downloads", "rates-*.zip")
        entry["storage"] = z.name if z else "work/builds/ (chart CSVs)"
        entry["date_min"] = "1982-01-08"
        entry["date_max"] = f"{entry['reference_month']}-01" if entry["reference_month"] else None
        entry["caveat"] = "Slope 1982+; yields/spreads 2018+ (or 2000+ after next refresh)."
    elif coll == "ipums":
        if run:
            csvs = sorted(p.name for p in run["dir"].glob("*.csv"))
            entry["storage"] = f"{len(csvs)} collapsed CSVs"
            entry["date_min"] = "1989-12-01"
            entry["date_max"] = f"{entry['reference_month']}-01" if entry["reference_month"] else None
            entry["series_count"] = len(csvs)
            entry["caveat"] = "Pre-aggregated tables imported from ~/Documents; raw IPUMS microdata not stored here."
    elif coll in ("deportations", "genderjobs", "cex"):
        if run:
            files = sorted(p.name for p in run["dir"].iterdir() if p.is_file() and p.name not in ("manifest.json", "SHA256SUMS"))
            entry["storage"] = ", ".join(files[:3])
            entry["caveat"] = "Frozen manual input snapshot."
    else:
        entry["storage"] = "derived build (charts/*/data.csv)"
        entry["caveat"] = "Built downstream from upstream runs."
    return entry


def build_inventory(root: Path) -> list[dict[str, Any]]:
    items: list[dict[str, Any]] = []
    cdir = root / "collections"
    for p in sorted(cdir.iterdir()):
        if p.is_dir() and not p.name.startswith("_"):
            items.append(_collection_inventory_entry(root, p.name))
    lab_dir = root / "content" / "lab"
    if lab_dir.is_dir():
        for p in sorted(lab_dir.iterdir()):
            if not p.is_dir():
                continue
            dfiles = sorted(f.name for f in (p / "data").iterdir() if f.is_file() and not f.name.startswith(".")) if (p / "data").is_dir() else []
            items.append(
                {
                    "collection": f"lab/{p.name}",
                    "kind": "lab",
                    "run_id": None,
                    "run_source": None,
                    "reference_month": None,
                    "build_id": None,
                    "date_min": None,
                    "date_max": None,
                    "series_count": len(dfiles),
                    "storage": ", ".join(dfiles[:4]),
                    "caveat": "Data Visualization Lab artifact under content/lab/.",
                }
            )
    return items


# ---- Series Extraction & Search ------------------------------------------------------------------

def _read_config_labels(root: Path, coll: str) -> dict[str, str]:
    """Extract series ID -> label mappings from collections/<c>/config.yml and charts/*.yml."""
    labels: dict[str, str] = {}
    cdir = root / "collections" / coll
    for yml in [cdir / "config.yml", *sorted((cdir / "charts").glob("*.yml"))]:
        if not yml.is_file():
            continue
        txt = yml.read_text(encoding="utf-8", errors="ignore")
        chart_ctx = ""
        mt = re.search(r"^title_neutral:\s*[\"']?([^\"'\n]+)", txt, re.M)
        if mt:
            chart_ctx = f" [{mt.group(1).strip()}]"
        for line in txt.splitlines():
            m = re.search(r"id:\s*([A-Za-z0-9_]+).*?\blabel:\s*[\"']?([^\"',}\]]+)", line)
            if m and m.group(1) not in labels:
                labels[m.group(1)] = m.group(2).strip() + chart_ctx
            m2 = re.search(r"code:\s*([A-Za-z0-9_]+).*?\blabel:\s*[\"']?([^\"',}\]]+)", line)
            if m2 and m2.group(1) not in labels:
                labels[m2.group(1)] = m2.group(2).strip() + chart_ctx
    return labels


def _extract_from_series_long(csv_path: Path, target_ids: set[str], coll: str, run_id: str) -> list[dict[str, Any]]:
    rows: list[dict[str, Any]] = []
    if not csv_path.is_file():
        return rows
    with csv_path.open("r", encoding="utf-8", newline="") as fh:
        for r in csv.DictReader(fh):
            sid = r.get("series_id", "")
            if sid not in target_ids:
                continue
            vraw = r.get("value", "")
            if vraw in ("", "NA", "-"):
                continue
            try:
                val = float(vraw)
            except ValueError:
                continue
            rows.append(
                {
                    "series_id": sid,
                    "collection": coll,
                    "run_id": run_id,
                    "date": r["date"],
                    "value": val,
                    "label": "",
                }
            )
    return rows


def _extract_from_cpi(run_dir: Path, target_ids: set[str], run_id: str, *, interpolated: bool = False) -> list[dict[str, Any]]:
    rows: list[dict[str, Any]] = []
    wf = run_dir / "wages.csv"
    if wf.is_file():
        with wf.open("r", encoding="utf-8", newline="") as fh:
            for r in csv.DictReader(fh):
                if r.get("series_id") in target_ids and r.get("value") not in ("", "NA"):
                    rows.append(
                        {
                            "series_id": r["series_id"],
                            "collection": "cpi",
                            "run_id": run_id,
                            "date": r["date"],
                            "value": float(r["value"]),
                            "label": "Average hourly earnings (wages.csv)",
                        }
                    )
    cpi_targets = {t for t in target_ids if t.startswith("CU")}
    gz = run_dir / "cpi_weighted.csv.gz"
    if cpi_targets and gz.is_file():
        with gzip.open(gz, "rt", encoding="utf-8", newline="") as fh:
            for r in csv.DictReader(fh):
                sid = r.get("series_id", "")
                if sid not in cpi_targets or r.get("period") == "M13":
                    continue
                col = "value_interp" if interpolated else "value"
                vraw = r.get(col, "")
                if vraw in ("", "NA"):
                    continue
                rows.append(
                    {
                        "series_id": sid,
                        "collection": "cpi",
                        "run_id": run_id,
                        "date": r["date"],
                        "value": float(vraw),
                        "label": r.get("item_name", ""),
                    }
                )
    return rows


def _extract_from_nipa_gz(gz: Path, coll: str, run_id: str, target_ids: set[str], preferred_tables: tuple[str, ...]) -> list[dict[str, Any]]:
    if not gz.is_file():
        return []
    # Support "SeriesCode" or "TableId:LineNo" or "TableId:SeriesCode"
    by_key: dict[tuple[str, str], tuple[int, dict[str, Any]]] = {}
    with gzip.open(gz, "rt", encoding="utf-8", newline="") as fh:
        for r in csv.DictReader(fh):
            code = r.get("SeriesCode", "")
            tid = r.get("TableId", "")
            lno = r.get("LineNo", "")
            matched = None
            if code in target_ids:
                matched = code
            elif f"{tid}:{code}" in target_ids:
                matched = f"{tid}:{code}"
            elif f"{tid}:{lno}" in target_ids:
                matched = f"{tid}:{lno}"
            if not matched:
                continue
            vraw = r.get("Value", "")
            if vraw in ("", "NA"):
                continue
            prio = preferred_tables.index(tid) if tid in preferred_tables else len(preferred_tables)
            key = (matched, r["date"])
            if key not in by_key or prio < by_key[key][0]:
                by_key[key] = (
                    prio,
                    {
                        "series_id": matched,
                        "collection": coll,
                        "run_id": run_id,
                        "date": r["date"],
                        "value": float(vraw),
                        "label": f"{r.get('SeriesLabel', '')} ({tid}:{lno})",
                    },
                )
    return [v[1] for _, v in sorted(by_key.items(), key=lambda kv: (kv[0][0], kv[0][1]))]


def _extract_from_inflation(root: Path, target_ids: set[str]) -> list[dict[str, Any]]:
    inp = root / "collections" / "inflation" / "inputs"
    if not inp.is_dir():
        return []
    rows: list[dict[str, Any]] = []
    seen: set[tuple[str, str]] = set()

    def _add(sid: str, src: str, dt: str, val: str, lab: str) -> None:
        if val in ("", "NA", "."):
            return
        try:
            fval = float(val)
        except ValueError:
            return
        if (sid, dt) in seen:
            return
        seen.add((sid, dt))
        rows.append({"series_id": sid, "collection": "inflation", "run_id": src, "date": dt, "value": fval, "label": lab})

    z = _newest_file(inp, "fred-*.zip")
    if z:
        with zipfile.ZipFile(z) as zf:
            for member in ("monthly.csv", "quarterly.csv"):
                if member not in zf.namelist():
                    continue
                with zf.open(member) as raw:
                    rd = csv.DictReader(io.TextIOWrapper(raw, encoding="utf-8"))
                    cols = [c for c in (rd.fieldnames or []) if c in target_ids]
                    if not cols:
                        continue
                    for r in rd:
                        dt = r.get("observation_date", "")
                        for c in cols:
                            _add(c, z.name, dt, r.get(c, ""), f"FRED ({member})")

    cle = _newest_file(inp, "cleveland-*.csv")
    if cle:
        with cle.open("r", encoding="utf-8", newline="") as fh:
            rd = csv.DictReader(fh)
            cols = [c for c in (rd.fieldnames or []) if c in target_ids]
            if cols:
                for r in rd:
                    for c in cols:
                        _add(c, cle.name, r["observation_date"], r.get(c, ""), "Cleveland Fed")

    for sid in sorted(target_ids):
        extra = _newest_file(inp, f"fred-extra-*-{sid}.csv")
        if extra:
            with extra.open("r", encoding="utf-8", newline="") as fh:
                for r in csv.DictReader(fh):
                    _add(sid, extra.name, r.get("observation_date", ""), r.get(sid, ""), "FRED extra")

    if "SFFED_CYCLICAL" in target_ids or "SFFED_ACYCLICAL" in target_ids:
        sf = _newest_file(inp, "sffed-cyclical-core-pce-*.csv")
        if sf:
            with sf.open("r", encoding="utf-8", newline="") as fh:
                for r in csv.DictReader(fh):
                    ym = r.get("Year-month", "").strip()
                    m = re.match(r"^(\d{4})m(\d{1,2})$", ym)
                    if not m:
                        continue
                    dt = f"{m.group(1)}-{int(m.group(2)):02d}-01"
                    if "SFFED_CYCLICAL" in target_ids:
                        _add("SFFED_CYCLICAL", sf.name, dt, r.get("Cyclical inflation", ""), "SF Fed Cyclical Core PCE")
                    if "SFFED_ACYCLICAL" in target_ids:
                        _add("SFFED_ACYCLICAL", sf.name, dt, r.get("Acyclical inflation", ""), "SF Fed Acyclical Core PCE")

    if "NYFED_MCT" in target_ids:
        ny = _newest_file(inp, "nyfed-mct-*.csv")
        if ny:
            with ny.open("r", encoding="utf-8", newline="") as fh:
                lines = fh.read().splitlines()
                for line in lines[4:]:
                    parts = line.split(",")
                    if len(parts) >= 4 and re.match(r"^\d{4}-\d{2}-\d{2}$", parts[1]):
                        _add("NYFED_MCT", ny.name, parts[1], parts[3], "NY Fed Multivariate Core Trend")
    return rows


def _extract_from_affordability(root: Path, target_ids: set[str]) -> list[dict[str, Any]]:
    rows: list[dict[str, Any]] = []
    run = resolve_run(root, "affordability")
    if run and (run["dir"] / "indices.csv").is_file():
        with (run["dir"] / "indices.csv").open("r", encoding="utf-8", newline="") as fh:
            rd = csv.DictReader(fh)
            cols = [c for c in (rd.fieldnames or []) if c in target_ids]
            if cols:
                for r in rd:
                    for c in cols:
                        if r.get(c) not in ("", "NA"):
                            rows.append({"series_id": c, "collection": "affordability", "run_id": run["id"], "date": r["date"], "value": float(r[c]), "label": "Michigan Survey"})
    sup = root / "collections" / "affordability" / "support"
    support_map = {"APU000072610": ("electricity.csv", "Electricity $/kWh"), "MSPUS": ("median_home_price.csv", "Median Home Price"), "ACA_BENCHMARK": ("aca_benchmark_premium.csv", "ACA Benchmark Premium")}
    for tid, (fn, lab) in support_map.items():
        if tid in target_ids and (sup / fn).is_file():
            with (sup / fn).open("r", encoding="utf-8", newline="") as fh:
                for r in csv.DictReader(fh):
                    if r.get("value") not in ("", "NA"):
                        rows.append({"series_id": tid, "collection": "affordability", "run_id": f"support/{fn}", "date": r["date"], "value": float(r["value"]), "label": lab})
    return rows


def _extract_from_rates(root: Path, target_ids: set[str]) -> list[dict[str, Any]]:
    rows: list[dict[str, Any]] = []
    seen: set[tuple[str, str]] = set()
    target_to_zip = {"be10": "T10YIE", "be5": "T5YIE", "be5y5y": "T5YIFR"}
    zip_to_target = {v: k for k, v in target_to_zip.items()}
    # Prefer raw ZIP when available, then fill any remaining IDs from build chart CSVs
    z = _newest_file(root / "collections/rates/work/downloads", "rates-*.zip")
    if z:
        with zipfile.ZipFile(z) as zf:
            for member in ("fred_yields.csv", "oecd-10y.csv"):
                if member not in zf.namelist():
                    continue
                with zf.open(member) as raw:
                    rd = csv.DictReader(io.TextIOWrapper(raw, encoding="utf-8"))
                    fnames = set(rd.fieldnames or [])
                    col_pairs: list[tuple[str, str]] = []
                    for tid in sorted(target_ids):
                        if tid in fnames:
                            col_pairs.append((tid, tid))
                        elif target_to_zip.get(tid) in fnames:
                            col_pairs.append((target_to_zip[tid], tid))
                    if not col_pairs:
                        continue
                    for r in rd:
                        dt = r.get("observation_date", "")
                        for col, emit_id in col_pairs:
                            val = r.get(col, "")
                            if val in ("", "NA", ".") or (emit_id, dt) in seen:
                                continue
                            seen.add((emit_id, dt))
                            rows.append({"series_id": emit_id, "collection": "rates", "run_id": z.name, "date": dt, "value": float(val), "label": member})

    found_ids = {r["series_id"] for r in rows}
    remaining = target_ids - found_ids
    if not remaining:
        return rows

    build = resolve_build(root, "rates")
    if not build:
        return rows
    for chart in ("rates-curve", "rates-breakevens", "rates-slope", "rates-rstar", "rates-term-premium", "rates-components", "rates-waterfall"):
        dp = build["dir"] / "charts" / chart / "data.csv"
        if not dp.is_file():
            continue
        with dp.open("r", encoding="utf-8", newline="") as fh:
            rd = csv.DictReader(fh)
            fnames = set(rd.fieldnames or [])
            col_pairs = []
            for tid in sorted(remaining):
                if tid in fnames:
                    col_pairs.append((tid, tid))
                elif zip_to_target.get(tid) in fnames:
                    col_pairs.append((zip_to_target[tid], tid))
            if not col_pairs:
                continue
            for r in rd:
                dt = r.get("date", "")
                for col, emit_id in col_pairs:
                    val = r.get(col, "")
                    if val in ("", "NA") or (emit_id, dt) in seen:
                        continue
                    seen.add((emit_id, dt))
                    rows.append({"series_id": emit_id, "collection": "rates", "run_id": build["id"], "date": dt, "value": float(val), "label": chart})
    return rows


def extract_series(
    root: Path,
    queries: list[str],
    *,
    collection: str | None = None,
    date_from: str | None = None,
    date_to: str | None = None,
    interpolated: bool = False,
) -> list[dict[str, Any]]:
    # Group requested IDs by resolved collection
    by_coll: dict[str, list[tuple[str, str]]] = {}  # coll -> [(alias_or_query, real_id)]
    for q in queries:
        qu = q.upper()
        if qu in ALIASES:
            info = ALIASES[qu]
            target_coll = collection or info["collection"]
            real_id = info["series_id"]
            if collection and collection != info["collection"]:
                for alt_c, alt_id in info.get("alt", []):
                    if alt_c == collection:
                        real_id = alt_id
                        break
            by_coll.setdefault(target_coll, []).append((q, real_id))
        else:
            if collection:
                by_coll.setdefault(collection, []).append((q, q))
            else:
                # Infer collection from prefix or hits
                inferred = _infer_collection_for_id(root, q)
                by_coll.setdefault(inferred, []).append((q, q))

    out: list[dict[str, Any]] = []
    for coll, pairs in by_coll.items():
        ids = {rid for _, rid in pairs}
        alias_map: dict[str, str] = {}
        for orig, rid in pairs:
            alias_map.setdefault(rid, orig)
        labels = _read_config_labels(root, coll)
        extracted: list[dict[str, Any]] = []
        if coll in ("jobs", "jolts", "eci", "productivity"):
            run = resolve_run(root, coll)
            if run:
                extracted = _extract_from_series_long(run["dir"] / "series_long.csv", ids, coll, run["id"])
        elif coll == "cpi":
            run = resolve_run(root, "cpi")
            if run:
                extracted = _extract_from_cpi(run["dir"], ids, run["id"], interpolated=interpolated)
        elif coll == "pce":
            run = resolve_run(root, "pce")
            if run:
                extracted = _extract_from_nipa_gz(run["dir"] / "pce_tables.csv.gz", "pce", run["id"], ids, ("U20404", "U20405", "T20806"))
        elif coll == "gdp":
            run = resolve_run(root, "gdp")
            if run:
                extracted = _extract_from_nipa_gz(run["dir"] / "gdp_tables.csv.gz", "gdp", run["id"], ids, ("T10401", "T10106", "T10403", "T10102"))
        elif coll == "inflation":
            extracted = _extract_from_inflation(root, ids)
        elif coll == "affordability":
            extracted = _extract_from_affordability(root, ids)
        elif coll == "rates":
            extracted = _extract_from_rates(root, ids)

        for r in extracted:
            if date_from and r["date"] < date_from:
                continue
            if date_to and r["date"] > date_to:
                continue
            r["alias"] = alias_map.get(r["series_id"], r["series_id"])
            if not r["label"]:
                r["label"] = labels.get(r["series_id"], "")
            out.append(r)

    out.sort(key=lambda r: (r["series_id"], r["date"]))
    return out


def _infer_collection_for_id(root: Path, sid: str) -> str:
    for info in ALIASES.values():
        if info["series_id"] == sid:
            return info["collection"]
    if sid.startswith("JTS"):
        return "jolts"
    if sid.startswith(("CIS", "CIU")):
        return "eci"
    if sid.startswith("PRS"):
        return "productivity"
    if sid.startswith("CU"):
        return "cpi"
    if sid.startswith(("LNS", "LNU", "CES")):
        return "jobs"
    if sid.startswith(("DGS", "DFII", "T10Y", "T5Y", "be", "s10")):
        return "rates"
    # Check inflation FRED zip headers
    inp = root / "collections" / "inflation" / "inputs"
    z = _newest_file(inp, "fred-*.zip")
    if z:
        with zipfile.ZipFile(z) as zf:
            for member in ("monthly.csv", "quarterly.csv"):
                if member in zf.namelist():
                    with zf.open(member) as raw:
                        hdr = raw.readline().decode("utf-8", errors="ignore").strip().split(",")
                        if sid in hdr:
                            return "inflation"
    if _newest_file(inp, f"fred-extra-*-{sid}.csv"):
        return "inflation"
    # Scan full NIPA series registers (no artificial row cap; PCE/GDP SeriesCode may appear past row 20k)
    for coll, gz_name in (("pce", "pce_tables.csv.gz"), ("gdp", "gdp_tables.csv.gz")):
        run = resolve_run(root, coll)
        if run and (run["dir"] / gz_name).is_file():
            with gzip.open(run["dir"] / gz_name, "rt", encoding="utf-8", newline="") as fh:
                reader = csv.reader(fh)
                hdr = next(reader, None)
                if hdr and "SeriesCode" in hdr:
                    idx = hdr.index("SeriesCode")
                    for row in reader:
                        if len(row) > idx and row[idx] == sid:
                            return coll
    return "jobs"


def find_series(root: Path, query: str) -> list[dict[str, Any]]:
    q = query.strip().lower()
    terms = [t for t in re.split(r"\s+", q) if t]
    matches: list[dict[str, Any]] = []
    seen: set[tuple[str, str]] = set()

    def _matches(text: str) -> bool:
        low = text.lower()
        return all(t in low for t in terms)

    # 1. Check aliases
    for alias, info in ALIASES.items():
        hay = f"{alias} {info['series_id']} {info['label']} {info['collection']} {info['caveat']}"
        if _matches(hay):
            key = (info["collection"], info["series_id"])
            seen.add(key)
            matches.append(
                {
                    "collection": info["collection"],
                    "series_id": info["series_id"],
                    "alias": alias,
                    "label": info["label"],
                    "date_min": None,
                    "date_max": None,
                    "caveat": info["caveat"],
                }
            )
            for alt_c, alt_id in info.get("alt", []):
                akey = (alt_c, alt_id)
                if akey not in seen:
                    seen.add(akey)
                    matches.append(
                        {
                            "collection": alt_c,
                            "series_id": alt_id,
                            "alias": alias,
                            "label": f"{info['label']} (alternate source)",
                            "date_min": None,
                            "date_max": None,
                            "caveat": info["caveat"],
                        }
                    )

    # 2. Scan series_long.csv collections with config labels
    for coll in ("jobs", "jolts", "eci", "productivity"):
        run = resolve_run(root, coll)
        if not run:
            continue
        labels = _read_config_labels(root, coll)
        sl = run["dir"] / "series_long.csv"
        if not sl.is_file():
            continue
        spans: dict[str, list[Any]] = {}
        with sl.open("r", encoding="utf-8", newline="") as fh:
            for r in csv.DictReader(fh):
                if r.get("value") in ("", "NA", "-"):
                    continue
                sid = r["series_id"]
                dt = r["date"]
                if sid not in spans:
                    spans[sid] = [dt, dt, 1]
                else:
                    if dt < spans[sid][0]:
                        spans[sid][0] = dt
                    if dt > spans[sid][1]:
                        spans[sid][1] = dt
                    spans[sid][2] += 1
        for m in matches:
            if m["collection"] == coll and m["series_id"] in spans:
                m["date_min"], m["date_max"] = spans[m["series_id"]][0], spans[m["series_id"]][1]
        for sid, (mn, mx, cnt) in sorted(spans.items()):
            lab = labels.get(sid, "")
            if (coll, sid) in seen:
                continue
            if _matches(f"{sid} {lab} {coll}"):
                seen.add((coll, sid))
                matches.append(
                    {
                        "collection": coll,
                        "series_id": sid,
                        "alias": "",
                        "label": lab,
                        "date_min": mn,
                        "date_max": mx,
                        "caveat": f"{cnt} obs in {run['id']}",
                    }
                )

    # 3. Fill spans for inflation/cpi/pce/gdp alias matches and scan inflation inputs
    inp = root / "collections" / "inflation" / "inputs"
    z = _newest_file(inp, "fred-*.zip")
    fred_spans: dict[str, tuple[str, str]] = {}
    if z:
        with zipfile.ZipFile(z) as zf:
            for member in ("monthly.csv", "quarterly.csv"):
                if member not in zf.namelist():
                    continue
                with zf.open(member) as raw:
                    rd = csv.DictReader(io.TextIOWrapper(raw, encoding="utf-8"))
                    cols = [c for c in (rd.fieldnames or []) if c != "observation_date"]
                    sp = {c: [None, None] for c in cols}
                    for r in rd:
                        dt = r["observation_date"]
                        for c in cols:
                            if r.get(c) not in ("", "NA"):
                                if sp[c][0] is None:
                                    sp[c][0] = dt
                                sp[c][1] = dt
                    for c, (mn, mx) in sp.items():
                        if mn:
                            fred_spans[c] = (mn, mx)
    for m in matches:
        if m["collection"] == "inflation" and m["series_id"] in fred_spans:
            m["date_min"], m["date_max"] = fred_spans[m["series_id"]]
        elif m["collection"] == "cpi" and m["series_id"] == "CUSR0000SA0":
            m["date_min"] = "1997-01-01"
        elif m["collection"] == "pce":
            m["date_min"] = "1959-01-01"
        elif m["collection"] == "gdp":
            m["date_min"] = "1947-03-01"

    # 4. Scan CPI config items if query mentions CPI / price item
    cpi_run = resolve_run(root, "cpi")
    if cpi_run and (cpi_run["dir"] / "cpi_weighted.csv.gz").is_file() and any(len(t) >= 3 for t in terms):
        seen_cpi: dict[str, tuple[str, str, str]] = {}
        with gzip.open(cpi_run["dir"] / "cpi_weighted.csv.gz", "rt", encoding="utf-8", newline="") as fh:
            for r in csv.DictReader(fh):
                if r.get("area_code") != "0000" or r.get("seasonal") != "S" or r.get("period") == "M13":
                    continue
                sid = r["series_id"]
                iname = r.get("item_name", "")
                if not _matches(f"{sid} {iname}"):
                    continue
                dt = r["date"]
                if sid not in seen_cpi:
                    seen_cpi[sid] = [iname, dt, dt]  # type: ignore[assignment]
                else:
                    if dt < seen_cpi[sid][1]:
                        seen_cpi[sid][1] = dt  # type: ignore[index]
                    if dt > seen_cpi[sid][2]:
                        seen_cpi[sid][2] = dt  # type: ignore[index]
        for sid, (iname, mn, mx) in sorted(seen_cpi.items())[:25]:
            if ("cpi", sid) not in seen:
                seen.add(("cpi", sid))
                matches.append({"collection": "cpi", "series_id": sid, "alias": "", "label": f"CPI-U SA: {iname}", "date_min": mn, "date_max": mx, "caveat": "From cpi_weighted.csv.gz"})

    return matches


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Offline lookup and extraction for Working Questions local data.")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p_inv = sub.add_parser("inventory", help="Show canonical runs, spans, and storage for all collections and Lab pieces.")
    p_inv.add_argument("--json", action="store_true")

    p_find = sub.add_parser("find", help="Search aliases, series IDs, and labels across local data.")
    p_find.add_argument("query")
    p_find.add_argument("--json", action="store_true")

    p_ext = sub.add_parser("extract", help="Extract tidy time-series rows from local canonical runs.")
    p_ext.add_argument("series", nargs="+", help="Series ID(s) or alias(es), e.g. UNRATE UEMPMEAN")
    p_ext.add_argument("--collection", help="Force source collection (otherwise resolved automatically)")
    p_ext.add_argument("--from", dest="date_from", help="Inclusive start date YYYY-MM-DD")
    p_ext.add_argument("--to", dest="date_to", help="Inclusive end date YYYY-MM-DD")
    p_ext.add_argument("--interpolated", action="store_true", help="For CPI, use value_interp instead of published value")
    p_ext.add_argument("--format", choices=("csv", "json"), default="csv")
    p_ext.add_argument("--out", help="Optional output file path (default stdout)")

    args = ap.parse_args(argv)
    root = find_repo_root()

    if args.cmd == "inventory":
        inv = build_inventory(root)
        if args.json:
            print(json.dumps(inv, indent=2))
        else:
            print(f"{'Collection':26s} {'Run/Ref':28s} {'Span':23s} {'Storage'}")
            print("-" * 105)
            for r in inv:
                ref = f"{r['run_id'] or '-'} ({r['reference_month'] or '-'})" if r["kind"] == "collection" else "lab"
                span = f"{r['date_min'] or '?'}..{r['date_max'] or '?'}" if (r["date_min"] or r["date_max"]) else "-"
                print(f"{r['collection']:26s} {ref:28s} {span:23s} {r['storage'] or '-'}")
        return 0

    if args.cmd == "find":
        hits = find_series(root, args.query)
        if args.json:
            print(json.dumps(hits, indent=2))
        else:
            if not hits:
                print(f"No local series matching {args.query!r}")
                return 0
            for h in hits:
                span = f"{h['date_min'] or '?'}..{h['date_max'] or '?'}"
                al = f" [{h['alias']}]" if h["alias"] else ""
                print(f"{h['collection']:13s} {h['series_id']:22s}{al:12s} {span:23s} {h['label']}")
                if h["caveat"]:
                    print(f"{'':14s}note: {h['caveat']}")
        return 0

    if args.cmd == "extract":
        rows = extract_series(
            root,
            args.series,
            collection=args.collection,
            date_from=args.date_from,
            date_to=args.date_to,
            interpolated=args.interpolated,
        )
        if args.format == "json":
            text = json.dumps(rows, indent=2) + "\n"
        else:
            buf = io.StringIO()
            w = csv.DictWriter(buf, fieldnames=["series_id", "alias", "collection", "run_id", "date", "value", "label"], lineterminator="\n")
            w.writeheader()
            w.writerows(rows)
            text = buf.getvalue()
        if args.out:
            Path(args.out).write_text(text, encoding="utf-8")
        else:
            sys.stdout.write(text)
        return 0

    return 1


if __name__ == "__main__":
    if hasattr(signal, "SIGPIPE"):
        signal.signal(signal.SIGPIPE, signal.SIG_DFL)
    try:
        raise SystemExit(main())
    except BrokenPipeError:
        raise SystemExit(0)
