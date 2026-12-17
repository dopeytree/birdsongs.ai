#!/usr/bin/env python3
"""Bundle Dr_Rose_Pipistrelle default animated WebPs, matching stills, and Slot 1 audio into Flutter assets.

Re-encodes bird animated WebPs to `assets/plates/animated/<slug>.webp` at a compact bundle
quality while preserving exact per-frame durations (verified via `webpmux -info`), exports
matching <=1024 px RGBA-cleaned stills to `assets/plates/animated_still/<slug>.webp`,
SHA-256 syncs bat animated WebPs, and copies bird Slot 1 `.m4a` clips from `data/raw/audio_v2`
to `assets/audio/slot1/<slug>.m4a` with `assets/audio/slot1/manifest.json`.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image, ImageSequence

REPO_ROOT = Path(__file__).resolve().parents[2]
DRP_DIR = REPO_ROOT / "data" / "raw" / "artwork" / "Dr_Rose_Pipistrelle" / "artwork"
AUDIO_V2_DIR = REPO_ROOT / "data" / "raw" / "audio_v2"
ANIM_DST_DIR = REPO_ROOT / "assets" / "plates" / "animated"
STILL_DST_DIR = REPO_ROOT / "assets" / "plates" / "animated_still"
SLOT1_DST_DIR = REPO_ROOT / "assets" / "audio" / "slot1"

WEBMUX_BIN = shutil.which("webpmux") or "/usr/local/bin/webpmux"
ANIM_QUALITY = 78
ANIM_METHOD = 4
STILL_MAX_DIM = 1024
STILL_QUALITY = 90
STILL_METHOD = 6

FRAME_LINE_RE = re.compile(r"^\s*\d+:\s+\d+\s+\d+\s+\w+\s+\d+\s+\d+\s+(\d+)\b")


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    return sha256_bytes(path.read_bytes())


def webpmux_info(path: Path) -> tuple[int, list[int], bool]:
    """Return `(frame_count, durations_ms, has_transparency)` parsed from `webpmux -info`."""
    proc = subprocess.run(
        [WEBMUX_BIN, "-info", str(path)],
        capture_output=True,
        text=True,
        check=True,
    )
    out = proc.stdout
    has_alpha = False
    expected_frames = 0
    durations: list[int] = []
    for line in out.splitlines():
        if line.startswith("Features present:"):
            has_alpha = "transparency" in line
        elif line.startswith("Number of frames:"):
            expected_frames = int(line.split(":", 1)[1].strip())
        else:
            m = FRAME_LINE_RE.match(line)
            if m:
                durations.append(int(m.group(1)))
    if expected_frames <= 0 or len(durations) != expected_frames:
        raise RuntimeError(
            f"Unexpected webpmux -info output for {path}: "
            f"expected {expected_frames} frames, parsed {len(durations)}"
        )
    return expected_frames, durations, has_alpha


def zero_transparent_rgb(im: Image.Image) -> Image.Image:
    """Zero RGB where alpha == 0 so lossy WebP compression emits zero halo fringe."""
    rgba = im.convert("RGBA")
    arr = np.array(rgba, dtype=np.uint8)
    mask = arr[..., 3] == 0
    if np.any(mask):
        arr[mask, :3] = 0
    return Image.fromarray(arr, mode="RGBA")


def reencode_animated_webp(src: Path, dst: Path) -> tuple[int, int, int, int]:
    """Re-encode `src` animated WebP to `dst`, asserting identical frame count & total duration."""
    src_n, src_durs, src_alpha = webpmux_info(src)
    with Image.open(src) as im:
        frames = [zero_transparent_rgb(f) for f in ImageSequence.Iterator(im)]
    if len(frames) != src_n:
        raise RuntimeError(f"Pillow frame count {len(frames)} != webpmux {src_n} for {src}")

    dst.parent.mkdir(parents=True, exist_ok=True)
    tmp = dst.with_suffix(".webp.tmp")
    frames[0].save(
        tmp,
        format="WEBP",
        save_all=True,
        append_images=frames[1:],
        duration=src_durs,
        loop=0,
        lossless=False,
        quality=ANIM_QUALITY,
        method=ANIM_METHOD,
        minimize_size=True,
        background=(0, 0, 0, 0),
        allow_mixed=False,
    )
    dst_n, dst_durs, dst_alpha = webpmux_info(tmp)
    assert dst_n == src_n, f"Frame count mismatch for {dst.name}: {dst_n} != {src_n}"
    assert dst_durs == src_durs, f"Durations mismatch for {dst.name}"
    assert sum(dst_durs) == sum(src_durs), f"Total duration mismatch for {dst.name}"
    if src_alpha:
        assert dst_alpha, f"Transparency dropped for {dst.name}"
    tmp.replace(dst)
    return src.stat().st_size, dst.stat().st_size, dst_n, sum(dst_durs)


def export_clean_still(src: Path, dst: Path) -> int:
    """Export matching <=1024 px RGBA-cleaned still WebP for resting frames."""
    with Image.open(src) as im:
        cleaned = zero_transparent_rgb(im)
    w, h = cleaned.size
    longest = max(w, h)
    if longest > STILL_MAX_DIM:
        scale = STILL_MAX_DIM / float(longest)
        nw = max(1, int(round(w * scale)))
        nh = max(1, int(round(h * scale)))
        cleaned = zero_transparent_rgb(cleaned.resize((nw, nh), Image.Resampling.LANCZOS))
    dst.parent.mkdir(parents=True, exist_ok=True)
    tmp = dst.with_suffix(".webp.tmp")
    cleaned.save(tmp, format="WEBP", quality=STILL_QUALITY, method=STILL_METHOD)
    tmp.replace(dst)
    return dst.stat().st_size


def resolve_matching_static(info: dict[str, Any], default_anim_rel: str, slug: str) -> Path:
    stem = Path(default_anim_rel).stem
    m = re.match(rf"^{re.escape(slug)}-(\d+)(?:-[a-z0-9_]+)?$", stem)
    if m:
        vnum = m.group(1)
        for vrel in info.get("variants") or []:
            vpath = DRP_DIR / vrel
            if vpath.is_file() and re.fullmatch(rf"{re.escape(slug)}-{vnum}", vpath.stem):
                return vpath
    prim_rel = info.get("primary_plate")
    if prim_rel and (DRP_DIR / prim_rel).is_file():
        return DRP_DIR / prim_rel
    raise FileNotFoundError(f"No static plate found for {slug} ({default_anim_rel})")


def index_audio_v2_slot1() -> tuple[dict[str, dict[str, Any]], dict[str, dict[str, Any]]]:
    by_slug: dict[str, dict[str, Any]] = {}
    by_sci: dict[str, dict[str, Any]] = {}
    for meta_path in sorted(AUDIO_V2_DIR.rglob("metadata.json")):
        if "NonUK" in meta_path.relative_to(AUDIO_V2_DIR).parts:
            continue
        try:
            meta = json.loads(meta_path.read_text(encoding="utf-8"))
        except Exception:
            continue
        winners = [w for w in (meta.get("winners") or []) if int(w.get("slot") or 0) == 1]
        if not winners or not winners[0].get("processed_path"):
            continue
        w = winners[0]
        rec = {
            "sci": meta.get("sci") or "",
            "slug": meta_path.parent.name.lower(),
            "winner": w,
        }
        by_slug[rec["slug"]] = rec
        if rec["sci"]:
            by_sci[str(rec["sci"]).strip().lower()] = rec
    return by_slug, by_sci


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--refresh", action="store_true", help="Force re-encoding even when destination files are up to date")
    args = parser.parse_args()
    refresh = bool(args.refresh)

    manifest_path = DRP_DIR / "manifest.json"
    if not manifest_path.is_file():
        print(f"Missing manifest: {manifest_path}", file=sys.stderr)
        return 1
    drp_manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    species_map: dict[str, dict[str, Any]] = drp_manifest.get("species") or {}

    ANIM_DST_DIR.mkdir(parents=True, exist_ok=True)
    STILL_DST_DIR.mkdir(parents=True, exist_ok=True)
    SLOT1_DST_DIR.mkdir(parents=True, exist_ok=True)

    audio_by_slug, audio_by_sci = index_audio_v2_slot1()
    slot1_manifest_species: dict[str, Any] = {}
    still_manifest_species: dict[str, Any] = {}
    rows: list[tuple[str, str, int, int, int, int, int, str]] = []
    bats_synced = 0
    bats_unchanged = 0

    for slug in sorted(species_map):
        info = species_map[slug]
        taxon = str(info.get("taxon") or "bird")
        default_anim_rel = info.get("default_animated") or (info.get("animated") or {}).get("file")
        if not default_anim_rel:
            continue
        src_anim = DRP_DIR / default_anim_rel
        if not src_anim.is_file():
            raise FileNotFoundError(f"Missing animated WebP: {src_anim}")
        dst_anim = ANIM_DST_DIR / f"{slug}.webp"

        if taxon == "bat":
            src_bytes = src_anim.read_bytes()
            if not dst_anim.is_file() or sha256_bytes(src_bytes) != sha256_file(dst_anim):
                dst_anim.write_bytes(src_bytes)
                bats_synced += 1
            else:
                bats_unchanged += 1
            continue

        dst_still = STILL_DST_DIR / f"{slug}.webp"
        if not refresh and dst_anim.is_file() and dst_anim.stat().st_mtime >= src_anim.stat().st_mtime:
            src_b = src_anim.stat().st_size
            dst_b = dst_anim.stat().st_size
            n_frames, durs_ms, _ = webpmux_info(dst_anim)
            dur_ms = sum(durs_ms)
        else:
            src_b, dst_b, n_frames, dur_ms = reencode_animated_webp(src_anim, dst_anim)
        static_src = resolve_matching_static(info, default_anim_rel, slug)
        if not refresh and dst_still.is_file() and dst_still.stat().st_mtime >= static_src.stat().st_mtime:
            still_b = dst_still.stat().st_size
        else:
            still_b = export_clean_still(static_src, dst_still)

        static_rel = static_src.relative_to(DRP_DIR).as_posix()
        file_meta = next((f for f in (info.get("files") or []) if f.get("file") == static_rel), None) or {}
        still_manifest_species[slug] = {
            "slug": slug,
            "credit": file_meta.get("credit") or info.get("credit") or "Dr. Rose Pipistrelle",
            "original_source": file_meta.get("original_source") if "original_source" in file_meta else info.get("original_source"),
            "original_artist": file_meta.get("original_artist") if "original_artist" in file_meta else info.get("original_artist"),
            "original_url": file_meta.get("original_url") if "original_url" in file_meta else info.get("original_url"),
            "source_plate": static_rel,
        }

        sci = str(info.get("sci") or "")
        arec = audio_by_sci.get(sci.strip().lower()) or audio_by_slug.get(slug)
        audio_b = 0
        clip_label = "-"
        if arec:
            w = arec["winner"]
            src_m4a = AUDIO_V2_DIR / w["processed_path"]
            if src_m4a.is_file():
                dst_m4a = SLOT1_DST_DIR / f"{slug}.m4a"
                shutil.copy2(src_m4a, dst_m4a)
                audio_b = dst_m4a.stat().st_size
                xc_id = str(w.get("xc_id") or "")
                clip_label = f"XC{xc_id} ({w.get('processed_duration_sec') or w.get('duration_sec')}s)"
                processed_dur = w.get("processed_duration_sec") or w.get("duration_sec")
                slot1_manifest_species[slug] = {
                    "slug": slug,
                    "sci": sci,
                    "common": str(info.get("common") or sci),
                    "asset": f"assets/audio/slot1/{slug}.m4a",
                    "url": f"asset:assets/audio/slot1/{slug}.m4a",
                    "xc_id": xc_id,
                    "page_url": w.get("page_url") or (f"https://xeno-canto.org/{xc_id}" if xc_id else None),
                    "source_url": w.get("url"),
                    "label": w.get("label") or "Song",
                    "source": w.get("source") or "Xeno-canto",
                    "recordist": w.get("recordist") or "",
                    "location": w.get("location") or "",
                    "license": w.get("license") or "",
                    "duration_sec": processed_dur,
                    "start_sec": 0.0,
                    "end_sec": processed_dur,
                    "raw_start_sec": w.get("start_sec"),
                    "raw_end_sec": w.get("end_sec"),
                    "qa_score": int(round(float(w.get("qa_score") or 100))),
                    "bytes": audio_b,
                }

        rows.append((slug, default_anim_rel, src_b, dst_b, n_frames, dur_ms, still_b, f"{audio_b:,} B {clip_label}"))

    slot1_manifest = {
        "version": 1,
        "species_count": len(slot1_manifest_species),
        "species": slot1_manifest_species,
    }
    (SLOT1_DST_DIR / "manifest.json").write_text(
        json.dumps(slot1_manifest, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )

    still_manifest = {
        "version": 1,
        "species_count": len(still_manifest_species),
        "species": still_manifest_species,
    }
    (STILL_DST_DIR / "manifest.json").write_text(
        json.dumps(still_manifest, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )

    print(f"Bats synced: {bats_synced}, unchanged: {bats_unchanged}")
    print(f"{'Slug':<16} {'Source':<32} {'Src':>9} {'Bundled':>9} {'Ratio':>6} {'Fr/ms':>11} {'Still':>8} {'Slot 1 Audio'}")
    print("-" * 116)
    tot_src = tot_dst = tot_still = 0
    for slug, src_rel, src_b, dst_b, nf, dms, still_b, aud_str in rows:
        tot_src += src_b
        tot_dst += dst_b
        tot_still += still_b
        pct = 100.0 * dst_b / max(1, src_b)
        print(
            f"{slug:<16} {src_rel:<32} "
            f"{src_b/1024:>7.0f}KB {dst_b/1024:>7.0f}KB {pct:>5.1f}% "
            f"{nf:>3}f/{dms:>5}ms {still_b/1024:>6.0f}KB {aud_str}"
        )
    print("-" * 116)
    print(
        f"Total birds ({len(rows)}): anim {tot_src/1048576:.2f} MB -> {tot_dst/1048576:.2f} MB "
        f"+ stills {tot_still/1024:.0f} KB + Slot 1 clips {len(slot1_manifest_species)}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
