# Step 3: real satellite change detection

## What it does
Downloads two cloud-masked Sentinel-2 images of a 1 km box around a site (a "before" and an "after" date window),
compares them, and returns a change index from 0 (nothing changed) to 1 (strong change: new pile or track).
This replaces the simulated `change_index` used so far.

How the index works (`cleanchain/change_detect.py`):
1. Compute NDVI (vegetation) and NDBI (bare/built-up) for both dates.
2. Remove the site-wide shift caused by season or haze, so only LOCAL change counts.
3. Flag pixels where vegetation dropped or bare surface rose; index = flagged share / 20%, capped at 1.
4. If under 50% of pixels are clear of cloud, return "not enough data" instead of guessing.

All constants are placeholders until tuned on real sites.

## Run
Run the following commands from the repository root.

1. Create a free account at dataspace.copernicus.eu.
2. `pip install -r requirements-satellite.txt`
3. One site:
   `python -m cleanchain.satellite --site-id RURAL-01 --lat 52.4954 --lon 16.3355 --before 2026-08-01 2026-08-31 --after 2026-11-01 2026-11-30`
   A login prompt appears the first time. The first run can take a few minutes.
4. The output includes an `sf data update record ...` command that stores the result on the Site in Salesforce.

## Validate before trusting it (the most important part)
From the repository root, edit `validation_sites.csv`: add 3 documented illegal dump or
landfill sites (change expected) and 3 quiet control sites (no change expected), with the
date windows around when the change happened. Run
`python -m cleanchain.satellite --csv validation_sites.csv` and compare `change_index` with `expected`.
Then tune the constants at the top of `change_detect.py`.

## Limits
10 m pixels miss small dumps. Clouds can leave no usable image in a window: widen the dates.
Not yet tested against the live Copernicus service (it could not be reached from where this was written).
