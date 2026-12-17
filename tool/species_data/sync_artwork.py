#!/usr/bin/env python3
"""Sync all species artwork collections into `data/raw/artwork/`.

Combines upstream Fugleramme bird cut-outs (`fugleramme/`), our original bat
and cleaned bird illustrations & animations (`Dr_Rose_Pipistrelle/artwork/`),
and a drop-in folder for future custom artwork (`custom/`) in one idempotent
raw archive alongside unified provenance manifests.

Stdlib only (no third-party packages required). Run from the repo root:
    python3 tool/species_data/sync_artwork.py
    python3 tool/species_data/sync_artwork.py --local-only
    python3 tool/species_data/sync_artwork.py --http --workers 12
"""

from __future__ import annotations

import argparse
from collections.abc import Callable
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import urllib.error
import urllib.request
from typing import Any

USER_AGENT = "BirdsongApp/1.0 (https://github.com/dopeytree/birdsongs.ai)"
FUG_REPO_URL = "https://github.com/arnegiacomo/fugleramme.git"
FUG_RAW_BASE = "https://raw.githubusercontent.com/arnegiacomo/fugleramme/main/assets"
BAT_FILE_RE = re.compile(r"^(.+)_\(([a-z]+)_([a-z]+)\)(?:-(\d+))?\.png$")
IMAGE_EXTS = {".webp", ".png", ".jpg", ".jpeg"}

CUSTOM_README = """# Custom Species Artwork (`data/raw/artwork/custom/`)

Drop-in directory for future custom or non-Fugleramme species plates and animations.

- **Naming convention:** Name files `<genus>-<species>.webp` or `<genus>-<species>.png` (lowercase Latin slug, e.g. `erithacus-rubecula.webp`). Multi-variant plates may use `<genus>-<species>-2.png`.
- **Optional ledger:** Keep an optional `manifest.json` alongside images for artist credit, licence, and source URL metadata.
- **Re-syncing:** Run `python3 tool/species_data/sync_artwork.py --local-only` to refresh `data/raw/artwork/manifest.json` after adding files here.
"""

DRP_ATTRIBUTION = """# Dr. Rose Pipistrelle — Cleaned Plates & Animations

Original bat cut-outs, cleaned Fugleramme bird cut-outs, and transparent animated WebP loops for `birdsongs.ai`.

- **Folder structure** (mirrors `fugleramme/artwork/`):
  - `plates/birds/` — cleaned `1x` static bird plates (`<genus>-<species>(-N).webp`)
  - `plates/bats/` — `1x` bat cut-outs (`<genus>-<species>(-N).png`, standardised from `assets/plates/bats/`)
  - `plates/perches/` — placeholder directory for future perch cut-outs
  - `animated/birds/` — transparent animated bird WebPs (`<genus>-<species>(-N)(-tag).webp`)
  - `animated/bats/` — transparent animated bat WebPs (`<genus>-<species>(-N).webp`)
"""


def _taxon_folder(taxon: str) -> str:
    low = (taxon or "").strip().lower()
    if low in ("bat", "bats"):
        return "bats"
    if low in ("bird", "birds"):
        return "birds"
    cleaned = re.sub(r"[^a-z0-9_-]+", "_", low).strip("_")
    return cleaned or "birds"


FUGLERAMME_ARTISTS: dict[str, str] = {
    "arnoul": "Gustave Arnoul",
    "audubon": "John James Audubon",
    "baird": "Spencer Fullerton Baird",
    "barbiers": "Pieter Barbiers",
    "bonaparte": "Charles Lucien Bonaparte",
    "bree": "Charles Robert Bree",
    "brehm": "Alfred Brehm",
    "brodtmann": "Karl Joseph Brodtmann",
    "cassin": "John Cassin",
    "catesby": "Mark Catesby",
    "collins": "Charles Collins",
    "curtis": "John Curtis",
    "dawson": "William Leon Dawson",
    "dekay": "James Ellsworth De Kay",
    "descourtilz": "Jean Théodore Descourtilz",
    "desmurs": "Marc Athanase Parfait Œillet Des Murs",
    "dorbigny": "Charles Henry Dessalines D'Orbigny",
    "dresser": "H. E. Dresser",
    "edwards": "George Edwards",
    "elliot": "Daniel Giraud Elliot",
    "emory": "William Hemsley Emory",
    "finchdavies": "Claude Gibney Finch-Davies",
    "frohawk": "Frederick William Frohawk",
    "fuertes": "Louis Agassiz Fuertes",
    "gordon": "Seton Gordon",
    "gosse": "Philip Henry Gosse",
    "gould": "John Gould",
    "gray": "George Robert Gray",
    "greene": "W. T. Greene",
    "gronvold": "Henrik Grönvold",
    "gwillim": "Elizabeth Gwillim",
    "hahn": "Carl Wilhelm Hahn",
    "hardwicke": "Thomas Hardwicke",
    "hines": "Theodore Hines",
    "holmes": "E. Holmes",
    "horsfall": "Robert Bruce Horsfall",
    "horsfield": "Thomas Horsfield",
    "jardine": "William Jardine",
    "jerdon": "Thomas Caverhill Jerdon",
    "jlridgway": "John Livzey Ridgway",
    "keulemans": "J. G. Keulemans",
    "knip": "Pauline Knip",
    "koehler": "Fr. Eugen Köhler",
    "latham": "John Latham",
    "lawrence": "George Newbold Lawrence",
    "lear": "Edward Lear",
    "legge": "William Vincent Legge",
    "lesson": "René Primevère Lesson",
    "levaillant": "François Levaillant",
    "lilford": "Lord Lilford",
    "madarasz": "Gyula Madarász",
    "malherbe": "Alfred Malherbe",
    "martinet": "François-Nicolas Martinet",
    "mershon": "W. B. Mershon",
    "michaux": "André Michaux",
    "morris": "Beverley R. Morris",
    "naumann": "Johann Friedrich Naumann",
    "npm": "National Portrait Museum",
    "nuttall": "Thomas Nuttall",
    "palmstruch": "Johan Wilhelm Palmstruch",
    "prang": "Louis Prang",
    "pretre": "Jean-Gabriel Prêtre",
    "prevost": "Florent Prévost",
    "prr": "P. R. R. Survey",
    "reed": "Chester A. Reed",
    "reichenbach": "Ludwig Reichenbach",
    "ridgway": "Robert Ridgway",
    "ruppell": "Eduard Rüppell",
    "sagra": "Ramón De La Sagra",
    "sclater": "Philip Lutley Sclater",
    "sharpe": "Richard Bowdler Sharpe",
    "siebold": "Philipp Franz Von Siebold",
    "smit": "Joseph Smit",
    "smith": "Andrew Smith",
    "swainson": "William Swainson",
    "sydneybirdpainter": "Sydney Bird Painter",
    "temminck": "Coenraad Jacob Temminck",
    "vieillot": "Louis Pierre Vieillot",
    "vonwright": "The Von Wright Brothers",
    "werner": "Jacques Christophe Werner",
    "whitaker": "Joseph I. S. Whitaker",
    "wilson": "Alexander Wilson",
    "wolf": "Joseph Wolf",
}


def title_case_credit(text: str) -> str:
    raw = str(text or "").strip()
    if not raw:
        return ""
    return re.sub(
        r"(^|[\s\-/'])([a-z\u00e0-\u024f])",
        lambda m: m.group(1) + m.group(2).upper(),
        raw,
    )


def artist_name_for_source(source_key: str | None) -> str:
    key = str(source_key or "").strip().lower()
    if not key:
        return ""
    mapped = FUGLERAMME_ARTISTS.get(key)
    if mapped:
        return mapped
    return title_case_credit(key)


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        while chunk := fh.read(1 << 16):
            h.update(chunk)
    return h.hexdigest()


def atomic_write_bytes(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f".{path.name}.part.{os.getpid()}")
    tmp.write_bytes(data)
    os.replace(tmp, path)


def atomic_write_json(path: Path, obj: Any) -> None:
    atomic_write_bytes(path, (json.dumps(obj, indent=2, ensure_ascii=False) + "\n").encode("utf-8"))


def _copy_if_changed(src: Path, dst: Path, *, refresh: bool, compare_mtime: bool = False) -> bool:
    dst.parent.mkdir(parents=True, exist_ok=True)
    if not refresh and dst.exists():
        s_stat, d_stat = src.stat(), dst.stat()
        if s_stat.st_size == d_stat.st_size:
            if not compare_mtime or int(s_stat.st_mtime) == int(d_stat.st_mtime):
                return False
    tmp = dst.with_name(f".{dst.name}.part.{os.getpid()}")
    shutil.copy2(src, tmp)
    os.replace(tmp, dst)
    return True


def _mirror_tree(src_root: Path, dst_root: Path, *, refresh: bool, compare_mtime: bool = False) -> tuple[int, int]:
    """Incrementally mirror `src_root` -> `dst_root`, pruning stale files."""
    expected: set[Path] = set()
    copied = 0
    for src in sorted(src_root.rglob("*")):
        if not src.is_file():
            continue
        rel = src.relative_to(src_root)
        expected.add(rel)
        if _copy_if_changed(src, dst_root / rel, refresh=refresh, compare_mtime=compare_mtime):
            copied += 1

    removed = 0
    if dst_root.exists():
        for dst in sorted(dst_root.rglob("*"), reverse=True):
            if dst.is_file():
                if dst.relative_to(dst_root) not in expected:
                    dst.unlink()
                    removed += 1
            elif dst.is_dir():
                try:
                    dst.rmdir()
                except OSError:
                    pass
    return copied, removed


def _sync_flat_files(
    src_files: list[Path],
    dst_dir: Path,
    *,
    refresh: bool,
    prune_predicate: Callable[[Path], bool] | None = None,
) -> tuple[int, int]:
    """Sync a flat list of files into `dst_dir`, optionally pruning matching stale files."""
    dst_dir.mkdir(parents=True, exist_ok=True)
    expected: set[str] = set()
    copied = 0
    for src in src_files:
        expected.add(src.name)
        if _copy_if_changed(src, dst_dir / src.name, refresh=refresh):
            copied += 1
    removed = 0
    for existing in list(dst_dir.iterdir()):
        if existing.is_file() and existing.name not in expected:
            if prune_predicate is None or prune_predicate(existing):
                existing.unlink()
                removed += 1
    return copied, removed


def _http_bytes(url: str, *, timeout: int = 30) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return resp.read()


def _download_one(url: str, dst: Path, *, refresh: bool) -> tuple[str, int]:
    if not refresh and dst.exists() and dst.stat().st_size > 0:
        return "cached", dst.stat().st_size
    data = _http_bytes(url)
    atomic_write_bytes(dst, data)
    return "downloaded", len(data)


def _sync_fugleramme_git(git_dir: Path, dst_dir: Path, *, refresh: bool) -> dict[str, Any]:
    if not (git_dir / ".git").exists():
        if git_dir.exists():
            shutil.rmtree(git_dir)
        subprocess.run(
            ["git", "clone", "--depth", "1", "--filter=blob:none", "--sparse", FUG_REPO_URL, str(git_dir)],
            check=True,
        )
        subprocess.run(["git", "-C", str(git_dir), "sparse-checkout", "set", "assets"], check=True)
    else:
        subprocess.run(["git", "-C", str(git_dir), "fetch", "--depth", "1", "origin", "main"], check=True)
        subprocess.run(["git", "-C", str(git_dir), "reset", "--hard", "origin/main"], check=True)

    commit = subprocess.check_output(["git", "-C", str(git_dir), "rev-parse", "HEAD"], text=True).strip()
    assets_src = git_dir / "assets"
    if not assets_src.is_dir():
        raise RuntimeError(f"Expected sparse assets/ directory in {git_dir}")

    copied, removed = _mirror_tree(assets_src, dst_dir, refresh=refresh, compare_mtime=True)
    return {
        "method": "git_sparse",
        "commit": commit,
        "copied": copied,
        "removed": removed,
    }


def _sync_fugleramme_http(dst_dir: Path, *, workers: int, refresh: bool) -> dict[str, Any]:
    manifest_dst = dst_dir / "artwork" / "classic" / "manifest.json"
    aliases_dst = dst_dir / "birdnet_aliases.json"
    manifest_bytes = _http_bytes(f"{FUG_RAW_BASE}/artwork/classic/manifest.json")
    atomic_write_bytes(manifest_dst, manifest_bytes)
    aliases_bytes = _http_bytes(f"{FUG_RAW_BASE}/birdnet_aliases.json")
    atomic_write_bytes(aliases_dst, aliases_bytes)

    classic_manifest = json.loads(manifest_bytes.decode("utf-8"))
    tasks = [
        (f"{FUG_RAW_BASE}/artwork/classic/{key}", dst_dir / "artwork" / "classic" / key)
        for key in sorted(classic_manifest)
    ]
    downloaded = 0
    errors: list[str] = []
    with ThreadPoolExecutor(max_workers=max(1, workers)) as pool:
        futs = {pool.submit(_download_one, url, path, refresh=refresh): key for (url, path), key in zip(tasks, sorted(classic_manifest))}
        for fut in as_completed(futs):
            key = futs[fut]
            try:
                status, _ = fut.result()
                if status == "downloaded":
                    downloaded += 1
            except (urllib.error.URLError, OSError) as exc:
                errors.append(f"{key}: {exc}")
    if errors:
        raise RuntimeError(f"HTTP download had {len(errors)} errors (first: {errors[0]})")

    return {
        "method": "http_raw",
        "commit": "",
        "copied": downloaded + 2,
        "removed": 0,
    }


def _summarize_fugleramme(dst_dir: Path, raw_dir: Path, sync_meta: dict[str, Any]) -> dict[str, Any]:
    manifest_src = dst_dir / "artwork" / "classic" / "manifest.json"
    aliases_src = dst_dir / "birdnet_aliases.json"

    # Keep data/raw/labels/ synced with the upstream manifests used by build_species_data.py
    if manifest_src.exists():
        _copy_if_changed(manifest_src, raw_dir / "labels" / "fugleramme_manifest.json", refresh=False)
    if aliases_src.exists():
        _copy_if_changed(aliases_src, raw_dir / "labels" / "fugleramme_aliases.json", refresh=False)

    classic = json.loads(manifest_src.read_text(encoding="utf-8")) if manifest_src.exists() else {}
    birds_dir = dst_dir / "artwork" / "classic" / "birds"
    perches_dir = dst_dir / "artwork" / "classic" / "perches"
    bird_files = sorted(birds_dir.glob("*.webp")) if birds_dir.exists() else []
    perch_files = sorted(perches_dir.glob("*.webp")) if perches_dir.exists() else []

    species_re = re.compile(r"^([a-z0-9-]+?)(?:-\d+)?\.webp$")
    bird_species = {m.group(1) for p in bird_files if (m := species_re.match(p.name))}

    all_files = [p for p in dst_dir.rglob("*") if p.is_file()]
    total_bytes = sum(p.stat().st_size for p in all_files)

    return {
        **sync_meta,
        "path": "artwork/fugleramme",
        "manifest_entries": len(classic),
        "file_count": len(all_files),
        "bird_files": len(bird_files),
        "bird_species": len(bird_species),
        "perch_files": len(perch_files),
        "bytes": total_bytes,
    }


def sync_fugleramme(
    artwork_dir: Path,
    raw_dir: Path,
    *,
    local_only: bool = False,
    use_http: bool = False,
    workers: int = 12,
    refresh: bool = False,
) -> dict[str, Any]:
    dst_dir = artwork_dir / "fugleramme"
    git_dir = artwork_dir / ".fugleramme_git"

    if local_only:
        commit = ""
        if (git_dir / ".git").exists():
            try:
                commit = subprocess.check_output(["git", "-C", str(git_dir), "rev-parse", "HEAD"], text=True).strip()
            except Exception:
                commit = ""
        return _summarize_fugleramme(
            dst_dir,
            raw_dir,
            {"method": "local_only", "commit": commit, "copied": 0, "removed": 0},
        )

    if use_http:
        meta = _sync_fugleramme_http(dst_dir, workers=workers, refresh=refresh)
        return _summarize_fugleramme(dst_dir, raw_dir, meta)

    try:
        meta = _sync_fugleramme_git(git_dir, dst_dir, refresh=refresh)
    except Exception as exc:
        print(f"[fugleramme] git sparse pull failed ({exc}); falling back to raw HTTP...", flush=True)
        meta = _sync_fugleramme_http(dst_dir, workers=workers, refresh=refresh)
    return _summarize_fugleramme(dst_dir, raw_dir, meta)


def _load_species_meta(bat_root: Path) -> dict[str, dict[str, Any]]:
    meta_path = bat_root / "species_meta.json"
    if not meta_path.exists():
        return {}
    try:
        data = json.loads(meta_path.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def publish_species_art(
    raw_dir: Path | str,
    slug: str,
    *,
    static_path_or_bytes: Path | str | bytes | bytearray | None = None,
    anim_path: Path | str | bytes | bytearray | None = None,
    common: str,
    sci: str,
    taxon: str = "bird",
    notes: str = "",
    static_ext: str = ".webp",
    variant: int | None = None,
    anim_tag: str | None = None,
    anim_label: str | None = None,
    make_default: bool = False,
    cutout_method: str | None = None,
    resync: bool = True,
) -> dict[str, Any] | None:
    """Publish cleaned static (`plates/<taxon>/`) and animated (`animated/<taxon>/`) art into `Dr_Rose_Pipistrelle/artwork/`.

    Supports both primary plates (`variant=None`), numbered variant plates (`variant=2, 3, ...`),
    tagged alternative animations (`anim_tag="sideprofile"` -> `<slug>-<v>-<tag>.webp`),
    human-readable animation labels (`anim_label`), and promoting a variant as the species
    `default_animation` (`make_default=True`), updating `Dr_Rose_Pipistrelle/artwork/species_meta.json`
    and refreshing manifests (`sync_all(..., local_only=True)` when `resync=True`).
    """
    if anim_tag is not None and not re.fullmatch(r"[a-z0-9][a-z0-9_]*", anim_tag):
        raise ValueError(f"Invalid anim_tag {anim_tag!r}; expected ^[a-z0-9][a-z0-9_]*$")

    raw_path = Path(raw_dir).resolve()
    repo_root = Path(__file__).resolve().parents[2]
    drp_art = raw_path / "artwork" / "Dr_Rose_Pipistrelle" / "artwork"
    tdir = _taxon_folder(taxon)
    plates_dst = drp_art / "plates" / tdir
    anim_dst = drp_art / "animated" / tdir
    plates_dst.mkdir(parents=True, exist_ok=True)
    anim_dst.mkdir(parents=True, exist_ok=True)

    out_stem = f"{slug}-{int(variant)}" if variant is not None and int(variant) >= 2 else slug
    anim_stem = f"{out_stem}-{anim_tag}" if anim_tag else out_stem

    static_rel: str | None = None
    if static_path_or_bytes is not None:
        if isinstance(static_path_or_bytes, (bytes, bytearray)):
            ext = static_ext if static_ext.startswith(".") else f".{static_ext}"
            dst_static = plates_dst / f"{out_stem}{ext.lower()}"
            atomic_write_bytes(dst_static, bytes(static_path_or_bytes))
        else:
            src_static = Path(static_path_or_bytes)
            ext = (src_static.suffix or static_ext).lower()
            dst_static = plates_dst / f"{out_stem}{ext}"
            if src_static.resolve() != dst_static.resolve():
                atomic_write_bytes(dst_static, src_static.read_bytes())
        static_rel = f"plates/{tdir}/{dst_static.name}"

    anim_rel: str | None = None
    anim_filename: str | None = None
    if anim_path is not None:
        dst_anim = anim_dst / f"{anim_stem}.webp"
        if isinstance(anim_path, (bytes, bytearray)):
            atomic_write_bytes(dst_anim, bytes(anim_path))
        else:
            src_anim = Path(anim_path)
            if src_anim.resolve() != dst_anim.resolve():
                atomic_write_bytes(dst_anim, src_anim.read_bytes())
        anim_rel = f"animated/{tdir}/{dst_anim.name}"
        anim_filename = dst_anim.name

    meta_map = _load_species_meta(drp_art)
    entry: dict[str, Any] = dict(meta_map.get(slug, {}))
    entry["common"] = common
    entry["sci"] = sci
    entry["taxon"] = taxon
    entry["updated_at"] = utc_now()
    if anim_label and anim_filename:
        labels_map = dict(entry.get("anim_labels") or {})
        labels_map[anim_filename] = anim_label
        entry["anim_labels"] = labels_map
    if make_default:
        entry["default_animation"] = anim_filename or f"{anim_stem}.webp"
    if variant is not None and int(variant) >= 2:
        vmap = dict(entry.get("variants_meta") or {})
        vkey = f"{int(variant)}:{anim_tag}" if anim_tag else str(int(variant))
        ventry = dict(vmap.get(vkey) or {})
        ventry.update({
            "variant": int(variant),
            "notes": notes,
            "updated_at": entry["updated_at"],
        })
        if anim_tag:
            ventry["tag"] = anim_tag
        if anim_label:
            ventry["label"] = anim_label
        if static_rel is not None:
            ventry["static_file"] = static_rel
        if anim_rel is not None:
            ventry["anim_file"] = anim_rel
        if cutout_method:
            ventry["cutout_method"] = cutout_method
        vmap[vkey] = ventry
        entry["variants_meta"] = vmap
    else:
        if notes:
            entry["notes"] = notes
        elif "notes" not in entry:
            entry["notes"] = ""
        if static_rel is not None:
            entry["static_file"] = static_rel
        if anim_rel is not None:
            entry["anim_file"] = anim_rel
        if cutout_method:
            entry["cutout_method"] = cutout_method
    meta_map[slug] = entry
    atomic_write_json(drp_art / "species_meta.json", meta_map)

    if resync:
        return sync_all(raw_path, repo_root, local_only=True)
    return None


def _plate_slug(path: Path) -> str:
    return re.sub(r"-\d+$", "", path.stem).lower()


def _taxon_from_folder(folder_name: str) -> str:
    low = folder_name.strip().lower()
    if low == "bats":
        return "bat"
    if low == "birds":
        return "bird"
    return low


def sync_dr_rose_pipistrelle(artwork_dir: Path, repo_root: Path, *, refresh: bool = False) -> dict[str, Any]:
    bats_src_dir = repo_root / "assets" / "plates" / "bats"
    anim_src_dir = repo_root / "assets" / "plates" / "animated"
    drp_art = artwork_dir / "Dr_Rose_Pipistrelle" / "artwork"
    plates_root = drp_art / "plates"
    anim_root = drp_art / "animated"
    plates_birds_dst = plates_root / "birds"
    plates_bats_dst = plates_root / "bats"
    plates_perches_dst = plates_root / "perches"
    anim_birds_dst = anim_root / "birds"
    anim_bats_dst = anim_root / "bats"
    for d in (plates_birds_dst, plates_bats_dst, plates_perches_dst, anim_birds_dst, anim_bats_dst):
        d.mkdir(parents=True, exist_ok=True)
    attr_path = drp_art / "ATTRIBUTION.md"
    if not attr_path.exists():
        attr_path.write_text(DRP_ATTRIBUTION, encoding="utf-8")
    species_meta = _load_species_meta(drp_art)

    plate_srcs = sorted(p for p in bats_src_dir.glob("*.png") if BAT_FILE_RE.match(p.name))
    expected_bat_names: set[str] = set()
    plates_copied = 0
    by_slug: dict[str, dict[str, Any]] = {}
    for src in plate_srcs:
        m = BAT_FILE_RE.match(src.name)
        assert m is not None
        raw_common, genus, species, variant = m.groups()
        slug = f"{genus}-{species}".lower()
        dst_name = f"{slug}-{variant}.png" if variant else f"{slug}.png"
        dst_path = plates_bats_dst / dst_name
        expected_bat_names.add(dst_name)
        if _copy_if_changed(src, dst_path, refresh=refresh):
            plates_copied += 1
        sci = f"{genus.capitalize()} {species.lower()}"
        common = raw_common.replace("_", " ").title()
        rec = by_slug.setdefault(slug, {"taxon": "bat", "common": common, "sci": sci, "plates": []})
        rec["plates"].append((dst_path, f"plates/bats/{dst_name}"))

    plates_removed = 0
    for existing in list(plates_bats_dst.iterdir()):
        if existing.is_file() and existing.suffix.lower() in IMAGE_EXTS and existing.name not in expected_bat_names:
            existing.unlink()
            plates_removed += 1

    # Seed missing bat animated WebPs from bundled assets/plates/animated/ without overwriting
    # newer or already-published WebPs in Dr_Rose_Pipistrelle/artwork/animated/bats/.
    anim_copied = 0
    for slug in sorted(by_slug):
        cand = anim_src_dir / f"{slug}.webp"
        dst_anim = anim_bats_dst / f"{slug}.webp"
        if cand.exists() and (not dst_anim.exists() or (refresh and slug not in species_meta)):
            if _copy_if_changed(cand, dst_anim, refresh=refresh):
                anim_copied += 1

    # Scan all taxon folders under plates/ (excluding perches/) for cleaned/published plates
    # (e.g. birds written via publish_species_art).
    for tdir_path in sorted(p for p in plates_root.iterdir() if p.is_dir() and p.name != "perches"):
        folder_name = tdir_path.name
        inferred_taxon = _taxon_from_folder(folder_name)
        for plate_file in sorted(tdir_path.iterdir()):
            if not plate_file.is_file() or plate_file.suffix.lower() not in IMAGE_EXTS:
                continue
            if folder_name == "bats" and plate_file.name in expected_bat_names:
                continue
            slug = _plate_slug(plate_file)
            meta = species_meta.get(slug, {})
            parts = slug.split("-", 1)
            default_sci = f"{parts[0].capitalize()} {parts[1]}" if len(parts) == 2 else slug.replace("-", " ").capitalize()
            rec = by_slug.setdefault(
                slug,
                {
                    "taxon": str(meta.get("taxon", inferred_taxon)),
                    "common": str(meta.get("common", default_sci)),
                    "sci": str(meta.get("sci", default_sci)),
                    "plates": [],
                },
            )
            rel_plate = f"plates/{folder_name}/{plate_file.name}"
            if all(existing_rel != rel_plate for _, existing_rel in rec["plates"]):
                rec["plates"].append((plate_file, rel_plate))

    # Ensure any species only in species_meta or animated/ still appears if static exists later.
    for slug, meta in species_meta.items():
        if slug not in by_slug:
            parts = slug.split("-", 1)
            default_sci = f"{parts[0].capitalize()} {parts[1]}" if len(parts) == 2 else slug.replace("-", " ").capitalize()
            by_slug[slug] = {
                "taxon": str(meta.get("taxon", "bird")),
                "common": str(meta.get("common", default_sci)),
                "sci": str(meta.get("sci", default_sci)),
                "plates": [],
            }

    species_entries: dict[str, Any] = {}
    taxon_counts: dict[str, int] = {}
    total_bytes = 0
    total_plate_files = 0
    total_anim_files = 0

    fug_manifest_path = artwork_dir / "fugleramme" / "artwork" / "classic" / "manifest.json"
    fug_manifest: dict[str, Any] = {}
    if fug_manifest_path.is_file():
        try:
            loaded_fug = json.loads(fug_manifest_path.read_text(encoding="utf-8"))
            if isinstance(loaded_fug, dict):
                fug_manifest = loaded_fug
        except Exception:
            fug_manifest = {}

    for slug in sorted(by_slug):
        rec = by_slug[slug]
        meta = species_meta.get(slug, {})
        taxon = str(meta.get("taxon", rec["taxon"]))
        common = str(meta.get("common", rec["common"]))
        sci = str(meta.get("sci", rec["sci"]))
        tdir = _taxon_folder(taxon)
        anim_dst = anim_root / tdir
        taxon_counts[taxon] = taxon_counts.get(taxon, 0) + 1

        variants_meta = meta.get("variants_meta") if isinstance(meta.get("variants_meta"), dict) else {}
        plate_pairs = sorted(rec["plates"], key=lambda pair: (len(pair[0].name), pair[0].name))
        plate_files = []
        for dst_p, rel_plate in plate_pairs:
            sz = dst_p.stat().st_size
            total_bytes += sz
            total_plate_files += 1

            vm_match = re.match(rf"^{re.escape(slug)}-(\d+)$", dst_p.stem)
            v_override: dict[str, Any] = {}
            if vm_match:
                v_override = variants_meta.get(vm_match.group(1)) or {}
                if not isinstance(v_override, dict):
                    v_override = {}

            fmeta: dict[str, Any] = {}
            if tdir == "birds":
                cand_key = f"birds/{dst_p.name}"
                raw_fm = fug_manifest.get(cand_key) or fug_manifest.get(f"birds/{dst_p.stem}.webp")
                if isinstance(raw_fm, dict):
                    fmeta = raw_fm

            orig_source = str(v_override.get("original_source") or meta.get("original_source") or fmeta.get("source") or "").strip() or None
            raw_artist = v_override.get("original_artist") or (None if vm_match else meta.get("original_artist"))
            orig_artist = title_case_credit(str(raw_artist)) if raw_artist else (artist_name_for_source(orig_source) if orig_source else None)
            orig_url = str(v_override.get("original_url") or ("" if vm_match else (meta.get("original_url") or "")) or fmeta.get("url") or "").strip() or None

            if orig_source or orig_artist:
                if orig_artist:
                    plate_credit = f"Dr. Rose Pipistrelle → Fugleramme → {orig_artist}"
                else:
                    plate_credit = "Dr. Rose Pipistrelle → Fugleramme"
            else:
                plate_credit = "Dr. Rose Pipistrelle"

            plate_entry: dict[str, Any] = {
                "file": rel_plate,
                "bytes": sz,
                "sha256": sha256_file(dst_p),
                "credit": plate_credit,
            }
            if orig_source:
                plate_entry["original_source"] = orig_source
            if orig_artist:
                plate_entry["original_artist"] = orig_artist
            if orig_url:
                plate_entry["original_url"] = orig_url
            plate_files.append(plate_entry)

        default_anim_name = str(meta.get("default_animation") or "").strip() or None
        anim_labels = meta.get("anim_labels") if isinstance(meta.get("anim_labels"), dict) else {}

        anim_file_entry: dict[str, Any] | None = None
        dst_anim = anim_dst / f"{slug}.webp"
        if dst_anim.exists():
            asz = dst_anim.stat().st_size
            total_bytes += asz
            total_anim_files += 1
            anim_rel_path = f"animated/{tdir}/{dst_anim.name}"
            is_prim_def = default_anim_name in (
                None,
                "primary",
                dst_anim.name,
                f"animated/{dst_anim.name}",
                anim_rel_path,
            )
            anim_file_entry = {
                "file": anim_rel_path,
                "bytes": asz,
                "sha256": sha256_file(dst_anim),
                "label": anim_labels.get(dst_anim.name) or "Primary",
                "default_animated": is_prim_def,
            }

        var_pat = re.compile(rf"^{re.escape(slug)}-(\d+)(?:-([a-z0-9][a-z0-9_]*))?\.webp$")
        anim_variants: list[dict[str, Any]] = []
        var_candidates: list[tuple[int, str, Path]] = []
        if anim_dst.is_dir():
            for vp in anim_dst.glob(f"{slug}-*.webp"):
                vm = var_pat.match(vp.name)
                if vm:
                    var_candidates.append((int(vm.group(1)), vm.group(2) or "", vp))
        default_animated_rel: str | None = anim_file_entry["file"] if (anim_file_entry and anim_file_entry["default_animated"]) else None
        for v_num, v_tag, vp in sorted(var_candidates, key=lambda item: (item[0], item[1])):
            vsz = vp.stat().st_size
            total_bytes += vsz
            total_anim_files += 1
            var_rel_path = f"animated/{tdir}/{vp.name}"
            is_def = default_anim_name in (vp.name, f"animated/{vp.name}", var_rel_path)
            if is_def:
                default_animated_rel = var_rel_path
            default_label = (
                f"Variant {v_num} · {v_tag.replace('_', ' ').title()}"
                if v_tag
                else f"Variant {v_num}"
            )
            av_entry: dict[str, Any] = {
                "variant": v_num,
                "file": var_rel_path,
                "bytes": vsz,
                "sha256": sha256_file(vp),
                "label": anim_labels.get(vp.name) or default_label,
                "default_animated": is_def,
            }
            if v_tag:
                av_entry["tag"] = v_tag
            anim_variants.append(av_entry)
        if default_animated_rel is None and anim_file_entry is not None:
            default_animated_rel = anim_file_entry["file"]
            anim_file_entry["default_animated"] = True
        elif default_animated_rel is None and anim_variants:
            default_animated_rel = anim_variants[0]["file"]
            anim_variants[0]["default_animated"] = True

        active_plate: dict[str, Any] | None = plate_files[0] if plate_files else None
        if default_animated_rel:
            def_stem = Path(default_animated_rel).stem
            def_m = re.match(rf"^{re.escape(slug)}-(\d+)(?:-[a-z0-9_]+)?$", def_stem)
            if def_m:
                target_stem = f"{slug}-{def_m.group(1)}"
                for pf in plate_files:
                    if Path(pf["file"]).stem == target_stem:
                        active_plate = pf
                        break

        species_credit = (active_plate or {}).get("credit") or "Dr. Rose Pipistrelle"
        entry: dict[str, Any] = {
            "taxon": taxon,
            "common": common,
            "sci": sci,
            "credit": species_credit,
            "original_source": (active_plate or {}).get("original_source"),
            "original_artist": (active_plate or {}).get("original_artist"),
            "original_url": (active_plate or {}).get("original_url"),
            "primary_plate": plate_pairs[0][1] if plate_pairs else None,
            "variants": [rel_plate for _, rel_plate in plate_pairs[1:]],
            "files": plate_files,
            "animated": anim_file_entry,
            "animated_variants": anim_variants,
            "default_animated": default_animated_rel,
        }
        if meta.get("notes"):
            entry["notes"] = str(meta["notes"])
        if meta.get("cutout_method"):
            entry["cutout_method"] = str(meta["cutout_method"])
        species_entries[slug] = entry

    bat_manifest = {
        "version": 1,
        "updated_at": utc_now(),
        "author": "Dr. Rose Pipistrelle",
        "credit": "Dr. Rose Pipistrelle. Cleaned static cut-outs and animations for birdsongs.ai.",
        "species_count": len(species_entries),
        "taxon_counts": taxon_counts,
        "plate_files": total_plate_files,
        "animated_files": total_anim_files,
        "bytes": total_bytes,
        "species": species_entries,
    }
    atomic_write_json(drp_art / "manifest.json", bat_manifest)

    return {
        "path": "artwork/Dr_Rose_Pipistrelle/artwork",
        "author": "Dr. Rose Pipistrelle",
        "species_count": len(species_entries),
        "taxon_counts": taxon_counts,
        "plate_files": total_plate_files,
        "animated_files": total_anim_files,
        "bytes": total_bytes,
        "copied": plates_copied + anim_copied,
        "removed": plates_removed,
    }


def sync_custom(artwork_dir: Path) -> dict[str, Any]:
    custom_dir = artwork_dir / "custom"
    custom_dir.mkdir(parents=True, exist_ok=True)
    readme_path = custom_dir / "README.md"
    if not readme_path.exists():
        readme_path.write_text(CUSTOM_README, encoding="utf-8")
    custom_files = sorted(
        p for p in custom_dir.rglob("*")
        if p.is_file() and p.suffix.lower() in IMAGE_EXTS
    )
    return {
        "path": "artwork/custom",
        "file_count": len(custom_files),
        "files": [p.relative_to(custom_dir).as_posix() for p in custom_files],
        "bytes": sum(p.stat().st_size for p in custom_files),
    }


def _update_raw_manifest(
    raw_dir: Path,
    fug_summary: dict[str, Any],
    bat_summary: dict[str, Any],
) -> None:
    mpath = raw_dir / "manifest.json"
    if mpath.exists():
        raw_manifest = json.loads(mpath.read_text(encoding="utf-8"))
        if not isinstance(raw_manifest, dict):
            raw_manifest = {"version": 1, "sources": {}}
    else:
        raw_manifest = {"version": 1, "sources": {}}
    raw_manifest.setdefault("version", 1)
    sources = raw_manifest.setdefault("sources", {})

    fug_manifest_path = raw_dir / "artwork" / "fugleramme" / "artwork" / "classic" / "manifest.json"
    fug_sha = sha256_file(fug_manifest_path) if fug_manifest_path.exists() else ""
    sources["fugleramme_artwork"] = {
        "url": FUG_REPO_URL,
        "path": "artwork/fugleramme/",
        "downloaded_at": utc_now(),
        "licence": "Public domain / Fugleramme MIT / CC BY-SA 4.0",
        "sha256": fug_sha,
        "commit": fug_summary.get("commit", ""),
        "bytes": fug_summary["bytes"],
        "status": "ok" if fug_summary["file_count"] > 0 else "empty",
        "notes": (
            f"{fug_summary['bird_files']} bird WebPs ({fug_summary['bird_species']} species) + "
            f"{fug_summary['perch_files']} perches synced via {fug_summary['method']}"
        ),
    }

    bat_manifest_path = raw_dir / "artwork" / "Dr_Rose_Pipistrelle" / "artwork" / "manifest.json"
    bat_sha = sha256_file(bat_manifest_path) if bat_manifest_path.exists() else ""
    sources["dr_rose_pipistrelle_bats"] = {
        "url": "local:assets/plates/bats/",
        "path": "artwork/Dr_Rose_Pipistrelle/artwork/",
        "downloaded_at": utc_now(),
        "licence": "Dr. Rose Pipistrelle (birdsongs.ai bundled original & cleaned artwork)",
        "sha256": bat_sha,
        "bytes": bat_summary["bytes"],
        "status": "ok" if bat_summary["plate_files"] > 0 else "empty",
        "notes": (
            f"{bat_summary['species_count']} species: {bat_summary['plate_files']} static plates + "
            f"{bat_summary['animated_files']} animated WebPs"
        ),
    }

    raw_manifest["updated_at"] = utc_now()
    atomic_write_json(mpath, raw_manifest)


def sync_all(
    raw_dir: Path,
    repo_root: Path,
    *,
    local_only: bool = False,
    use_http: bool = False,
    workers: int = 12,
    refresh: bool = False,
) -> dict[str, Any]:
    artwork_dir = raw_dir / "artwork"
    artwork_dir.mkdir(parents=True, exist_ok=True)

    fug_summary = sync_fugleramme(
        artwork_dir,
        raw_dir,
        local_only=local_only,
        use_http=use_http,
        workers=workers,
        refresh=refresh,
    )
    bat_summary = sync_dr_rose_pipistrelle(artwork_dir, repo_root, refresh=refresh)
    custom_summary = sync_custom(artwork_dir)

    unified = {
        "version": 1,
        "updated_at": utc_now(),
        "collections": {
            "fugleramme": fug_summary,
            "Dr_Rose_Pipistrelle": bat_summary,
            "custom": custom_summary,
        },
        "total_bytes": (
            fug_summary["bytes"]
            + bat_summary["bytes"]
            + custom_summary["bytes"]
        ),
    }
    atomic_write_json(artwork_dir / "manifest.json", unified)
    _update_raw_manifest(raw_dir, fug_summary, bat_summary)
    return unified


def main() -> int:
    parser = argparse.ArgumentParser(description="Sync Fugleramme, Dr_Rose_Pipistrelle, and custom artwork into data/raw/artwork/.")
    parser.add_argument("--raw-dir", default="data/raw", help="Raw archive root (default: data/raw)")
    parser.add_argument("--local-only", action="store_true", help="Skip upstream Fugleramme network pull")
    parser.add_argument("--http", action="store_true", help="Use parallel raw HTTPS download instead of git sparse-checkout")
    parser.add_argument("--workers", type=int, default=12, help="Worker threads for --http downloads (default: 12)")
    parser.add_argument("--refresh", action="store_true", help="Re-copy/re-download files even when sizes match")
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parents[2]
    raw_dir = Path(args.raw_dir)
    if not raw_dir.is_absolute():
        raw_dir = (repo_root / raw_dir).resolve()
    raw_dir.mkdir(parents=True, exist_ok=True)

    summary = sync_all(
        raw_dir,
        repo_root,
        local_only=args.local_only,
        use_http=args.http,
        workers=args.workers,
        refresh=args.refresh,
    )
    print(json.dumps(summary, indent=2, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
