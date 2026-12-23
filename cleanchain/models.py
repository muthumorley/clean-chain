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
class Paperwork:
    """What the DIWASS-style paperwork and public registers say. Every field is optional:
    a rule only runs when its inputs are present, so old shipments score exactly as before.
    Simulated in this version; real values would come from DIWASS (authorities only) and
    public permit registers."""
    shipped_at: datetime | None = None           # defaults to first track fix
    consent_start: datetime | None = None
    consent_end: datetime | None = None
    consented_tonnes_total: float | None = None
    tonnes_already_shipped: float = 0.0
    waste_code: str | None = None                # e.g. EWC "20 01 39"
    permitted_waste_codes: list[str] | None = None   # from the plant's public permit
    carrier_registered: bool | None = None
    delivered_claimed: bool | None = None       # paperwork/certificate says it was delivered
    receipt_confirmed: bool | None = None        # plant's own intake record exists
    receipt_tonnes: float | None = None
    broker_chain: list[bool] | None = None       # one entry per broker: has a physical site?
    facility_capacity_tonnes_year: float | None = None
    facility_declared_tonnes_year: float | None = None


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
    paperwork: Paperwork | None = None
