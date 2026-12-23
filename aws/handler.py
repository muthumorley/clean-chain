"""AWS Lambda entry point for Clean Chain scoring.

Input  (event): either {"demo": "truck_4471" | "clean_truck" | "spoofed_truck"}
                or a shipment as JSON (see README_AWS.md).
Output: the explainable risk report, plus a SHA-256 of the report.
If the env var EVIDENCE_BUCKET is set, the report is also saved to that S3 bucket.
"""
from __future__ import annotations

import hashlib
import json
import os
from datetime import datetime, timezone

from cleanchain.models import LatLon, Paperwork, RoutePoint, Shipment, SiteChange
from cleanchain.scoring import score_shipment
from cleanchain import simulate

DEMOS = {
    "truck_4471": simulate.truck_4471,
    "clean_truck": simulate.clean_truck,
    "spoofed_truck": simulate.spoofed_truck,
    "poland_germany": simulate.poland_germany_paper_trip,
    "clean_paperwork": simulate.clean_paperwork_truck,
}


def _dt(v):
    return datetime.fromisoformat(v) if v else None


def paperwork_from_json(d: dict | None) -> Paperwork | None:
    if not d:
        return None
    d = dict(d)
    for k in ("shipped_at", "consent_start", "consent_end"):
        d[k] = _dt(d.get(k))
    return Paperwork(**d)


def _ll(d: dict) -> LatLon:
    return LatLon(float(d["lat"]), float(d["lon"]))


def shipment_from_json(d: dict) -> Shipment:
    track = [
        RoutePoint(datetime.fromisoformat(p["t"]), _ll(p), bool(p.get("authenticated", True)))
        for p in d.get("track", [])
    ]
    changes = [
        SiteChange(c["site_id"], _ll(c), float(c["change_index"]), c.get("source", "Sentinel-2"))
        for c in d.get("site_changes", [])
    ]
    return Shipment(
        shipment_id=d["shipment_id"], waste_type=d.get("waste_type", "unknown"),
        tonnes=float(d.get("tonnes", 0)), origin=_ll(d["origin"]),
        destination=_ll(d["destination"]),
        declared_route=[_ll(p) for p in d["declared_route"]],
        paperwork_valid=bool(d.get("paperwork_valid", True)),
        track=track, site_changes=changes,
        destination_site_id=d.get("destination_site_id", "DEST"),
        paperwork=paperwork_from_json(d.get("paperwork")),
    )


def handler(event, context=None):
    if isinstance(event, dict) and "body" in event and isinstance(event["body"], str):
        event = json.loads(event["body"])          # API Gateway / function URL
    if "demo" in event:
        shipment = DEMOS[event["demo"]]()
    else:
        shipment = shipment_from_json(event)

    report = score_shipment(shipment).to_dict()
    body = json.dumps(report, sort_keys=True)
    report["sha256"] = hashlib.sha256(body.encode()).hexdigest()
    report["scored_at"] = datetime.now(timezone.utc).isoformat()

    bucket = os.environ.get("EVIDENCE_BUCKET")
    if bucket:
        import boto3                                # available in the Lambda runtime
        key = f"evidence/{report['shipment_id']}/{report['scored_at']}.json"
        boto3.client("s3").put_object(
            Bucket=bucket, Key=key, Body=json.dumps(report, indent=2).encode(),
            ContentType="application/json")
        report["evidence_key"] = key
    return {"statusCode": 200, "body": json.dumps(report)}
