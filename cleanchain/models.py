from __future__ import annotations

from dataclasses import dataclass, field
from datetime import datetime


@dataclass(frozen=True)
class LatLon:
    lat: float
    lon: float


@dataclass(frozen=True)
class RoutePoint:
    """One position fix. `authenticated` is True when the fix passed Galileo OSNMA
    verification (simulated in this version)."""
    t: datetime
    pos: LatLon
    authenticated: bool = True


@dataclass(frozen=True)
class SiteChange:
    """Result of satellite change detection for one site.
    change_index: 0 = nothing changed, 1 = strong change (new pile / track).
    Step 3 of the roadmap replaces the simulated value with Sentinel-1/2 output."""
    site_id: str
    pos: LatLon
    change_index: float
    source: str = "simulated"


@dataclass
class Shipment:
    shipment_id: str
    waste_type: str
    tonnes: float
    origin: LatLon
    destination: LatLon            # declared licensed plant
    declared_route: list[LatLon]   # polyline: origin ... destination
    paperwork_valid: bool
    track: list[RoutePoint] = field(default_factory=list)
    site_changes: list[SiteChange] = field(default_factory=list)
    destination_site_id: str = "DEST"
