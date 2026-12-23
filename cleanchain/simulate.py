"""All data here is SIMULATED. Real Sentinel results arrive in Step 3."""
from __future__ import annotations

from datetime import datetime, timedelta

from .geo import haversine_km, interpolate
from .models import LatLon, Paperwork, RoutePoint, Shipment, SiteChange

DUBLIN = LatLon(53.3498, -6.2603)
ROTTERDAM = LatLon(51.9500, 4.1400)
BERLIN = LatLon(52.5200, 13.4050)
PLANT = LatLon(52.4064, 16.9252)   # licensed plant, western Poland

DECLARED = [DUBLIN, ROTTERDAM, BERLIN, PLANT]


def build_track(stops: list[tuple[LatLon, float]], start: datetime,
                speed_kmh: float = 70.0, step_min: int = 15) -> list[RoutePoint]:
    """stops = [(position, dwell_hours), ...]. Drives straight legs, dwells at each stop."""
    track: list[RoutePoint] = []
    t = start
    step = timedelta(minutes=step_min)
    km_per_step = speed_kmh * step_min / 60
    for idx, (pos, dwell_h) in enumerate(stops):
        if idx > 0:
            prev = stops[idx - 1][0]
            leg = haversine_km(prev, pos)
            n = max(1, int(leg / km_per_step))
            for k in range(1, n + 1):
                t += step
                track.append(RoutePoint(t, interpolate(prev, pos, k / n)))
        else:
            track.append(RoutePoint(t, pos))
        dwell_steps = int(dwell_h * 60 / step_min)
        for _ in range(dwell_steps):
            t += step
            track.append(RoutePoint(t, pos))
    return track


def _point_before(a: LatLon, b: LatLon, km_before_b: float) -> LatLon:
    return interpolate(a, b, 1 - km_before_b / haversine_km(a, b))


def truck_4471() -> Shipment:
    """The deck's example: 20 t plastic, Dublin -> licensed plant in Poland.
    Stops 3 h 40 m at an unlisted rural site 40 km before the plant."""
    p40 = _point_before(BERLIN, PLANT, 40)
    rural_site = LatLon(p40.lat + 0.07, p40.lon)          # ~8 km off the route
    track = build_track([
        (DUBLIN, 0.0), (ROTTERDAM, 0.0), (BERLIN, 0.0),
        (p40, 0.0), (rural_site, 3 + 40 / 60), (p40, 0.0), (PLANT, 1.0),
    ], start=datetime(2026, 12, 1, 6, 0))
    return Shipment(
        shipment_id="TRUCK-4471", waste_type="plastic", tonnes=20.0,
        origin=DUBLIN, destination=PLANT, declared_route=DECLARED,
        paperwork_valid=True, track=track,
        site_changes=[
            SiteChange("DEST", PLANT, 0.02),            # licensed plant: no change
            SiteChange("RURAL-01", rural_site, 0.78),   # new pile + access track
        ],
    )


def clean_truck() -> Shipment:
    """Honest shipment: follows the route, unloads at the plant, plant shows change."""
    track = build_track([
        (DUBLIN, 0.0), (ROTTERDAM, 0.0), (BERLIN, 0.0), (PLANT, 1.5),
    ], start=datetime(2026, 12, 1, 6, 0))
    return Shipment(
        shipment_id="TRUCK-2208", waste_type="plastic", tonnes=18.0,
        origin=DUBLIN, destination=PLANT, declared_route=DECLARED,
        paperwork_valid=True, track=track,
        site_changes=[SiteChange("DEST", PLANT, 0.55)],
    )


def spoofed_truck() -> Shipment:
    """Position log has many unauthenticated fixes, as if replayed or faked."""
    s = clean_truck()
    s.shipment_id = "TRUCK-9003"
    s.track = [RoutePoint(p.t, p.pos, authenticated=(i % 3 != 0)) for i, p in enumerate(s.track)]
    s.paperwork_valid = False
    s.site_changes = [SiteChange("DEST", PLANT, 0.03)]
    return s


KATOWICE = LatLon(50.2649, 19.0238)
LEIPZIG_PLANT = LatLon(51.3397, 12.3731)     # "recovery plant" named on the certificate
LEIPZIG_ROUTE = [KATOWICE, LatLon(51.1079, 17.0385), LatLon(51.05, 13.74), LEIPZIG_PLANT]


def poland_germany_paper_trip() -> Shipment:
    """Modelled on the Dec 2026 Europol case: certificates say the load went from Poland to
    a German plant, but the truck never left Poland and the plant has no intake record."""
    dump = LatLon(50.40, 19.35)                       # remote site ~35 km from the origin
    track = build_track([(KATOWICE, 0.0), (dump, 5.0), (KATOWICE, 0.5)],
                        start=datetime(2026, 12, 3, 7, 0))
    return Shipment(
        shipment_id="TRUCK-PL-0001", waste_type="electronic waste", tonnes=22.0,
        origin=KATOWICE, destination=LEIPZIG_PLANT, declared_route=LEIPZIG_ROUTE,
        paperwork_valid=True, track=track,
        site_changes=[SiteChange("DEST", LEIPZIG_PLANT, 0.02),
                      SiteChange("REMOTE-01", dump, 0.70)],
        paperwork=Paperwork(
            consent_start=datetime(2026, 6, 1), consent_end=datetime(2026, 11, 30),
            consented_tonnes_total=100.0, tonnes_already_shipped=95.0,
            waste_code="20 01 35*", permitted_waste_codes=["15 01 02", "19 12 04"],
            carrier_registered=True, delivered_claimed=True,
            receipt_confirmed=False, broker_chain=[True, False, False],
            facility_capacity_tonnes_year=5000.0, facility_declared_tonnes_year=20000.0))


def clean_paperwork_truck() -> Shipment:
    s = clean_truck()
    s.shipment_id = "TRUCK-2209"
    s.paperwork = Paperwork(
        consent_start=datetime(2026, 6, 1), consent_end=datetime(2027, 5, 31),
        consented_tonnes_total=500.0, tonnes_already_shipped=100.0,
        waste_code="15 01 02", permitted_waste_codes=["15 01 02", "19 12 04"],
        carrier_registered=True, delivered_claimed=True, receipt_confirmed=True,
        receipt_tonnes=17.9, broker_chain=[True],
        facility_capacity_tonnes_year=5000.0, facility_declared_tonnes_year=3200.0)
    return s
