"""Paper-vs-reality rules. Each returns (check, points, reason) or None when its inputs
are missing. Points are added to the score (flat, capped later), so every rule stays
explainable and old shipments without paperwork data score exactly as before."""
from __future__ import annotations

from datetime import datetime, timezone

from .geo import haversine_km
from .models import Paperwork, Shipment
from .route_check import RouteResult

ARRIVAL_KM = 5.0          # a fix this close to the declared plant counts as arrival
TONNE_TOLERANCE = 0.05    # 5% weighing tolerance between paper and plant record


def _naive_utc(d: datetime) -> datetime:
    return d.astimezone(timezone.utc).replace(tzinfo=None) if d.tzinfo else d


def _shipped_at(s: Shipment, p: Paperwork) -> datetime | None:
    d = p.shipped_at or (s.track[0].t if s.track else None)
    return _naive_utc(d) if d else None


def consent_window(s, p, route):
    when = _shipped_at(s, p)
    if when is None or (p.consent_start is None and p.consent_end is None):
        return None
    if p.consent_start and when < _naive_utc(p.consent_start):
        return ("consent_window", 15.0, f"Shipped {when:%Y-%m-%d}, before consent starts")
    if p.consent_end and when > _naive_utc(p.consent_end):
        return ("consent_window", 15.0, f"Shipped {when:%Y-%m-%d}, after consent expired")
    return None


def over_consent(s, p, route):
    if p.consented_tonnes_total is None:
        return None
    total = p.tonnes_already_shipped + s.tonnes
    if total <= p.consented_tonnes_total:
        return None
    over = (total - p.consented_tonnes_total) / p.consented_tonnes_total
    return ("over_consent", min(15.0, 5.0 + over * 50),
            f"Cumulative {total:.0f} t exceeds consented {p.consented_tonnes_total:.0f} t")


def code_vs_permit(s, p, route):
    if not p.waste_code or p.permitted_waste_codes is None:
        return None
    if p.waste_code in p.permitted_waste_codes:
        return None
    return ("code_not_permitted", 20.0,
            f"Waste code {p.waste_code} is not on the receiving plant's permit")


def carrier(s, p, route):
    if p.carrier_registered is False:
        return ("carrier_unregistered", 10.0, "Carrier is not on the public register")
    return None


def receipt_match(s, p, route):
    if p.receipt_confirmed is False:
        return ("receipt_mismatch", 30.0,
                "Plant has no intake record for this load, but paperwork says it was delivered")
    if p.receipt_tonnes is None:
        return None
    gap = (s.tonnes - p.receipt_tonnes) / s.tonnes if s.tonnes else 0.0
    if gap > TONNE_TOLERANCE:
        return ("receipt_mismatch", min(30.0, 10.0 + gap * 60),
                f"Plant recorded {p.receipt_tonnes:.1f} t, paperwork says {s.tonnes:.1f} t "
                f"({gap:.0%} missing)")
    return None


def capacity_overrun(s, p, route):
    cap, used = p.facility_capacity_tonnes_year, p.facility_declared_tonnes_year
    if not cap or used is None or used <= cap:
        return None
    return ("capacity_overrun", min(15.0, 5.0 + (used / cap - 1) * 10),
            f"Plant claims {used:.0f} t/year processed, capacity is {cap:.0f} t/year")


def broker_chain(s, p, route):
    if not p.broker_chain:
        return None
    no_site = sum(1 for has_site in p.broker_chain if not has_site)
    if no_site == 0 and len(p.broker_chain) <= 2:
        return None
    pts = min(10.0, 5.0 * no_site + (2.5 if len(p.broker_chain) > 2 else 0))
    return ("broker_chain", pts,
            f"{len(p.broker_chain)} brokers in the chain, {no_site} with no physical site")


def trip_proof(s, p, route: RouteResult):
    """Paperwork claims delivery, but the tracker never gets near the plant."""
    if not p.delivered_claimed:
        return None
    if not s.track:
        return ("no_arrival", 30.0, "No tracker data at all for a shipment declared delivered")
    nearest = min(haversine_km(pt.pos, s.destination) for pt in s.track)
    if nearest > ARRIVAL_KM:
        return ("no_arrival", 30.0,
                f"Tracker never came within {ARRIVAL_KM:.0f} km of the plant "
                f"(closest {nearest:.0f} km)")
    return None


RULES = [trip_proof, receipt_match, consent_window, over_consent, code_vs_permit,
         carrier, capacity_overrun, broker_chain]


def run_paper_rules(s: Shipment, route: RouteResult):
    if s.paperwork is None:
        return []
    return [r for r in (rule(s, s.paperwork, route) for rule in RULES) if r]
