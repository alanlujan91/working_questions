"""Build the labor-market wages-vs-CPI toggle chart offline from immutable jobs, CPI, and ECI vintages."""
import csv
import fcntl
import gzip
import hashlib
import json
import math
import secrets
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]
BASE = ROOT / "collections/labormarket"
CHART_ID = "labormarket-wages-vs-cpi"
QUESTION_SLUG = "labor-market"


def read_json(path):
    return json.loads(path.read_text())


def write_json(path, obj):
    path.write_text(json.dumps(obj, indent=2, allow_nan=False) + "\n")


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def source(name, filename, allow_stale=False):
    candidates = []
    allowed = ("complete", "stale") if allow_stale else ("complete",)
    for path in (ROOT / "collections" / name / "data/runs").glob("run-*/manifest.json"):
        manifest = read_json(path)
        if manifest["status"] in allowed and not manifest.get("rehearsal"):
            ts = manifest.get("retrieved_utc") or manifest.get("finished_at") or ""
            candidates.append((manifest["reference_month"], ts, path.parent))
    if not candidates:
        raise ValueError(f"No complete {name} vintage")
    ref, retrieved, folder = max(candidates)
    expected = dict(line.split(maxsplit=1)[::-1] for line in (folder / "SHA256SUMS").read_text().splitlines())
    path = folder / filename
    if digest(path) != expected[filename]:
        raise ValueError(f"Input checksum mismatch: {path}")
    return path, dict(run_id=folder.name, reference_month=ref, retrieved_utc=retrieved,
                      file=filename, sha256=expected[filename])


def ym_index(date_str):
    return int(date_str[:4]) * 12 + int(date_str[5:7]) - 1


def index_to_date(idx):
    year, month0 = divmod(idx, 12)
    return f"{year:04d}-{month0 + 1:02d}-01"


def load_monthly_series(path, series_id, gzipped=False):
    out = {}
    opener = (lambda p: gzip.open(p, "rt")) if gzipped else (lambda p: p.open())
    with opener(path) as stream:
        for row in csv.DictReader(stream):
            if row.get("series_id") != series_id:
                continue
            raw = (row.get("value") or "").strip()
            if not raw or raw == "NA":
                continue
            val = float(raw.replace(",", ""))
            if not math.isfinite(val):
                raise ValueError(f"Non-finite value for {series_id} at {row['date']}")
            idx = ym_index(row["date"])
            if idx in out:
                raise ValueError(f"Duplicate observation for {series_id} at {row['date']}")
            out[idx] = val
    return out


def interpolate_cpi_oct_2025(cpi):
    """October 2025 CPI was not collected (lapse in appropriations); use geometric mean of adjacent months."""
    oct25 = ym_index("2025-10-01")
    if oct25 not in cpi:
        sep25, nov25 = oct25 - 1, oct25 + 1
        if sep25 in cpi and nov25 in cpi:
            cpi[oct25] = math.sqrt(cpi[sep25] * cpi[nov25])


def build():
    inputs = {}
    jobs_path, inputs["jobs"] = source("jobs", "series_long.csv")
    cpi_path, inputs["cpi"] = source("cpi", "cpi_weighted.csv.gz", allow_stale=True)
    eci_path, inputs["eci"] = source("eci", "series_long.csv")

    ahe_lvl = load_monthly_series(jobs_path, "CES0500000003")
    cpi_lvl = load_monthly_series(cpi_path, "CUSR0000SA0", gzipped=True)
    if ym_index(inputs["cpi"]["reference_month"] + "-01") not in cpi_lvl:
        raise ValueError(f"CUSR0000SA0 missing for CPI reference month {inputs['cpi']['reference_month']}")
    interpolate_cpi_oct_2025(cpi_lvl)
    eci_lvl = load_monthly_series(eci_path, "CIS2020000000000I")

    # Monthly YoY: AHE and headline CPI from Jan 2020 onward.
    ahe_start = ym_index("2020-01-01")
    ahe_yoy = {}
    for idx, val in ahe_lvl.items():
        if idx >= ahe_start and (idx - 12) in ahe_lvl:
            ahe_yoy[idx] = round(100.0 * (val / ahe_lvl[idx - 12] - 1.0), 4)

    cpi_m_yoy = {}
    for idx, val in cpi_lvl.items():
        if idx >= ahe_start and (idx - 12) in cpi_lvl:
            cpi_m_yoy[idx] = round(100.0 * (val / cpi_lvl[idx - 12] - 1.0), 4)

    # Quarterly YoY: ECI private wages index (4-quarter change) and CPI-U at quarter-end months.
    eci_yoy = {}
    cpi_q_yoy = {}
    for idx, val in sorted(eci_lvl.items()):
        if (idx - 12) not in eci_lvl:
            continue
        if idx not in cpi_lvl or (idx - 12) not in cpi_lvl:
            raise ValueError(f"CPI-U missing at ECI quarter-end {index_to_date(idx)}")
        eci_yoy[idx] = round(100.0 * (val / eci_lvl[idx - 12] - 1.0), 4)
        cpi_q_yoy[idx] = round(100.0 * (cpi_lvl[idx] / cpi_lvl[idx - 12] - 1.0), 4)

    all_dates = sorted(set(ahe_yoy) | set(cpi_m_yoy) | set(eci_yoy) | set(cpi_q_yoy))
    rows = []
    for idx in all_dates:
        row = {"date": index_to_date(idx)}
        if idx in ahe_yoy:
            row["ahe"] = ahe_yoy[idx]
        if idx in cpi_m_yoy:
            row["cpi_m"] = cpi_m_yoy[idx]
        if idx in eci_yoy:
            row["eci"] = eci_yoy[idx]
        if idx in cpi_q_yoy:
            row["cpi_q"] = cpi_q_yoy[idx]
        rows.append(row)

    latest_ahe_idx = max(ahe_yoy)
    latest_cpi_idx = max(cpi_m_yoy)
    latest_eci_idx = max(eci_yoy)
    ref_month = index_to_date(max(latest_ahe_idx, latest_cpi_idx))[:7]

    ahe_series = [
        {"key": "ahe", "label": "Average hourly earnings, private", "color": "#0f5c66"},
        {"key": "cpi_m", "label": "CPI-U, headline", "color": "#d55e00"},
    ]
    eci_series = [
        {"key": "eci", "label": "ECI, private wages", "color": "#0f5c66"},
        {"key": "cpi_q", "label": "CPI-U, headline", "color": "#d55e00"},
    ]

    ahe_windows = [
        {"id": "2024", "label": "Since Jan 2024", "start": "2024-01-01"},
        {"id": "2022", "label": "Since Jan 2022", "start": "2022-01-01"},
        {"id": "max", "label": "Max (2020)", "start": None},
    ]
    eci_windows = [
        {"id": "2020", "label": "Since 2020", "start": "2020-01-01"},
        {"id": "40q", "label": "10 Years", "months": 120},
        {"id": "max", "label": "Max (2002 Q1)", "start": None},
    ]

    spec = {
        "schema": 1,
        "id": CHART_ID,
        "type": "line",
        "title": "Private wages and headline CPI, year over year",
        "subtitle": "Monthly percent change from a year earlier. Average hourly earnings and headline CPI-U. Shading shows which series is rising faster.",
        "caption": "BLS, CES, ECI, and CPI-U, seasonally adjusted. October 2025 CPI interpolated. Mike Konczal.",
        "series": ahe_series,
        "difference_fill": {"opacity": 0.14},
        "y": {"suffix": "%", "decimals": 1},
        "show_latest": True,
        "windows": ahe_windows,
        "default_window": "max",
        "views": [
            {
                "label": "Average hourly earnings",
                "subtitle": "Monthly percent change from a year earlier. Average hourly earnings and headline CPI-U. Shading shows which series is rising faster.",
                "series": ahe_series,
                "windows": ahe_windows,
                "default_window": "max",
            },
            {
                "label": "ECI private wages",
                "subtitle": "Quarterly percent change from a year earlier. ECI private wages and headline CPI-U. Shading shows which series is rising faster.",
                "series": eci_series,
                "windows": eci_windows,
                "default_window": "max",
            },
        ],
        "data": rows,
    }

    summary = {
        "latest_ahe_month": index_to_date(latest_ahe_idx)[:7],
        "latest_ahe_yoy_pct": ahe_yoy[latest_ahe_idx],
        "latest_cpi_month": index_to_date(latest_cpi_idx)[:7],
        "latest_cpi_yoy_pct": cpi_m_yoy[latest_cpi_idx],
        "ahe_at_latest_cpi_pct": ahe_yoy.get(latest_cpi_idx),
        "latest_eci_month": index_to_date(latest_eci_idx)[:7],
        "latest_eci_yoy_pct": eci_yoy[latest_eci_idx],
        "cpi_at_latest_eci_pct": cpi_q_yoy[latest_eci_idx],
    }

    builds = BASE / "work/builds"
    builds.mkdir(parents=True, exist_ok=True)
    previous = sorted(builds.glob("build-*/charts/" + CHART_ID + "/spec.json"))
    if previous and read_json(previous[-1]) == spec:
        print("Labor-market wages-vs-CPI observations unchanged.")
        return True

    stamp = datetime.now(timezone.utc)
    suffix = stamp.strftime("%Y%m%dT%H%M%SZ-") + secrets.token_hex(2)
    run_id, build_id = "run-" + suffix, "build-" + suffix
    run_dir = BASE / "data/runs" / run_id
    run_dir.mkdir(parents=True)
    meta = {
        "run_id": run_id,
        "reference_month": ref_month,
        "retrieved_utc": max(v["retrieved_utc"] for v in inputs.values()),
        "inputs": inputs,
    }
    write_json(run_dir / "manifest.json", dict(meta, status="complete"))

    csv_fields = ["date", "ahe", "cpi_m", "eci", "cpi_q"]
    with TemporaryDirectory(dir=builds) as tmp:
        stage = Path(tmp) / build_id
        chart = stage / "charts" / CHART_ID
        chart.mkdir(parents=True)
        write_json(chart / "spec.json", spec)
        write_json(
            chart / "metadata.json",
            dict(
                meta,
                id=CHART_ID,
                series=["CES0500000003", "CIS2020000000000I", "CUSR0000SA0"],
                summary=summary,
            ),
        )
        with (chart / "data.csv").open("w", newline="") as stream:
            writer = csv.DictWriter(stream, fieldnames=csv_fields)
            writer.writeheader()
            for r in rows:
                writer.writerow({k: r.get(k, "") for k in csv_fields})
        write_json(
            stage / "manifest.json",
            dict(
                meta,
                build_id=build_id,
                run_status="complete",
                built_at=stamp.strftime("%Y-%m-%dT%H:%M:%SZ"),
                results={CHART_ID: {"status": "built", "summary": summary}},
            ),
        )
        files = sorted(p for p in stage.rglob("*") if p.is_file())
        (stage / "SHA256SUMS").write_text("".join(f"{digest(p)} {p.relative_to(stage)}\n" for p in files))
        stage.rename(builds / build_id)

    print(f"{build_id}: AHE through {summary['latest_ahe_month']} ({summary['latest_ahe_yoy_pct']:.2f}%), "
          f"CPI through {summary['latest_cpi_month']} ({summary['latest_cpi_yoy_pct']:.2f}%), "
          f"ECI through {summary['latest_eci_month']} ({summary['latest_eci_yoy_pct']:.2f}%)")
    return True


if __name__ == "__main__":
    (BASE / "work").mkdir(parents=True, exist_ok=True)
    with (BASE / "work/build.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if build() and "--refresh" in sys.argv:
            subprocess.run([sys.executable, "-m", "editor", "questions", "refresh", QUESTION_SLUG], cwd=ROOT, check=True)
