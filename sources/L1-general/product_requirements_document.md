---
id: OPS-L1-PRD-001
name: Producer data sourcing scripts - product requirements
level: L1
document: PRD
origin: reverse-engineered
status: DRAFT
---

# OPS-L1-PRD-001 — Producer data sourcing scripts

> Reverse-engineered from the code. **Not approved** (C-010). Requirements carry an origin tag:
> `DOCUMENTED`, `OBSERVED` or `ASSUMPTION`. Anomalies are in `L4-detailed/findings.md`.

## Purpose and objectives

The OpenProduct association lists French local producers on a map (openproduct.fr).
The `sources` folder holds command-line scripts that fill and maintain the `producers`
database from public third-party sources, and that complete and verify the existing records.
Origin: DOCUMENTED (`sources/sources.txt`, `letttreDePresentation.txt`: "référencer tous les producteurs de France").

Goal (DOCUMENTED, `notes.txt`): update the OpenProduct database, using the library `OpenProduct.jl`, with
the producers found on the web sites listed in `sources.txt`. One script is used per web site and the common
parts are factorized. Tests are done through a `--dry-run` argument. (Many sites of `sources.txt` are still
`TODO`, without script: OPS-FND-023.)

## Users and actors

- **Maintainer**: runs the scripts by hand on a development or production machine. OBSERVED.
- **Third-party sources**: web sites, open-data APIs and directories (list in L2, OPS-F-006 to OPS-F-009).
- **External services**: BAN geocoder, "Recherche d'entreprises" API, Facebook Graph API.

## Scope and exclusions

In scope: import from sources, de-duplication and merge, geocoding, enrichment of empty
fields, SIRET and web site checks. OBSERVED.

Out of scope: the web application, the moderation workflow, e-mailing producers, the
statistics scripts (`stats/`), the database schema itself (`openproduct-db`). ASSUMPTION (OPS-FND-004).

## Main capabilities

1. Import producers of one source into the database (OPS-F-001).
2. Avoid duplicates and never degrade existing data (OPS-F-003, OPS-F-014).
3. Locate every producer on the map (OPS-F-002).
4. Complete missing phone, e-mail, address, coordinates from Facebook, producer sites and the SIRET register (OPS-F-010 to OPS-F-012).
5. Track the health of producer web sites (OPS-F-013).

## Success criteria

None stated in the code or documents. ASSUMPTION: a run ends without a global failure and the
number of imported producers is printed (done by the Cagette and mangeons-local scripts only).

## Global constraints

- Data is stored in PostgreSQL, reached through the shared library `OpenProduct.jl`. OBSERVED.
- Credentials never appear in source files (Facebook header comment). DOCUMENTED, but see OPS-FND-014.
- Sources are crawled politely (pause between requests). OBSERVED for newer scripts only.
- Producers are French: addresses are geocoded with the French national service. OBSERVED.
- ASSUMPTION: terms of use and `robots.txt` of the sources have been reviewed by the maintainer (OPS-FND-018).

## Implementation environment

- Language: Julia (tested here with 1.13.4), one `.jl` script per source / task; one Python script (`parse_marquesdefrance.py`, Selenium + headless Chrome) builds a URL list. OBSERVED.
- Julia packages: ArgParse, HTTP, JSON, Gumbo, Cascadia, CSV, DataFrames, LibPQ, DBInterface, TOML, URIs, Memoize, Dates. OBSERVED (the legacy scripts still import `MySQL`, which the library no longer uses).
- Shared library `OpenProduct.jl`, located **outside** this repository at `<OpenProduct root>/OpenProduct.jl` (OPS-FND-004).
- Database configuration: TOML file `.env.local` (development) or `.env.production`, located in the web application folder (`openproduct-web-svelte4`). OBSERVED.
- External program: `pdftotext` (poppler-utils), used by `parse_amap-bearn` to read a PDF list. OBSERVED.
- Platform: Linux, run from a shell with the script folder as working directory. ASSUMPTION.
