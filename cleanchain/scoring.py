"""Explainable rule-based risk score (0-100).

Rules first, ML later: an inspector must be able to see WHY a site scored high.
Every component returns a value in [0, 1] plus a human-readable reason.
"""
from __future__ import annotations

from dataclasses import dataclass, field

from .geo import haversine_km
from .models import Shipment, SiteChange
from .paper_rules import run_paper_rules
from .route_check import RouteResult, check_route

# weights sum to 1.0
WEIGHTS = {
    "unplanned_stop": 0.25,
    "route_deviation": 0.15,
    "destination_no_change": 0.30,
    "unlisted_site_change": 0.30,
}
PAPERWORK_PENALTY = 10.0       # flat points if paperwork is NOT valid
SPOOF_PENALTY = 15.0           # flat points if many fixes are not authenticated

# calibration constants (to be tuned on real labelled sites in Step 3)
FULL_STOP_HOURS = 3.0          # a 3 h unplanned stop = full score for this rule
FULL_DEVIATION_KM = 25.0
EXPECTED_DEST_CHANGE = 0.30    # change index expected at a plant after delivery
FULL_UNLISTED_CHANGE = 0.50
SITE_LINK_KM = 2.0             # satellite site must be this close to the stop
SPOOF_SHARE = 0.20


@dataclass
class Finding:
    check: str
    value: float          # 0..1
    weight: float
    reason: str

    @property
    def points(self) -> float:
        return self.value * self.weight * 100


@dataclass
class PaperFinding:
    check: str
    points: float
    reason: str


@dataclass
class RiskReport:
    shipment_id: str
    score: float
    band: str
    findings: list[Finding] = field(default_factory=list)
    flags: list[str] = field(default_factory=list)
    route: RouteResult | None = None
    paper_findings: list[PaperFinding] = field(default_factory=list)

    def to_dict(self) -> dict:
        return {
            "shipment_id": self.shipment_id,
            "score": round(self.score, 1),
            "band": self.band,
            "findings": [
                {"check": f.check, "value": round(f.value, 2), "weight": f.weight,
                 "points": round(f.points, 1), "reason": f.reason}
                for f in self.findings
            ],
            "flags": self.flags,
            "paper_findings": [
                {"check": f.check, "points": round(f.points, 1), "reason": f.reason}
                for f in self.paper_findings
            ],
        }


def _clamp(x: float) -> float:
    return max(0.0, min(1.0, x))


def _band(score: float) -> str:
    return "High" if score >= 70 else "Medium" if score >= 40 else "Low"


def _site(s: Shipment, site_id: str) -> SiteChange | None:
    return next((c for c in s.site_changes if c.site_id == site_id), None)


def score_shipment(s: Shipment) -> RiskReport:
    route = check_route(s)
    findings: list[Finding] = []
    flags: list[str] = []

    # 1. unplanned stop
    v = _clamp(route.longest_unplanned_stop_h / FULL_STOP_HOURS)
    if route.unplanned_stop:
        st = route.unplanned_stop
        reason = (f"Unplanned stop of {st.hours:.1f} h, {st.km_from_declared_route:.1f} km "
                  f"from the declared route")
    else:
        reason = "No unplanned stops"
    findings.append(Finding("unplanned_stop", v, WEIGHTS["unplanned_stop"], reason))

    # 2. route deviation
    v = _clamp(route.max_deviation_km / FULL_DEVIATION_KM)
    findings.append(Finding("route_deviation", v, WEIGHTS["route_deviation"],
                            f"Max distance from declared route: {route.max_deviation_km:.1f} km"))

    # 3. declared destination shows no change after delivery
    dest = _site(s, s.destination_site_id)
    if dest is None:
        v, reason = 0.5, "No satellite result for the declared destination (unknown)"
        flags.append("destination satellite result missing")
    else:
        v = _clamp(1 - dest.change_index / EXPECTED_DEST_CHANGE)
        reason = (f"Declared destination change index {dest.change_index:.2f} "
                  f"(expected >= {EXPECTED_DEST_CHANGE:.2f} after a delivery)")
    findings.append(Finding("destination_no_change", v, WEIGHTS["destination_no_change"], reason))

    # 4. unlisted site near the unplanned stop shows new activity
    v, reason = 0.0, "No unlisted site linked to a stop"
    if route.unplanned_stop:
        linked = [c for c in s.site_changes
                  if c.site_id != s.destination_site_id
                  and haversine_km(c.pos, route.unplanned_stop.pos) <= SITE_LINK_KM]
        if linked:
            best = max(linked, key=lambda c: c.change_index)
            v = _clamp(best.change_index / FULL_UNLISTED_CHANGE)
            reason = (f"Unlisted site {best.site_id} next to the stop has change index "
                      f"{best.change_index:.2f} (new pile / track)")
    findings.append(Finding("unlisted_site_change", v, WEIGHTS["unlisted_site_change"], reason))

    score = sum(f.points for f in findings)

    if not s.paperwork_valid:
        score += PAPERWORK_PENALTY
        flags.append("paperwork not valid")
    if route.unauthenticated_share >= SPOOF_SHARE:
        score += SPOOF_PENALTY
        flags.append(f"{route.unauthenticated_share:.0%} of position fixes not authenticated "
                     f"(possible spoofing)")

    paper = [PaperFinding(c, pts, why) for c, pts, why in run_paper_rules(s, route)]
    score += sum(f.points for f in paper)
    flags.extend(f"paperwork: {f.check}" for f in paper)

    score = min(100.0, score)
    return RiskReport(s.shipment_id, score, _band(score), findings, flags, route, paper)
