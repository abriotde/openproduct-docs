---
id: OPS-L3-SDD-001
name: Producer data sourcing scripts - architecture
level: L3
document: SDD
origin: reverse-engineered
status: DRAFT
refines: OPS-L2-FRD-001
---

# OPS-L3-SDD-001 — Architecture

> Not approved (C-010). All content OBSERVED unless tagged.

## Context

```plantuml
@startuml
actor Maintainer
package "sources (this project)" {
  [Source importers] as IMP
  [CSV loader] as CSV
  [Enrichers & checkers] as ENR
  [Bootstrap] as BOOT
}
package "OpenProduct.jl (external folder)" {
  [Producer model & merge] as MERGE
  [Geocoding & utils] as GEO
}
database "PostgreSQL producers" as DB
cloud "Source sites" as SRC
cloud "BAN geocoder" as BAN
cloud "Recherche d'entreprises API" as SIR
cloud "Facebook Graph API" as FB
Maintainer --> IMP : julia script --opts
Maintainer --> CSV
Maintainer --> ENR
IMP --> BOOT : include
CSV --> BOOT
ENR --> BOOT
IMP --> SRC : HTTP
IMP --> MERGE
CSV --> MERGE
MERGE --> GEO
GEO --> BAN
MERGE --> DB
ENR --> DB : SQL (fill-empty)
ENR --> SIR
ENR --> FB
ENR --> SRC : producer sites
@enduml
```

## Components

| ID | Component | Responsibility | Files (informative, C-004) |
| - | - | - | - |
| OPS-C-001 | Bootstrap | Choose dev/prod, compute `ROOT_PATH`, load the library, expose it as module `OpenProduct` | `connect.jl` |
| OPS-C-002 | Producer model & merge | Producer record, search, insert, update, validity, tags, products | library `producer.jl`, `mysql.jl`, `tag.jl`, `product.jl` |
| OPS-C-003 | Geocoding & utils | BAN forward/reverse geocoding, phone normalisation, web-site status | library `utils.jl` |
| OPS-C-004 | Source importers | One script per source (OPS-F-006 to OPS-F-008) | see list below |
| OPS-C-005 | CSV loader | OPS-F-009 | `load_csv.jl` |
| OPS-C-006 | Enrichers & checkers | OPS-F-010 to OPS-F-013 | `enrichFromFacebook.jl`, `enrichFromWebsites.jl`, `checkProducersFromSiret.jl`, `checkProducersFromWebSites.jl`, `checkProducers.jl` (runs both checks) |
| OPS-C-007 | URL list builder | Collect atelier URLs of marques-de-france.fr with a headless browser | `parse_marquesdefrance.py` |
| OPS-C-008 | GoGoCarto client | Query a GoGoCarto map (`<id>.gogocarto.fr`) and map its elements | library `gogocarto.jl`, `request_gogocarto.jl`, `parse_gogocarto.jl`, `parse_ouacheterlocal.jl` |
| OPS-C-010 | Importer common module | Options, lazy DB connection, HTTP get, import loop with dry-run (OPS-D-014) | `common.jl` |
| OPS-C-009 | Script history | Record start/stop of a script in `script_history` | library `logs.jl` — not used by any script of this project |

Source importers (OPS-C-004), source in parentheses:
`parse_cagette` (app.cagette.net, active), `parse_mangeonslocal` (mangeons-local.bzh, active),
`parse_agrilocal` (Agrilocal 22 GoGoCarto export file), `parse_amap-bearn` (PDF list `liste-AMAP-2026.pdf` of amap-bearn.fr, text extracted with the external program `pdftotext`; 35 AMAP, position = commune centre (score ≤ 0.3) or numbered street in postcode 64),
`parse_producer_amap-aura` (amap-aura.org GeoJSON), `parse_amap44` (amap44.org, producers from `wp-sitemap-posts-producteur-1.xml`), `parse_annuaire_metierdart` (annuaire.institut-savoirfaire.fr),
`parse_bvbr` (bvbr.org), `parse_entreprises_du_patrimoine_vivant` (data.economie.gouv.fr CSV), `parse_gogocarto` (GoGoCarto "herboristes"),
`parse_ouacheterlocal` (ouacheterlocal.fr, unfinished: "TODO"), `parse_joursdemarche` (jours-de-marche.fr),
`parse_magasinDeProducteurs` (magasin-de-producteurs.fr), `parse_monproducteur` (mon-producteur.com),
`parse_marquesdefrance` (marques-de-france.fr, reads the list built by OPS-C-007).

## Interactions

- All scripts are in `L6-code/`; `connect.jl` computes every path from its own folder, so the working directory does not matter.
- Every importer/enricher starts by `include("connect.jl")` then opens the database with `OpenProduct.get_connection(ROOT_PATH)`.
- Importers build an `OpenProductProducer` and call `insertOnDuplicateUpdate(db, producer)`; the library searches, geocodes
  (`complete`), then inserts or updates (OPS-D-004, OPS-D-005).
- Enrichers and checkers bypass the library merge and issue guarded `UPDATE` statements directly (OPS-D-008).
- Importers that need a position call BAN through OPS-C-003.

## Design principles

- DOCUMENTED (`notes.txt`, OPS-F-018): one importer script per web site (OPS-C-004); common parts are
  factorized into `connect.jl` (OPS-C-001), `common.jl` (OPS-C-010) and the library (OPS-C-002, OPS-C-003, OPS-C-008). Each importer
  exposes `--dry-run`, handled before any database write.

## Dependencies and constraints

- Script folder ↔ library ↔ web-app folder are linked by **relative paths** (`../../`, `../../../openproduct-web-svelte4`, `<ROOT>/../OpenProduct.jl/src`): the scripts only work with the current directory set as expected (OPS-FND-002, OPS-FND-004). ASSUMPTION: the layout is `OpenProduct/{openproduct-docs/sources, OpenProduct.jl, openproduct-web-svelte4}`.
- One process, sequential, one database connection per script (the library does not actually cache it, OPS-FND-003).
