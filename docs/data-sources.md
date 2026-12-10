# Data sources: what we use, what was measured, dead ends

Updated 27 Nov 2026. Every source in use is credited on the map or in
Settings. Measure before building on a new one (`measure-data-source`
skill).

## In use

| Source | Used for | Licence |
|---|---|---|
| OpenFreeMap tiles (OpenMapTiles schema, OpenStreetMap data) | The map; reserves, hides, place names from the tiles | ODbL |
| Mapzen Terrain Tiles (terrarium) | Contours | Open |
| Historic England, National Heritage List (ArcGIS `ZOdPfBS3aqqDYPUQ`) | Listed buildings, monuments, parks, battlefields, World Heritage Sites | OGL v3 |
| Natural England (ArcGIS `JJzESW51TqeY9uat`) | SSSI, SPA, NNR, LNR; `Ancient_Woodland_England` (field `NAME`) | OGL v3 |
| NatureScot (ArcGIS `LM9GyVFsughzHdbO`) | Scottish sites | OGL v3 |
| Natural Resources Wales (DataMap Wales WFS) | Welsh SSSI, NNR | OGL v3 |
| OS Open Names | Woods and heaths, shipped as `assets/places/os_woods.tsv.gz` | OGL v3: "Contains OS data © Crown copyright and database right 2026" |
| Wikipedia & Wikidata | Place & bird descriptions, taxonomy, wingspan, mass, habitat, conservation status (`species_traits.dart`, `server/codex/`) | CC BY-SA / CC0 |
| AVONET (Tobias et al.) | Morphological traits (body mass, wingspan) in the Codex harvester bootstrap | CC BY 4.0 |
| Xeno-canto & Wikimedia Commons audio | Reference bird calls (`reference_audio.dart`, `server/codex/`), cached locally or normalized to 64 kbps M4A | Per-file CC licences (attributed on card) |
| GBIF, iNaturalist, eBird & Birdingplaces.eu | Bird record density tiles, seasonal range previews (`range_map_preview.dart`), nearby sightings & birding spots (`nearby_birds.dart`) | Attribution; check per-dataset NC terms before commercial release |
| Self-hosted Codex server (`server/codex/`, optional LAN URL) | Cached WebP plates/thumbs, BioCLIP QA scores, semantic search, curation sync & offline packs | Self-hosted; upstream media keeps its own licence |
| Nominatim | A session's town or village | ODbL; one request a second, identifying User-Agent |
| Photon (komoot) | Map search | Public instance, light use only |
| MET Norway | Weather | CC BY 4.0 |
| Wellcome Collection IIIF (Bewick) | Engravings (switched off) | Public Domain Mark |

**Not used: RSPB data.** Their licence is non-commercial and needs written
permission for public maps. Reserves come from OpenStreetMap instead.

## Model updates (measured 23 Nov)

Each of tphakala's Hugging Face model repos carries a `models.json`
(`https://huggingface.co/<repo>/resolve/main/models.json`; a 307 redirect,
then 12–360 KB). Schema 2: per file `path`, `build`, `upstream_version`,
`variant`, `region`, `legacy`, `superseded_by` (a path), `sha256`,
`size_bytes`, `labels`, `labels_sha256`, `input`, `score_calibration`.
`lib/engine/model_updates.dart` reads them: follow `superseded_by`, else the
newest non-legacy file with the same region, variant and no-DFT-ness. The
models from GitHub (BirdNET Live 10K, geomodel) aren't checked.

Waiting on 23 Nov: BirdNET+ Global v3.0 → v3.0.1 (345 MB); BirdNET+ and
Perch v2 British Isles → build 2 (adds domestic animals; Perch rest logit
9.71 → 9.7). No Perch newer than v2. The BirdNET v3.0 preview is superseded
by BirdNET+.

Bat models (in BirdNET-Go, not here): BattyBirdNET (11 regions incl. UK;
CC BY-NC-SA) and BSG-BAT v0.21 (21 species; CC BY 4.0). Both need an
ultrasonic mic at 192 kHz or more. BirdNET-Go's own code is CC BY-NC-SA 4.0:
learn from it, don't copy it.

## Naming where a walk went (measured 22 Nov)

- **Map tiles (z14):** name reserves (park layer: RSPB Ham Wall, Shapwick
  Heath NNR, Shapwick Moor), lakes and hills. No woods: `landcover` has no
  names.
- **Nominatim reverse with `layer=natural`:** names Loxley Wood (51.134,
  -2.847), but at Ham Wall gives "South Drain". Without `layer` it gives
  the nearest road. Loxley Wood's village is Shapwick, not Ashcott.
- **Stockhill** (Mendip, near Priddy): no name in OpenStreetMap at all (17
  woods round Priddy, one named: Bendalls Grove).
- **Forestry England open data** (ArcGIS `mHXjwgl3OARRqqD4`, OGL): no layer
  names its woods. Subcompartments have no name; Ownership has legal titles
  ("CHEWTON MENDIP WALDEGRAVE"); only Recreation Points say "Stockhill 011"
  (benches, signs), and at Beechenhurst, Haldon and Wyre they say nothing
  useful. Dead end.
- **Ancient Woodland Inventory:** names LOXLEY WOOD, EARNWOOD COPSE (Wyre),
  BUDDLES WOOD; some blank. Stockhill is a plantation, not in it.
- **OS Open Names has it.** GB CSV zip 103 MB: 98,551 "Woodland Or Forest"
  names plus other landcover, as points (British National Grid) with a box.
  Stockhill (355447, 151271), Mendip Forest, Buddle's Wood, Loxley Wood
  (340879, 137501). `tool/os_woods.py` pulls out 116,244 places into
  1.9 MB. Great Britain only.

## Ancient sites (measured 22 Nov)

Historic England has 20,006 scheduled monuments; names say what they are.
Counts by word: barrow 5,487 (long barrow 373), cairn 1,574, enclosure 778,
camp 580, hillfort 370, stone circle 143, standing stone 124, henge 77,
cursus 49, stone row 10. Round Stonehenge: 109 records, mostly "Bowl barrow
230m west of…". The tiles' park layer (class `historic`) carries many of
the same sites. Calanais is in Scotland: placed by its known position.

## Sizes worth knowing

- Ancient woods per view: Mendip 62 woods / 60 KB; the Weald 1,430 / 1.3 MB.
- Cornwall's mining World Heritage Site outline is hundreds of thousands of
  pixels round at street zoom (the Falmouth slowdown).

## Station fill timings (Ed's BirdNET-Go station, 21–22 Nov 2026)

From Settings → Station history, 48 days kept.
- **A past day:** 0–2,253 calls; asked 9–262 ms, weather 12–53 ms, total
  28–303 ms. About 0.1 ms a call.
- **Today, so far** (asked again about every 10 min): ~2,000–3,000 calls
  asked in 170–740 ms. Weather once slowed to 83–225 ms, otherwise 9–112.
- **One stall:** 21:03, 34,841 ms for 2,919 calls; the next ask took
  504 ms. The station or the network, not the size.
- **Filling 39 days took 54 s:** the 1.2 s rest between days
  (`station_archive.dart`), not the station.
- So the station's own API is fast enough; a companion server isn't needed
  for speed. A time limit on one ask is worth adding.

## Bats dropped from the daily summary (measured 23 Nov 2026)

Ed's station runs two bat models, BSG-BAT v0.21 and BattyBirdNET v1.0.
Every bat detection comes back with `modelType: "bat"`. For 23 Nov the raw
detections list (`/api/v2/detections`) had 56 bat calls over four species,
but the daily summary (`/api/v2/analytics/species/daily`) listed only the
European Free-tailed Bat and dropped the Noctule, Leisler's bat and the
Common pipistrelle. The all-time summary does list them (seven bat
species), so it is the daily summary at fault, not the app. A note for the
BirdNET-Go team is with Ed.

The whole history that day was 29,068 detections back to 6 Oct, about
32 MB at 1.1 KB each; one day about 2.3 MB, a thousand detections back in
a quarter of a second. Small enough to keep in full.

So a station's plate now counts a single day from the raw detections
(`speciesOfCalls` in `station_feed.dart`), and keeps the summary only for a
week, a month or all time. The kept day (`detections.jsonl`) was already the
raw list.

## Bat plates on Commons (measured 23 Nov 2026)

The app asks Commons for `Category:<scientific name> (illustrations)`, then
the genus, then the family. Those species categories do not exist for the
bats the station hears. The plates are filed under the family, and under
the old scientific names.

- **Vespertilionidae illustrations:** 138 files. Usable old-name plates:
  Noctule (`Vespertilio noctula`, `Vesperugo noctula`), Leisler's
  (`Vesperugo leisleri`), common pipistrelle (`Vespertilio pipistrellus`),
  barbastelle (`Synotus barbastellus`), Daubenton's (`Vespertilio
  daubentonii`), serotine (`Vespertilio serotinus`). The app's scorer looks
  for the modern name, so it misses these and can pick another bat.
- **Greater horseshoe:** 17 files in its own category, including *A history
  of British mammals* (1910) and *British mammals*.
- **Rhinolophidae illustrations:** 17, including one file named for the
  lesser horseshoe.
- **Nothing whole for:** soprano and Nathusius' pipistrelles, both
  long-eared bats, Alcathoe (skulls only), European free-tailed bat.
  Molossidae illustrations (43) are other free-tailed bats, not *Tadarida
  teniotis*.

## Worldwide bird conservation sources (evaluated 7 Dec 2026)

Currently the app bundles UK Birds of Conservation Concern 5 (BoCC5) + Schedule 1 status (`lib/native/conservation_status.dart`), labelled **Conservation status**. Candidate global conservation APIs for multi-region support:

- **IUCN Red List API v4** (`api.iucnredlist.org/api/v4`, Bearer token required): Authoritative global extinction-risk categories (`CR`, `EN`, `VU`, `NT`, `LC`, `DD`), population trends, and threat assessments; requires per-server API key and attribution (best suited to the Codex server harvester or periodic static snapshots rather than direct mobile calls).
- **BirdLife International DataZone** (`datazone.birdlife.org`): Official IUCN Red List Authority for all birds (Aves, 11,000+ species), including 13,000+ Important Bird and Biodiversity Areas (IBAs / KBAs) and global migratory flyways; open download CSVs/factsheets under BirdLife terms.
- **GBIF Species API** (`api.gbif.org/v1/species/{usageKey}/iucnRedListCategory`, zero-auth REST): Exposes `iucnTaxonID` and synced Red List category directly on GBIF Backbone taxon keys we already resolve (`species_traits.dart`).
- **Wikidata `P141` / `P627`** (CC0 SPARQL / REST): Maps scientific taxon name (`P225`) directly to IUCN conservation status (`P141`) and IUCN taxon ID (`P627`) with zero API keys — can be harvested in bulk alongside morphology (`P2067` / `P2050`) into the Codex bundle for instant offline global coverage.

### Habitat Classification & Factsheets (evaluated 7 Dec 2026)

- **AVONET Habitat & Ecology (Tobias et al. 2022, CC BY 4.0 — commercial-safe with attribution):** Already used for wingspan and mass; the open Figshare CSV covers all 11,009 bird species with primary `Habitat` (`Forest`, `Woodland`, `Wetland`, `Grassland`, `Shrubland`, `Coastal`, `Human Modified`, etc.), `Habitat.Density`, `Migration`, and `Primary.Lifestyle`. Can be bundled offline directly alongside morphology in `species_traits`.
- **BirdLife International DataZone Factsheets (e.g. breeding individuals, population trends ↑/↓, IUCN Habitat Classification):** Rich per-species estimates (mature/breeding individuals + increasing/decreasing/stable trends), **but** DataZone terms restrict data to **non-commercial research, education, and conservation use** unless a written licence agreement is arranged with BirdLife International (same commercial constraint as RSPB data). Best handled via direct factsheet links or an official BirdLife/IUCN licence prior to commercial release.
