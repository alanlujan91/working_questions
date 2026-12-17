"""Fetch live public interest-rate inputs into a single timestamped ZIP bundle.

Sources:
- FRED (Federal Reserve Board H.15, TIPS, breakevens, Kim-Wright THREEFY10/THREEFYTP10,
  ICE BofA IG/HY OAS, S&P 500, Broad Dollar, FOMC SEP longer-run median, NBER USREC)
- Federal Reserve Board DKW_updates.csv (D'Amico-Kim-Wei 4-way nominal yield decomposition)
- New York Fed ACMTermPremium.xls (ACM daily term premia)
- CBOT 30-day Federal Funds futures via Yahoo Finance (Dec 2026 - Jun 2027 meetings)
"""
import argparse
import json
from datetime import datetime, timezone
from pathlib import Path
from subprocess import CalledProcessError, check_output
from tempfile import TemporaryDirectory
from urllib.parse import urlencode
from zipfile import ZIP_DEFLATED, ZipFile


def fetch(url, *, optional=False, ua=None):
    cmd = ["curl", "--globoff", "-fsSL", "--max-time", "45", "--retry", "2"]
    if ua:
        cmd += ["-A", ua]
    cmd.append(url)
    try:
        return check_output(cmd)
    except CalledProcessError as exc:
        if optional:
            print(f"warning: optional fetch failed ({url}): {exc}")
            return None
        raise


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("directory", type=Path)
    args = parser.parse_args()
    args.directory.mkdir(parents=True, exist_ok=True)

    now = datetime.now(timezone.utc)
    today = now.date().isoformat()
    target = args.directory / f"rates-{now:%Y%m%dT%H%M%SZ}.zip"

    with TemporaryDirectory(dir=args.directory) as tmp:
        stage = Path(tmp) / target.name
        with ZipFile(stage, "w", ZIP_DEFLATED) as zf:
            # 1. Long-history FRED series for curve slope & NBER recessions (1982-present)
            hist_params = urlencode(
                dict(id="DGS10,DGS2,DGS3MO,USREC", cosd="1982-01-01", coed=today),
                safe=",",
            )
            zf.writestr(
                "fred_history.zip",
                fetch("https://fred.stlouisfed.org/graph/fredgraph.csv?" + hist_params),
            )

            # 2a. Core Treasury yields & TIPS/breakevens (2000-present, <=12 series per FRED request)
            yield_ids = ",".join([
                "DGS3MO", "DGS1", "DGS2", "DGS5", "DGS10", "DGS30",
                "DFII5", "DFII10", "T5YIE", "T10YIE", "T5YIFR",
            ])
            zf.writestr(
                "fred_yields.csv",
                fetch("https://fred.stlouisfed.org/graph/fredgraph.csv?" + urlencode(
                    dict(id=yield_ids, cosd="2000-01-01", coed=today), safe=","
                )),
            )

            international = ",".join(f"IRLTLT01{country}M156N" for country in ("US", "GB", "DE", "JP"))
            zf.writestr(
                "oecd-10y.csv",
                fetch("https://fred.stlouisfed.org/graph/fredgraph.csv?" + urlencode(
                    dict(id=international, cosd="2000-01-01", coed=today), safe=","
                )),
            )

            # 2b. Kim-Wright, credit spreads, equities, dollar, and SEP longer-run dot
            macro_ids = ",".join([
                "THREEFY10", "THREEFYTP10", "BAMLC0A0CM", "BAMLH0A0HYM2",
                "SP500", "DTWEXBGS", "FEDTARMDLR",
            ])
            zf.writestr(
                "fred_macro.zip",
                fetch("https://fred.stlouisfed.org/graph/fredgraph.csv?" + urlencode(
                    dict(id=macro_ids, cosd="2000-01-01", coed=today), safe=","
                )),
            )

            # 3. Fed Board DKW 4-way decomposition (optional graceful fallback)
            dkw = fetch(
                "https://www.federalreserve.gov/econres/notes/feds-notes/DKW_updates.csv",
                optional=True,
                ua="Mozilla/5.0",
            )
            if dkw:
                zf.writestr("dkw_updates.csv", dkw)

            # 4. NY Fed ACM daily term premia (optional graceful fallback)
            acm = fetch(
                "https://www.newyorkfed.org/medialibrary/media/research/data_indicators/ACMTermPremium.xls",
                optional=True,
                ua="Mozilla/5.0",
            )
            if acm:
                zf.writestr("ACMTermPremium.xls", acm)

            # 5. CBOT 30-day Fed Funds futures (Dec 2026 - Jun 2027)
            for contract in ["X26", "Z26", "G27", "H27", "K27", "M27"]:
                symbol = f"ZQ{contract}.CBT"
                data = fetch(
                    f"https://query1.finance.yahoo.com/v8/finance/chart/{symbol}?range=6mo&interval=1d",
                    optional=(contract == "M27"),
                    ua="Mozilla/5.0",
                )
                if data:
                    parsed = json.loads(data)
                    assert parsed["chart"]["result"][0]["meta"]["symbol"] == symbol
                    zf.writestr(symbol + ".json", data)

        stage.rename(target)
    print(target)


if __name__ == "__main__":
    main()
