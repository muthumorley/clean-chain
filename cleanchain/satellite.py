"""Fetch Sentinel-2 before/after images from the Copernicus Data Space Ecosystem (openEO) and score change.

Runs on YOUR machine (needs internet + a free Copernicus account). Install:
    pip install -r requirements-satellite.txt

One site:
    python -m cleanchain.satellite --site-id RURAL-01 --lat 52.4954 --lon 16.3355 \
        --before 2026-08-01 2026-08-31 --after 2026-11-01 2026-11-30

Many sites (validation on known dump sites + control sites):
    python -m cleanchain.satellite --csv validation_sites.csv
"""
from __future__ import annotations

import argparse
import csv
import json
import math
import sys
from pathlib import Path

from .change_detect import ChangeResult, change_index

BACKEND = "openeo.dataspace.copernicus.eu"
BANDS = ["B04", "B08", "B11"]            # red, near-infrared, short-wave infrared
BAD_SCL = (0, 1, 3, 8, 9, 10)            # no data, saturated, cloud shadow, cloud (med/high), thin cirrus


def bbox(lat: float, lon: float, size_km: float = 1.0) -> dict:
    """Square box around a point. 1 km box = about 100 x 100 pixels at 10 m."""
    half = size_km / 2
    dlat = half / 110.574
    dlon = half / (111.320 * math.cos(math.radians(lat)))
    return {"west": lon - dlon, "south": lat - dlat, "east": lon + dlon, "north": lat + dlat}


def download_composite(conn, box: dict, start: str, end: str, out: Path, max_cloud: int = 60) -> Path:
    """Cloud-masked median composite of one date window, saved as a small GeoTIFF."""
    cube = conn.load_collection(
        "SENTINEL2_L2A", spatial_extent=box, temporal_extent=[start, end],
        bands=BANDS + ["SCL"], max_cloud_cover=max_cloud)
    scl = cube.band("SCL")
    bad = scl == BAD_SCL[0]
    for code in BAD_SCL[1:]:
        bad = bad | (scl == code)
    cube = cube.mask(bad).filter_bands(BANDS).reduce_dimension(dimension="t", reducer="median")
    cube.download(str(out), format="GTiff")
    return out


def read_stack(path: Path):
    import numpy as np
    import rasterio
    with rasterio.open(path) as src:
        arr = src.read().astype("float64")
        if src.nodata is not None:
            arr[arr == src.nodata] = np.nan
    return arr


def score_site(conn, site_id: str, lat: float, lon: float, before: tuple[str, str], after: tuple[str, str],
               size_km: float, workdir: Path) -> tuple[ChangeResult, dict]:
    workdir.mkdir(parents=True, exist_ok=True)
    box = bbox(lat, lon, size_km)
    b = download_composite(conn, box, *before, workdir / f"{site_id}_before.tif")
    a = download_composite(conn, box, *after, workdir / f"{site_id}_after.tif")
    return change_index(read_stack(b), read_stack(a)), box


def _record(site_id, lat, lon, res: ChangeResult, before, after) -> dict:
    return {"site_id": site_id, "lat": lat, "lon": lon, "change_index": res.change_index,
            "flagged_fraction": res.flagged_fraction, "valid_fraction": res.valid_fraction,
            "note": res.reason, "source": "Sentinel-2", "before": list(before), "after": list(after)}


def _sf_hint(r: dict) -> str:
    if r["change_index"] is None:
        return ""
    return (f"sf data update record --sobject Site__c --where \"Site_Ref__c={r['site_id']}\" "
            f"--values \"Latest_Change_Index__c={r['change_index']} Change_Source__c=Sentinel-2\" "
            f"--target-org cleanchain")


def _shift_year(d: str, years: int = -1) -> str:
    from datetime import date
    y, m, dd = map(int, d.split("-"))
    try:
        return date(y + years, m, dd).isoformat()
    except ValueError:            # 29 Feb
        return date(y + years, m, 28).isoformat()


def season_gap_days(before: tuple[str, str], after: tuple[str, str]) -> int:
    """How many days apart the two windows' midpoints are within the calendar year (0-182)."""
    from datetime import date
    def mid(w):
        a, b = (date.fromisoformat(x) for x in w)
        return (a + (b - a) / 2).timetuple().tm_yday
    d = abs(mid(before) - mid(after))
    return min(d, 365 - d)


def main(argv=None) -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--site-id"); p.add_argument("--lat", type=float); p.add_argument("--lon", type=float)
    p.add_argument("--before", nargs=2, metavar=("START", "END"))
    p.add_argument("--after", nargs=2, metavar=("START", "END"))
    p.add_argument("--csv", help="CSV: site_id,lat,lon,before_start,before_end,after_start,after_end[,expected]")
    p.add_argument("--yoy", action="store_true",
                   help="set the BEFORE window automatically to the AFTER window one year earlier (same season)")
    p.add_argument("--size-km", type=float, default=1.0)
    p.add_argument("--workdir", default="satellite_cache")
    args = p.parse_args(argv)

    if args.csv:
        rows = list(csv.DictReader(open(args.csv)))
    elif args.site_id and args.lat is not None and args.lon is not None and args.after and (args.before or args.yoy):
        if args.yoy and not args.before:
            args.before = [_shift_year(args.after[0]), _shift_year(args.after[1])]
        rows = [{"site_id": args.site_id, "lat": args.lat, "lon": args.lon,
                 "before_start": args.before[0], "before_end": args.before[1],
                 "after_start": args.after[0], "after_end": args.after[1], "expected": ""}]
    else:
        p.error("give --csv, or --site-id --lat --lon --after START END plus --before START END (or --yoy)")

    import openeo   # imported here so the rest of the package works without it
    print("Logging in to Copernicus Data Space (a browser or device-code prompt will appear)...", file=sys.stderr)
    conn = openeo.connect(BACKEND).authenticate_oidc()

    results = []
    for row in rows:
        sid, lat, lon = row["site_id"], float(row["lat"]), float(row["lon"])
        if args.yoy and not (row.get("before_start") or "").strip():
            row["before_start"] = _shift_year(row["after_start"]); row["before_end"] = _shift_year(row["after_end"])
        before = (row["before_start"], row["before_end"]); after = (row["after_start"], row["after_end"])
        gap = season_gap_days(before, after)
        if gap > 45:
            print(f"  WARNING {sid}: windows are in different seasons ({gap} days apart in the year). "
                  "Seasonal crop/vegetation change will look like real change. Use --yoy or the same months.",
                  file=sys.stderr)
        print(f"- {sid}: downloading and comparing...", file=sys.stderr)
        try:
            res, _ = score_site(conn, sid, lat, lon, before, after, args.size_km, Path(args.workdir))
        except Exception as e:      # one failing site must not stop the others
            msg = getattr(e, "message", None) or str(e)
            print(f"  FAILED {sid}: {type(e).__name__}: {msg}", file=sys.stderr)
            results.append({"site_id": sid, "lat": lat, "lon": lon, "change_index": None,
                            "note": f"FAILED: {type(e).__name__}: {str(msg)[:200]}",
                            "before": list(before), "after": list(after),
                            "expected": (row.get("expected") or "").strip()})
            continue
        rec = _record(sid, lat, lon, res, before, after)
        rec["expected"] = (row.get("expected") or "").strip()
        results.append(rec)

    print(json.dumps(results, indent=2))
    print("\nSUMMARY", file=sys.stderr)
    for r in results:
        idx = "n/a" if r["change_index"] is None else f"{r['change_index']:.2f}"
        flag = f"  expected={r['expected']}" if r["expected"] else ""
        print(f"  {r['site_id']:14s} change_index={idx:5s} {r['note']}{flag}", file=sys.stderr)
        hint = _sf_hint(r)
        if hint:
            print(f"      to store in Salesforce:  {hint}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
