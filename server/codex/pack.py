"""Export frozen, release-ready offline Codex packs from Unraid SQLite + media.

Produces under `<data>/packs/`:
  - `codex-<tier>.sqlite.gz`: clean, VACUUMed offline SQLite snapshot (stripped of `harvest_log`)
  - `thumbs-<tier>.tar.gz`: 160 px WebP thumbnail bundle for 0 ms zoomed-out Codex walls
  - `codex_embeddings.bin` + `codex_embeddings_index.json`: compact int8 semantic search index
  - `curation-export.json`: full human curation & rejection ledger
  - `manifest.json`: SHA-256 checksums, byte sizes, counts, and download URLs
"""

from __future__ import annotations

import argparse
import gzip
import hashlib
import json
import shutil
import sqlite3
import tarfile
import tempfile
from pathlib import Path
from typing import Any

from db import connect, data_dir, db_path, export_curation_payload, init_db, utc_now
from embeddings import build_embeddings


def _sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def _artifact_entry(path: Path) -> dict[str, Any]:
    return {
        "filename": path.name,
        "url": f"/pack/{path.name}",
        "bytes": path.stat().st_size,
        "sha256": _sha256(path),
    }


def _build_clean_sqlite_gz(root: Path, dest_gz: Path, max_tier: int | None) -> dict[str, int]:
    """Creates a clean, optionally tier-filtered, VACUUMed, gzipped SQLite release DB."""
    src_path = db_path(root)
    with tempfile.TemporaryDirectory() as td:
        clean_db = Path(td) / "codex_clean.sqlite"
        src = sqlite3.connect(str(src_path))
        dst = sqlite3.connect(str(clean_db))
        try:
            src.backup(dst)
        finally:
            dst.close()
            src.close()

        conn = sqlite3.connect(str(clean_db))
        try:
            conn.execute("PRAGMA journal_mode = DELETE")
            conn.execute("PRAGMA foreign_keys = ON")
            # Strip bulky operational harvest logs from shipped client packs
            conn.execute("DELETE FROM harvest_log")
            if max_tier is not None:
                conn.execute("DELETE FROM species WHERE tier > ?", (max_tier,))
            counts = {
                "species": conn.execute("SELECT COUNT(*) FROM species").fetchone()[0],
                "verified": conn.execute("SELECT COUNT(*) FROM species WHERE status = 'verified'").fetchone()[0],
                "plates": conn.execute("SELECT COUNT(*) FROM plates WHERE COALESCE(human_verdict,'') != 'wrong'").fetchone()[0],
                "audio": conn.execute("SELECT COUNT(*) FROM audio_clips WHERE COALESCE(human_verdict,'') != 'wrong'").fetchone()[0],
            }
            conn.commit()
            conn.execute("VACUUM")
        finally:
            conn.close()

        tmp_gz = dest_gz.with_suffix(".gz.tmp")
        with clean_db.open("rb") as f_in, gzip.open(tmp_gz, "wb", compresslevel=6) as f_out:
            shutil.copyfileobj(f_in, f_out)
        tmp_gz.replace(dest_gz)
    return counts


def export_pack(
    root: Path,
    *,
    max_tier: int | None = None,
    include_embeddings: bool = True,
    embeddings_backend: str = "auto",
    embeddings_model: str = "BAAI/bge-small-en-v1.5",
    embeddings_api_url: str | None = None,
    embeddings_dim: int | None = None,
) -> dict[str, Any]:
    init_db(root)
    packs = root / "packs"
    packs.mkdir(parents=True, exist_ok=True)
    suffix = f"tier{max_tier}" if max_tier else "all"

    # 1. Clean VACUUMed gzipped SQLite snapshot
    gz_path = packs / f"codex-{suffix}.sqlite.gz"
    counts = _build_clean_sqlite_gz(root, gz_path, max_tier)

    # 2. WebP thumbnail archive for matching tier
    thumbs_path = packs / f"thumbs-{suffix}.tar.gz"
    where = "WHERE s.tier <= ?" if max_tier else ""
    params = [max_tier] if max_tier else []
    thumb_count = 0
    tmp_tar = thumbs_path.with_suffix(".gz.tmp")
    with connect(root) as conn, tarfile.open(tmp_tar, "w:gz") as tar:
        rows = conn.execute(
            f"""
            SELECT s.sci, p.thumb_path
            FROM species s
            JOIN plates p ON p.sci = s.sci AND p.is_primary = 1
            {where}
            """,
            params,
        ).fetchall()
        for r in rows:
            rel = r["thumb_path"]
            if not rel:
                continue
            f = root / rel
            if f.exists():
                tar.add(f, arcname=f"{r['sci']}.webp")
                thumb_count += 1
    tmp_tar.replace(thumbs_path)
    counts["thumbs"] = thumb_count

    # 3. Curation ledger JSON
    cur_path = packs / "curation-export.json"
    with connect(root) as conn:
        cur_path.write_text(json.dumps(export_curation_payload(conn), indent=2), encoding="utf-8")

    # 4. Compact int8 semantic embeddings
    artifacts: dict[str, Any] = {
        "sqlite_gz": _artifact_entry(gz_path),
        "thumbs_tar_gz": _artifact_entry(thumbs_path),
        "curation_json": _artifact_entry(cur_path),
    }
    if include_embeddings:
        emb = build_embeddings(
            root,
            backend=embeddings_backend,
            model_name=embeddings_model,
            max_tier=max_tier,
            api_url=embeddings_api_url,
            target_dim=embeddings_dim,
        )
        artifacts["embeddings_bin"] = _artifact_entry(Path(emb["bin_path"]))
        artifacts["embeddings_index"] = _artifact_entry(Path(emb["index_path"]))
        counts["embeddings"] = emb["count"]

    manifest: dict[str, Any] = {
        "version": 1,
        "built_at": utc_now(),
        "tier": max_tier or "all",
        "counts": counts,
        "artifacts": artifacts,
    }
    manifest_path = packs / "manifest.json"
    manifest_path.write_text(json.dumps(manifest, indent=2), encoding="utf-8")

    print(
        f"[pack] Exported {gz_path.name} ({gz_path.stat().st_size // 1024} KB), "
        f"{thumbs_path.name} ({thumb_count} thumbs, {thumbs_path.stat().st_size // 1024} KB), "
        f"curation-export.json, and manifest.json.",
        flush=True,
    )
    return manifest


def main() -> None:
    parser = argparse.ArgumentParser(description="Export offline birdsongs.ai Codex release packs")
    parser.add_argument("--tier", type=int, default=None, help="Include species up to this tier (default: all)")
    parser.add_argument("--no-embeddings", action="store_true", help="Skip building int8 semantic embeddings")
    parser.add_argument("--embeddings-backend", choices=("auto", "openai", "bge", "hashed"), default="auto")
    parser.add_argument("--embeddings-model", type=str, default="BAAI/bge-small-en-v1.5")
    parser.add_argument("--embeddings-api-url", type=str, default=None)
    parser.add_argument("--embeddings-dim", type=int, default=None)
    args = parser.parse_args()
    export_pack(
        data_dir(),
        max_tier=args.tier,
        include_embeddings=not args.no_embeddings,
        embeddings_backend=args.embeddings_backend,
        embeddings_model=args.embeddings_model,
        embeddings_api_url=args.embeddings_api_url,
        embeddings_dim=args.embeddings_dim,
    )


if __name__ == "__main__":
    main()
