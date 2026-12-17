# Species Trait Archive & Compiler (`tool/species_data/`)

Two-stage, stdlib-only Python 3 pipeline that harvests open-science biodiversity
datasets into an immutable local archive (`data/raw/`, gitignored) and compiles
them offline into **three** queryable outputs.

## Architecture

1. **`collect_raw.py`** — Resumable downloader & cache builder (network required):
   - Saves raw upstream archives untouched into `data/raw/` and records URL,
     SHA-256 checksum, download timestamp, and licence in `data/raw/manifest.json`.
   - Fetches and caches resumable JSONL enrichment responses from the
     **GBIF Backbone API** and **Wikidata SPARQL** for the union of all 7
     model label files (BirdNET v2.4, BirdNET+ V3.0 10K/Full/UK, Google Perch v2
     Global/UK) plus bundled bat plates and curated vocal insects.

2. **`build_species_data.py`** — 100% offline compiler (zero network calls):
   - Reads only `data/raw/`, `tool/species_data/curated/vocal_insects.json`,
     `lib/engine/taxonomy_canonicalizer.dart`, `lib/native/conservation_status.dart`,
     and `assets/plates/bats/`.
   - Emits all 3 outputs into `data/raw/compiled/`:
     - **SQLite (`species.db` + `species.db.gz`)** with FTS5 (`species_fts`),
       alias resolution (`aliases`), and B-tree indexes → installed to
       `assets/data/species.db.gz` for `SpeciesTraits` in Flutter.
     - **Split JSON (`split/species_index.json.gz` + 64 CRC32 chunks `split/chunks/*.json.gz`)**
     - **Single combined JSON (`species.json` + `species.json.gz`)**

## Sources & Licences

- **BirdNET / BirdNET+ V3.0 / Perch v2 Labels**: Apache-2.0 / CC BY-SA 4.0 / CC BY-NC-SA 4.0
- **AVONET** (Tobias et al. 2022, Figshare 34480856): CC BY 4.0
- **EltonTraits 1.0** (Wilman et al. 2014, Figshare 5631081 / 5631084): CC BY 4.0
- **AmphiBIO v1** (Oliveira et al. 2017, Figshare 8828578; Santini et al. 2018 allometry): CC BY 4.0
- **AnimalTraits** (Herberstein et al. 2022): CC BY 4.0
- **Amniote Life History Database** (Myhrvold et al. 2015, Figshare 3563457): CC BY 4.0
- **GBIF Backbone Taxonomy & Occurrences**: CC0 / CC BY (GBIF)
- **Wikidata**: CC0
- **Curated UK/EU Vocal Insects**: literature medians (`tool/species_data/curated/vocal_insects.json`)

- **Unified Raw Artwork (`data/raw/artwork/`, synced by `sync_artwork.py`):**
  - `fugleramme/` — clean `.git`-free mirror of upstream `arnegiacomo/fugleramme` `assets/` (backed by shallow sparse checkout `.fugleramme_git/` or `--http` fallback).
  - `Dr_Rose_Pipistrelle/artwork/` — our original bat artwork and cleaned bird plates (`plates/{birds,bats,perches}/`, `animated/{birds,bats}/`, `ATTRIBUTION.md`, `species_meta.json`, and `manifest.json`).
  - `custom/` — drop-in directory for future custom/non-Fugleramme species artwork.

## Usage

```bash
# 1. Fetch bulk archives + API enrichment caches into data/raw/
python3 tool/species_data/collect_raw.py --source bulk
python3 tool/species_data/collect_raw.py --source artwork   # Fugleramme + Dr_Rose_Pipistrelle + custom
python3 tool/species_data/collect_raw.py --source gbif
python3 tool/species_data/collect_raw.py --source wikidata

# Or sync artwork collections directly (use --local-only to skip git/HTTP pull):
python3 tool/species_data/sync_artwork.py
python3 tool/species_data/sync_artwork.py --local-only

# 2. Recompile all 3 outputs offline & install assets/data/species.db.gz
python3 tool/species_data/build_species_data.py

# 3. Explore & query the SQLite database locally (read-only web UI)
python3 tool/species_data/explore_db.py --port 8765
```

Then open [http://127.0.0.1:8765](http://127.0.0.1:8765) (or pass `--open`).

## Future Extensions

Because `data/raw/` retains the full untouched upstream tables and JSONL caches,
it can be rsynced to the Unraid Codex server (`server/codex/`), compiled into
SQLite/Postgres/Parquet, or extended with a Phase 2 Wikipedia + Antigravity/Gemini
field-guide editorial layer (`How to identify`, `Did you know?`, `Behaviour`,
`Discovery history`) without re-downloading source datasets.
