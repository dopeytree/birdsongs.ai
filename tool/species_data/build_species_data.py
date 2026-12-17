#!/usr/bin/env python3
"""Compile archived local datasets in `data/raw/` into 3 clean outputs (zero network calls):

1. SQLite (`species.db` + `species.db.gz`) with FTS5 -> installed to `assets/data/species.db.gz`
2. Split JSON (`split/species_index.json.gz` + 64 CRC32 chunks `split/chunks/*.json.gz`)
3. Single combined JSON (`species.json` + `species.json.gz`)

Stdlib Python 3 only (requires zero third-party packages). Run from repo root:
    python3 tool/species_data/build_species_data.py
"""

from __future__ import annotations

import argparse
import csv
import gzip
import html
import io
import json
import math
import os
import re
import shutil
import sqlite3
import statistics
import sys
import xml.etree.ElementTree as ET
import zipfile
import zlib
from collections import defaultdict
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

SCI_RE = re.compile(r"^([A-Z][a-z-]+)\s+([a-z][a-z-]+)(?:\s+[a-z][a-z-]+)?$")
NON_BIOLOGICAL_FIRST_WORDS = {"Human", "Noise", "Environmental", "Engine", "Power", "Vehicle", "Gunshot", "Fireworks"}
BAT_FILENAME_RE = re.compile(r"\(([a-z0-9]+_[a-z0-9-]+)\)")

IUCN_QID_TO_CODE = {
    "Q219127": ("CR", 5),
    "Q11394": ("EN", 4),
    "Q278113": ("VU", 3),
    "Q719675": ("NT", 2),
    "Q211005": ("LC", 1),
}

CRITICAL_SPECIES = (
    "Astur gentilis",
    "Coloeus monedula",
    "Bufo bufo",
    "Thinornis dubius",
    "Ardea ibis",
    "Erithacus rubecula",
    "Pipistrellus pipistrellus",
    "Vulpes vulpes",
    "Apis mellifera",
)

MODEL_FILE_MAP = [
    ("bnl-v3-10k", "bnl_v3_10k_labels.csv"),
    ("plus-v3-uk", "birdnet_plus_v3.0_british-isles_labels.txt"),
    ("plus-v3-global", "birdnet_plus_v3.0_labels.txt"),
    ("v3-preview-uk", "birdnet_v3.0_preview_british-isles_labels.txt"),
    ("perch-v2-uk", "perch_v2_british-isles_labels.txt"),
    ("perch-v2-global", "perch_v2_labels.txt"),
    ("birdnet-v24", "birdnet_v2.4_labels.txt"),
]


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")


def clean_sci(raw: object) -> str | None:
    if not isinstance(raw, str):
        raw = str(raw or "")
    s = " ".join(raw.strip().split())
    m = SCI_RE.match(s)
    if not m:
        return None
    if m.group(1) in NON_BIOLOGICAL_FIRST_WORDS:
        return None
    return f"{m.group(1)} {m.group(2)}"


def parse_float(val: object, *, lo: float | None = None, hi: float | None = None) -> float | None:
    if val is None:
        return None
    if isinstance(val, (int, float)):
        v = float(val)
    else:
        s = str(val).strip()
        if not s or s.upper() in {"NA", "NAN", "NULL", "NONE", "-999", "-999.0", "-999.00"}:
            return None
        try:
            v = float(s)
        except ValueError:
            return None
    if not math.isfinite(v) or v == -999.0:
        return None
    if lo is not None and v < lo:
        return None
    if hi is not None and v > hi:
        return None
    return v


def round_mass(v: float) -> float:
    if v < 0.1:
        return round(v, 4)
    if v < 10.0:
        return round(v, 2)
    if v < 200.0:
        return round(v, 1)
    return float(round(v))


def parse_mass(val: object, *, cls_hint: str | None = None, is_wikidata: bool = False) -> float | None:
    lo, hi = 0.002, 200_000_000.0
    if is_wikidata:
        if cls_hint == "Aves":
            lo, hi = 1.5, 160_000.0
        elif cls_hint == "Amphibia":
            lo, hi = 0.1, 60_000.0
        elif cls_hint == "Insecta":
            lo, hi = 0.002, 200.0
        elif cls_hint == "Mammalia":
            lo, hi = 1.5, 200_000_000.0
    v = parse_float(val, lo=lo, hi=hi)
    return round_mass(v) if v is not None else None


def atomic_write_bytes(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f".{path.name}.tmp.{os.getpid()}")
    tmp.write_bytes(data)
    os.replace(tmp, path)


def gzip_bytes(raw: bytes) -> bytes:
    buf = io.BytesIO()
    with gzip.GzipFile(fileobj=buf, mode="wb", compresslevel=9, mtime=0) as gz:
        gz.write(raw)
    return buf.getvalue()


def slugify_sci(sci: str) -> str:
    return re.sub(r"[^a-z0-9]+", "-", sci.lower()).strip("-")


# ---- Dart source parsers (single source of truth) ----------------------------


def parse_dart_string_map(text: str, const_name: str) -> dict[str, str]:
    m = re.search(rf"{re.escape(const_name)}\s*=\s*\{{(.*?)\}};", text, re.DOTALL)
    if not m:
        return {}
    return dict(re.findall(r"'([^']+)'\s*:\s*'([^']+)'", m.group(1)))


def parse_dart_string_set(text: str, const_name: str) -> set[str]:
    m = re.search(rf"{re.escape(const_name)}\s*=\s*\{{(.*?)\}};", text, re.DOTALL)
    if not m:
        return set()
    return set(re.findall(r"'([^']+)'", m.group(1)))


def load_dart_taxonomy_and_conservation(repo_root: Path) -> dict[str, Any]:
    tax_path = repo_root / "lib" / "engine" / "taxonomy_canonicalizer.dart"
    tax_text = tax_path.read_text(encoding="utf-8") if tax_path.exists() else ""
    v3_to_legacy = parse_dart_string_map(tax_text, "v3ToLegacy")
    legacy_to_canonical = parse_dart_string_map(tax_text, "legacyToCanonical")

    cons_path = repo_root / "lib" / "native" / "conservation_status.dart"
    cons_text = cons_path.read_text(encoding="utf-8") if cons_path.exists() else ""
    cons_synonyms = parse_dart_string_map(cons_text, "_conservationSynonyms")
    bocc_red = parse_dart_string_set(cons_text, "ukBocc5Red")
    bocc_amber = parse_dart_string_set(cons_text, "ukBocc5Amber")
    sch1 = parse_dart_string_set(cons_text, "ukSchedule1Species")
    farmland = parse_dart_string_set(cons_text, "_farmlandGuild")
    woodland = parse_dart_string_set(cons_text, "_woodlandGuild")
    wetland = parse_dart_string_set(cons_text, "_wetlandGuild")

    return {
        "v3_to_legacy": v3_to_legacy,
        "legacy_to_canonical": legacy_to_canonical,
        "cons_synonyms": cons_synonyms,
        "bocc_red": bocc_red,
        "bocc_amber": bocc_amber,
        "sch1": sch1,
        "guilds": {"farmland": farmland, "woodland": woodland, "wetland": wetland},
    }


# ---- Label & media metadata loaders ------------------------------------------


def parse_label_file(path: Path) -> tuple[set[str], dict[str, str]]:
    """Return (set of valid biological binomials, map of sci -> English common name)."""
    scis: set[str] = set()
    commons: dict[str, str] = {}
    if not path.exists():
        return scis, commons

    text = path.read_text(encoding="utf-8", errors="replace")
    if path.suffix.lower() == ".csv":
        first_line = next((ln for ln in text.splitlines() if ln.strip()), "")
        delim = ";" if ";" in first_line else ("\t" if "\t" in first_line else ",")
        reader = csv.reader(io.StringIO(text), delimiter=delim)
        first_row = next(reader, None)
        sci_idx, com_idx = 1, 2
        rows: list[list[str]] = []
        if first_row:
            is_header = any(any(tok in col.lower() for tok in ("sci", "species", "name")) for col in first_row)
            if is_header:
                for idx, col in enumerate(first_row):
                    low = col.strip().lower()
                    if "sci" in low:
                        sci_idx = idx
                    elif "com" in low or "eng" in low:
                        com_idx = idx
            else:
                if clean_sci(first_row[0]) is not None:
                    sci_idx, com_idx = 0, 1
                rows.append(first_row)
        rows.extend(reader)
        for row in rows:
            if len(row) <= sci_idx:
                continue
            sci = clean_sci(row[sci_idx])
            if sci:
                scis.add(sci)
                if len(row) > com_idx:
                    com = row[com_idx].strip()
                    if com and com != sci:
                        commons.setdefault(sci, com)
    else:
        for line in text.splitlines():
            line = line.strip()
            if not line:
                continue
            if ";" in line:
                parts = line.split(";")
                sci = clean_sci(parts[1] if len(parts) > 1 else parts[0])
                com = parts[2].strip() if len(parts) > 2 else ""
            elif "_" in line:
                parts = line.split("_", 1)
                if " " in parts[0]:
                    sci = clean_sci(parts[0])
                    com = parts[1].strip() if len(parts) > 1 else ""
                else:
                    sci = None
                    com = ""
            else:
                sci = clean_sci(line)
                com = ""
            if sci:
                scis.add(sci)
                if com and com != sci:
                    commons.setdefault(sci, com)
    return scis, commons


def load_fugleramme_meta(raw_dir: Path) -> tuple[set[str], dict[str, str]]:
    slugs: set[str] = set()
    aliases: dict[str, str] = {}
    mpath = raw_dir / "labels" / "fugleramme_manifest.json"
    if mpath.exists():
        try:
            m = json.loads(mpath.read_text(encoding="utf-8"))
            if isinstance(m, dict):
                # Supports dict of {"birds/passeriformes/...": ...} or {"genus-species": [...]}
                for k, v in m.items():
                    if isinstance(k, str):
                        stem = Path(k).stem.lower()
                        base = re.sub(r"-\d+$", "", stem)
                        if "-" in base:
                            slugs.add(base)
                    if isinstance(v, list):
                        for item in v:
                            if isinstance(item, str):
                                stem = Path(item).stem.lower()
                                base = re.sub(r"-\d+$", "", stem)
                                if "-" in base:
                                    slugs.add(base)
        except Exception:
            pass
    apath = raw_dir / "labels" / "fugleramme_aliases.json"
    if apath.exists():
        try:
            a = json.loads(apath.read_text(encoding="utf-8"))
            if isinstance(a, dict):
                for k, v in a.items():
                    ks = clean_sci(k)
                    vs = clean_sci(v)
                    if ks and vs and ks != vs:
                        aliases[ks] = vs
        except Exception:
            pass
    return slugs, aliases


def load_bundled_bat_scis(repo_root: Path) -> set[str]:
    out: set[str] = set()
    bats_dir = repo_root / "assets" / "plates" / "bats"
    if bats_dir.exists():
        for p in bats_dir.iterdir():
            m = BAT_FILENAME_RE.search(p.name.lower())
            if m:
                sci = clean_sci(m.group(1).replace("_", " ").capitalize())
                if sci:
                    out.add(sci)
    return out


# ---- Trait repository accessors ----------------------------------------------


def ensure_entry(store: dict[str, dict[str, Any]], sci: str) -> dict[str, Any]:
    rec = store.get(sci)
    if rec is None:
        rec = {}
        store[sci] = rec
    return rec


def set_if_absent(d: dict[str, Any], key: str, val: Any) -> None:
    if val is None or val == "":
        return
    if key not in d or d[key] is None or d[key] == "":
        d[key] = val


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


def _parse_avonet_row(row_dict: dict[str, str], species_cols: list[str], order_cols: list[str], family_cols: list[str]) -> tuple[list[str], dict[str, Any]]:
    scis: list[str] = []
    for col in species_cols:
        s = clean_sci(row_dict.get(col, ""))
        if s and s not in scis:
            scis.append(s)
    if not scis:
        return [], {}

    mig_raw = parse_float(row_dict.get("Migration"), lo=1, hi=3)
    mig_map = {1: "sedentary", 2: "partial", 3: "migratory"}
    mig = mig_map.get(int(round(mig_raw))) if mig_raw is not None else None
    hab_den = parse_float(row_dict.get("Habitat.Density"), lo=1, hi=3)

    data = {
        "cls": "Aves",
        "ord": next((row_dict.get(c, "").strip() for c in order_cols if row_dict.get(c, "").strip()), None),
        "fam": next((row_dict.get(c, "").strip() for c in family_cols if row_dict.get(c, "").strip()), None),
        "mass": parse_mass(row_dict.get("Mass"), cls_hint="Aves"),
        "wing": parse_float(row_dict.get("Wing.Length"), lo=5.0, hi=1500.0),
        "beak": parse_float(row_dict.get("Beak.Length_Culmen"), lo=1.0, hi=500.0),
        "tail": parse_float(row_dict.get("Tail.Length"), lo=5.0, hi=1500.0),
        "tarsus": parse_float(row_dict.get("Tarsus.Length"), lo=1.0, hi=600.0),
        "hwi": parse_float(row_dict.get("Hand-Wing.Index"), lo=0.0, hi=100.0),
        "hab": (row_dict.get("Habitat") or "").strip() or None,
        "habDen": int(round(hab_den)) if hab_den is not None else None,
        "mig": mig,
        "diet": (row_dict.get("Trophic.Niche") or row_dict.get("Trophic.Level") or "").strip() or None,
        "life": (row_dict.get("Primary.Lifestyle") or "").strip() or None,
    }
    return scis, {k: (round(v, 1) if k in ("wing", "beak", "tail", "tarsus", "hwi") and isinstance(v, float) else v) for k, v in data.items() if v is not None}


def parse_avonet(raw_dir: Path) -> tuple[dict[str, dict[str, Any]], dict[str, str]]:
    traits: dict[str, dict[str, Any]] = {}
    crosswalk_aliases: dict[str, str] = {}
    avonet_dir = raw_dir / "avonet"
    xlsx_path = avonet_dir / "AVONET_Supplementary_dataset_1.xlsx"

    def ingest_row(row_dict: dict[str, str], headers: list[str], *, is_crosswalk: bool = False) -> None:
        species_cols = [h for h in headers if h.lower().startswith("species") or h.lower() in {"scientific", "binomial"}]
        if is_crosswalk:
            # Map BirdLife/BirdTree -> eBird when crosswalk sheet has multiple Species* columns.
            names = [clean_sci(row_dict.get(c, "")) for c in species_cols]
            ebird_col = next((c for c in species_cols if "2" in c or "ebird" in c.lower()), None)
            target = clean_sci(row_dict.get(ebird_col, "")) if ebird_col else next((n for n in names if n), None)
            if target:
                for n in names:
                    if n and n != target:
                        crosswalk_aliases.setdefault(n, target)
            return

        order_cols = [h for h in headers if h.lower().startswith("order")]
        family_cols = [h for h in headers if h.lower().startswith("family")]
        scis, data = _parse_avonet_row(row_dict, species_cols, order_cols, family_cols)
        for sci in scis:
            rec = ensure_entry(traits, sci)
            for k, v in data.items():
                set_if_absent(rec, k, v)
        if len(scis) >= 2:
            # Same row spans multiple taxonomy columns -> record cross-taxonomy synonym hints.
            target = scis[0]
            for alt in scis[1:]:
                if alt != target:
                    crosswalk_aliases.setdefault(alt, target)

    if xlsx_path.exists():
        with zipfile.ZipFile(xlsx_path, "r") as zf:
            shared: list[str] = []
            ns = "{http://schemas.openxmlformats.org/spreadsheetml/2006/main}"
            if "xl/sharedStrings.xml" in zf.namelist():
                root = ET.fromstring(zf.read("xl/sharedStrings.xml"))
                for si in root.findall(f"{ns}si"):
                    shared.append("".join(t.text or "" for t in si.iter(f"{ns}t")))

            sheets: list[tuple[str, str]] = []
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
                r_ns = "{http://schemas.openxmlformats.org/officeDocument/2006/relationships}"
                for sh in wb_root.iter(f"{ns}sheet"):
                    name = sh.attrib.get("name", "")
                    rid = sh.attrib.get(f"{r_ns}id", "")
                    p = rel_map.get(rid)
                    if p and p in zf.namelist() and ("avonet" in name.lower() or "crosswalk" in name.lower()):
                        sheets.append((name, p))
            # Put eBird / BirdLife before BirdTree for canonical preference if desired.
            sheets.sort(key=lambda s: (0 if "birdlife" in s[0].lower() else (1 if "ebird" in s[0].lower() else (2 if "avonet" in s[0].lower() else 3))))

            for sheet_name, spath in sheets:
                is_cw = "crosswalk" in sheet_name.lower()
                header_map: dict[int, str] = {}
                header_list: list[str] = []
                with zf.open(spath) as f:
                    for _, elem in ET.iterparse(f, events=("end",)):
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
                        if not header_map:
                            for idx, hname in sorted(row_vals.items()):
                                cleaned = hname.strip()
                                if cleaned:
                                    header_map[idx] = cleaned
                                    header_list.append(cleaned)
                        else:
                            row_dict = {header_map[idx]: val for idx, val in row_vals.items() if idx in header_map}
                            ingest_row(row_dict, header_list, is_crosswalk=is_cw)
                        elem.clear()
    elif avonet_dir.exists():
        for csv_path in sorted(avonet_dir.glob("*.csv")):
            text = csv_path.read_text(encoding="utf-8", errors="replace")
            reader = csv.DictReader(io.StringIO(text))
            headers = list(reader.fieldnames or [])
            is_cw = "crosswalk" in csv_path.name.lower()
            for row in reader:
                ingest_row({k: (v or "") for k, v in row.items() if k}, headers, is_crosswalk=is_cw)
    return traits, crosswalk_aliases


def parse_eltontraits(raw_dir: Path) -> dict[str, dict[str, Any]]:
    out: dict[str, dict[str, Any]] = {}
    specs = [
        (raw_dir / "eltontraits" / "BirdFuncDat.txt", "Aves"),
        (raw_dir / "eltontraits" / "MamFuncDat.txt", "Mammalia"),
    ]
    strata_cols = [
        ("ForStrat-ground", "Ground"),
        ("ForStrat-understory", "Understory"),
        ("ForStrat-midhigh", "Midhigh"),
        ("ForStrat-canopy", "Canopy"),
        ("ForStrat-aerial", "Aerial"),
        ("ForStrat-watbelowsurf", "Water below"),
        ("ForStrat-wataroundsurf", "Water surface"),
    ]
    for path, cls_name in specs:
        if not path.exists():
            continue
        text = path.read_text(encoding="latin-1", errors="replace")
        reader = csv.DictReader(io.StringIO(text), delimiter="\t")
        for row in reader:
            sci = clean_sci(row.get("Scientific"))
            if not sci:
                continue
            mass = parse_mass(row.get("BodyMass-Value"), cls_hint=cls_name)
            ord_name = (row.get("Order") or row.get("MSW3_Order") or "").strip() or None
            fam_name = (row.get("BLFamilyLatin") or row.get("MSWFamilyLatin") or "").strip() or None
            diet = (row.get("Diet-5Cat") or "").strip() or None
            # Mammalian EltonTraits omits Diet-5Cat sometimes; compute dominant diet category.
            if not diet:
                diet_buckets = {
                    "Invertebrates": parse_float(row.get("Diet-Inv"), lo=0, hi=100) or 0.0,
                    "Vertivore": sum(parse_float(row.get(k), lo=0, hi=100) or 0.0 for k in ("Diet-Vend", "Diet-Vect", "Diet-Vfish", "Diet-Vunk", "Diet-Scav")),
                    "Frugivore/Nectar": (parse_float(row.get("Diet-Fruit"), lo=0, hi=100) or 0.0) + (parse_float(row.get("Diet-Nect"), lo=0, hi=100) or 0.0),
                    "Herbivore/Seed": (parse_float(row.get("Diet-Seed"), lo=0, hi=100) or 0.0) + (parse_float(row.get("Diet-PlantO"), lo=0, hi=100) or 0.0),
                }
                top_d = max(diet_buckets.items(), key=lambda kv: kv[1])
                if top_d[1] > 0:
                    diet = top_d[0]

            strata: str | None = None
            if cls_name == "Aves":
                best_s = max(((label, parse_float(row.get(col), lo=0, hi=100) or 0.0) for col, label in strata_cols), key=lambda kv: kv[1])
                if best_s[1] > 0:
                    strata = best_s[0]
            else:
                m_strata = (row.get("ForStrat-Value") or "").strip()
                m_map = {"G": "Ground", "S": "Scansorial", "Ar": "Arboreal", "A": "Aerial", "M": "Marine"}
                if m_map.get(m_strata):
                    strata = m_map[m_strata]

            act: str | None = None
            if str(row.get("Nocturnal") or "").strip() == "1" or str(row.get("Activity-Nocturnal") or "").strip() == "1":
                act = "nocturnal"
            elif str(row.get("Activity-Crepuscular") or "").strip() == "1":
                act = "crepuscular"
            elif str(row.get("Activity-Diurnal") or "").strip() == "1":
                act = "diurnal"

            rec = ensure_entry(out, sci)
            set_if_absent(rec, "cls", cls_name)
            set_if_absent(rec, "ord", ord_name)
            set_if_absent(rec, "fam", fam_name)
            set_if_absent(rec, "mass", mass)
            set_if_absent(rec, "diet", diet)
            set_if_absent(rec, "strata", strata)
            set_if_absent(rec, "act", act)
    return out


def parse_amphibio(raw_dir: Path) -> dict[str, dict[str, Any]]:
    out: dict[str, dict[str, Any]] = {}
    zip_path = raw_dir / "amphibio" / "AmphiBIO_v1.zip"
    if not zip_path.exists():
        return out

    with zipfile.ZipFile(zip_path, "r") as zf:
        csv_name = next((n for n in zf.namelist() if n.lower().endswith(".csv")), None)
        if not csv_name:
            return out
        text = zf.read(csv_name).decode("latin-1", errors="replace")

    reader = csv.DictReader(io.StringIO(text))
    for row in reader:
        raw_sp = (row.get("Species") or "").strip()
        genus = (row.get("Genus") or "").strip()
        sci = clean_sci(raw_sp if " " in raw_sp else f"{genus} {raw_sp}")
        if not sci:
            continue
        order = (row.get("Order") or "").strip() or None
        family = (row.get("Family") or "").strip() or None

        mass = parse_mass(row.get("Body_mass_g"), cls_hint="Amphibia")
        mass_est = False
        body_mm = parse_float(row.get("Body_size_mm"), lo=5.0, hi=2000.0)
        if mass is None and body_mm is not None and order:
            # Santini et al. (2018) amphibian allometry using 0.75 * max size for typical adult length.
            l_typ = 0.75 * body_mm
            log_l = math.log10(l_typ)
            if order == "Anura":
                est = 10 ** (-4.08 + 3.04 * log_l)
            elif order == "Caudata":
                est = 10 ** (-5.19 + 2.94 * log_l)
            elif order == "Gymnophiona":
                est = 10 ** (-5.66 + 2.75 * log_l)
            else:
                est = None
            if est is not None:
                mass = parse_mass(est, cls_hint="Amphibia")
                if mass is not None:
                    mass_est = True

        habs = [label for col, label in (("Ter", "Terrestrial"), ("Aqu", "Aquatic"), ("Arb", "Arboreal"), ("Fos", "Fossorial")) if str(row.get(col) or "").strip() == "1"]
        hab = "/".join(habs[:2]) if habs else None

        diets = [label for col, label in (("Arthro", "Arthropods"), ("Vert", "Vertebrates"), ("Leaves", "Herbivore"), ("Fruits", "Frugivore")) if str(row.get(col) or "").strip() == "1"]
        diet = diets[0] if diets else None

        acts = [label for col, label in (("Noc", "nocturnal"), ("Crepu", "crepuscular"), ("Diu", "diurnal")) if str(row.get(col) or "").strip() == "1"]
        act = acts[0] if acts else None

        life_y = parse_float(row.get("Longevity_max_y"), lo=0.2, hi=120.0)
        cmin = parse_float(row.get("Litter_size_min_n"), lo=1.0, hi=100000.0)
        cmax = parse_float(row.get("Litter_size_max_n"), lo=1.0, hi=100000.0)
        if cmin is not None and cmax is None:
            cmax = cmin
        elif cmax is not None and cmin is None:
            cmin = cmax

        rec = ensure_entry(out, sci)
        set_if_absent(rec, "cls", "Amphibia")
        set_if_absent(rec, "ord", order)
        set_if_absent(rec, "fam", family)
        if mass is not None:
            set_if_absent(rec, "mass", mass)
            rec["massEst"] = mass_est
        if body_mm is not None:
            set_if_absent(rec, "len", round(body_mm / 10.0, 1))
        set_if_absent(rec, "hab", hab)
        set_if_absent(rec, "diet", diet)
        set_if_absent(rec, "act", act)
        if life_y is not None:
            set_if_absent(rec, "lifeY", round(life_y, 1))
        if cmin is not None and cmax is not None:
            set_if_absent(rec, "clutchMin", cmin)
            set_if_absent(rec, "clutchMax", cmax)
    return out


def parse_animaltraits(raw_dir: Path) -> dict[str, dict[str, Any]]:
    out: dict[str, dict[str, Any]] = {}
    path = raw_dir / "animaltraits" / "observations.csv"
    if not path.exists():
        return out
    masses_by_sci: dict[str, list[float]] = defaultdict(list)
    tax_by_sci: dict[str, dict[str, str]] = {}

    text = path.read_text(encoding="utf-8", errors="replace")
    reader = csv.DictReader(io.StringIO(text))
    for row in reader:
        sci = clean_sci(row.get("species"))
        if not sci:
            continue
        mass_kg = parse_float(row.get("body mass"), lo=1e-7, hi=250_000.0)
        if mass_kg is not None:
            mass_g = parse_mass(mass_kg * 1000.0)
            if mass_g is not None:
                masses_by_sci[sci].append(mass_g)
        cls_n = (row.get("class") or "").strip()
        ord_n = (row.get("order") or "").strip()
        fam_n = (row.get("family") or "").strip()
        if any((cls_n, ord_n, fam_n)):
            tax_by_sci.setdefault(sci, {})
            if cls_n:
                tax_by_sci[sci].setdefault("cls", cls_n)
            if ord_n:
                tax_by_sci[sci].setdefault("ord", ord_n)
            if fam_n:
                tax_by_sci[sci].setdefault("fam", fam_n)

    for sci, vals in masses_by_sci.items():
        rec = ensure_entry(out, sci)
        rec["mass"] = round_mass(statistics.median(vals))
        for k, v in tax_by_sci.get(sci, {}).items():
            set_if_absent(rec, k, v)
    return out


def parse_amniote(raw_dir: Path) -> dict[str, dict[str, Any]]:
    out: dict[str, dict[str, Any]] = {}
    path = raw_dir / "amniote" / "Amniote_Database_Aug_2015.csv"
    if not path.exists():
        return out
    text = path.read_text(encoding="latin-1", errors="replace")
    reader = csv.DictReader(io.StringIO(text))
    for row in reader:
        sci = clean_sci(f"{(row.get('genus') or '').strip()} {(row.get('species') or '').strip()}")
        if not sci:
            continue
        cls_n = (row.get("class") or "").strip() or None
        ord_n = (row.get("order") or "").strip() or None
        fam_n = (row.get("family") or "").strip() or None
        mass = parse_mass(row.get("adult_body_mass_g"), cls_hint=cls_n)
        clutch = parse_float(row.get("litter_or_clutch_size_n"), lo=0.5, hi=500.0)
        broods = parse_float(row.get("litters_or_clutches_per_y"), lo=0.1, hi=20.0)
        inc = parse_float(row.get("incubation_d"), lo=1.0, hi=400.0) or parse_float(row.get("gestation_d"), lo=1.0, hi=700.0)
        fledge = parse_float(row.get("fledging_d"), lo=1.0, hi=500.0) or parse_float(row.get("weaning_d"), lo=1.0, hi=1000.0)
        life_y = parse_float(row.get("maximum_longevity_y"), lo=0.2, hi=250.0)

        rec = ensure_entry(out, sci)
        set_if_absent(rec, "cls", cls_n)
        set_if_absent(rec, "ord", ord_n)
        set_if_absent(rec, "fam", fam_n)
        set_if_absent(rec, "mass", mass)
        if clutch is not None:
            set_if_absent(rec, "clutchMin", round(clutch, 1))
            set_if_absent(rec, "clutchMax", round(clutch, 1))
        if broods is not None:
            set_if_absent(rec, "broods", round(broods, 1))
        if inc is not None:
            set_if_absent(rec, "inc", round(inc, 1))
        if fledge is not None:
            set_if_absent(rec, "fledge", round(fledge, 1))
        if life_y is not None:
            set_if_absent(rec, "lifeY", round(life_y, 1))
    return out


def parse_storchova_optional(raw_dir: Path) -> dict[str, dict[str, Any]]:
    out: dict[str, dict[str, Any]] = {}
    sdir = raw_dir / "storchova"
    if not sdir.exists():
        return out
    files = sorted(p for p in sdir.iterdir() if p.is_file() and p.suffix.lower() in (".txt", ".csv") and "readme" not in p.name.lower())
    for p in files:
        text = p.read_text(encoding="latin-1", errors="replace")
        delim = "\t" if "\t" in (text.splitlines()[0] if text else "") else ","
        reader = csv.DictReader(io.StringIO(text), delimiter=delim)
        if not reader.fieldnames:
            continue
        cols = {c.lower().strip(): c for c in reader.fieldnames}
        sp_col = next((orig for low, orig in cols.items() if "species" in low), None)
        if not sp_col:
            continue
        nest_col = next((orig for low, orig in cols.items() if "nest" in low and "type" in low), None)
        cmin_col = next((orig for low, orig in cols.items() if "clutch" in low and "min" in low), None)
        cmax_col = next((orig for low, orig in cols.items() if "clutch" in low and "max" in low), None)
        inc_col = next((orig for low, orig in cols.items() if "incubation" in low), None)
        flg_col = next((orig for low, orig in cols.items() if "fledging" in low), None)
        brood_col = next((orig for low, orig in cols.items() if "brood" in low), None)
        for row in reader:
            sci = clean_sci(row.get(sp_col))
            if not sci:
                continue
            rec = ensure_entry(out, sci)
            if nest_col:
                set_if_absent(rec, "nest", (row.get(nest_col) or "").strip() or None)
            if cmin_col:
                set_if_absent(rec, "clutchMin", parse_float(row.get(cmin_col), lo=1, hi=30))
            if cmax_col:
                set_if_absent(rec, "clutchMax", parse_float(row.get(cmax_col), lo=1, hi=30))
            if inc_col:
                set_if_absent(rec, "inc", parse_float(row.get(inc_col), lo=5, hi=120))
            if flg_col:
                set_if_absent(rec, "fledge", parse_float(row.get(flg_col), lo=5, hi=300))
            if brood_col:
                set_if_absent(rec, "broods", parse_float(row.get(brood_col), lo=0.5, hi=10))
    return out


def parse_dale_optional(raw_dir: Path) -> dict[str, dict[str, Any]]:
    """Inspect Dale et al. (2015) CSV headers dynamically if cached locally."""
    out: dict[str, dict[str, Any]] = {}
    ddir = raw_dir / "dale_plumage"
    if not ddir.exists():
        return out
    files = sorted(p for p in ddir.iterdir() if p.is_file() and p.suffix.lower() in (".csv", ".txt") and "readme" not in p.name.lower())
    for p in files:
        text = p.read_text(encoding="latin-1", errors="replace")
        delim = "\t" if "\t" in (text.splitlines()[0] if text else "") else ","
        reader = csv.DictReader(io.StringIO(text), delimiter=delim)
        if not reader.fieldnames:
            continue
        sp_col = next((c for c in reader.fieldnames if "species" in c.lower() or "sci" in c.lower()), None)
        if not sp_col:
            continue
        rgb_groups = [c for c in reader.fieldnames if re.search(r"_(r|red)$", c.lower())]
        for row in reader:
            sci = clean_sci(row.get(sp_col))
            if not sci:
                continue
            tags: list[str] = []
            # Attempt hue extraction if RGB triples exist cleanly.
            for r_col in rgb_groups:
                prefix = r_col[:-2] if r_col.lower().endswith("_r") else r_col[:-4]
                g_col = next((c for c in reader.fieldnames if c.lower() in (f"{prefix}_g".lower(), f"{prefix}_green".lower())), None)
                b_col = next((c for c in reader.fieldnames if c.lower() in (f"{prefix}_b".lower(), f"{prefix}_blue".lower())), None)
                if not g_col or not b_col:
                    continue
                r = parse_float(row.get(r_col), lo=0, hi=255)
                g = parse_float(row.get(g_col), lo=0, hi=255)
                b = parse_float(row.get(b_col), lo=0, hi=255)
                if r is None or g is None or b is None:
                    continue
                rn, gn, bn = r / 255.0, g / 255.0, b / 255.0
                hi, lo = max(rn, gn, bn), min(rn, gn, bn)
                d, l = hi - lo, (hi + lo) / 2.0
                if d < 0.08:
                    tag = "white" if l > 0.72 else ("black" if l < 0.22 else "grey")
                else:
                    if hi == rn:
                        h = ((gn - bn) / d) % 6
                    elif hi == gn:
                        h = (bn - rn) / d + 2
                    else:
                        h = (rn - gn) / d + 4
                    h = (h * 60 + 360) % 360
                    if h < 20 or h >= 335:
                        tag = "red"
                    elif h < 45:
                        tag = "brown" if l < 0.45 else "orange"
                    elif h < 70:
                        tag = "yellow"
                    elif h < 165:
                        tag = "green"
                    elif h < 255:
                        tag = "blue"
                    else:
                        tag = "purple"
                if tag not in tags:
                    tags.append(tag)
            if tags:
                ensure_entry(out, sci)["colTags"] = tags[:4]
    return out


def load_curated_insects(repo_root: Path) -> dict[str, dict[str, Any]]:
    path = repo_root / "tool" / "species_data" / "curated" / "vocal_insects.json"
    out: dict[str, dict[str, Any]] = {}
    if not path.exists():
        return out
    payload = json.loads(path.read_text(encoding="utf-8"))
    for raw_sci, info in (payload.get("species") or {}).items():
        sci = clean_sci(raw_sci)
        if not sci or not isinstance(info, dict):
            continue
        mass = parse_mass(info.get("mass_g"), cls_hint="Insecta")
        rec = {
            "cls": info.get("cls") or "Insecta",
            "ord": info.get("ord"),
            "fam": info.get("fam"),
            "mass": mass,
            "act": info.get("act"),
        }
        out[sci] = {k: v for k, v in rec.items() if v is not None}
    return out


def load_gbif_cache(raw_dir: Path) -> tuple[dict[str, dict[str, Any]], dict[str, str]]:
    traits: dict[str, dict[str, Any]] = {}
    synonyms: dict[str, str] = {}
    path = raw_dir / "enrichment" / "gbif_cache.jsonl"
    if not path.exists():
        return traits, synonyms

    with path.open("r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                rec = json.loads(line)
            except json.JSONDecodeError:
                continue
            query = clean_sci(rec.get("query"))
            m = rec.get("match") or {}
            if not query or not isinstance(m, dict):
                continue
            match_type = str(m.get("matchType") or "").upper()
            if match_type in ("", "NONE") or m.get("kingdom") != "Animalia":
                continue

            if match_type == "HIGHERRANK":
                target = ensure_entry(traits, query)
                for k_gbif, k_dst in (("class", "cls"), ("order", "ord"), ("family", "fam")):
                    set_if_absent(target, k_dst, m.get(k_gbif))
                continue

            accepted = clean_sci(m.get("species") or m.get("canonicalName"))
            status = str(m.get("status") or "").upper()
            canon = accepted or query
            if "SYNONYM" in status and accepted and accepted != query:
                synonyms[query] = accepted

            sci_name = str(m.get("scientificName") or "").strip()
            canon_name = str(m.get("canonicalName") or "").strip()
            auth: str | None = None
            if sci_name and canon_name and sci_name.startswith(canon_name):
                rest = sci_name[len(canon_name) :].strip(" ,;")
                if rest and len(rest) <= 80:
                    auth = rest

            taxon_key = m.get("speciesKey") or m.get("acceptedUsageKey") or m.get("usageKey")
            occ = rec.get("occ") if isinstance(rec.get("occ"), int) else None

            info = {
                "cls": m.get("class"),
                "ord": m.get("order"),
                "fam": m.get("family"),
                "auth": auth,
                "gbif": taxon_key if isinstance(taxon_key, int) else None,
                "occ": occ,
            }
            target = ensure_entry(traits, canon)
            for k, v in info.items():
                set_if_absent(target, k, v)
    return traits, synonyms


MONTH_TO_NUM = {
    "January": 1,
    "February": 2,
    "March": 3,
    "April": 4,
    "May": 5,
    "June": 6,
    "July": 7,
    "August": 8,
    "September": 9,
    "October": 10,
    "November": 11,
    "December": 12,
}

RSPB_COLOUR_HUE_KEY = {
    "red": 5.0,
    "orange": 28.0,
    "yellow": 55.0,
    "brown": 34.0,
    "cream/buff": 45.0,
    "buff": 45.0,
    "green": 115.0,
    "blue": 215.0,
    "purple": 285.0,
    "white": 490.0,
    "grey": 450.0,
    "black": 415.0,
}

_NUM_RE = r"(\d+(?:,\d{3})*(?:\.\d+)?)"
_RANGE_RE = rf"{_NUM_RE}(?:\s*(?:[-–—]|to)\s*{_NUM_RE})?"
_LEN_UNIT_RE = r"(mm|millimet(?:re|er)s?|cm|centimet(?:re|er)s?|m|met(?:re|er)s?|in|inch(?:es)?|ft|feet|foot)\b"
_MASS_UNIT_RE = r"(mg|milligrams?|g|grams?|kg|kilograms?|oz|ounces?|lbs?|pounds?)\b"

_WINGSPAN_AFTER_RE = re.compile(rf"\bwingspans?\b[^.;\n]{{0,45}}?{_RANGE_RE}\s*{_LEN_UNIT_RE}", re.I)
_WINGSPAN_BEFORE_RE = re.compile(rf"{_RANGE_RE}\s*{_LEN_UNIT_RE}(?:\s*\([^)]{{1,35}}\))?\s+(?:in\s+)?wingspan\b", re.I)
_LENGTH_AFTER_RE = re.compile(rf"\b(?:total\s+length|body\s+length|measures?)\b[^.;\n]{{0,35}}?{_RANGE_RE}\s*{_LEN_UNIT_RE}", re.I)
_LENGTH_BEFORE_RE = re.compile(rf"{_RANGE_RE}\s*{_LEN_UNIT_RE}(?:\s*\([^)]{{1,35}}\))?\s+(?:in\s+)?(?:total\s+|body\s+)?length\b", re.I)
_MASS_AFTER_RE = re.compile(rf"\b(?:weigh(?:s|ing)?|body\s+mass|adult\s+weight|weight|mass)\b[^.;\n]{{0,55}}?{_RANGE_RE}\s*{_MASS_UNIT_RE}", re.I)
_BAD_MASS_CONTEXT_RE = re.compile(
    r"\b(?:egg|eggs|clutch|chick|chicks|nestling|fledgling|hatchling|brain|heart|liver|"
    r"newborn|birth|calf|fawn|antler|antlers|horn|horns|tusk|skull|feather|nest)\b",
    re.I,
)
_BAD_LEN_CONTEXT_RE = re.compile(
    r"\b(?:bill|beak|culmen|gape|wing|tail|tarsus|wingspan|egg|clutch|nest|feather|tongue|ear|ears|forearm|femur|claw|spur|crest)\b",
    re.I,
)
_RSPB_MEAS_RE = re.compile(rf"{_RANGE_RE}\s*(kg|g|cm|mm|m)\b", re.I)


def _to_float(raw: str) -> float:
    return float(raw.replace(",", ""))


def _convert_len_cm(val: float, unit: str) -> float:
    u = unit.lower()
    if u.startswith("mm") or u.startswith("millimet"):
        return val * 0.1
    if u.startswith("cm") or u.startswith("centimet"):
        return val
    if u == "m" or u.startswith("met"):
        return val * 100.0
    if u.startswith("in"):
        return val * 2.54
    if u.startswith("f"):
        return val * 30.48
    return val


def _convert_mass_g(val: float, unit: str) -> float:
    u = unit.lower()
    if u.startswith("mg") or u.startswith("milligram"):
        return val * 0.001
    if u.startswith("kg") or u.startswith("kilogram"):
        return val * 1000.0
    if u == "g" or u.startswith("gram"):
        return val
    if u.startswith("oz") or u.startswith("ounce"):
        return val * 28.3495
    if u.startswith("lb") or u.startswith("pound"):
        return val * 453.592
    return val


def _blurb_from_wiki(lead_text: str) -> str | None:
    """Exact Python port of Dart `blurbFrom()` in `lib/native/plate_library.dart`."""
    t = re.sub(r"\s+", " ", lead_text).strip()
    if not t:
        return None
    parts = [m.group(0).strip() for m in re.finditer(r'.+?[a-z\)\]"’”]\.(?=\s+[A-Z]|$)', t)]
    if not parts:
        parts = [t]
    if len(parts) < 2:
        s = parts[0]
        return s if len(s) <= 340 else s[:337].rsplit(" ", 1)[0] + "..."
    two = parts[1] + (f" {parts[2]}" if len(parts) > 2 else "")
    chosen = two if len(two) <= 340 else parts[1]
    return chosen if len(chosen) <= 340 else chosen[:337].rsplit(" ", 1)[0] + "..."


def _second_paragraph_from_wiki(extract: str) -> str | None:
    """Extract the 2nd non-heading paragraph from a plain-text Wikipedia article."""
    paras: list[str] = []
    for raw_line in extract.splitlines():
        line = raw_line.strip()
        if not line or line.startswith("=="):
            continue
        # Skip short pronunciation/taxonomy headers under 25 chars if already past lead
        if len(paras) >= 1 and len(line) < 25:
            continue
        paras.append(line)
        if len(paras) >= 2:
            break
    if len(paras) < 2:
        return None
    p2 = re.sub(r"\s+", " ", paras[1]).strip()
    if len(p2) <= 650:
        return p2
    clipped = p2[:650]
    dot = clipped.rfind(". ")
    if dot >= 220:
        return clipped[: dot + 1]
    return clipped.rsplit(" ", 1)[0] + "..."


def extract_wiki_measurements(extract: str, cls_hint: str | None) -> dict[str, Any]:
    out: dict[str, Any] = {}
    if not extract:
        return out
    snippet = extract[:22000]

    # 1. Wingspan (birds, bats, insects — never non-flying mammals/amphibians)
    if cls_hint in (None, "Aves", "Mammalia", "Insecta"):
        lo_ws, hi_ws = (5.0, 370.0) if cls_hint in (None, "Aves") else ((0.3, 35.0) if cls_hint == "Insecta" else (10.0, 180.0))
        for pat in (_WINGSPAN_AFTER_RE, _WINGSPAN_BEFORE_RE):
            for m in pat.finditer(snippet):
                v1 = _to_float(m.group(1))
                v2 = _to_float(m.group(2)) if m.group(2) else v1
                cm = _convert_len_cm((v1 + v2) / 2.0, m.group(3))
                if lo_ws <= cm <= hi_ws:
                    out["span"] = round(cm, 1)
                    out["span_ev"] = re.sub(r"\s+", " ", m.group(0)).strip()[:120]
                    break
            if "span" in out:
                break

    # 2. Body length
    for pat in (_LENGTH_BEFORE_RE, _LENGTH_AFTER_RE):
        for m in pat.finditer(snippet):
            before = snippet[max(0, m.start() - 45) : m.start()].rsplit(".", 1)[-1].rsplit("\n", 1)[-1]
            after = snippet[m.end() : min(len(snippet), m.end() + 25)].split(".", 1)[0].split("\n", 1)[0]
            ctx = f"{before} {after}"
            if _BAD_LEN_CONTEXT_RE.search(ctx):
                continue
            v1 = _to_float(m.group(1))
            v2 = _to_float(m.group(2)) if m.group(2) else v1
            cm = _convert_len_cm((v1 + v2) / 2.0, m.group(3))
            if 0.2 <= cm <= 3500.0:
                out["len"] = round(cm, 1)
                out["len_ev"] = re.sub(r"\s+", " ", m.group(0)).strip()[:120]
                break
        if "len" in out:
            break

    # 3. Adult body mass
    for m in _MASS_AFTER_RE.finditer(snippet):
        ctx = snippet[max(0, m.start() - 55) : m.start()].rsplit(".", 1)[-1].rsplit("\n", 1)[-1]
        if _BAD_MASS_CONTEXT_RE.search(ctx):
            continue
        v1 = _to_float(m.group(1))
        v2 = _to_float(m.group(2)) if m.group(2) else v1
        g = _convert_mass_g((v1 + v2) / 2.0, m.group(3))
        m_parsed = parse_mass(g, cls_hint=cls_hint, is_wikidata=True)
        if m_parsed is not None:
            out["mass"] = m_parsed
            out["mass_ev"] = re.sub(r"\s+", " ", m.group(0)).strip()[:120]
            break

    return out


def load_curated_bats(repo_root: Path) -> dict[str, dict[str, Any]]:
    path = repo_root / "tool" / "species_data" / "curated" / "european_bats.json"
    out: dict[str, dict[str, Any]] = {}
    if not path.exists():
        return out
    payload = json.loads(path.read_text(encoding="utf-8"))
    for raw_sci, info in (payload.get("species") or {}).items():
        sci = clean_sci(raw_sci)
        if not sci or not isinstance(info, dict):
            continue
        rec: dict[str, Any] = {"cls": "Mammalia", "ord": "Chiroptera"}
        if parse_float(info.get("wingspan_cm"), lo=10.0, hi=180.0) is not None:
            rec["span"] = round(float(info["wingspan_cm"]), 1)
        if parse_float(info.get("length_cm"), lo=2.0, hi=30.0) is not None:
            rec["len"] = round(float(info["length_cm"]), 1)
        if parse_mass(info.get("mass_g"), cls_hint="Mammalia") is not None:
            rec["mass"] = parse_mass(info["mass_g"], cls_hint="Mammalia")
        if info.get("source"):
            rec["ev"] = str(info["source"])
        out[sci] = rec
    return out


def _html_to_text(raw: Any) -> str | None:
    """Clean RSPB HTML/entity snippets into readable plain text with bullet points."""
    if not isinstance(raw, str) or not raw.strip():
        return None
    s = html.unescape(raw).replace("\xa0", " ").replace("\r\n", "\n")
    s = re.sub(r"<li[^>]*>", "\n• ", s, flags=re.I)
    s = re.sub(r"</li>", "\n", s, flags=re.I)
    s = re.sub(r"<br\s*/?>", "\n", s, flags=re.I)
    s = re.sub(r"</(?:p|div|h[1-6]|ul|ol)>", "\n\n", s, flags=re.I)
    s = re.sub(r"<[^>]+>", "", s)
    lines = [re.sub(r"[ \t]+", " ", ln).strip() for ln in s.splitlines()]
    cleaned = "\n".join(lines)
    cleaned = re.sub(r"\n{3,}", "\n\n", cleaned).strip()
    return cleaned or None


def _extract_rspb_page_sections(page_areas: list[Any]) -> list[dict[str, str]]:
    """Flatten RSPB `page_areas` component hierarchy into ordered `{area, title, text}` sections."""
    sections: list[dict[str, str]] = []

    def walk_components(comps: list[Any], area_name: str) -> None:
        for c in comps:
            if not isinstance(c, dict):
                continue
            d = c.get("data")
            if isinstance(d, dict):
                title = _html_to_text(d.get("title")) or ""
                raw_body = d.get("text") or d.get("excerpt") or d.get("description")
                text = _html_to_text(raw_body)
                if text:
                    sections.append({"area": area_name, "title": title, "text": text})
            for sub in c.get("areas") or []:
                if isinstance(sub, dict):
                    sub_name = str(sub.get("name") or area_name)
                    walk_components(sub.get("components") or [], sub_name)

    for area in page_areas or []:
        if not isinstance(area, dict):
            continue
        aname = str(area.get("name") or "")
        walk_components(area.get("components") or [], aname)
    return sections


def parse_rspb(raw_dir: Path) -> dict[str, dict[str, Any]]:
    """Parse archived RSPB JSONL into objective species traits AND local `_rspbResearch` prose."""
    out: dict[str, dict[str, Any]] = {}
    path = raw_dir / "rspb" / "rspb_species.jsonl"
    if not path.exists():
        return out
    with path.open("r", encoding="utf-8") as f:
        for ln in f:
            ln = ln.strip()
            if not ln:
                continue
            try:
                rec = json.loads(ln)
            except json.JSONDecodeError:
                continue
            if not rec.get("is_species"):
                continue
            sp = rec.get("species") or {}
            raw_sn = str(sp.get("scientificName") or "").strip().split()
            if len(raw_sn) < 2:
                continue
            sci = clean_sci(f"{raw_sn[0].capitalize()} {raw_sn[1].lower()}")
            if not sci:
                continue
            slug = str(rec.get("slug") or sp.get("slug") or "").strip() or None
            # Merge specifications across all info blocks (preserving first non-empty value per key).
            specs: dict[str, Any] = {}
            for item in (sp.get("info") or []):
                if not isinstance(item, dict):
                    continue
                sp_map = item.get("specifications")
                if isinstance(sp_map, dict):
                    for sk, sv in sp_map.items():
                        if sv not in (None, "") and sk not in specs:
                            specs[sk] = sv

            entry = ensure_entry(out, sci)
            entry["cls"] = "Aves"
            if slug:
                entry["rspbSlug"] = slug
            if sp.get("speciesName") or sp.get("name"):
                entry["common"] = str(sp.get("speciesName") or sp.get("name")).strip()

            # Measurements
            raw_ws = str(specs.get("wingspan") or "").strip()
            if raw_ws:
                m = _RSPB_MEAS_RE.search(raw_ws)
                if m:
                    v1 = _to_float(m.group(1))
                    v2 = _to_float(m.group(2)) if m.group(2) else v1
                    cm = round(_convert_len_cm((v1 + v2) / 2.0, m.group(3)), 1)
                    if 5.0 <= cm <= 370.0:
                        entry["span"] = cm
                        entry["span_ev"] = f"RSPB {slug or sci}: wingspan '{raw_ws}'"

            raw_len = str(specs.get("length") or "").strip()
            if raw_len:
                m = _RSPB_MEAS_RE.search(raw_len)
                if m:
                    v1 = _to_float(m.group(1))
                    v2 = _to_float(m.group(2)) if m.group(2) else v1
                    cm = round(_convert_len_cm((v1 + v2) / 2.0, m.group(3)), 1)
                    if 5.0 <= cm <= 300.0:
                        entry["len"] = cm
                        entry["len_ev"] = f"RSPB {slug or sci}: length '{raw_len}'"

            raw_wt = str(specs.get("weight") or "").strip()
            if raw_wt:
                m = _RSPB_MEAS_RE.search(raw_wt)
                if m:
                    v1 = _to_float(m.group(1))
                    v2 = _to_float(m.group(2)) if m.group(2) else v1
                    g = parse_mass(_convert_mass_g((v1 + v2) / 2.0, m.group(3)), cls_hint="Aves")
                    if g is not None:
                        entry["mass"] = g
                        entry["mass_ev"] = f"RSPB {slug or sci}: weight '{raw_wt}'"

            # Objective colour/population/habitat/month fields (no editorial sentences)
            feather = str(specs.get("feather") or "").strip()
            if feather:
                tags = [t.strip().lower() for t in feather.split(",") if t.strip()]
                if tags:
                    entry["colTags"] = tags[:6]
                    for tag in tags:
                        if tag in RSPB_COLOUR_HUE_KEY:
                            entry["colKey"] = RSPB_COLOUR_HUE_KEY[tag]
                            break

            if specs.get("beak"):
                entry["beakCol"] = str(specs["beak"]).strip()
            if specs.get("leg"):
                entry["legCol"] = str(specs["leg"]).strip()
            if specs.get("ukBreedingBirds"):
                entry["ukBreed"] = str(specs["ukBreedingBirds"]).strip()
            if specs.get("ukWintering"):
                entry["ukWinter"] = str(specs["ukWintering"]).strip()
            if specs.get("naturalHabitats"):
                entry["hab"] = str(specs["naturalHabitats"]).strip()
            dist = sp.get("distribution") or {}
            months_raw = dist.get("months") or []
            if isinstance(months_raw, list):
                m_nums = sorted({MONTH_TO_NUM[m] for m in months_raw if m in MONTH_TO_NUM})
                if m_nums:
                    entry["ukMonths"] = m_nums

            # Full RSPB research archive (kept ONLY in local data/raw/compiled/ files, never bundled in app assets)
            sections = _extract_rspb_page_sections(rec.get("page_areas") or [])

            def join_matching(pred: Any) -> str | None:
                parts = [sec["text"] for sec in sections if pred(sec)]
                # Deduplicate identical blocks in order
                uniq = list(dict.fromkeys(p for p in parts if p))
                return "\n\n".join(uniq) if uniq else None

            key_features = join_matching(lambda s: "key feature" in s["title"].lower())
            if not key_features:
                key_features = join_matching(
                    lambda s: "how to spot" in s["title"].lower() or s["title"].lower() == "how to identify"
                )
            did_you_know = join_matching(lambda s: "did you know" in s["title"].lower())
            behaviour = join_matching(
                lambda s: "behaviour" in s["title"].lower()
                or "behavior" in s["title"].lower()
                or (s["area"] == "behaviours" and s["title"].lower() != "wing tips")
            )
            conservation_note = join_matching(lambda s: "conservation status" in s["title"].lower())

            where_parts: list[str] = []
            vg = _html_to_text(sp.get("viewGuidelines"))
            if vg:
                where_parts.append(vg)
            for sec in sections:
                tl = sec["title"].lower()
                if "where and when" in tl or "difficulty rating" in tl:
                    if sec["text"] not in where_parts:
                        where_parts.append(sec["text"])
            where_to_see = "\n\n".join(where_parts) if where_parts else None

            key_facts: dict[str, str] = {}
            for fk, fv in specs.items():
                cleaned_val = _html_to_text(str(fv)) if fv not in (None, "") else None
                if cleaned_val:
                    key_facts[fk] = cleaned_val
            prot = _html_to_text(sp.get("protectedBy"))
            if prot:
                key_facts.setdefault("protectedBy", prot)

            cons_status = str(sp.get("conservationStatus") or specs.get("conservationStatus") or "").strip().lower() or None
            entry["_rspbResearch"] = {
                "slug": slug or "",
                "url": str(rec.get("url") or f"https://www.rspb.org.uk/birds-and-wildlife/{slug}"),
                "common_name": entry.get("common"),
                "how_to_identify": _html_to_text(sp.get("keyInformation")),
                "key_features": key_features,
                "did_you_know": did_you_know,
                "behaviour": behaviour,
                "where_to_see": where_to_see,
                "conservation_note": conservation_note,
                "diet": _html_to_text(specs.get("diet")),
                "protected_by": prot,
                "conservation_status": cons_status,
                "key_facts": key_facts,
                "sections": sections,
            }
    return out


def parse_wikipedia_raw(raw_dir: Path, known_class: dict[str, str]) -> dict[str, dict[str, Any]]:
    out: dict[str, dict[str, Any]] = {}
    path = raw_dir / "enrichment" / "wikipedia_raw.jsonl"
    if not path.exists():
        return out
    with path.open("r", encoding="utf-8") as f:
        for ln in f:
            ln = ln.strip()
            if not ln:
                continue
            try:
                rec = json.loads(ln)
            except json.JSONDecodeError:
                continue
            if not rec.get("found"):
                continue
            sci = clean_sci(rec.get("sci") or "")
            extract = str(rec.get("extract") or "").strip()
            if not sci or not extract:
                continue
            lead = extract.split("\n== ", 1)[0]
            blurb = _blurb_from_wiki(lead)
            p2 = _second_paragraph_from_wiki(extract)
            meas = extract_wiki_measurements(extract, known_class.get(sci))
            entry = ensure_entry(out, sci)
            if rec.get("title"):
                entry["wiki"] = str(rec["title"]).replace(" ", "_")
            if rec.get("url"):
                entry["wikiUrl"] = str(rec["url"])
            if blurb:
                entry["wikiBlurb"] = blurb
            if p2:
                entry["wikiP2"] = p2
            for k in ("span", "span_ev", "len", "len_ev", "mass", "mass_ev"):
                if k in meas:
                    entry[k] = meas[k]
    return out


def load_wikidata_cache(raw_dir: Path, known_class: dict[str, str]) -> dict[str, dict[str, Any]]:
    out: dict[str, dict[str, Any]] = {}
    path = raw_dir / "enrichment" / "wikidata_cache.jsonl"
    if not path.exists():
        return out

    with path.open("r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                rec = json.loads(line)
            except json.JSONDecodeError:
                continue
            if rec.get("found") is False:
                continue
            sci = clean_sci(rec.get("sci"))
            if not sci:
                continue
            cls_hint = known_class.get(sci)

            qid_raw = str(rec.get("qid") or "")
            wd = qid_raw.rsplit("/", 1)[-1] if "Q" in qid_raw else None
            mass_kg = parse_float(rec.get("mass"))
            mass_g = parse_mass(mass_kg * 1000.0, cls_hint=cls_hint, is_wikidata=True) if mass_kg is not None else None
            span_m = parse_float(rec.get("span"))
            span_cm = round(span_m * 100.0, 1) if span_m is not None and 1.0 <= span_m * 100.0 <= 400.0 else None
            len_m = parse_float(rec.get("len"))
            len_cm = round(len_m * 100.0, 1) if len_m is not None and 0.2 <= len_m * 100.0 <= 3500.0 else None

            status_url = str(rec.get("status") or "")
            qid_status = status_url.rsplit("/", 1)[-1]
            iucn_pair = IUCN_QID_TO_CODE.get(qid_status)
            reg = str(rec.get("endemic") or rec.get("range") or "").strip() or None
            wiki = str(rec.get("wiki") or "").strip().replace(" ", "_") or None

            entry = ensure_entry(out, sci)
            set_if_absent(entry, "wd", wd)
            set_if_absent(entry, "mass", mass_g)
            set_if_absent(entry, "span", span_cm)
            set_if_absent(entry, "len", len_cm)
            if iucn_pair:
                set_if_absent(entry, "iucn", iucn_pair[0])
                set_if_absent(entry, "iucnRank", iucn_pair[1])
            set_if_absent(entry, "reg", reg)
            set_if_absent(entry, "wiki", wiki)
    return out


# ---- Compilation & output emitters ------------------------------------------


def load_curated_audio(
    raw_dir: Path,
    repo_root: Path,
) -> tuple[list[tuple[Any, ...]], list[tuple[Any, ...]]]:
    """Load `data/raw/audio/curated_audio.jsonl` and apply `curated/audio_overrides.json`."""
    jsonl_path = raw_dir / "audio" / "curated_audio.jsonl"
    if not jsonl_path.exists():
        return [], []
    ov_path = repo_root / "tool" / "species_data" / "curated" / "audio_overrides.json"
    overrides: dict[str, dict[str, Any]] = {}
    if ov_path.exists():
        try:
            loaded = json.loads(ov_path.read_text(encoding="utf-8"))
            if isinstance(loaded, dict):
                overrides = loaded
        except Exception:
            pass

    ref_rows: list[tuple[Any, ...]] = []
    cand_rows: list[tuple[Any, ...]] = []

    with jsonl_path.open("r", encoding="utf-8") as f:
        for ln in f:
            ln = ln.strip()
            if not ln:
                continue
            try:
                rec = json.loads(ln)
            except json.JSONDecodeError:
                continue
            sci = clean_sci(rec.get("sci") or "")
            if not sci:
                continue
            cands = list(rec.get("candidates") or [])
            winners = list(rec.get("winners") or [])
            if not cands and winners:
                cands = winners
            by_id: dict[str, dict[str, Any]] = {str(c.get("xc_id")): c for c in cands if c.get("xc_id")}

            ov = overrides.get(sci) or {}
            rejected_ids = {str(x) for x in (ov.get("rejected") or [])}
            slot1_id = str(ov["slot1"]) if ov.get("slot1") else None
            slot2_id = str(ov["slot2"]) if ov.get("slot2") else None

            def default_for_slot(slot_num: int, excluded_id: str | None = None) -> dict[str, Any] | None:
                for w in winners:
                    if w.get("slot") == slot_num and str(w.get("xc_id")) not in rejected_ids and str(w.get("xc_id")) != excluded_id:
                        return by_id.get(str(w.get("xc_id")), w)
                for c in cands:
                    cid = str(c.get("xc_id"))
                    if cid not in rejected_ids and cid != excluded_id and c.get("rejected_reason") is None:
                        return c
                return None

            chosen1 = by_id.get(slot1_id) if (slot1_id and slot1_id in by_id and slot1_id not in rejected_ids) else default_for_slot(1)
            chosen1_id = str(chosen1.get("xc_id")) if chosen1 else None
            chosen2 = (
                by_id.get(slot2_id)
                if (slot2_id and slot2_id in by_id and slot2_id not in rejected_ids and slot2_id != chosen1_id)
                else default_for_slot(2, excluded_id=chosen1_id)
            )
            chosen2_id = str(chosen2.get("xc_id")) if chosen2 else None

            for slot_num, chosen in ((1, chosen1), (2, chosen2)):
                if chosen is None:
                    continue
                ref_rows.append(
                    (
                        sci,
                        slot_num,
                        str(chosen.get("xc_id") or ""),
                        str(chosen.get("url") or ""),
                        chosen.get("page_url"),
                        chosen.get("label") or ("Song" if slot_num == 1 else "Call"),
                        chosen.get("source") or "Xeno-canto",
                        chosen.get("recordist") or "",
                        chosen.get("location") or "",
                        chosen.get("license") or "",
                        chosen.get("xc_quality") or "",
                        chosen.get("duration_sec"),
                        chosen.get("start_sec") or 0.0,
                        chosen.get("end_sec") or chosen.get("duration_sec") or 6.0,
                        chosen.get("qa_score") or 0.0,
                        chosen.get("snr_db"),
                        chosen.get("floor_db"),
                        chosen.get("rumble_db"),
                        chosen.get("p_target"),
                        chosen.get("max_other"),
                        chosen.get("other_species") or "",
                        chosen.get("speech_prob"),
                        1 if chosen.get("is_rspb") else 0,
                    )
                )

            for c in cands:
                cid = str(c.get("xc_id") or "")
                if not cid:
                    continue
                sel_slot = 1 if cid == chosen1_id else (2 if cid == chosen2_id else None)
                rej_reason = c.get("rejected_reason")
                if cid in rejected_ids and not rej_reason:
                    rej_reason = "human_rejected"
                cand_rows.append(
                    (
                        sci,
                        cid,
                        c.get("slot_hint") or "",
                        str(c.get("url") or ""),
                        c.get("page_url"),
                        c.get("label") or "Recording",
                        c.get("raw_type") or "",
                        c.get("source") or "Xeno-canto",
                        c.get("recordist") or "",
                        c.get("location") or "",
                        c.get("license") or "",
                        c.get("xc_quality") or "",
                        json.dumps(c.get("also") or [], ensure_ascii=False),
                        c.get("duration_sec"),
                        c.get("start_sec") or 0.0,
                        c.get("end_sec") or c.get("duration_sec") or 6.0,
                        c.get("qa_score") or 0.0,
                        c.get("snr_db"),
                        c.get("floor_db"),
                        c.get("rumble_db"),
                        c.get("clipped_ratio"),
                        c.get("p_target"),
                        c.get("max_other"),
                        c.get("other_species") or "",
                        c.get("speech_prob"),
                        1 if c.get("is_rspb") else 0,
                        rej_reason,
                        sel_slot,
                        c.get("local_path") or "",
                    )
                )

    return ref_rows, cand_rows


def resolve_alias(name: str, aliases: dict[str, str]) -> str:
    cur = name
    seen: set[str] = set()
    while cur in aliases and cur not in seen:
        seen.add(cur)
        cur = aliases[cur]
    return cur


def grouped_record(rec: dict[str, Any]) -> dict[str, Any]:
    tax = {
        k: rec[k]
        for k in ("common", "cls", "ord", "fam", "auth", "gbif", "wd")
        if rec.get(k) not in (None, "")
    }
    size = {
        k: rec[k]
        for k in ("mass", "massEst", "span", "len", "wing", "beak", "tail", "tarsus", "hwi")
        if rec.get(k) not in (None, False)
    }
    eco = {
        k: rec[k]
        for k in ("hab", "habDen", "life", "diet", "strata", "act")
        if rec.get(k) not in (None, "")
    }
    move = {
        k: rec[k]
        for k in ("mig", "reg")
        if rec.get(k) not in (None, "")
    }
    breed: dict[str, Any] = {}
    if rec.get("nest"):
        breed["nest"] = rec["nest"]
    if rec.get("clutchMin") is not None or rec.get("clutchMax") is not None:
        cmin = rec.get("clutchMin", rec.get("clutchMax"))
        cmax = rec.get("clutchMax", rec.get("clutchMin"))
        breed["clutch"] = [cmin, cmax]
    for k in ("inc", "fledge", "broods", "lifeY", "months"):
        if rec.get(k) is not None:
            breed[k] = rec[k]

    col: dict[str, Any] = {}
    if rec.get("colTags"):
        col["tags"] = rec["colTags"]
    if rec.get("colKey") is not None:
        col["key"] = rec["colKey"]

    cons = {
        k: rec[k]
        for k in ("iucn", "occ", "bocc5", "sch1", "guilds")
        if rec.get(k) not in (None, False, [], "")
    }
    art = {
        k: rec[k]
        for k in ("fug", "batPlate", "wiki", "wikiUrl", "wikiBlurb", "wikiP2", "rspbSlug")
        if rec.get(k) not in (None, False, "")
    }
    if rec.get("spanEst"):
        size["spanEst"] = True
    if rec.get("massSrc"):
        size["massSrc"] = rec["massSrc"]
    if rec.get("spanSrc"):
        size["spanSrc"] = rec["spanSrc"]
    if rec.get("lenSrc"):
        size["lenSrc"] = rec["lenSrc"]
    if rec.get("ukMonths"):
        move["ukMonths"] = rec["ukMonths"]
    if rec.get("ukBreed"):
        cons["ukBreed"] = rec["ukBreed"]
    if rec.get("ukWinter"):
        cons["ukWinter"] = rec["ukWinter"]
    if rec.get("beakCol"):
        col["beak"] = rec["beakCol"]
    if rec.get("legCol"):
        col["leg"] = rec["legCol"]

    out: dict[str, Any] = {}
    if tax:
        out["tax"] = tax
    if size:
        out["size"] = size
    if eco:
        out["eco"] = eco
    if move:
        out["move"] = move
    if breed:
        out["breed"] = breed
    if col:
        out["col"] = col
    if cons:
        out["cons"] = cons
    if art:
        out["art"] = art
    return out


def build_sqlite(
    db_path: Path,
    *,
    generated_at: str,
    species: dict[str, dict[str, Any]],
    aliases: dict[str, str],
    gap_fills: list[tuple[str, str, str | None, str, str, str, str]] | None = None,
    rspb_research: dict[str, dict[str, Any]] | None = None,
    reference_audio: list[tuple[Any, ...]] | None = None,
    audio_candidates: list[tuple[Any, ...]] | None = None,
) -> None:
    if db_path.exists():
        db_path.unlink()
    db_path.parent.mkdir(parents=True, exist_ok=True)
    tmp_db = db_path.with_name(f".{db_path.name}.tmp.{os.getpid()}")
    if tmp_db.exists():
        tmp_db.unlink()

    conn = sqlite3.connect(str(tmp_db))
    try:
        conn.executescript(
            """
            PRAGMA journal_mode = OFF;
            PRAGMA synchronous = OFF;
            PRAGMA temp_store = MEMORY;
            PRAGMA page_size = 4096;

            CREATE TABLE meta (
              key TEXT PRIMARY KEY,
              value TEXT NOT NULL
            );

            CREATE TABLE species (
              sci TEXT PRIMARY KEY,
              common TEXT,
              taxon_class TEXT,
              order_name TEXT,
              family TEXT,
              authority TEXT,
              gbif_key INTEGER,
              wikidata_id TEXT,
              mass_g REAL,
              mass_est INTEGER,
              wingspan_cm REAL,
              span_est INTEGER,
              length_cm REAL,
              wing_mm REAL,
              beak_mm REAL,
              tail_mm REAL,
              tarsus_mm REAL,
              hwi REAL,
              mass_source TEXT,
              span_source TEXT,
              len_source TEXT,
              habitat TEXT,
              habitat_density INTEGER,
              lifestyle TEXT,
              diet TEXT,
              strata TEXT,
              activity TEXT,
              migration TEXT,
              region TEXT,
              nest_type TEXT,
              clutch_min REAL,
              clutch_max REAL,
              incubation_d REAL,
              fledging_d REAL,
              broods REAL,
              lifespan_y REAL,
              breeding_months TEXT,
              colour_tags TEXT,
              colour_sort_key REAL,
              beak_colour TEXT,
              leg_colour TEXT,
              iucn TEXT,
              iucn_rank INTEGER,
              gbif_count INTEGER,
              bocc5 TEXT,
              schedule1 INTEGER,
              guilds TEXT,
              uk_breeding TEXT,
              uk_wintering TEXT,
              uk_months TEXT,
              fugleramme_slug TEXT,
              bat_plate INTEGER,
              rspb_slug TEXT,
              wiki_title TEXT,
              wiki_url TEXT,
              wiki_blurb TEXT,
              wiki_p2 TEXT
            );

            CREATE TABLE aliases (
              alias TEXT PRIMARY KEY,
              canonical TEXT NOT NULL
            );

            CREATE TABLE reference_audio (
              sci TEXT NOT NULL,
              slot INTEGER NOT NULL,
              xc_id TEXT NOT NULL,
              url TEXT NOT NULL,
              page_url TEXT,
              label TEXT NOT NULL,
              source TEXT NOT NULL,
              recordist TEXT,
              location TEXT,
              license TEXT,
              xc_quality TEXT,
              duration_sec REAL,
              start_sec REAL,
              end_sec REAL,
              qa_score REAL,
              snr_db REAL,
              floor_db REAL,
              rumble_db REAL,
              p_target REAL,
              max_other REAL,
              other_species TEXT,
              speech_prob REAL,
              is_rspb INTEGER,
              PRIMARY KEY (sci, slot)
            );

            CREATE TABLE gap_fills (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              sci TEXT NOT NULL,
              field TEXT NOT NULL,
              old_value TEXT,
              new_value TEXT NOT NULL,
              source TEXT NOT NULL,
              confidence TEXT NOT NULL,
              evidence TEXT NOT NULL
            );

            CREATE VIRTUAL TABLE species_fts USING fts5(
              sci,
              common,
              order_name,
              family,
              authority,
              habitat,
              diet,
              region,
              colour_tags,
              content='species',
              content_rowid='rowid'
            );
            """
        )

        conn.executemany(
            "INSERT INTO meta(key, value) VALUES (?, ?)",
            [
                ("version", "2"),
                ("generated_at", generated_at),
                ("species_count", str(len(species))),
                ("alias_count", str(len(aliases))),
                ("gap_fill_count", str(len(gap_fills or []))),
                ("rspb_research_count", str(len(rspb_research or {}))),
                ("reference_audio_count", str(len(reference_audio or []))),
            ],
        )

        species_rows = []
        for sci in sorted(species):
            r = species[sci]
            months = ",".join(str(m) for m in r["months"]) if r.get("months") else None
            uk_months = ",".join(str(m) for m in r["ukMonths"]) if r.get("ukMonths") else None
            col_tags = ",".join(r["colTags"]) if r.get("colTags") else None
            guilds = ",".join(r["guilds"]) if r.get("guilds") else None
            species_rows.append(
                (
                    sci,
                    r.get("common"),
                    r.get("cls"),
                    r.get("ord"),
                    r.get("fam"),
                    r.get("auth"),
                    r.get("gbif"),
                    r.get("wd"),
                    r.get("mass"),
                    1 if r.get("massEst") else 0,
                    r.get("span"),
                    1 if r.get("spanEst") else 0,
                    r.get("len"),
                    r.get("wing"),
                    r.get("beak"),
                    r.get("tail"),
                    r.get("tarsus"),
                    r.get("hwi"),
                    r.get("massSrc"),
                    r.get("spanSrc"),
                    r.get("lenSrc"),
                    r.get("hab"),
                    r.get("habDen"),
                    r.get("life"),
                    r.get("diet"),
                    r.get("strata"),
                    r.get("act"),
                    r.get("mig"),
                    r.get("reg"),
                    r.get("nest"),
                    r.get("clutchMin"),
                    r.get("clutchMax"),
                    r.get("inc"),
                    r.get("fledge"),
                    r.get("broods"),
                    r.get("lifeY"),
                    months,
                    col_tags,
                    r.get("colKey"),
                    r.get("beakCol"),
                    r.get("legCol"),
                    r.get("iucn"),
                    r.get("iucnRank"),
                    r.get("occ"),
                    r.get("bocc5"),
                    1 if r.get("sch1") else 0,
                    guilds,
                    r.get("ukBreed"),
                    r.get("ukWinter"),
                    uk_months,
                    r.get("fug"),
                    1 if r.get("batPlate") else 0,
                    r.get("rspbSlug"),
                    r.get("wiki"),
                    r.get("wikiUrl"),
                    r.get("wikiBlurb"),
                    r.get("wikiP2"),
                )
            )

        placeholders = ",".join(["?"] * 57)
        conn.executemany(
            f"INSERT INTO species VALUES ({placeholders})",
            species_rows,
        )
        conn.executemany(
            "INSERT INTO aliases(alias, canonical) VALUES (?, ?)",
            [(a, c) for a, c in sorted(aliases.items())],
        )
        if gap_fills:
            conn.executemany(
                "INSERT INTO gap_fills(sci, field, old_value, new_value, source, confidence, evidence) VALUES (?,?,?,?,?,?,?)",
                gap_fills,
            )
        if reference_audio:
            conn.executemany(
                "INSERT INTO reference_audio VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                reference_audio,
            )
        if audio_candidates:
            conn.execute(
                """
                CREATE TABLE reference_audio_candidates (
                  sci TEXT NOT NULL,
                  xc_id TEXT NOT NULL,
                  slot_hint TEXT,
                  url TEXT NOT NULL,
                  page_url TEXT,
                  label TEXT,
                  raw_type TEXT,
                  source TEXT,
                  recordist TEXT,
                  location TEXT,
                  license TEXT,
                  xc_quality TEXT,
                  also_json TEXT,
                  duration_sec REAL,
                  start_sec REAL,
                  end_sec REAL,
                  qa_score REAL,
                  snr_db REAL,
                  floor_db REAL,
                  rumble_db REAL,
                  clipped_ratio REAL,
                  p_target REAL,
                  max_other REAL,
                  other_species TEXT,
                  speech_prob REAL,
                  is_rspb INTEGER,
                  rejected_reason TEXT,
                  selected_slot INTEGER,
                  local_path TEXT,
                  PRIMARY KEY (sci, xc_id)
                );
                """
            )
            conn.executemany(
                "INSERT INTO reference_audio_candidates VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                audio_candidates,
            )
        if rspb_research:
            conn.execute(
                """
                CREATE TABLE rspb_research (
                  sci TEXT PRIMARY KEY,
                  slug TEXT NOT NULL,
                  url TEXT,
                  common_name TEXT,
                  how_to_identify TEXT,
                  key_features TEXT,
                  did_you_know TEXT,
                  behaviour TEXT,
                  where_to_see TEXT,
                  conservation_note TEXT,
                  diet TEXT,
                  protected_by TEXT,
                  conservation_status TEXT,
                  key_facts_json TEXT,
                  sections_json TEXT
                );
                """
            )
            conn.executemany(
                "INSERT INTO rspb_research VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                [
                    (
                        sci,
                        r.get("slug") or "",
                        r.get("url"),
                        r.get("common_name"),
                        r.get("how_to_identify"),
                        r.get("key_features"),
                        r.get("did_you_know"),
                        r.get("behaviour"),
                        r.get("where_to_see"),
                        r.get("conservation_note"),
                        r.get("diet"),
                        r.get("protected_by"),
                        r.get("conservation_status"),
                        json.dumps(r.get("key_facts") or {}, ensure_ascii=False),
                        json.dumps(r.get("sections") or [], ensure_ascii=False),
                    )
                    for sci, r in sorted(rspb_research.items())
                ],
            )
        conn.executescript(
            """
            CREATE INDEX idx_aliases_canonical ON aliases(canonical);
            CREATE INDEX idx_species_tax ON species(order_name, family);
            CREATE INDEX idx_species_mass ON species(mass_g);
            CREATE INDEX idx_species_span ON species(wingspan_cm);
            CREATE INDEX idx_species_rarity ON species(iucn_rank, gbif_count);
            CREATE INDEX idx_gap_fills_sci ON gap_fills(sci);
            CREATE INDEX idx_gap_fills_source ON gap_fills(field, source);
            CREATE INDEX idx_ref_audio_sci ON reference_audio(sci);
            INSERT INTO species_fts(species_fts) VALUES('rebuild');
            ANALYZE;
            """
        )
        conn.commit()
        conn.execute("VACUUM;")
    finally:
        conn.close()
    os.replace(tmp_db, db_path)


def build_split_json(
    split_dir: Path,
    *,
    generated_at: str,
    chunk_count: int,
    species: dict[str, dict[str, Any]],
    aliases: dict[str, str],
) -> dict[str, int]:
    chunks: list[dict[str, Any]] = [{} for _ in range(chunk_count)]
    index_species: dict[str, dict[str, Any]] = {}

    for sci in sorted(species):
        r = species[sci]
        bucket = zlib.crc32(sci.encode("utf-8")) % chunk_count
        chunks[bucket][sci] = grouped_record(r)
        idx_entry: dict[str, Any] = {"ch": bucket}
        for k_src, k_dst in (
            ("ord", "ord"),
            ("fam", "fam"),
            ("mass", "mass"),
            ("span", "span"),
            ("len", "len"),
            ("iucn", "iucn"),
            ("occ", "occ"),
            ("reg", "reg"),
            ("colKey", "colKey"),
            ("bocc5", "bocc5"),
        ):
            if r.get(k_src) is not None:
                idx_entry[k_dst] = r[k_src]
        if r.get("sch1"):
            idx_entry["sch1"] = True
        index_species[sci] = idx_entry

    idx_payload = {
        "version": 1,
        "generatedAt": generated_at,
        "chunkCount": chunk_count,
        "aliases": aliases,
        "species": index_species,
    }
    idx_raw = (json.dumps(idx_payload, separators=(",", ":"), ensure_ascii=False) + "\n").encode("utf-8")
    idx_gz = gzip_bytes(idx_raw)
    atomic_write_bytes(split_dir / "species_index.json", idx_raw)
    atomic_write_bytes(split_dir / "species_index.json.gz", idx_gz)

    chunks_raw_total = 0
    chunks_gz_total = 0
    for i, bucket_map in enumerate(chunks):
        raw_bytes = (json.dumps(bucket_map, separators=(",", ":"), ensure_ascii=False) + "\n").encode("utf-8")
        gz_bytes = gzip_bytes(raw_bytes)
        chunks_raw_total += len(raw_bytes)
        chunks_gz_total += len(gz_bytes)
        atomic_write_bytes(split_dir / "chunks_raw" / f"{i:02d}.json", raw_bytes)
        atomic_write_bytes(split_dir / "chunks" / f"{i:02d}.json.gz", gz_bytes)

    return {
        "index_raw": len(idx_raw),
        "index_gz": len(idx_gz),
        "chunks_raw": chunks_raw_total,
        "chunks_gz": chunks_gz_total,
    }


def build_single_json(
    out_dir: Path,
    *,
    generated_at: str,
    species: dict[str, dict[str, Any]],
    aliases: dict[str, str],
) -> tuple[int, int]:
    payload = {
        "version": 1,
        "generatedAt": generated_at,
        "aliases": aliases,
        "species": {sci: grouped_record(species[sci]) for sci in sorted(species)},
    }
    raw_bytes = (json.dumps(payload, separators=(",", ":"), ensure_ascii=False) + "\n").encode("utf-8")
    gz_bytes = gzip_bytes(raw_bytes)
    atomic_write_bytes(out_dir / "species.json", raw_bytes)
    atomic_write_bytes(out_dir / "species.json.gz", gz_bytes)
    return len(raw_bytes), len(gz_bytes)


def main() -> int:
    parser = argparse.ArgumentParser(description="Offline compiler from data/raw/ to SQLite + Split JSON + Single JSON")
    parser.add_argument("--raw-dir", default="data/raw", help="Archived raw datasets directory")
    parser.add_argument("--out-dir", default="data/raw/compiled", help="Compiled outputs directory")
    parser.add_argument("--install-db", default="assets/data/species.db.gz", help="App asset SQLite .gz output path")
    parser.add_argument("--no-install", action="store_true", help="Do not copy compiled .db.gz to assets/data/")
    parser.add_argument("--chunks", type=int, default=64, help="Chunk count for Split JSON")
    parser.add_argument("--min-species", type=int, default=15000, help="Guardrail minimum species count")
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parents[2]
    raw_dir = Path(args.raw_dir)
    if not raw_dir.is_absolute():
        raw_dir = (repo_root / raw_dir).resolve()
    out_dir = Path(args.out_dir)
    if not out_dir.is_absolute():
        out_dir = (repo_root / out_dir).resolve()

    print(f"Building offline from {raw_dir} -> {out_dir} ...", flush=True)
    dart_meta = load_dart_taxonomy_and_conservation(repo_root)

    # 1. Load model labels + common names.
    model_sets: dict[str, set[str]] = {}
    label_commons: dict[str, str] = {}
    for model_id, fname in MODEL_FILE_MAP:
        scis, commons = parse_label_file(raw_dir / "labels" / fname)
        model_sets[model_id] = scis
        for s, c in commons.items():
            label_commons.setdefault(s, c)
    all_model_scis: set[str] = set().union(*model_sets.values()) if model_sets else set()
    print(f"[labels] Loaded {len(model_sets)} model files, {len(all_model_scis):,} unique model species", flush=True)

    # 2. Load ecological datasets in priority order.
    avonet, avonet_cw = parse_avonet(raw_dir)
    elton = parse_eltontraits(raw_dir)
    amphibio = parse_amphibio(raw_dir)
    animaltraits = parse_animaltraits(raw_dir)
    amniote = parse_amniote(raw_dir)
    storchova = parse_storchova_optional(raw_dir)
    dale = parse_dale_optional(raw_dir)
    insects = load_curated_insects(repo_root)
    bats = load_curated_bats(repo_root)
    rspb = parse_rspb(raw_dir)
    gbif_traits, gbif_synonyms = load_gbif_cache(raw_dir)

    known_cls: dict[str, str] = {}
    for src in (avonet, elton, amphibio, animaltraits, amniote, insects, bats, rspb, gbif_traits):
        for s, r in src.items():
            if r.get("cls") and s not in known_cls:
                known_cls[s] = r["cls"]

    wikidata = load_wikidata_cache(raw_dir, known_cls)
    wiki_raw = parse_wikipedia_raw(raw_dir, known_cls)
    fug_slugs, fug_aliases = load_fugleramme_meta(raw_dir)
    bat_scis = load_bundled_bat_scis(repo_root)

    print(
        f"[sources] avonet={len(avonet):,} elton={len(elton):,} amphibio={len(amphibio):,} "
        f"animaltraits={len(animaltraits):,} amniote={len(amniote):,} rspb={len(rspb):,} "
        f"wiki_raw={len(wiki_raw):,} bats={len(bats):,} insects={len(insects):,} gbif={len(gbif_traits):,} wikidata={len(wikidata):,}",
        flush=True,
    )

    # 3. Merge traits per scientific name with strict measurement provenance.
    merged: dict[str, dict[str, Any]] = {}
    all_raw_names: set[str] = set(all_model_scis)
    for src in (avonet, elton, amphibio, animaltraits, amniote, storchova, dale, insects, bats, rspb, wiki_raw, gbif_traits, wikidata):
        all_raw_names.update(src.keys())
    all_raw_names.update(bat_scis)

    def pick_mass(sci: str) -> tuple[float | None, bool, str | None, str | None]:
        checks = [
            ("avonet", avonet.get(sci, {}).get("mass"), False, "AVONET mass"),
            ("eltontraits", elton.get(sci, {}).get("mass"), False, "EltonTraits 1.0 BodyMass-Value"),
            ("amphibio", amphibio.get(sci, {}).get("mass") if not amphibio.get(sci, {}).get("massEst") else None, False, "AmphiBIO Body_mass_g"),
            ("animaltraits", animaltraits.get(sci, {}).get("mass"), False, "AnimalTraits median observation"),
            ("amniote", amniote.get(sci, {}).get("mass"), False, "Amniote Life History adult_body_mass_g"),
            ("rspb", rspb.get(sci, {}).get("mass"), False, rspb.get(sci, {}).get("mass_ev")),
            ("wikidata", wikidata.get(sci, {}).get("mass"), False, "Wikidata P2067"),
            ("wikipedia_prose", wiki_raw.get(sci, {}).get("mass"), False, wiki_raw.get(sci, {}).get("mass_ev")),
            ("curated_bats", bats.get(sci, {}).get("mass"), False, bats.get(sci, {}).get("ev")),
            ("curated_insects", insects.get(sci, {}).get("mass"), False, "Literature insect median"),
            ("amphibio_allometric", amphibio.get(sci, {}).get("mass") if amphibio.get(sci, {}).get("massEst") else None, True, "Santini 2018 allometry from 0.75 * Body_size_mm"),
        ]
        for src_name, val, is_est, ev in checks:
            if val is not None:
                return val, is_est, src_name, str(ev or src_name)
        return None, False, None, None

    def pick_span(sci: str) -> tuple[float | None, str | None, str | None]:
        checks = [
            ("rspb", rspb.get(sci, {}).get("span"), rspb.get(sci, {}).get("span_ev")),
            ("wikidata", wikidata.get(sci, {}).get("span"), "Wikidata P2050"),
            ("wikipedia_prose", wiki_raw.get(sci, {}).get("span"), wiki_raw.get(sci, {}).get("span_ev")),
            ("curated_bats", bats.get(sci, {}).get("span"), bats.get(sci, {}).get("ev")),
        ]
        for src_name, val, ev in checks:
            if val is not None:
                return val, src_name, str(ev or src_name)
        return None, None, None

    def pick_len(sci: str) -> tuple[float | None, str | None, str | None]:
        checks = [
            ("rspb", rspb.get(sci, {}).get("len"), rspb.get(sci, {}).get("len_ev")),
            ("wikidata", wikidata.get(sci, {}).get("len"), "Wikidata P2043"),
            ("wikipedia_prose", wiki_raw.get(sci, {}).get("len"), wiki_raw.get(sci, {}).get("len_ev")),
            ("amphibio", amphibio.get(sci, {}).get("len"), "AmphiBIO Body_size_mm"),
            ("curated_bats", bats.get(sci, {}).get("len"), bats.get(sci, {}).get("ev")),
        ]
        for src_name, val, ev in checks:
            if val is not None:
                return val, src_name, str(ev or src_name)
        return None, None, None

    for sci in all_raw_names:
        rec = ensure_entry(merged, sci)
        if sci in label_commons:
            set_if_absent(rec, "common", label_commons[sci])

        # Apply shared non-size traits in priority order
        for src in (avonet, elton, amphibio, animaltraits, amniote, rspb, wiki_raw, bats, insects, storchova, dale, gbif_traits, wikidata):
            data = src.get(sci)
            if not data:
                continue
            for k, v in data.items():
                if k in ("mass", "massEst", "span", "len", "mass_ev", "span_ev", "len_ev", "ev"):
                    continue
                set_if_absent(rec, k, v)

        m_val, m_est, m_src, m_ev = pick_mass(sci)
        if m_val is not None:
            rec["mass"] = m_val
            rec["massSrc"] = m_src
            rec["_massEv"] = m_ev
            if m_est:
                rec["massEst"] = True

        s_val, s_src, s_ev = pick_span(sci)
        if s_val is not None:
            rec["span"] = s_val
            rec["spanSrc"] = s_src
            rec["_spanEv"] = s_ev

        l_val, l_src, l_ev = pick_len(sci)
        if l_val is not None:
            rec["len"] = l_val
            rec["lenSrc"] = l_src
            rec["_lenEv"] = l_ev

    # 4. Build unified alias map (TaxonomyCanonicalizer > Fugleramme V3 splits > GBIF > AVONET crosswalk > conservation).
    v3_preferred = model_sets.get("bnl-v3-10k", set()) | model_sets.get("plus-v3-global", set())
    raw_aliases: dict[str, str] = {}

    def add_alias(src: str, dst: str) -> None:
        if not src or not dst or src == dst or src in raw_aliases:
            return
        if resolve_alias(dst, raw_aliases) == src:
            return
        raw_aliases[src] = dst

    for old, new in dart_meta["legacy_to_canonical"].items():
        add_alias(old, new)

    for old, new in fug_aliases.items():
        if old in v3_preferred and new not in v3_preferred:
            add_alias(new, old)
        else:
            add_alias(old, new)

    for k, target in gbif_synonyms.items():
        if k in v3_preferred and target in v3_preferred:
            continue
        if k in v3_preferred and target not in v3_preferred:
            add_alias(target, k)
        else:
            add_alias(k, target)

    for k, target in avonet_cw.items():
        if k in v3_preferred and target in v3_preferred:
            continue
        if k in v3_preferred and target not in v3_preferred:
            add_alias(target, k)
        else:
            add_alias(k, target)

    for old, new in dart_meta["cons_synonyms"].items():
        canon_new = dart_meta["legacy_to_canonical"].get(new, new)
        if old in v3_preferred and canon_new not in v3_preferred:
            add_alias(canon_new, old)
        else:
            add_alias(old, canon_new)

    # Flatten transitive alias chains & drop cycles/self-links.
    clean_aliases: dict[str, str] = {}
    for k in sorted(raw_aliases):
        tgt = resolve_alias(k, raw_aliases)
        if tgt != k:
            clean_aliases[k] = tgt

    # Fold alias records into canonical records (preserving higher-priority fields already on canonical).
    for alias, canonical in list(clean_aliases.items()):
        src_rec = merged.get(alias)
        if not src_rec:
            continue
        dst_rec = ensure_entry(merged, canonical)
        for k, v in src_rec.items():
            if k in ("massEst", "massSrc", "_massEv", "spanSrc", "_spanEv", "lenSrc", "_lenEv"):
                continue
            if k == "mass":
                if dst_rec.get("mass") is None or (dst_rec.get("massEst") and not src_rec.get("massEst")):
                    dst_rec["mass"] = v
                    dst_rec["massSrc"] = src_rec.get("massSrc")
                    dst_rec["_massEv"] = src_rec.get("_massEv")
                    if src_rec.get("massEst"):
                        dst_rec["massEst"] = True
                    else:
                        dst_rec.pop("massEst", None)
            elif k == "span":
                if dst_rec.get("span") is None:
                    dst_rec["span"] = v
                    dst_rec["spanSrc"] = src_rec.get("spanSrc")
                    dst_rec["_spanEv"] = src_rec.get("_spanEv")
            elif k == "len":
                if dst_rec.get("len") is None:
                    dst_rec["len"] = v
                    dst_rec["lenSrc"] = src_rec.get("lenSrc")
                    dst_rec["_lenEv"] = src_rec.get("_lenEv")
            else:
                set_if_absent(dst_rec, k, v)
        if alias in merged:
            del merged[alias]

    # Drop aliases pointing nowhere and remove empty/metadata-only noise entries.
    clean_aliases = {a: c for a, c in clean_aliases.items() if c in merged and a not in merged}

    # Drop physically impossible bird wingspans using AVONET wing chord bounds and log replacements.
    gap_fills: list[tuple[str, str, str | None, str, str, str, str]] = []
    dropped_spans: dict[str, str] = {}
    for sci, rec in merged.items():
        span = rec.get("span")
        wing = rec.get("wing")
        if span is not None and wing is not None and wing > 0:
            ratio = span / (wing / 10.0)
            if not (2.0 <= ratio <= 6.5):
                old_src = rec.get("spanSrc") or "unknown"
                dropped_spans[sci] = f"{span} ({old_src}_outlier, wing_mm={wing})"
                # Check if wikipedia_prose or rspb had a valid replacement; otherwise let allometry fill below.
                rec.pop("span", None)
                rec.pop("spanSrc", None)
                rec.pop("_spanEv", None)
                for alt_src, alt_map, alt_ev in (
                    ("rspb", rspb.get(sci, {}), rspb.get(sci, {}).get("span_ev")),
                    ("wikipedia_prose", wiki_raw.get(sci, {}), wiki_raw.get(sci, {}).get("span_ev")),
                ):
                    cand = alt_map.get("span")
                    if cand is not None and 2.0 <= (cand / (wing / 10.0)) <= 6.5:
                        rec["span"] = cand
                        rec["spanSrc"] = alt_src
                        rec["_spanEv"] = alt_ev or alt_src
                        break
    if dropped_spans:
        print(f"[sanity] Dropped {len(dropped_spans)} impossible wingspan outlier(s)", flush=True)

    # Reject impossible Wikipedia body lengths smaller than 45% of folded wing chord for Aves.
    for sci, rec in merged.items():
        if rec.get("lenSrc") == "wikipedia_prose" and rec.get("len") is not None and rec.get("wing") is not None and rec["wing"] > 0:
            if rec.get("cls") in (None, "Aves") and rec["len"] < 0.45 * (rec["wing"] / 10.0):
                rec.pop("len", None)
                rec.pop("lenSrc", None)
                rec.pop("_lenEv", None)

    # Order-calibrated AVONET wing_mm allometric fallback for remaining birds without a published wingspan.
    ratios_by_order: dict[str, list[float]] = defaultdict(list)
    all_ratios: list[float] = []
    for rec in merged.values():
        span = rec.get("span")
        wing = rec.get("wing")
        if span is not None and wing is not None and wing > 0 and rec.get("cls") in (None, "Aves"):
            r = span / (wing / 10.0)
            if 2.0 <= r <= 6.5:
                all_ratios.append(r)
                if rec.get("ord"):
                    ratios_by_order[rec["ord"]].append(r)
    global_ratio = statistics.median(all_ratios) if all_ratios else 3.287
    order_ratio = {
        ord_name: statistics.median(vals) if len(vals) >= 5 else global_ratio
        for ord_name, vals in ratios_by_order.items()
    }
    for sci, rec in merged.items():
        if rec.get("span") is None and rec.get("wing") is not None and rec["wing"] > 0:
            ord_name = rec.get("ord")
            ratio = order_ratio.get(ord_name, global_ratio) if ord_name else global_ratio
            est = round((rec["wing"] / 10.0) * ratio, 1)
            if 5.0 <= est <= 370.0:
                rec["span"] = est
                rec["spanEst"] = True
                rec["spanSrc"] = "avonet_allometric"
                rec["_spanEv"] = f"AVONET wing_mm={rec['wing']} * {ratio:.3f} ({ord_name or 'global'} median)"

    # Build full gap_fills audit log.
    CONFIDENCE_OF_SOURCE = {
        "rspb": "measured",
        "curated_bats": "measured",
        "curated_insects": "measured",
        "wikidata": "measured",
        "wikipedia_prose": "extracted",
        "avonet_allometric": "estimated",
        "amphibio_allometric": "estimated",
    }
    for sci in sorted(merged):
        r = merged[sci]
        ms = r.get("massSrc")
        if ms in CONFIDENCE_OF_SOURCE and r.get("mass") is not None:
            gap_fills.append((
                sci,
                "mass_g",
                None,
                f"{r['mass']} g",
                ms,
                CONFIDENCE_OF_SOURCE[ms],
                str(r.get("_massEv") or ms),
            ))
        ss = r.get("spanSrc")
        if ss in ("rspb", "wikipedia_prose", "curated_bats", "avonet_allometric") and r.get("span") is not None:
            gap_fills.append((
                sci,
                "wingspan_cm",
                dropped_spans.get(sci),
                f"{r['span']} cm",
                ss,
                CONFIDENCE_OF_SOURCE[ss],
                str(r.get("_spanEv") or ss),
            ))
        elif sci in dropped_spans:
            gap_fills.append((
                sci,
                "wingspan_cm",
                dropped_spans[sci],
                "REMOVED",
                "physics_filter",
                "removed",
                dropped_spans[sci],
            ))
        ls = r.get("lenSrc")
        if ls in ("rspb", "wikipedia_prose", "curated_bats") and r.get("len") is not None:
            gap_fills.append((
                sci,
                "length_cm",
                None,
                f"{r['len']} cm",
                ls,
                CONFIDENCE_OF_SOURCE[ls],
                str(r.get("_lenEv") or ls),
            ))

    # 5. Attach UK Conservation (BoCC5, Schedule 1, guilds) + Art metadata (Fugleramme slug, Bat plate flag).
    bocc_red = dart_meta["bocc_red"]
    bocc_amber = dart_meta["bocc_amber"]
    sch1 = dart_meta["sch1"]
    guilds_map = dart_meta["guilds"]
    v3_to_legacy = dart_meta["v3_to_legacy"]

    # Reverse alias lookup so conservation or Fugleramme lookup works under legacy names too.
    canon_to_aliases: dict[str, list[str]] = defaultdict(list)
    for a, c in clean_aliases.items():
        canon_to_aliases[c].append(a)

    for sci, rec in merged.items():
        names_for_sci = [sci, *canon_to_aliases.get(sci, [])]
        if sci in v3_to_legacy:
            names_for_sci.append(v3_to_legacy[sci])

        if any(n in bocc_red for n in names_for_sci):
            rec["bocc5"] = "red"
        elif any(n in bocc_amber for n in names_for_sci):
            rec["bocc5"] = "amber"
        if any(n in sch1 for n in names_for_sci):
            rec["sch1"] = True
        g_list = [g for g, gset in guilds_map.items() if any(n in gset for n in names_for_sci)]
        if g_list:
            rec["guilds"] = sorted(g_list)

        for n in names_for_sci:
            slug = slugify_sci(n)
            if slug in fug_slugs:
                rec["fug"] = slug
                break
        if any(n in bat_scis for n in names_for_sci):
            rec["batPlate"] = True

    # 6. Helper to resolve canonical + check critical guardrails before writing any output.
    def resolve_rec(sci: str) -> tuple[str, dict[str, Any] | None]:
        canon = clean_aliases.get(sci, sci)
        return canon, merged.get(canon)

    print("\n--- Critical Species Verification ---")
    missing_critical: list[str] = []
    for crit in CRITICAL_SPECIES:
        canon, rec = resolve_rec(crit)
        if not rec or rec.get("mass") is None:
            missing_critical.append(crit)
            print(f"  MISSING : {crit} (canon={canon})")
        else:
            print(
                f"  OK      : {crit:26s} -> {canon:24s} | mass={rec.get('mass')} g"
                f"{' (est)' if rec.get('massEst') else ''} | {rec.get('ord','?')}/{rec.get('fam','?')}"
            )

    if len(merged) < args.min_species:
        print(f"ERROR: Only {len(merged):,} species compiled (< --min-species {args.min_species:,}). Refusing to write.", file=sys.stderr)
        return 1
    if missing_critical:
        print(f"ERROR: Missing critical species masses: {', '.join(missing_critical)}", file=sys.stderr)
        return 1

    # Extract local RSPB research prose map before compiling outputs (excluded from mobile app bundle).
    rspb_research_map: dict[str, dict[str, Any]] = {}
    for sci in sorted(merged):
        r_res = merged[sci].pop("_rspbResearch", None)
        if isinstance(r_res, dict) and r_res.get("slug"):
            rspb_research_map[sci] = r_res

    ref_audio_rows, audio_cand_rows = load_curated_audio(raw_dir, repo_root)

    # 7. Emit all 3 formats to out_dir.
    out_dir.mkdir(parents=True, exist_ok=True)
    generated_at = utc_now()

    db_path = out_dir / "species.db"
    db_gz_path = out_dir / "species.db.gz"
    build_sqlite(
        db_path,
        generated_at=generated_at,
        species=merged,
        aliases=clean_aliases,
        gap_fills=gap_fills,
        rspb_research=rspb_research_map,
        reference_audio=ref_audio_rows,
        audio_candidates=audio_cand_rows,
    )
    db_raw_bytes = db_path.read_bytes()
    db_gz_bytes = gzip_bytes(db_raw_bytes)
    atomic_write_bytes(db_gz_path, db_gz_bytes)
    atomic_write_bytes(
        out_dir / "rspb_research.json",
        (json.dumps(rspb_research_map, indent=2, ensure_ascii=False) + "\n").encode("utf-8"),
    )

    split_sizes = build_split_json(
        out_dir / "split",
        generated_at=generated_at,
        chunk_count=args.chunks,
        species=merged,
        aliases=clean_aliases,
    )
    single_raw_sz, single_gz_sz = build_single_json(
        out_dir,
        generated_at=generated_at,
        species=merged,
        aliases=clean_aliases,
    )

    # Gap-fill audit JSON summary
    audit_by_src: dict[str, int] = defaultdict(int)
    audit_by_field: dict[str, int] = defaultdict(int)
    audit_by_conf: dict[str, int] = defaultdict(int)
    for _, fld, _, _, src, conf, _ in gap_fills:
        audit_by_src[f"{fld}:{src}"] += 1
        audit_by_field[fld] += 1
        audit_by_conf[conf] += 1
    audit_summary = {
        "generated_at": generated_at,
        "total_gap_fills": len(gap_fills),
        "by_field": dict(audit_by_field),
        "by_confidence": dict(audit_by_conf),
        "by_field_source": dict(sorted(audit_by_src.items())),
        "outliers_replaced": [{"sci": k, "old": v} for k, v in sorted(dropped_spans.items())],
    }
    atomic_write_bytes(
        out_dir / "gap_fill_audit.json",
        (json.dumps(audit_summary, indent=2) + "\n").encode("utf-8"),
    )

    if not args.no_install:
        install_path = Path(args.install_db)
        if not install_path.is_absolute():
            install_path = (repo_root / install_path).resolve()
        # NEVER bundle copyrighted RSPB prose (`rspb_research`) or raw audio candidates in the tracked mobile app DB asset.
        app_db_path = out_dir / "species_app.db"
        build_sqlite(
            app_db_path,
            generated_at=generated_at,
            species=merged,
            aliases=clean_aliases,
            gap_fills=gap_fills,
            rspb_research=None,
            reference_audio=ref_audio_rows,
            audio_candidates=None,
        )
        app_gz_bytes = gzip_bytes(app_db_path.read_bytes())
        if len(app_gz_bytes) > 6_500_000:
            build_sqlite(
                app_db_path,
                generated_at=generated_at,
                species=merged,
                aliases=clean_aliases,
                gap_fills=None,
                rspb_research=None,
                reference_audio=ref_audio_rows,
                audio_candidates=None,
            )
            app_gz_bytes = gzip_bytes(app_db_path.read_bytes())
        atomic_write_bytes(install_path, app_gz_bytes)
        print(f"\nInstalled bundled asset: {install_path} ({len(app_gz_bytes):,} B)")

    # 8. Coverage report across all 6 models.
    cov_fields = (
        ("mass", lambda r: r.get("mass") is not None),
        ("span", lambda r: r.get("span") is not None),
        ("len", lambda r: r.get("len") is not None),
        ("tax", lambda r: bool(r.get("ord") and r.get("fam"))),
        ("hab", lambda r: bool(r.get("hab"))),
        ("mig", lambda r: bool(r.get("mig"))),
        ("breed", lambda r: r.get("clutchMin") is not None or bool(r.get("nest"))),
        ("iucn", lambda r: bool(r.get("iucn"))),
    )
    report: dict[str, Any] = {
        "generated_at": generated_at,
        "species_count": len(merged),
        "alias_count": len(clean_aliases),
        "formats": {
            "sqlite": {"raw_bytes": len(db_raw_bytes), "gz_bytes": len(db_gz_bytes)},
            "split_json": split_sizes,
            "single_json": {"raw_bytes": single_raw_sz, "gz_bytes": single_gz_sz},
        },
        "models": {},
    }

    print("\n--- Compiled Output Sizes (All 3 Formats) ---")
    print(f"  1. SQLite (`species.db` / `.gz`)        : {len(db_raw_bytes)/1e6:5.2f} MB raw  | {len(db_gz_bytes)/1e6:5.2f} MB .gz")
    print(
        f"  2. Split JSON (index + {args.chunks} chunks)     : "
        f"{(split_sizes['index_raw']+split_sizes['chunks_raw'])/1e6:5.2f} MB raw  | "
        f"{split_sizes['index_gz']/1e3:5.0f} KB index.gz + {split_sizes['chunks_gz']/1e6:4.2f} MB chunks.gz"
    )
    print(f"  3. Single JSON (`species.json` / `.gz`) : {single_raw_sz/1e6:5.2f} MB raw  | {single_gz_sz/1e6:5.2f} MB .gz")

    print("\n--- Model Field Coverage ---")
    print(f"  {'Model':16s} {'Species':>7s} | {'Mass':>6s} {'Span':>6s} {'Len':>6s} {'Ord/Fam':>7s} {'Hab':>6s} {'Mig':>6s} {'Breed':>6s} {'IUCN':>6s}")
    for model_id, mset in model_sets.items():
        if not mset:
            continue
        resolved = [resolve_rec(s)[1] for s in mset]
        n = len(mset)
        counts = {fname: sum(1 for r in resolved if r is not None and pred(r)) for fname, pred in cov_fields}
        pcts = {fname: round(100.0 * c / n, 1) for fname, c in counts.items()}
        report["models"][model_id] = {"species": n, "counts": counts, "pct": pcts}
        print(
            f"  {model_id:16s} {n:7,d} | "
            f"{pcts['mass']:5.1f}% {pcts['span']:5.1f}% {pcts['len']:5.1f}% "
            f"{pcts['tax']:6.1f}% {pcts['hab']:5.1f}% {pcts['mig']:5.1f}% "
            f"{pcts['breed']:5.1f}% {pcts['iucn']:5.1f}%"
        )

    atomic_write_bytes(
        out_dir / "coverage_report.json",
        (json.dumps(report, indent=2) + "\n").encode("utf-8"),
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
