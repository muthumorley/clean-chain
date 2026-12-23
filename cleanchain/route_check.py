"""Step 1 of the product: verify the route (Galileo-authenticated positions)."""
from __future__ import annotations

from dataclasses import dataclass

from .geo import haversine_km, point_to_polyline_km
from .models import LatLon, RoutePoint, Shipment


@dataclass(frozen=True)
class Stop:
    start: object  # datetime
    end: object    # datetime
    pos: LatLon
    hours: float
    km_from_declared_route: float
    planned: bool


@dataclass(frozen=True)
class RouteResult:
    stops: list[Stop]
    max_deviation_km: float
    unauthenticated_share: float   # share of fixes NOT authenticated -> possible spoofing
    longest_unplanned_stop_h: float
    unplanned_stop: Stop | None


def detect_stops(track: list[RoutePoint], min_minutes: float = 30.0,
                 radius_km: float = 0.5) -> list[tuple[int, int]]:
    """Return (start_idx, end_idx) ranges where the vehicle stayed within radius_km
    of the first fix for at least min_minutes."""
    out: list[tuple[int, int]] = []
    i = 0
    n = len(track)
    while i < n:
        j = i
        while j + 1 < n and haversine_km(track[i].pos, track[j + 1].pos) <= radius_km:
            j += 1
        minutes = (track[j].t - track[i].t).total_seconds() / 60
        if j > i and minutes >= min_minutes:
            out.append((i, j))
            i = j + 1
        else:
            i += 1
    return out


def check_route(s: Shipment, planned_radius_km: float = 2.0,
                min_stop_minutes: float = 30.0) -> RouteResult:
    if not s.track:
        return RouteResult([], 0.0, 1.0, 0.0, None)

    max_dev = max(point_to_polyline_km(p.pos, s.declared_route) for p in s.track)
    unauth = sum(1 for p in s.track if not p.authenticated) / len(s.track)

    stops: list[Stop] = []
    for i, j in detect_stops(s.track, min_minutes=min_stop_minutes):
        pos = s.track[i].pos
        hours = (s.track[j].t - s.track[i].t).total_seconds() / 3600
        # a stop is "planned" if it is at the origin or the declared destination
        planned = (haversine_km(pos, s.origin) <= planned_radius_km
                   or haversine_km(pos, s.destination) <= planned_radius_km)
        stops.append(Stop(s.track[i].t, s.track[j].t, pos, hours,
                          point_to_polyline_km(pos, s.declared_route), planned))

    unplanned = [x for x in stops if not x.planned]
    worst = max(unplanned, key=lambda x: x.hours, default=None)
    return RouteResult(stops, max_dev, unauth, worst.hours if worst else 0.0, worst)
