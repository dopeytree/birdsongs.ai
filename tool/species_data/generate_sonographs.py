#!/usr/bin/env python3
"""Generate 2K (2048x640, 0-15 kHz) sonograph WebPs from local audio_v2 clips.

Supports four visual presets so styles can be compared side-by-side before
batch rendering the full UK audio_v2 archive:
  - pure_clean   : Pure white (#FFFFFF) on pure black (#000000), studio noise floor
  - pure_natural : Pure white (#FFFFFF) on pure black (#000000), softer natural field floor
  - ink_clean    : Warm paper (#EFE9D8) on dark ink (#2A241C), app-card matched
  - pure_warp    : Pure white (#FFFFFF) on pure black (#000000), gentle f^0.75 low-freq warp
"""

from __future__ import annotations

import argparse
from concurrent.futures import ProcessPoolExecutor, as_completed
from datetime import datetime, timezone
import html
import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image, ImageDraw, ImageFont
from scipy import signal

REPO_ROOT = Path(__file__).resolve().parents[2]
AUDIO_V2_DIR = REPO_ROOT / "data" / "raw" / "audio_v2"
NON_UK_DIR = AUDIO_V2_DIR / "NonUK"
DEFAULT_PREVIEW_DIR = REPO_ROOT / ".dev" / "docs" / "sonograph-preview"

PREVIEW_10_SLUGS = [
    "strix-aluco",
    "athene-noctua",
    "regulus-regulus",
    "erithacus-rubecula",
    "nannus-troglodytes",
    "corvus-corax",
    "cyanistes-caeruleus",
    "sitta-europaea",
    "turdus-viscivorus",
    "fringilla-coelebs",
]

DSP_STYLE_KEYS = [
    "pure_clean",
    "pure_natural",
    "ink_clean",
    "pure_warp",
]

APP_PALETTE_KEYS = [
    "pure_clean",
    "ink_clean",
    "app_light",
    "app_magma",
    "app_viridis",
    "app_ocean",
]

COMPRESSION_KEYS = [
    "comp_4k_q88",
    "comp_4k_q75",
    "comp_4k_q60",
    "comp_4k_q45",
    "comp_2k_q80",
    "comp_2k_q65",
]

COMPRESSION_TIERS: dict[str, dict[str, Any]] = {
    "comp_4k_q88": {
        "short": "4K · q=88",
        "res": "3840×1200",
        "setting": "WebP q=88 · m=6",
        "title": "4K (3840×1200) · WebP q=88, method=6 (Current Master)",
        "width": 3840,
        "height": 1200,
        "quality": 88,
        "method": 6,
    },
    "comp_4k_q75": {
        "short": "4K · q=75",
        "res": "3840×1200",
        "setting": "WebP q=75 · m=6",
        "title": "4K (3840×1200) · WebP q=75, method=6",
        "width": 3840,
        "height": 1200,
        "quality": 75,
        "method": 6,
    },
    "comp_4k_q60": {
        "short": "4K · q=60",
        "res": "3840×1200",
        "setting": "WebP q=60 · m=6",
        "title": "4K (3840×1200) · WebP q=60, method=6",
        "width": 3840,
        "height": 1200,
        "quality": 60,
        "method": 6,
    },
    "comp_4k_q45": {
        "short": "4K · q=45",
        "res": "3840×1200",
        "setting": "WebP q=45 · m=6",
        "title": "4K (3840×1200) · WebP q=45, method=6",
        "width": 3840,
        "height": 1200,
        "quality": 45,
        "method": 6,
    },
    "comp_2k_q80": {
        "short": "2K · q=80",
        "res": "2048×640",
        "setting": "WebP q=80 · m=6",
        "title": "2K (2048×640) · WebP q=80, method=6",
        "width": 2048,
        "height": 640,
        "quality": 80,
        "method": 6,
    },
    "comp_2k_q65": {
        "short": "2K · q=65",
        "res": "2048×640",
        "setting": "WebP q=65 · m=6",
        "title": "2K (2048×640) · WebP q=65, method=6",
        "width": 2048,
        "height": 640,
        "quality": 65,
        "method": 6,
    },
}

STYLES: dict[str, dict[str, Any]] = {
    "pure_clean": {
        "title": "A · Pure White / Black (Clean Studio)",
        "short": "A: Pure Clean",
        "palette_label": "Pure Clean",
        "desc": "#FFFFFF on #000000 · per-bin noise gate · 0–15 kHz linear",
        "card_bg": "#000000",
        "accent": "#FFFFFF",
        "dark": True,
        "stops": [(0.0, 0, 0, 0), (1.0, 255, 255, 255)],
        "mode": "clean",
        "warp": 1.0,
    },
    "pure_natural": {
        "title": "B · Pure White / Black (Natural Field)",
        "short": "B: Pure Natural",
        "palette_label": "Pure Natural",
        "desc": "#FFFFFF on #000000 · softer ambient floor · 0–15 kHz linear",
        "card_bg": "#000000",
        "accent": "#FFFFFF",
        "dark": True,
        "stops": [(0.0, 0, 0, 0), (1.0, 255, 255, 255)],
        "mode": "natural",
        "warp": 1.0,
    },
    "ink_clean": {
        "title": "C · Warm Paper / Dark Ink (App Matched)",
        "short": "C: Paper / Ink",
        "palette_label": "Dark",
        "desc": "#EFE9D8 on #2A241C · clean floor · app Dark palette",
        "card_bg": "#2A241C",
        "accent": "#EFE9D8",
        "dark": True,
        "stops": [(0.0, 42, 36, 28), (1.0, 239, 233, 216)],
        "mode": "clean",
        "warp": 1.0,
    },
    "pure_warp": {
        "title": "D · Pure White / Black (Gentle Warp f^0.75)",
        "short": "D: Pure Warp f^0.75",
        "palette_label": "Pure Warp",
        "desc": "#FFFFFF on #000000 · clean floor · 2x more vertical space for low calls",
        "card_bg": "#000000",
        "accent": "#FFFFFF",
        "dark": True,
        "stops": [(0.0, 0, 0, 0), (1.0, 255, 255, 255)],
        "mode": "clean",
        "warp": 0.75,
    },
    "app_light": {
        "title": "Light · Dark Ink on Warm Paper",
        "short": "Light",
        "palette_label": "Light",
        "desc": "#2A241C on #EFE9D8 · app Light palette · 0–15 kHz",
        "card_bg": "#EFE9D8",
        "accent": "#2A241C",
        "dark": False,
        "stops": [(0.0, 239, 233, 216), (1.0, 42, 36, 28)],
        "mode": "clean",
        "warp": 1.0,
    },
    "app_magma": {
        "title": "Magma · Black → Violet → Orange → Cream",
        "short": "Magma",
        "palette_label": "Magma",
        "desc": "#000004 → #51127C → #FFA53E → #FCFDBF · app Magma palette",
        "card_bg": "#000004",
        "accent": "#FFA53E",
        "dark": True,
        "stops": [
            (0.00, 0, 0, 4),
            (0.18, 29, 17, 71),
            (0.38, 81, 18, 124),
            (0.56, 182, 54, 121),
            (0.74, 251, 135, 97),
            (0.90, 254, 204, 143),
            (1.00, 252, 253, 191),
        ],
        "mode": "clean",
        "warp": 1.0,
    },
    "app_viridis": {
        "title": "Viridis · Indigo → Teal → Emerald → Yellow",
        "short": "Viridis",
        "palette_label": "Viridis",
        "desc": "#100920 → #3B528B → #21918C → #FDE725 · app Viridis palette",
        "card_bg": "#100920",
        "accent": "#8CE870",
        "dark": True,
        "stops": [
            (0.00, 16, 9, 32),
            (0.18, 68, 1, 84),
            (0.38, 59, 82, 139),
            (0.58, 33, 145, 140),
            (0.78, 94, 201, 98),
            (1.00, 253, 231, 37),
        ],
        "mode": "clean",
        "warp": 1.0,
    },
    "app_ocean": {
        "title": "Ocean · Midnight → Cerulean → Cyan → Ice",
        "short": "Ocean",
        "palette_label": "Ocean",
        "desc": "#06111C → #007EA7 → #48CAE4 → #F2FEFF · app Ocean palette",
        "card_bg": "#06111C",
        "accent": "#73E8FF",
        "dark": True,
        "stops": [
            (0.00, 6, 17, 28),
            (0.22, 11, 57, 84),
            (0.46, 0, 126, 167),
            (0.70, 72, 202, 228),
            (0.88, 168, 236, 247),
            (1.00, 242, 254, 255),
        ],
        "mode": "clean",
        "warp": 1.0,
    },
}


def decode_audio_pcm(audio_path: Path, sample_rate: int = 48000) -> np.ndarray:
    """Decode audio file to mono float32 PCM via ffmpeg."""
    cmd = [
        "ffmpeg",
        "-nostdin",
        "-hide_banner",
        "-loglevel",
        "error",
        "-i",
        str(audio_path),
        "-ac",
        "1",
        "-ar",
        str(sample_rate),
        "-f",
        "f32le",
        "-",
    ]
    proc = subprocess.run(cmd, capture_output=True, check=True)
    samples = np.frombuffer(proc.stdout, dtype=np.float32)
    return samples


def compute_db_spectrogram(
    samples: np.ndarray,
    sample_rate: int = 48000,
    nperseg: int = 2048,
    hop: int = 128,
    nfft: int | None = None,
    max_hz: int = 15000,
) -> tuple[np.ndarray, np.ndarray]:
    """Compute cropped STFT power spectrogram in dB (`shape: [freq_bins, frames]`)."""
    if len(samples) < nperseg:
        samples = np.pad(samples, (0, nperseg - len(samples)))
    noverlap = max(0, nperseg - hop)
    freqs, _, zxx = signal.stft(
        samples,
        fs=sample_rate,
        window="hann",
        nperseg=nperseg,
        noverlap=noverlap,
        nfft=nfft or nperseg,
        boundary=None,
        padded=False,
    )
    mask = freqs <= float(max_hz)
    freqs_crop = freqs[mask]
    power = np.abs(zxx[mask, :]) ** 2
    db = 10.0 * np.log10(power + 1e-12)
    return freqs_crop, db


def normalize_intensity(db: np.ndarray, mode: str) -> np.ndarray:
    """Map dB spectrogram to [0, 1] intensity with noise-floor suppression."""
    if mode == "natural":
        bin_floor = np.percentile(db, 15.0, axis=1, keepdims=True)
        global_floor = float(np.percentile(db, 15.0))
        floor = 0.5 * bin_floor + 0.5 * global_floor
        snr = db - floor
        lo = 2.5
        hi = max(38.0, float(np.percentile(snr, 99.95)))
        norm = np.clip((snr - lo) / max(1.0, hi - lo), 0.0, 1.0)
        return np.power(norm, 0.92)

    # Clean Studio mode: per-frequency stationary floor subtraction + soft knee
    bin_floor = np.percentile(db, 22.0, axis=1, keepdims=True)
    snr = db - bin_floor
    lo = 5.5
    hi = max(34.0, float(np.percentile(snr, 99.95)))
    norm = np.clip((snr - lo) / max(1.0, hi - lo), 0.0, 1.0)
    return np.power(norm, 0.85)


def resample_frequency_warp(intensity: np.ndarray, out_height: int, warp: float) -> np.ndarray:
    """Resample vertical frequency axis `(0..1)^warp` so low frequencies expand when `warp < 1`."""
    bins, frames = intensity.shape
    if abs(warp - 1.0) < 1e-6 and bins == out_height:
        return intensity
    p = np.linspace(0.0, 1.0, out_height, dtype=np.float32)
    src_y = np.power(p, 1.0 / warp) * (bins - 1)
    y0 = np.floor(src_y).astype(np.int32)
    y1 = np.minimum(y0 + 1, bins - 1)
    frac = (src_y - y0)[:, None]
    return intensity[y0, :] * (1.0 - frac) + intensity[y1, :] * frac


def build_rgb_lut(stops: list[tuple[float, int, int, int]]) -> np.ndarray:
    """Build a 256-entry RGB uint8 LUT matching SonographPalette._buildRgbTable."""
    lut = np.zeros((256, 3), dtype=np.uint8)
    seg = 0
    for i in range(256):
        t = i / 255.0
        while seg + 1 < len(stops) - 1 and t > stops[seg + 1][0]:
            seg += 1
        a = stops[seg]
        b = stops[min(len(stops) - 1, seg + 1)]
        span = b[0] - a[0]
        f = 0.0 if span <= 1e-6 else max(0.0, min(1.0, (t - a[0]) / span))
        lut[i, 0] = int(round(max(0.0, min(255.0, a[1] + (b[1] - a[1]) * f))))
        lut[i, 1] = int(round(max(0.0, min(255.0, a[2] + (b[2] - a[2]) * f))))
        lut[i, 2] = int(round(max(0.0, min(255.0, a[3] + (b[3] - a[3]) * f))))
    return lut


def render_sonograph_image(
    db: np.ndarray,
    style_key: str,
    width: int = 2048,
    height: int = 640,
) -> Image.Image:
    """Render a 2K RGB Pillow Image from dB spectrogram."""
    spec = STYLES[style_key]
    norm = normalize_intensity(db, spec["mode"])
    if abs(spec["warp"] - 1.0) > 1e-6:
        norm = resample_frequency_warp(norm, height, spec["warp"])

    # Flip vertically so 0 Hz is at the bottom of the image.
    norm_top_down = norm[::-1, :]
    gray_u8 = np.clip(np.round(norm_top_down * 255.0), 0, 255).astype(np.uint8)
    gray_img = Image.fromarray(gray_u8, mode="L")
    if gray_img.size != (width, height):
        gray_img = gray_img.resize((width, height), Image.Resampling.BICUBIC)

    lut = build_rgb_lut(spec["stops"])
    rgb_u8 = lut[np.asarray(gray_img, dtype=np.uint8)]
    return Image.fromarray(rgb_u8, mode="RGB")


def index_audio_v2(root: Path = AUDIO_V2_DIR, exclude_non_uk: bool = True) -> dict[str, dict[str, Any]]:
    """Index all Slot 1 curated entries from `root` by lowercase slug."""
    by_slug: dict[str, dict[str, Any]] = {}
    if not root.exists():
        return by_slug
    for meta_path in sorted(root.rglob("metadata.json")):
        if exclude_non_uk and "NonUK" in meta_path.relative_to(root).parts:
            continue
        try:
            meta = json.loads(meta_path.read_text(encoding="utf-8"))
        except Exception:
            continue
        winners = [w for w in (meta.get("winners") or []) if int(w.get("slot") or 0) == 1]
        if not winners or not winners[0].get("processed_path"):
            continue
        w = winners[0]
        m4a_path = root / w["processed_path"]
        if not m4a_path.is_file():
            m4a_path = AUDIO_V2_DIR / w["processed_path"]
        if not m4a_path.is_file():
            continue
        slug = meta_path.parent.name.lower()
        rel_base = root if m4a_path.is_relative_to(root) else AUDIO_V2_DIR
        taxon = m4a_path.relative_to(rel_base).parts[0]
        by_slug[slug] = {
            "slug": slug,
            "sci": meta.get("sci") or slug,
            "common": meta.get("common") or meta.get("sci") or slug,
            "taxon": taxon,
            "species_dir": meta_path.parent,
            "audio_path": m4a_path,
            "label": w.get("label") or "Song",
            "duration_sec": w.get("processed_duration_sec") or w.get("duration_sec") or 6.0,
            "xc_id": str(w.get("xc_id") or ""),
            "recordist": w.get("recordist") or "",
        }
    return by_slug


def load_slot1_common_names() -> dict[str, str]:
    manifest = REPO_ROOT / "assets" / "audio" / "slot1" / "manifest.json"
    if not manifest.is_file():
        return {}
    data = json.loads(manifest.read_text(encoding="utf-8"))
    out: dict[str, str] = {}
    for slug, val in (data.get("species") or {}).items():
        if isinstance(val, dict) and val.get("common"):
            out[slug] = str(val["common"])
    return out


def build_contact_sheet(
    preview_dir: Path,
    records: list[dict[str, Any]],
    style_keys: list[str],
    pick_slugs: list[str] | None = None,
    filename: str = "contact_sheet.png",
    use_palette_label: bool = False,
) -> Path:
    """Create a labelled contact sheet PNG comparing representative species across styles."""
    if pick_slugs is None:
        pick_slugs = ["strix-aluco", "regulus-regulus", "erithacus-rubecula", "nannus-troglodytes"]
    by_slug = {r["slug"]: r for r in records}
    chosen = [by_slug[s] for s in pick_slugs if s in by_slug] or records[:4]

    tile_w = 420 if len(style_keys) >= 6 else 560
    tile_h = int(round(tile_w * 640 / 2048))
    pad = 14
    hdr_h = 34
    label_h = 26
    left_w = 185
    total_w = left_w + len(style_keys) * (tile_w + pad) + pad
    total_h = hdr_h + len(chosen) * (tile_h + label_h + pad) + pad

    sheet = Image.new("RGB", (total_w, total_h), (24, 21, 18))
    draw = ImageDraw.Draw(sheet)
    font = ImageFont.load_default()

    for col, sk in enumerate(style_keys):
        x = left_w + col * (tile_w + pad)
        col_label = STYLES[sk]["palette_label"] if use_palette_label else STYLES[sk]["short"]
        draw.text((x + 6, 10), col_label, fill=(239, 233, 216), font=font)

    for row, rec in enumerate(chosen):
        y = hdr_h + row * (tile_h + label_h + pad)
        draw.text((14, y + 12), f"{rec['common']}\n({rec['sci']})\n{rec['duration_sec']:.1f}s · 0-15 kHz", fill=(239, 233, 216), font=font)
        for col, sk in enumerate(style_keys):
            x = left_w + col * (tile_w + pad)
            img_path = preview_dir / sk / f"{rec['slug']}.webp"
            with Image.open(img_path) as im:
                thumb = im.resize((tile_w, tile_h), Image.Resampling.LANCZOS)
            sheet.paste(thumb, (x, y))
            kb = img_path.stat().st_size / 1024.0
            draw.text((x + 4, y + tile_h + 4), f"{kb:.1f} KB · 2048x640", fill=(195, 186, 168), font=font)

    out_path = preview_dir / filename
    sheet.save(out_path, format="PNG")
    return out_path


def build_compression_contact_sheet(
    preview_dir: Path,
    records: list[dict[str, Any]],
    comp_keys: list[str],
    size_map: dict[tuple[str, str], int],
) -> Path:
    """Create a 1:1 native-pixel crop comparison sheet across the 6 WebP compression tiers."""
    picks = ["strix-aluco", "regulus-regulus"]
    by_slug = {r["slug"]: r for r in records}
    chosen = [by_slug[s] for s in picks if s in by_slug] or records[:2]

    crop_w, crop_h = 440, 260
    pad = 14
    hdr_h = 36
    lbl_h = 28
    left_w = 175
    total_w = left_w + len(comp_keys) * (crop_w + pad) + pad
    total_h = hdr_h + len(chosen) * (crop_h + lbl_h + pad) + pad

    sheet = Image.new("RGB", (total_w, total_h), (20, 17, 14))
    draw = ImageDraw.Draw(sheet)
    font = ImageFont.load_default()

    for col, ck in enumerate(comp_keys):
        x = left_w + col * (crop_w + pad)
        t = COMPRESSION_TIERS[ck]
        draw.text((x + 4, 8), f"{t['short']} ({t['res']})", fill=(239, 233, 216), font=font)

    for row, rec in enumerate(chosen):
        slug = rec["slug"]
        y = hdr_h + row * (crop_h + lbl_h + pad)
        draw.text((12, y + 10), f"{rec['common']}\n({slug})\n1:1 Pixel Crop", fill=(239, 233, 216), font=font)
        base_kb = max(1e-6, size_map[(slug, comp_keys[0])] / 1024.0)
        for col, ck in enumerate(comp_keys):
            x = left_w + col * (crop_w + pad)
            t = COMPRESSION_TIERS[ck]
            img_path = preview_dir / ck / f"{slug}.webp"
            with Image.open(img_path) as im:
                w, h = im.size
                scale = w / 3840.0
                if slug == "strix-aluco":
                    cx, cy = int(round(120 * scale)), max(0, h - int(round(crop_h * scale)))
                else:
                    cx, cy = int(round(1350 * scale)), int(round(460 * scale))
                cw = min(w - cx, int(round(crop_w * scale)))
                ch = min(h - cy, int(round(crop_h * scale)))
                crop = im.crop((cx, cy, cx + cw, cy + ch))
                if crop.size != (crop_w, crop_h):
                    crop = crop.resize((crop_w, crop_h), Image.Resampling.NEAREST)
            sheet.paste(crop, (x, y))
            kb = size_map[(slug, ck)] / 1024.0
            delta = ((kb - base_kb) / base_kb) * 100.0
            delta_str = "baseline" if col == 0 else f"{delta:+.0f}%"
            draw.text((x + 4, y + crop_h + 4), f"{kb:.1f} KB ({delta_str}) · {t['setting']}", fill=(205, 196, 178), font=font)

    out_path = preview_dir / "contact_sheet_compression.png"
    sheet.save(out_path, format="PNG")
    return out_path


def _build_compression_panel(
    records: list[dict[str, Any]],
    comp_keys: list[str],
    size_map: dict[tuple[str, str], int],
) -> str:
    """Build the WebP Compression (6x) comparison tab HTML."""
    base_avg = sum(size_map[(r["slug"], comp_keys[0])] for r in records) / max(1, len(records))
    table_rows = []
    style_buttons = []
    for i, ck in enumerate(comp_keys):
        t = COMPRESSION_TIERS[ck]
        bytes_list = [size_map[(r["slug"], ck)] for r in records]
        min_kb = min(bytes_list) / 1024.0
        avg_kb = (sum(bytes_list) / len(bytes_list)) / 1024.0
        max_kb = max(bytes_list) / 1024.0
        delta = (((sum(bytes_list) / len(bytes_list)) - base_avg) / max(1.0, base_avg)) * 100.0
        delta_txt = "baseline" if i == 0 else f"{delta:+.0f}%"
        est_79_mb = (avg_kb * 79.0) / 1024.0
        est_585_mb = (avg_kb * 585.0) / 1024.0
        table_rows.append(
            f"<tr>"
            f"<td><strong>{html.escape(t['short'])}</strong></td>"
            f"<td>{t['res']}</td>"
            f"<td><code>{html.escape(t['setting'])}</code></td>"
            f"<td>{min_kb:.1f} KB</td>"
            f"<td><strong>{avg_kb:.1f} KB</strong></td>"
            f"<td>{max_kb:.1f} KB</td>"
            f"<td>{delta_txt}</td>"
            f"<td>{est_79_mb:.1f} MB</td>"
            f"<td><strong>{est_585_mb:.1f} MB</strong></td>"
            f"</tr>"
        )
        style_buttons.append(
            f'<button class="tab" data-tab="comp" data-style="{ck}" '
            f'onclick="setTabStyle(\'comp\', \'{ck}\')">'
            f'<span class="swatch" style="background:#000;border-color:#fff;"><span class="swatch-dot" style="background:#fff;"></span></span>'
            f'<span class="t-title">{html.escape(t["short"])}</span>'
            f'<span class="t-meta">avg {avg_kb:.0f} KB · 585× ≈ {est_585_mb:.0f} MB</span>'
            f"</button>"
        )

    grid_cards = []
    for rec in records:
        slug = rec["slug"]
        common = html.escape(rec["common"])
        sci = html.escape(rec["sci"])
        grid_cards.append(
            f'<div class="app-tile" data-tab="comp">'
            f'<img class="app-img" data-tab="comp" data-slug="{slug}" src="{comp_keys[0]}/{slug}.webp" alt="{common}" '
            f'onclick="openLightbox(this.src, \'{common}\', \'{sci}\', activeLabel(\'comp\'), \'audio/{slug}.m4a\', \'comp\')">'
            f'<div class="app-label"><button class="play-mini" onclick="playMini(\'audio/{slug}.m4a\', this)">▶</button><span>{common}</span></div>'
            f"</div>"
        )

    species_sections = []
    for rec in records:
        slug = rec["slug"]
        common = html.escape(rec["common"])
        sci = html.escape(rec["sci"])
        label = html.escape(rec["label"])
        dur = rec["duration_sec"]
        base_b = max(1, size_map[(slug, comp_keys[0])])
        tiles = []
        for i, ck in enumerate(comp_keys):
            t = COMPRESSION_TIERS[ck]
            b = size_map[(slug, ck)]
            kb = b / 1024.0
            delta = ((b - base_b) / base_b) * 100.0
            delta_txt = "baseline" if i == 0 else f"{delta:+.0f}%"
            rel = f"{ck}/{slug}.webp"
            tiles.append(
                f'<div class="style-tile" style="background:#000;color:#efe9d8;border-color:rgba(239,233,216,.16);">'
                f'<div class="tile-head" style="color:#c7bca8;">'
                f'<span><strong>{html.escape(t["short"])}</strong> · {t["res"]} · {html.escape(t["setting"])}</span>'
                f'<span><strong>{kb:.1f} KB</strong> ({delta_txt})</span></div>'
                f'<img src="{rel}" alt="{common} {ck}" loading="lazy" '
                f'onclick="openLightbox(\'{rel}\', \'{common}\', \'{sci}\', \'{html.escape(t["title"])} — {kb:.1f} KB ({delta_txt})\', \'audio/{slug}.m4a\', null, \'{ck}\')">'
                f"</div>"
            )
        species_sections.append(
            f'<section class="species-card">'
            f'<div class="species-head">'
            f'<div><h2>{common}</h2><span class="sci">{sci}</span> · <span class="meta">{label} · {dur:.1f}s · 0–15 kHz · XC{html.escape(rec["xc_id"])}</span></div>'
            f'<audio controls preload="none" src="audio/{slug}.m4a"></audio>'
            f"</div>"
            f'<div class="compare-grid" style="grid-template-columns:repeat(3, minmax(0, 1fr));">{"".join(tiles)}</div>'
            f"</section>"
        )

    return (
        f'<div class="section-title">0 · Compression &amp; Bundle Size Summary (10-species benchmark)</div>'
        f'<div class="table-wrap"><table class="comp-table">'
        f'<thead><tr><th>Tier</th><th>Resolution</th><th>Quality Setting</th><th>Min</th><th>Avg / Species</th><th>Max</th><th>vs 4K q=88</th><th>79 Slot 1 Est.</th><th>585 UK Est.</th></tr></thead>'
        f'<tbody>{"".join(table_rows)}</tbody>'
        f'</table></div>'
        f'<div class="section-title">1 · Simulated Field Notes Grid (switch compression tier)</div>'
        f'<div class="tabs">{"".join(style_buttons)}</div>'
        f'<div class="app-grid">{"".join(grid_cards)}</div>'
        f'<div class="section-title">2 · Side-by-Side Compression Comparison per Species (click any to zoom 1:1)</div>'
        f'{"".join(species_sections)}'
    )


def _build_grid_and_cards(
    records: list[dict[str, Any]],
    keys: list[str],
    size_map: dict[tuple[str, str], int],
    *,
    tab_id: str,
    use_palette_label: bool,
    cols_css: str,
) -> str:
    style_buttons = []
    for k in keys:
        meta = STYLES[k]
        sizes = [size_map[(r["slug"], k)] / 1024.0 for r in records]
        avg_kb = sum(sizes) / max(1, len(sizes))
        btn_label = meta["palette_label"] if use_palette_label else meta["short"]
        swatch = (
            f'<span class="swatch" style="background:{meta["card_bg"]};border-color:{meta["accent"]};">'
            f'<span class="swatch-dot" style="background:{meta["accent"]};"></span></span>'
        )
        style_buttons.append(
            f'<button class="tab" data-tab="{tab_id}" data-style="{k}" '
            f'onclick="setTabStyle(\'{tab_id}\', \'{k}\')">'
            f'{swatch}<span class="t-title">{html.escape(btn_label)}</span>'
            f'<span class="t-meta">avg {avg_kb:.1f} KB</span>'
            f"</button>"
        )

    grid_cards = []
    for rec in records:
        slug = rec["slug"]
        common = html.escape(rec["common"])
        sci = html.escape(rec["sci"])
        grid_cards.append(
            f'<div class="app-tile" data-tab="{tab_id}">'
            f'<img class="app-img" data-tab="{tab_id}" data-slug="{slug}" src="{keys[0]}/{slug}.webp" alt="{common}" '
            f'onclick="openLightbox(this.src, \'{common}\', \'{sci}\', activeLabel(\'{tab_id}\'), \'audio/{slug}.m4a\', \'{tab_id}\')">'
            f'<div class="app-label"><button class="play-mini" onclick="playMini(\'audio/{slug}.m4a\', this)">▶</button><span>{common}</span></div>'
            f"</div>"
        )

    species_sections = []
    for rec in records:
        slug = rec["slug"]
        common = html.escape(rec["common"])
        sci = html.escape(rec["sci"])
        label = html.escape(rec["label"])
        dur = rec["duration_sec"]
        tiles = []
        for k in keys:
            meta = STYLES[k]
            kb = size_map[(slug, k)] / 1024.0
            rel = f"{k}/{slug}.webp"
            tile_title = (
                f'{meta["palette_label"]} · {meta["desc"]}'
                if use_palette_label
                else meta["title"]
            )
            tiles.append(
                f'<div class="style-tile" style="background:{meta["card_bg"]};'
                f'color:{"#efe9d8" if meta["dark"] else "#2a241c"};'
                f'border-color:{"rgba(239,233,216,.14)" if meta["dark"] else "rgba(42,36,28,.26)"};">'
                f'<div class="tile-head" style="color:{"#c7bca8" if meta["dark"] else "#4d4234"};">'
                f'<span>{html.escape(tile_title)}</span><span>{kb:.1f} KB · 2048×640</span></div>'
                f'<img src="{rel}" alt="{common} {k}" loading="lazy" '
                f'onclick="openLightbox(\'{rel}\', \'{common}\', \'{sci}\', \'{html.escape(tile_title)}\', \'audio/{slug}.m4a\', null, \'{k}\')">'
                f"</div>"
            )
        species_sections.append(
            f'<section class="species-card">'
            f'<div class="species-head">'
            f'<div><h2>{common}</h2><span class="sci">{sci}</span> · <span class="meta">{label} · {dur:.1f}s · 0–15 kHz · XC{html.escape(rec["xc_id"])}</span></div>'
            f'<audio controls preload="none" src="audio/{slug}.m4a"></audio>'
            f"</div>"
            f'<div class="compare-grid" style="grid-template-columns:{cols_css};">{"".join(tiles)}</div>'
            f"</section>"
        )

    return (
        f'<div class="section-title">1 · Simulated Field Notes Grid (switch style)</div>'
        f'<div class="tabs">{"".join(style_buttons)}</div>'
        f'<div class="app-grid">{"".join(grid_cards)}</div>'
        f'<div class="section-title">2 · Side-by-Side 2K Comparison per Species</div>'
        f'{"".join(species_sections)}'
    )


def build_preview_html(
    preview_dir: Path,
    records: list[dict[str, Any]],
    dsp_keys: list[str],
    palette_keys: list[str],
    comp_keys: list[str],
    size_map: dict[tuple[str, str], int],
) -> Path:
    """Write an interactive HTML comparison gallery with Compression (6x), App Palettes (6x), and DSP Styles (4x)."""
    comp_panel = _build_compression_panel(records, comp_keys, size_map)
    palettes_panel = _build_grid_and_cards(
        records,
        palette_keys,
        size_map,
        tab_id="palettes",
        use_palette_label=True,
        cols_css="repeat(3, minmax(0, 1fr))",
    )
    dsp_panel = _build_grid_and_cards(
        records,
        dsp_keys,
        size_map,
        tab_id="dsp",
        use_palette_label=False,
        cols_css="repeat(2, minmax(0, 1fr))",
    )

    style_meta = {
        k: {
            "label": STYLES[k]["palette_label"],
            "title": STYLES[k]["title"],
            "cardBg": STYLES[k]["card_bg"],
            "accent": STYLES[k]["accent"],
            "dark": STYLES[k]["dark"],
        }
        for k in STYLES
    }
    for ck in comp_keys:
        t = COMPRESSION_TIERS[ck]
        style_meta[ck] = {
            "label": t["short"],
            "title": t["title"],
            "cardBg": "#000000",
            "accent": "#FFFFFF",
            "dark": True,
        }
    style_meta_json = json.dumps(style_meta)

    html_text = f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>Birdsongs 2K Sonograph Preview (0–15 kHz)</title>
<style>
  :root {{ --paper: #efe9d8; --ink: #2a241c; --muted: #706252; }}
  * {{ box-sizing: border-box; }}
  body {{ margin: 0; padding: 24px 28px 64px; background: #181511; color: var(--paper); font-family: Georgia, "Times New Roman", serif; }}
  header {{ display: flex; flex-wrap: wrap; align-items: baseline; justify-content: space-between; gap: 16px; border-bottom: 1px solid rgba(239,233,216,.18); padding-bottom: 16px; margin-bottom: 18px; }}
  h1 {{ margin: 0; font-size: 24px; font-weight: normal; }}
  .sub {{ color: #bfb49f; font-size: 14px; margin-top: 4px; }}
  .view-tabs {{ display: flex; gap: 10px; margin-bottom: 18px; }}
  .view-tab {{ background: #26211a; color: var(--paper); border: 1px solid rgba(239,233,216,.28); border-radius: 999px; padding: 9px 18px; cursor: pointer; font-family: inherit; font-size: 15px; }}
  .view-tab.active {{ background: var(--paper); color: var(--ink); border-color: var(--paper); font-weight: bold; }}
  .view-panel {{ display: none; }}
  .view-panel.active {{ display: block; }}
  .tabs {{ display: flex; flex-wrap: wrap; gap: 8px; margin-bottom: 18px; }}
  .tab {{ background: #26211a; color: var(--paper); border: 1px solid rgba(239,233,216,.24); border-radius: 8px; padding: 8px 12px; cursor: pointer; font-family: inherit; display: flex; gap: 8px; align-items: center; }}
  .tab.active {{ background: var(--paper); color: var(--ink); border-color: var(--paper); }}
  .swatch {{ width: 16px; height: 16px; border-radius: 999px; border: 1.5px solid; display: inline-flex; align-items: center; justify-content: center; flex-shrink: 0; }}
  .swatch-dot {{ width: 6px; height: 6px; border-radius: 999px; }}
  .t-meta {{ font-size: 12px; opacity: .75; }}
  .section-title {{ font-size: 16px; letter-spacing: .04em; text-transform: uppercase; color: #c7bca8; margin: 24px 0 12px; }}
  .app-grid {{ display: grid; grid-template-columns: repeat(auto-fill, minmax(260px, 1fr)); gap: 14px; background: var(--paper); padding: 18px; border-radius: 12px; }}
  .app-tile {{ background: var(--ink); border-radius: 10px; padding: 8px; display: flex; flex-direction: column; gap: 6px; transition: background .15s ease; }}
  .app-tile img {{ width: 100%; aspect-ratio: 3.2 / 1; object-fit: contain; border-radius: 6px; cursor: zoom-in; }}
  .app-label {{ display: flex; align-items: center; justify-content: center; gap: 6px; font-size: 14px; color: var(--paper); }}
  .play-mini {{ background: transparent; border: none; color: inherit; cursor: pointer; font-size: 12px; padding: 2px 4px; }}
  .species-card {{ background: #211d17; border: 1px solid rgba(239,233,216,.14); border-radius: 12px; padding: 16px; margin-bottom: 18px; }}
  .species-head {{ display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 12px; margin-bottom: 12px; }}
  .species-head h2 {{ margin: 0; font-size: 20px; font-weight: normal; display: inline; margin-right: 10px; }}
  .sci {{ font-style: italic; color: #cfc4b0; }}
  .meta {{ font-size: 13px; color: #a79a84; }}
  audio {{ height: 32px; }}
  .compare-grid {{ display: grid; gap: 12px; }}
  @media (max-width: 1100px) {{ .compare-grid {{ grid-template-columns: repeat(2, minmax(0, 1fr)) !important; }} }}
  @media (max-width: 720px) {{ .compare-grid {{ grid-template-columns: 1fr !important; }} }}
  .style-tile {{ border: 1px solid rgba(239,233,216,.12); border-radius: 8px; padding: 8px; }}
  .tile-head {{ display: flex; justify-content: space-between; gap: 8px; font-size: 11.5px; margin-bottom: 6px; }}
  .style-tile img {{ width: 100%; height: auto; display: block; border-radius: 4px; cursor: zoom-in; }}
  .table-wrap {{ overflow-x: auto; background: #211d17; border: 1px solid rgba(239,233,216,.14); border-radius: 12px; padding: 10px 14px; }}
  .comp-table {{ width: 100%; border-collapse: collapse; font-size: 13.5px; }}
  .comp-table th, .comp-table td {{ padding: 8px 10px; text-align: left; border-bottom: 1px solid rgba(239,233,216,.1); white-space: nowrap; }}
  .comp-table th {{ color: #bfb49f; font-weight: normal; font-size: 12px; text-transform: uppercase; letter-spacing: .04em; }}
  .comp-table tr:last-child td {{ border-bottom: none; }}
  .comp-table code {{ background: rgba(239,233,216,.08); padding: 2px 6px; border-radius: 4px; font-size: 12px; }}
  .lightbox {{ position: fixed; inset: 0; background: rgba(12,10,8,.95); display: none; flex-direction: column; padding: 24px; z-index: 99; }}
  .lightbox.open {{ display: flex; }}
  .lb-top {{ display: flex; justify-content: space-between; align-items: center; margin-bottom: 12px; }}
  .lb-img-wrap {{ flex: 1; display: flex; align-items: center; justify-content: center; overflow: auto; }}
  .lb-img-wrap img {{ max-width: 100%; max-height: 100%; border-radius: 8px; border: 1px solid rgba(239,233,216,.2); }}
  .lb-img-wrap.actual {{ align-items: flex-start; justify-content: flex-start; }}
  .lb-img-wrap.actual img {{ max-width: none; max-height: none; }}
  .lb-zoom {{ background: transparent; border: 1px solid rgba(239,233,216,.3); color: inherit; border-radius: 999px; padding: 6px 12px; font-family: inherit; font-size: 13px; cursor: pointer; }}
  .lb-zoom.active {{ background: var(--paper); color: var(--ink); border-color: var(--paper); }}
  .lb-close {{ background: transparent; border: 1px solid rgba(239,233,216,.3); color: inherit; border-radius: 999px; width: 34px; height: 34px; font-size: 18px; cursor: pointer; }}
</style>
</head>
<body>
<header>
  <div>
    <h1>Birdsongs.ai · Sonograph Preview ({len(records)} UK Species)</h1>
    <div class="sub">STFT Hann · 0–15 kHz · Pure White on Black (#FFFFFF / #000000) + App Palettes · Click any sonograph for zoom + 1:1 pixel inspection</div>
  </div>
</header>

<div class="view-tabs">
  <button class="view-tab active" data-view="comp" onclick="setActiveView('comp')">WebP Compression (6×)</button>
  <button class="view-tab" data-view="palettes" onclick="setActiveView('palettes')">App Palettes (6×)</button>
  <button class="view-tab" data-view="dsp" onclick="setActiveView('dsp')">DSP Styles (4×)</button>
</div>

<div id="panel-comp" class="view-panel active">{comp_panel}</div>
<div id="panel-palettes" class="view-panel">{palettes_panel}</div>
<div id="panel-dsp" class="view-panel">{dsp_panel}</div>

<div id="lightbox" class="lightbox" onclick="if(event.target===this) closeLightbox()">
  <div class="lb-top">
    <div><strong id="lbTitle"></strong> · <span id="lbSci" class="sci"></span> · <span id="lbStyle" class="meta"></span></div>
    <div style="display:flex;gap:12px;align-items:center;">
      <button id="lbZoomBtn" class="lb-zoom" onclick="toggleActualPixels()">1:1 Actual Pixels</button>
      <audio id="lbAudio" controls></audio>
      <button class="lb-close" onclick="closeLightbox()">✕</button>
    </div>
  </div>
  <div id="lbImgWrap" class="lb-img-wrap"><img id="lbImg" src="" alt=""></div>
</div>

<script>
const STYLE_META = {style_meta_json};
const tabActiveStyle = {{ comp: "{comp_keys[0]}", palettes: "{palette_keys[0]}", dsp: "{dsp_keys[0]}" }};
let miniAudio = null;
let actualPixels = false;

function toggleActualPixels() {{
  actualPixels = !actualPixels;
  document.getElementById('lbImgWrap').classList.toggle('actual', actualPixels);
  document.getElementById('lbZoomBtn').classList.toggle('active', actualPixels);
}}

function setActiveView(viewId) {{
  document.querySelectorAll('.view-tab').forEach(b => b.classList.toggle('active', b.dataset.view === viewId));
  document.querySelectorAll('.view-panel').forEach(p => p.classList.toggle('active', p.id === 'panel-' + viewId));
}}

function activeLabel(tabId) {{
  const sk = tabActiveStyle[tabId];
  return (STYLE_META[sk] && STYLE_META[sk].title) || sk;
}}

function setTabStyle(tabId, sk) {{
  tabActiveStyle[tabId] = sk;
  const meta = STYLE_META[sk];
  document.querySelectorAll('.tab[data-tab="' + tabId + '"]').forEach(el => el.classList.toggle('active', el.dataset.style === sk));
  document.querySelectorAll('.app-img[data-tab="' + tabId + '"]').forEach(img => {{
    img.src = sk + '/' + img.dataset.slug + '.webp';
  }});
  document.querySelectorAll('.app-tile[data-tab="' + tabId + '"]').forEach(tile => {{
    if (!meta) return;
    tile.style.background = meta.cardBg;
    tile.style.color = meta.dark ? '#efe9d8' : '#2a241c';
    tile.style.border = meta.dark ? 'none' : '1px solid rgba(42,36,28,.25)';
    const lbl = tile.querySelector('.app-label');
    if (lbl) lbl.style.color = meta.dark ? '#efe9d8' : '#2a241c';
  }});
}}
setTabStyle('comp', tabActiveStyle.comp);
setTabStyle('palettes', tabActiveStyle.palettes);
setTabStyle('dsp', tabActiveStyle.dsp);

function playMini(src, btn) {{
  if (miniAudio) {{ miniAudio.pause(); miniAudio = null; document.querySelectorAll('.play-mini').forEach(b => b.textContent = '▶'); }}
  miniAudio = new Audio(src);
  btn.textContent = '■';
  miniAudio.onended = () => {{ btn.textContent = '▶'; }};
  miniAudio.play();
}}

function openLightbox(src, common, sci, styleName, audioSrc, tabId, explicitStyleKey) {{
  const sk = explicitStyleKey || (tabId ? tabActiveStyle[tabId] : 'pure_clean');
  const meta = STYLE_META[sk] || {{ cardBg: '#0c0a08', dark: true }};
  const lb = document.getElementById('lightbox');
  lb.style.background = meta.dark ? meta.cardBg : '#efe9d8';
  lb.style.color = meta.dark ? '#efe9d8' : '#2a241c';
  document.getElementById('lbSci').style.color = meta.dark ? '#cfc4b0' : '#706252';
  document.getElementById('lbStyle').style.color = meta.dark ? '#a79a84' : '#706252';
  document.getElementById('lbImg').src = src;
  document.getElementById('lbTitle').textContent = common;
  document.getElementById('lbSci').textContent = sci;
  document.getElementById('lbStyle').textContent = styleName;
  document.getElementById('lbAudio').src = audioSrc;
  lb.classList.add('open');
}}

function closeLightbox() {{
  document.getElementById('lbAudio').pause();
  document.getElementById('lightbox').classList.remove('open');
}}
window.addEventListener('keydown', e => {{ if (e.key === 'Escape') closeLightbox(); }});
</script>
</body>
</html>
"""
    out_path = preview_dir / "preview.html"
    out_path.write_text(html_text, encoding="utf-8")
    return out_path


def _render_batch_item(
    task: tuple[str, str, str, str, str, str, float, str, str, str, int, int, int, int, int, int, int, int, bool]
) -> dict[str, Any]:
    """Worker to render one species' Slot 1 sonograph WebP atomically."""
    (
        slug,
        sci,
        common,
        taxon,
        xc_id,
        audio_path_str,
        duration_sec,
        species_dir_str,
        base_root_str,
        style,
        width,
        height,
        max_hz,
        nperseg,
        nfft,
        hop,
        quality,
        method,
        overwrite,
    ) = task
    out_name = "sonograph_slot1_4k.webp" if width >= 3000 else "sonograph_slot1_2k.webp"
    out_webp = Path(species_dir_str) / "processed" / out_name
    out_webp.parent.mkdir(parents=True, exist_ok=True)
    audio_path = Path(audio_path_str)
    base_root = Path(base_root_str)
    audio_rel = audio_path.relative_to(base_root).as_posix() if audio_path.is_relative_to(base_root) else audio_path.name
    sono_rel = out_webp.relative_to(base_root).as_posix() if out_webp.is_relative_to(base_root) else out_webp.name
    if not overwrite and out_webp.is_file() and out_webp.stat().st_size > 0:
        return {
            "slug": slug,
            "sci": sci,
            "common": common,
            "taxon": taxon,
            "xc_id": xc_id,
            "duration_sec": duration_sec,
            "audio_path": audio_rel,
            "sonograph_path": sono_rel,
            "bytes": out_webp.stat().st_size,
            "skipped": True,
        }
    samples = decode_audio_pcm(audio_path, sample_rate=48000)
    _, db = compute_db_spectrogram(
        samples,
        sample_rate=48000,
        nperseg=nperseg,
        hop=hop,
        nfft=nfft,
        max_hz=max_hz,
    )
    img = render_sonograph_image(db, style, width=width, height=height)
    tmp = out_webp.with_suffix(".webp.tmp")
    img.save(tmp, format="WEBP", quality=quality, method=method)
    tmp.replace(out_webp)
    return {
        "slug": slug,
        "sci": sci,
        "common": common,
        "taxon": taxon,
        "xc_id": xc_id,
        "duration_sec": duration_sec,
        "audio_path": audio_rel,
        "sonograph_path": sono_rel,
        "bytes": out_webp.stat().st_size,
        "skipped": False,
    }


def _bundle_uk_item(task: tuple[str, str, str, int, int, int, int]) -> dict[str, Any]:
    """Downscale one 4K sonograph master into a compact 2K bundle WebP."""
    slug, src_path_str, dst_path_str, width, height, quality, method = task
    src_path = Path(src_path_str)
    dst_path = Path(dst_path_str)
    dst_path.parent.mkdir(parents=True, exist_ok=True)
    with Image.open(src_path) as im:
        rgb = im.convert("RGB")
        if rgb.size != (width, height):
            rgb = rgb.resize((width, height), Image.Resampling.LANCZOS)
        tmp = dst_path.with_suffix(".webp.tmp")
        rgb.save(tmp, format="WEBP", quality=quality, method=method)
        tmp.replace(dst_path)
    return {"slug": slug, "bytes": dst_path.stat().st_size}


def run_bundle_pack(
    src_root: Path,
    bundle_dir: Path,
    label: str,
    width: int,
    height: int,
    quality: int,
    method: int,
    workers: int,
    relative_to_root: Path | None = None,
) -> int:
    """Export 4K masters under `src_root` into compact 2K bundle WebPs + manifest.json."""
    t0 = time.time()
    src_manifest_path = src_root / "sonographs_manifest.json"
    if not src_manifest_path.is_file():
        print(f"Missing 4K manifest: {src_manifest_path}", file=sys.stderr)
        return 1
    src_manifest = json.loads(src_manifest_path.read_text(encoding="utf-8"))
    src_species: dict[str, Any] = src_manifest.get("species") or {}
    if not src_species:
        print(f"No species in {src_manifest_path}", file=sys.stderr)
        return 1

    bundle_dir.mkdir(parents=True, exist_ok=True)
    tasks: list[tuple[str, str, str, int, int, int, int]] = []
    for slug in sorted(src_species):
        entry = src_species[slug]
        src_p = src_root / entry["sonograph_path"]
        if not src_p.is_file():
            print(f"Missing 4K master for {slug}: {src_p}", file=sys.stderr)
            return 1
        dst_p = bundle_dir / f"{slug}.webp"
        tasks.append((slug, str(src_p), str(dst_p), width, height, quality, method))

    results: dict[str, int] = {}
    failures: list[tuple[str, str]] = []
    done = 0
    total = len(tasks)
    if workers <= 1:
        for task in tasks:
            slug = task[0]
            try:
                res = _bundle_uk_item(task)
                results[slug] = res["bytes"]
            except Exception as exc:
                failures.append((slug, str(exc)))
            done += 1
            if done % 100 == 0 or done == total:
                print(f"Bundle progress: {done}/{total} ({time.time() - t0:.1f}s)", flush=True)
    else:
        with ProcessPoolExecutor(max_workers=workers) as pool:
            fut_to_slug = {pool.submit(_bundle_uk_item, task): task[0] for task in tasks}
            for fut in as_completed(fut_to_slug):
                slug = fut_to_slug[fut]
                try:
                    res = fut.result()
                    results[slug] = res["bytes"]
                except Exception as exc:
                    failures.append((slug, str(exc)))
                done += 1
                if done % 100 == 0 or done == total:
                    print(f"Bundle progress: {done}/{total} ({time.time() - t0:.1f}s)", flush=True)

    rel_prefix = bundle_dir.relative_to(relative_to_root).as_posix() if relative_to_root else None
    species_map = {
        slug: (f"{rel_prefix}/{slug}.webp" if rel_prefix else f"{slug}.webp")
        for slug in sorted(results)
    }
    manifest = {
        "version": 1,
        "pack": label,
        "width": width,
        "height": height,
        "quality": quality,
        "max_hz": int(src_manifest.get("max_hz") or 15000),
        "style": str(src_manifest.get("style") or "pure_clean"),
        "species_count": len(species_map),
        "species": species_map,
    }
    manifest_out = bundle_dir / "manifest.json"
    tmp_manifest = manifest_out.with_suffix(".json.tmp")
    tmp_manifest.write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    tmp_manifest.replace(manifest_out)

    sizes = list(results.values())
    total_bytes = sum(sizes)
    print(
        f"Bundled {len(sizes)} {label} sonographs ({width}x{height}, q={quality}, m={method}, failed={len(failures)}) "
        f"in {time.time() - t0:.2f}s"
    )
    if sizes:
        print(
            f"Sizes: min={min(sizes)/1024:.1f} KB, avg={sum(sizes)/len(sizes)/1024:.1f} KB, "
            f"max={max(sizes)/1024:.1f} KB, total={total_bytes/1024/1024:.2f} MB"
        )
    print(f"Manifest: {manifest_out}")
    if failures:
        print(f"Failures ({len(failures)}): {failures[:10]}", file=sys.stderr)
        return 1
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--species", help="Comma-separated species slugs (default: 10 diverse UK test species)")
    parser.add_argument("--all-uk", action="store_true", help="Render all curated UK species in data/raw/audio_v2 (excluding NonUK/)")
    parser.add_argument("--non-uk", action="store_true", help="Render curated NonUK species in data/raw/audio_v2/NonUK/")
    parser.add_argument("--bundle-uk", action="store_true", help="Downscale 4K UK masters into assets/sonographs/uk/ 2K WebPs")
    parser.add_argument("--bundle-non-uk", action="store_true", help="Downscale 4K NonUK masters into data/raw/audio_v2/NonUK/pack_2k/ downloadable pack")
    parser.add_argument("--bundle-dir", type=Path, default=None)
    parser.add_argument("--bundle-width", type=int, default=2048)
    parser.add_argument("--bundle-height", type=int, default=640)
    parser.add_argument("--bundle-quality", type=int, default=65)
    parser.add_argument("--bundle-method", type=int, default=6)
    parser.add_argument("--preview", action="store_true", help="Generate all 4 styles + preview.html + contact_sheet.png")
    parser.add_argument("--style", default="pure_clean", choices=list(STYLES.keys()), help="Style when not in --preview mode")
    parser.add_argument("--preview-dir", type=Path, default=DEFAULT_PREVIEW_DIR)
    parser.add_argument("--4k", dest="use_4k", action="store_true", help="Render at true 4K (3840x1200, nfft=4096, hop=64)")
    parser.add_argument("--max-hz", type=int, default=15000)
    parser.add_argument("--width", type=int, default=2048)
    parser.add_argument("--height", type=int, default=640)
    parser.add_argument("--quality", type=int, default=88)
    parser.add_argument("--method", type=int, default=None, help="WebP compression method 0..6 (default: 4 for batch 4K, 6 for preview)")
    parser.add_argument("--workers", type=int, default=min(8, os.cpu_count() or 4), help="Parallel worker processes for batch mode")
    parser.add_argument("--overwrite", action="store_true", help="Re-render even if destination WebP already exists")
    args = parser.parse_args()

    if args.bundle_uk:
        return run_bundle_pack(
            src_root=AUDIO_V2_DIR,
            bundle_dir=args.bundle_dir or (REPO_ROOT / "assets" / "sonographs" / "uk"),
            label="UK",
            width=args.bundle_width,
            height=args.bundle_height,
            quality=args.bundle_quality,
            method=args.bundle_method,
            workers=max(1, args.workers),
            relative_to_root=REPO_ROOT,
        )
    if args.bundle_non_uk:
        return run_bundle_pack(
            src_root=NON_UK_DIR,
            bundle_dir=args.bundle_dir or (NON_UK_DIR / "pack_2k"),
            label="NonUK",
            width=args.bundle_width,
            height=args.bundle_height,
            quality=args.bundle_quality,
            method=args.bundle_method,
            workers=max(1, args.workers),
            relative_to_root=None,
        )

    width = 3840 if args.use_4k else args.width
    height = 1200 if args.use_4k else args.height
    nperseg = 2048
    nfft = 4096 if args.use_4k else 2048
    hop = 64 if args.use_4k else 128
    method = args.method if args.method is not None else (6 if args.preview else 4)

    t0 = time.time()
    scan_root = NON_UK_DIR if args.non_uk else AUDIO_V2_DIR
    index = index_audio_v2(root=scan_root, exclude_non_uk=not args.non_uk)
    common_map = load_slot1_common_names()
    for slug, rec in index.items():
        if slug in common_map:
            rec["common"] = common_map[slug]

    if args.all_uk or args.non_uk:
        slugs = sorted(index.keys())
    elif args.species:
        slugs = [s.strip().lower() for s in args.species.split(",") if s.strip()]
    else:
        slugs = list(PREVIEW_10_SLUGS)

    missing = [s for s in slugs if s not in index]
    if missing:
        print(f"Missing slugs in audio_v2: {missing}", file=sys.stderr)
        return 1

    records = [index[s] for s in slugs]
    if args.preview:
        style_keys = list(STYLES.keys())
        args.preview_dir.mkdir(parents=True, exist_ok=True)
        audio_dir = args.preview_dir / "audio"
        audio_dir.mkdir(parents=True, exist_ok=True)
        for sk in style_keys + COMPRESSION_KEYS:
            (args.preview_dir / sk).mkdir(parents=True, exist_ok=True)

        size_map: dict[tuple[str, str], int] = {}
        for rec in records:
            slug = rec["slug"]
            dst_audio = audio_dir / f"{slug}.m4a"
            if args.overwrite or not dst_audio.is_file():
                shutil.copy2(rec["audio_path"], dst_audio)
            samples: np.ndarray | None = None

            # Render any missing 2K style/palette WebPs (or all if --overwrite)
            missing_styles = [
                sk for sk in style_keys
                if args.overwrite or not (args.preview_dir / sk / f"{slug}.webp").is_file()
            ]
            if missing_styles:
                samples = decode_audio_pcm(rec["audio_path"], sample_rate=48000)
                _, db_2k = compute_db_spectrogram(
                    samples, sample_rate=48000, nperseg=2048, hop=128, nfft=2048, max_hz=args.max_hz
                )
                for sk in missing_styles:
                    img = render_sonograph_image(db_2k, sk, width=2048, height=640)
                    out_webp = args.preview_dir / sk / f"{slug}.webp"
                    img.save(out_webp, format="WEBP", quality=args.quality, method=6)
            for sk in style_keys:
                size_map[(slug, sk)] = (args.preview_dir / sk / f"{slug}.webp").stat().st_size

            # Render all 6 compression tiers directly from fresh uncompressed 4K pure_clean master
            missing_comp = [
                ck for ck in COMPRESSION_KEYS
                if args.overwrite or not (args.preview_dir / ck / f"{slug}.webp").is_file()
            ]
            if missing_comp:
                if samples is None:
                    samples = decode_audio_pcm(rec["audio_path"], sample_rate=48000)
                _, db_4k = compute_db_spectrogram(
                    samples, sample_rate=48000, nperseg=2048, hop=64, nfft=4096, max_hz=args.max_hz
                )
                master_4k = render_sonograph_image(db_4k, "pure_clean", width=3840, height=1200)
                master_2k: Image.Image | None = None
                for ck in missing_comp:
                    t = COMPRESSION_TIERS[ck]
                    if t["width"] == 3840 and t["height"] == 1200:
                        src_img = master_4k
                    else:
                        if master_2k is None:
                            master_2k = master_4k.resize((t["width"], t["height"]), Image.Resampling.LANCZOS)
                        src_img = master_2k
                    out_webp = args.preview_dir / ck / f"{slug}.webp"
                    src_img.save(out_webp, format="WEBP", quality=t["quality"], method=t["method"])
            for ck in COMPRESSION_KEYS:
                size_map[(slug, ck)] = (args.preview_dir / ck / f"{slug}.webp").stat().st_size

        sheet_path = build_contact_sheet(args.preview_dir, records, DSP_STYLE_KEYS)
        palette_sheet_path = build_contact_sheet(
            args.preview_dir,
            records,
            APP_PALETTE_KEYS,
            pick_slugs=["strix-aluco", "regulus-regulus", "erithacus-rubecula"],
            filename="contact_sheet_palettes.png",
            use_palette_label=True,
        )
        comp_sheet_path = build_compression_contact_sheet(args.preview_dir, records, COMPRESSION_KEYS, size_map)
        html_path = build_preview_html(
            args.preview_dir, records, DSP_STYLE_KEYS, APP_PALETTE_KEYS, COMPRESSION_KEYS, size_map
        )
        print(f"Compression tiers ({len(records)} species, pure_clean WebP):")
        for ck in COMPRESSION_KEYS:
            t = COMPRESSION_TIERS[ck]
            vals = [size_map[(r["slug"], ck)] / 1024.0 for r in records]
            avg_kb = sum(vals) / len(vals)
            print(
                f"  {ck:12s} ({t['res']} {t['setting']:15s}): "
                f"min={min(vals):5.1f} KB  avg={avg_kb:5.1f} KB  max={max(vals):5.1f} KB  "
                f"| 79={avg_kb*79/1024:5.1f} MB  585={avg_kb*585/1024:5.1f} MB"
            )
        print(f"Preview HTML             : {html_path}")
        print(f"Compression Contact sheet: {comp_sheet_path}")
        return 0

    # Batch render into data/raw/audio_v2/.../processed/sonograph_slot1_{4k|2k}.webp
    tasks = [
        (
            rec["slug"],
            rec["sci"],
            rec["common"],
            rec["taxon"],
            rec["xc_id"],
            str(rec["audio_path"]),
            float(rec["duration_sec"]),
            str(rec["species_dir"]),
            str(scan_root),
            args.style,
            width,
            height,
            args.max_hz,
            nperseg,
            nfft,
            hop,
            args.quality,
            method,
            args.overwrite,
        )
        for rec in records
    ]
    results: dict[str, dict[str, Any]] = {}
    failures: list[tuple[str, str]] = []
    done = 0
    total = len(tasks)
    workers = max(1, args.workers)

    if workers == 1:
        for task in tasks:
            slug = task[0]
            try:
                res = _render_batch_item(task)
                results[slug] = res
            except Exception as exc:
                failures.append((slug, str(exc)))
            done += 1
            if done % 50 == 0 or done == total:
                print(f"Progress: {done}/{total} ({time.time() - t0:.1f}s)", flush=True)
    else:
        with ProcessPoolExecutor(max_workers=workers) as pool:
            fut_to_slug = {pool.submit(_render_batch_item, task): task[0] for task in tasks}
            for fut in as_completed(fut_to_slug):
                slug = fut_to_slug[fut]
                try:
                    results[slug] = fut.result()
                except Exception as exc:
                    failures.append((slug, str(exc)))
                done += 1
                if done % 50 == 0 or done == total:
                    print(f"Progress: {done}/{total} ({time.time() - t0:.1f}s)", flush=True)

    species_manifest: dict[str, Any] = {}
    sizes: list[int] = []
    skipped_count = 0
    for slug in sorted(results):
        item = results[slug]
        sizes.append(item["bytes"])
        if item.get("skipped"):
            skipped_count += 1
        species_manifest[slug] = {
            "sci": item["sci"],
            "common": item["common"],
            "taxon": item["taxon"],
            "xc_id": item["xc_id"],
            "duration_sec": item["duration_sec"],
            "audio_path": item["audio_path"],
            "sonograph_path": item["sonograph_path"],
            "bytes": item["bytes"],
        }

    total_bytes = sum(sizes)
    manifest_payload = {
        "version": 1,
        "generated_at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "style": args.style,
        "format": "webp",
        "quality": args.quality,
        "method": method,
        "width": width,
        "height": height,
        "max_hz": args.max_hz,
        "nperseg": nperseg,
        "nfft": nfft,
        "hop": hop,
        "species_count": len(species_manifest),
        "total_bytes": total_bytes,
        "species": species_manifest,
    }
    manifest_path = scan_root / "sonographs_manifest.json"
    tmp_manifest = manifest_path.with_suffix(".json.tmp")
    tmp_manifest.write_text(json.dumps(manifest_payload, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    tmp_manifest.replace(manifest_path)

    elapsed = time.time() - t0
    if sizes:
        print(
            f"Rendered {len(sizes)} sonographs ({args.style}, {width}x{height}, q={args.quality}, "
            f"skipped={skipped_count}, failed={len(failures)}) in {elapsed:.2f}s"
        )
        print(
            f"Sizes: min={min(sizes)/1024:.1f} KB, avg={sum(sizes)/len(sizes)/1024:.1f} KB, "
            f"max={max(sizes)/1024:.1f} KB, total={total_bytes/1024/1024:.2f} MB"
        )
    print(f"Manifest: {manifest_path}")
    if failures:
        print(f"Failures ({len(failures)}): {failures[:10]}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
