from __future__ import annotations

import math

from .models import LatLon

EARTH_KM = 6371.0088


def haversine_km(a: LatLon, b: LatLon) -> float:
    p1, p2 = math.radians(a.lat), math.radians(b.lat)
    dphi = p2 - p1
    dlmb = math.radians(b.lon - a.lon)
    h = math.sin(dphi / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dlmb / 2) ** 2
    return 2 * EARTH_KM * math.asin(math.sqrt(h))


def _to_xy(p: LatLon, ref: LatLon) -> tuple[float, float]:
    """Local equirectangular projection around `ref`, in km. Fine for segments < ~200 km."""
    x = math.radians(p.lon - ref.lon) * math.cos(math.radians(ref.lat)) * EARTH_KM
    y = math.radians(p.lat - ref.lat) * EARTH_KM
    return x, y


def point_to_segment_km(p: LatLon, a: LatLon, b: LatLon) -> float:
    px, py = _to_xy(p, a)
    bx, by = _to_xy(b, a)
    seg2 = bx * bx + by * by
    if seg2 == 0:
        return math.hypot(px, py)
    t = max(0.0, min(1.0, (px * bx + py * by) / seg2))
    return math.hypot(px - t * bx, py - t * by)


def point_to_polyline_km(p: LatLon, line: list[LatLon]) -> float:
    if len(line) == 1:
        return haversine_km(p, line[0])
    return min(point_to_segment_km(p, a, b) for a, b in zip(line, line[1:]))


def interpolate(a: LatLon, b: LatLon, f: float) -> LatLon:
    """Straight-line interpolation. Good enough for simulation."""
    return LatLon(a.lat + (b.lat - a.lat) * f, a.lon + (b.lon - a.lon) * f)
