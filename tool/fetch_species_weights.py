#!/usr/bin/env python3
"""DEPRECATED: Superseded by `tool/species_data/collect_raw.py` +
`tool/species_data/build_species_data.py`, which archive raw datasets in
`data/raw/` and compile SQLite (`assets/data/species.db.gz`), Split JSON,
and single JSON across all acoustic models, mammals, amphibians, and insects.

Fetch bird and bat body masses (in grams) from open ecological datasets
and bundle a compact offline lookup table at `assets/data/species_weights.json`.

Sources (merged best-effort, highest priority first):
1. AVONET (Tobias et al. 2022, Figshare) — ~11,009 bird species across
   BirdLife, eBird/Clements, and BirdTree taxonomies (`Mass` in grams).
2. EltonTraits 1.0 (Wilman et al. 2014, Figshare) — `BirdFuncDat.txt` (~9,993
   birds) and `MamFuncDat.txt` (~5,400 mammals incl. bats) (`BodyMass-Value`).
3. Wikidata SPARQL (`P225` taxon name -> `P2067` SI mass in kg) — fills any
   remaining BirdNET species missing from AVONET + EltonTraits.

Stdlib only (no third-party packages required). Run from the repo root:
    python3 tool/fetch_species_weights.py
"""

from __future__ import annotations

import argparse
import csv
import io
import json
import os
import re
import ssl
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
import zipfile
from pathlib import Path

USER_AGENT = "birdsongs.ai-weight-builder/1.0 (https://github.com/dopeytree/birdsongs.ai)"

BNL_COMMIT = "02bd0150b66fbf07f6c91d99802975822dd4d9fc"
BIRDNET_LABEL_URLS = [
    f"https://raw.githubusercontent.com/birdnet-team/birdnet-live-app/{BNL_COMMIT}/assets/models/BirdNET%2B_V3.0_Global_10K_FP16_BNL_Labels.csv",
    "https://huggingface.co/tphakala/BirdNET-Plus-V3.0/resolve/main/full/birdnet-plus-v3.0-labels-b1.txt",
]

# Figshare supplementary files:
# AVONET Supplementary dataset 1 (Excel workbook covering BirdLife, eBird, BirdTree)
AVONET_URLS = [
    "https://ndownloader.figshare.com/files/34480856",
    "https://figshare.com/ndownloader/files/34480856",
]
# AVONET sometimes updates to v2 or zip — individual CSV mirrors on Figshare:
AVONET_ALT_CSV_URLS = [
    "https://figshare.com/ndownloader/files/34480865",  # AVONET1_BirdLife.csv (supplementary)
    "https://figshare.com/ndownloader/files/34480868",  # AVONET2_eBird.csv
    "https://figshare.com/ndownloader/files/34480871",  # AVONET3_BirdTree.csv
]

ELTON_BIRD_URLS = [
    "https://ndownloader.figshare.com/files/5631081",
    "https://figshare.com/ndownloader/files/5631081",
]
ELTON_MAM_URLS = [
    "https://ndownloader.figshare.com/files/5631084",
    "https://figshare.com/ndownloader/files/5631084",
]

WIKIDATA_SPARQL_URL = "https://query.wikidata.org/sparql"

SCI_RE = re.compile(r"^([A-Z][a-zA-Z-]+)\s+([a-z][a-z-]+)(?:\s+[a-z][a-z-]+)?$")


def clean_sci(raw: str) -> str | None:
    s = " ".join(raw.replace("_", " ").strip().split())
    m = SCI_RE.match(s)
    if not m:
        return None
    return f"{m.group(1)} {m.group(2)}"


def parse_positive_mass(val: object) -> float | None:
    if val is None:
        return None
    if isinstance(val, (int, float)):
        v = float(val)
    else:
        s = str(val).strip()
        if not s or s.upper() in {"NA", "NAN", "NULL", "NONE", "-999", "-999.0"}:
            return None
        try:
            v = float(s)
        except ValueError:
            return None
    if not (0.5 < v <= 200000.0):
        return None
    return round(v, 1) if v < 100.0 else float(round(v))


def fetch_bytes(url: str, *, timeout: int = 60, headers: dict[str, str] | None = None) -> bytes:
    req_headers = {"User-Agent": USER_AGENT}
    if headers:
        req_headers.update(headers)
    req = urllib.request.Request(url, headers=req_headers)
    ctx = ssl.create_default_context()
    with urllib.request.urlopen(req, timeout=timeout, context=ctx) as resp:
        return resp.read()


def fetch_first_ok(urls: list[str], label: str, *, timeout: int = 90) -> bytes | None:
    for u in urls:
        try:
            print(f"[{label}] Downloading {u} ...", flush=True)
            data = fetch_bytes(u, timeout=timeout)
            print(f"[{label}] Downloaded {len(data):,} bytes", flush=True)
            return data
        except Exception as exc:
            print(f"[{label}] Failed ({u}): {exc}", file=sys.stderr, flush=True)
    return None


def parse_birdnet_labels() -> set[str]:
    scis: set[str] = set()
    for u in BIRDNET_LABEL_URLS:
        try:
            print(f"[labels] Downloading {u} ...", flush=True)
            text = fetch_bytes(u, timeout=45).decode("utf-8", errors="replace")
            if u.endswith(".csv"):
                first_line = next((ln for ln in text.splitlines() if ln.strip()), "")
                delim = ";" if ";" in first_line else ("\t" if "\t" in first_line else ",")
                reader = csv.reader(io.StringIO(text), delimiter=delim)
                first_row = next(reader, None)
                sci_idx = 1
                if first_row:
                    is_header = any(
                        any(tok in col.lower() for tok in ("sci", "species", "name"))
                        for col in first_row
                    )
                    if is_header:
                        for idx, col in enumerate(first_row):
                            if "sci" in col.lower():
                                sci_idx = idx
                                break
                    else:
                        if clean_sci(first_row[0]) is not None:
                            sci_idx = 0
                        if len(first_row) > sci_idx:
                            sci = clean_sci(first_row[sci_idx])
                            if sci:
                                scis.add(sci)
                for row in reader:
                    if len(row) > sci_idx:
                        sci = clean_sci(row[sci_idx])
                        if sci:
                            scis.add(sci)
            else:
                for line in text.splitlines():
                    line = line.strip()
                    if not line:
                        continue
                    # Formats like "Asio flammeus_Short-eared Owl" or "0;Asio flammeus;Short-eared Owl"
                    part = line.split(";")[1] if ";" in line else line.split("_")[0]
                    sci = clean_sci(part)
                    if sci:
                        scis.add(sci)
            print(f"[labels] Total distinct species collected so far: {len(scis):,}", flush=True)
        except Exception as exc:
            print(f"[labels] Failed ({u}): {exc}", file=sys.stderr, flush=True)
    return scis


def col_letters_to_index(ref: str) -> int:
    col = 0
    for ch in ref:
        if "A" <= ch <= "Z":
            col = col * 26 + (ord(ch) - ord("A") + 1)
        elif "a" <= ch <= "z":
            col = col * 26 + (ord(ch) - ord("a") + 1)
        else:
            break
    return col - 1


def parse_xlsx_masses(xlsx_bytes: bytes) -> dict[str, float]:
    out: dict[str, float] = {}
    with zipfile.ZipFile(io.BytesIO(xlsx_bytes)) as zf:
        shared: list[str] = []
        if "xl/sharedStrings.xml" in zf.namelist():
            root = ET.fromstring(zf.read("xl/sharedStrings.xml"))
            ns = "{http://schemas.openxmlformats.org/spreadsheetml/2006/main}"
            for si in root.findall(f"{ns}si"):
                parts = [t.text or "" for t in si.iter(f"{ns}t")]
                shared.append("".join(parts))

        # Parse workbook sheet names so we hit AVONET1 / AVONET2 / AVONET3 sheets.
        sheet_paths: list[str] = []
        if "xl/workbook.xml" in zf.namelist() and "xl/_rels/workbook.xml.rels" in zf.namelist():
            wb_root = ET.fromstring(zf.read("xl/workbook.xml"))
            rels_root = ET.fromstring(zf.read("xl/_rels/workbook.xml.rels"))
            rel_map: dict[str, str] = {}
            for rel in rels_root:
                rid = rel.attrib.get("Id", "")
                target = rel.attrib.get("Target", "").lstrip("/")
                if not target.startswith("xl/"):
                    target = f"xl/{target}"
                rel_map[rid] = target
            wb_ns = "{http://schemas.openxmlformats.org/spreadsheetml/2006/main}"
            r_ns = "{http://schemas.openxmlformats.org/officeDocument/2006/relationships}"
            for sh in wb_root.iter(f"{wb_ns}sheet"):
                name = sh.attrib.get("name", "")
                rid = sh.attrib.get(f"{r_ns}id", "")
                path = rel_map.get(rid)
                if path and "avonet" in name.lower() and path in zf.namelist():
                    sheet_paths.append(path)

        if not sheet_paths:
            sheet_paths = sorted(
                n for n in zf.namelist() if n.startswith("xl/worksheets/sheet") and n.endswith(".xml")
            )

        ns = "{http://schemas.openxmlformats.org/spreadsheetml/2006/main}"
        for spath in sheet_paths:
            headers: dict[int, str] = {}
            species_cols: list[int] = []
            mass_col: int | None = None
            with zf.open(spath) as f:
                for event, elem in ET.iterparse(f, events=("end",)):
                    if elem.tag != f"{ns}row":
                        continue
                    row_vals: dict[int, str] = {}
                    for c in elem.findall(f"{ns}c"):
                        ref = c.attrib.get("r", "")
                        col_idx = col_letters_to_index(ref) if ref else len(row_vals)
                        ctype = c.attrib.get("t", "")
                        v_elem = c.find(f"{ns}v")
                        if v_elem is None or v_elem.text is None:
                            is_elem = c.find(f"{ns}is")
                            if is_elem is not None:
                                row_vals[col_idx] = "".join(t.text or "" for t in is_elem.iter(f"{ns}t"))
                            continue
                        raw_v = v_elem.text
                        if ctype == "s":
                            try:
                                row_vals[col_idx] = shared[int(raw_v)]
                            except (ValueError, IndexError):
                                pass
                        else:
                            row_vals[col_idx] = raw_v

                    if not headers:
                        for idx, name in row_vals.items():
                            low = name.strip().lower()
                            headers[idx] = low
                            if low.startswith("species") or low in {"scientific", "binomial"}:
                                species_cols.append(idx)
                            elif low == "mass":
                                mass_col = idx
                    elif mass_col is not None and species_cols:
                        mass = parse_positive_mass(row_vals.get(mass_col))
                        if mass is not None:
                            for scol in species_cols:
                                raw_name = row_vals.get(scol, "")
                                sci = clean_sci(raw_name)
                                if sci and sci not in out:
                                    out[sci] = mass
                    elem.clear()
    return out


def parse_avonet_csv(csv_bytes: bytes) -> dict[str, float]:
    out: dict[str, float] = {}
    text = csv_bytes.decode("utf-8", errors="replace")
    reader = csv.DictReader(io.StringIO(text))
    if not reader.fieldnames:
        return out
    species_fields = [
        f for f in reader.fieldnames
        if f and (f.strip().lower().startswith("species") or f.strip().lower() in {"scientific", "binomial"})
    ]
    mass_field = next((f for f in reader.fieldnames if f and f.strip().lower() == "mass"), None)
    if not mass_field or not species_fields:
        return out
    for row in reader:
        mass = parse_positive_mass(row.get(mass_field))
        if mass is None:
            continue
        for sf in species_fields:
            sci = clean_sci(row.get(sf) or "")
            if sci and sci not in out:
                out[sci] = mass
    return out


def fetch_avonet() -> dict[str, float]:
    out: dict[str, float] = {}
    raw = fetch_first_ok(AVONET_URLS, "avonet", timeout=120)
    if raw:
        # Handle ZIP containing XLSX/CSVs or direct XLSX
        if raw[:2] == b"PK":
            try:
                with zipfile.ZipFile(io.BytesIO(raw)) as zf:
                    names = zf.namelist()
                    if any(n.endswith(".xml") and "xl/" in n for n in names):
                        out.update(parse_xlsx_masses(raw))
                    else:
                        for n in names:
                            if n.lower().endswith(".csv"):
                                out.update(parse_avonet_csv(zf.read(n)))
                            elif n.lower().endswith(".xlsx"):
                                out.update(parse_xlsx_masses(zf.read(n)))
            except Exception as exc:
                print(f"[avonet] Failed reading ZIP/XLSX: {exc}", file=sys.stderr, flush=True)
        else:
            out.update(parse_avonet_csv(raw))

    if len(out) < 5000:
        for url in AVONET_ALT_CSV_URLS:
            try:
                print(f"[avonet-csv] Downloading {url} ...", flush=True)
                data = fetch_bytes(url, timeout=90)
                parsed = parse_avonet_csv(data)
                for k, v in parsed.items():
                    out.setdefault(k, v)
                print(f"[avonet-csv] Parsed {len(parsed):,} entries (total AVONET: {len(out):,})", flush=True)
            except Exception as exc:
                print(f"[avonet-csv] Failed ({url}): {exc}", file=sys.stderr, flush=True)
    return out


def parse_eltontraits_tsv(tsv_bytes: bytes) -> dict[str, float]:
    out: dict[str, float] = {}
    text = tsv_bytes.decode("utf-8", errors="replace")
    reader = csv.DictReader(io.StringIO(text), delimiter="\t")
    if not reader.fieldnames:
        return out
    sci_field = next((f for f in reader.fieldnames if f and f.strip().lower() == "scientific"), None)
    mass_field = next((f for f in reader.fieldnames if f and f.strip().lower() == "bodymass-value"), None)
    if not sci_field or not mass_field:
        return out
    for row in reader:
        sci = clean_sci(row.get(sci_field) or "")
        mass = parse_positive_mass(row.get(mass_field))
        if sci and mass is not None and sci not in out:
            out[sci] = mass
    return out


def fetch_eltontraits(urls: list[str], label: str) -> dict[str, float]:
    raw = fetch_first_ok(urls, label, timeout=90)
    if not raw:
        return {}
    return parse_eltontraits_tsv(raw)


def fetch_wikidata_batch(scis: list[str]) -> dict[str, float]:
    values = " ".join('"' + s.replace("\\", "").replace('"', "") + '"' for s in scis)
    sparql = f"""
SELECT ?sci (SAMPLE(?massKg) AS ?mass)
WHERE {{
  VALUES ?sci {{ {values} }}
  ?item wdt:P225 ?sci .
  ?item p:P2067/psn:P2067/wikibase:quantityAmount ?massKg .
}}
GROUP BY ?sci
"""
    params = urllib.parse.urlencode({"format": "json", "query": sparql})
    url = f"{WIKIDATA_SPARQL_URL}?{params}"
    raw = fetch_bytes(
        url,
        timeout=35,
        headers={"Accept": "application/sparql-results+json"},
    )
    payload = json.loads(raw.decode("utf-8"))
    bindings = payload.get("results", {}).get("bindings", [])
    out: dict[str, float] = {}
    for row in bindings:
        sci_raw = row.get("sci", {}).get("value")
        mass_raw = row.get("mass", {}).get("value")
        if not isinstance(sci_raw, str) or not isinstance(mass_raw, str):
            continue
        sci = clean_sci(sci_raw)
        try:
            mass_g = parse_positive_mass(float(mass_raw) * 1000.0)
        except ValueError:
            mass_g = None
        if sci and mass_g is not None:
            out[sci] = mass_g
    return out


def fetch_wikidata_missing(missing_scis: list[str], *, batch_size: int = 80, max_batches: int = 35) -> dict[str, float]:
    out: dict[str, float] = {}
    total_batches = min((len(missing_scis) + batch_size - 1) // batch_size, max_batches)
    if total_batches == 0:
        return out
    print(f"[wikidata] Querying {min(len(missing_scis), total_batches * batch_size):,} missing BirdNET species across {total_batches} batches ...", flush=True)
    for idx in range(total_batches):
        batch = missing_scis[idx * batch_size : (idx + 1) * batch_size]
        try:
            hits = fetch_wikidata_batch(batch)
            out.update(hits)
            print(f"[wikidata] Batch {idx + 1}/{total_batches}: +{len(hits)} weights (total +{len(out)})", flush=True)
        except Exception as exc:
            print(f"[wikidata] Batch {idx + 1}/{total_batches} failed: {exc}", file=sys.stderr, flush=True)
        time.sleep(0.35)
    return out


def main() -> int:
    parser = argparse.ArgumentParser(description="Build assets/data/species_weights.json")
    parser.add_argument("--out", default="assets/data/species_weights.json", help="Output JSON path")
    parser.add_argument("--skip-wikidata", action="store_true", help="Skip Wikidata SPARQL fallback")
    parser.add_argument("--max-wiki-batches", type=int, default=35, help="Max Wikidata batches of 80 species")
    parser.add_argument("--min-species", type=int, default=8000, help="Minimum merged species required to overwrite output")
    parser.add_argument("--allow-partial", action="store_true", help="Allow writing output below --min-species or without AVONET")
    args = parser.parse_args()

    birdnet_scis = parse_birdnet_labels()
    avonet = fetch_avonet()
    print(f"[avonet] Covered {len(avonet):,} scientific names", flush=True)

    elton_birds = fetch_eltontraits(ELTON_BIRD_URLS, "elton-birds")
    print(f"[elton-birds] Covered {len(elton_birds):,} species", flush=True)

    elton_mam = fetch_eltontraits(ELTON_MAM_URLS, "elton-mammals")
    print(f"[elton-mammals] Covered {len(elton_mam):,} species", flush=True)

    merged: dict[str, float] = {}
    for sci, m in elton_mam.items():
        merged[sci] = m
    for sci, m in elton_birds.items():
        merged[sci] = m
    for sci, m in avonet.items():
        merged[sci] = m  # AVONET takes precedence for birds

    wiki_added: dict[str, float] = {}
    if not args.skip_wikidata and birdnet_scis:
        missing = sorted(s for s in birdnet_scis if s not in merged)
        print(f"[merge] BirdNET species missing before Wikidata: {len(missing):,}/{len(birdnet_scis):,}", flush=True)
        wiki_added = fetch_wikidata_missing(missing, max_batches=args.max_wiki_batches)
        for sci, m in wiki_added.items():
            merged.setdefault(sci, m)

    if not merged:
        print("Error: no species weights were harvested from any source.", file=sys.stderr)
        return 1
    if not args.allow_partial and (not avonet or len(merged) < args.min_species):
        print(
            f"Error: refusing to overwrite {args.out} with partial harvest "
            f"({len(merged):,} species, AVONET {len(avonet):,}; "
            "pass --allow-partial to force).",
            file=sys.stderr,
        )
        return 1

    out_path = Path(args.out)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    sorted_merged = {k: merged[k] for k in sorted(merged)}
    tmp_path = out_path.with_suffix(out_path.suffix + ".tmp")
    tmp_path.write_text(json.dumps(sorted_merged, separators=(",", ":")) + "\n", encoding="utf-8")
    os.replace(tmp_path, out_path)

    size_kb = out_path.stat().st_size / 1024.0
    print("\n--- Summary ---", flush=True)
    print(f"Total species written : {len(sorted_merged):,}", flush=True)
    print(f"AVONET entries        : {len(avonet):,}", flush=True)
    print(f"EltonTraits birds     : {len(elton_birds):,}", flush=True)
    print(f"EltonTraits mammals   : {len(elton_mam):,}", flush=True)
    print(f"Wikidata additions    : {len(wiki_added):,}", flush=True)
    if birdnet_scis:
        covered_bn = sum(1 for s in birdnet_scis if s in sorted_merged)
        pct = (covered_bn / len(birdnet_scis)) * 100.0
        print(f"BirdNET label coverage: {covered_bn:,}/{len(birdnet_scis):,} ({pct:.1f}%)", flush=True)
    print(f"Output file           : {out_path} ({size_kb:.1f} KB)", flush=True)
    for sample in ("Asio flammeus", "Erithacus rubecula", "Cyanocitta cristata", "Pipistrellus pipistrellus"):
        print(f"  {sample:28s} -> {sorted_merged.get(sample, 'MISSING')}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
