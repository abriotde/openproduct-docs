---
id: OPS-L4-SDD-001
name: Producer data sourcing scripts - detailed design
level: L4
document: SDD
origin: reverse-engineered
status: DRAFT
refines: OPS-L3-SDD-001
---

# OPS-L4-SDD-001 — Detailed design

> Not approved (C-010). Everything is OBSERVED (read from code) unless tagged. Behaviours that look
> like defects are written as *current behaviour* with their finding. No test covers any element
> (see `L5-test/coverage.md`); each element therefore ends with "Tests: none".
> Exact console messages were **not** captured by running the scripts (OPS-FND-017).

## OPS-D-001 — Producer record (in memory)

Realises OPS-F-001, OPS-F-002. Fields, in constructor order, with the database column they are stored in (OPS-D-004):

| # | Field | Type | Column | Notes |
| - | - | - | - | - |
| 1-3 | lat, lon, score | float, float, float | latitude, longitude | score (precision 0..1) is **not stored** |
| 4 | name | text, required | company_name | |
| 5-6 | firstname, lastname | text? | firstname, lastname | |
| 7-9 | city, postCode, address | text?, int32?, text? | city, post_code, address | postCode valid range 1000..99999 |
| 10-11 | phoneNumber, phoneNumber2 | text? | phone_number_1/2 | 10 digits (OPS-D-011) |
| 12 | siret | text? | siret_number | 14 digits |
| 13 | email | text? | email | |
| 14 | website | list of text? | website_1..3 | at most 3 kept |
| 15 | shortDescription | text? | short_description | |
| 16 | text | text? | description | importers cut it to 1024 chars (GoGoCarto) |
| 17 | sourcekey | text? | *none* | origin of the record; not stored (OPS-FND-009) |
| 18 | imageurl | text? | *none* | not stored (OPS-FND-009) |
| 19 | openingHours | text? | opening_hours | |
| 20 | categories | text? | category | OPS-D-006 |
| 21-22 | startdate, enddate | text? | *none* | not stored (OPS-FND-009) |
| 23 | lastUpdateDate | datetime | *none* | used only for the force rule |
| 24 | tag | int? | tag | bit mask OPS-D-012 |

Other producer columns managed outside these scripts: `id`, `status` (`actif`, `hs`, `to-check`, `unknown`, `hors-sujet`, `non-interesse`),
`website_status` (`ok`, `ko`, `400`, `500`, `ConnectionError`, `DnsError`, `TlsError`, `InvalidUrl`, `unknown`), `siret_status` (`ok`, `ko`, `unknown`), `company_infos`, `send_email`, `moderation_note`, `closed_at`.
Tests: none.

## OPS-D-002 — Bootstrap (`connect.jl`)

Realises OPS-C-001. Sets global `ENV` = `"prod"` if file `../../.env` exists, else `"dev"` and `ENV_FILE = ../../openproduct-web-svelte4/.env.local`.
`ROOT_PATH` = `".."` in prod, `"../../../openproduct-web-svelte4"` in dev (relative to the **current directory**). Includes `<ROOT_PATH>/../OpenProduct.jl/src/OpenProduct.jl` and `using .OpenProduct`.
Current behaviour: redefines `ENV`, which hides `Base.ENV` (OPS-FND-002). Tests: none.

## OPS-D-003 — Database connection (library `get_connection`)

Reads TOML `<root>/.env.local` (then env "dev") else `<root>/.env.production` (env "prod"); keys `DATABASE_NAME`, `DATABASE_USER`, `DATABASE_PASSWORD`.
Connects to PostgreSQL `host=localhost port=5432`. Current behaviour: a new connection at every call (OPS-FND-003). Tests: none.

## OPS-D-004 — Search of an existing producer (`search`)

Realises OPS-F-003. Input producer *p*, database *db*. Steps, the first that returns wins:

```
rows = select where lower(company_name) = lower(p.name)
if |rows| = 1 return it; if |rows| > 1 raise "Many producers found with name = …"
if p.address, p.postCode, p.city are all present:
    rows = select where lower(address)=lower(strip(p.address)) and post_code=p.postCode and lower(city)=lower(strip(p.city))
    (rows accumulate with the previous step's rows, which are empty at this point)
    if |rows| = 1 return it; if > 1 raise "Many producers found with address = …"
    if p.lat or p.lon is missing or 0: complete(p)            # OPS-D-004a, mutates p
if p.siret present: rows = select where siret_number = p.siret ; same 1 / >1 rule
if p.lat and p.lon are present and ≠ 0:
    rows = select where latitude in ±0.0001 of p.lat and longitude ±0.0001 of p.lon
    1 → return; >1 raise "Many producers found with similar location = …"
return nothing
```
Errors are strings thrown (not exceptions types); the new importers catch them per item.
Tests: none.

### OPS-D-004a — Completion (`complete`)
Intent: (a) if address/city/postcode empty and coordinates known → reverse geocode; (b) if city+postcode known and coordinates 0 →
forward geocode; (c) otherwise strip city/address and require 1000 ≤ postCode ≤ 99999 else throw. Then pad or cut the web-site list to 3.
Current behaviour: tests `postCode == ""` on an integer (never true, so an empty postcode does not trigger (a)) and concatenates a string with an integer, so branch (b) throws (OPS-FND-007). Tests: none.

## OPS-D-005 — Insert, update and merge rules

Realises OPS-F-003, OPS-F-004, OPS-F-014.

**Decision** (`insertOnDuplicateUpdate(db, p; forceInsert=false, forceUpdate=false)`):
```
row = search(db, p)
if row is nothing:
    if valid(p) or forceInsert: insert(p) -> returns 1   else print "SKIP:" , return 0
else:
    force = forceUpdate and row.lastUpdateDate < p.lastUpdateDate
    update(row, p, force) ; return row.id
valid(p) = p.text non-empty and p.name non-empty and (email or phone or website or siret non-empty)
```
**Insert**: `complete(p)`, then `INSERT` of latitude, longitude, company_name, firstname, lastname, city, post_code, address, phone_number_1/2, siret_number, email, website_1..3, short_description, description, opening_hours, category, tag. Returns 1 (not the new id). Printed with its values.

**Update** — for each field in [company_name, firstname, lastname, city, post_code, address, phone_number_1/2, siret_number, email, website_1..3, short_description, description, opening_hours, category, tag], column is set when the rule says so:

| Mode | Text field | Integer field (post_code, tag) |
| - | - | - |
| not force | new value non-empty, differs, and database value empty | new value ≠ 0, differs, database value = 0 |
| force | commas, newlines, quotes removed from both; new non-empty and differs | new ≠ 0 and differs |

NULL and `"NULL"` count as empty. If nothing changes: print "Nothing to update for <name>". Coordinates are never updated.
Special rules written in the code (text longer than 32 chars replaces a short one; e-mail replaces a `wrongEmail`; web-site replaces a non-`ok` status and resets `website_status`;
`enddate` sets `status = hs`) **never apply** because they test field names that are not in the field list (OPS-FND-006).
Tests: none.

## OPS-D-006 — Category letters

Realises OPS-F-005. Code = `A` + letter (food). Letters used by the scripts:

| Code | Meaning (from code comments) |
| - | - |
| `AM` | maraîchers |
| `AF` | fruits, boissons |
| `AN` | apiculteurs / miel |
| `AC` | céréaliers, meuniers |
| `AL` | fromagers, lait |
| `A2` | éleveurs |
| `AP` | poisson, fruits de mer |
| `AX` | autres |
| `AG` | AMAP, marché, grossiste, épicerie, restaurant, magasin de producteurs |
| `A` | food, unspecified (legacy importers) |

Craft/other codes appear only in two legacy importers (OPS-D-006c): `O`, `OU`, `O0`, `OB`, `OF`, `OQ`, `OR`, `OS`, `OV`, `OZ`, `O5`, `HT`, `H1`, `H2`, `I`.

### OPS-D-006a — Cagette profession → letter
Profession lower-cased, accents removed; first matching rule wins (order matters); no profession → `AX`; no match → `AX`.
1 `N`: apicult | miel | ruche. 2 `C`: cereal | meunier | farine | pomme de terre. 3 `L`: lait | fromag.
4 `X`: boulang | patiss | charcut. 5 `2`: eleveu | avicult | porc | bovin | ovin | caprin | volaill | viande | boeuf | boucher.
6 `M`: maraich | legum | horticult. 7 `P`: pecheu | poisson | pisci | conchyl | ostrei | mytili | crevett.
8 `F`: arboricult | fruit | verger | vigneron | viticult | brasseu | cidr | jus | boisson | vin(s) | biere | distill.
9 `G`: amap | grossiste | epicerie | restaurant | traiteur | revendeur. Markets (groups) always `AG`.
Rule 1-9 are regular expressions; word boundaries as in the code (`\bmiel`, `\bruche`, `\bjus\b`, `\bvins?\b`, `\bœuf`).

### OPS-D-006b — mangeons-local category slug → letter
`M`: …legumes-bretagne. `F`: …fruits-bretagne, bieres-bretonnes, cidreries-bretagne, vin-bretagne, distillerie-bretonne, producteur-jus-boissons-bretagne.
`N`: producteur-miel-bretagne. `2`: eleveurs-locaux-{boeuf,porc,agneau-chevre-mouton,volaille}-bretagne, producteurs-locaux-oeufs-bretagne.
`L`: producteurs-fromages-bretagne, producteur-locaux-lait-glace-beurre-bretagne. `C`: moulins-farine-bretagne. `P`: pecheur-ostreiculteurs-locaux-bretagne.
Unknown slug counts as `X`. A producer takes the most frequent letter (first in list order if tied); no category → `AX`.

### OPS-D-006c — Legacy tables
`parse_annuaire_metierdart`: "univers" label → code (e.g. Céramiste → `OQ`, Brodeur → `HT`, Boissons et spiritueux → `AF`); unknown label printed and category `_`.
`parse_entreprises_du_patrimoine_vivant`: Univers → code (Gastronomie → `A`, Mode et beauté → `OB`, …); an unknown univers stops the script (`exit`). Producers whose code is empty are not inserted.
Tests: none.

## OPS-D-007 — Cagette extraction and geocoding

Realises OPS-F-006.
1. `GET /sitemap.xml`; each `<loc>`: path `group/<n>` → market id; a single-segment path other than `app`, `map` → vendor slug. Fail if the sitemap cannot be read.
2. Page data: concatenate and decode the `self.__next_f.push([1,"…"])` strings; long texts `"$<hex>"` are resolved to the row `<hex>:T<len>,<text>`.
3. **Market** (`/group/<id>`): exists only if the page has `"place":{…}` and an `og:title`; needs numeric `lat`/`lng`, city and a numeric postcode. name = title without ` | Cagette.net`;
   opening hours = weekday found in `, le <weekday> |` (capitalised); image = logo; text = name [+ " - " + place name]; score 1.0; shortDescription `Marché Cagette`; sourcekey = site URL; website = [page URL].
4. **Vendor** (`/<slug>`): object `"vendor":{"id":`. name, profession, city, address1 (value containing `[ND]` = hidden → missing), zipCode (5 digits → postcode; `[ND]`/empty → unknown; other → foreign, not geocoded),
   companyNumber (spaces removed, kept only if 14 digits → SIRET), peopleName (first word = first name, rest = last name), imageUrl, linkUrl (→ website, `https://` added), texts: desc, longDesc (HTML→text), offCagette (prefixed "Retrouvez-nous aussi : ").
   If name or city is missing: parse the title `<name>, <profession> à <city> | Cagette.net`, else skip. Web sites: vendor link then Cagette page, max 3.
   Text = texts joined by a blank line; if none: `<name>, <profession> à <city>`. shortDescription = profession or `Producteur Cagette`.
5. **Position of a vendor**: with postcode → geocode `address postcode city`; accept if found and score ≥ 0.5; else geocode `postcode city` with score = min(score, 0.3). Without postcode and not foreign → geocode the city, score ≤ 0.3, postcode from the answer. Otherwise print `WARNING : no coordinates for <url> (<city>)` and skip.
6. Import loop: parse → (`--dry-run`: print) or `insertOnDuplicateUpdate`; `id <= 0` prints `Fail insert producer : …`; any exception prints `ERROR cagette <key> : <error>`; sleep `--delay`. `--scan` probes ids from `--from` until `--misses` consecutive unknown ids.
Tests: none.

## OPS-D-008 — Mangeons-local extraction

Realises OPS-F-007. Sitemap index → `at_biz_dir-sitemap*.xml` → URLs `/producteurs/<slug>/`. REST `wp-json/wp/v2/at_biz_dir` (100 per page until an error/empty page) gives `content` (description), `at_biz_dir-category` ids → slugs, `date` (→ startdate, 10 chars), `modified` (→ lastUpdateDate, 19 chars, else now).
Page: JSON-LD `LocalBusiness` (name, email if `x@y`, url, geo, address, contactPoint phones), info blocks by label (`Téléphone`, `Site internet`, `Adresse principale`, `Vous êtes`, `Labels et pratiques`, `Horaires et modalités`).
Phones: French 10 digits (OPS-D-011), at most 2. Web sites: producer site then the page URL.
Address typed as `<street>, <zip> <city>[, France]` is split; position from page `geo`; if no geo → BAN from the address text; if the address has no `<zip> <city>` → reverse geocode the position.
Hours text containing a weekday name → openingHours, else added to the text as "Modalités : …". Text = description, then "Labels et pratiques : …", joined by blank lines (else the name). shortDescription = "Vous êtes" value or `Producteur`.
Tag AB (value 2) if labels match `certification bio|agriculture biologique`. Score 1.0. The import loop is as in OPS-D-007 step 6 with prefix `ERROR mangeons-local` and `SKIP (can not read / locate) : <url>`.
Tests: none.

## OPS-D-009 — CSV loader columns

Realises OPS-F-009. CSV read with header on line 2. Column titles are recognised by their **start**:
`Nom du producteur`→company_name, `Prénom`, `Nom de famille`, `Ville`→city, `Code postal`→postal_code, `Adresse`, `Latitude`, `Longitude`, `n° de téléphone`→phone_number_1, `2nd n° de téléphone`, `email`, `Site web`→website_1, `2nd site web`, `3° site web`, `Description`, `Horaires d’ouvertures`, `Catégorie`→category (stored as shortDescription), `Production`, `Tag`, `Siret`.
Position: address+postcode+city given → forward geocode (overrides given coordinates); else coordinates → reverse geocode. Missing position or description/category → no insert, update only.
`Production`: comma-separated list; each item lower-cased, numeric = product id, else looked up by name in `products`; unknown → warning; link inserted into `producers_products` (`ON CONFLICT DO NOTHING`).
Current behaviour: phones, SIRET and opening hours of the CSV are discarded (the record is built with missing values); the e-mail is kept (OPS-FND-012).
Tests: none.

## OPS-D-010 — Web-site status

Realises OPS-F-013. GET with 30 s time-outs, no status exception: 200 → `ok`, unless the body contains a soft-404 marker (`SOFT_404_MARKERS`, currently Next.js `NEXT_HTTP_ERROR_FALLBACK;404`, as served by `app.cagette.net` for a missing page) → `400`; any 4xx (404 included) → `400`; 500 or 503 → `ko`; other 5xx → `500`; other → printed, `unknown`;
DNS failure (`HTTP.DNSError`) → `DnsError`; TLS handshake failure (`HTTP.TLSHandshakeError`, e.g. certificate not valid for host) → `TlsError`; other connection error, time-out or unexpected error → `ConnectionError`;
URL without scheme → retry with `https://`; if `ok` and a connection is given, `website_1` is rewritten (string-built SQL, OPS-FND-013). Malformed URL (`ArgumentError`, e.g. `https://://host`) → `InvalidUrl`.
`checkProducersFromWebSites.jl`: when `website_1` is not `ok`, `website_2` then `website_3` are tested (scheme-less → `https://` added, no rewrite by the lib); the first `ok` one is swapped with `website_1` in a single `UPDATE` (`website_n=website_1, website_1=<url>, website_status='ok'`, in this order because MySQL assigns left to right; like `updateWebsiteStatus`, the SQL is printed and only executed with `--apply`; the lib's `website_1` rewrite also only gets a connection with `--apply`, OPS-FND-011). Option `--all` removes the `unknown` filter and skips unchanged statuses.
`checkProducers.jl [--apply] [--all] [--limit n]` includes `checkProducersFromSiret.jl` and `checkProducersFromWebSites.jl` and calls `CheckProducersFromSiret.checkSirets(db, args)` then `CheckProducersFromWebSites.checkWebSites(db, args)` in the same process, with one shared connection and one load of `connect.jl` (both always run; exit code 1 if one failed). Each check script is a module with `parse_commandline`, a `check…(db, args)` function (connection owned by the caller) and `main`; its CLI only runs when it is the started script (`abspath(PROGRAM_FILE) == @__FILE__`), and `connect.jl` is included only if `Main.OpenProduct` is not yet defined. `--apply` is passed to both; `--all` becomes `--recheck` (SIRET, limit lifted unless `--limit`) and `--all` (web-sites).
No error ends the process: every failure yields a status other than `unknown`, so the producer is not retested endlessly. Tests: none.

## OPS-D-011 — Phone normalisation

Importers of mangeons-local and the enrichers: keep digits; `0033…` → `0…`; `33` + 11 digits → `0…`; valid only with 10 digits (enrichers: also first digit 0 and second ≠ 0).
Library `getPhoneNumber`: keep digits; a `+` triggers replacement of the first three characters by `0`. Tests: none.

## OPS-D-012 — Tag bit mask

`tag` integer; bit *i* set means tag *i*: 0 `PME` (value 1), 1 `AB` (value 2), 2 `OpenProduct` member (value 4). Tests: none.

## OPS-D-013 — Enrichers and checkers: guarded update

Realises OPS-F-010 to OPS-F-012, OPS-F-014. Selection SQL excludes `status in ('hs','hors-sujet')`, requires something to fill, orders by id, applies `--limit`.
Each field is written as `field = CASE WHEN <field is empty/invalid> THEN $n ELSE field END` (Facebook, SIRET) or with a `WHERE … AND coalesce(field,'') IN ('','0')` guard (websites). Empty/invalid: text `''`/NULL, coordinates 0/NULL, postcode `<1000 or >100000`.
CSV report (separator `;`, `;` in values replaced by `,`): Facebook/websites `id;name;field;value;page|source`; SIRET `id;name;siret;siret_status;field;value`. Default files `enrichFromFacebook.csv`, `enrichFromWebsites.csv`, `checkProducersFromSiret.csv` in the current directory.
Console summary: `Results : <counts>` then `<n> producers updated.` or `Dry run: nothing written.` and the report path.

**Facebook** (`facebookPageId`): host `facebook.com` / `fb.com`; `/profile.php?id=N` → N; `/p/<name>-<digits≥6>` → digits; `/pages/<name>/<id>` → last segment; first segment in a deny-list (groups, events, share, watch, photo(s), reel(s), story.php, permalink.php, hashtag, marketplace, login, sharer(.php), plugins, tr, dialog) → none; `…-<digits≥8>` → digits; else the first segment.
Graph call: `GET v21.0/<page>?fields=id,name,about,phone,emails,website,single_line_address,location{…}` with Bearer token. Error classes: codes 190, 102, 10, 200 or permission message → fatal (stop); 4, 17, 32, 613, 80001 → rate limit (stop, retry later); 100, 803, HTTP 404 → not found (counts as a failure in a row; 3 in a row stop); other → error. `--check` queries page `facebook`, exit 0 if ok else 1.
Fill rules: phone (normalised); e-mail (lower-case, `x@y.tld`); short description = `about` first 250 chars; `website_2` = page website if empty and not Facebook/Instagram; address `street, zip city` only if empty and zip is 5 digits and (database postcode < 1000 or equal); then postcode (if <1000), city (if empty); latitude+longitude if both empty and (address or postcode ≥ 1000 known).

**Websites**: fetch with User-Agent `Mozilla/5.0 (compatible; OpenProductBot/1.0)`, 20 s time-out, redirects. Sites matching a social network (facebook, instagram, twitter, linkedin, youtube, tiktok, pinterest, google) are skipped. Pages = home + at most 2 same-domain links whose URL contains `contact|mentions|propos|nous-trouver|infos`. Extract: `mailto:` and plain e-mails (junk filtered: images, sentry, wixpress, example…), `tel:` and plain French phones, JSON-LD `PostalAddress` then street-pattern addresses. Choice: own-domain e-mail first, most frequent wins; address only if database postcode is 0 or equals the found one (then also postcode and city if empty).

**SIRET**: API `GET /search?q=<siret>&per_page=1`; up to 3 attempts, HTTP 429 → wait 2×attempt s; 400/404 or empty → not found; establishment must match the 14 digits else not found (for 9 digits the head office is used); `closed` if company or establishment state ≠ `A`. `siret_status = ok` only for active; closed, not found → `ko`; invalid length → `ko`; HTTP error → untouched. Address built as `<complement>, <number index type name>, <postcode> <commune>` in capitalised form (empty if no street). `company_infos` = API company JSON without `complements`, `finances` (`{}` if none). With `--apply` the status and infos are always written for the processed rows.
Tests: none.

## Error catalogue (messages observed in code)

| Where | Message (prefix) | Effect |
| - | - | - |
| search | `Many producers found with name|address|siret number|similar location = …` | item fails (new scripts: `ERROR <source> <key> : …`) |
| complete | `ERROR : insertProducer(…) : No coordinates found…` | item fails |
| complete | `complete() : producer.postCode is invalid : <n>` | item fails |
| importers | `SKIP:<producer>` | invalid producer, not inserted |
| Cagette | `WARNING : no coordinates for <url> (<city>)`, `Fail insert producer : …`, `ERROR cagette <key> : …`, `Can not read https://app.cagette.net/sitemap.xml`, `--only must be all, groups or vendors` | skip / abort |
| mangeons-local | `SKIP (can not read / locate) : <url>`, `ERROR mangeons-local <url> : …`, `WARNING : can not read <sitemap>` | skip |
| Facebook | `ERROR : set FACEBOOK_CLIENT_ID and FACEBOOK_CLIENT_SECRET in the environment.` | exit 1 |
| Facebook | `Rate limit reached : …`, `STOP : …`, `STOP : 3 failures in a row…` | loop stops |

## OPS-D-014 — Importer common module (`common.jl`)
Origin: DECIDED (user, 2026-11-23: "factorize code"). Status: PENDING.
Included by every importer after `connect.jl`. Provides:
- `importer_args(description; extra=...)::Dict` — ArgParse with `--dry-run`, `--limit` (Int, 0), `--delay` (Float64, 0.3); `extra` is a function that adds source-specific options.
- `importer_db(args)` — the database connection, opened on first use; `nothing` in dry-run mode.
- `http_get(url; ...)::Union{String,Nothing}` — GET with time-out 30 s, 3 retries, no exception on HTTP errors.
- `import_producers(source_name, items, parser, args; forceInsert=false)` — for each item (cut at `--limit`): `parser(item)` returns an `OpenProductProducer` or `missing`; dry-run prints it, else `insertOnDuplicateUpdate(db, producer; forceInsert)`. An exception or `id <= 0` prints `ERROR <source_name> <item> : <error>` / `Fail insert producer : <producer>`, then the loop goes on; pause `--delay` between items (none in dry-run for local files, see `delay` argument). At the end prints `<imported>/<seen> producers.` and closes the connection.
- `importer_fail(msg)` — prints `SOURCE UNAVAILABLE : <msg>` on stderr and exits 1 (source unreadable). `postcode_int32(x)` — String or integer post code to `Int32`, else `missing`.
Messages for existing scripts (`ERROR cagette …`) are kept by passing their `source_name`.
