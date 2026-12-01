---
id: OPS-L2-FRD-001
name: Producer data sourcing scripts - functional requirements
level: L2
document: FRD
origin: reverse-engineered
status: DRAFT
refines: OPS-L1-PRD-001
---

# OPS-L2-FRD-001 — Functional requirements

> Not approved (C-010). Origin tags per requirement. "Current behaviour" cites its finding.
> Script names are in L3 (OPS-C-*); here each source is identified by its name.

## Common behaviour

### OPS-F-001 — Import one source into the database
Origin: OBSERVED. A script reads one source, builds producer records (L4 OPS-D-001) and stores
each through the merge rule OPS-F-003. A failure on one item is reported and does not stop the run
for the **new** scripts (OPS-F-015); the legacy scripts mostly stop (OPS-FND-005, OPS-FND-020).

### OPS-F-002 — A producer has a position
Origin: OBSERVED. Every stored producer has latitude, longitude and a precision score in [0,1].
The position comes from the source if given, else from geocoding the address (BAN), else from the
reverse geocoding of the coordinates to get missing address / city / postcode. A producer that cannot be
located is skipped with a message. A position known only to the commune centre gets a score ≤ 0.3.

### OPS-F-003 — De-duplicate and merge
Origin: OBSERVED. Before inserting, the database is searched for the same producer, in this order:
company name (case-insensitive), then address + postcode + city, then SIRET, then coordinates
(±0.0001°). The first criterion that finds exactly one row wins. Several rows for a criterion is an error
for that producer (current behaviour, OPS-FND-008).
If none matches: insert (OPS-F-004). If one matches: update it with the rule "fill only what is empty" (L4 OPS-D-005);
the existing values are overwritten only in the *force* mode, used by the OpenProduct GoGoCarto import.

### OPS-F-004 — Validity of a new producer
Origin: OBSERVED. A new producer is inserted if it has a description **and** a name **and** at least one
contact (e-mail, phone, web site or SIRET), or when the script forces the insert. Otherwise it is skipped
(current behaviour: the web-site test compares a list to `""`, OPS-FND-010).

### OPS-F-005 — Category code
Origin: OBSERVED; ASSUMPTION that the code list is owned by the web application (OPS-FND-004).
A producer has a category string: `A` (food) + a letter, `AG` for markets/AMAP/shops/grocers,
`O…` for crafts, `H…` for clothing, `I` for industry. The letters used by the scripts are in L4 OPS-D-006.

### OPS-F-018 — One script per web site, tested by dry run
Origin: DOCUMENTED (`notes.txt`). Each web site of `sources.txt` is handled by exactly one importer script;
logic shared by several sources lives in the library or a common file, not copied between scripts.
Every importer accepts `--dry-run`: it reads and parses the source, prints the producers it would store and
writes nothing to the database. This is the test means of the project (L5).
Decision (user, 2026-11-23): the legacy importers are repaired to comply (OPS-FND-005, OPS-FND-023).
Common options of every importer: `--dry-run`, `--limit N` (0 = no limit), `--delay S`.
In dry-run mode no database connection is needed and nothing is written. One unreadable or odd item is
reported and skipped; it never stops the run (replaces the `exit` calls, OPS-FND-020). The run ends with
`<imported>/<seen> producers.` (OPS-F-001, OPS-D-014).
All scripts live in one folder (the L6 target) and run from any working directory (OPS-FND-001).

### OPS-F-014 — Safe by default
Origin: OBSERVED. The enrichment scripts (OPS-F-010 to OPS-F-012) run as a **dry run** unless `--apply` is
given; they write a CSV report and fill only fields that are still empty/invalid. The Cagette and
mangeons-local importers offer `--dry-run`, which prints the producers and writes nothing.

### OPS-F-015 — Politeness and resilience
Origin: OBSERVED (Cagette, mangeons-local, Facebook, SIRET, websites). Requests are spaced by a pause
(default 0.3 s; 0.2 s for the SIRET API, limit 7 requests/s). HTTP requests have time-outs and
retries. An unreadable page is skipped and counted.

### OPS-F-016 — Secrets
Origin: DOCUMENTED (header of the Facebook script). Facebook credentials come from environment variables
`FACEBOOK_CLIENT_TOKEN` or `FACEBOOK_CLIENT_ID` + `FACEBOOK_CLIENT_SECRET`, else from the TOML file used for the database.
Current behaviour: the script prints them (OPS-FND-014).

## Source importers

### OPS-F-006 — Cagette.net import
Origin: OBSERVED. Source `https://app.cagette.net`: producers (vendors) and local markets (groups),
read from `sitemap.xml` and the server-rendered page data; no login, no API.
Options: `--only all|groups|vendors`, `--limit N`, `--dry-run`, `--scan` (probe group ids beyond the sitemap,
`--from`, `--misses`), `--delay`. Markets get category `AG`; vendors a category derived from their
profession (OPS-D-006). Vendors without coordinates are located by geocoding (OPS-D-007).
End message: number of producers imported.

### OPS-F-007 — mangeons-local.bzh import
Origin: OBSERVED. Source `https://www.mangeons-local.bzh` (Brittany directory): producer pages from the sitemaps,
description and categories from the WordPress REST API. Options `--limit`, `--dry-run`, `--delay`.
The label "Certification bio" / "agriculture biologique" sets tag AB. Position from the page; geocoded from the address if absent.

### OPS-F-008 — Other source importers (legacy)
Origin: OBSERVED. One script per source, listed in L3 (OPS-C-004). They share the intent of OPS-F-001 but
were written for an older version of the library and of the database; their current ability to run is **unverified**
and probably nil for most (OPS-FND-005). ASSUMPTION: they are to be kept as references until the owner decides (finding decision).

### OPS-F-009 — CSV load
Origin: DOCUMENTED (script help: "load a CSV file of producers of OpenProduct in his database", file is the filled
"new producer form" spreadsheet). The CSV has a header on line 2, French column titles mapped to fields (OPS-D-009).
A line is inserted if it has name, a locatable position, description and category; otherwise it is only
used to update a producer already found. The `production` column links products (by name or numeric id)
to the producer. Option `--area` is declared and unused (OPS-FND-016).

## Enrichment and checks

### OPS-F-010 — Facebook enrichment
Origin: DOCUMENTED (header) + OBSERVED. For producers whose `website_1` or `website_2` is a Facebook page,
read the page through the Graph API (v21.0) and fill empty phone, e-mail, short description (first 250 chars),
`website_2` (not a social network), address (only if postcode agrees), coordinates. Options `--apply`, `--limit` (50),
`--id`, `--check`, `--out`. Stops on token/permission errors, on rate limit, and after 3 consecutive failures.
Requires Meta approval ("Page Public Metadata Access").

### OPS-F-011 — Web-site enrichment
Origin: DOCUMENTED (header) + OBSERVED. For producers with `website_status = ok` (option `--status`), read the
home page and up to 2 contact-like pages of the same domain and fill empty phone, e-mail, address.
E-mail on the site's own domain is preferred, then the most frequent one. Address only if postcode agrees with the database.
Options `--apply`, `--limit` (50000), `--id`, `--status`, `--out`.

### OPS-F-012 — SIRET verification
Origin: DOCUMENTED (header) + OBSERVED. For producers with a SIRET (14 digits; 9-digit SIREN accepted),
query `recherche-entreprises.api.gouv.fr`; set `siret_status` to `ok` (active establishment) or `ko`
(closed or not found) and store the API answer in `company_infos`; fill empty/invalid address, postcode, city, coordinates.
A closed company also sets the producer `status` to `hs`. By default only producers with an undecided status; `--recheck` for all. Options `--apply`, `--limit` (100), `--id`, `--out`. `--reinit` sets `siret_status` to NULL for every producer with a siret (not `hs`/`hors-sujet`) and exits without checking anything; dry run unless `--apply`.
Transient API errors leave the database untouched.

### OPS-F-013 — Web-site status check
Origin: OBSERVED. For producers with `website_1` and `website_status = unknown`, request the site and
classify it `ok`, `400`, `ko`, `500`, `ConnectionError`, `DnsError`, `TlsError`, `InvalidUrl` (L4 OPS-D-010). Dry run by default, `--apply` writes. Option `--all` checks every producer with a web-site, not only the `unknown` ones. `checkProducers.jl [--apply] [--all]` runs the SIRET check (OPS-F-012) and this one together.
If `website_1` is not `ok`, `website_2` then `website_3` are tested; the first one that is `ok` is swapped with `website_1` (the old `website_1` takes its place) and the status becomes `ok`. A URL without scheme is retried with `https://` and, if it works, rewritten.
Current behaviour: the status update is only printed, never executed (OPS-FND-011).

## Excluded producers
OPS-F-017 — Origin: OBSERVED. Enrichment and checks ignore producers whose `status` is `hs` or `hors-sujet`
(the other non-active statuses `to-check`, `unknown`, `non-interesse` are processed; ASSUMPTION to confirm, OPS-FND-019).
