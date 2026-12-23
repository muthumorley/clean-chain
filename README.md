# Clean Chain

Proof-of-reality for waste shipments: check the paperwork against what really happened.
Hybrid build: **AWS** = intelligence layer (satellite + route processing, scoring),
**Salesforce** = action layer (cases, evidence, inspector workflow, agent).

> **Status: prototype.** Built for CASSINI Hackathon Ireland (Challenge 3). All shipment, tracker and paperwork data is **simulated**, and the risk-score weights are not calibrated on real cases. The score on slide 4 below is a made-up example, and the working demo scores differently.

## Pitch

![The problem: waste crime is big, profitable and hard to see](docs/images/01-problem.png)

![The gap: DIWASS records what was declared, nobody checks what happened](docs/images/02-gap.png)

![Step 1: verify the route](docs/images/03-route-check.png)

![The result: one ranked list and an evidence pack](docs/images/04-result.png)

Full deck: [docs/clean-chain-pitch.pdf](./docs/clean-chain-pitch.pdf)

## Run (Step 1, Python 3.10+)

    python -m cleanchain.cli            # ranked list with reasons
    python -m cleanchain.cli --json     # same, as JSON (the future API payload)
    python -m unittest discover -s tests -v

The core CLI uses only the standard library. Satellite features and the full test suite need the dependencies in
[`requirements-satellite.txt`](./requirements-satellite.txt):

    python -m pip install -r requirements-satellite.txt

All shipment and satellite data in this step is **simulated**.

## Repository layout

| Path | Purpose |
|---|---|
| [`cleanchain/`](./cleanchain/) | Python scoring, route checks, simulation, and satellite processing |
| [`tests/`](./tests/) | Python unit tests |
| [`docs/satellite-notes.md`](./docs/satellite-notes.md) | Step 3 satellite processing and validation notes |
| [`validation_sites.csv`](./validation_sites.csv) | Input sites for satellite validation |
| [`requirements-satellite.txt`](./requirements-satellite.txt) | Dependencies for satellite processing |
| [`salesforce/`](./salesforce/) | Salesforce DX project and setup notes |

## Roadmap

| Step | What | Where it runs |
|---|---|---|
| 1 | Core: simulator, route check, explainable score (this folder) | local |
| 2 | Salesforce data model: Shipment, Site, Finding + Case fields, permission sets, app, seed data ([`salesforce/`](./salesforce/), see its [README](./salesforce/README.md)) | Developer Edition org |
| 3 | Real Sentinel-2 change detection via openEO ([`cleanchain/satellite.py`](./cleanchain/satellite.py)), math tested in [`change_detect.py`](./cleanchain/change_detect.py); validate on documented dump sites (see [satellite notes](./docs/satellite-notes.md)) | local machine / Copernicus Data Space |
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
