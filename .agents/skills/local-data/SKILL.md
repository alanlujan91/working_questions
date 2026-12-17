---
name: local-data
description: Query, inspect, and analyze economic time series already saved locally in Working Questions before hitting FRED, BLS, or BEA. Use whenever Mike asks an empirical question, wants a quick cross-series comparison (e.g., unemployment rate vs. unemployment duration), or asks what data is currently on disk.
---

# Local Data Analysis (`local-data`)

Check what is already stored on disk **before** writing any script that downloads from FRED, BLS, or BEA. Almost all core US macro releases already live in immutable, SHA-256-verified runs under `collections/<name>/data/runs/` and `collections/inflation/inputs/`.

Identical copies of this skill live in `.agents/skills/local-data/SKILL.md` and `.claude/skills/local-data/SKILL.md`; edit both together.

## Quick CLI & R Entry Points

### 1. Discover what is on disk (Python CLI, offline)
```sh
python3 scripts/local_data.py inventory
python3 scripts/local_data.py find "unemployment duration"
python3 scripts/local_data.py find UNRATE
```

### 2. Extract tidy CSV/JSON (Python CLI, offline)
```sh
python3 scripts/local_data.py extract UNRATE UEMPMEAN --from 1967-01-01
python3 scripts/local_data.py extract CPIAUCSL --collection inflation --from 1960-01-01
```

### 3. Load directly into R (`tidyverse` tibble)
```r
source("collections/_shared/R/local_data.R")
inv <- local_inventory()
hits <- find_local_series("unemployment")
df <- load_local_series(c("UNRATE", "UEMPMEAN"), from = "1967-01-01")
```

## Canonical Run Resolution & Empirical Caveats

`scripts/local_data.py` mirrors `collections/_shared/R/upstream.R`: it prefers `collections/<c>/work/latest.txt`, and otherwise selects the newest `status == "complete"` **non-rehearsal** run under `collections/<c>/data/runs/` (skipping `.staging-*` and rehearsal pulls).

Always check these collection-specific rules before computing or plotting:

| Collection | Storage & Typical Span | Key Caveats |
|---|---|---|
| `jobs` | `series_long.csv` (**1948–present** for all active series after uniform refresh; duration from 1967/1948) | CPS missing `2025-10-01` (lapse in appropriations); CPS gross flows (`LNS17*`, `LNS18*`) also missing `2025-11-01`. `LNS14000000` is 1-decimal published; `LNS13000000 / LNS11000000` is unrounded. |
| `cpi` | `cpi_weighted.csv.gz` (**1997–present**, ~7,936 series) + `wages.csv` (`CES0500000008` 1964+, `CES0500000003` 2006+) | Published `value` is `NA` on `2025-10-01` (`--interpolated` reads `value_interp`). Weights (`weight`) & `effect_1m` start `2012-03-01`. For pre-1997 headline/core CPI, use `inflation` (`CPIAUCSL` 1947+, `CPILFESL` 1957+). |
| `pce` | `pce_tables.csv.gz` (**1959–present**, BEA Tables `U20404`, `U20405`, `T20806`) | Series codes like `DPCCRG` (core PCE) and `DPCERG` (headline PCE) are monthly SA. |
| `gdp` | `gdp_tables.csv.gz` (**1947–present**, BEA Tables `T10401`, `T10106`, `T10403`, `T10102`) | **Quarterly**, dated by quarter-end month (`Mar`, `Jun`, `Sep`, `Dec`). Check `estimate` (`advance`, `second`, `third`) in manifest. |
| `jolts` | `series_long.csv` (**2000-12–present**, 39 series) | Total nonfarm & 11 industries + `LNS14000000`/`LNS13000000`. |
| `eci` | `series_long.csv` (NAICS **1999–present**) + `support/eci_long.csv` (frozen SIC **1980–2005**) | **Quarterly**, dated by quarter-end month (`Mar`, `Jun`, `Sep`, `Dec`). |
| `productivity` | `series_long.csv` (**1947–present**, 17 series) | **Quarterly**, dated by quarter-end month (`Mar`, `Jun`, `Sep`, `Dec`). |
| `immigration` | `employment.csv`, `aux.csv`, `aggregates.csv` (**2000–present**) | Filtered CES industry flat-file tables (raw multi-GB CES download is not kept). |
| `inflation` | `inputs/fred-*.zip` (**1947–present**: `UNRATE`, `FEDFUNDS`, `CPIAUCSL`, `CPILFESL`, `PCEPI`, `PCEPILFE`, `PCETRIM12M159SFRBDAL`, `NROU`, `OPHNFB`) + regional Fed CSVs | Use `inflation` when you need FRED macro series back to 1947/1954/1968 (`STICKCPIM159SFRBATL`, `GDPDEF`). |
| `affordability` | `indices.csv` (**1951/1978–present**) + `support/{electricity,median_home_price,aca_benchmark_premium}.csv` | Michigan Survey + FRED cost drivers + KFF ACA. |
| `rates` | `work/downloads/rates-*.zip` or latest build CSVs (**1982–present** slope; yields/spreads 2000+/2018+) | Daily business-day series (`DGS10`, `DGS2`, `DGS3MO`, `DFII10`, `be10`, `s102`, `s103m`). |
| `ipums` | Pre-aggregated CSVs in `data/runs/` (**1989–present** age gap; **2015–2019+** others) | Raw IPUMS CPS microdata extracts are **not** stored in this repo; only collapsed aggregate tables are kept here. |
| `content/lab/*` | JSON/CSV artifacts for the 7 Lab tools | Check `local_inventory()` for available files. |

## When to Fetch Externally

Only hit FRED or BLS externally if:
1. `find_local_series()` / `scripts/local_data.py find` confirms the series is not present in any local collection, **or**
2. You need an older pre-window history that isn't stored locally (e.g., pre-1997 detailed CPI sub-indexes, or custom IPUMS microdata cross-tabs), and state explicitly in your response why an external pull was required.

## Verification & Hygiene

- Never read or print `~/.Renviron` or API keys.
- Never write analysis outputs inside `collections/*/data/runs/` or `public/`; put scratch analysis scripts in a gitignored `scratch/` folder or `/tmp` (only if explicitly asked) and follow Mike's R & `anti-design-slop` / `anti-slop` standards for any standalone HTML/charts.
- For disk maintenance (pruning old rehearsal runs or stale `work/builds/`), always start with `python3 scripts/cleanup.py` (dry-run by default).
