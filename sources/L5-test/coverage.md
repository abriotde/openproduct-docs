---
id: OPS-L5-TST-001
name: Test coverage of the existing implementation
level: L5
origin: reverse-engineered
status: DRAFT
verifies: [OPS-L2-FRD-001, OPS-L4-SDD-001]
---

# Existing tests and coverage

> Reverse-engineered (C-010: not approved). L5 describes the tests the implementation already has.

## Existing automated tests

**None.** No test file, test runner, CI configuration or `Project.toml` test target exists in this
folder or in `OpenProduct.jl`. Origin: OBSERVED.

`checkProducersFromSiret.jl` and `checkProducersFromWebSites.jl` are **operational scripts** (checks on production data, OPS-F-012,
OPS-F-013), not tests, although they are named like tests.

## Test strategy (DOCUMENTED, `notes.txt`)

Tests are done by the `--dry-run` argument of each importer (OPS-F-018): run the script, check that the
printed producers are plausible and that the database is unchanged. Only 2 of 15 importers support it
(OPS-FND-023); for the others no test is possible without writing to the database.

Result of the last run (2026-11-23): 11 PASS (agrilocal, amap44, amap-bearn, annuaire_metierdart, cagette, entreprises_du_patrimoine_vivant, gogocarto, joursdemarche, mangeonslocal, ouacheterlocal, magasinDeProducteurs), 4 SKIP (bvbr HTTP 500, marquesdefrance list absent, monproducteur site down, amap-aura 403). SKIP means the code fails cleanly but could not be tested.

Test procedure (L6 `L5-test/run_dryrun.sh`): for each importer run `julia <script> --dry-run --limit 3`; pass = exit code 0, the
line `<n>/<m> producers.` is printed, and the database is untouched. Verifies OPS-F-018, OPS-D-014. Needs network.

## Manual verification means that exist

| Means | Verifies | Notes |
| - | - | - |
| `--dry-run` of `parse_cagette.jl`, `parse_mangeonslocal.jl` | OPS-F-006, OPS-F-007, OPS-D-007, OPS-D-008 | prints producers, writes nothing; needs network and a database connection at start |
| default dry run + CSV report of `enrichFromFacebook.jl`, `enrichFromWebsites.jl`, `checkProducersFromSiret.jl` | OPS-F-010 to OPS-F-012, OPS-D-013 | reads the database and the network |
| `enrichFromFacebook.jl --check` | Facebook credentials/access only | exit code 0/1 |
| commented sample calls at the bottom of `parse_cagette.jl` (`parse_cagette_group(19572)`, `parse_cagette_vendor("zitoun")`) and `parse_mangeonslocal.jl` | single page parsing | not executed |

## Coverage map

| Element | Test |
| - | - |
| OPS-F-001 to OPS-F-017 | none |
| OPS-D-001 to OPS-D-013, error catalogue | none |

All specification elements are **uncovered**.

## Test needs (proposal, not requirement)

Pure functions that could be unit-tested without network or database, with saved HTML/JSON samples:
`cagette_category` (OPS-D-006a), `cagette_flight` / `cagette_resolve` (OPS-D-007 step 2), `mangeons_phones`, `mangeons_split_address`,
`mangeons_category` (OPS-D-006b, OPS-D-011), `facebookPageId`, `normPhone`, `buildAddress`/`prettify`, `convert_tag_to_list` (OPS-D-012), `getUpdateVal` (OPS-D-005, would expose OPS-FND-006).
Database rules (OPS-D-004, OPS-D-005) need a test PostgreSQL.

## Errors detected by testing

None (no tests). Defects found by reading are in `L4-detailed/findings.md`.
