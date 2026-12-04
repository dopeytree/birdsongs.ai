"""FastAPI Codex backend, remote QA API, semantic search & Review UI for Unraid."""

from __future__ import annotations

from datetime import datetime, timezone
import gzip
import hashlib
import json
import os
import shutil
import sqlite3
import tempfile
from pathlib import Path
from typing import Any

from fastapi import FastAPI, HTTPException, Query
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, HTMLResponse, JSONResponse, RedirectResponse
import httpx
from pydantic import BaseModel

from db import (
    apply_curation_payload,
    connect,
    data_dir,
    db_path,
    export_curation_payload,
    init_db,
    log_harvest,
    promote_best_plate,
    utc_now,
)
from embeddings import SemanticIndex, hybrid_search
from harvester import USER_AGENT, harvest_one, make_client, save_image_and_thumb
from pack import export_pack

app = FastAPI(title="birdsongs.ai Codex Server", version="0.2.0")
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_methods=["*"],
    allow_headers=["*"],
)

_semantic_cache: tuple[float, SemanticIndex | None] = (0.0, None)


def _get_semantic_index(root: Path | None = None) -> SemanticIndex | None:
    global _semantic_cache
    packs = (root or data_dir()) / "packs"
    idx_file = packs / "codex_embeddings_index.json"
    if not idx_file.exists():
        _semantic_cache = (0.0, None)
        return None
    mtime = idx_file.stat().st_mtime
    if _semantic_cache[0] != mtime or _semantic_cache[1] is None:
        _semantic_cache = (mtime, SemanticIndex.load(packs))
    return _semantic_cache[1]


@app.on_event("startup")
def _startup() -> None:
    init_db()


def _ensure_plate_cached(root: Path, plate_id: int) -> tuple[str | None, str | None]:
    """Downloads & thumbnails a plate on demand if it has no local WebP cache yet."""
    with connect(root) as conn:
        p = conn.execute(
            "SELECT id, sci, url, local_path, thumb_path FROM plates WHERE id = ? LIMIT 1", (plate_id,)
        ).fetchone()
    if not p:
        return None, None
    if p["local_path"] and (root / p["local_path"]).exists():
        return p["local_path"], p["thumb_path"]
    url = (p["url"] or "").strip()
    if not url.startswith(("http://", "https://")):
        return None, None
    try:
        with httpx.Client(
            timeout=httpx.Timeout(12.0, connect=6.0),
            follow_redirects=True,
            headers={"User-Agent": USER_AGENT},
        ) as client:
            resp = client.get(url)
            if resp.status_code != 200 or not resp.content:
                return None, None
            plate_rel, thumb_rel = save_image_and_thumb(root, p["sci"], url, resp.content)
        with connect(root) as conn:
            conn.execute(
                "UPDATE plates SET local_path = ?, thumb_path = ? WHERE id = ?",
                (plate_rel, thumb_rel, plate_id),
            )
        return plate_rel, thumb_rel
    except Exception:
        return None, None


@app.get("/", include_in_schema=False)
def root_redirect() -> RedirectResponse:
    return RedirectResponse(url="/review")


class VerdictBody(BaseModel):
    verdict: str | None = None  # 'correct' | 'wrong' | None
    reason: str | None = None


class PlateQABody(BaseModel):
    qa_score: float
    qa_status: str  # 'pass' | 'suspect' | 'mismatch'
    qa_label: str = ""


class PackBuildBody(BaseModel):
    tier: int | None = None
    include_embeddings: bool = True
    embeddings_backend: str = "auto"
    embeddings_model: str = "BAAI/bge-small-en-v1.5"
    embeddings_api_url: str | None = None
    embeddings_dim: int | None = None


class SpeciesEditBody(BaseModel):
    common_override: str | None = None
    family_override: str | None = None
    region_override: str | None = None
    wingspan_override: float | None = None
    mass_override: float | None = None
    blurb_override: str | None = None
    notes: str | None = None
    status: str | None = None  # 'unreviewed' | 'verified' | 'flagged'
    custom_image_url: str | None = None


@app.get("/health")
def health() -> dict[str, Any]:
    root = data_dir()
    idx = _get_semantic_index(root)
    return {
        "ok": True,
        "version": app.version,
        "data_dir": str(root),
        "semantic_index": bool(idx),
        "semantic_model": idx.model if idx else None,
    }


@app.get("/stats")
def stats() -> dict[str, Any]:
    root = data_dir()
    idx = _get_semantic_index(root)
    with connect(root) as conn:
        total = conn.execute("SELECT COUNT(*) FROM species").fetchone()[0]
        harvested = conn.execute("SELECT COUNT(*) FROM species WHERE harvested_at IS NOT NULL").fetchone()[0]
        verified = conn.execute("SELECT COUNT(*) FROM species WHERE status = 'verified'").fetchone()[0]
        flagged = conn.execute("SELECT COUNT(*) FROM species WHERE status = 'flagged'").fetchone()[0]
        by_tier = [
            dict(r)
            for r in conn.execute(
                """
                SELECT tier,
                  COUNT(*) AS total,
                  SUM(CASE WHEN harvested_at IS NOT NULL THEN 1 ELSE 0 END) AS harvested,
                  SUM(CASE WHEN status = 'verified' THEN 1 ELSE 0 END) AS verified,
                  SUM(CASE WHEN plate_status IN ('verified','fugleramme','commons_plate','photo_fallback') THEN 1 ELSE 0 END) AS has_plate,
                  SUM(CASE WHEN plate_status = 'suspect' THEN 1 ELSE 0 END) AS suspect_plate,
                  SUM(CASE WHEN plate_status IN ('missing','rejected') THEN 1 ELSE 0 END) AS missing_plate,
                  SUM(CASE WHEN audio_status IN ('1_clip','2_clips') THEN 1 ELSE 0 END) AS has_audio
                FROM species
                GROUP BY tier
                ORDER BY tier ASC
                """
            )
        ]
        by_plate = {
            r["plate_status"]: r["n"]
            for r in conn.execute("SELECT plate_status, COUNT(*) AS n FROM species GROUP BY plate_status")
        }
        qa_counts = {
            (r["qa_status"] or "unchecked"): r["n"]
            for r in conn.execute(
                "SELECT qa_status, COUNT(*) AS n FROM plates WHERE local_path IS NOT NULL GROUP BY qa_status"
            )
        }
        return {
            "total_species": total,
            "harvested": harvested,
            "verified": verified,
            "flagged": flagged,
            "by_tier": by_tier,
            "by_plate_status": by_plate,
            "qa": qa_counts,
            "embeddings_loaded": bool(idx),
            "embeddings_model": idx.model if idx else None,
        }


@app.get("/api/catalog")
def get_catalog(
    tier: int | None = Query(None),
    verified_only: bool = Query(False),
) -> JSONResponse:
    """Compact full-catalog metadata feed for the app's Codex gallery."""
    where: list[str] = []
    params: list[Any] = []
    if tier is not None:
        where.append("s.tier <= ?")
        params.append(tier)
    if verified_only:
        where.append("s.status = 'verified'")
    clause = f"WHERE {' AND '.join(where)}" if where else ""
    with connect() as conn:
        rows = conn.execute(
            f"""
            SELECT s.sci, COALESCE(s.common_override, s.common) AS common,
                   s.taxon_class AS class, s.tier,
                   COALESCE(s.family_override, s.family) AS family,
                   s.order_name AS order_name,
                   COALESCE(s.region_override, s.region) AS region,
                   COALESCE(s.wingspan_override, s.wingspan_cm) AS wingspan_cm,
                   COALESCE(s.mass_override, s.mass_g) AS mass_g,
                   s.iucn, s.tags_json, s.status, s.plate_status, s.audio_status,
                   s.updated_at,
                   p.kind AS plate_kind, p.artist AS plate_artist,
                   p.qa_status AS plate_qa_status,
                   CASE WHEN p.thumb_path IS NOT NULL THEN 1 ELSE 0 END AS has_thumb
            FROM species s
            LEFT JOIN plates p ON p.sci = s.sci AND p.is_primary = 1
            {clause}
            ORDER BY s.tier ASC, common ASC
            """,
            params,
        ).fetchall()
    max_updated = ""
    items: list[dict[str, Any]] = []
    for r in rows:
        d = dict(r)
        upd = d.pop("updated_at", "") or ""
        if upd > max_updated:
            max_updated = upd
        raw_tags = d.pop("tags_json", "[]") or "[]"
        try:
            d["tags"] = json.loads(raw_tags)
        except Exception:
            d["tags"] = []
        items.append(d)
    payload = {"count": len(items), "items": items}
    etag = hashlib.sha1(
        json.dumps({"n": len(items), "u": max_updated, "t": tier, "v": verified_only}, sort_keys=True).encode()
    ).hexdigest()[:16]
    return JSONResponse(payload, headers={"ETag": f'"{etag}"', "Cache-Control": "public, max-age=120"})


@app.get("/api/search")
def search_species(
    q: str = Query(..., min_length=1),
    tier: int | None = Query(None),
    status: str | None = Query(None),
    plate_status: str | None = Query(None),
    limit: int = Query(30, ge=1, le=200),
) -> dict[str, Any]:
    """Hybrid FTS5 BM25 + compact int8 vector semantic search."""
    root = data_dir()
    idx = _get_semantic_index(root)
    with connect(root) as conn:
        items = hybrid_search(
            conn,
            q,
            index=idx,
            tier=tier,
            status=status,
            plate_status=plate_status,
            limit=limit,
        )
    return {
        "query": q,
        "semantic": bool(idx),
        "model": idx.model if idx else None,
        "count": len(items),
        "items": items,
    }


@app.get("/api/species")
def list_species(
    tier: int | None = Query(None),
    status: str | None = Query(None),
    plate_status: str | None = Query(None),
    qa_status: str | None = Query(None),
    q: str | None = Query(None),
    limit: int = Query(100, ge=1, le=500),
    offset: int = Query(0, ge=0),
) -> dict[str, Any]:
    where: list[str] = []
    params: list[Any] = []
    if tier is not None:
        where.append("s.tier = ?")
        params.append(tier)
    if status:
        where.append("s.status = ?")
        params.append(status)
    if plate_status:
        if plate_status == "missing":
            where.append("s.plate_status IN ('missing', 'rejected')")
        else:
            where.append("s.plate_status = ?")
            params.append(plate_status)
    if qa_status:
        where.append("p.qa_status = ?")
        params.append(qa_status)
    if q and q.strip():
        like = f"%{q.strip().lower()}%"
        where.append(
            "(lower(s.sci) LIKE ? OR lower(COALESCE(s.common_override, s.common)) LIKE ? "
            "OR lower(COALESCE(s.family_override, s.family, '')) LIKE ?)"
        )
        params.extend([like, like, like])
    clause = f"WHERE {' AND '.join(where)}" if where else ""
    with connect() as conn:
        total = conn.execute(
            f"""
            SELECT COUNT(*) FROM species s
            LEFT JOIN plates p ON p.sci = s.sci AND p.is_primary = 1
            {clause}
            """,
            params,
        ).fetchone()[0]
        rows = conn.execute(
            f"""
            SELECT s.sci, COALESCE(s.common_override, s.common) AS common, s.taxon_class, s.tier,
                   COALESCE(s.family_override, s.family) AS family,
                   COALESCE(s.region_override, s.region) AS region,
                   COALESCE(s.wingspan_override, s.wingspan_cm) AS wingspan_cm,
                   COALESCE(s.mass_override, s.mass_g) AS mass_g,
                   s.status, s.plate_status, s.audio_status, s.traits_status,
                   p.thumb_path, p.local_path, p.source AS plate_source, p.kind AS plate_kind,
                   p.qa_score, p.qa_status, p.qa_label
            FROM species s
            LEFT JOIN plates p ON p.sci = s.sci AND p.is_primary = 1
            {clause}
            ORDER BY s.tier ASC, common ASC
            LIMIT ? OFFSET ?
            """,
            [*params, limit, offset],
        ).fetchall()
        return {"total": total, "items": [dict(r) for r in rows]}


@app.get("/api/species/{sci}/card")
def get_species_card(sci: str) -> dict[str, Any]:
    """Unified single-request BirdCard payload (traits, blurb, plates, audio, QA)."""
    with connect() as conn:
        row = conn.execute("SELECT * FROM species WHERE sci = ?", (sci,)).fetchone()
        if not row:
            raise HTTPException(status_code=404, detail="Species not found")
        plates = [
            {
                "id": p["id"],
                "url": f"/plates/by-id/{p['id']}" if p["local_path"] else p["url"],
                "remote_url": p["url"],
                "thumb_url": f"/thumbs/{sci}.webp" if p["is_primary"] and p["thumb_path"] else None,
                "source": p["source"],
                "kind": p["kind"],
                "ready": p["kind"] in ("cutout", "photo"),
                "artist": p["artist"],
                "license": p["license"],
                "page_url": p["page_url"],
                "is_primary": bool(p["is_primary"]),
                "qa_score": p["qa_score"],
                "qa_status": p["qa_status"],
                "qa_label": p["qa_label"],
                "human_verdict": p["human_verdict"],
            }
            for p in conn.execute(
                """
                SELECT * FROM plates
                WHERE sci = ? AND COALESCE(human_verdict, '') != 'wrong'
                ORDER BY is_primary DESC, auto_score DESC, id ASC
                """,
                (sci,),
            )
        ]
        audio = [
            {
                "id": a["id"],
                "url": f"/audio/{a['id']}.m4a" if a["local_path"] else a["url"],
                "remote_url": a["url"],
                "cached": bool(a["local_path"]),
                "label": a["label"],
                "source": a["source"],
                "recordist": a["recordist"],
                "location": a["location"],
                "license": a["license"],
                "page_url": a["page_url"],
                "human_verdict": a["human_verdict"],
            }
            for a in conn.execute(
                "SELECT * FROM audio_clips WHERE sci = ? AND COALESCE(human_verdict, '') != 'wrong' ORDER BY id ASC",
                (sci,),
            )
        ]
        try:
            tags = json.loads(row["tags_json"] or "[]")
        except Exception:
            tags = []
        return {
            "sci": row["sci"],
            "common": row["common_override"] or row["common"],
            "taxon_class": row["taxon_class"],
            "tier": row["tier"],
            "order": row["order_name"],
            "family": row["family_override"] or row["family"],
            "region": row["region_override"] or row["region"],
            "wingspan_cm": row["wingspan_override"] if row["wingspan_override"] is not None else row["wingspan_cm"],
            "mass_g": row["mass_override"] if row["mass_override"] is not None else row["mass_g"],
            "iucn": row["iucn"],
            "gbif_key": row["gbif_key"],
            "wikidata_id": row["wikidata_id"],
            "blurb": row["blurb_override"] or row["blurb"],
            "blurb_url": row["blurb_url"],
            "notes": row["notes"],
            "tags": tags,
            "status": row["status"],
            "plate_status": row["plate_status"],
            "audio_status": row["audio_status"],
            "plates": plates,
            "audio": audio,
        }


@app.get("/api/species/{sci}")
def get_species(sci: str) -> dict[str, Any]:
    with connect() as conn:
        row = conn.execute("SELECT * FROM species WHERE sci = ?", (sci,)).fetchone()
        if not row:
            raise HTTPException(status_code=404, detail="Species not found")
        plates = [
            dict(p)
            for p in conn.execute(
                "SELECT * FROM plates WHERE sci = ? ORDER BY is_primary DESC, auto_score DESC, id ASC", (sci,)
            )
        ]
        audio = [
            dict(a)
            for a in conn.execute("SELECT * FROM audio_clips WHERE sci = ? ORDER BY id ASC", (sci,))
        ]
        logs = [
            dict(l)
            for l in conn.execute("SELECT * FROM harvest_log WHERE sci = ? ORDER BY id DESC LIMIT 20", (sci,))
        ]
        return {"species": dict(row), "plates": plates, "audio": audio, "logs": logs}


@app.post("/api/species/{sci}")
def update_species(sci: str, body: SpeciesEditBody) -> dict[str, Any]:
    now = utc_now()
    with connect() as conn:
        exists = conn.execute("SELECT 1 FROM species WHERE sci = ?", (sci,)).fetchone()
        if not exists:
            raise HTTPException(status_code=404, detail="Species not found")

        def clean(s: str | None) -> str | None:
            if s is None:
                return None
            t = s.strip()
            return t if t else None

        conn.execute(
            """
            UPDATE species SET
              common_override = ?,
              family_override = ?,
              region_override = ?,
              wingspan_override = ?,
              mass_override = ?,
              blurb_override = ?,
              notes = ?,
              status = COALESCE(?, status),
              updated_at = ?
            WHERE sci = ?
            """,
            (
                clean(body.common_override),
                clean(body.family_override),
                clean(body.region_override),
                body.wingspan_override,
                body.mass_override,
                clean(body.blurb_override),
                clean(body.notes),
                body.status,
                now,
                sci,
            ),
        )
        custom_plate_id: int | None = None
        if body.custom_image_url and body.custom_image_url.strip():
            url = body.custom_image_url.strip()
            picked_at = datetime.now(timezone.utc).isoformat()
            conn.execute(
                """
                INSERT INTO plates(sci, url, source, kind, artist, human_verdict, picked_at, auto_score, created_at)
                VALUES (?, ?, 'custom', 'illustration', 'Curated custom', 'correct', ?, 999.0, ?)
                ON CONFLICT(sci, url) DO UPDATE SET
                  human_verdict = 'correct',
                  picked_at = excluded.picked_at
                """,
                (sci, url, picked_at, now),
            )
            row_p = conn.execute("SELECT id FROM plates WHERE sci = ? AND url = ?", (sci, url)).fetchone()
            custom_plate_id = row_p["id"] if row_p else None
            promote_best_plate(conn, sci)
        conn.execute(
            "INSERT INTO curation_events(at, sci, kind, target, verdict, note) VALUES (?, ?, 'edit', 'metadata', ?, ?)",
            (now, sci, body.status or "edited", clean(body.notes)),
        )
    if custom_plate_id is not None:
        _ensure_plate_cached(data_dir(), custom_plate_id)
    return get_species(sci)


@app.post("/api/species/{sci}/reharvest")
def reharvest_species(sci: str) -> dict[str, Any]:
    """Re-runs harvesting for a single species (skipping any rejected plates/audio)."""
    root = data_dir()
    with connect(root) as conn:
        row = conn.execute("SELECT sci, common FROM species WHERE sci = ?", (sci,)).fetchone()
    if not row:
        raise HTTPException(status_code=404, detail="Species not found")
    allow_photo = os.environ.get("ALLOW_PHOTO_FALLBACK", "true").lower() in ("1", "true", "yes")
    download_audio = os.environ.get("DOWNLOAD_AUDIO", "true").lower() in ("1", "true", "yes")
    with make_client() as client:
        harvest_one(
            root,
            client,
            row["sci"],
            row["common"],
            allow_photo=allow_photo,
            download_audio=download_audio,
            delay=0.25,
        )
    return get_species(sci)


@app.post("/api/plates/{plate_id}/verdict")
def verdict_plate(plate_id: int, body: VerdictBody) -> dict[str, Any]:
    now = utc_now()
    picked_at = datetime.now(timezone.utc).isoformat() if body.verdict == "correct" else None
    root = data_dir()
    with connect(root) as conn:
        p = conn.execute("SELECT * FROM plates WHERE id = ?", (plate_id,)).fetchone()
        if not p:
            raise HTTPException(status_code=404, detail="Plate not found")
        if body.verdict == "correct":
            # Only one candidate plate should hold the active 'correct' selection at a time
            conn.execute(
                "UPDATE plates SET human_verdict = NULL, picked_at = NULL WHERE sci = ? AND id != ? AND human_verdict = 'correct'",
                (p["sci"], plate_id),
            )
        conn.execute(
            "UPDATE plates SET human_verdict = ?, picked_at = ?, reject_reason = ? WHERE id = ?",
            (body.verdict, picked_at, body.reason, plate_id),
        )
        best = promote_best_plate(conn, p["sci"])
        if body.verdict:
            conn.execute(
                "INSERT INTO curation_events(at, sci, kind, target, verdict, note) VALUES (?, ?, 'image', ?, ?, ?)",
                (now, p["sci"], p["url"], body.verdict, body.reason),
            )
        best_id = best["id"] if best else None
        best_needs_cache = bool(best and not best["local_path"])
        sci = p["sci"]
    if best_id is not None and best_needs_cache:
        _ensure_plate_cached(root, best_id)
    return {"ok": True, "sci": sci, "primary_plate_id": best_id}


@app.get("/api/qa/queue")
def qa_queue(
    tier: int | None = Query(None),
    limit: int = Query(200, ge=1, le=1000),
) -> dict[str, Any]:
    """Returns cached, unchecked plates for remote Mac MPS / RTX 3060 CUDA BioCLIP workers."""
    where = ["p.local_path IS NOT NULL", "COALESCE(p.human_verdict, '') = ''", "p.qa_checked_at IS NULL"]
    params: list[Any] = []
    if tier is not None:
        where.append("s.tier <= ?")
        params.append(tier)
    with connect() as conn:
        rows = conn.execute(
            f"""
            SELECT p.id, p.sci, p.url, p.source, p.kind, p.artist,
                   COALESCE(s.common_override, s.common) AS common, s.taxon_class, s.tier
            FROM plates p
            JOIN species s ON s.sci = p.sci
            WHERE {' AND '.join(where)}
            ORDER BY s.tier ASC, p.is_primary DESC, p.id ASC
            LIMIT ?
            """,
            [*params, limit],
        ).fetchall()
        return {"count": len(rows), "items": [dict(r) for r in rows]}


@app.post("/api/plates/{plate_id}/qa")
def submit_plate_qa(plate_id: int, body: PlateQABody) -> dict[str, Any]:
    """Stores automated BioCLIP / heuristic visual QA verdict and re-ranks primary plate."""
    if body.qa_status not in ("pass", "suspect", "mismatch"):
        raise HTTPException(status_code=400, detail="qa_status must be pass, suspect, or mismatch")
    now = utc_now()
    with connect() as conn:
        p = conn.execute("SELECT * FROM plates WHERE id = ?", (plate_id,)).fetchone()
        if not p:
            raise HTTPException(status_code=404, detail="Plate not found")
        conn.execute(
            "UPDATE plates SET qa_score = ?, qa_status = ?, qa_label = ?, qa_checked_at = ? WHERE id = ?",
            (body.qa_score, body.qa_status, body.qa_label, now, plate_id),
        )
        if body.qa_status != "pass":
            log_harvest(conn, p["sci"], "qa", body.qa_status, detail=f"plate#{plate_id} {body.qa_label}")
        best = promote_best_plate(conn, p["sci"])
        return {
            "ok": True,
            "sci": p["sci"],
            "qa_status": body.qa_status,
            "primary_plate_id": best["id"] if best else None,
        }


@app.post("/api/audio/{clip_id}/verdict")
def verdict_audio(clip_id: int, body: VerdictBody) -> dict[str, Any]:
    now = utc_now()
    with connect() as conn:
        a = conn.execute("SELECT * FROM audio_clips WHERE id = ?", (clip_id,)).fetchone()
        if not a:
            raise HTTPException(status_code=404, detail="Audio clip not found")
        conn.execute("UPDATE audio_clips SET human_verdict = ? WHERE id = ?", (body.verdict, clip_id))
        if body.verdict:
            conn.execute(
                "INSERT INTO curation_events(at, sci, kind, target, verdict, note) VALUES (?, ?, 'audio', ?, ?, ?)",
                (now, a["sci"], a["url"], body.verdict, body.reason),
            )
        return {"ok": True, "sci": a["sci"]}


@app.get("/thumbs/{sci}.webp")
def serve_thumb(sci: str):
    root = data_dir()
    with connect(root) as conn:
        p = conn.execute(
            "SELECT id, thumb_path, local_path FROM plates WHERE sci = ? AND is_primary = 1 LIMIT 1", (sci,)
        ).fetchone()
    if not p:
        raise HTTPException(status_code=404, detail="No plate cached")
    rel = p["thumb_path"] or p["local_path"]
    if not rel or not (root / rel).exists():
        plate_rel, thumb_rel = _ensure_plate_cached(root, p["id"])
        rel = thumb_rel or plate_rel
    if not rel:
        raise HTTPException(status_code=404, detail="Plate not downloaded yet")
    path = root / rel
    if not path.exists():
        raise HTTPException(status_code=404, detail="File missing on disk")
    return FileResponse(path, media_type="image/webp", headers={"Cache-Control": "public, max-age=604800"})


@app.get("/plates/by-id/{plate_id}")
def serve_plate_by_id(plate_id: int):
    root = data_dir()
    with connect(root) as conn:
        p = conn.execute(
            "SELECT id, local_path, thumb_path, artist, kind FROM plates WHERE id = ? LIMIT 1", (plate_id,)
        ).fetchone()
    if not p:
        raise HTTPException(status_code=404, detail="Plate not found")
    rel = p["local_path"] or p["thumb_path"]
    if not rel or not (root / rel).exists():
        plate_rel, thumb_rel = _ensure_plate_cached(root, p["id"])
        rel = plate_rel or thumb_rel
    if not rel:
        raise HTTPException(status_code=404, detail="Plate not downloaded yet")
    path = root / rel
    if not path.exists():
        raise HTTPException(status_code=404, detail="File missing on disk")
    return FileResponse(
        path,
        media_type="image/webp",
        headers={
            "Cache-Control": "public, max-age=604800",
            "X-Plate-Artist": (p["artist"] or "").encode("ascii", "ignore").decode(),
            "X-Plate-Kind": p["kind"] or "illustration",
        },
    )


@app.get("/plates/{sci}")
def serve_plate(sci: str):
    root = data_dir()
    with connect(root) as conn:
        p = conn.execute(
            "SELECT id, local_path, thumb_path, artist, license, page_url, kind FROM plates WHERE sci = ? AND is_primary = 1 LIMIT 1",
            (sci,),
        ).fetchone()
    if not p:
        raise HTTPException(status_code=404, detail="No plate cached")
    rel = p["local_path"] or p["thumb_path"]
    if not rel or not (root / rel).exists():
        plate_rel, thumb_rel = _ensure_plate_cached(root, p["id"])
        rel = plate_rel or thumb_rel
    if not rel:
        raise HTTPException(status_code=404, detail="Plate not downloaded yet")
    path = root / rel
    if not path.exists():
        raise HTTPException(status_code=404, detail="File missing on disk")
    return FileResponse(
        path,
        media_type="image/webp",
        headers={
            "Cache-Control": "public, max-age=604800",
            "X-Plate-Artist": (p["artist"] or "").encode("ascii", "ignore").decode(),
            "X-Plate-Kind": p["kind"] or "illustration",
        },
    )


@app.get("/audio/{clip_id}.m4a")
def serve_audio(clip_id: int):
    root = data_dir()
    with connect(root) as conn:
        a = conn.execute("SELECT local_path FROM audio_clips WHERE id = ?", (clip_id,)).fetchone()
    if not a or not a["local_path"]:
        raise HTTPException(status_code=404, detail="Audio file not cached")
    path = root / a["local_path"]
    if not path.exists():
        raise HTTPException(status_code=404, detail="Audio file missing on disk")
    return FileResponse(path, media_type="audio/mp4", headers={"Cache-Control": "public, max-age=604800"})


@app.get("/api/curation")
def get_curation() -> JSONResponse:
    with connect() as conn:
        return JSONResponse(export_curation_payload(conn))


@app.post("/api/curation")
def post_curation(payload: dict[str, Any]) -> dict[str, Any]:
    with connect() as conn:
        updated = apply_curation_payload(conn, payload)
        return {"ok": True, "updated_species": updated, "merged": export_curation_payload(conn)}


@app.get("/api/logs")
def get_logs(limit: int = Query(150, ge=1, le=500), outcome: str | None = Query(None)) -> list[dict[str, Any]]:
    with connect() as conn:
        if outcome:
            rows = conn.execute(
                "SELECT * FROM harvest_log WHERE outcome = ? ORDER BY id DESC LIMIT ?", (outcome, limit)
            ).fetchall()
        else:
            rows = conn.execute("SELECT * FROM harvest_log ORDER BY id DESC LIMIT ?", (limit,)).fetchall()
        return [dict(r) for r in rows]


@app.post("/api/pack/build")
def build_pack_endpoint(body: PackBuildBody) -> dict[str, Any]:
    root = data_dir()
    manifest = export_pack(
        root,
        max_tier=body.tier,
        include_embeddings=body.include_embeddings,
        embeddings_backend=body.embeddings_backend,
        embeddings_model=body.embeddings_model,
        embeddings_api_url=body.embeddings_api_url,
        embeddings_dim=body.embeddings_dim,
    )
    # Refresh in-memory semantic index immediately after pack build
    _get_semantic_index(root)
    return {"ok": True, "manifest": manifest}


@app.get("/pack/manifest.json")
def get_pack_manifest():
    path = data_dir() / "packs" / "manifest.json"
    if not path.exists():
        raise HTTPException(status_code=404, detail="No pack exported yet. Run pack.py or POST /api/pack/build.")
    return FileResponse(path, media_type="application/json")


@app.get("/pack/codex.sqlite.gz")
def download_pack():
    src = db_path()
    if not src.exists():
        raise HTTPException(status_code=404, detail="Database not initialized yet")
    out = data_dir() / "packs" / "codex.sqlite.gz"
    with tempfile.TemporaryDirectory() as td:
        snap = Path(td) / "snap.sqlite"
        sconn = sqlite3.connect(str(src))
        dconn = sqlite3.connect(str(snap))
        try:
            sconn.backup(dconn)
            dconn.execute("PRAGMA journal_mode = DELETE")
            dconn.commit()
        finally:
            dconn.close()
            sconn.close()
        tmp_gz = out.with_suffix(".gz.tmp")
        with snap.open("rb") as f_in, gzip.open(tmp_gz, "wb", compresslevel=6) as f_out:
            shutil.copyfileobj(f_in, f_out)
        tmp_gz.replace(out)
    return FileResponse(out, media_type="application/gzip", filename="codex.sqlite.gz")


@app.get("/pack/{filename}")
def download_named_pack(filename: str):
    if "/" in filename or "\\" in filename or ".." in filename:
        raise HTTPException(status_code=400, detail="Invalid filename")
    path = data_dir() / "packs" / filename
    if not path.exists() or not path.is_file():
        raise HTTPException(status_code=404, detail="Pack file not found")
    return FileResponse(path, filename=filename)


@app.get("/review", response_class=HTMLResponse)
def review_ui() -> HTMLResponse:
    html_path = Path(__file__).parent / "review.html"
    return HTMLResponse(html_path.read_text(encoding="utf-8"))
