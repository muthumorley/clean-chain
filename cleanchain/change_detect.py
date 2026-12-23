"""Satellite change detection maths (pure numpy, no network).

Input: two image stacks of the same site, band order (B04 red, B08 near-infrared, B11 short-wave infrared),
shape (3, H, W): one "before", one "after".

Idea: a new waste pile or access track means vegetation is lost (NDVI drops) and bare/built-up surface
appears (NDBI rises). We count the share of pixels that changed that way and turn it into a 0..1 index
that plugs straight into SiteChange.change_index.

Calibration constants below are PLACEHOLDERS. Tune them on documented dump sites and control sites.
"""
from __future__ import annotations

from dataclasses import dataclass

import numpy as np

NDVI_DROP = 0.15          # a pixel lost vegetation if NDVI fell by at least this
NDBI_RISE = 0.15          # ...or became more bare/built-up if NDBI rose by at least this
FULL_CHANGE_FRACTION = 0.20   # 20% of the box changed = index 1.0
MIN_VALID_FRACTION = 0.50     # need at least half the pixels clear (no cloud/shadow) in BOTH images


@dataclass(frozen=True)
class ChangeResult:
    change_index: float | None    # None = not enough clear imagery to decide
    flagged_fraction: float
    valid_fraction: float
    reason: str


def _norm_diff(a: np.ndarray, b: np.ndarray) -> np.ndarray:
    """(a - b) / (a + b), NaN where undefined."""
    with np.errstate(divide="ignore", invalid="ignore"):
        out = (a - b) / (a + b)
    out[~np.isfinite(out)] = np.nan
    return out


def indices(stack: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    """Return (NDVI, NDBI) for a (3, H, W) stack ordered B04, B08, B11."""
    b04, b08, b11 = (stack[i].astype("float64") for i in range(3))
    return _norm_diff(b08, b04), _norm_diff(b11, b08)


def change_index(before: np.ndarray, after: np.ndarray,
                 ndvi_drop: float = NDVI_DROP, ndbi_rise: float = NDBI_RISE,
                 full_fraction: float = FULL_CHANGE_FRACTION,
                 min_valid: float = MIN_VALID_FRACTION) -> ChangeResult:
    if before.shape != after.shape or before.ndim != 3 or before.shape[0] != 3:
        raise ValueError(f"expected two (3, H, W) stacks of equal shape, got {before.shape} and {after.shape}")

    ndvi_b, ndbi_b = indices(before)
    ndvi_a, ndbi_a = indices(after)
    valid = np.isfinite(ndvi_b) & np.isfinite(ndbi_b) & np.isfinite(ndvi_a) & np.isfinite(ndbi_a)
    valid_fraction = float(valid.mean())

    if valid_fraction < min_valid:
        return ChangeResult(None, 0.0, valid_fraction,
                            f"only {valid_fraction:.0%} clear pixels (need {min_valid:.0%}); try wider dates")

    d_ndvi = ndvi_a - ndvi_b
    d_ndbi = ndbi_a - ndbi_b
    # remove the site-wide shift caused by season, haze or sun angle: only LOCAL change counts
    d_ndvi = d_ndvi - np.nanmedian(d_ndvi[valid])
    d_ndbi = d_ndbi - np.nanmedian(d_ndbi[valid])

    flagged = valid & ((d_ndvi <= -ndvi_drop) | (d_ndbi >= ndbi_rise))
    fraction = float(flagged.sum() / valid.sum())
    index = min(1.0, fraction / full_fraction)
    return ChangeResult(round(index, 3), round(fraction, 4), round(valid_fraction, 3),
                        f"{fraction:.1%} of clear pixels changed")
