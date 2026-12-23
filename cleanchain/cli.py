"""Run:  python -m cleanchain.cli   (add --json for machine-readable output)"""
from __future__ import annotations

import json
import sys

from .scoring import score_shipment
from .simulate import clean_truck, spoofed_truck, truck_4471


def main() -> None:
    reports = [score_shipment(s) for s in (truck_4471(), spoofed_truck(), clean_truck())]
    reports.sort(key=lambda r: r.score, reverse=True)   # the inspector's ranked list

    if "--json" in sys.argv:
        print(json.dumps([r.to_dict() for r in reports], indent=2))
        return

    print("RANKED INSPECTION LIST (simulated data)\n")
    for r in reports:
        print(f"{r.shipment_id}: {r.score:5.1f}/100  [{r.band}]")
        for f in r.findings:
            print(f"   {f.points:5.1f} pts  {f.check:22s} {f.reason}")
        for flag in r.flags:
            print(f"   FLAG: {flag}")
        print()


if __name__ == "__main__":
    main()
