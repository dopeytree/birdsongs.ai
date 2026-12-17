#!/usr/bin/env python3
"""Local read-only web server for exploring and testing `species.db` (SQLite + FTS5).

Stdlib only (zero third-party dependencies). Run from repo root:
    python3 tool/species_data/explore_db.py --port 8765
"""

from __future__ import annotations

import argparse
import csv
from datetime import datetime, timezone
import gzip
import io
import json
import os
import re
import sqlite3
import struct
import sys
import threading
import time
import urllib.parse
import webbrowser
from collections import Counter, defaultdict
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

try:
    from sync_artwork import artist_name_for_source, title_case_credit  # type: ignore[import-not-found]
except ImportError:
    _sync_mod_path = Path(__file__).with_name("sync_artwork.py")
    if _sync_mod_path.is_file():
        import importlib.util

        _spec = importlib.util.spec_from_file_location("sync_artwork", _sync_mod_path)
        assert _spec and _spec.loader
        _sync_mod = importlib.util.module_from_spec(_spec)
        _spec.loader.exec_module(_sync_mod)
        artist_name_for_source = _sync_mod.artist_name_for_source
        title_case_credit = _sync_mod.title_case_credit
    else:
        def title_case_credit(text: str) -> str:
            return re.sub(r"(^|[\s\-/'])([a-z\u00e0-\u024f])", lambda m: m.group(1) + m.group(2).upper(), str(text or "").strip())

        def artist_name_for_source(source_key: str | None) -> str:
            return title_case_credit(str(source_key or ""))

SCI_RE = re.compile(r"^([A-Z][a-z-]+)\s+([a-z][a-z-]+)(?:\s+[a-z][a-z-]+)?$")
NON_BIOLOGICAL_FIRST_WORDS = {"Human", "Noise", "Environmental", "Engine", "Power", "Vehicle", "Gunshot", "Fireworks"}

MODEL_FILE_MAP = [
    ("plus-v3-uk", "birdnet_plus_v3.0_british-isles_labels.txt", "BirdNET+ V3.0 UK"),
    ("perch-v2-uk", "perch_v2_british-isles_labels.txt", "Perch v2 UK"),
    ("v3-preview-uk", "birdnet_v3.0_preview_british-isles_labels.txt", "V3.0 Preview UK"),
    ("bnl-v3-10k", "bnl_v3_10k_labels.csv", "BirdNET+ 10K"),
    ("birdnet-v24", "birdnet_v2.4_labels.txt", "BirdNET v2.4"),
    ("plus-v3-global", "birdnet_plus_v3.0_labels.txt", "BirdNET+ V3.0 Global"),
    ("perch-v2-global", "perch_v2_labels.txt", "Perch v2 Global"),
]

SORT_COLUMNS = {
    "sci": "sci COLLATE NOCASE",
    "common": "LOWER(common)",
    "mass_g": "mass_g",
    "wingspan_cm": "wingspan_cm",
    "length_cm": "length_cm",
    "hwi": "hwi",
    "family": "LOWER(COALESCE(order_name,'')) || '|' || LOWER(COALESCE(family,'')) || '|' || LOWER(sci)",
    "lifespan_y": "lifespan_y",
    "gbif_count": "gbif_count",
    "rarity": "(CASE WHEN iucn_rank IS NOT NULL THEN (5 - iucn_rank) ELSE 4.5 END) * 1e9 + MIN(COALESCE(gbif_count, 10000000), 100000000)",
}

FLAG_SQL = {
    "has_mass": "mass_g IS NOT NULL",
    "missing_mass": "mass_g IS NULL",
    "mass_est": "mass_est = 1",
    "bocc_red": "bocc5 = 'red'",
    "bocc_amber": "bocc5 = 'amber'",
    "sch1": "schedule1 = 1",
    "bat_plate": "bat_plate = 1",
    "has_fug": "fugleramme_slug IS NOT NULL AND fugleramme_slug != ''",
    "has_span": "wingspan_cm IS NOT NULL",
    "span_measured": "wingspan_cm IS NOT NULL AND COALESCE(span_est, 0) = 0",
    "span_est": "span_est = 1",
    "has_rspb": "rspb_slug IS NOT NULL AND rspb_slug != ''",
    "has_wiki_p2": "wiki_p2 IS NOT NULL AND wiki_p2 != ''",
}


def clean_sci(raw: object) -> str | None:
    if not isinstance(raw, str):
        raw = str(raw or "")
    s = " ".join(raw.strip().split())
    m = SCI_RE.match(s)
    if not m or m.group(1) in NON_BIOLOGICAL_FIRST_WORDS:
        return None
    return f"{m.group(1)} {m.group(2)}"


def parse_label_scis(path: Path) -> set[str]:
    scis: set[str] = set()
    if not path.exists():
        return scis
    text = path.read_text(encoding="utf-8", errors="replace")
    if path.suffix.lower() == ".csv":
        first_line = next((ln for ln in text.splitlines() if ln.strip()), "")
        delim = ";" if ";" in first_line else ("\t" if "\t" in first_line else ",")
        reader = csv.reader(io.StringIO(text), delimiter=delim)
        first_row = next(reader, None)
        sci_idx = 1
        rows: list[list[str]] = []
        if first_row:
            if any(any(tok in col.lower() for tok in ("sci", "species", "name")) for col in first_row):
                for idx, col in enumerate(first_row):
                    if "sci" in col.lower():
                        sci_idx = idx
            else:
                if clean_sci(first_row[0]) is not None:
                    sci_idx = 0
                rows.append(first_row)
        rows.extend(reader)
        for row in rows:
            if len(row) > sci_idx:
                sci = clean_sci(row[sci_idx])
                if sci:
                    scis.add(sci)
    else:
        for line in text.splitlines():
            line = line.strip()
            if not line:
                continue
            if ";" in line:
                part = line.split(";", 2)[1]
            elif "_" in line:
                left = line.split("_", 1)[0]
                part = left if " " in left else ""
            else:
                part = line
            sci = clean_sci(part)
            if sci:
                scis.add(sci)
    return scis


def resolve_db_path(repo_root: Path, requested: str) -> Path:
    db_path = Path(requested)
    if not db_path.is_absolute():
        db_path = (repo_root / db_path).resolve()
    if db_path.exists():
        return db_path

    gz_path = repo_root / "assets" / "data" / "species.db.gz"
    if gz_path.exists():
        tmp_db = Path("/tmp/birdsongs_species_explorer.db")
        if not tmp_db.exists() or gz_path.stat().st_mtime > tmp_db.stat().st_mtime:
            print(f"[explore_db] Decompressing {gz_path} -> {tmp_db} ...", flush=True)
            with gzip.open(gz_path, "rb") as src:
                tmp_out = tmp_db.with_suffix(".db.tmp")
                tmp_out.write_bytes(src.read())
                os.replace(tmp_out, tmp_db)
        return tmp_db

    raise FileNotFoundError(f"Could not find {db_path} or {gz_path}")


class ExplorerState:
    def __init__(self, repo_root: Path, db_path: Path) -> None:
        self.repo_root = repo_root
        self.db_path = db_path
        self.html_path = repo_root / "tool" / "species_data" / "explorer.html"
        self._tls = threading.local()

        # Precompute model membership mapped through canonical aliases.
        self.model_info: list[dict[str, Any]] = []
        self.model_canonicals: dict[str, set[str]] = {}
        self.sci_models: dict[str, list[str]] = defaultdict(list)

        conn = self.conn()
        alias_map = {
            row["alias"]: row["canonical"]
            for row in conn.execute("SELECT alias, canonical FROM aliases")
        }
        species_set = {row["sci"] for row in conn.execute("SELECT sci FROM species")}
        labels_dir = repo_root / "data" / "raw" / "labels"
        if labels_dir.exists():
            for mid, fname, label in MODEL_FILE_MAP:
                raw_scis = parse_label_scis(labels_dir / fname)
                if not raw_scis:
                    continue
                resolved: set[str] = set()
                for s in raw_scis:
                    c = alias_map.get(s, s)
                    if c in species_set:
                        resolved.add(c)
                self.model_canonicals[mid] = resolved
                self.model_info.append({"id": mid, "label": label, "count": len(resolved)})
                for c in resolved:
                    self.sci_models[c].append(mid)

        # Static stats payload parts
        cov_path = repo_root / "data" / "raw" / "compiled" / "coverage_report.json"
        self.coverage_report = json.loads(cov_path.read_text(encoding="utf-8")) if cov_path.exists() else None
        audit_path = repo_root / "data" / "raw" / "compiled" / "gap_fill_audit.json"
        self.audit_summary = json.loads(audit_path.read_text(encoding="utf-8")) if audit_path.exists() else None
        gz_path = repo_root / "assets" / "data" / "species.db.gz"
        self.db_bytes = db_path.stat().st_size
        self.gz_bytes = gz_path.stat().st_size if gz_path.exists() else None
        self._img_probe_cache: dict[tuple[str, int, int], dict[str, Any]] = {}
        self._audio_lookup_cache: dict[str, tuple[tuple[int, int], dict[str, dict[str, Any]]]] = {}
        self._media_index_cache: tuple[tuple[int, ...], dict[str, Any]] | None = None

    def conn(self) -> sqlite3.Connection:
        c = getattr(self._tls, "conn", None)
        if c is None:
            c = sqlite3.connect(f"file:{self.db_path}?mode=ro", uri=True, check_same_thread=False)
            c.row_factory = sqlite3.Row
            c.execute("PRAGMA query_only = ON;")
            c.execute("PRAGMA temp_store = MEMORY;")
            self._tls.conn = c
        return c

    def resolve_exact_or_alias(self, query: str) -> tuple[dict[str, Any] | None, str | None]:
        conn = self.conn()
        q = query.strip()
        if not q:
            return None, None
        row = conn.execute("SELECT * FROM species WHERE sci = ? COLLATE NOCASE LIMIT 1", (q,)).fetchone()
        if row is not None:
            return dict(row), None
        arow = conn.execute("SELECT canonical FROM aliases WHERE alias = ? COLLATE NOCASE LIMIT 1", (q,)).fetchone()
        if arow is not None:
            canon = arow["canonical"]
            srow = conn.execute("SELECT * FROM species WHERE sci = ? LIMIT 1", (canon,)).fetchone()
            if srow is not None:
                return dict(srow), q
        return None, None

    def stats(self) -> dict[str, Any]:
        conn = self.conn()
        meta = {r["key"]: r["value"] for r in conn.execute("SELECT key, value FROM meta")}
        summary = dict(
            conn.execute(
                """
                SELECT
                  COUNT(*) AS total_species,
                  SUM(CASE WHEN mass_g IS NOT NULL THEN 1 ELSE 0 END) AS has_mass,
                  SUM(CASE WHEN mass_est = 1 THEN 1 ELSE 0 END) AS mass_est,
                  SUM(CASE WHEN wingspan_cm IS NOT NULL THEN 1 ELSE 0 END) AS has_span,
                  SUM(CASE WHEN wingspan_cm IS NOT NULL AND COALESCE(span_est, 0) = 0 THEN 1 ELSE 0 END) AS has_span_measured,
                  SUM(CASE WHEN span_est = 1 THEN 1 ELSE 0 END) AS span_est,
                  SUM(CASE WHEN length_cm IS NOT NULL THEN 1 ELSE 0 END) AS has_len,
                  SUM(CASE WHEN iucn IS NOT NULL THEN 1 ELSE 0 END) AS has_iucn,
                  SUM(CASE WHEN bocc5 = 'red' THEN 1 ELSE 0 END) AS bocc_red,
                  SUM(CASE WHEN bocc5 = 'amber' THEN 1 ELSE 0 END) AS bocc_amber,
                  SUM(CASE WHEN schedule1 = 1 THEN 1 ELSE 0 END) AS sch1,
                  SUM(CASE WHEN bat_plate = 1 THEN 1 ELSE 0 END) AS bat_plate,
                  SUM(CASE WHEN fugleramme_slug IS NOT NULL AND fugleramme_slug != '' THEN 1 ELSE 0 END) AS has_fug,
                  SUM(CASE WHEN rspb_slug IS NOT NULL AND rspb_slug != '' THEN 1 ELSE 0 END) AS has_rspb,
                  SUM(CASE WHEN wiki_p2 IS NOT NULL AND wiki_p2 != '' THEN 1 ELSE 0 END) AS has_wiki_p2
                FROM species
                """
            ).fetchone()
        )
        alias_count = conn.execute("SELECT COUNT(*) FROM aliases").fetchone()[0]
        by_class = [
            {"taxonClass": r["cls"] or "Unknown", "count": r["c"]}
            for r in conn.execute(
                "SELECT COALESCE(taxon_class, 'Unknown') AS cls, COUNT(*) AS c FROM species GROUP BY cls ORDER BY c DESC"
            )
        ]
        gap_counts: dict[str, int] = {}
        try:
            for r in conn.execute("SELECT field || ':' || source AS k, COUNT(*) AS c FROM gap_fills GROUP BY field, source ORDER BY c DESC"):
                gap_counts[r["k"]] = r["c"]
        except sqlite3.OperationalError:
            pass
        rspb_research_count = 0
        try:
            rspb_research_count = conn.execute("SELECT COUNT(*) FROM rspb_research").fetchone()[0]
        except sqlite3.OperationalError:
            pass
        curated_audio_species = 0
        try:
            curated_audio_species = conn.execute("SELECT COUNT(DISTINCT sci) FROM reference_audio").fetchone()[0]
        except sqlite3.OperationalError:
            pass
        summary["rspbResearch"] = rspb_research_count
        summary["curatedAudioSpecies"] = curated_audio_species
        media_idx = self._media_index()
        return {
            "meta": meta,
            "dbBytes": self.db_bytes,
            "gzBytes": self.gz_bytes,
            "aliasCount": alias_count,
            "summary": summary,
            "byClass": by_class,
            "models": self.model_info,
            "coverageReport": self.coverage_report,
            "auditSummary": self.audit_summary,
            "gapCounts": gap_counts,
            "artworkSources": media_idx["artworkSources"],
            "audioSources": media_idx["audioSources"],
            "mediaSummary": media_idx["summary"],
        }

    def query_species(
        self,
        *,
        q: str = "",
        cls: str = "",
        model: str = "",
        flag: str = "",
        art_source: str = "",
        audio_source: str = "",
        sort: str = "sci",
        direction: str = "asc",
        limit: int = 100,
        offset: int = 0,
    ) -> dict[str, Any]:
        t0 = time.perf_counter()
        conn = self.conn()
        q_trim = q.strip()
        limit = max(1, min(250, limit))
        offset = max(0, offset)
        dir_sql = "DESC" if direction.lower() == "desc" else "ASC"
        sort_expr = SORT_COLUMNS.get(sort, SORT_COLUMNS["sci"])
        order_clause = f"ORDER BY CASE WHEN ({sort_expr}) IS NULL THEN 1 ELSE 0 END ASC, ({sort_expr}) {dir_sql}, sci ASC"

        media_idx = self._media_index()
        media_by_sci: dict[str, dict[str, Any]] = media_idx["by_sci"]

        def enrich_media(r: dict[str, Any]) -> dict[str, Any]:
            m = media_by_sci.get(r["sci"])
            if m is None:
                r["hasArtwork"] = False
                r["isDrp"] = False
                r["hasAnimated"] = False
                r["animatedCount"] = 0
                r["variantCount"] = 0
                r["artSource"] = ""
                r["artOrigSource"] = None
                r["hasAudio"] = False
                r["audioSource"] = ""
                r["audioCount"] = 0
                r["hasSynced"] = False
            else:
                r["hasArtwork"] = m["hasArtwork"]
                r["isDrp"] = m["isDrp"]
                r["hasAnimated"] = m["hasAnimated"]
                r["animatedCount"] = m["animatedCount"]
                r["variantCount"] = m["variantCount"]
                r["artSource"] = m["artSource"]
                r["artOrigSource"] = m["artOrigSource"]
                r["hasAudio"] = m["hasAudio"]
                r["audioSource"] = m["audioSource"]
                r["audioCount"] = m["audioCount"]
                r["hasSynced"] = m["hasSynced"]
            return r

        # Comma-separated species list shortcut (e.g. "Astur gentilis, Coloeus monedula, ...")
        if "," in q_trim:
            items = [tok.strip() for tok in q_trim.split(",") if tok.strip()]
            seen: set[str] = set()
            matched_rows: list[dict[str, Any]] = []
            for item in items:
                row, alias_hit = self.resolve_exact_or_alias(item)
                if row and row["sci"] not in seen:
                    seen.add(row["sci"])
                    row["matchedAlias"] = alias_hit
                    matched_rows.append(enrich_media(row))
            elapsed = round((time.perf_counter() - t0) * 1000.0, 2)
            return {
                "total": len(matched_rows),
                "limit": limit,
                "offset": 0,
                "elapsedMs": elapsed,
                "rows": matched_rows[offset : offset + limit],
            }

        where_parts: list[str] = []
        params: list[Any] = []

        if cls and cls != "all":
            if cls == "Unknown":
                where_parts.append("(taxon_class IS NULL OR taxon_class = '')")
            else:
                where_parts.append("taxon_class = ?")
                params.append(cls)

        media_flags = {
            "has_artwork",
            "missing_artwork",
            "has_animated",
            "dr_rose_pipistrelle",
            "has_variants",
            "has_audio",
            "missing_audio",
            "synced_ready",
        }
        media_sorts = {"art_source", "audio_source", "media_status"}

        if flag in FLAG_SQL:
            where_parts.append(FLAG_SQL[flag])

        exact_row: dict[str, Any] | None = None
        exact_alias: str | None = None
        if q_trim:
            exact_row, exact_alias = self.resolve_exact_or_alias(q_trim)
            tokens = [m.group(0) for m in re.finditer(r"[A-Za-z0-9]+", q_trim) if m.group(0)]
            if tokens:
                fts_q = " ".join(f'"{t}"*' for t in tokens)
                if exact_row is not None:
                    where_parts.append("(s.sci = ? OR s.rowid IN (SELECT rowid FROM species_fts WHERE species_fts MATCH ?))")
                    params.extend([exact_row["sci"], fts_q])
                else:
                    where_parts.append("s.rowid IN (SELECT rowid FROM species_fts WHERE species_fts MATCH ?)")
                    params.append(fts_q)
            elif exact_row is not None:
                where_parts.append("s.sci = ?")
                params.append(exact_row["sci"])
            else:
                # Query contains only punctuation — return 0 safely.
                elapsed = round((time.perf_counter() - t0) * 1000.0, 2)
                return {"total": 0, "limit": limit, "offset": offset, "elapsedMs": elapsed, "rows": []}

        where_sql = ("WHERE " + " AND ".join(where_parts)) if where_parts else ""
        cols_sql = (
            "s.sci, s.common, s.taxon_class, s.order_name, s.family, s.authority, "
            "s.mass_g, s.mass_est, s.wingspan_cm, s.span_est, s.mass_source, s.span_source, s.length_cm, s.iucn, s.iucn_rank, "
            "s.gbif_count, s.bocc5, s.schedule1, s.bat_plate, s.fugleramme_slug, s.rspb_slug, s.habitat, s.region"
        )

        def matches_media(sci: str) -> bool:
            m = media_by_sci.get(sci)
            if flag in media_flags:
                if flag == "has_artwork" and not (m and m["hasArtwork"]):
                    return False
                if flag == "missing_artwork" and (m and m["hasArtwork"]):
                    return False
                if flag == "has_animated" and not (m and m["hasAnimated"]):
                    return False
                if flag == "dr_rose_pipistrelle" and not (m and m["isDrp"]):
                    return False
                if flag == "has_variants" and not (m and m["variantCount"] > 0):
                    return False
                if flag == "has_audio" and not (m and m["hasAudio"]):
                    return False
                if flag == "missing_audio" and (m and m["hasAudio"]):
                    return False
                if flag == "synced_ready" and not (m and m["hasSynced"]):
                    return False
            if art_source:
                if not (m and art_source in m["artSourceTags"]):
                    return False
            if audio_source:
                if not (m and m["audioSource"] == audio_source):
                    return False
            return True

        art_src_q = art_source.strip()
        aud_src_q = audio_source.strip()
        art_source = art_src_q
        audio_source = aud_src_q
        needs_py_filter = (
            flag in media_flags
            or bool(art_source)
            or bool(audio_source)
            or sort in media_sorts
        )

        model_set = self.model_canonicals.get(model) if model and model != "all" else None
        if model_set is not None or needs_py_filter:
            sql = f"SELECT {cols_sql} FROM species s {where_sql} {order_clause}"
            all_rows = [
                enrich_media(dict(r))
                for r in conn.execute(sql, params)
                if (model_set is None or r["sci"] in model_set) and matches_media(r["sci"])
            ]
            if sort == "art_source":
                rev = dir_sql == "DESC"
                non_empty = [r for r in all_rows if r["artSource"]]
                empty = [r for r in all_rows if not r["artSource"]]
                non_empty.sort(
                    key=lambda r: (
                        (r["artOrigSource"] or r["artSource"]).lower() if r["isDrp"] and r["artOrigSource"] else r["artSource"].lower(),
                        r["sci"].lower(),
                    ),
                    reverse=rev,
                )
                all_rows = non_empty + empty
            elif sort == "audio_source":
                rev = dir_sql == "DESC"
                non_empty = [r for r in all_rows if r["audioSource"]]
                empty = [r for r in all_rows if not r["audioSource"]]
                non_empty.sort(key=lambda r: (r["audioSource"].lower(), r["sci"].lower()), reverse=rev)
                all_rows = non_empty + empty
            elif sort == "media_status":
                rev = dir_sql == "DESC"
                all_rows.sort(
                    key=lambda r: (
                        int(bool(r["hasSynced"])),
                        int(bool(r["hasAnimated"])),
                        int(bool(r["isDrp"])),
                        int(bool(r["hasArtwork"])),
                        int(bool(r["hasAudio"])),
                        int(r["variantCount"] or 0),
                    ),
                    reverse=rev,
                )
            total = len(all_rows)
            page_rows = all_rows[offset : offset + limit]
        else:
            total = conn.execute(f"SELECT COUNT(*) FROM species s {where_sql}", params).fetchone()[0]
            sql = f"SELECT {cols_sql} FROM species s {where_sql} {order_clause} LIMIT ? OFFSET ?"
            page_rows = [enrich_media(dict(r)) for r in conn.execute(sql, [*params, limit, offset])]

        if exact_row is not None and offset == 0:
            # Pin exact / alias match to the very top for instant feedback.
            canon = exact_row["sci"]
            in_filter = any(r["sci"] == canon for r in page_rows)
            if in_filter:
                page_rows = [r for r in page_rows if r["sci"] != canon]
            if (model_set is None or canon in model_set) and matches_media(canon):
                pinned = enrich_media({k: exact_row.get(k) for k in (
                    "sci", "common", "taxon_class", "order_name", "family", "authority",
                    "mass_g", "mass_est", "wingspan_cm", "span_est", "mass_source", "span_source", "length_cm", "iucn", "iucn_rank",
                    "gbif_count", "bocc5", "schedule1", "bat_plate", "fugleramme_slug", "rspb_slug", "habitat", "region"
                )})
                pinned["matchedAlias"] = exact_alias
                pinned["exactMatch"] = True
                if not in_filter and not where_parts and not needs_py_filter:
                    total += 1
                page_rows.insert(0, pinned)
                page_rows = page_rows[:limit]

        elapsed = round((time.perf_counter() - t0) * 1000.0, 2)
        return {
            "total": total,
            "limit": limit,
            "offset": offset,
            "elapsedMs": elapsed,
            "rows": page_rows,
        }

    def species_detail(self, raw_sci: str) -> dict[str, Any] | None:
        t0 = time.perf_counter()
        row, alias_hit = self.resolve_exact_or_alias(raw_sci)
        if row is None:
            return None
        canon = row["sci"]
        conn = self.conn()
        aliases = [r["alias"] for r in conn.execute("SELECT alias FROM aliases WHERE canonical = ? ORDER BY alias", (canon,))]
        gaps: list[dict[str, Any]] = []
        try:
            gaps = [
                dict(r)
                for r in conn.execute(
                    "SELECT field, old_value, new_value, source, confidence, evidence FROM gap_fills WHERE sci = ? ORDER BY id",
                    (canon,),
                )
            ]
        except sqlite3.OperationalError:
            pass
        rspb_research: dict[str, Any] | None = None
        try:
            r_row = conn.execute("SELECT * FROM rspb_research WHERE sci = ? LIMIT 1", (canon,)).fetchone()
            if r_row is not None:
                rspb_research = dict(r_row)
                for src_k, dst_k, fallback in (
                    ("key_facts_json", "keyFacts", {}),
                    ("sections_json", "sections", []),
                ):
                    raw_j = rspb_research.pop(src_k, None)
                    try:
                        rspb_research[dst_k] = json.loads(raw_j) if raw_j else fallback
                    except Exception:
                        rspb_research[dst_k] = fallback
        except sqlite3.OperationalError:
            pass
        audio_ds, ref_audio, slot1_info = self.species_curated_audio(canon)
        art_info = self.species_artwork_info(
            canon,
            fugleramme_slug=row.get("fugleramme_slug"),
            bat_plate=int(row.get("bat_plate") or 0),
        )
        has_synced_audio = bool(
            art_info
            and art_info.get("animatedArt")
            and slot1_info
            and slot1_info.get("url")
        )
        elapsed = round((time.perf_counter() - t0) * 1000.0, 2)
        return {
            "species": row,
            "matchedAlias": alias_hit,
            "aliases": aliases,
            "models": self.sci_models.get(canon, []),
            "gapFills": gaps,
            "rspbResearch": rspb_research,
            "artwork": art_info,
            "audioDataset": audio_ds,
            "referenceAudio": ref_audio,
            "slot1": slot1_info,
            "hasSyncedAudio": has_synced_audio,
            "elapsedMs": elapsed,
        }

    def query_audit(
        self,
        *,
        field: str = "",
        source: str = "",
        confidence: str = "",
        q: str = "",
        limit: int = 100,
        offset: int = 0,
    ) -> dict[str, Any]:
        t0 = time.perf_counter()
        conn = self.conn()
        limit = max(1, min(250, limit))
        offset = max(0, offset)
        where: list[str] = []
        params: list[Any] = []
        if field:
            where.append("g.field = ?")
            params.append(field)
        if source:
            where.append("g.source = ?")
            params.append(source)
        if confidence:
            where.append("g.confidence = ?")
            params.append(confidence)
        if q.strip():
            like = f"%{q.strip()}%"
            where.append("(g.sci LIKE ? OR COALESCE(s.common, '') LIKE ? OR g.evidence LIKE ?)")
            params.extend([like, like, like])
        where_sql = ("WHERE " + " AND ".join(where)) if where else ""
        try:
            total = conn.execute(
                f"SELECT COUNT(*) FROM gap_fills g LEFT JOIN species s ON s.sci = g.sci {where_sql}",
                params,
            ).fetchone()[0]
            rows = [
                dict(r)
                for r in conn.execute(
                    f"""
                    SELECT g.id, g.sci, s.common, g.field, g.old_value, g.new_value, g.source, g.confidence, g.evidence
                    FROM gap_fills g
                    LEFT JOIN species s ON s.sci = g.sci
                    {where_sql}
                    ORDER BY CASE g.confidence WHEN 'removed' THEN 0 WHEN 'measured' THEN 1 WHEN 'extracted' THEN 2 ELSE 3 END, g.sci ASC
                    LIMIT ? OFFSET ?
                    """,
                    [*params, limit, offset],
                )
            ]
        except sqlite3.OperationalError:
            total, rows = 0, []
        elapsed = round((time.perf_counter() - t0) * 1000.0, 2)
        return {"total": total, "limit": limit, "offset": offset, "elapsedMs": elapsed, "rows": rows}

    def run_readonly_sql(self, sql_raw: str) -> dict[str, Any]:
        t0 = time.perf_counter()
        sql = sql_raw.strip()
        if not sql:
            return {"error": "SQL query is empty.", "elapsedMs": 0.0}

        # Strip leading comments cleanly to validate first keyword.
        stripped = re.sub(r"^(\s*--[^\n]*\n|\s*/\*.*?\*/\s*)*", "", sql, flags=re.DOTALL).strip()
        first_tok = (stripped.split(None, 1)[0] if stripped else "").upper()
        if first_tok not in ("SELECT", "WITH", "PRAGMA", "EXPLAIN"):
            return {
                "error": "Read-only console allows SELECT, WITH, PRAGMA, or EXPLAIN queries only.",
                "elapsedMs": round((time.perf_counter() - t0) * 1000.0, 2),
            }

        conn = self.conn()
        deadline = time.monotonic() + 2.5

        def progress_cb() -> int:
            return 1 if time.monotonic() > deadline else 0

        conn.set_progress_handler(progress_cb, 50000)
        try:
            cur = conn.execute(sql.rstrip(";"))
            cols = [d[0] for d in (cur.description or [])]
            fetched = cur.fetchmany(501)
            truncated = len(fetched) > 500
            rows = [list(r) for r in fetched[:500]]
            elapsed = round((time.perf_counter() - t0) * 1000.0, 2)
            return {
                "columns": cols,
                "rows": rows,
                "rowCount": len(rows),
                "truncated": truncated,
                "elapsedMs": elapsed,
            }
        except Exception as exc:
            elapsed = round((time.perf_counter() - t0) * 1000.0, 2)
            return {"error": str(exc), "elapsedMs": elapsed}
        finally:
            conn.set_progress_handler(None, 0)

    def _overrides_path(self) -> Path:
        return self.repo_root / "tool" / "species_data" / "curated" / "audio_overrides.json"

    def _load_overrides(self) -> dict[str, dict[str, Any]]:
        p = self._overrides_path()
        if not p.exists():
            return {}
        try:
            raw = json.loads(p.read_text(encoding="utf-8"))
            return raw if isinstance(raw, dict) else {}
        except Exception:
            return {}

    def list_audio_datasets(self) -> list[dict[str, str]]:
        raw_root = self.repo_root / "data" / "raw"
        out: list[dict[str, str]] = []
        if raw_root.is_dir():
            dirs = sorted(
                (p for p in raw_root.iterdir() if p.is_dir() and re.fullmatch(r"audio(?:_[A-Za-z0-9_-]+)?", p.name)),
                key=lambda p: (0 if p.name == "audio" else 1, p.name),
            )
            for d in dirs:
                if (d / "curated_audio.jsonl").is_file() or d.name == "audio":
                    lbl = "v1 (SQLite / audio)" if d.name == "audio" else f"{d.name} (JSONL)"
                    out.append({"id": d.name, "label": lbl})
        if not out:
            out.append({"id": "audio", "label": "v1 (SQLite / audio)"})
        return out

    def audio_qa(self, dataset: str = "audio") -> dict[str, Any]:
        if not re.fullmatch(r"audio(?:_[A-Za-z0-9_-]+)?", dataset or ""):
            dataset = "audio"
        conn = self.conn()
        overrides = self._load_overrides()
        by_sci: dict[str, dict[str, Any]] = {}
        audio_root = self.repo_root / "data" / "raw" / dataset

        def ensure_sp(sci: str, common: str | None, order_name: str | None) -> dict[str, Any]:
            if sci not in by_sci:
                by_sci[sci] = {
                    "sci": sci,
                    "common": common,
                    "order_name": order_name,
                    "winners": [],
                    "candidates": [],
                    "override": overrides.get(sci) or {},
                }
            return by_sci[sci]

        if dataset == "audio":
            try:
                for r in conn.execute(
                    """
                    SELECT r.*, s.common, s.order_name
                    FROM reference_audio r
                    LEFT JOIN species s ON s.sci = r.sci
                    ORDER BY r.sci ASC, r.slot ASC
                    """
                ):
                    d = dict(r)
                    sp = ensure_sp(d["sci"], d.pop("common", None), d.pop("order_name", None))
                    sp["winners"].append(d)
            except sqlite3.OperationalError:
                pass

            try:
                for r in conn.execute(
                    """
                    SELECT c.*, s.common, s.order_name
                    FROM reference_audio_candidates c
                    LEFT JOIN species s ON s.sci = c.sci
                    ORDER BY c.sci ASC, CASE WHEN c.rejected_reason IS NULL THEN 0 ELSE 1 END ASC, c.qa_score DESC
                    """
                ):
                    d = dict(r)
                    sp = ensure_sp(d["sci"], d.pop("common", None), d.pop("order_name", None))
                    sp["candidates"].append(d)
            except sqlite3.OperationalError:
                pass
        else:
            jsonl_path = audio_root / "curated_audio.jsonl"
            sp_meta_lookup = {
                r["sci"]: (r["common"], r["order_name"])
                for r in conn.execute("SELECT sci, common, order_name FROM species")
            }
            if jsonl_path.is_file():
                for ln in jsonl_path.read_text(encoding="utf-8", errors="replace").splitlines():
                    ln = ln.strip()
                    if not ln:
                        continue
                    try:
                        rec = json.loads(ln)
                    except json.JSONDecodeError:
                        continue
                    sci = rec.get("sci")
                    if not sci:
                        continue
                    c_db, o_db = sp_meta_lookup.get(sci, (None, None))
                    sp = ensure_sp(sci, rec.get("common") or c_db, rec.get("order_name") or o_db)
                    sp["waves_run"] = rec.get("waves_run")
                    sp["elapsed_sec"] = rec.get("elapsed_sec")
                    sp["processedAt"] = rec.get("processed_at")
                    sp["xcPoolSize"] = rec.get("pool_size")
                    sp["rspbXcId"] = rec.get("rspb_xc_id")
                    sp["winners"] = list(rec.get("winners") or [])
                    sp["candidates"] = list(rec.get("candidates") or [])

        # Apply live override preview
        species_list = [by_sci[k] for k in sorted(by_sci)]
        for sp in species_list:
            ov = sp["override"]
            cands = sp["candidates"]
            by_id = {str(c["xc_id"]): c for c in cands}
            rej = {str(x) for x in (ov.get("rejected") or [])}
            if ov.get("slot1") or ov.get("slot2") or rej:
                w_map: dict[int, dict[str, Any]] = {w["slot"]: w for w in sp["winners"]}
                if ov.get("slot1") and str(ov["slot1"]) in by_id:
                    w_map[1] = {**by_id[str(ov["slot1"])], "slot": 1}
                if ov.get("slot2") and str(ov["slot2"]) in by_id:
                    w_map[2] = {**by_id[str(ov["slot2"])], "slot": 2}
                sp["winners"] = [w_map[s] for s in sorted(w_map) if str(w_map[s].get("xc_id")) not in rej]

        primary_w = [w for sp in species_list for w in sp["winners"] if (w.get("slot") or 1) <= 2]
        all_w = primary_w or [w for sp in species_list for w in sp["winners"]]
        avg_qa = round(sum(w.get("qa_score") or 0.0 for w in all_w) / max(1, len(all_w)), 1) if all_w else 0.0
        avg_snr = round(sum(w.get("snr_db") or 0.0 for w in all_w) / max(1, len(all_w)), 1) if all_w else 0.0
        avg_bn = round(sum(w.get("p_target") or 0.0 for w in all_w) / max(1, len(all_w)), 2) if all_w else 0.0
        local_map: dict[str, Path] | None = None
        proc_map: dict[tuple[str, int], Path] | None = None

        def get_local_map() -> dict[str, Path]:
            nonlocal local_map
            if local_map is None:
                local_map = self._scan_audio_files(dataset=dataset)
            return local_map

        def get_proc_map() -> dict[tuple[str, int], Path]:
            nonlocal proc_map
            if proc_map is None:
                proc_map = self._scan_processed_files(dataset=dataset)
            return proc_map

        cand_by_sci_id = {
            (sp["sci"], str(c["xc_id"])): c
            for sp in species_list
            for c in sp["candidates"]
        }
        processed_count = 0
        for sp in species_list:
            for w in sp["winners"]:
                xc_id = str(w.get("xc_id") or "")
                cand = cand_by_sci_id.get((sp["sci"], xc_id)) or {}
                rel = w.get("local_path") or cand.get("local_path")
                fpath = (audio_root / rel) if rel else None
                if fpath is None or not fpath.is_file():
                    fpath = get_local_map().get(xc_id)
                if fpath is not None and fpath.is_file():
                    w["localAvailable"] = True
                    w["localPath"] = str(fpath.relative_to(audio_root)) if audio_root in fpath.parents else rel or fpath.name
                else:
                    w["localAvailable"] = False

                rel_p = w.get("processed_path")
                slot_num = int(w.get("slot") or 1)
                pf = (audio_root / rel_p) if rel_p else None
                if pf is None or not pf.is_file():
                    pm = get_proc_map()
                    pf = pm.get((xc_id, slot_num))
                    if pf is None and pm:
                        pf = next((p for (pxc, _ps), p in pm.items() if pxc == xc_id), None)
                if pf is not None and pf.is_file():
                    w["processedAvailable"] = True
                    w["processedPath"] = str(pf.relative_to(audio_root)) if audio_root in pf.parents else rel_p or pf.name
                    w["processedBytes"] = w.get("processed_bytes") or pf.stat().st_size
                    processed_count += 1
                else:
                    w["processedAvailable"] = False
            for c in sp["candidates"]:
                xc_id = str(c.get("xc_id") or "")
                rel = c.get("local_path")
                fpath = (audio_root / rel) if rel else None
                if fpath is None or not fpath.is_file():
                    fpath = get_local_map().get(xc_id)
                if fpath is not None and fpath.is_file():
                    c["localAvailable"] = True
                    c["localPath"] = str(fpath.relative_to(audio_root)) if audio_root in fpath.parents else rel or fpath.name
                else:
                    c["localAvailable"] = False

        # Load global manifest (lightweight) and REPORT/COMPARISON markdown files; per-species metadata.json is fetched lazily via /api/audio-meta/<sci>
        manifest_data: dict[str, Any] | None = None
        manifest_path = audio_root / "manifest.json"
        if manifest_path.is_file():
            try:
                manifest_data = json.loads(manifest_path.read_text(encoding="utf-8"))
            except Exception:
                manifest_data = None

        man_species = (manifest_data.get("species") if isinstance(manifest_data, dict) else None) or {}
        for sp in species_list:
            sp_info = man_species.get(sp["sci"])
            if isinstance(sp_info, dict):
                if sp_info.get("metadata_path"):
                    sp["metadataPath"] = sp_info["metadata_path"]
                if not sp.get("processedAt") and sp_info.get("processed_at"):
                    sp["processedAt"] = sp_info["processed_at"]
                if sp.get("waves_run") is None and sp_info.get("waves_run") is not None:
                    sp["waves_run"] = sp_info["waves_run"]
                if sp.get("elapsed_sec") is None and sp_info.get("elapsed_sec") is not None:
                    sp["elapsed_sec"] = sp_info["elapsed_sec"]
                if not sp.get("rspbXcId") and sp_info.get("rspb_xc_id"):
                    sp["rspbXcId"] = sp_info["rspb_xc_id"]

        manifest_summary = None
        if isinstance(manifest_data, dict):
            manifest_summary = {k: v for k, v in manifest_data.items() if k != "species"}

        order_reports: list[dict[str, str]] = []
        if audio_root.is_dir():
            md_files = sorted(list(audio_root.glob("*.md")) + list(audio_root.glob("*/*/REPORT.md")))
            for rp in md_files:
                try:
                    order_reports.append({
                        "path": str(rp.relative_to(audio_root)),
                        "content": rp.read_text(encoding="utf-8"),
                    })
                except Exception:
                    continue

        return {
            "dataset": dataset,
            "datasets": self.list_audio_datasets(),
            "species": species_list,
            "overrides": overrides,
            "manifest": manifest_summary,
            "orderReports": order_reports,
            "summary": {
                "speciesCount": len(species_list),
                "winnerCount": len(all_w),
                "processedCount": processed_count,
                "avgQa": avg_qa,
                "avgSnr": avg_snr,
                "avgBirdnet": avg_bn,
            },
        }

    def audio_species_meta(self, sci: str, dataset: str = "audio") -> dict[str, Any] | None:
        if not re.fullmatch(r"audio(?:_[A-Za-z0-9_-]+)?", dataset or ""):
            dataset = "audio"
        audio_root = self.repo_root / "data" / "raw" / dataset
        manifest_path = audio_root / "manifest.json"
        if manifest_path.is_file():
            try:
                man = json.loads(manifest_path.read_text(encoding="utf-8"))
                rel = ((man.get("species") or {}).get(sci) or {}).get("metadata_path")
                if rel and (audio_root / rel).is_file():
                    return json.loads((audio_root / rel).read_text(encoding="utf-8"))
            except Exception:
                pass
        slug = re.sub(r"[^a-z0-9]+", "-", (sci or "").strip().lower()).strip("-")
        if slug and audio_root.is_dir():
            for mp in audio_root.glob(f"*/*/*/{slug}/metadata.json"):
                try:
                    return json.loads(mp.read_text(encoding="utf-8"))
                except Exception:
                    pass
        return None

    def save_audio_override(self, sci: str, xc_id: str, action: str) -> dict[str, Any]:
        if action not in ("promote_1", "promote_2", "reject", "clear"):
            return {"error": f"Invalid action: {action}"}
        sci_clean = sci.strip()
        xc_clean = xc_id.strip()
        if not sci_clean or not re.fullmatch(r"(?:\d+|(?:INAT|WC|GBIF)[A-Za-z0-9_-]+)", xc_clean):
            return {"error": "Valid sci and clip ID are required"}
        overrides = self._load_overrides()
        entry = dict(overrides.get(sci_clean) or {})
        rej = [str(x) for x in (entry.get("rejected") or []) if str(x) != xc_clean]
        if action == "promote_1":
            entry["slot1"] = xc_clean
            if entry.get("slot2") == xc_clean:
                entry.pop("slot2", None)
        elif action == "promote_2":
            entry["slot2"] = xc_clean
            if entry.get("slot1") == xc_clean:
                entry.pop("slot1", None)
        elif action == "reject":
            rej.append(xc_clean)
            if entry.get("slot1") == xc_clean:
                entry.pop("slot1", None)
            if entry.get("slot2") == xc_clean:
                entry.pop("slot2", None)
        elif action == "clear":
            if entry.get("slot1") == xc_clean:
                entry.pop("slot1", None)
            if entry.get("slot2") == xc_clean:
                entry.pop("slot2", None)
        if rej:
            entry["rejected"] = rej
        else:
            entry.pop("rejected", None)
        if entry:
            overrides[sci_clean] = entry
        else:
            overrides.pop(sci_clean, None)

        ov_path = self._overrides_path()
        ov_path.parent.mkdir(parents=True, exist_ok=True)
        tmp = ov_path.with_name(f".{ov_path.name}.tmp.{os.getpid()}")
        tmp.write_text(json.dumps(overrides, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        os.replace(tmp, ov_path)
        return {"ok": True, "sci": sci_clean, "override": overrides.get(sci_clean) or {}}

    def _scan_audio_files(self, dataset: str = "audio") -> dict[str, Path]:
        """Map xc_id (or INAT*/WC*/GBIF*) -> archived local MP3 path across requested dataset and fallbacks."""
        found: dict[str, Path] = {}
        pat = re.compile(r"^(?:XC(\d+)|((?:INAT|WC|GBIF)[A-Za-z0-9_-]+?))(?:_|\.|$)")
        legacy_dir = self.repo_root / "data" / "raw" / "audio_candidates"
        if legacy_dir.is_dir():
            for p in legacy_dir.glob("*.mp3"):
                m = pat.match(p.name)
                if m:
                    found[m.group(1) or m.group(2)] = p
        default_dir = self.repo_root / "data" / "raw" / "audio"
        if default_dir.is_dir():
            for p in default_dir.rglob("*.mp3"):
                m = pat.match(p.name)
                if m:
                    found[m.group(1) or m.group(2)] = p
        if re.fullmatch(r"audio(?:_[A-Za-z0-9_-]+)?", dataset or "") and dataset != "audio":
            ds_dir = self.repo_root / "data" / "raw" / dataset
            if ds_dir.is_dir():
                for p in ds_dir.rglob("*.mp3"):
                    m = pat.match(p.name)
                    if m:
                        found[m.group(1) or m.group(2)] = p
        return found

    def _scan_processed_files(self, dataset: str = "audio") -> dict[tuple[str, int], Path]:
        """Map (xc_id, slot) -> processed normalised .m4a path for the requested dataset."""
        found: dict[tuple[str, int], Path] = {}
        if not re.fullmatch(r"audio(?:_[A-Za-z0-9_-]+)?", dataset or ""):
            dataset = "audio"
        ds_dir = self.repo_root / "data" / "raw" / dataset
        pat = re.compile(r"^(?:XC(\d+)|((?:INAT|WC|GBIF)[A-Za-z0-9_-]+?))_slot(\d+)(?:_|\.|$)")
        if ds_dir.is_dir():
            for p in ds_dir.rglob("processed/*.m4a"):
                m = pat.match(p.name)
                if m:
                    cid = m.group(1) or m.group(2)
                    found[(cid, int(m.group(3)))] = p
        return found

    @staticmethod
    def _parse_image_header(path: Path) -> dict[str, Any]:
        """Parse WebP (including VP8X/ANMF frames & durations) or PNG headers using stdlib only."""
        width: int | None = None
        height: int | None = None
        has_alpha = False
        is_animated = False
        frames = 0
        duration_ms = 0

        with path.open("rb") as fh:
            head = fh.read(64)
            if len(head) >= 24 and head[:8] == b"\x89PNG\r\n\x1a\n" and head[12:16] == b"IHDR":
                width, height = struct.unpack_from(">II", head, 16)
                color_type = head[25] if len(head) > 25 else 0
                has_alpha = color_type in (4, 6)
                return {
                    "width": width,
                    "height": height,
                    "hasAlpha": has_alpha,
                    "isAnimated": False,
                    "frames": 1,
                    "durationMs": 0,
                }

            if len(head) >= 20 and head[:4] == b"RIFF" and head[8:12] == b"WEBP":
                chunk_id = head[12:16]
                if chunk_id == b"VP8X" and len(head) >= 30:
                    flags = head[20]
                    has_alpha = bool(flags & 0x10)
                    is_animated = bool(flags & 0x02)
                    width = (head[24] | (head[25] << 8) | (head[26] << 16)) + 1
                    height = (head[27] | (head[28] << 8) | (head[29] << 16)) + 1
                elif chunk_id == b"VP8 " and len(head) >= 30 and head[23:26] == b"\x9d\x01\x2a":
                    w_raw, h_raw = struct.unpack_from("<HH", head, 26)
                    width = w_raw & 0x3FFF
                    height = h_raw & 0x3FFF
                elif chunk_id == b"VP8L" and len(head) >= 25 and head[20] == 0x2F:
                    b0 = struct.unpack_from("<I", head, 21)[0]
                    width = (b0 & 0x3FFF) + 1
                    height = ((b0 >> 14) & 0x3FFF) + 1
                    has_alpha = bool((b0 >> 28) & 1)

                if not is_animated:
                    return {
                        "width": width,
                        "height": height,
                        "hasAlpha": has_alpha,
                        "isAnimated": False,
                        "frames": 1,
                        "durationMs": 0,
                    }

                # Walk RIFF chunks for exact animated WebP ANMF frame counts & millisecond totals
                fh.seek(12)
                data = fh.read()
                pos = 0
                n = len(data)
                while pos + 8 <= n:
                    cid = data[pos : pos + 4]
                    csz = struct.unpack_from("<I", data, pos + 4)[0]
                    payload_start = pos + 8
                    payload_end = payload_start + csz
                    if cid == b"ANMF" and payload_start + 15 <= n:
                        frames += 1
                        duration_ms += (
                            data[payload_start + 12]
                            | (data[payload_start + 13] << 8)
                            | (data[payload_start + 14] << 16)
                        )
                        if not has_alpha and b"ALPH" in data[payload_start + 16 : min(payload_end, payload_start + 40)]:
                            has_alpha = True
                    pos = payload_start + csz + (csz & 1)

                return {
                    "width": width,
                    "height": height,
                    "hasAlpha": has_alpha,
                    "isAnimated": frames > 1 or is_animated,
                    "frames": max(1, frames),
                    "durationMs": duration_ms,
                }

        return {
            "width": width,
            "height": height,
            "hasAlpha": has_alpha,
            "isAnimated": False,
            "frames": 1,
            "durationMs": 0,
        }

    def _probe_image(self, path: Path, rel_from_artwork: str) -> dict[str, Any]:
        st = path.stat()
        key = (str(path), st.st_mtime_ns, st.st_size)
        cached = self._img_probe_cache.get(key)
        mtime_iso = (
            datetime.fromtimestamp(st.st_mtime, tz=timezone.utc)
            .isoformat(timespec="seconds")
            .replace("+00:00", "Z")
        )
        if cached is not None:
            return cached
        info = self._parse_image_header(path)
        res = {
            "file": path.name,
            "relPath": rel_from_artwork,
            "url": f"/api/artwork-file/{urllib.parse.quote(rel_from_artwork, safe='/')}",
            "bytes": st.st_size,
            "mtime": mtime_iso,
            **info,
        }
        self._img_probe_cache[key] = res
        return res

    def resolve_artwork_file(self, rel_path: str) -> tuple[Path | None, str]:
        raw_rel = (rel_path or "").strip()
        if not raw_rel or raw_rel.startswith("/") or "\\" in raw_rel:
            return None, ""
        parts = Path(raw_rel).parts
        if any(p in ("", ".", "..") for p in parts):
            return None, ""
        artwork_root = (self.repo_root / "data" / "raw" / "artwork").resolve()
        cand = (artwork_root / raw_rel).resolve()
        if artwork_root not in cand.parents or not cand.is_file():
            return None, ""
        if any(part.lower().startswith("z_old") for part in cand.relative_to(artwork_root).parts):
            return None, ""
        mime_map = {
            ".webp": "image/webp",
            ".png": "image/png",
            ".jpg": "image/jpeg",
            ".jpeg": "image/jpeg",
        }
        ctype = mime_map.get(cand.suffix.lower())
        if not ctype:
            return None, ""
        return cand, ctype

    @staticmethod
    def _build_slot1_summary(winners: list[dict[str, Any]], audio_ds: str) -> dict[str, Any] | None:
        if not winners:
            return None
        s1 = next((w for w in winners if int(w.get("slot") or 0) == 1), winners[0])
        cid = str(s1.get("xc_id") or "")
        cid_fmt = f"XC{cid}" if cid.isdigit() else cid
        ds_q = f"?dataset={urllib.parse.quote(audio_ds)}" if audio_ds != "audio" else ""
        if s1.get("processedAvailable"):
            clip_url = f"/api/audio-file/{urllib.parse.quote(cid_fmt)}_slot{int(s1.get('slot') or 1)}.m4a{ds_q}"
            fname = Path(s1.get("processedPath") or f"{cid_fmt}_slot1.m4a").name
        elif s1.get("localAvailable"):
            clip_url = f"/api/audio-file/{urllib.parse.quote(cid_fmt)}.mp3{ds_q}"
            fname = Path(s1.get("localPath") or f"{cid_fmt}.mp3").name
        else:
            clip_url = s1.get("url") or ""
            fname = cid_fmt
        return {
            "clipId": cid_fmt,
            "slot": int(s1.get("slot") or 1),
            "label": s1.get("label") or "",
            "durationSec": s1.get("processed_duration_sec") or s1.get("duration_sec"),
            "filename": fname,
            "url": clip_url,
            "processedAvailable": bool(s1.get("processedAvailable")),
            "qaScore": s1.get("qa_score"),
        }

    def _get_audio_lookup(self, dataset: str) -> dict[str, dict[str, Any]]:
        jsonl_p = self.repo_root / "data" / "raw" / dataset / "curated_audio.jsonl"
        ov_p = self._overrides_path()
        stamp = (
            jsonl_p.stat().st_mtime_ns if jsonl_p.is_file() else 0,
            ov_p.stat().st_mtime_ns if ov_p.is_file() else 0,
        )
        cached = self._audio_lookup_cache.get(dataset)
        if cached is not None and cached[0] == stamp:
            return cached[1]
        data = self.audio_qa(dataset=dataset)
        by_sci = {
            sp["sci"]: sp
            for sp in data.get("species", [])
            if sp.get("winners")
        }
        self._audio_lookup_cache[dataset] = (stamp, by_sci)
        return by_sci

    def species_curated_audio(self, sci: str) -> tuple[str, list[dict[str, Any]], dict[str, Any] | None]:
        ds_ids = [d["id"] for d in self.list_audio_datasets()]
        ordered_ds = sorted(ds_ids, key=lambda d: (0 if d == "audio_v2" else (1 if d == "audio" else 2), d))
        for ds in ordered_ds:
            hit = self._get_audio_lookup(ds).get(sci)
            if hit is not None:
                winners = sorted(hit.get("winners") or [], key=lambda w: int(w.get("slot") or 99))
                return ds, winners, self._build_slot1_summary(winners, ds)

        conn = self.conn()
        ref_audio: list[dict[str, Any]] = []
        try:
            ref_audio = [
                dict(r)
                for r in conn.execute("SELECT * FROM reference_audio WHERE sci = ? ORDER BY slot ASC", (sci,))
            ]
        except sqlite3.OperationalError:
            pass
        if ref_audio:
            local_map = self._scan_audio_files()
            proc_map = self._scan_processed_files(dataset="audio")
            audio_root = self.repo_root / "data" / "raw" / "audio"
            for item in ref_audio:
                xc_id = str(item.get("xc_id") or "")
                fpath = local_map.get(xc_id)
                if fpath is not None and fpath.is_file():
                    item["localAvailable"] = True
                    item["localPath"] = str(fpath.relative_to(audio_root)) if audio_root in fpath.parents else fpath.name
                else:
                    item["localAvailable"] = False
                slot_num = int(item.get("slot") or 1)
                pf = proc_map.get((xc_id, slot_num))
                if pf is not None and pf.is_file():
                    item["processedAvailable"] = True
                    item["processedPath"] = str(pf.relative_to(audio_root)) if audio_root in pf.parents else pf.name
                    item["processedBytes"] = pf.stat().st_size
                else:
                    item["processedAvailable"] = False
        return "audio", ref_audio, self._build_slot1_summary(ref_audio, "audio")

    @staticmethod
    def _infer_audio_source(winner: dict[str, Any]) -> str:
        src = str(winner.get("source") or "").strip()
        if src:
            low = src.lower()
            if "xeno" in low:
                return "Xeno-canto"
            if "inat" in low:
                return "iNaturalist"
            if "wiki" in low:
                return "Wikimedia Commons"
            if "gbif" in low:
                return "GBIF"
            return src
        cid = str(winner.get("xc_id") or "").upper()
        if cid.startswith("INAT"):
            return "iNaturalist"
        if cid.startswith("WC"):
            return "Wikimedia Commons"
        if cid.startswith("GBIF"):
            return "GBIF"
        if cid.isdigit():
            return "Xeno-canto"
        return "Curated"

    def _media_index(self) -> dict[str, Any]:
        artwork_root = self.repo_root / "data" / "raw" / "artwork"
        drp_dir = artwork_root / "Dr_Rose_Pipistrelle" / "artwork"
        fug_dir = artwork_root / "fugleramme" / "artwork" / "classic"
        birds_dir = fug_dir / "birds"
        custom_dir = artwork_root / "custom"
        audio_v2_jsonl = self.repo_root / "data" / "raw" / "audio_v2" / "curated_audio.jsonl"
        audio_v1_jsonl = self.repo_root / "data" / "raw" / "audio" / "curated_audio.jsonl"
        ov_path = self._overrides_path()

        watched = (
            drp_dir / "manifest.json",
            fug_dir / "manifest.json",
            birds_dir,
            custom_dir,
            audio_v2_jsonl,
            audio_v1_jsonl,
            ov_path,
        )
        stamp = tuple(p.stat().st_mtime_ns if p.exists() else 0 for p in watched)
        if self._media_index_cache is not None and self._media_index_cache[0] == stamp:
            return self._media_index_cache[1]

        conn = self.conn()
        db_by_sci: dict[str, str] = {}
        db_by_slug: dict[str, str] = {}
        db_by_fug: dict[str, str] = {}
        for r in conn.execute("SELECT sci, fugleramme_slug FROM species"):
            sci = r["sci"]
            db_by_sci[sci.lower()] = sci
            slug_key = re.sub(r"[^a-z0-9]+", "-", sci.strip().lower()).strip("-")
            if slug_key:
                db_by_slug[slug_key] = sci
            if r["fugleramme_slug"]:
                db_by_fug[str(r["fugleramme_slug"]).lower()] = sci
        alias_to_canon = {
            r["alias"].lower(): r["canonical"]
            for r in conn.execute("SELECT alias, canonical FROM aliases")
        }

        def resolve_sci(slug: str, raw_sci: str = "") -> str | None:
            if raw_sci:
                low = raw_sci.strip().lower()
                if low in db_by_sci:
                    return db_by_sci[low]
                if low in alias_to_canon:
                    return alias_to_canon[low]
            return db_by_fug.get(slug) or db_by_slug.get(slug)

        by_sci: dict[str, dict[str, Any]] = {}

        def ensure_rec(sci: str) -> dict[str, Any]:
            rec = by_sci.get(sci)
            if rec is None:
                rec = {
                    "hasArtwork": False,
                    "isDrp": False,
                    "hasAnimated": False,
                    "animatedCount": 0,
                    "variantIds": set(),
                    "variantCount": 0,
                    "artOrigSource": None,
                    "artSourceTags": set(),
                    "artSource": "",
                    "hasAudio": False,
                    "audioSource": "",
                    "audioCount": 0,
                    "hasSynced": False,
                }
                by_sci[sci] = rec
            return rec

        # 1. Dr_Rose_Pipistrelle cleaned plates & animated WebPs
        if (drp_dir / "manifest.json").is_file():
            try:
                drp_man = json.loads((drp_dir / "manifest.json").read_text(encoding="utf-8"))
            except Exception:
                drp_man = {}
            for slug, info in (drp_man.get("species") or {}).items():
                if not isinstance(info, dict):
                    continue
                sci = resolve_sci(slug, str(info.get("sci") or ""))
                if not sci:
                    continue
                rec = ensure_rec(sci)
                prim_rel = info.get("primary_plate")
                anim_info = info.get("animated") or {}
                anim_rel = anim_info.get("file") if isinstance(anim_info, dict) else None
                has_prim = bool(prim_rel and (drp_dir / prim_rel).is_file())
                has_anim = bool(anim_rel and (drp_dir / anim_rel).is_file())
                anim_vars = [
                    av
                    for av in (info.get("animated_variants") or [])
                    if isinstance(av, dict) and av.get("file") and (drp_dir / av["file"]).is_file()
                ]
                if has_prim or has_anim or anim_vars:
                    rec["hasArtwork"] = True
                    rec["isDrp"] = True
                    rec["artSourceTags"].add("Dr_Rose_Pipistrelle")
                if has_anim:
                    rec["hasAnimated"] = True
                    rec["animatedCount"] = max(rec["animatedCount"], 1 + len(anim_vars))
                elif anim_vars:
                    rec["hasAnimated"] = True
                    rec["animatedCount"] = max(rec["animatedCount"], len(anim_vars))
                for var_rel in info.get("variants") or []:
                    if (drp_dir / var_rel).is_file():
                        m = re.search(r"-(\d+)$", Path(var_rel).stem)
                        rec["variantIds"].add(int(m.group(1)) if m else Path(var_rel).stem)
                for av in anim_vars:
                    rec["variantIds"].add(int(av.get("variant") or 2))

        # 2. Fugleramme birds
        if birds_dir.is_dir():
            fug_man: dict[str, Any] = {}
            if (fug_dir / "manifest.json").is_file():
                try:
                    fug_man = json.loads((fug_dir / "manifest.json").read_text(encoding="utf-8"))
                except Exception:
                    fug_man = {}
            fug_by_slug: dict[str, list[Path]] = defaultdict(list)
            for p in sorted(birds_dir.glob("*.webp")):
                base = re.sub(r"-\d+$", "", p.stem).lower()
                fug_by_slug[base].append(p)
            for slug, paths in fug_by_slug.items():
                sci = resolve_sci(slug)
                if not sci:
                    continue
                paths.sort(key=lambda p: (len(p.name), p.name))
                rel_key = f"birds/{paths[0].name}"
                fmeta = fug_man.get(rel_key) if isinstance(fug_man.get(rel_key), dict) else {}
                fsrc = str(fmeta.get("source") or "fugleramme").strip()
                rec = ensure_rec(sci)
                rec["hasArtwork"] = True
                if not rec["artOrigSource"]:
                    rec["artOrigSource"] = fsrc
                rec["artSourceTags"].add(fsrc)
                for vp in paths[1:]:
                    m = re.search(r"-(\d+)$", vp.stem)
                    rec["variantIds"].add(int(m.group(1)) if m else vp.stem)

        # 3. Standalone artwork/custom/*
        if custom_dir.is_dir():
            for cp in sorted(custom_dir.rglob("*")):
                if not cp.is_file() or cp.suffix.lower() not in (".webp", ".png", ".jpg", ".jpeg"):
                    continue
                base = re.sub(r"-\d+$", "", cp.stem).lower()
                sci = resolve_sci(base)
                if not sci:
                    continue
                rec = ensure_rec(sci)
                rec["hasArtwork"] = True
                rec["artSourceTags"].add("custom")
                if re.search(r"-\d+$", cp.stem):
                    m = re.search(r"-(\d+)$", cp.stem)
                    rec["variantIds"].add(f"custom-{m.group(1)}" if m else cp.stem)

        # 4. Curated audio (audio_v2 preferred, fallback to audio, then reference_audio table)
        ds_ids = [d["id"] for d in self.list_audio_datasets()]
        ordered_ds = sorted(ds_ids, key=lambda d: (0 if d == "audio_v2" else (1 if d == "audio" else 2), d))
        for ds in ordered_ds:
            lookup = self._get_audio_lookup(ds)
            for sci, aud_sp in lookup.items():
                winners = sorted(aud_sp.get("winners") or [], key=lambda w: int(w.get("slot") or 99))
                if not winners:
                    continue
                canon_sci = db_by_sci.get(sci.lower()) or alias_to_canon.get(sci.lower()) or sci
                rec = ensure_rec(canon_sci)
                if not rec["hasAudio"]:
                    rec["hasAudio"] = True
                    rec["audioCount"] = len(winners)
                    rec["audioSource"] = self._infer_audio_source(winners[0])

        try:
            for r in conn.execute("SELECT sci, slot, xc_id FROM reference_audio ORDER BY slot ASC"):
                canon_sci = db_by_sci.get(r["sci"].lower()) or r["sci"]
                rec = ensure_rec(canon_sci)
                if not rec["hasAudio"]:
                    rec["hasAudio"] = True
                    rec["audioSource"] = self._infer_audio_source({"xc_id": r["xc_id"]})
                rec["audioCount"] = max(rec["audioCount"], 1)
        except sqlite3.OperationalError:
            pass

        # Finalize fields & aggregate facet counters
        art_src_counts: Counter[str] = Counter()
        aud_src_counts: Counter[str] = Counter()
        for sci, rec in by_sci.items():
            rec["variantCount"] = len(rec["variantIds"])
            rec["artSourceTags"] = sorted(rec["artSourceTags"])
            if rec["isDrp"]:
                rec["artSource"] = "Dr_Rose_Pipistrelle"
            elif rec["artOrigSource"]:
                rec["artSource"] = rec["artOrigSource"]
            elif "custom" in rec["artSourceTags"]:
                rec["artSource"] = "custom"
            else:
                rec["artSource"] = ""
            rec["hasSynced"] = bool(rec["hasAnimated"] and rec["hasAudio"])
            del rec["variantIds"]
            for tag in rec["artSourceTags"]:
                art_src_counts[tag] += 1
            if rec["hasAudio"] and rec["audioSource"]:
                aud_src_counts[rec["audioSource"]] += 1

        artwork_sources = [
            {"id": k, "count": v}
            for k, v in sorted(
                art_src_counts.items(),
                key=lambda kv: (0 if kv[0] == "Dr_Rose_Pipistrelle" else 1, -kv[1], kv[0].lower()),
            )
        ]
        audio_sources = [
            {"id": k, "count": v}
            for k, v in sorted(aud_src_counts.items(), key=lambda kv: (-kv[1], kv[0].lower()))
        ]
        summary = {
            "hasArtwork": sum(1 for r in by_sci.values() if r["hasArtwork"]),
            "hasAnimated": sum(1 for r in by_sci.values() if r["hasAnimated"]),
            "drpCount": sum(1 for r in by_sci.values() if r["isDrp"]),
            "hasVariants": sum(1 for r in by_sci.values() if r["variantCount"] > 0),
            "hasAudio": sum(1 for r in by_sci.values() if r["hasAudio"]),
            "syncedReady": sum(1 for r in by_sci.values() if r["hasSynced"]),
        }
        res = {
            "by_sci": by_sci,
            "artworkSources": artwork_sources,
            "audioSources": audio_sources,
            "summary": summary,
        }
        self._media_index_cache = (stamp, res)
        return res

    def species_artwork_info(
        self,
        sci: str,
        *,
        fugleramme_slug: str | None = None,
        bat_plate: int = 0,
    ) -> dict[str, Any] | None:
        artwork_root = self.repo_root / "data" / "raw" / "artwork"
        if not artwork_root.is_dir():
            return None

        cand_slugs: list[str] = []
        if fugleramme_slug:
            cand_slugs.append(str(fugleramme_slug).strip().lower())
        norm_slug = re.sub(r"[^a-z0-9]+", "-", (sci or "").strip().lower()).strip("-")
        if norm_slug and norm_slug not in cand_slugs:
            cand_slugs.append(norm_slug)

        drp_dir = artwork_root / "Dr_Rose_Pipistrelle" / "artwork"
        drp_manifest: dict[str, Any] = {}
        if (drp_dir / "manifest.json").is_file():
            try:
                drp_manifest = json.loads((drp_dir / "manifest.json").read_text(encoding="utf-8"))
            except Exception:
                drp_manifest = {}
        species_meta: dict[str, Any] = {}
        if (drp_dir / "species_meta.json").is_file():
            try:
                species_meta = json.loads((drp_dir / "species_meta.json").read_text(encoding="utf-8"))
            except Exception:
                species_meta = {}

        drp_species = drp_manifest.get("species") or {}
        drp_slug: str | None = None
        drp_info: dict[str, Any] | None = None
        for s in cand_slugs:
            if s in drp_species:
                drp_slug = s
                drp_info = drp_species[s]
                break
        if drp_info is None:
            sci_low = (sci or "").strip().lower()
            for s, info in drp_species.items():
                if str(info.get("sci") or "").strip().lower() == sci_low:
                    drp_slug = s
                    drp_info = info
                    if s not in cand_slugs:
                        cand_slugs.insert(0, s)
                    break

        slug = drp_slug or (cand_slugs[0] if cand_slugs else "")
        static_art: dict[str, Any] | None = None
        anim_art: dict[str, Any] | None = None
        original_art: dict[str, Any] | None = None
        variants: list[dict[str, Any]] = []
        anim_variants: list[dict[str, Any]] = []
        notes = ""
        collection = ""
        taxon = "bat" if bat_plate else "bird"
        processed_at: str | None = None
        default_animated_url: str | None = None
        fug_source: str | None = None
        fug_url: str | None = None
        credit: str = ""
        original_artist: str | None = None
        original_url: str | None = None

        if drp_info is not None:
            collection = "Dr_Rose_Pipistrelle"
            taxon = drp_info.get("taxon") or taxon
            meta = species_meta.get(slug) if isinstance(species_meta.get(slug), dict) else {}
            notes = drp_info.get("notes") or meta.get("notes") or ""
            credit = str(drp_info.get("credit") or "Dr. Rose Pipistrelle")
            original_artist = drp_info.get("original_artist")
            original_url = drp_info.get("original_url")
            file_meta_map = {
                f.get("file"): f
                for f in (drp_info.get("files") or [])
                if isinstance(f, dict) and f.get("file")
            }
            prim_rel = drp_info.get("primary_plate")
            if prim_rel and (drp_dir / prim_rel).is_file():
                static_art = self._probe_image(drp_dir / prim_rel, f"Dr_Rose_Pipistrelle/artwork/{prim_rel}")
                pfm = file_meta_map.get(prim_rel) or {}
                if pfm.get("credit"):
                    static_art["credit"] = pfm["credit"]
                if pfm.get("original_artist"):
                    static_art["originalArtist"] = pfm["original_artist"]
                if pfm.get("original_url"):
                    static_art["originalUrl"] = pfm["original_url"]
            static_var_by_num: dict[int, dict[str, Any]] = {}
            for var_rel in drp_info.get("variants") or []:
                if (drp_dir / var_rel).is_file():
                    vprobe = self._probe_image(drp_dir / var_rel, f"Dr_Rose_Pipistrelle/artwork/{var_rel}")
                    m_var = re.search(r"-(\d+)$", Path(var_rel).stem)
                    vnum = int(m_var.group(1)) if m_var else (len(static_var_by_num) + 2)
                    vprobe["variant"] = vnum
                    vprobe["source"] = "Dr_Rose_Pipistrelle"
                    vprobe["label"] = f"Cleaned Variant {vnum}"
                    vfm = file_meta_map.get(var_rel) or {}
                    if vfm.get("credit"):
                        vprobe["credit"] = vfm["credit"]
                    if vfm.get("original_artist"):
                        vprobe["originalArtist"] = vfm["original_artist"]
                    if vfm.get("original_url"):
                        vprobe["originalUrl"] = vfm["original_url"]
                    static_var_by_num[vnum] = vprobe
                    variants.append(vprobe)
            anim_art, anim_variants, default_animated_url = self._collect_drp_animations(
                drp_dir, drp_info, static_var_by_num
            )
            processed_at = (
                meta.get("updated_at")
                or (anim_art or {}).get("mtime")
                or (static_art or {}).get("mtime")
                or drp_manifest.get("updated_at")
            )

        fug_dir = artwork_root / "fugleramme" / "artwork" / "classic"
        birds_dir = fug_dir / "birds"
        if birds_dir.is_dir() and cand_slugs:
            fug_manifest: dict[str, Any] = {}
            if (fug_dir / "manifest.json").is_file():
                try:
                    fug_manifest = json.loads((fug_dir / "manifest.json").read_text(encoding="utf-8"))
                except Exception:
                    fug_manifest = {}
            fug_paths: list[Path] = []
            matched_fug_slug = slug
            for cs in cand_slugs:
                hits = sorted(
                    list(birds_dir.glob(f"{cs}.webp")) + list(birds_dir.glob(f"{cs}-[0-9]*.webp")),
                    key=lambda p: (len(p.name), p.name),
                )
                if hits:
                    fug_paths = hits
                    matched_fug_slug = cs
                    break
            if fug_paths:
                prim_p = fug_paths[0]
                rel_key = f"birds/{prim_p.name}"
                fmeta = fug_manifest.get(rel_key) if isinstance(fug_manifest.get(rel_key), dict) else {}
                fug_source = fmeta.get("source")
                fug_url = fmeta.get("url")
                orig_probe = self._probe_image(prim_p, f"fugleramme/artwork/classic/birds/{prim_p.name}")
                extra_vars = [
                    self._probe_image(vp, f"fugleramme/artwork/classic/birds/{vp.name}")
                    for vp in fug_paths[1:]
                ]
                variants.extend(extra_vars)
                if collection == "Dr_Rose_Pipistrelle":
                    original_art = orig_probe
                    if not original_artist and fug_source:
                        original_artist = artist_name_for_source(fug_source) or None
                    if not original_url and fug_url:
                        original_url = fug_url
                else:
                    slug = matched_fug_slug
                    collection = "fugleramme"
                    static_art = orig_probe
                    processed_at = processed_at or orig_probe["mtime"]
                    artist = artist_name_for_source(fug_source)
                    original_artist = artist or None
                    original_url = fug_url
                    credit = f"Fugleramme → {artist}" if artist else "Fugleramme"
                    if fug_source and not notes:
                        notes = f"Fugleramme source: {fug_source}"

        custom_dir = artwork_root / "custom"
        if custom_dir.is_dir() and cand_slugs:
            for cp in sorted(custom_dir.rglob("*")):
                if not cp.is_file() or cp.suffix.lower() not in (".webp", ".png", ".jpg", ".jpeg"):
                    continue
                cslug = re.sub(r"-\d+$", "", cp.stem).lower()
                if cslug in cand_slugs:
                    probe = self._probe_image(cp, f"custom/{cp.relative_to(custom_dir).as_posix()}")
                    if static_art is None:
                        static_art = probe
                        collection = collection or "custom"
                        credit = credit or "Curated Custom Illustration"
                        processed_at = processed_at or probe["mtime"]
                    else:
                        variants.append(probe)

        if static_art is None and anim_art is None:
            return None

        return {
            "slug": slug,
            "sci": sci,
            "taxon": taxon,
            "collection": collection or "artwork",
            "credit": credit or "Dr. Rose Pipistrelle",
            "originalArtist": original_artist,
            "originalUrl": original_url,
            "notes": notes,
            "processedAt": processed_at,
            "staticArt": static_art,
            "animatedArt": anim_art,
            "animatedVariants": anim_variants,
            "defaultAnimated": default_animated_url or ((anim_art or {}).get("url")),
            "originalArt": original_art,
            "variants": variants,
            "fuglerammeSource": fug_source,
            "fuglerammeUrl": fug_url,
        }

    def _collect_drp_animations(
        self,
        drp_dir: Path,
        drp_info: dict[str, Any],
        static_var_by_num: dict[int, dict[str, Any]],
    ) -> tuple[dict[str, Any] | None, list[dict[str, Any]], str | None]:
        default_rel = drp_info.get("default_animated")
        anim_art: dict[str, Any] | None = None
        anim_info = drp_info.get("animated") or {}
        anim_rel = anim_info.get("file") if isinstance(anim_info, dict) else None
        if anim_rel and (drp_dir / anim_rel).is_file():
            anim_art = self._probe_image(drp_dir / anim_rel, f"Dr_Rose_Pipistrelle/artwork/{anim_rel}")
            anim_art["label"] = anim_info.get("label") or "Primary"
            anim_art["isDefault"] = bool(anim_info.get("default_animated")) or (default_rel == anim_rel)

        anim_variants: list[dict[str, Any]] = []
        raw_vars = [av for av in (drp_info.get("animated_variants") or []) if isinstance(av, dict)]
        for av in sorted(raw_vars, key=lambda x: (int(x.get("variant") or 2), str(x.get("tag") or ""))):
            av_rel = av.get("file")
            if av_rel and (drp_dir / av_rel).is_file():
                vnum = int(av.get("variant") or 2)
                vtag = av.get("tag")
                aprobe = self._probe_image(drp_dir / av_rel, f"Dr_Rose_Pipistrelle/artwork/{av_rel}")
                aprobe["variant"] = vnum
                if vtag:
                    aprobe["tag"] = vtag
                aprobe["label"] = av.get("label") or f"Variant {vnum}"
                aprobe["isDefault"] = bool(av.get("default_animated")) or (default_rel == av_rel)
                aprobe["staticArt"] = static_var_by_num.get(vnum)
                anim_variants.append(aprobe)

        all_anims = ([anim_art] if anim_art else []) + anim_variants
        if all_anims and not any(a.get("isDefault") for a in all_anims):
            all_anims[0]["isDefault"] = True
        default_url = next((a["url"] for a in all_anims if a.get("isDefault")), None)
        return anim_art, anim_variants, default_url

    def artwork_qa(self, dataset: str = "") -> dict[str, Any]:
        datasets = self.list_audio_datasets()
        ds_ids = [d["id"] for d in datasets]
        if not dataset or not re.fullmatch(r"audio(?:_[A-Za-z0-9_-]+)?", dataset) or dataset not in ds_ids:
            dataset = "audio_v2" if "audio_v2" in ds_ids else ds_ids[0]

        artwork_root = self.repo_root / "data" / "raw" / "artwork"
        conn = self.conn()
        db_by_sci: dict[str, dict[str, Any]] = {}
        db_by_slug: dict[str, dict[str, Any]] = {}
        db_by_fug: dict[str, dict[str, Any]] = {}
        for r in conn.execute(
            "SELECT sci, common, order_name, family, taxon_class, fugleramme_slug, bat_plate FROM species"
        ):
            d = dict(r)
            db_by_sci[d["sci"]] = d
            slug_key = re.sub(r"[^a-z0-9]+", "-", (d["sci"] or "").strip().lower()).strip("-")
            if slug_key:
                db_by_slug[slug_key] = d
            if d.get("fugleramme_slug"):
                db_by_fug[str(d["fugleramme_slug"]).lower()] = d

        # Load primary audio QA dataset and build fallback lookup across the other dataset
        primary_audio = self.audio_qa(dataset=dataset)
        audio_by_sci: dict[str, tuple[str, dict[str, Any]]] = {
            sp["sci"]: (dataset, sp)
            for sp in primary_audio.get("species", [])
            if sp.get("winners")
        }
        for other_ds in ds_ids:
            if other_ds == dataset:
                continue
            other_audio = self.audio_qa(dataset=other_ds)
            for sp in other_audio.get("species", []):
                if sp.get("winners") and sp["sci"] not in audio_by_sci:
                    audio_by_sci[sp["sci"]] = (other_ds, sp)

        drp_dir = artwork_root / "Dr_Rose_Pipistrelle" / "artwork"
        drp_manifest: dict[str, Any] = {}
        if (drp_dir / "manifest.json").is_file():
            try:
                drp_manifest = json.loads((drp_dir / "manifest.json").read_text(encoding="utf-8"))
            except Exception:
                drp_manifest = {}
        species_meta: dict[str, Any] = {}
        if (drp_dir / "species_meta.json").is_file():
            try:
                species_meta = json.loads((drp_dir / "species_meta.json").read_text(encoding="utf-8"))
            except Exception:
                species_meta = {}

        fug_dir = artwork_root / "fugleramme" / "artwork" / "classic"
        fug_manifest: dict[str, Any] = {}
        if (fug_dir / "manifest.json").is_file():
            try:
                fug_manifest = json.loads((fug_dir / "manifest.json").read_text(encoding="utf-8"))
            except Exception:
                fug_manifest = {}

        entries_by_slug: dict[str, dict[str, Any]] = {}

        def resolve_db_rec(slug: str, sci: str | None) -> dict[str, Any]:
            if sci and sci in db_by_sci:
                return db_by_sci[sci]
            if slug in db_by_fug:
                return db_by_fug[slug]
            return db_by_slug.get(slug, {})

        # 1. Index Dr_Rose_Pipistrelle cleaned static plates & animations
        for slug, info in sorted((drp_manifest.get("species") or {}).items()):
            meta = species_meta.get(slug) if isinstance(species_meta.get(slug), dict) else {}
            sci = info.get("sci") or ""
            db_rec = resolve_db_rec(slug, sci)
            sci = sci or db_rec.get("sci") or slug.replace("-", " ").capitalize()
            common = info.get("common") or db_rec.get("common") or sci
            taxon = info.get("taxon") or ("bat" if db_rec.get("bat_plate") else "bird")

            static_art: dict[str, Any] | None = None
            static_variants: list[dict[str, Any]] = []
            static_var_by_num: dict[int, dict[str, Any]] = {}
            file_meta_map = {
                f.get("file"): f
                for f in (info.get("files") or [])
                if isinstance(f, dict) and f.get("file")
            }
            prim_rel = info.get("primary_plate")
            if prim_rel and (drp_dir / prim_rel).is_file():
                static_art = self._probe_image(drp_dir / prim_rel, f"Dr_Rose_Pipistrelle/artwork/{prim_rel}")
                pfm = file_meta_map.get(prim_rel) or {}
                if pfm.get("credit"):
                    static_art["credit"] = pfm["credit"]
                if pfm.get("original_artist"):
                    static_art["originalArtist"] = pfm["original_artist"]
                if pfm.get("original_url"):
                    static_art["originalUrl"] = pfm["original_url"]
            for var_rel in info.get("variants") or []:
                if (drp_dir / var_rel).is_file():
                    vprobe = self._probe_image(drp_dir / var_rel, f"Dr_Rose_Pipistrelle/artwork/{var_rel}")
                    m_var = re.search(r"-(\d+)$", Path(var_rel).stem)
                    vnum = int(m_var.group(1)) if m_var else (len(static_var_by_num) + 2)
                    vprobe["variant"] = vnum
                    vprobe["source"] = "Dr_Rose_Pipistrelle"
                    vprobe["label"] = f"Cleaned Variant {vnum}"
                    vfm = file_meta_map.get(var_rel) or {}
                    if vfm.get("credit"):
                        vprobe["credit"] = vfm["credit"]
                    if vfm.get("original_artist"):
                        vprobe["originalArtist"] = vfm["original_artist"]
                    if vfm.get("original_url"):
                        vprobe["originalUrl"] = vfm["original_url"]
                    static_var_by_num[vnum] = vprobe
                    static_variants.append(vprobe)

            anim_art, anim_variants, default_animated_url = self._collect_drp_animations(
                drp_dir, info, static_var_by_num
            )

            processed_at = (
                meta.get("updated_at")
                or (anim_art or {}).get("mtime")
                or (static_art or {}).get("mtime")
                or drp_manifest.get("updated_at")
            )
            entries_by_slug[slug] = {
                "slug": slug,
                "sci": sci,
                "common": common,
                "taxon": taxon,
                "collection": "Dr_Rose_Pipistrelle",
                "credit": info.get("credit") or "Dr. Rose Pipistrelle",
                "originalArtist": info.get("original_artist"),
                "originalUrl": info.get("original_url"),
                "orderName": db_rec.get("order_name"),
                "family": db_rec.get("family"),
                "notes": info.get("notes") or meta.get("notes") or "",
                "processedAt": processed_at,
                "staticArt": static_art,
                "animatedArt": anim_art,
                "animatedVariants": anim_variants,
                "defaultAnimated": default_animated_url,
                "originalArt": None,
                "variants": static_variants,
                "fuglerammeSource": None,
                "fuglerammeUrl": None,
            }

        # 2. Index Fugleramme birds & attach raw originals onto matching species
        birds_dir = fug_dir / "birds"
        if birds_dir.is_dir():
            fug_by_slug: dict[str, list[Path]] = defaultdict(list)
            for p in sorted(birds_dir.glob("*.webp")):
                base = re.sub(r"-\d+$", "", p.stem).lower()
                fug_by_slug[base].append(p)
            for slug, paths in fug_by_slug.items():
                paths.sort(key=lambda p: (len(p.name), p.name))
                prim_p = paths[0]
                rel_key = f"birds/{prim_p.name}"
                fmeta = fug_manifest.get(rel_key) if isinstance(fug_manifest.get(rel_key), dict) else {}
                orig_probe = self._probe_image(prim_p, f"fugleramme/artwork/classic/birds/{prim_p.name}")
                extra_vars = []
                for idx_v, vp in enumerate(paths[1:], start=2):
                    m_v = re.search(r"-(\d+)$", vp.stem)
                    vnum = int(m_v.group(1)) if m_v else idx_v
                    ep = self._probe_image(vp, f"fugleramme/artwork/classic/birds/{vp.name}")
                    ep["variant"] = vnum
                    ep["source"] = fmeta.get("source") or "fugleramme"
                    ep["label"] = f"Fugleramme Variant {vnum}"
                    extra_vars.append(ep)
                if slug in entries_by_slug:
                    entries_by_slug[slug]["originalArt"] = orig_probe
                    entries_by_slug[slug]["fuglerammeSource"] = fmeta.get("source")
                    entries_by_slug[slug]["fuglerammeUrl"] = fmeta.get("url")
                    entries_by_slug[slug]["variants"].extend(extra_vars)
                else:
                    db_rec = resolve_db_rec(slug, None)
                    parts = slug.split("-", 1)
                    default_sci = f"{parts[0].capitalize()} {parts[1]}" if len(parts) == 2 else slug
                    sci = db_rec.get("sci") or default_sci
                    fug_artist = artist_name_for_source(fmeta.get("source"))
                    entries_by_slug[slug] = {
                        "slug": slug,
                        "sci": sci,
                        "common": db_rec.get("common") or sci,
                        "taxon": "bird",
                        "collection": "fugleramme",
                        "credit": f"Fugleramme → {fug_artist}" if fug_artist else "Fugleramme",
                        "originalArtist": fug_artist or None,
                        "originalUrl": fmeta.get("url"),
                        "orderName": db_rec.get("order_name"),
                        "family": db_rec.get("family"),
                        "notes": f"Fugleramme source: {fmeta.get('source')}" if fmeta.get("source") else "",
                        "processedAt": orig_probe["mtime"],
                        "staticArt": orig_probe,
                        "animatedArt": None,
                        "animatedVariants": [],
                        "defaultAnimated": None,
                        "originalArt": None,
                        "variants": extra_vars,
                        "fuglerammeSource": fmeta.get("source"),
                        "fuglerammeUrl": fmeta.get("url"),
                    }

        # 3. Any standalone artwork/custom/* not yet indexed
        custom_dir = artwork_root / "custom"
        if custom_dir.is_dir():
            for cp in sorted(custom_dir.rglob("*")):
                if not cp.is_file() or cp.suffix.lower() not in (".webp", ".png", ".jpg", ".jpeg"):
                    continue
                slug = re.sub(r"-\d+$", "", cp.stem).lower()
                rel = f"custom/{cp.relative_to(custom_dir).as_posix()}"
                probe = self._probe_image(cp, rel)
                if slug in entries_by_slug:
                    entries_by_slug[slug]["variants"].append(probe)
                else:
                    db_rec = resolve_db_rec(slug, None)
                    parts = slug.split("-", 1)
                    default_sci = f"{parts[0].capitalize()} {parts[1]}" if len(parts) == 2 else slug
                    entries_by_slug[slug] = {
                        "slug": slug,
                        "sci": db_rec.get("sci") or default_sci,
                        "common": db_rec.get("common") or default_sci,
                        "taxon": "bat" if db_rec.get("bat_plate") else "bird",
                        "collection": "custom",
                        "credit": "Curated Custom Illustration",
                        "originalArtist": None,
                        "originalUrl": None,
                        "orderName": db_rec.get("order_name"),
                        "family": db_rec.get("family"),
                        "notes": "Custom drop-in artwork",
                        "processedAt": probe["mtime"],
                        "staticArt": probe,
                        "animatedArt": None,
                        "animatedVariants": [],
                        "originalArt": None,
                        "variants": [],
                        "fuglerammeSource": None,
                        "fuglerammeUrl": None,
                    }

        # 4. Attach curated audio clips & Slot 1 sync metadata
        species_list: list[dict[str, Any]] = []
        synced_ready_count = 0
        animated_count = 0
        drp_count = 0
        fug_count = 0
        bats_count = 0
        birds_anim_count = 0

        for slug in sorted(entries_by_slug):
            item = entries_by_slug[slug]
            if item["collection"] == "Dr_Rose_Pipistrelle":
                drp_count += 1
            elif item["collection"] == "fugleramme":
                fug_count += 1
            if item["taxon"] == "bat":
                bats_count += 1
            if item["animatedArt"] is not None:
                animated_count += 1
                if item["taxon"] == "bird":
                    birds_anim_count += 1

            aud_hit = audio_by_sci.get(item["sci"])
            audio_clips: list[dict[str, Any]] = []
            audio_ds = dataset
            slot1_info: dict[str, Any] | None = None
            if aud_hit is not None:
                audio_ds, aud_sp = aud_hit
                audio_clips = sorted(aud_sp.get("winners") or [], key=lambda w: int(w.get("slot") or 99))
                slot1_info = self._build_slot1_summary(audio_clips, audio_ds)

            has_synced = bool(item["animatedArt"] and slot1_info and slot1_info.get("url"))
            if has_synced:
                synced_ready_count += 1

            item["audioDataset"] = audio_ds
            item["audioClips"] = audio_clips
            item["slot1"] = slot1_info
            item["hasSyncedAudio"] = has_synced
            species_list.append(item)

        return {
            "dataset": dataset,
            "datasets": datasets,
            "manifestUpdatedAt": drp_manifest.get("updated_at"),
            "species": species_list,
            "summary": {
                "totalSpecies": len(species_list),
                "drpCount": drp_count,
                "fuglerammeCount": fug_count,
                "animatedCount": animated_count,
                "batsCount": bats_count,
                "birdsAnimatedCount": birds_anim_count,
                "syncedReadyCount": synced_ready_count,
            },
        }

    def resolve_audio_file(self, fname: str, dataset: str = "audio") -> tuple[Path | None, str]:
        m_mp3 = re.fullmatch(r"(?:XC(\d+)|((?:INAT|WC|GBIF)[A-Za-z0-9_-]+))\.mp3", fname)
        if m_mp3:
            cid = m_mp3.group(1) or m_mp3.group(2)
            return self._scan_audio_files(dataset=dataset).get(cid), "audio/mpeg"
        m_m4a = re.fullmatch(r"(?:XC(\d+)|((?:INAT|WC|GBIF)[A-Za-z0-9_-]+))_slot(\d+)\.m4a", fname)
        if m_m4a:
            cid, slot = (m_m4a.group(1) or m_m4a.group(2)), int(m_m4a.group(3))
            proc_map = self._scan_processed_files(dataset=dataset)
            hit = proc_map.get((cid, slot))
            if hit is None:
                hit = next((p for (pxc, _ps), p in proc_map.items() if pxc == cid), None)
            return hit, "audio/mp4"
        return None, ""


def make_handler(state: ExplorerState) -> type[BaseHTTPRequestHandler]:
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, format: str, *args: Any) -> None:
            pass

        def _send_json(self, code: int, payload: Any) -> None:
            body = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def _send_html(self, code: int, html_bytes: bytes) -> None:
            self.send_response(code)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(html_bytes)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(html_bytes)

        def do_GET(self) -> None:
            parsed = urllib.parse.urlparse(self.path)
            path = parsed.path
            qs = urllib.parse.parse_qs(parsed.query)

            if path == "/" or path == "/index.html":
                if not state.html_path.exists():
                    self._send_json(HTTPStatus.NOT_FOUND, {"error": "explorer.html not found"})
                    return
                self._send_html(HTTPStatus.OK, state.html_path.read_bytes())
                return

            if path == "/api/stats":
                self._send_json(HTTPStatus.OK, state.stats())
                return

            if path == "/api/audio-qa":
                ds = (qs.get("dataset") or ["audio"])[0]
                self._send_json(HTTPStatus.OK, state.audio_qa(dataset=ds))
                return

            if path == "/api/artwork-qa":
                ds = (qs.get("dataset") or [""])[0]
                self._send_json(HTTPStatus.OK, state.artwork_qa(dataset=ds))
                return

            if path.startswith("/api/artwork-file/"):
                rel = urllib.parse.unquote(path[len("/api/artwork-file/") :])
                fpath, content_type = state.resolve_artwork_file(rel)
                if fpath is None or not fpath.is_file():
                    self._send_json(HTTPStatus.NOT_FOUND, {"error": f"Artwork file not found: {rel}"})
                    return
                data = fpath.read_bytes()
                self.send_response(HTTPStatus.OK)
                self.send_header("Content-Type", content_type)
                self.send_header("Content-Length", str(len(data)))
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                self.wfile.write(data)
                return

            if path.startswith("/api/audio-meta/"):
                sci = urllib.parse.unquote(path[len("/api/audio-meta/") :])
                ds = (qs.get("dataset") or ["audio"])[0]
                meta = state.audio_species_meta(sci, dataset=ds)
                if meta is None:
                    self._send_json(HTTPStatus.NOT_FOUND, {"error": f"Metadata not found for {sci}"})
                else:
                    self._send_json(HTTPStatus.OK, meta)
                return

            if path.startswith("/api/audio-file/"):
                fname = urllib.parse.unquote(path[len("/api/audio-file/") :])
                if not (
                    re.fullmatch(r"(?:XC\d+|(?:INAT|WC|GBIF)[A-Za-z0-9_-]+)\.mp3", fname)
                    or re.fullmatch(r"(?:XC\d+|(?:INAT|WC|GBIF)[A-Za-z0-9_-]+)_slot\d+\.m4a", fname)
                ):
                    self._send_json(HTTPStatus.BAD_REQUEST, {"error": "Invalid audio filename"})
                    return
                ds = (qs.get("dataset") or ["audio"])[0]
                fpath, content_type = state.resolve_audio_file(fname, dataset=ds)
                if fpath is None or not fpath.is_file():
                    self._send_json(HTTPStatus.NOT_FOUND, {"error": f"Audio file not found: {fname}"})
                    return
                data = fpath.read_bytes()
                total = len(data)
                rng = self.headers.get("Range")
                if rng and rng.startswith("bytes="):
                    part = rng[6:].split(",", 1)[0]
                    s_raw, _, e_raw = part.partition("-")
                    start = int(s_raw) if s_raw else 0
                    end = int(e_raw) if e_raw else total - 1
                    start = max(0, min(start, total - 1))
                    end = max(start, min(end, total - 1))
                    chunk = data[start : end + 1]
                    self.send_response(HTTPStatus.PARTIAL_CONTENT)
                    self.send_header("Content-Type", content_type)
                    self.send_header("Accept-Ranges", "bytes")
                    self.send_header("Content-Range", f"bytes {start}-{end}/{total}")
                    self.send_header("Content-Length", str(len(chunk)))
                    self.end_headers()
                    self.wfile.write(chunk)
                    return
                self.send_response(HTTPStatus.OK)
                self.send_header("Content-Type", content_type)
                self.send_header("Accept-Ranges", "bytes")
                self.send_header("Content-Length", str(total))
                self.end_headers()
                self.wfile.write(data)
                return

            if path == "/api/audit":
                try:
                    limit = int((qs.get("limit") or ["100"])[0])
                    offset = int((qs.get("offset") or ["0"])[0])
                except ValueError:
                    limit, offset = 100, 0
                res = state.query_audit(
                    field=(qs.get("field") or [""])[0],
                    source=(qs.get("source") or [""])[0],
                    confidence=(qs.get("confidence") or [""])[0],
                    q=(qs.get("q") or [""])[0],
                    limit=limit,
                    offset=offset,
                )
                self._send_json(HTTPStatus.OK, res)
                return

            if path == "/api/species":
                try:
                    limit = int((qs.get("limit") or ["100"])[0])
                    offset = int((qs.get("offset") or ["0"])[0])
                except ValueError:
                    limit, offset = 100, 0
                res = state.query_species(
                    q=(qs.get("q") or [""])[0],
                    cls=(qs.get("cls") or [""])[0],
                    model=(qs.get("model") or [""])[0],
                    flag=(qs.get("flag") or [""])[0],
                    art_source=(qs.get("art_source") or [""])[0],
                    audio_source=(qs.get("audio_source") or [""])[0],
                    sort=(qs.get("sort") or ["sci"])[0],
                    direction=(qs.get("dir") or ["asc"])[0],
                    limit=limit,
                    offset=offset,
                )
                self._send_json(HTTPStatus.OK, res)
                return

            if path.startswith("/api/species/"):
                raw_sci = urllib.parse.unquote(path[len("/api/species/") :])
                detail = state.species_detail(raw_sci)
                if detail is None:
                    self._send_json(HTTPStatus.NOT_FOUND, {"error": f"Species not found: {raw_sci}"})
                else:
                    self._send_json(HTTPStatus.OK, detail)
                return

            self._send_json(HTTPStatus.NOT_FOUND, {"error": f"Unknown route: {path}"})

        def do_POST(self) -> None:
            parsed = urllib.parse.urlparse(self.path)
            if parsed.path == "/api/audio-qa/override":
                try:
                    length = int(self.headers.get("Content-Length") or "0")
                    raw = self.rfile.read(min(length, 16384)).decode("utf-8")
                    body = json.loads(raw) if raw else {}
                    res = state.save_audio_override(
                        str(body.get("sci") or ""),
                        str(body.get("xcId") or ""),
                        str(body.get("action") or ""),
                    )
                except Exception as exc:
                    self._send_json(HTTPStatus.BAD_REQUEST, {"error": f"Invalid JSON body: {exc}"})
                    return
                status = HTTPStatus.BAD_REQUEST if "error" in res else HTTPStatus.OK
                self._send_json(status, res)
                return
            if parsed.path != "/api/sql":
                self._send_json(HTTPStatus.NOT_FOUND, {"error": f"Unknown route: {parsed.path}"})
                return
            try:
                length = int(self.headers.get("Content-Length") or "0")
                raw = self.rfile.read(min(length, 65536)).decode("utf-8")
                body = json.loads(raw) if raw else {}
                sql = str(body.get("sql") or "")
            except Exception as exc:
                self._send_json(HTTPStatus.BAD_REQUEST, {"error": f"Invalid JSON body: {exc}"})
                return
            res = state.run_readonly_sql(sql)
            status = HTTPStatus.BAD_REQUEST if "error" in res else HTTPStatus.OK
            self._send_json(status, res)

    return Handler


def main() -> int:
    parser = argparse.ArgumentParser(description="Local read-only SQLite species database explorer")
    parser.add_argument("--db", default="data/raw/compiled/species.db", help="Path to SQLite .db (falls back to assets/data/species.db.gz)")
    parser.add_argument("--host", default="127.0.0.1", help="Bind host (default: 127.0.0.1)")
    parser.add_argument("--port", type=int, default=8765, help="Bind port (default: 8765)")
    parser.add_argument("--open", action="store_true", help="Open default browser on startup")
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parents[2]
    db_path = resolve_db_path(repo_root, args.db)
    state = ExplorerState(repo_root, db_path)

    server = ThreadingHTTPServer((args.host, args.port), make_handler(state))
    url = f"http://{args.host}:{server.server_port}"
    print(f"[explore_db] DB      : {db_path} ({state.db_bytes / 1e6:.2f} MB)", flush=True)
    print(f"[explore_db] Models  : {len(state.model_info)} label slices loaded", flush=True)
    print(f"[explore_db] Serving : {url}", flush=True)

    if args.open:
        threading.Timer(0.3, lambda: webbrowser.open(url)).start()

    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\n[explore_db] Shutting down.", flush=True)
        return 0
    finally:
        server.server_close()


if __name__ == "__main__":
    raise SystemExit(main())
