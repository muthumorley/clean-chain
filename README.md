# Clean Chain

Proof-of-reality for waste shipments: check the paperwork against what really happened.
Hybrid build: **AWS** = intelligence layer (satellite + route processing, scoring),
**Salesforce** = action layer (cases, evidence, inspector workflow, agent).

## Run (Step 1, no installs needed, Python 3.10+)

    python -m cleanchain.cli            # ranked list with reasons
    python -m cleanchain.cli --json     # same, as JSON (the future API payload)
    python -m unittest discover -s tests -v

All shipment and satellite data in this step is **simulated**.

## Roadmap

| Step | What | Where it runs |
|---|---|---|
| 1 | Core: simulator, route check, explainable score (this folder) | local |
| 2 | Salesforce data model: Shipment, Site, Finding + Case fields, permission sets, app, seed data (`salesforce/`, see its README) | Developer Edition org |
| 3 | Real Sentinel-2 change detection via openEO (`cleanchain/satellite.py`), math tested in `change_detect.py`; validate on documented dump sites (see STEP3.md) | your machine / Copernicus Data Space |
| 4 | AWS: Lambda + Step Functions + S3 wrapping the core, budget alert on day one | AWS free tier |
| 5 | Integration: AWS pushes scored findings to Salesforce (REST / Platform Event), Flow opens a Case | AWS + Salesforce |
| 6 | LWC: ranked list + map + evidence pack | Salesforce |
| 7 | Tamper-proof evidence pack: hashed, signed manifest in S3 with Object Lock | AWS |
| 8 | Agentforce inspector assistant: explain the score, draft the report | Salesforce |

## Design choices

- **Rules before ML.** Every point of the score has a reason an inspector can read.
- **Satellite input is an interface** (`SiteChange`). Step 3 swaps the simulated value for real output without touching scoring.
- **Calibration constants** in `scoring.py` are placeholders. Tune them on real labelled sites in Step 3.
- GPS tracks of trucks are personal/commercial data: plan GDPR handling before any real data is used.
