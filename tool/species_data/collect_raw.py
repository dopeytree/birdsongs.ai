#!/usr/bin/env python3
"""Download and archive raw open-science species datasets locally in `data/raw/`.

Idempotent and resumable: untouched upstream archives are saved atomically alongside a
provenance ledger (`data/raw/manifest.json`), while GBIF Backbone and Wikidata SPARQL
enrichment queries append to resumable JSONL caches (`data/raw/enrichment/`).

Stdlib only (no third-party packages required). Run from the repo root:
    python3 tool/species_data/collect_raw.py --source bulk
    python3 tool/species_data/collect_raw.py --source gbif
    python3 tool/species_data/collect_raw.py --source wikidata
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import http.client
import io
import json
import os
import re
import ssl
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

USER_AGENT = "BirdsongApp/1.0 (https://github.com/dopeytree/birdsongs.ai)"
BNL_COMMIT = "02bd0150b66fbf07f6c91d99802975822dd4d9fc"

LABEL_SPECS: list[dict[str, str]] = [
    {
        "key": "labels_bnl_v3_10k",
        "path": "labels/bnl_v3_10k_labels.csv",
        "url": f"https://raw.githubusercontent.com/birdnet-team/birdnet-live-app/{BNL_COMMIT}/assets/models/BirdNET%2B_V3.0_Global_10K_FP16_BNL_Labels.csv",
        "licence": "Apache-2.0",
        "notes": "BirdNET+ V3.0 Global 10K shared labels",
    },
    {
        "key": "labels_plus_v3_uk",
        "path": "labels/birdnet_plus_v3.0_british-isles_labels.txt",
        "url": "https://huggingface.co/tphakala/BirdNET-Plus-V3.0/resolve/main/regional/british-isles/birdnet-plus-v3.0-british-isles-labels-b1.txt",
        "licence": "Apache-2.0",
        "notes": "BirdNET+ V3.0 British Isles labels",
    },
    {
        "key": "labels_plus_v3_global",
        "path": "labels/birdnet_plus_v3.0_labels.txt",
        "url": "https://huggingface.co/tphakala/BirdNET-Plus-V3.0/resolve/main/full/birdnet-plus-v3.0-labels-b1.txt",
        "licence": "Apache-2.0",
        "notes": "BirdNET+ V3.0 Full Global labels",
    },
    {
        "key": "labels_v3_preview_uk",
        "path": "labels/birdnet_v3.0_preview_british-isles_labels.txt",
        "url": "https://huggingface.co/tphakala/BirdNET-v3.0-Models/resolve/main/regional/british-isles/birdnet-v3.0-preview3.1-british-isles-labels-b1.txt",
        "licence": "CC BY-SA 4.0",
        "notes": "BirdNET V3.0 preview 3.1 British Isles labels",
    },
    {
        "key": "labels_perch_v2_uk",
        "path": "labels/perch_v2_british-isles_labels.txt",
        "url": "https://huggingface.co/tphakala/Perch-v2-Models/resolve/main/regional/british-isles/perch_v2_british-isles_labels.txt",
        "licence": "Apache-2.0",
        "notes": "Google Perch v2 British Isles labels",
    },
    {
        "key": "labels_perch_v2_global",
        "path": "labels/perch_v2_labels.txt",
        "url": "https://huggingface.co/tphakala/Perch-v2-Models/resolve/main/full/perch_v2_labels.txt",
        "licence": "Apache-2.0",
        "notes": "Google Perch v2 Global labels",
    },
    {
        "key": "labels_birdnet_v24",
        "path": "labels/birdnet_v2.4_labels.txt",
        "url": "https://huggingface.co/tphakala/BirdNET-v2.4/resolve/main/labels.txt",
        "licence": "CC BY-NC-SA 4.0",
        "notes": "BirdNET v2.4 Global labels",
    },
]

FUGLERAMME_SPECS: list[dict[str, str]] = [
    {
        "key": "fugleramme_manifest",
        "path": "labels/fugleramme_manifest.json",
        "url": "https://raw.githubusercontent.com/arnegiacomo/fugleramme/main/assets/artwork/classic/manifest.json",
        "licence": "Public domain / Fugleramme MIT",
        "notes": "Fugleramme classic illustration manifest",
    },
    {
        "key": "fugleramme_aliases",
        "path": "labels/fugleramme_aliases.json",
        "url": "https://raw.githubusercontent.com/arnegiacomo/fugleramme/main/assets/birdnet_aliases.json",
        "licence": "Fugleramme MIT",
        "notes": "Fugleramme BirdNET synonym map",
    },
]

BULK_SOURCES = [
    "labels",
    "fugleramme",
    "avonet",
    "eltontraits",
    "amphibio",
    "animaltraits",
    "amniote",
    "storchova",
    "dale",
]
ALL_CHOICES = [
    "all",
    "bulk",
    *BULK_SOURCES,
    "artwork",
    "gbif",
    "wikidata",
    "rspb",
    "wikipedia",
]

SCI_RE = re.compile(r"^([A-Z][a-z-]+)\s+([a-z][a-z-]+)(?:\s+[a-z][a-z-]+)?$")
NON_BIOLOGICAL_FIRST_WORDS = {"Human", "Noise", "Environmental", "Engine", "Power", "Vehicle", "Gunshot", "Fireworks"}
BAT_FILENAME_RE = re.compile(r"\(([a-z0-9]+_[a-z0-9-]+)\)")
WIKIDATA_SPARQL_URL = "https://query.wikidata.org/sparql"


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")


def clean_sci(raw: str) -> str | None:
    s = " ".join(raw.strip().split())
    m = SCI_RE.match(s)
    if not m:
        return None
    if m.group(1) in NON_BIOLOGICAL_FIRST_WORDS:
        return None
    return f"{m.group(1)} {m.group(2)}"


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def atomic_write_bytes(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f".{path.name}.tmp.{os.getpid()}")
    tmp.write_bytes(data)
    os.replace(tmp, path)


def atomic_write_json(path: Path, obj: Any) -> None:
    atomic_write_bytes(path, (json.dumps(obj, indent=2, ensure_ascii=False) + "\n").encode("utf-8"))


def load_manifest(raw_dir: Path) -> dict[str, Any]:
    mpath = raw_dir / "manifest.json"
    if mpath.exists():
        try:
            data = json.loads(mpath.read_text(encoding="utf-8"))
            if isinstance(data, dict):
                data.setdefault("version", 1)
                data.setdefault("sources", {})
                return data
        except Exception:
            pass
    return {"version": 1, "updated_at": utc_now(), "sources": {}}


def save_manifest(raw_dir: Path, manifest: dict[str, Any]) -> None:
    manifest["updated_at"] = utc_now()
    atomic_write_json(raw_dir / "manifest.json", manifest)


def record_manifest_entry(
    manifest: dict[str, Any],
    key: str,
    *,
    url: str,
    rel_path: str,
    licence: str,
    status: str,
    data: bytes | None = None,
    file_path: Path | None = None,
    notes: str = "",
) -> None:
    if data is not None:
        digest = sha256_bytes(data)
        size = len(data)
    elif file_path is not None and file_path.exists():
        raw = file_path.read_bytes()
        digest = sha256_bytes(raw)
        size = len(raw)
    else:
        digest = ""
        size = 0
    manifest["sources"][key] = {
        "url": url,
        "path": rel_path,
        "downloaded_at": utc_now(),
        "licence": licence,
        "sha256": digest,
        "bytes": size,
        "status": status,
        **({"notes": notes} if notes else {}),
    }


def http_get_bytes(url: str, *, timeout: int = 90, headers: dict[str, str] | None = None) -> bytes:
    req_headers = {"User-Agent": USER_AGENT}
    if headers:
        req_headers.update(headers)
    req = urllib.request.Request(url, headers=req_headers)
    ctx = ssl.create_default_context()
    with urllib.request.urlopen(req, timeout=timeout, context=ctx) as resp:
        return resp.read()


def http_post_form_bytes(
    url: str,
    form: dict[str, str],
    *,
    timeout: int = 45,
    headers: dict[str, str] | None = None,
) -> bytes:
    body = urllib.parse.urlencode(form).encode("utf-8")
    req_headers = {
        "User-Agent": USER_AGENT,
        "Content-Type": "application/x-www-form-urlencoded",
    }
    if headers:
        req_headers.update(headers)
    req = urllib.request.Request(url, data=body, headers=req_headers, method="POST")
    ctx = ssl.create_default_context()
    with urllib.request.urlopen(req, timeout=timeout, context=ctx) as resp:
        return resp.read()


def looks_like_html_block(data: bytes) -> bool:
    head = data[:512].lstrip().lower()
    return head.startswith(b"<!doctype html") or head.startswith(b"<html")


def download_simple_spec(
    raw_dir: Path,
    manifest: dict[str, Any],
    *,
    key: str,
    rel_path: str,
    urls: list[str],
    licence: str,
    notes: str = "",
    refresh: bool = False,
    timeout: int = 90,
    reject_html: bool = False,
) -> bool:
    target = raw_dir / rel_path
    if target.exists() and target.stat().st_size > 0 and not refresh:
        if key not in manifest["sources"]:
            record_manifest_entry(
                manifest,
                key,
                url=urls[0],
                rel_path=rel_path,
                licence=licence,
                status="cached",
                file_path=target,
                notes=notes,
            )
            save_manifest(raw_dir, manifest)
        print(f"[{key}] Cached: {rel_path} ({target.stat().st_size:,} B)", flush=True)
        return True

    for u in urls:
        try:
            print(f"[{key}] Downloading {u} ...", flush=True)
            data = http_get_bytes(u, timeout=timeout)
            if not data:
                raise ValueError("empty response body")
            if reject_html and looks_like_html_block(data):
                raise ValueError("received HTML page instead of dataset payload")
            atomic_write_bytes(target, data)
            record_manifest_entry(
                manifest,
                key,
                url=u,
                rel_path=rel_path,
                licence=licence,
                status="ok",
                data=data,
                notes=notes,
            )
            save_manifest(raw_dir, manifest)
            print(f"[{key}] Saved {rel_path} ({len(data):,} B)", flush=True)
            return True
        except Exception as exc:
            print(f"[{key}] Failed ({u}): {exc}", file=sys.stderr, flush=True)
    record_manifest_entry(
        manifest,
        key,
        url=urls[0],
        rel_path=rel_path,
        licence=licence,
        status="error",
        notes=f"{notes} (all URLs failed)".strip(),
    )
    save_manifest(raw_dir, manifest)
    return False


def collect_labels(raw_dir: Path, manifest: dict[str, Any], *, refresh: bool) -> bool:
    ok = True
    for spec in LABEL_SPECS:
        if not download_simple_spec(
            raw_dir,
            manifest,
            key=spec["key"],
            rel_path=spec["path"],
            urls=[spec["url"]],
            licence=spec["licence"],
            notes=spec["notes"],
            refresh=refresh,
            reject_html=True,
        ):
            ok = False
    return ok


def collect_fugleramme(raw_dir: Path, manifest: dict[str, Any], *, refresh: bool) -> bool:
    ok = True
    for spec in FUGLERAMME_SPECS:
        if not download_simple_spec(
            raw_dir,
            manifest,
            key=spec["key"],
            rel_path=spec["path"],
            urls=[spec["url"]],
            licence=spec["licence"],
            notes=spec["notes"],
            refresh=refresh,
            reject_html=True,
        ):
            ok = False
    return ok


def _collect_artwork(raw_dir: Path, repo_root: Path, *, refresh: bool) -> bool:
    try:
        from . import sync_artwork  # type: ignore[no-redef]
    except ImportError:
        import importlib.util

        spec = importlib.util.spec_from_file_location("sync_artwork", Path(__file__).with_name("sync_artwork.py"))
        assert spec and spec.loader
        sync_artwork = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(sync_artwork)

    summary = sync_artwork.sync_all(raw_dir, repo_root, refresh=refresh)
    print(json.dumps(summary, indent=2, ensure_ascii=False), flush=True)
    return summary["collections"]["fugleramme"]["file_count"] > 0


def collect_avonet(raw_dir: Path, manifest: dict[str, Any], *, refresh: bool) -> bool:
    ok = download_simple_spec(
        raw_dir,
        manifest,
        key="avonet_xlsx",
        rel_path="avonet/AVONET_Supplementary_dataset_1.xlsx",
        urls=[
            "https://ndownloader.figshare.com/files/34480856",
            "https://figshare.com/ndownloader/files/34480856",
        ],
        licence="CC BY 4.0",
        notes="Tobias et al. 2022 AVONET Supplementary dataset 1 (BirdLife, eBird, BirdTree)",
        refresh=refresh,
        timeout=150,
        reject_html=True,
    )
    if ok:
        return True
    # Fallback to individual AVONET CSV mirrors if the combined XLSX failed.
    csv_mirrors = [
        ("avonet_birdlife_csv", "avonet/AVONET1_BirdLife.csv", "https://figshare.com/ndownloader/files/34480865"),
        ("avonet_ebird_csv", "avonet/AVONET2_eBird.csv", "https://figshare.com/ndownloader/files/34480868"),
        ("avonet_birdtree_csv", "avonet/AVONET3_BirdTree.csv", "https://figshare.com/ndownloader/files/34480871"),
    ]
    any_ok = False
    for key, rel_path, url in csv_mirrors:
        if download_simple_spec(
            raw_dir,
            manifest,
            key=key,
            rel_path=rel_path,
            urls=[url],
            licence="CC BY 4.0",
            notes="AVONET fallback CSV",
            refresh=refresh,
            timeout=120,
            reject_html=True,
        ):
            any_ok = True
    return any_ok


def collect_eltontraits(raw_dir: Path, manifest: dict[str, Any], *, refresh: bool) -> bool:
    ok1 = download_simple_spec(
        raw_dir,
        manifest,
        key="eltontraits_birds",
        rel_path="eltontraits/BirdFuncDat.txt",
        urls=[
            "https://ndownloader.figshare.com/files/5631081",
            "https://figshare.com/ndownloader/files/5631081",
        ],
        licence="CC BY 4.0",
        notes="Wilman et al. 2014 EltonTraits 1.0 Birds",
        refresh=refresh,
        timeout=120,
        reject_html=True,
    )
    ok2 = download_simple_spec(
        raw_dir,
        manifest,
        key="eltontraits_mammals",
        rel_path="eltontraits/MamFuncDat.txt",
        urls=[
            "https://ndownloader.figshare.com/files/5631084",
            "https://figshare.com/ndownloader/files/5631084",
        ],
        licence="CC BY 4.0",
        notes="Wilman et al. 2014 EltonTraits 1.0 Mammals",
        refresh=refresh,
        timeout=120,
        reject_html=True,
    )
    return ok1 and ok2


def collect_amphibio(raw_dir: Path, manifest: dict[str, Any], *, refresh: bool) -> bool:
    return download_simple_spec(
        raw_dir,
        manifest,
        key="amphibio_v1",
        rel_path="amphibio/AmphiBIO_v1.zip",
        urls=[
            "https://ndownloader.figshare.com/files/8828578",
            "https://figshare.com/ndownloader/files/8828578",
        ],
        licence="CC BY 4.0",
        notes="Oliveira et al. 2017 AmphiBIO v1 global amphibian database",
        refresh=refresh,
        timeout=120,
        reject_html=True,
    )


def collect_animaltraits(raw_dir: Path, manifest: dict[str, Any], *, refresh: bool) -> bool:
    return download_simple_spec(
        raw_dir,
        manifest,
        key="animaltraits_observations",
        rel_path="animaltraits/observations.csv",
        urls=[
            "https://animaltraits.org/observations.csv",
            "https://raw.githubusercontent.com/animaltraits/animaltraits.github.io/main/docs/observations.csv",
        ],
        licence="CC BY 4.0",
        notes="Herberstein et al. 2022 AnimalTraits observations",
        refresh=refresh,
        timeout=120,
        reject_html=True,
    )


def collect_amniote(raw_dir: Path, manifest: dict[str, Any], *, refresh: bool) -> bool:
    rel_path = "amniote/Amniote_Database_Aug_2015.csv"
    target = raw_dir / rel_path
    if target.exists() and target.stat().st_size > 0 and not refresh:
        if "amniote_db" not in manifest["sources"]:
            record_manifest_entry(
                manifest,
                "amniote_db",
                url="https://ndownloader.figshare.com/files/8067269",
                rel_path=rel_path,
                licence="CC BY 4.0",
                status="cached",
                file_path=target,
                notes="Myhrvold et al. 2015 Amniote Life History Database",
            )
            save_manifest(raw_dir, manifest)
        print(f"[amniote_db] Cached: {rel_path} ({target.stat().st_size:,} B)", flush=True)
        return True

    import zipfile

    zip_urls = [
        "https://ndownloader.figshare.com/files/8067269",
        "https://figshare.com/ndownloader/files/8067269",
    ]
    for zurl in zip_urls:
        try:
            print(f"[amniote_db] Downloading {zurl} ...", flush=True)
            zbytes = http_get_bytes(zurl, timeout=180)
            if not zbytes or zbytes[:2] != b"PK":
                raise ValueError("not a ZIP archive")
            zip_rel = "amniote/ECOL_96_269.zip"
            atomic_write_bytes(raw_dir / zip_rel, zbytes)
            with zipfile.ZipFile(io.BytesIO(zbytes), "r") as zf:
                csv_member = next(
                    (n for n in zf.namelist() if "amniote_database" in n.lower() and n.lower().endswith(".csv")),
                    None,
                )
                if not csv_member:
                    raise ValueError(f"Amniote CSV not found in ZIP: {zf.namelist()}")
                csv_bytes = zf.read(csv_member)
            atomic_write_bytes(target, csv_bytes)
            record_manifest_entry(
                manifest,
                "amniote_db",
                url=zurl,
                rel_path=rel_path,
                licence="CC BY 4.0",
                status="ok",
                data=csv_bytes,
                notes="Myhrvold et al. 2015 Amniote Life History Database (extracted from ECOL_96_269.zip)",
            )
            save_manifest(raw_dir, manifest)
            print(f"[amniote_db] Extracted {rel_path} ({len(csv_bytes):,} B)", flush=True)
            return True
        except Exception as exc:
            print(f"[amniote_db] Failed ({zurl}): {exc}", file=sys.stderr, flush=True)

    record_manifest_entry(
        manifest,
        "amniote_db",
        url=zip_urls[0],
        rel_path=rel_path,
        licence="CC BY 4.0",
        status="error",
        notes="Myhrvold et al. 2015 Amniote Life History Database (all URLs failed)",
    )
    save_manifest(raw_dir, manifest)
    return False


def _dryad_abs(href: str) -> str:
    if href.startswith("http://") or href.startswith("https://"):
        return href
    if not href.startswith("/"):
        href = f"/{href}"
    return f"https://datadryad.org{href}"


def collect_dryad_optional(
    raw_dir: Path,
    manifest: dict[str, Any],
    *,
    key: str,
    doi: str,
    subdir: str,
    want_ext: tuple[str, ...],
    licence: str,
    notes: str,
    refresh: bool,
) -> bool:
    """Optional Dryad dataset fetcher. Non-fatal if Dryad blocks anonymous downloads."""
    target_dir = raw_dir / subdir
    if not refresh and target_dir.exists():
        existing = [p for p in target_dir.iterdir() if p.is_file() and p.stat().st_size > 0 and p.suffix.lower() in want_ext]
        if existing:
            print(f"[{key}] Cached: {subdir}/{existing[0].name} ({existing[0].stat().st_size:,} B)", flush=True)
            return True

    encoded_doi = urllib.parse.quote(doi, safe="")
    ds_url = f"https://datadryad.org/api/v2/datasets/{encoded_doi}"
    try:
        ds = json.loads(http_get_bytes(ds_url, timeout=30, headers={"Accept": "application/json"}).decode("utf-8"))
        ver_href = (((ds.get("_links") or {}).get("stash:version") or {}).get("href"))
        if not ver_href:
            raise ValueError("Dryad dataset missing stash:version link")
        ver = json.loads(http_get_bytes(_dryad_abs(ver_href), timeout=30, headers={"Accept": "application/json"}).decode("utf-8"))
        files_href = (((ver.get("_links") or {}).get("stash:files") or {}).get("href"))
        if not files_href:
            raise ValueError("Dryad version missing stash:files link")
        files_payload = json.loads(
            http_get_bytes(_dryad_abs(files_href), timeout=30, headers={"Accept": "application/json"}).decode("utf-8")
        )
        items = ((files_payload.get("_embedded") or {}).get("stash:files") or [])
        downloaded_any = False
        for item in items:
            path_name = str(item.get("path") or "")
            if not path_name.lower().endswith(want_ext):
                continue
            dl_href = (((item.get("_links") or {}).get("stash:download") or {}).get("href"))
            if not dl_href:
                continue
            dl_url = _dryad_abs(dl_href)
            safe_name = Path(path_name).name
            rel_path = f"{subdir}/{safe_name}"
            print(f"[{key}] Downloading Dryad file {safe_name} ...", flush=True)
            data = http_get_bytes(dl_url, timeout=90)
            if not data or looks_like_html_block(data):
                raise ValueError(f"Dryad returned non-data/HTML payload for {safe_name}")
            atomic_write_bytes(raw_dir / rel_path, data)
            record_manifest_entry(
                manifest,
                key,
                url=dl_url,
                rel_path=rel_path,
                licence=licence,
                status="ok",
                data=data,
                notes=notes,
            )
            save_manifest(raw_dir, manifest)
            print(f"[{key}] Saved {rel_path} ({len(data):,} B)", flush=True)
            downloaded_any = True
        if downloaded_any:
            return True
        raise ValueError("No matching files found in Dryad version")
    except urllib.error.HTTPError as exc:
        if exc.code in (401, 403, 429):
            print(f"[{key}] Optional Dryad source skipped (HTTP {exc.code}): {ds_url}", file=sys.stderr, flush=True)
            record_manifest_entry(
                manifest,
                key,
                url=ds_url,
                rel_path=f"{subdir}/",
                licence=licence,
                status="skipped_remote_auth",
                notes=f"{notes} (HTTP {exc.code} anonymous Dryad download restricted)",
            )
            save_manifest(raw_dir, manifest)
            return True
        print(f"[{key}] Optional Dryad fetch warning (HTTP {exc.code}): {exc}", file=sys.stderr, flush=True)
        record_manifest_entry(
            manifest,
            key,
            url=ds_url,
            rel_path=f"{subdir}/",
            licence=licence,
            status="skipped_remote_auth",
            notes=f"{notes} ({exc})",
        )
        save_manifest(raw_dir, manifest)
        return True
    except Exception as exc:
        print(f"[{key}] Optional Dryad fetch skipped ({exc})", file=sys.stderr, flush=True)
        record_manifest_entry(
            manifest,
            key,
            url=ds_url,
            rel_path=f"{subdir}/",
            licence=licence,
            status="skipped_remote_auth",
            notes=f"{notes} ({exc})",
        )
        save_manifest(raw_dir, manifest)
        return True


def collect_model_species_universe(raw_dir: Path, repo_root: Path) -> set[str]:
    """Gather all valid biological binomial scientific names across labels, bat plates & curated insects."""
    scis: set[str] = set()
    labels_dir = raw_dir / "labels"
    if labels_dir.exists():
        for path in sorted(labels_dir.iterdir()):
            if not path.is_file():
                continue
            if path.suffix.lower() == ".csv":
                text = path.read_text(encoding="utf-8", errors="replace")
                first_line = next((ln for ln in text.splitlines() if ln.strip()), "")
                delim = ";" if ";" in first_line else ("\t" if "\t" in first_line else ",")
                reader = csv.reader(io.StringIO(text), delimiter=delim)
                first_row = next(reader, None)
                sci_idx = 1
                if first_row:
                    is_header = any(any(tok in col.lower() for tok in ("sci", "species", "name")) for col in first_row)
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
            elif path.suffix.lower() == ".txt":
                for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
                    line = line.strip()
                    if not line:
                        continue
                    if ";" in line:
                        part = line.split(";", 2)[1]
                    elif "_" in line:
                        # BirdNET format "Sci Name_Common Name"; AudioSet noise labels have no space before "_".
                        left = line.split("_", 1)[0]
                        part = left if " " in left else ""
                    else:
                        part = line
                    sci = clean_sci(part)
                    if sci:
                        scis.add(sci)

    # Bundled bat plate filenames (e.g. barbastelle_(barbastella_barbastellus).png).
    bats_dir = repo_root / "assets" / "plates" / "bats"
    if bats_dir.exists():
        for path in bats_dir.iterdir():
            m = BAT_FILENAME_RE.search(path.name.lower())
            if m:
                sci = clean_sci(m.group(1).replace("_", " ").capitalize())
                if sci:
                    scis.add(sci)

    # Curated UK/EU vocal insects.
    curated_insects = repo_root / "tool" / "species_data" / "curated" / "vocal_insects.json"
    if curated_insects.exists():
        try:
            payload = json.loads(curated_insects.read_text(encoding="utf-8"))
            for raw_sci in (payload.get("species") or {}):
                sci = clean_sci(raw_sci)
                if sci:
                    scis.add(sci)
        except Exception:
            pass

    return scis


def _read_jsonl_cached_keys(path: Path, key_field: str) -> set[str]:
    seen: set[str] = set()
    if not path.exists():
        return seen
    with path.open("r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                rec = json.loads(line)
                val = rec.get(key_field)
                if isinstance(val, str) and val:
                    seen.add(val)
            except json.JSONDecodeError:
                continue
    return seen


def collect_gbif(raw_dir: Path, manifest: dict[str, Any], repo_root: Path, *, workers: int, refresh: bool) -> bool:
    universe = sorted(collect_model_species_universe(raw_dir, repo_root))
    if not universe:
        print("[gbif] Error: no model labels found. Run --source labels first.", file=sys.stderr)
        return False

    cache_path = raw_dir / "enrichment" / "gbif_cache.jsonl"
    cache_path.parent.mkdir(parents=True, exist_ok=True)
    if refresh and cache_path.exists():
        cache_path.unlink()

    cached_keys = _read_jsonl_cached_keys(cache_path, "query")
    todo = [s for s in universe if s not in cached_keys]
    print(f"[gbif] Universe={len(universe):,}, cached={len(cached_keys):,}, to_fetch={len(todo):,}", flush=True)
    if not todo:
        record_manifest_entry(
            manifest,
            "gbif_cache",
            url="https://api.gbif.org/v1/",
            rel_path="enrichment/gbif_cache.jsonl",
            licence="CC0 / CC BY (GBIF)",
            status="ok",
            file_path=cache_path,
            notes=f"{len(cached_keys):,} species cached",
        )
        save_manifest(raw_dir, manifest)
        return True

    tls = threading.local()
    write_lock = threading.Lock()
    ctx = ssl.create_default_context()

    def get_json(path_and_query: str) -> Any:
        last_exc: Exception | None = None
        for attempt in range(4):
            conn: http.client.HTTPSConnection | None = getattr(tls, "conn", None)
            if conn is None:
                conn = http.client.HTTPSConnection("api.gbif.org", timeout=15, context=ctx)
                tls.conn = conn
            try:
                conn.request("GET", path_and_query, headers={"User-Agent": USER_AGENT, "Accept": "application/json"})
                resp = conn.getresponse()
                body = resp.read()
                if resp.status == 200:
                    return json.loads(body.decode("utf-8"))
                if resp.status in (429, 500, 502, 503, 504):
                    time.sleep(0.5 * (2**attempt))
                    continue
                return None
            except Exception as exc:
                last_exc = exc
                try:
                    conn.close()
                except Exception:
                    pass
                tls.conn = None
                time.sleep(0.35 * (2**attempt))
        if last_exc is not None:
            raise last_exc
        return None

    def fetch_one(sci: str) -> dict[str, Any] | None:
        q = urllib.parse.urlencode({"name": sci, "kingdom": "Animalia"})
        m = get_json(f"/v1/species/match?{q}")
        if m is None:
            return None
        match_type = m.get("matchType")
        kingdom = m.get("kingdom")
        match_subset = {
            k: m.get(k)
            for k in (
                "matchType",
                "status",
                "confidence",
                "kingdom",
                "class",
                "order",
                "family",
                "genus",
                "species",
                "canonicalName",
                "scientificName",
                "usageKey",
                "acceptedUsageKey",
                "speciesKey",
            )
            if m.get(k) is not None
        }
        occ: int | None = None
        if match_type and match_type != "NONE" and kingdom == "Animalia":
            taxon_key = m.get("speciesKey") or m.get("acceptedUsageKey") or m.get("usageKey")
            if isinstance(taxon_key, int):
                raw_occ = get_json(f"/v1/occurrence/count?taxonKey={taxon_key}")
                if isinstance(raw_occ, int):
                    occ = raw_occ
        return {"query": sci, "match": match_subset, "occ": occ}

    done = 0
    errors = 0
    with cache_path.open("a", encoding="utf-8") as out_f:
        with ThreadPoolExecutor(max_workers=max(1, workers)) as pool:
            futs = {pool.submit(fetch_one, sci): sci for sci in todo}
            for fut in as_completed(futs):
                sci = futs[fut]
                try:
                    rec = fut.result()
                    if rec is not None:
                        line = json.dumps(rec, separators=(",", ":"), ensure_ascii=False) + "\n"
                        with write_lock:
                            out_f.write(line)
                            out_f.flush()
                    else:
                        errors += 1
                except Exception as exc:
                    errors += 1
                    if errors <= 10:
                        print(f"[gbif] Warning for {sci}: {exc}", file=sys.stderr, flush=True)
                done += 1
                if done % 500 == 0 or done == len(todo):
                    print(f"[gbif] Progress {done:,}/{len(todo):,} (errors={errors})", flush=True)

    total_cached = len(_read_jsonl_cached_keys(cache_path, "query"))
    record_manifest_entry(
        manifest,
        "gbif_cache",
        url="https://api.gbif.org/v1/",
        rel_path="enrichment/gbif_cache.jsonl",
        licence="CC0 / CC BY (GBIF)",
        status="ok" if errors == 0 else "partial",
        file_path=cache_path,
        notes=f"{total_cached:,}/{len(universe):,} cached, {errors} errors in last run",
    )
    save_manifest(raw_dir, manifest)
    print(f"[gbif] Finished: {total_cached:,}/{len(universe):,} cached", flush=True)
    return total_cached >= int(len(universe) * 0.9)


def _sparql_query_batch(scis: list[str], *, include_wiki: bool = True) -> dict[str, dict[str, Any]]:
    values = " ".join('"' + s.replace("\\", "").replace('"', "") + '"' for s in scis)
    wiki_opt = (
        '\n  OPTIONAL { ?art schema:about ?item ; schema:isPartOf <https://en.wikipedia.org/> ; schema:name ?wikiTitle . }'
        if include_wiki
        else ""
    )
    wiki_select = "\n  (SAMPLE(?wikiTitle) AS ?wiki)" if include_wiki else ""
    sparql = f"""
SELECT ?sci
  (SAMPLE(STR(?item)) AS ?qid)
  (SAMPLE(?massKg) AS ?mass)
  (SAMPLE(?lenM) AS ?len)
  (SAMPLE(?spanM) AS ?span)
  (SAMPLE(STR(?iucn)) AS ?status)
  (SAMPLE(?rangeLabel) AS ?range)
  (SAMPLE(?endemicLabel) AS ?endemic){wiki_select}
WHERE {{
  VALUES ?sci {{ {values} }}
  ?item wdt:P225 ?sci .
  OPTIONAL {{ ?item p:P2067/psn:P2067/wikibase:quantityAmount ?massKg . }}
  OPTIONAL {{ ?item p:P2043/psn:P2043/wikibase:quantityAmount ?lenM . }}
  OPTIONAL {{ ?item p:P2050/psn:P2050/wikibase:quantityAmount ?spanM . }}
  OPTIONAL {{ ?item wdt:P141 ?iucn . }}
  OPTIONAL {{ ?item wdt:P9714 ?r . ?r rdfs:label ?rangeLabel . FILTER(LANG(?rangeLabel) = "en") }}
  OPTIONAL {{ ?item wdt:P183 ?e . ?e rdfs:label ?endemicLabel . FILTER(LANG(?endemicLabel) = "en") }}{wiki_opt}
}}
GROUP BY ?sci
"""
    raw = http_post_form_bytes(
        WIKIDATA_SPARQL_URL,
        {"format": "json", "query": sparql},
        timeout=45,
        headers={"Accept": "application/sparql-results+json"},
    )
    payload = json.loads(raw.decode("utf-8"))
    out: dict[str, dict[str, Any]] = {}
    for row in (payload.get("results") or {}).get("bindings") or []:
        if not isinstance(row, dict):
            continue
        sci_val = (row.get("sci") or {}).get("value")
        if not isinstance(sci_val, str):
            continue
        sci = clean_sci(sci_val)
        if not sci:
            continue
        rec: dict[str, Any] = {"sci": sci, "found": True}
        for key in ("qid", "mass", "len", "span", "status", "range", "endemic", "wiki"):
            v = (row.get(key) or {}).get("value")
            if isinstance(v, str) and v.strip():
                rec[key] = v.strip()
        out[sci] = rec
    return out


def _fetch_wikidata_resilient(scis: list[str], *, include_wiki: bool = True) -> dict[str, dict[str, Any]]:
    for attempt in range(3):
        try:
            return _sparql_query_batch(scis, include_wiki=include_wiki)
        except urllib.error.HTTPError as exc:
            if exc.code in (429, 503):
                time.sleep(1.5 * (2**attempt))
                continue
            if exc.code == 504:
                break
            raise
        except (TimeoutError, urllib.error.URLError, json.JSONDecodeError):
            time.sleep(1.0)
            break

    # Split batch on timeout/504 down to 20, then drop Wikipedia clause if needed.
    if len(scis) > 20:
        mid = len(scis) // 2
        left = _fetch_wikidata_resilient(scis[:mid], include_wiki=include_wiki)
        time.sleep(0.3)
        right = _fetch_wikidata_resilient(scis[mid:], include_wiki=include_wiki)
        left.update(right)
        return left
    if include_wiki:
        return _fetch_wikidata_resilient(scis, include_wiki=False)
    # Final fallback: try single retry without wiki; on failure return empty so batch doesn't abort all.
    try:
        return _sparql_query_batch(scis, include_wiki=False)
    except Exception as exc:
        print(f"[wikidata] Sub-batch ({len(scis)}) skipped after retries: {exc}", file=sys.stderr, flush=True)
        return {}


def collect_wikidata(raw_dir: Path, manifest: dict[str, Any], repo_root: Path, *, batch_size: int, refresh: bool) -> bool:
    query_set = collect_model_species_universe(raw_dir, repo_root)
    gbif_path = raw_dir / "enrichment" / "gbif_cache.jsonl"
    if gbif_path.exists():
        with gbif_path.open("r", encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                try:
                    rec = json.loads(line)
                    m = rec.get("match") or {}
                    for k in ("species", "canonicalName"):
                        v = m.get(k)
                        if isinstance(v, str):
                            sci = clean_sci(v)
                            if sci:
                                query_set.add(sci)
                except json.JSONDecodeError:
                    continue

    all_scis = sorted(query_set)
    if not all_scis:
        print("[wikidata] Error: no species names to query.", file=sys.stderr)
        return False

    cache_path = raw_dir / "enrichment" / "wikidata_cache.jsonl"
    cache_path.parent.mkdir(parents=True, exist_ok=True)
    if refresh and cache_path.exists():
        cache_path.unlink()

    cached_keys = _read_jsonl_cached_keys(cache_path, "sci")
    todo = [s for s in all_scis if s not in cached_keys]
    print(f"[wikidata] Universe={len(all_scis):,}, cached={len(cached_keys):,}, to_fetch={len(todo):,}", flush=True)
    if not todo:
        record_manifest_entry(
            manifest,
            "wikidata_cache",
            url=WIKIDATA_SPARQL_URL,
            rel_path="enrichment/wikidata_cache.jsonl",
            licence="CC0 (Wikidata)",
            status="ok",
            file_path=cache_path,
            notes=f"{len(cached_keys):,} species cached",
        )
        save_manifest(raw_dir, manifest)
        return True

    total_batches = (len(todo) + batch_size - 1) // batch_size
    hits_total = 0
    failed_batches = 0
    with cache_path.open("a", encoding="utf-8") as out_f:
        for b_idx in range(total_batches):
            batch = todo[b_idx * batch_size : (b_idx + 1) * batch_size]
            try:
                hits = _fetch_wikidata_resilient(batch, include_wiki=True)
                for s in batch:
                    rec = hits.get(s) or {"sci": s, "found": False}
                    out_f.write(json.dumps(rec, separators=(",", ":"), ensure_ascii=False) + "\n")
                out_f.flush()
                hits_total += len(hits)
            except Exception as exc:
                failed_batches += 1
                print(f"[wikidata] Batch {b_idx + 1}/{total_batches} error: {exc}", file=sys.stderr, flush=True)
            if (b_idx + 1) % 10 == 0 or (b_idx + 1) == total_batches:
                print(
                    f"[wikidata] Batch {b_idx + 1}/{total_batches}: cumulative hits={hits_total:,}, failed_batches={failed_batches}",
                    flush=True,
                )
            time.sleep(0.4)

    total_cached = len(_read_jsonl_cached_keys(cache_path, "sci"))
    record_manifest_entry(
        manifest,
        "wikidata_cache",
        url=WIKIDATA_SPARQL_URL,
        rel_path="enrichment/wikidata_cache.jsonl",
        licence="CC0 (Wikidata)",
        status="ok" if failed_batches == 0 else "partial",
        file_path=cache_path,
        notes=f"{total_cached:,}/{len(all_scis):,} cached, hits_last_run={hits_total:,}",
    )
    save_manifest(raw_dir, manifest)
    print(f"[wikidata] Finished: {total_cached:,}/{len(all_scis):,} cached", flush=True)
    return total_cached >= int(len(all_scis) * 0.9)


def _find_rspb_species_obj(node: Any) -> dict[str, Any] | None:
    if isinstance(node, dict):
        if isinstance(node.get("scientificName"), str) and (
            "info" in node or "keyInformation" in node or "distribution" in node
        ):
            return node
        for v in node.values():
            hit = _find_rspb_species_obj(v)
            if hit is not None:
                return hit
    elif isinstance(node, list):
        for v in node:
            hit = _find_rspb_species_obj(v)
            if hit is not None:
                return hit
    return None


def _curl_fetch_text(url: str, *, timeout_sec: int = 20) -> str:
    res = subprocess.run(
        ["curl", "-sL", "--fail", "--max-time", str(timeout_sec), "-A", USER_AGENT, url],
        capture_output=True,
        check=False,
    )
    if res.returncode != 0:
        err = res.stderr.decode("utf-8", errors="replace").strip()
        raise RuntimeError(f"curl exit {res.returncode}: {err}")
    return res.stdout.decode("utf-8", errors="replace")


def collect_rspb(raw_dir: Path, manifest: dict[str, Any], *, refresh: bool) -> bool:
    """Archive structured UK bird data from RSPB public sitemap & ng-state JSON."""
    out_path = raw_dir / "rspb" / "rspb_species.jsonl"
    out_path.parent.mkdir(parents=True, exist_ok=True)
    if refresh and out_path.exists():
        out_path.unlink()

    print("[rspb] Fetching https://www.rspb.org.uk/sitemap.xml ...", flush=True)
    try:
        sitemap_xml = _curl_fetch_text("https://www.rspb.org.uk/sitemap.xml", timeout_sec=30)
    except Exception as exc:
        print(f"[rspb] Failed fetching sitemap: {exc}", file=sys.stderr, flush=True)
        return False

    urls = sorted(
        set(re.findall(r"https://www\.rspb\.org\.uk/birds-and-wildlife/[a-z0-9-]+", sitemap_xml))
    )
    skip_slugs = {
        "a-z",
        "ask-an-rspb-expert",
        "autumn-arrivals",
        "avian-influenza-updates",
        "bird-crime-and-investigation",
        "bird-migration",
        "birds-nests-and-nestboxes",
        "birds-of-the-month",
        "gardening-for-wildlife",
        "helping-wildlife",
        "natures-calendar",
        "wildlife-guides",
    }
    urls = [u for u in urls if u.rsplit("/", 1)[-1] not in skip_slugs]
    cached_slugs = _read_jsonl_cached_keys(out_path, "slug")
    todo = [u for u in urls if u.rsplit("/", 1)[-1] not in cached_slugs]
    print(f"[rspb] Sitemap URLs={len(urls):,}, cached={len(cached_slugs):,}, to_fetch={len(todo):,}", flush=True)

    if todo:
        write_lock = threading.Lock()
        done = 0
        sp_hits = 0
        errors = 0

        def fetch_one(url: str) -> dict[str, Any]:
            time.sleep(0.05)
            slug = url.rsplit("/", 1)[-1]
            html = _curl_fetch_text(url, timeout_sec=20)
            m = re.search(
                r'<script[^>]*(?:id="rspb-frontend-app-state"|id="ng-state"|type="application/json")[^>]*>(.*?)</script>',
                html,
                re.S,
            )
            if not m:
                return {"slug": slug, "url": url, "is_species": False}
            raw_json = (
                m.group(1)
                .replace("&q;", '"')
                .replace("&a;", "&")
                .replace("&l;", "<")
                .replace("&g;", ">")
                .replace("&s;", "'")
            )
            payload = json.loads(raw_json)
            sp_obj = _find_rspb_species_obj(payload)
            if not sp_obj:
                return {"slug": slug, "url": url, "is_species": False}
            page_entry = payload.get(f"/birds-and-wildlife/{slug}")
            if not (isinstance(page_entry, dict) and isinstance(page_entry.get("payload"), dict)):
                page_entry = next(
                    (
                        v
                        for v in payload.values()
                        if isinstance(v, dict)
                        and isinstance(v.get("payload"), dict)
                        and isinstance(v["payload"].get("areas"), list)
                        and v["payload"].get("areas")
                    ),
                    {},
                )
            page_payload = page_entry.get("payload") if isinstance(page_entry, dict) else {}
            if not isinstance(page_payload, dict):
                page_payload = {}
            return {
                "slug": slug,
                "url": url,
                "is_species": True,
                "species": sp_obj,
                "page_title": page_payload.get("pageTitle"),
                "page_areas": page_payload.get("areas") or [],
            }

        with out_path.open("a", encoding="utf-8") as out_f:
            with ThreadPoolExecutor(max_workers=6) as pool:
                futs = {pool.submit(fetch_one, u): u for u in todo}
                for fut in as_completed(futs):
                    u = futs[fut]
                    try:
                        rec = fut.result()
                        if rec.get("is_species"):
                            sp_hits += 1
                        line = json.dumps(rec, separators=(",", ":"), ensure_ascii=False) + "\n"
                        with write_lock:
                            out_f.write(line)
                            out_f.flush()
                    except Exception as exc:
                        errors += 1
                        if errors <= 10:
                            print(f"[rspb] Error for {u}: {exc}", file=sys.stderr, flush=True)
                    done += 1
                    if done % 50 == 0 or done == len(todo):
                        print(f"[rspb] Progress {done:,}/{len(todo):,} (species={sp_hits}, errors={errors})", flush=True)

        if errors > max(20, int(len(todo) * 0.15)):
            print(f"[rspb] Warning: {errors} errors exceeded threshold", file=sys.stderr, flush=True)

    species_total = 0
    if out_path.exists():
        with out_path.open("r", encoding="utf-8") as f:
            for ln in f:
                try:
                    if json.loads(ln).get("is_species"):
                        species_total += 1
                except Exception:
                    pass

    record_manifest_entry(
        manifest,
        "rspb_uk_species",
        url="https://www.rspb.org.uk/sitemap.xml",
        rel_path="rspb/rspb_species.jsonl",
        licence="RSPB Terms (archived locally for research; only objective measurements/facts shipped in app)",
        status="ok" if species_total >= 150 else "partial",
        file_path=out_path,
        notes=f"{species_total} UK species pages archived",
    )
    save_manifest(raw_dir, manifest)
    print(f"[rspb] Finished: {species_total} species archived in {out_path}", flush=True)
    return species_total >= 150


def _collect_uk_species_universe(raw_dir: Path, repo_root: Path) -> set[str]:
    scis: set[str] = set()
    for fname in (
        "birdnet_plus_v3.0_british-isles_labels.txt",
        "perch_v2_british-isles_labels.txt",
        "birdnet_v3.0_preview_british-isles_labels.txt",
    ):
        p = raw_dir / "labels" / fname
        if not p.exists():
            continue
        for line in p.read_text(encoding="utf-8", errors="replace").splitlines():
            line = line.strip()
            if not line:
                continue
            left = line.split("_", 1)[0] if ("_" in line and " " in line.split("_", 1)[0]) else line
            s = clean_sci(left)
            if s:
                scis.add(s)
    bats_dir = repo_root / "assets" / "plates" / "bats"
    if bats_dir.exists():
        for p in bats_dir.iterdir():
            m = BAT_FILENAME_RE.search(p.name.lower())
            if m:
                s = clean_sci(m.group(1).replace("_", " ").capitalize())
                if s:
                    scis.add(s)
    return scis


def collect_wikipedia(
    raw_dir: Path,
    manifest: dict[str, Any],
    repo_root: Path,
    *,
    workers: int = 8,
    scope: str = "all",
    full_global: bool = False,
    refresh: bool = False,
) -> bool:
    """Fetch raw plain-text Wikipedia articles + canonical URLs into `enrichment/wikipedia_raw.jsonl`.

    UK species & bundled bats (or all species when ``full_global=True``) fetch full plain-text
    articles (`exlimit=1` per MediaWiki API constraint). Global non-UK species default to batch
    `exintro=1&exlimit=20` queries (which include the complete lead section — all paragraphs before
    the first heading — plus canonical URL, completing ~14.7k species in ~2-3 minutes).
    """
    uk_scis = _collect_uk_species_universe(raw_dir, repo_root)
    all_scis = collect_model_species_universe(raw_dir, repo_root)

    # Map sci -> best Wikipedia title hint from Wikidata if cached.
    sci_to_title: dict[str, str] = {}
    wd_path = raw_dir / "enrichment" / "wikidata_cache.jsonl"
    if wd_path.exists():
        with wd_path.open("r", encoding="utf-8") as f:
            for ln in f:
                try:
                    rec = json.loads(ln)
                    s = clean_sci(rec.get("sci") or "")
                    w = rec.get("wiki")
                    if s and isinstance(w, str) and w.strip():
                        sci_to_title[s] = w.strip()
                except Exception:
                    continue

    # Order: UK species + bundled bats FIRST, then remaining global species.
    target_scis = sorted(uk_scis) if scope == "uk" else sorted(uk_scis) + sorted(all_scis - uk_scis)

    out_path = raw_dir / "enrichment" / "wikipedia_raw.jsonl"
    out_path.parent.mkdir(parents=True, exist_ok=True)
    if refresh and out_path.exists():
        out_path.unlink()

    cached_scis = _read_jsonl_cached_keys(out_path, "sci")
    todo = [s for s in target_scis if s not in cached_scis]
    print(
        f"[wikipedia] Scope={scope}, total={len(target_scis):,}, cached={len(cached_scis):,}, to_fetch={len(todo):,}",
        flush=True,
    )
    if not todo:
        record_manifest_entry(
            manifest,
            "wikipedia_raw",
            url="https://en.wikipedia.org/w/api.php",
            rel_path="enrichment/wikipedia_raw.jsonl",
            licence="CC BY-SA 4.0 (Wikipedia)",
            status="ok",
            file_path=out_path,
            notes=f"{len(cached_scis):,} Wikipedia records cached",
        )
        save_manifest(raw_dir, manifest)
        return True

    tls = threading.local()
    write_lock = threading.Lock()
    ctx = ssl.create_default_context()

    def fetch_pages(titles: list[str], *, intro_only: bool) -> dict[str, dict[str, Any]]:
        """Query MediaWiki API for 1 full page or up to 20 intro-only pages, keyed by input title."""
        params: dict[str, str] = {
            "action": "query",
            "prop": "extracts|info",
            "inprop": "url",
            "explaintext": "1",
            "redirects": "1",
            "format": "json",
            "formatversion": "2",
            "titles": "|".join(titles),
        }
        if intro_only:
            params["exintro"] = "1"
            params["exlimit"] = "20"
        q = urllib.parse.urlencode(params)
        path_q = f"/w/api.php?{q}"
        for attempt in range(4):
            conn: http.client.HTTPSConnection | None = getattr(tls, "wconn", None)
            if conn is None:
                conn = http.client.HTTPSConnection("en.wikipedia.org", timeout=25, context=ctx)
                tls.wconn = conn
            try:
                conn.request("GET", path_q, headers={"User-Agent": USER_AGENT, "Accept": "application/json"})
                resp = conn.getresponse()
                body = resp.read()
                if resp.status == 200:
                    payload = json.loads(body.decode("utf-8"))
                    query = payload.get("query") or {}
                    norm_map = {
                        item["from"]: item["to"]
                        for item in (query.get("normalized") or [])
                        if isinstance(item, dict) and "from" in item and "to" in item
                    }
                    redir_map = {
                        item["from"]: item["to"]
                        for item in (query.get("redirects") or [])
                        if isinstance(item, dict) and "from" in item and "to" in item
                    }
                    pages_by_title: dict[str, dict[str, Any]] = {}
                    for page in (query.get("pages") or []):
                        if isinstance(page, dict) and page.get("title"):
                            pages_by_title[page["title"]] = page
                    resolved: dict[str, dict[str, Any]] = {}
                    for orig_title in titles:
                        cur = norm_map.get(orig_title, orig_title)
                        seen_chain: set[str] = set()
                        while cur in redir_map and cur not in seen_chain:
                            seen_chain.add(cur)
                            cur = redir_map[cur]
                        cur = norm_map.get(cur, cur)
                        if cur in pages_by_title:
                            resolved[orig_title] = pages_by_title[cur]
                    return resolved
                if resp.status in (429, 500, 502, 503, 504):
                    time.sleep(0.75 * (2**attempt))
                    continue
                return {}
            except Exception:
                try:
                    conn.close()
                except Exception:
                    pass
                tls.wconn = None
                time.sleep(0.5 * (2**attempt))
        return {}

    def worker_single(sci: str) -> dict[str, Any]:
        preferred = sci_to_title.get(sci)
        tried = [t for t in (preferred, sci) if t]
        for idx, t in enumerate(tried):
            pages = fetch_pages([t], intro_only=False)
            page = pages.get(t)
            if page and not page.get("missing") and (page.get("extract") or "").strip():
                return {
                    "sci": sci,
                    "query_title": t,
                    "found": True,
                    "intro_only": False,
                    "pageid": page.get("pageid"),
                    "title": page.get("title"),
                    "url": page.get("fullurl") or page.get("canonicalurl"),
                    "extract": (page.get("extract") or "").strip(),
                }
            if idx == 0 and preferred == sci:
                break
        return {"sci": sci, "query_title": tried[0], "found": False, "intro_only": False}

    def worker_batch(items: list[tuple[str, str]]) -> list[dict[str, Any]]:
        # Ensure distinct titles within a batch request by deduplicating query titles cleanly.
        unique_titles = list(dict.fromkeys(t for _, t in items))
        pages = fetch_pages(unique_titles, intro_only=True)
        out: list[dict[str, Any]] = []
        for sci, t in items:
            page = pages.get(t)
            if page and not page.get("missing") and (page.get("extract") or "").strip():
                out.append(
                    {
                        "sci": sci,
                        "query_title": t,
                        "found": True,
                        "intro_only": True,
                        "pageid": page.get("pageid"),
                        "title": page.get("title"),
                        "url": page.get("fullurl") or page.get("canonicalurl"),
                        "extract": (page.get("extract") or "").strip(),
                    }
                )
            else:
                out.append({"sci": sci, "query_title": t, "found": False, "intro_only": True})
        return out

    full_todo = todo if full_global else [s for s in todo if s in uk_scis]
    intro_todo = [] if full_global else [s for s in todo if s not in uk_scis]
    print(
        f"[wikipedia] Plan: full_articles={len(full_todo):,}, batch_intro={len(intro_todo):,}",
        flush=True,
    )

    done = 0
    hits = 0
    errors = 0
    with out_path.open("a", encoding="utf-8") as out_f:
        if full_todo:
            with ThreadPoolExecutor(max_workers=max(1, workers)) as pool:
                futs = {pool.submit(worker_single, s): s for s in full_todo}
                for fut in as_completed(futs):
                    s = futs[fut]
                    try:
                        rec = fut.result()
                        if rec.get("found"):
                            hits += 1
                        line = json.dumps(rec, separators=(",", ":"), ensure_ascii=False) + "\n"
                        with write_lock:
                            out_f.write(line)
                            out_f.flush()
                    except Exception as exc:
                        errors += 1
                        if errors <= 10:
                            print(f"[wikipedia] Error for {s}: {exc}", file=sys.stderr, flush=True)
                    done += 1
                    if done % 250 == 0 or done == len(full_todo):
                        print(f"[wikipedia] Full progress {done:,}/{len(todo):,} (hits={hits:,}, errors={errors})", flush=True)

        if intro_todo:
            pass1_items = [(s, sci_to_title.get(s) or s) for s in intro_todo]
            pass1_batches = [pass1_items[i : i + 20] for i in range(0, len(pass1_items), 20)]
            retry_scis: list[str] = []
            with ThreadPoolExecutor(max_workers=max(1, min(workers, 6))) as pool:
                futs = {pool.submit(worker_batch, batch): batch for batch in pass1_batches}
                for fut in as_completed(futs):
                    batch = futs[fut]
                    try:
                        recs = fut.result()
                        to_write: list[str] = []
                        for rec in recs:
                            sci = rec["sci"]
                            preferred = sci_to_title.get(sci)
                            if not rec.get("found") and preferred and preferred != sci:
                                retry_scis.append(sci)
                            else:
                                if rec.get("found"):
                                    hits += 1
                                to_write.append(json.dumps(rec, separators=(",", ":"), ensure_ascii=False) + "\n")
                                done += 1
                        if to_write:
                            with write_lock:
                                out_f.writelines(to_write)
                                out_f.flush()
                    except Exception as exc:
                        errors += len(batch)
                        done += len(batch)
                        if errors <= 10:
                            print(f"[wikipedia] Batch error: {exc}", file=sys.stderr, flush=True)
                    if done % 500 == 0 or done >= len(todo) - len(retry_scis):
                        print(
                            f"[wikipedia] Progress {done:,}/{len(todo):,} (hits={hits:,}, retries_pending={len(retry_scis):,}, errors={errors})",
                            flush=True,
                        )

            if retry_scis:
                pass2_items = [(s, s) for s in retry_scis]
                pass2_batches = [pass2_items[i : i + 20] for i in range(0, len(pass2_items), 20)]
                with ThreadPoolExecutor(max_workers=max(1, min(workers, 6))) as pool:
                    futs = {pool.submit(worker_batch, batch): batch for batch in pass2_batches}
                    for fut in as_completed(futs):
                        batch = futs[fut]
                        try:
                            recs = fut.result()
                            to_write = []
                            for rec in recs:
                                if rec.get("found"):
                                    hits += 1
                                to_write.append(json.dumps(rec, separators=(",", ":"), ensure_ascii=False) + "\n")
                                done += 1
                            with write_lock:
                                out_f.writelines(to_write)
                                out_f.flush()
                        except Exception as exc:
                            errors += len(batch)
                            done += len(batch)
                            if errors <= 10:
                                print(f"[wikipedia] Retry batch error: {exc}", file=sys.stderr, flush=True)
            print(f"[wikipedia] Progress {done:,}/{len(todo):,} (hits={hits:,}, errors={errors})", flush=True)

    total_cached = len(_read_jsonl_cached_keys(out_path, "sci"))
    record_manifest_entry(
        manifest,
        "wikipedia_raw",
        url="https://en.wikipedia.org/w/api.php",
        rel_path="enrichment/wikipedia_raw.jsonl",
        licence="CC BY-SA 4.0 (Wikipedia)",
        status="ok" if errors == 0 else "partial",
        file_path=out_path,
        notes=f"{total_cached:,}/{len(all_scis):,} queried, hits_last_run={hits:,}",
    )
    save_manifest(raw_dir, manifest)
    print(f"[wikipedia] Finished: {total_cached:,} cached (hits_last_run={hits:,})", flush=True)
    return errors <= int(len(todo) * 0.1)


def expand_sources(raw_sources: list[str] | None) -> list[str]:
    if not raw_sources:
        raw_sources = ["all"]
    out: list[str] = []
    seen: set[str] = set()

    def add(item: str) -> None:
        if item not in seen:
            seen.add(item)
            out.append(item)

    for src in raw_sources:
        if src == "all":
            for b in BULK_SOURCES:
                add(b)
            add("gbif")
            add("wikidata")
            add("rspb")
            add("wikipedia")
        elif src == "bulk":
            for b in BULK_SOURCES:
                add(b)
        else:
            add(src)
    return out


def main() -> int:
    parser = argparse.ArgumentParser(description="Collect and archive raw species datasets into data/raw/")
    parser.add_argument("--raw-dir", default="data/raw", help="Root directory for raw datasets (default: data/raw)")
    parser.add_argument(
        "--source",
        action="append",
        choices=ALL_CHOICES,
        help="Dataset source(s) to fetch (repeatable; default: all)",
    )
    parser.add_argument("--refresh", action="store_true", help="Re-download existing files / caches")
    parser.add_argument("--gbif-workers", type=int, default=10, help="Worker threads for GBIF Backbone queries")
    parser.add_argument("--wikidata-batch", type=int, default=80, help="Species per Wikidata SPARQL batch")
    parser.add_argument("--wiki-workers", type=int, default=8, help="Worker threads for Wikipedia raw page queries")
    parser.add_argument("--wiki-scope", choices=("uk", "all"), default="all", help="Wikipedia scope (default: all, UK first)")
    parser.add_argument("--wiki-full", action="store_true", help="Fetch full Wikipedia body for non-UK global species too (slow; ~80 min)")
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parents[2]
    raw_dir = Path(args.raw_dir)
    if not raw_dir.is_absolute():
        raw_dir = (repo_root / raw_dir).resolve()
    raw_dir.mkdir(parents=True, exist_ok=True)
    manifest = load_manifest(raw_dir)

    sources = expand_sources(args.source)
    print(f"Raw archive dir : {raw_dir}")
    print(f"Selected sources: {', '.join(sources)}", flush=True)

    handlers = {
        "labels": lambda: collect_labels(raw_dir, manifest, refresh=args.refresh),
        "fugleramme": lambda: collect_fugleramme(raw_dir, manifest, refresh=args.refresh),
        "artwork": lambda: _collect_artwork(raw_dir, repo_root, refresh=args.refresh),
        "avonet": lambda: collect_avonet(raw_dir, manifest, refresh=args.refresh),
        "eltontraits": lambda: collect_eltontraits(raw_dir, manifest, refresh=args.refresh),
        "amphibio": lambda: collect_amphibio(raw_dir, manifest, refresh=args.refresh),
        "animaltraits": lambda: collect_animaltraits(raw_dir, manifest, refresh=args.refresh),
        "amniote": lambda: collect_amniote(raw_dir, manifest, refresh=args.refresh),
        "storchova": lambda: collect_dryad_optional(
            raw_dir,
            manifest,
            key="storchova_2018",
            doi="10.5061/dryad.n6k3n",
            subdir="storchova",
            want_ext=(".txt", ".csv"),
            licence="CC0",
            notes="Storchova & Horak 2018 European birds life-history traits",
            refresh=args.refresh,
        ),
        "dale": lambda: collect_dryad_optional(
            raw_dir,
            manifest,
            key="dale_plumage_2015",
            doi="10.5061/dryad.1rp0s",
            subdir="dale_plumage",
            want_ext=(".csv", ".txt"),
            licence="CC0",
            notes="Dale et al. 2015 Avian plumage colouration scores",
            refresh=args.refresh,
        ),
        "gbif": lambda: collect_gbif(
            raw_dir, manifest, repo_root, workers=args.gbif_workers, refresh=args.refresh
        ),
        "wikidata": lambda: collect_wikidata(
            raw_dir, manifest, repo_root, batch_size=args.wikidata_batch, refresh=args.refresh
        ),
        "rspb": lambda: collect_rspb(raw_dir, manifest, refresh=args.refresh),
        "wikipedia": lambda: collect_wikipedia(
            raw_dir,
            manifest,
            repo_root,
            workers=args.wiki_workers,
            scope=args.wiki_scope,
            full_global=args.wiki_full,
            refresh=args.refresh,
        ),
    }

    overall_ok = True
    for src in sources:
        ok = handlers[src]()
        if not ok:
            overall_ok = False
    return 0 if overall_ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
