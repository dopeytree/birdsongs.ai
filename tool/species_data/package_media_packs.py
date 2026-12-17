#!/usr/bin/env python3
"""Package downloadable POSIX ustar .tar media packs for Birdsongs.ai.

Creates three deterministic uncompressed ustar archives under `data/raw/audio_v2/packs/`:
  1. `nonuk_sonographs_2k.tar`      — 565 NonUK 2K pure_clean WebPs + manifest.json
  2. `uk_audio_slot1_slot2.tar`     — 585 UK Slot 1 + Slot 2 normalised .m4a clips + manifest.json
  3. `nonuk_audio_slot1_slot2.tar`  — 565 NonUK Slot 1 + Slot 2 normalised .m4a clips + manifest.json
"""

from __future__ import annotations

import hashlib
import io
import json
import tarfile
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parents[2]
AUDIO_V2_DIR = REPO_ROOT / "data" / "raw" / "audio_v2"
NON_UK_DIR = AUDIO_V2_DIR / "NonUK"
PACKS_DIR = AUDIO_V2_DIR / "packs"


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while True:
            chunk = f.read(1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def _add_bytes_ustar(tf: tarfile.TarFile, arcname: str, data: bytes) -> None:
    info = tarfile.TarInfo(name=arcname)
    info.size = len(data)
    info.mode = 0o644
    info.mtime = 0
    info.uid = 0
    info.gid = 0
    info.uname = ""
    info.gname = ""
    tf.addfile(info, io.BytesIO(data))


def _add_file_ustar(tf: tarfile.TarFile, arcname: str, src_path: Path) -> None:
    info = tarfile.TarInfo(name=arcname)
    info.size = src_path.stat().st_size
    info.mode = 0o644
    info.mtime = 0
    info.uid = 0
    info.gid = 0
    info.uname = ""
    info.gname = ""
    with src_path.open("rb") as f:
        tf.addfile(info, f)


def build_nonuk_sonographs_pack(out_tar: Path) -> dict[str, Any]:
    src_dir = NON_UK_DIR / "pack_2k"
    manifest_path = src_dir / "manifest.json"
    if not manifest_path.is_file():
        raise FileNotFoundError(f"Missing NonUK 2K pack manifest: {manifest_path}")
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    species = manifest.get("species") or {}

    out_tar.parent.mkdir(parents=True, exist_ok=True)
    tmp = out_tar.with_suffix(".tar.tmp")
    with tarfile.open(tmp, "w", format=tarfile.USTAR_FORMAT) as tf:
        _add_file_ustar(tf, "manifest.json", manifest_path)
        for slug in sorted(species):
            fname = str(species[slug])
            src_file = src_dir / fname
            if not src_file.is_file():
                raise FileNotFoundError(f"Missing NonUK WebP for {slug}: {src_file}")
            _add_file_ustar(tf, fname, src_file)
    tmp.replace(out_tar)
    return {
        "id": "nonuk_sonographs_2k",
        "filename": out_tar.name,
        "species_count": len(species),
        "clip_count": len(species),
        "bytes": out_tar.stat().st_size,
        "sha256": sha256_file(out_tar),
    }


def build_audio_pack(
    *,
    pack_id: str,
    src_root: Path,
    exclude_non_uk: bool,
    out_tar: Path,
) -> dict[str, Any]:
    species_entries: dict[str, list[dict[str, Any]]] = {}
    files_to_pack: list[tuple[str, Path]] = []
    clip_count = 0

    for meta_path in sorted(src_root.rglob("metadata.json")):
        rel_parts = meta_path.relative_to(src_root).parts
        if exclude_non_uk and "NonUK" in rel_parts:
            continue
        meta = json.loads(meta_path.read_text(encoding="utf-8"))
        slug = meta_path.parent.name.lower()
        winners = sorted(
            (w for w in (meta.get("winners") or []) if int(w.get("slot") or 0) in (1, 2)),
            key=lambda w: int(w.get("slot") or 99),
        )
        clips: list[dict[str, Any]] = []
        for w in winners:
            slot = int(w["slot"])
            proc_rel = w.get("processed_path")
            if not proc_rel:
                continue
            src_m4a = src_root / proc_rel
            if not src_m4a.is_file():
                src_m4a = AUDIO_V2_DIR / proc_rel
            if not src_m4a.is_file():
                continue
            arc_file = f"{slug}_slot{slot}.m4a"
            xc_id = str(w.get("xc_id") or "")
            clips.append({
                "slot": slot,
                "file": arc_file,
                "xc_id": xc_id,
                "page_url": w.get("page_url") or (f"https://xeno-canto.org/{xc_id}" if xc_id else None),
                "label": w.get("label") or ("Song" if slot == 1 else "Call"),
                "source": w.get("source") or "Xeno-canto",
                "recordist": w.get("recordist") or "",
                "location": w.get("location") or "",
                "license": w.get("license") or "",
                "qa_score": int(round(float(w.get("qa_score") or 90))),
                "duration_sec": w.get("processed_duration_sec") or w.get("duration_sec") or 6.0,
            })
            files_to_pack.append((arc_file, src_m4a))
            clip_count += 1
        if clips:
            species_entries[slug] = clips

    manifest = {
        "version": 1,
        "pack": pack_id,
        "generated_at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "species_count": len(species_entries),
        "clip_count": clip_count,
        "species": species_entries,
    }
    manifest_bytes = (json.dumps(manifest, indent=2, ensure_ascii=False) + "\n").encode("utf-8")

    out_tar.parent.mkdir(parents=True, exist_ok=True)
    tmp = out_tar.with_suffix(".tar.tmp")
    with tarfile.open(tmp, "w", format=tarfile.USTAR_FORMAT) as tf:
        _add_bytes_ustar(tf, "manifest.json", manifest_bytes)
        for arc_file, src_m4a in sorted(files_to_pack, key=lambda pair: pair[0]):
            _add_file_ustar(tf, arc_file, src_m4a)
    tmp.replace(out_tar)
    return {
        "id": pack_id,
        "filename": out_tar.name,
        "species_count": len(species_entries),
        "clip_count": clip_count,
        "bytes": out_tar.stat().st_size,
        "sha256": sha256_file(out_tar),
    }


def main() -> int:
    t0 = time.time()
    packs = [
        build_nonuk_sonographs_pack(PACKS_DIR / "nonuk_sonographs_2k.tar"),
        build_audio_pack(
            pack_id="uk_audio_s1_s2",
            src_root=AUDIO_V2_DIR,
            exclude_non_uk=True,
            out_tar=PACKS_DIR / "uk_audio_slot1_slot2.tar",
        ),
        build_audio_pack(
            pack_id="nonuk_audio_s1_s2",
            src_root=NON_UK_DIR,
            exclude_non_uk=False,
            out_tar=PACKS_DIR / "nonuk_audio_slot1_slot2.tar",
        ),
    ]
    summary = {
        "version": 1,
        "generated_at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "packs": packs,
    }
    manifest_out = PACKS_DIR / "packs_manifest.json"
    tmp_m = manifest_out.with_suffix(".json.tmp")
    tmp_m.write_text(json.dumps(summary, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    tmp_m.replace(manifest_out)

    print(f"Packaged {len(packs)} .tar archives in {time.time() - t0:.2f}s:")
    for p in packs:
        print(
            f"  {p['filename']:30s} | species={p['species_count']:3d} clips={p['clip_count']:4d} "
            f"| bytes={p['bytes']:10d} ({p['bytes']/1024/1024:.2f} MB) | sha256={p['sha256']}"
        )
    print(f"Manifest: {manifest_out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
