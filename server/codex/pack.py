"""Export frozen, release-ready offline Codex packs from Unraid SQLite + media.

Produces:
  - `packs/codex-tier<N>.sqlite.gz`: clean offline SQLite snapshot (with overrides applied)
  - `packs/thumbs-tier<N>.tar.gz`: 160 px WebP thumbnail bundle for 0 ms zoomed-out Codex walls
  - `packs/curation-export.json`: full human curation & rejection ledger for future embeddings/ML runs
"""

from __future__ import annotations

import argparse
import gzip
import json
import shutil
import tarfile
from pathlib import Path

from db import connect, data_dir, db_path, export_curation_payload


def export_pack(root: Path, max_tier: int | None = None) -> dict[str, str]:
    packs = root / "packs"
    packs.mkdir(parents=True, exist_ok=True)
    suffix = f"tier{max_tier}" if max_tier else "all"

    # 1. Gzipped SQLite snapshot
    gz_path = packs / f"codex-{suffix}.sqlite.gz"
    with db_path(root).open("rb") as f_in, gzip.open(gz_path, "wb", compresslevel=6) as f_out:
        shutil.copyfileobj(f_in, f_out)

    # 2. WebP thumbnail archive for matching tier
    thumbs_path = packs / f"thumbs-{suffix}.tar.gz"
    where = "WHERE s.tier <= ?" if max_tier else ""
    params = [max_tier] if max_tier else []
    count = 0
    with connect(root) as conn, tarfile.open(thumbs_path, "w:gz") as tar:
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
                count += 1

    # 3. Curation ledger JSON
    cur_path = packs / "curation-export.json"
    with connect(root) as conn:
        cur_path.write_text(json.dumps(export_curation_payload(conn), indent=2), encoding="utf-8")

    print(
        f"[pack] Exported {gz_path.name} ({gz_path.stat().st_size // 1024} KB), "
        f"{thumbs_path.name} ({count} thumbs, {thumbs_path.stat().st_size // 1024} KB), "
        f"and {cur_path.name}."
    )
    return {"sqlite_gz": str(gz_path), "thumbs_tar_gz": str(thumbs_path), "curation_json": str(cur_path)}


def main() -> None:
    parser = argparse.ArgumentParser(description="Export offline birdsongs.ai Codex release packs")
    parser.add_argument("--tier", type=int, default=None, help="Include species up to this tier (default: all)")
    args = parser.parse_args()
    export_pack(data_dir(), max_tier=args.tier)


if __name__ == "__main__":
    main()
