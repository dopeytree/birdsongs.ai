"""FastAPI Codex server & species-by-species Review UI for Unraid."""

from __future__ import annotations

import gzip
import shutil
import tempfile
from pathlib import Path
from typing import Any

from fastapi import FastAPI, HTTPException, Query
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, HTMLResponse, JSONResponse
from pydantic import BaseModel

from db import (
    apply_curation_payload,
    connect,
    data_dir,
    db_path,
    export_curation_payload,
    init_db,
    promote_best_plate,
    utc_now,
)

app = FastAPI(title="birdsongs.ai Codex Server", version="0.1.0")
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_methods=["*"],
    allow_headers=["*"],
)


@app.on_event("startup")
def _startup() -> None:
    init_db()


class VerdictBody(BaseModel):
    verdict: str | None = None  # 'correct' | 'wrong' | None
    reason: str | None = None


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
    return {"ok": True, "data_dir": str(data_dir())}


@app.get("/stats")
def stats() -> dict[str, Any]:
    with connect() as conn:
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
        return {
            "total_species": total,
            "harvested": harvested,
            "verified": verified,
            "flagged": flagged,
            "by_tier": by_tier,
            "by_plate_status": by_plate,
        }


@app.get("/api/species")
def list_species(
    tier: int | None = Query(None),
    status: str | None = Query(None),
    plate_status: str | None = Query(None),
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
        where.append("s.plate_status = ?")
        params.append(plate_status)
    if q and q.strip():
        like = f"%{q.strip().lower()}%"
        where.append("(lower(s.sci) LIKE ? OR lower(COALESCE(s.common_override, s.common)) LIKE ? OR lower(COALESCE(s.family_override, s.family, '')) LIKE ?)")
        params.extend([like, like, like])
    clause = f"WHERE {' AND '.join(where)}" if where else ""
    with connect() as conn:
        total = conn.execute(f"SELECT COUNT(*) FROM species s {clause}", params).fetchone()[0]
        rows = conn.execute(
            f"""
            SELECT s.sci, COALESCE(s.common_override, s.common) AS common, s.taxon_class, s.tier,
                   COALESCE(s.family_override, s.family) AS family,
                   COALESCE(s.region_override, s.region) AS region,
                   COALESCE(s.wingspan_override, s.wingspan_cm) AS wingspan_cm,
                   COALESCE(s.mass_override, s.mass_g) AS mass_g,
                   s.status, s.plate_status, s.audio_status, s.traits_status,
                   p.thumb_path, p.local_path, p.source AS plate_source, p.kind AS plate_kind
            FROM species s
            LEFT JOIN plates p ON p.sci = s.sci AND p.is_primary = 1
            {clause}
            ORDER BY s.tier ASC, common ASC
            LIMIT ? OFFSET ?
            """,
            [*params, limit, offset],
        ).fetchall()
        return {"total": total, "items": [dict(r) for r in rows]}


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
        if body.custom_image_url and body.custom_image_url.strip():
            url = body.custom_image_url.strip()
            conn.execute(
                """
                INSERT OR IGNORE INTO plates(sci, url, source, kind, artist, human_verdict, auto_score, created_at)
                VALUES (?, ?, 'custom', 'illustration', 'Curated custom', 'correct', 999.0, ?)
                """,
                (sci, url, now),
            )
            promote_best_plate(conn, sci)
        conn.execute(
            "INSERT INTO curation_events(at, sci, kind, target, verdict, note) VALUES (?, ?, 'edit', 'metadata', ?, ?)",
            (now, sci, body.status or "edited", clean(body.notes)),
        )
    return get_species(sci)


@app.post("/api/plates/{plate_id}/verdict")
def verdict_plate(plate_id: int, body: VerdictBody) -> dict[str, Any]:
    now = utc_now()
    with connect() as conn:
        p = conn.execute("SELECT * FROM plates WHERE id = ?", (plate_id,)).fetchone()
        if not p:
            raise HTTPException(status_code=404, detail="Plate not found")
        conn.execute(
            "UPDATE plates SET human_verdict = ?, reject_reason = ? WHERE id = ?",
            (body.verdict, body.reason, plate_id),
        )
        best = promote_best_plate(conn, p["sci"])
        if body.verdict:
            conn.execute(
                "INSERT INTO curation_events(at, sci, kind, target, verdict, note) VALUES (?, ?, 'image', ?, ?, ?)",
                (now, p["sci"], p["url"], body.verdict, body.reason),
            )
        return {"ok": True, "sci": p["sci"], "primary_plate_id": best["id"] if best else None}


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
            "SELECT thumb_path, local_path FROM plates WHERE sci = ? AND is_primary = 1 LIMIT 1", (sci,)
        ).fetchone()
    if not p:
        raise HTTPException(status_code=404, detail="No plate cached")
    rel = p["thumb_path"] or p["local_path"]
    if not rel:
        raise HTTPException(status_code=404, detail="Plate not downloaded yet")
    path = root / rel
    if not path.exists():
        raise HTTPException(status_code=404, detail="File missing on disk")
    return FileResponse(path, media_type="image/webp", headers={"Cache-Control": "public, max-age=604800"})


@app.get("/plates/{sci}")
def serve_plate(sci: str):
    root = data_dir()
    with connect(root) as conn:
        p = conn.execute(
            "SELECT local_path, thumb_path, artist, license, page_url, kind FROM plates WHERE sci = ? AND is_primary = 1 LIMIT 1",
            (sci,),
        ).fetchone()
    if not p:
        raise HTTPException(status_code=404, detail="No plate cached")
    rel = p["local_path"] or p["thumb_path"]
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


@app.get("/pack/codex.sqlite.gz")
def download_pack():
    src = db_path()
    if not src.exists():
        raise HTTPException(status_code=404, detail="Database not initialized yet")
    out = data_dir() / "packs" / "codex.sqlite.gz"
    with tempfile.NamedTemporaryFile(delete=False) as tmp:
        tmp_path = Path(tmp.name)
    try:
        with src.open("rb") as f_in, gzip.open(tmp_path, "wb", compresslevel=6) as f_out:
            shutil.copyfileobj(f_in, f_out)
        shutil.move(str(tmp_path), str(out))
    finally:
        tmp_path.unlink(missing_ok=True)
    return FileResponse(out, media_type="application/gzip", filename="codex.sqlite.gz")


@app.get("/review", response_class=HTMLResponse)
def review_ui() -> HTMLResponse:
    html_path = Path(__file__).parent / "review.html"
    return HTMLResponse(html_path.read_text(encoding="utf-8"))
