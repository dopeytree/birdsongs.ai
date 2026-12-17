#!/usr/bin/env python3
"""5-Stage Automated Reference Audio QA Pipeline for birdsongs.ai.

Stage 1: Harvest A/B solo candidates from Xeno-canto API v3 + RSPB XC IDs.
Stage 2: Fast DSP acoustic cleanliness scoring via ffmpeg + numpy/scipy.
Stage 3: Local ONNX verification (BirdNET+ V3.0 Global 10K + Silero VAD v5)
         for species purity, speech rejection, and best 6-9s window slicing.
Stage 4: Rank & select Slot 1 (Song/Primary) + Slot 2 (Call/Alarm/Flight/Secondary)
         saving full candidate provenance into `data/raw/audio/curated_audio.jsonl`.

Note: NEVER hardcodes API keys. Reads `XENO_CANTO_API_KEY` from environment or `.env`.
"""

from __future__ import annotations

import argparse
import csv
import http.client
import json
import math
import os
import re
import shutil
import sqlite3
import ssl
import subprocess
import sys
import time
import urllib.parse
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

import numpy as np
from scipy import signal

LOW_PITCH_ORDERS = {"Strigiformes", "Columbiformes", "Galliformes", "Anseriformes"}
LOW_PITCH_GENERA = {"Botaurus"}

NON_BIO_FIRST_WORDS = {
    "Human", "Noise", "Environmental", "Engine", "Power", "Vehicle", "Gunshot",
    "Fireworks", "Siren", "Dog", "Motor", "Music", "Speech", "Traffic", "Wind",
    "Rain", "Water", "Silence", "Alarm", "Bell", "Clock", "Horn", "Mechanical",
    "Tools", "Domestic", "Livestock",
}

XC_SYNONYM_FALLBACKS: dict[str, list[str]] = {
    "Lagopus scotica": ["Lagopus lagopus"],
    "Cecropis rufula": ["Cecropis daurica"],
    "Melophus melanocephalus": ["Emberiza melanocephala"],
    "Granativora melanocephala": ["Emberiza melanocephala"],
    "Schoeniclus aureolus": ["Emberiza aureola"],
    "Schoeniclus rutilus": ["Emberiza rutila"],
    "Anthus japonicus": ["Anthus rubescens"],
    "Saxicola torquatus": ["Saxicola rubicola"],
}

EUROPE_PRIORITY_COUNTRIES = {
    "United Kingdom",
    "Ireland",
    "Netherlands",
    "Belgium",
    "France",
    "Germany",
    "Denmark",
    "Sweden",
    "Norway",
    "Finland",
    "Poland",
    "Spain",
    "Switzerland",
    "Austria",
    "Czech Republic",
    "Estonia",
}

BAD_REMARKS_RE = re.compile(
    r"\b(?:noisy|distant|faint|wind|rain|traffic|road|airplane|plane|car|poor|background|uncertain)\b",
    re.I,
)
RSPB_XC_ID_RE = re.compile(r"xeno-canto\.org/(\d+)")
USER_AGENT = "birdsongs.ai-audio-qa/1.0 (+https://github.com/dopeytree/birdsongs.ai)"

COUNTRY_TO_ISO2 = {
    "united kingdom": "GB",
    "uk": "GB",
    "great britain": "GB",
    "england": "GB",
    "scotland": "GB",
    "wales": "GB",
    "northern ireland": "GB",
    "ireland": "IE",
    "netherlands": "NL",
    "the netherlands": "NL",
    "belgium": "BE",
    "france": "FR",
    "germany": "DE",
    "denmark": "DK",
    "sweden": "SE",
    "norway": "NO",
    "finland": "FI",
    "poland": "PL",
    "spain": "ES",
    "portugal": "PT",
    "italy": "IT",
    "switzerland": "CH",
    "austria": "AT",
    "czech republic": "CZ",
    "czechia": "CZ",
    "slovakia": "SK",
    "hungary": "HU",
    "estonia": "EE",
    "latvia": "LV",
    "lithuania": "LT",
    "romania": "RO",
    "bulgaria": "BG",
    "greece": "GR",
    "croatia": "HR",
    "slovenia": "SI",
    "ukraine": "UA",
    "belarus": "BY",
    "russia": "RU",
    "russian federation": "RU",
    "iceland": "IS",
    "luxembourg": "LU",
    "turkey": "TR",
    "morocco": "MA",
    "united states": "US",
    "usa": "US",
    "canada": "CA",
    "mexico": "MX",
    "brazil": "BR",
    "argentina": "AR",
    "australia": "AU",
    "new zealand": "NZ",
    "japan": "JP",
    "china": "CN",
    "india": "IN",
    "south africa": "ZA",
    "kazakhstan": "KZ",
    "mongolia": "MN",
}


def utc_now_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def slug_token(s: str | None) -> str:
    tok = re.sub(r"[^a-z0-9]+", "-", (s or "").strip().lower()).strip("-")
    return tok or "unknown"


def country_to_iso2(country: str | None) -> str:
    raw = (country or "").strip()
    if not raw:
        return "XX"
    hit = COUNTRY_TO_ISO2.get(raw.lower())
    if hit:
        return hit
    ascii_letters = re.sub(r"[^A-Za-z]", "", raw).upper()
    return ascii_letters[:2] if len(ascii_letters) >= 2 else "XX"


def country_from_location(location: str | None) -> str:
    loc = (location or "").strip()
    if not loc:
        return ""
    if "," in loc:
        return loc.rsplit(",", 1)[-1].strip()
    return loc


def species_audio_dir(audio_root: Path, cls: str | None, order_name: str | None, family: str | None, sci: str) -> Path:
    return (
        audio_root
        / slug_token(cls or "aves")
        / slug_token(order_name)
        / slug_token(family)
        / slug_token(sci)
    )


def media_tag(cid: str) -> str:
    s = str(cid or "").strip()
    return f"XC{s}" if s.isdigit() else s


def candidate_filename(xc_id: str, label: str, country_code: str) -> str:
    return f"{media_tag(xc_id)}_{slug_token(label)}_{country_code}.mp3"


def processed_filename(xc_id: str, slot: int, label: str, country_code: str) -> str:
    return f"{media_tag(xc_id)}_slot{slot}_{slug_token(label)}_{country_code}.m4a"


def load_api_key(repo_root: Path) -> str:
    key = os.environ.get("XENO_CANTO_API_KEY", "").strip()
    if key:
        return key
    env_file = repo_root / ".env"
    if env_file.exists():
        for ln in env_file.read_text(encoding="utf-8", errors="replace").splitlines():
            ln = ln.strip()
            if not ln or ln.startswith("#") or "=" not in ln:
                continue
            k, v = ln.split("=", 1)
            if k.strip() == "XENO_CANTO_API_KEY":
                return v.strip().strip('"').strip("'")
    raise RuntimeError("XENO_CANTO_API_KEY not found in environment or .env")


def parse_duration_sec(raw: str | None) -> float:
    if not raw:
        return 0.0
    s = str(raw).strip()
    parts = s.split(":")
    try:
        if len(parts) == 2:
            return int(parts[0]) * 60 + float(parts[1])
        if len(parts) == 3:
            return int(parts[0]) * 3600 + int(parts[1]) * 60 + float(parts[2])
        return float(s)
    except ValueError:
        return 0.0


def parse_smp(raw: Any) -> int:
    try:
        return int(str(raw).strip())
    except Exception:
        return 0


def infer_label(raw_type: str) -> str:
    low = (raw_type or "").lower()
    if re.search(r"\bsong\b|\bsinging\b|\bsubsong\b|\bduet\b|\bhoot\b", low):
        return "Song"
    if "alarm" in low:
        return "Alarm call"
    if "flight" in low:
        return "Flight call"
    if "drum" in low:
        return "Drumming"
    if "begging" in low:
        return "Begging call"
    if re.search(r"\bcall\b|\bchatter\b|\bscold\b|\bwing", low):
        return "Call"
    return "Recording"


def is_primary_song(raw_type: str) -> bool:
    return infer_label(raw_type) == "Song"


def is_secondary_vocal(raw_type: str) -> bool:
    lbl = infer_label(raw_type)
    return lbl in ("Alarm call", "Flight call", "Call", "Begging call", "Drumming")


def is_non_nd_license(lic_url: str) -> bool:
    low = (lic_url or "").lower()
    return "creativecommons.org" in low and "-nd" not in low


def metadata_prerank(rec: dict[str, Any], *, is_rspb: bool = False) -> float:
    q = str(rec.get("q") or "").strip().upper()
    also = rec.get("also") or []
    dur = parse_duration_sec(rec.get("length"))
    smp = parse_smp(rec.get("smp"))
    cnt = str(rec.get("cnt") or "").strip()
    rmk = str(rec.get("rmk") or "")
    lic = str(rec.get("lic") or "")
    playback = str(rec.get("playback-used") or "").strip().lower()

    score = 0.0
    if q == "A":
        score += 40.0
    elif q == "B":
        score += 18.0
    elif q == "C":
        score += 2.0

    if not also:
        score += 30.0
    else:
        score -= 12.0 * min(len(also), 4)

    if playback == "yes":
        score -= 25.0

    if 5.0 <= dur <= 45.0:
        score += 12.0
    elif 3.0 <= dur <= 90.0:
        score += 6.0

    if cnt in EUROPE_PRIORITY_COUNTRIES:
        score += 10.0

    if smp >= 44100:
        score += 6.0
    elif smp >= 32000:
        score += 3.0

    if is_non_nd_license(lic):
        score += 5.0

    if BAD_REMARKS_RE.search(rmk):
        score -= 25.0

    if is_rspb:
        score += 4.0

    return score


def xc_query(api_key: str, query: str) -> list[dict[str, Any]]:
    params = urllib.parse.urlencode({"query": query, "key": api_key, "per_page": "50"})
    url = f"https://xeno-canto.org/api/3/recordings?{params}"
    for attempt in range(4):
        res = subprocess.run(
            ["curl", "-4", "-sS", "--fail", "--connect-timeout", "10", "--max-time", "25", "-A", USER_AGENT, "-H", "Accept: application/json", url],
            capture_output=True,
            check=False,
        )
        if res.returncode == 0 and res.stdout:
            try:
                payload = json.loads(res.stdout.decode("utf-8"))
                recs = payload.get("recordings")
                return recs if isinstance(recs, list) else []
            except json.JSONDecodeError as exc:
                err_msg = f"JSON decode error: {exc}"
        else:
            err_msg = res.stderr.decode("utf-8", errors="replace").strip() or f"curl exit {res.returncode}"
        if attempt == 3:
            print(f"[xc_query] Warning after retries for {query!r}: {err_msg}", file=sys.stderr, flush=True)
            return []
        time.sleep(1.5 * (2**attempt))
    return []


def _curl_json(url: str) -> dict[str, Any] | None:
    res = subprocess.run(
        ["curl", "-4", "-sSL", "--fail", "--connect-timeout", "10", "--max-time", "20", "-A", USER_AGENT, "-H", "Accept: application/json", url],
        capture_output=True,
        check=False,
    )
    if res.returncode != 0 or not res.stdout:
        return None
    try:
        data = json.loads(res.stdout.decode("utf-8", errors="replace"))
        return data if isinstance(data, dict) else None
    except json.JSONDecodeError:
        return None


def inat_query(sci_names: list[str], *, max_recs: int = 12) -> list[dict[str, Any]]:
    """Fallback 1: Query iNaturalist observations with sounds (research grade first, then any grade)."""
    out: list[dict[str, Any]] = []
    seen: set[str] = set()
    for grade in ("research", "any"):
        for q_sci in sci_names:
            params: dict[str, str] = {"taxon_name": q_sci, "sounds": "true", "per_page": "15"}
            if grade == "research":
                params["quality_grade"] = "research"
            data = _curl_json("https://api.inaturalist.org/v1/observations?" + urllib.parse.urlencode(params))
            if not data:
                continue
            for obs in data.get("results") or []:
                obs_uri = str(obs.get("uri") or f"https://www.inaturalist.org/observations/{obs.get('id')}").strip()
                place = str(obs.get("place_guess") or "").strip()
                user = ((obs.get("user") or {}).get("name") or (obs.get("user") or {}).get("login") or "").strip()
                cnt = country_from_location(place)
                for snd in obs.get("sounds") or []:
                    sid = str(snd.get("id") or "").strip()
                    furl = str(snd.get("file_url") or "").strip()
                    if not sid or not furl or sid in seen:
                        continue
                    seen.add(sid)
                    lic = str(snd.get("license_url") or (f"https://creativecommons.org/licenses/{snd['license_code']}/4.0/" if snd.get("license_code") else "")).strip()
                    out.append({
                        "id": f"INAT{sid}",
                        "source": "iNaturalist",
                        "file": furl,
                        "url": obs_uri,
                        "rec": user,
                        "cnt": cnt,
                        "loc": place,
                        "lic": lic,
                        "q": "B" if grade == "research" else "C",
                        "type": "recording",
                        "also": [],
                        "length": "15",
                        "smp": 44100,
                    })
                    if len(out) >= max_recs:
                        return out
        if out:
            break
    return out


def commons_audio_query(sci_names: list[str], common: str | None, *, max_recs: int = 8) -> list[dict[str, Any]]:
    """Fallback 2: Query Wikimedia Commons audio files matching scientific or common name."""
    out: list[dict[str, Any]] = []
    seen: set[str] = set()
    queries = list(dict.fromkeys([*sci_names, *([common] if common else [])]))
    for q_term in queries[:3]:
        s_data = _curl_json(
            "https://commons.wikimedia.org/w/api.php?"
            + urllib.parse.urlencode({
                "action": "query",
                "list": "search",
                "srnamespace": "6",
                "srsearch": f'"{q_term}" filetype:audio',
                "srlimit": "10",
                "format": "json",
            })
        )
        hits = ((s_data or {}).get("query") or {}).get("search") or []
        titles = [h.get("title") for h in hits if h.get("title")]
        if not titles:
            continue
        info = _curl_json(
            "https://commons.wikimedia.org/w/api.php?"
            + urllib.parse.urlencode({
                "action": "query",
                "titles": "|".join(titles[:10]),
                "prop": "imageinfo",
                "iiprop": "url|extmetadata|mime|size",
                "format": "json",
            })
        )
        pages = ((info or {}).get("query") or {}).get("pages") or {}
        for pid, page in pages.items():
            iis = page.get("imageinfo") or []
            if not iis:
                continue
            ii = iis[0]
            mime = str(ii.get("mime") or "").lower()
            furl = str(ii.get("url") or "").strip()
            if not furl or ("audio" not in mime and "ogg" not in mime and "flac" not in mime):
                continue
            cid = f"WC{pid}"
            if cid in seen:
                continue
            seen.add(cid)
            ext = ii.get("extmetadata") or {}
            artist_raw = str((ext.get("Artist") or {}).get("value") or "").strip()
            artist = re.sub(r"<[^>]+>", "", artist_raw).strip()
            lic_url = str((ext.get("LicenseUrl") or {}).get("value") or (ext.get("LicenseShortName") or {}).get("value") or "").strip()
            out.append({
                "id": cid,
                "source": "Wikimedia Commons",
                "file": furl,
                "url": str(ii.get("descriptionurl") or f"https://commons.wikimedia.org/?curid={pid}").strip(),
                "rec": artist,
                "cnt": "",
                "loc": "Wikimedia Commons",
                "lic": lic_url,
                "q": "B",
                "type": "recording",
                "also": [],
                "length": "15",
                "smp": 44100,
            })
            if len(out) >= max_recs:
                return out
    return out


def gbif_audio_query(sci_names: list[str], *, max_recs: int = 10) -> list[dict[str, Any]]:
    """Fallback 3: Query GBIF occurrences with mediaType=Sound."""
    out: list[dict[str, Any]] = []
    seen: set[str] = set()
    for q_sci in sci_names:
        data = _curl_json(
            "https://api.gbif.org/v1/occurrence/search?"
            + urllib.parse.urlencode({"scientificName": q_sci, "mediaType": "Sound", "limit": "15"})
        )
        if not data:
            continue
        for occ in data.get("results") or []:
            key = str(occ.get("key") or "").strip()
            cnt = str(occ.get("country") or "").strip()
            loc = ", ".join(p for p in (str(occ.get("locality") or "").strip(), cnt) if p)
            rec_by = str(occ.get("recordedBy") or occ.get("rightsHolder") or "").strip()
            for idx_m, m in enumerate(occ.get("media") or []):
                if str(m.get("type") or "").lower() != "sound":
                    continue
                furl = str(m.get("identifier") or "").strip()
                if not furl or not furl.startswith("http"):
                    continue
                cid = f"GBIF{key}_{idx_m}"
                if cid in seen or furl in seen:
                    continue
                seen.add(cid)
                seen.add(furl)
                out.append({
                    "id": cid,
                    "source": "GBIF",
                    "file": furl,
                    "url": f"https://www.gbif.org/occurrence/{key}",
                    "rec": str(m.get("creator") or rec_by or "").strip(),
                    "cnt": cnt,
                    "loc": loc,
                    "lic": str(m.get("license") or occ.get("license") or "").strip(),
                    "q": "B",
                    "type": "recording",
                    "also": [],
                    "length": "15",
                    "smp": 44100,
                })
                if len(out) >= max_recs:
                    return out
        if out:
            break
    return out


def download_audio(url: str, dest: Path) -> bool:
    if dest.exists() and dest.stat().st_size > 2048:
        if probe_duration(dest) > 0.5:
            return True
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_name(f".{dest.name}.part")
    for attempt in range(3):
        res = subprocess.run(
            ["curl", "-4", "-sSL", "--fail", "--connect-timeout", "10", "--max-time", "45", "-A", USER_AGENT, "-o", str(tmp), url],
            capture_output=True,
            check=False,
        )
        if res.returncode == 0 and tmp.exists() and tmp.stat().st_size > 2048:
            dur = probe_duration(tmp)
            if dur > 0.5:
                codec_res = subprocess.run(
                    ["ffprobe", "-v", "error", "-select_streams", "a:0", "-show_entries", "stream=codec_name", "-of", "default=noprint_wrappers=1:nokey=1", str(tmp)],
                    capture_output=True,
                    text=True,
                    encoding="utf-8",
                    errors="replace",
                    check=False,
                )
                codec = (codec_res.stdout or "").strip().lower()
                if codec == "mp3":
                    os.replace(tmp, dest)
                    return True
                # Transcode non-MP3 source downloads (m4a, wav, ogg, flac) uniformly into cached .mp3
                mp3_tmp = dest.with_name(f".{dest.name}.conv.mp3")
                tr = subprocess.run(
                    ["ffmpeg", "-v", "error", "-y", "-i", str(tmp), "-vn", "-ac", "1", "-ar", "48000", "-b:a", "128k", str(mp3_tmp)],
                    capture_output=True,
                    check=False,
                )
                tmp.unlink(missing_ok=True)
                if tr.returncode == 0 and mp3_tmp.exists() and mp3_tmp.stat().st_size > 1024 and probe_duration(mp3_tmp) > 0.5:
                    os.replace(mp3_tmp, dest)
                    return True
                if mp3_tmp.exists():
                    mp3_tmp.unlink()
        if tmp.exists():
            tmp.unlink()
        if attempt < 2:
            time.sleep(1.0 * (attempt + 1))
    return False


def probe_duration(path: Path) -> float:
    res = subprocess.run(
        [
            "ffprobe",
            "-v",
            "error",
            "-select_streams",
            "a:0",
            "-show_entries",
            "format=duration",
            "-of",
            "default=noprint_wrappers=1:nokey=1",
            str(path),
        ],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        check=False,
    )
    if res.returncode != 0:
        return 0.0
    try:
        v = float(res.stdout.strip())
        return v if math.isfinite(v) else 0.0
    except ValueError:
        return 0.0


def decode_pcm_48k(path: Path, *, max_sec: float = 60.0) -> np.ndarray:
    res = subprocess.run(
        [
            "ffmpeg",
            "-v",
            "error",
            "-t",
            f"{max_sec:.1f}",
            "-i",
            str(path),
            "-ac",
            "1",
            "-ar",
            "48000",
            "-f",
            "s16le",
            "-",
        ],
        capture_output=True,
        check=False,
    )
    raw = res.stdout or b""
    if len(raw) < 9600:
        return np.zeros(0, dtype=np.float32)
    return np.frombuffer(raw, dtype="<i2").astype(np.float32) / 32768.0


def analyze_dsp(samples: np.ndarray, *, sci: str, order_name: str | None) -> dict[str, Any]:
    """Stage 2: Compute 50 ms frame RMS metrics + taxon-aware STFT rumble/flatness metrics."""
    sr = 48000
    frame_len = int(sr * 0.05)  # 2400 samples = 50 ms
    n_frames = len(samples) // frame_len
    if n_frames < 4:
        return {
            "floor_db": -90.0,
            "median_db": -90.0,
            "peak_db": -90.0,
            "gap_snr_db": 0.0,
            "duty_cycle": 0.0,
            "clipped_ratio": 0.0,
            "rumble_db": 0.0,
            "spectral_flatness": 1.0,
            "quiet_flatness": 1.0,
            "bw95_hz": 0.0,
            "frame_rms_db": np.zeros(0, dtype=np.float32),
        }
    trimmed = samples[: n_frames * frame_len].reshape(n_frames, frame_len)
    rms = np.sqrt(np.mean(trimmed * trimmed, axis=1) + 1e-12)
    rms_db = 20.0 * np.log10(np.maximum(rms, 1e-6))

    floor_db = float(np.percentile(rms_db, 15))
    median_db = float(np.percentile(rms_db, 50))
    peak_db = float(np.percentile(rms_db, 95))
    gap_snr_db = float(peak_db - floor_db)
    duty_cycle = float(np.mean(rms_db > (floor_db + 10.0)))
    clipped_ratio = float(np.mean(np.abs(samples) >= 0.99))

    # STFT spectral cleanliness
    freqs, _, Zxx = signal.stft(samples, fs=sr, nperseg=2048, noverlap=1024)
    power = (np.abs(Zxx) ** 2) + 1e-18  # shape: (n_freqs, n_times)
    frame_tot = np.sum(power, axis=0)
    active_thresh = np.percentile(frame_tot, 60)
    active_mask = frame_tot >= active_thresh
    if not np.any(active_mask):
        active_mask = np.ones(power.shape[1], dtype=bool)
    act_pow = power[:, active_mask]
    mean_spec = np.mean(act_pow, axis=1)

    genus = sci.split()[0] if sci else ""
    is_low_pitch = (order_name in LOW_PITCH_ORDERS) or (genus in LOW_PITCH_GENERA)
    if is_low_pitch:
        vocal_mask = (freqs >= 180.0) & (freqs <= 5000.0)
        rumble_mask = (freqs > 0.0) & (freqs < 120.0)
    else:
        vocal_mask = (freqs >= 1200.0) & (freqs <= 10000.0)
        rumble_mask = (freqs > 0.0) & (freqs < 400.0)

    vocal_pow = float(np.sum(mean_spec[vocal_mask]))
    rumble_pow = float(np.sum(mean_spec[rumble_mask]))
    rumble_db = float(10.0 * math.log10(max(vocal_pow, 1e-12) / max(rumble_pow, 1e-12)))

    # Spectral flatness on vocal band (lower = cleaner harmonic/tonal bird notes)
    band_pow = act_pow[vocal_mask, :]
    if band_pow.size > 0:
        gmean = np.exp(np.mean(np.log(band_pow + 1e-18), axis=0))
        amean = np.mean(band_pow, axis=0) + 1e-18
        spectral_flatness = float(np.median(gmean / amean))
    else:
        spectral_flatness = 1.0

    # Quiet-frame broadband hiss check inside vocal band (catches wind/stream hiss surviving HPF)
    quiet_thresh = np.percentile(frame_tot, 30)
    quiet_mask = frame_tot <= quiet_thresh
    if not np.any(quiet_mask):
        quiet_mask = ~active_mask
    quiet_band = power[:, quiet_mask][vocal_mask, :]
    if quiet_band.size > 0:
        qgmean = np.exp(np.mean(np.log(quiet_band + 1e-18), axis=0))
        qamean = np.mean(quiet_band, axis=0) + 1e-18
        quiet_flatness = float(np.median(qgmean / qamean))
    else:
        quiet_flatness = spectral_flatness

    # 95% effective bandwidth
    cum_spec = np.cumsum(mean_spec)
    total_spec = float(cum_spec[-1]) if len(cum_spec) else 0.0
    if total_spec > 0:
        idx95 = int(np.searchsorted(cum_spec, 0.95 * total_spec))
        bw95_hz = float(freqs[min(idx95, len(freqs) - 1)])
    else:
        bw95_hz = 0.0

    return {
        "floor_db": round(floor_db, 2),
        "median_db": round(median_db, 2),
        "peak_db": round(peak_db, 2),
        "gap_snr_db": round(gap_snr_db, 2),
        "duty_cycle": round(duty_cycle, 3),
        "clipped_ratio": round(clipped_ratio, 6),
        "rumble_db": round(rumble_db, 2),
        "spectral_flatness": round(spectral_flatness, 4),
        "quiet_flatness": round(quiet_flatness, 4),
        "bw95_hz": round(bw95_hz, 1),
        "frame_rms_db": rms_db,
    }


def compute_loudness_stats(
    samples_48k: np.ndarray,
    frame_rms_db: np.ndarray,
    floor_db: float,
    start_sec: float,
    end_sec: float,
) -> dict[str, float]:
    """Measure active loudness & true peak on [start_sec, end_sec] and compute clip-safe gain_db."""
    i0 = max(0, min(len(samples_48k) - 1, int(round(start_sec * 48000))))
    i1 = max(i0 + 1, min(len(samples_48k), int(round(end_sec * 48000))))
    seg = samples_48k[i0:i1]
    true_peak_db = float(20.0 * math.log10(max(float(np.max(np.abs(seg))) if seg.size else 0.0, 1e-6)))

    if frame_rms_db.size > 0:
        f0 = max(0, int(round(start_sec * 20)))
        f1 = min(len(frame_rms_db), int(round(end_sec * 20)))
        fseg = frame_rms_db[f0:f1]
        if fseg.size == 0:
            fseg = frame_rms_db
        active = fseg[fseg > (floor_db + 10.0)]
        active_lufs = float(np.mean(active)) if active.size > 0 else float(np.percentile(fseg, 85))
    else:
        active_lufs = -30.0

    target_gain = max(-12.0, min(18.0, -16.0 - active_lufs))
    headroom_cap = -1.5 - true_peak_db
    gain_db = min(target_gain, headroom_cap)
    return {
        "active_lufs": round(active_lufs, 1),
        "true_peak_db": round(true_peak_db, 1),
        "gain_db": round(gain_db, 1),
    }


def _frame_rms_db_50ms(samples_48k: np.ndarray) -> np.ndarray:
    frame_len = 2400  # 50 ms @ 48 kHz
    n_frames = len(samples_48k) // frame_len
    if n_frames < 1:
        if samples_48k.size == 0:
            return np.zeros(0, dtype=np.float32)
        rms = math.sqrt(float(np.mean(samples_48k * samples_48k)) + 1e-12)
        return np.array([20.0 * math.log10(max(rms, 1e-6))], dtype=np.float32)
    trimmed = samples_48k[: n_frames * frame_len].reshape(n_frames, frame_len)
    rms = np.sqrt(np.mean(trimmed * trimmed, axis=1) + 1e-12)
    return 20.0 * np.log10(np.maximum(rms, 1e-6))


def process_winner_audio(
    src_path: Path,
    out_path: Path,
    *,
    sci: str,
    common: str | None,
    order_name: str | None,
    winner: dict[str, Any],
) -> dict[str, Any] | None:
    """Stage 4: Trim, taxon-aware high-pass, conditional denoise, active-bird gain, and limiter into `.m4a`."""
    if not src_path.is_file():
        return None
    start_sec = max(0.0, float(winner.get("start_sec") or 0.0))
    end_sec = float(winner.get("end_sec") or winner.get("duration_sec") or 6.0)
    dur = max(0.5, end_sec - start_sec)

    genus = sci.split()[0] if sci else ""
    is_low_pitch = (order_name in LOW_PITCH_ORDERS) or (genus in LOW_PITCH_GENERA)
    hpf_hz = 60 if is_low_pitch else 120

    snr_db = float(winner.get("snr_db") if winner.get("snr_db") is not None else 30.0)
    floor_db = float(winner.get("floor_db") if winner.get("floor_db") is not None else -50.0)
    use_denoise = (snr_db < 25.0) or (floor_db > -45.0)
    if use_denoise:
        nf_val = round(max(-65.0, min(-22.0, floor_db + 4.0)), 1)
        pre_af = f"highpass=f={hpf_hz}:poles=2,afftdn=nr=10:nf={nf_val}:tn=1"
    else:
        pre_af = f"highpass=f={hpf_hz}:poles=2"

    # Pass 1: Measure active-bird RMS & post-clean noise floor in memory
    p1 = subprocess.run(
        [
            "ffmpeg",
            "-hide_banner",
            "-v",
            "error",
            "-ss",
            f"{start_sec:.2f}",
            "-t",
            f"{dur:.2f}",
            "-i",
            str(src_path),
            "-vn",
            "-ac",
            "1",
            "-ar",
            "48000",
            "-af",
            pre_af,
            "-f",
            "s16le",
            "-",
        ],
        capture_output=True,
        check=False,
    )
    raw_pcm = p1.stdout or b""
    if len(raw_pcm) < 4800:
        return None
    pre_samples = np.frombuffer(raw_pcm, dtype="<i2").astype(np.float32) / 32768.0
    rms_db = _frame_rms_db_50ms(pre_samples)
    if rms_db.size == 0:
        return None

    post_floor_db = float(np.percentile(rms_db, 15))
    p95_db = float(np.percentile(rms_db, 95))
    active_frames = rms_db[rms_db >= max(post_floor_db + 8.0, p95_db - 12.0)]
    bird_rms_db = float(np.median(active_frames)) if active_frames.size >= 3 else p95_db

    target_bird_db = -14.0
    gain_db = max(-12.0, min(22.0, target_bird_db - bird_rms_db))
    floor_cap = -32.0 - post_floor_db
    if gain_db > floor_cap:
        gain_db = max(0.0, floor_cap)
    gain_db = round(gain_db, 1)

    fade_d = 0.05 if dur > 0.25 else 0.0
    fade_out_st = max(0.0, round(dur - fade_d, 3))
    fade_chain = f",afade=t=in:st=0:d={fade_d},afade=t=out:st={fade_out_st}:d={fade_d}" if fade_d > 0 else ""

    p2_af = (
        f"{pre_af},"
        f"volume={gain_db:.1f}dB,"
        f"alimiter=limit=0.841:attack=5:release=50:asc=true:level=false"
        f"{fade_chain}"
    )

    denoise_note = " + afftdn(nr=10)" if use_denoise else ""
    src_name = str(winner.get("source") or "Xeno-canto").strip()
    cid_tag = media_tag(str(winner.get("xc_id") or ""))
    title = f"{common or sci} ({sci}) - {winner.get('label') or 'Recording'}"
    artist = str(winner.get("recordist") or f"{src_name} contributor").strip() or f"{src_name} contributor"
    comment = (
        f"Source: {src_name} {cid_tag} ({winner.get('page_url') or ''}) | "
        f"Location: {winner.get('location') or ''} | "
        f"License: {winner.get('license') or ''} | "
        f"Window: {start_sec:.1f}-{end_sec:.1f}s | "
        f"Filter: HPF {hpf_hz}Hz{denoise_note} + Active-bird -14 dBFS (Gain {gain_db:+.1f} dB, Limit -1.5 dBFS)"
    )

    out_path.parent.mkdir(parents=True, exist_ok=True)
    tmp = out_path.with_name(f".{out_path.name}.tmp.m4a")
    p2 = subprocess.run(
        [
            "ffmpeg",
            "-hide_banner",
            "-v",
            "error",
            "-y",
            "-ss",
            f"{start_sec:.2f}",
            "-t",
            f"{dur:.2f}",
            "-i",
            str(src_path),
            "-vn",
            "-ac",
            "1",
            "-ar",
            "48000",
            "-af",
            p2_af,
            "-c:a",
            "aac",
            "-b:a",
            "96k",
            "-movflags",
            "+faststart",
            "-metadata",
            f"title={title}",
            "-metadata",
            f"artist={artist}",
            "-metadata",
            "album=birdsongs.ai Reference Audio",
            "-metadata",
            f"comment={comment}",
            str(tmp),
        ],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        check=False,
    )
    if p2.returncode != 0 or not tmp.exists() or tmp.stat().st_size < 1024:
        if tmp.exists():
            tmp.unlink()
        return None
    os.replace(tmp, out_path)

    p_bytes = out_path.stat().st_size
    p_dur = round(probe_duration(out_path), 2)
    pcm = decode_pcm_48k(out_path, max_sec=20.0)
    out_peak_db: float | None = None
    out_floor_db: float | None = None
    out_bird_db: float | None = None
    if pcm.size > 0:
        out_peak_db = round(20.0 * math.log10(max(float(np.max(np.abs(pcm))), 1e-6)), 1)
        out_rms_db = _frame_rms_db_50ms(pcm)
        if out_rms_db.size > 0:
            o_floor = float(np.percentile(out_rms_db, 15))
            o_p95 = float(np.percentile(out_rms_db, 95))
            o_act = out_rms_db[out_rms_db >= max(o_floor + 8.0, o_p95 - 12.0)]
            o_bird = float(np.median(o_act)) if o_act.size >= 3 else o_p95
            out_floor_db = round(o_floor, 1)
            out_bird_db = round(o_bird, 1)

    return {
        "processed_bytes": p_bytes,
        "processed_duration_sec": p_dur,
        "processed_lufs": out_bird_db,
        "processed_peak_db": out_peak_db,
        "processed_floor_db": out_floor_db,
        "applied_gain_db": gain_db,
        "denoised": use_denoise,
        "hpf_hz": hpf_hz,
        "processing_mode": "active_bird_norm",
    }


def window_dsp_stats(frame_rms_db: np.ndarray, global_floor_db: float, start_sec: float, end_sec: float) -> tuple[float, float]:
    """Compute (win_floor_db, win_gap_snr_db) for a [start_sec, end_sec] time range (50 ms frames)."""
    if frame_rms_db.size == 0:
        return global_floor_db, 0.0
    i0 = max(0, int(round(start_sec * 20)))
    i1 = min(len(frame_rms_db), int(round(end_sec * 20)))
    seg = frame_rms_db[i0:i1]
    if seg.size < 4:
        seg = frame_rms_db
    w_floor = float(np.percentile(seg, 15))
    w_peak = float(np.percentile(seg, 95))
    # Use the cleaner of global floor or local floor if local window is continuous bird song
    ref_floor = min(w_floor, global_floor_db + 3.0) if w_floor > global_floor_db + 8.0 else w_floor
    return round(w_floor, 2), round(max(0.0, w_peak - ref_floor), 2)


class OnnxModels:
    """Wrapper holding BirdNET+ V3.0 (10K) + Silero VAD v5 ONNX sessions & label index map."""

    def __init__(self, models_dir: Path, labels_csv: Path, aliases: dict[str, str]):
        import onnxruntime as ort

        opts = ort.SessionOptions()
        opts.inter_op_num_threads = 2
        opts.intra_op_num_threads = 4

        bn_path = models_dir / "bnl_v3_10k_fp16.onnx"
        vad_path = models_dir / "silero_vad_v5.onnx"
        self.bn_sess = ort.InferenceSession(str(bn_path), sess_options=opts, providers=["CPUExecutionProvider"])
        self.vad_sess = ort.InferenceSession(str(vad_path), sess_options=opts, providers=["CPUExecutionProvider"])

        self.bn_input = self.bn_sess.get_inputs()[0].name
        self.labels: list[str] = []
        self.sci_to_indices: dict[str, list[int]] = {}
        self.non_bio_mask: list[bool] = []
        with labels_csv.open("r", encoding="utf-8") as f:
            reader = csv.DictReader(f, delimiter=";")
            for row in reader:
                idx = int(row["idx"])
                sci = row["sci_name"].strip()
                cls_name = row["class"].strip()
                while len(self.labels) <= idx:
                    self.labels.append("")
                    self.non_bio_mask.append(False)
                self.labels[idx] = sci
                self.non_bio_mask[idx] = cls_name in ("Anthropogenic", "Geophony", "Music")
                self.sci_to_indices.setdefault(sci, []).append(idx)
                canon = aliases.get(sci)
                if canon:
                    self.sci_to_indices.setdefault(canon, []).append(idx)
        for a, c in aliases.items():
            if c in self.sci_to_indices and a not in self.sci_to_indices:
                self.sci_to_indices[a] = self.sci_to_indices[c]

        self.non_bio_arr = np.array(self.non_bio_mask, dtype=bool)

    def target_indices(self, sci: str, names_alt: list[str]) -> list[int]:
        out: list[int] = []
        for n in [sci, *names_alt]:
            for idx in self.sci_to_indices.get(n, []):
                if idx not in out:
                    out.append(idx)
        return out

    def run_silero_vad(self, samples_48k: np.ndarray) -> tuple[float, list[float]]:
        """Run exact Silero VAD v5 at 16 kHz -> (max_prob, per_second_max_prob)."""
        audio16k = signal.resample_poly(samples_48k, 1, 3).astype(np.float32)
        if len(audio16k) < 512:
            return 0.0, []
        state = np.zeros((2, 1, 128), dtype=np.float32)
        context = np.zeros(64, dtype=np.float32)
        sr = np.array(16000, dtype=np.int64)
        n_secs = max(1, math.ceil(len(audio16k) / 16000.0))
        sec_probs = [0.0] * n_secs
        max_prob = 0.0
        frame_buf = np.empty((1, 576), dtype=np.float32)

        for off in range(0, len(audio16k) - 512 + 1, 512):
            frame_buf[0, :64] = context
            frame_buf[0, 64:] = audio16k[off : off + 512]
            out, state = self.vad_sess.run(None, {"input": frame_buf, "state": state, "sr": sr})
            prob = float(out[0, 0])
            if prob > max_prob:
                max_prob = prob
            sec_i = min(n_secs - 1, off // 16000)
            if prob > sec_probs[sec_i]:
                sec_probs[sec_i] = prob
            context[:] = audio16k[off + 512 - 64 : off + 512]
        return round(max_prob, 4), sec_probs

    def run_birdnet_windows(
        self, samples_48k: np.ndarray, *, target_idxs: list[int]
    ) -> list[dict[str, Any]]:
        """Coarse-to-fine 3s BirdNET+ V3.0 window scoring @ 32 kHz."""
        audio32k = signal.resample_poly(samples_48k, 2, 3).astype(np.float32)
        win_len = 96000
        hop_len = 48000  # 1.5 s

        bio_other_mask = ~self.non_bio_arr
        for tidx in target_idxs:
            bio_other_mask[tidx] = False

        def eval_starts(starts_list: list[int]) -> list[dict[str, Any]]:
            if not starts_list:
                return []
            if len(audio32k) < win_len:
                padded = np.zeros(win_len, dtype=np.float32)
                padded[: len(audio32k)] = audio32k
                chunks = [padded]
            else:
                chunks = [audio32k[s : s + win_len] for s in starts_list]
            batch = np.stack(chunks, axis=0)
            outputs = self.bn_sess.run(None, {self.bn_input: batch})
            preds = None
            for o in outputs:
                if len(o.shape) >= 2 and o.shape[-1] == len(self.labels):
                    preds = o.astype(np.float32)
                    break
            if preds is None:
                raise RuntimeError("Could not find predictions tensor in BirdNET+ V3.0 outputs")
            if np.min(preds) < -1e-4 or np.max(preds) > 1.0001:
                preds = 1.0 / (1.0 + np.exp(-np.clip(preds, -40.0, 40.0)))
            out_wins: list[dict[str, Any]] = []
            for wi, s in enumerate(starts_list):
                row = preds[wi]
                p_target = float(max((row[t] for t in target_idxs), default=0.0))
                other_scores = np.where(bio_other_mask, row, -1.0)
                best_other_idx = int(np.argmax(other_scores))
                max_other = float(max(0.0, other_scores[best_other_idx]))
                other_sci = self.labels[best_other_idx] if max_other > 0.0 else ""
                p_anthro = float(np.max(row[self.non_bio_arr])) if np.any(self.non_bio_arr) else 0.0
                t0 = round(s / 32000.0, 2)
                out_wins.append(
                    {
                        "_s": s,
                        "t0": t0,
                        "t1": round(t0 + 3.0, 2),
                        "p_target": round(p_target, 4),
                        "max_other": round(max_other, 4),
                        "other_sci": other_sci,
                        "p_anthro": round(p_anthro, 4),
                    }
                )
            return out_wins

        if len(audio32k) <= win_len:
            return eval_starts([0])

        max_s = len(audio32k) - win_len
        if len(audio32k) <= 15 * 32000:
            starts = list(range(0, max_s + 1, hop_len))
            if max_s - starts[-1] > 24000:
                starts.append(max_s)
            return eval_starts(starts)

        # Coarse pass: non-overlapping 3s stride (max 12 windows over 36s)
        coarse_starts = list(range(0, max_s + 1, win_len))
        if max_s - coarse_starts[-1] > 24000:
            coarse_starts.append(max_s)
        coarse_wins = eval_starts(coarse_starts)

        # Fine pass: +-1.5s neighbors around top 2 peaks by p_target
        seen_s = set(coarse_starts)
        top_peaks = sorted(coarse_wins, key=lambda w: w["p_target"], reverse=True)[:2]
        fine_starts: list[int] = []
        for pk in top_peaks:
            ps = int(pk["_s"])
            for cand_s in (ps - hop_len, ps + hop_len):
                cand_s = max(0, min(max_s, cand_s))
                if cand_s not in seen_s:
                    seen_s.add(cand_s)
                    fine_starts.append(cand_s)
        fine_wins = eval_starts(fine_starts[:4]) if fine_starts else []
        merged = sorted(coarse_wins + fine_wins, key=lambda w: w["t0"])
        return merged


def select_best_window(
    dur_sec: float,
    dsp: dict[str, Any],
    bn_windows: list[dict[str, Any]],
    sec_speech: list[float],
) -> dict[str, Any]:
    """Select the cleanest 6.0-9.0 s contiguous window matching BirdNET, SNR, solo purity, and low speech."""
    frame_rms = dsp["frame_rms_db"]
    floor_db = dsp["floor_db"]

    def speech_in_span(t0: float, t1: float) -> float:
        if not sec_speech:
            return 0.0
        i0 = max(0, int(math.floor(t0)))
        i1 = min(len(sec_speech), int(math.ceil(t1)))
        if i1 <= i0:
            return sec_speech[min(i0, len(sec_speech) - 1)]
        return float(max(sec_speech[i0:i1]))

    if dur_sec <= 9.0:
        w_floor, w_snr = window_dsp_stats(frame_rms, floor_db, 0.0, dur_sec)
        p_t = max((w["p_target"] for w in bn_windows), default=0.0)
        w_max = max(bn_windows, key=lambda w: w["p_target"], default=None)
        max_o = w_max["max_other"] if w_max else 0.0
        other_s = w_max["other_sci"] if w_max else ""
        p_ant = max((w["p_anthro"] for w in bn_windows), default=0.0)
        sp = speech_in_span(0.0, dur_sec)
        # Trim spoken head/tail if speech only occupies edge seconds on short clips > 4s
        start_s, end_s = 0.0, round(dur_sec, 1)
        if dur_sec > 4.5 and sec_speech and sp >= 0.50:
            clean_secs = [i for i, v in enumerate(sec_speech) if v < 0.45]
            if clean_secs and (clean_secs[-1] - clean_secs[0] + 1) >= 2:
                start_s = float(clean_secs[0])
                end_s = min(round(dur_sec, 1), float(clean_secs[-1] + 1))
                w_floor, w_snr = window_dsp_stats(frame_rms, floor_db, start_s, end_s)
                sp = speech_in_span(start_s, end_s)
        return {
            "start_sec": start_s,
            "end_sec": end_s,
            "p_target": round(p_t, 4),
            "max_other": round(max_o, 4),
            "other_species": other_s if max_o >= 0.05 else "",
            "p_anthro": round(p_ant, 4),
            "speech_prob": round(sp, 4),
            "win_floor_db": w_floor,
            "win_snr_db": w_snr,
        }

    # Evaluate 6.0 s and 9.0 s contiguous spans aligned to 1.5 s hops
    best: dict[str, Any] | None = None
    best_span_score = -1e9
    max_t = min(dur_sec, 60.0)

    for span_len in (6.0, 9.0):
        t0 = 0.0
        while t0 + span_len <= max_t + 0.15:
            t1 = min(round(max_t, 1), round(t0 + span_len, 1))
            in_span = [w for w in bn_windows if w["t1"] > t0 + 0.25 and w["t0"] < t1 - 0.25]
            if not in_span:
                in_span = bn_windows
            max_pt = max((w["p_target"] for w in in_span), default=0.0)
            mean_pt = sum(w["p_target"] for w in in_span) / max(1, len(in_span))
            w_peak = max(in_span, key=lambda w: w["p_target"], default=None)
            max_other = max((w["max_other"] for w in in_span), default=0.0)
            other_s = ""
            if in_span:
                worst_o = max(in_span, key=lambda w: w["max_other"])
                if worst_o["max_other"] >= 0.05:
                    other_s = worst_o["other_sci"]
            p_ant = max((w["p_anthro"] for w in in_span), default=0.0)
            w_floor, w_snr = window_dsp_stats(frame_rms, floor_db, t0, t1)
            sp = speech_in_span(t0, t1)

            span_score = (
                50.0 * max_pt
                + 25.0 * mean_pt
                + 0.9 * min(w_snr, 45.0)
                - 35.0 * max_other
                - 45.0 * sp
                - 20.0 * p_ant
            )
            if span_score > best_span_score:
                best_span_score = span_score
                best = {
                    "start_sec": round(t0, 1),
                    "end_sec": t1,
                    "p_target": round(max_pt, 4),
                    "max_other": round(max_other, 4),
                    "other_species": other_s,
                    "p_anthro": round(p_ant, 4),
                    "speech_prob": round(sp, 4),
                    "win_floor_db": w_floor,
                    "win_snr_db": w_snr,
                }
            t0 = round(t0 + 1.5, 2)

    if best is not None:
        return best
    return {
        "start_sec": 0.0,
        "end_sec": round(min(dur_sec, 9.0), 1),
        "p_target": 0.0,
        "max_other": 0.0,
        "other_species": "",
        "p_anthro": 0.0,
        "speech_prob": 0.0,
        "win_floor_db": floor_db,
        "win_snr_db": dsp["gap_snr_db"],
    }


def score_candidate(
    rec: dict[str, Any],
    dsp: dict[str, Any],
    win: dict[str, Any],
    *,
    has_bn_target: bool,
    scoring_version: str = "v2",
) -> tuple[float, str | None]:
    """Compute composite 0..100 QA score and optional hard-rejection reason."""
    p_target = win["p_target"]
    max_other = win["max_other"]
    speech_prob = win["speech_prob"]
    also = rec.get("also") or []
    gap_snr = max(dsp["gap_snr_db"], win["win_snr_db"])
    floor_db = min(dsp["floor_db"], win["win_floor_db"]) if win["win_floor_db"] < 0 else dsp["floor_db"]
    rumble_db = dsp["rumble_db"]
    quiet_flatness = dsp.get("quiet_flatness", dsp.get("spectral_flatness", 0.5))
    clipped_ratio = dsp["clipped_ratio"]
    peak_db = dsp["peak_db"]

    def clamp01(v: float) -> float:
        return max(0.0, min(1.0, v))

    # 1. Target verification (up to 35 pts; proportional fallback if species not in BN10K)
    target_pts = 35.0 * min(1.0, p_target / 0.75) if has_bn_target else 20.0

    # 2. Solo purity (up to 25 pts)
    purity_pts = (20.0 * clamp01(1.0 - max_other / 0.45)) if has_bn_target else 14.0
    solo_pts = 5.0 if not also else (-4.0 * min(len(also), 3))

    # 3. Acoustic cleanliness (up to 32 pts, minus clipping + v2 low-SNR & hiss penalties)
    snr_pts = min(gap_snr, 40.0) * 0.40  # max 16
    floor_pts = clamp01((-floor_db - 25.0) / 35.0) * 10.0
    if scoring_version == "v2":
        rumble_pts = clamp01((min(rumble_db, 40.0) + 5.0) / 35.0) * 6.0
        low_snr_pen = 1.8 * (22.0 - gap_snr) if gap_snr < 22.0 else 0.0
        hiss_pen = 12.0 * clamp01((quiet_flatness - 0.35) / 0.40)
    else:
        rumble_pts = clamp01((rumble_db + 5.0) / 35.0) * 6.0
        low_snr_pen = 0.0
        hiss_pen = 0.0
    clip_pen = min(15.0, clipped_ratio * 3000.0)
    acoustic_pts = snr_pts + floor_pts + rumble_pts - clip_pen - low_snr_pen - hiss_pen

    # 4. Speech & noise penalty
    speech_pts = 5.0 if speech_prob < 0.20 else (-35.0 if speech_prob >= 0.50 else 0.0)
    anthro_pen = 18.0 if win["p_anthro"] >= 0.40 else 0.0

    # 5. Metadata tie-breakers
    q = str(rec.get("q") or "").strip().upper()
    playback = str(rec.get("playback-used") or "").strip().lower() == "yes"
    cnt = str(rec.get("cnt") or "").strip()
    lic = str(rec.get("lic") or "")
    meta_pts = (
        (5.0 if q == "A" else (1.5 if q == "B" else 0.0))
        + (-10.0 if playback else 0.0)
        + (3.0 if cnt in EUROPE_PRIORITY_COUNTRIES else 0.0)
        + (2.0 if is_non_nd_license(lic) else 0.0)
    )

    qa_score = round(
        max(0.0, min(100.0, target_pts + purity_pts + solo_pts + acoustic_pts + speech_pts - anthro_pen + meta_pts)),
        1,
    )

    rejected_reason: str | None = None
    if peak_db < -38.0:
        rejected_reason = f"silent_or_faint (peak {peak_db:.1f} dBFS)"
    elif speech_prob >= 0.65:
        rejected_reason = f"human_speech (VAD {speech_prob:.2f})"
    elif has_bn_target and p_target < 0.05:
        rejected_reason = f"target_not_confirmed (BirdNET {p_target:.3f})"

    return qa_score, rejected_reason


def resolve_targets(
    db_path: Path,
    raw_dir: Path,
    *,
    scope: str,
    taxon_class: str | None = None,
    order_filter: str | None,
    species_filter: set[str] | None,
    rspb_only: bool = False,
    order_by: str = "sci",
) -> tuple[list[dict[str, Any]], dict[str, str], dict[str, list[str]], dict[str, str]]:
    conn = sqlite3.connect(str(db_path))
    conn.row_factory = sqlite3.Row
    try:
        aliases: dict[str, str] = {
            r["alias"]: r["canonical"]
            for r in conn.execute("SELECT alias, canonical FROM aliases")
        }
        canon_to_aliases: dict[str, list[str]] = {}
        for a, c in aliases.items():
            canon_to_aliases.setdefault(c, []).append(a)

        target_scis: set[str] = set()
        if scope == "uk":
            for fname in (
                "birdnet_plus_v3.0_british-isles_labels.txt",
                "birdnet_v3.0_preview_british-isles_labels.txt",
                "perch_v2_british-isles_labels.txt",
            ):
                p = raw_dir / "labels" / fname
                if not p.exists():
                    continue
                for ln in p.read_text(encoding="utf-8", errors="replace").splitlines():
                    ln = ln.strip()
                    if not ln:
                        continue
                    if ";" in ln:
                        raw_sci = ln.split(";", 2)[1].strip()
                    elif "_" in ln:
                        raw_sci = ln.split("_", 1)[0].strip()
                    else:
                        raw_sci = ln
                    first_w = raw_sci.split()[0] if raw_sci else ""
                    if not re.match(r"^[A-Z][a-z-]+\s+[a-z][a-z-]+", raw_sci) or first_w in NON_BIO_FIRST_WORDS:
                        continue
                    canon = aliases.get(raw_sci, raw_sci)
                    target_scis.add(canon)
        else:
            for r in conn.execute("SELECT sci FROM species WHERE taxon_class = 'Aves'"):
                target_scis.add(r["sci"])

        if species_filter:
            target_scis = {aliases.get(s, s) for s in species_filter}

        rspb_xc_ids: dict[str, str] = {}
        rspb_path = raw_dir / "rspb" / "rspb_species.jsonl"
        if rspb_path.exists():
            with rspb_path.open("r", encoding="utf-8") as f:
                for ln in f:
                    try:
                        rec = json.loads(ln)
                        if not rec.get("is_species"):
                            continue
                        sp = rec.get("species") or {}
                        raw_sn = str(sp.get("scientificName") or "").strip().split()
                        if len(raw_sn) < 2:
                            continue
                        sci = f"{raw_sn[0].capitalize()} {raw_sn[1].lower()}"
                        sci = aliases.get(sci, sci)
                        for aud in sp.get("audio") or []:
                            src_url = str(((aud or {}).get("metadata") or {}).get("source") or "")
                            m = RSPB_XC_ID_RE.search(src_url)
                            if m:
                                rspb_xc_ids[sci] = m.group(1)
                                break
                    except Exception:
                        continue

        targets: list[dict[str, Any]] = []
        for sci in sorted(target_scis):
            row = conn.execute(
                "SELECT sci, common, taxon_class, order_name, family, rspb_slug, gbif_count FROM species WHERE sci = ?",
                (sci,),
            ).fetchone()
            if row is None:
                continue
            if taxon_class and (row["taxon_class"] or "").lower() != taxon_class.lower():
                continue
            if order_filter and (row["order_name"] or "").lower() != order_filter.lower():
                continue
            if rspb_only and not (row["rspb_slug"] or "").strip():
                continue
            targets.append(dict(row))
        if order_by == "abundance":
            targets.sort(key=lambda r: (-(r.get("gbif_count") or 0), r["sci"]))
        return targets, aliases, canon_to_aliases, rspb_xc_ids
    finally:
        conn.close()


def _extract_media_id(filename: str) -> str | None:
    m = re.match(r"^(?:XC(\d+)|((?:INAT|WC|GBIF)[A-Za-z0-9_-]+?))(?:_slot\d+|_|\.|$)", filename)
    if not m:
        return None
    return m.group(1) or m.group(2)


def index_reuse_audio(reuse_dir: Path | None) -> dict[str, Path]:
    found: dict[str, Path] = {}
    if reuse_dir is None or not reuse_dir.is_dir():
        return found
    for p in reuse_dir.rglob("*.mp3"):
        cid = _extract_media_id(p.name)
        if cid and p.stat().st_size > 2048:
            found[cid] = p
    return found


def select_winners(
    evaluated: list[dict[str, Any]],
    *,
    max_winners: int = 5,
    min_slot_qa: float = 79.0,
) -> list[dict[str, Any]]:
    """Select Slot 1 (Song if QA >= min_slot_qa else best), Slot 2 (Call/Secondary if QA >= min_slot_qa else best), and alternates."""
    for c in evaluated:
        c["selected_slot"] = None
    evaluated.sort(key=lambda c: (c.get("rejected_reason") is not None, -(c.get("qa_score") or 0.0)))

    viable = [c for c in evaluated if c.get("rejected_reason") is None]
    if not viable:
        viable = list(evaluated)
    if not viable:
        return []

    best_song = next((c for c in viable if is_primary_song(str(c.get("raw_type") or ""))), None)
    slot1 = (
        best_song
        if (best_song is not None and (best_song.get("qa_score") or 0.0) >= min_slot_qa)
        else viable[0]
    )

    rem = [c for c in viable if c["xc_id"] != slot1["xc_id"]]
    slot2: dict[str, Any] | None = None
    if rem:
        best_sec = next((c for c in rem if is_secondary_vocal(str(c.get("raw_type") or ""))), None)
        slot2 = (
            best_sec
            if (best_sec is not None and (best_sec.get("qa_score") or 0.0) >= min_slot_qa)
            else rem[0]
        )

    winners: list[dict[str, Any]] = []
    chosen_ids: set[str] = set()
    for s_num, pick in ((1, slot1), (2, slot2)):
        if pick is not None and pick["xc_id"] not in chosen_ids:
            chosen_ids.add(pick["xc_id"])
            pick["selected_slot"] = s_num
            winners.append({**pick, "slot": s_num})

    next_slot = 3
    for c in viable:
        if next_slot > max_winners:
            break
        if c["xc_id"] in chosen_ids:
            continue
        chosen_ids.add(c["xc_id"])
        c["selected_slot"] = next_slot
        winners.append({**c, "slot": next_slot})
        next_slot += 1

    return winners


def prune_raw_mp3s(audio_root: Path, rec: dict[str, Any], keep_raw: str) -> int:
    """Remove unselected/rejected raw candidate MP3s to conserve SSD space after provenance is logged."""
    if keep_raw == "all":
        return 0
    winners = rec.get("winners") or []
    if keep_raw == "winners":
        keep_ids = {str(w["xc_id"]) for w in winners if w.get("xc_id")}
    elif keep_raw == "primary":
        keep_ids = {str(w["xc_id"]) for w in winners if (w.get("slot") or 1) <= 2 and w.get("xc_id")}
    else:
        keep_ids = set()

    for w in winners:
        proc_rel = w.get("processed_path")
        if not (proc_rel and (audio_root / proc_rel).is_file()) and w.get("xc_id"):
            keep_ids.add(str(w["xc_id"]))

    sp_dir = species_audio_dir(
        audio_root,
        rec.get("taxon_class") or "Aves",
        rec.get("order_name"),
        rec.get("family"),
        rec["sci"],
    )
    if not sp_dir.is_dir():
        return 0

    removed = 0
    for p in sp_dir.glob("*.mp3"):
        cid = _extract_media_id(p.name)
        if cid and cid not in keep_ids:
            try:
                p.unlink()
                removed += 1
            except OSError:
                pass
    return removed


def curate_species(
    sp: dict[str, Any],
    *,
    api_key: str,
    audio_root: Path,
    legacy_cand_dir: Path,
    reuse_map: dict[str, Path],
    onnx_models: OnnxModels | None,
    aliases_for_sci: list[str],
    rspb_xc_id: str | None,
    wave1: int = 4,
    wave2: int = 6,
    download_workers: int = 3,
    max_winners: int = 5,
    min_slot_qa: float = 79.0,
    scoring_version: str = "v2",
    process_audio: bool = True,
) -> dict[str, Any]:
    t_start = time.monotonic()
    sci = sp["sci"]
    taxon_class = sp.get("taxon_class") or "Aves"
    order_name = sp.get("order_name")
    family = sp.get("family")
    sp_dir = species_audio_dir(audio_root, taxon_class, order_name, family, sci)
    sp_dir.mkdir(parents=True, exist_ok=True)

    # Stage 1: Query Xeno-canto API v3
    pool_by_id: dict[str, dict[str, Any]] = {}

    def ingest_recs(recs: list[dict[str, Any]]) -> None:
        for r in recs:
            xc_id = str(r.get("id") or "").strip()
            f_url = str(r.get("file") or "").strip()
            if not xc_id or not f_url:
                continue
            dur = parse_duration_sec(r.get("length"))
            q = str(r.get("q") or "").strip().upper()
            if q in ("D", "E", "NO SCORE", ""):
                continue
            if dur < 2.5 or dur > 240.0:
                continue
            pool_by_id.setdefault(xc_id, r)

    alt_names = list(dict.fromkeys([*XC_SYNONYM_FALLBACKS.get(sci, []), *[a for a in aliases_for_sci if " " in a]]))
    query_names = list(dict.fromkeys([sci, *alt_names[:4]]))
    for q_idx, q_sci in enumerate(query_names):
        if q_idx > 0 and len(pool_by_id) >= 4:
            break
        time.sleep(0.3)
        ingest_recs(xc_query(api_key, f'sp:"{q_sci}" q:A'))
        if len(pool_by_id) < 4:
            time.sleep(0.3)
            ingest_recs(xc_query(api_key, f'sp:"{q_sci}" q:B'))
        if len(pool_by_id) == 0:
            time.sleep(0.3)
            ingest_recs(xc_query(api_key, f'sp:"{q_sci}" q:C'))

    if rspb_xc_id and rspb_xc_id not in pool_by_id:
        time.sleep(0.3)
        for r in xc_query(api_key, f"nr:{rspb_xc_id}"):
            xc_id = str(r.get("id") or "").strip()
            f_url = str(r.get("file") or "").strip()
            if xc_id and f_url:
                pool_by_id[xc_id] = r

    # Multi-source fallback (iNaturalist -> Wikimedia Commons -> GBIF) when Xeno-canto yields no downloadable audio
    if len(pool_by_id) == 0:
        for r in inat_query(query_names, max_recs=12):
            pool_by_id.setdefault(str(r["id"]), r)
    if len(pool_by_id) < 3:
        for r in commons_audio_query(query_names, sp.get("common"), max_recs=8):
            pool_by_id.setdefault(str(r["id"]), r)
    if len(pool_by_id) < 3:
        for r in gbif_audio_query(query_names, max_recs=10):
            pool_by_id.setdefault(str(r["id"]), r)

    # Assign vocalisation slots & metadata pre-rank
    song_cands: list[tuple[float, str, dict[str, Any]]] = []
    sec_cands: list[tuple[float, str, dict[str, Any]]] = []
    other_cands: list[tuple[float, str, dict[str, Any]]] = []

    for xc_id, r in pool_by_id.items():
        is_rspb = xc_id == rspb_xc_id
        pre = metadata_prerank(r, is_rspb=is_rspb)
        raw_type = str(r.get("type") or "")
        if is_primary_song(raw_type):
            song_cands.append((pre, xc_id, r))
        elif is_secondary_vocal(raw_type):
            sec_cands.append((pre, xc_id, r))
        else:
            other_cands.append((pre, xc_id, r))

    song_cands.sort(key=lambda x: x[0], reverse=True)
    sec_cands.sort(key=lambda x: x[0], reverse=True)
    other_cands.sort(key=lambda x: x[0], reverse=True)

    primary_list = song_cands if song_cands else (sec_cands + other_cands)
    secondary_list = sec_cands if song_cands else (sec_cands + other_cands)

    target_idxs = onnx_models.target_indices(sci, alt_names) if onnx_models else []
    has_bn_target = bool(target_idxs)
    evaluated: list[dict[str, Any]] = []
    evaluated_ids: set[str] = set()

    def prepare_item(xc_id: str, slot_hint: str, rec: dict[str, Any], stagger_sec: float) -> tuple[str, str, dict[str, Any], Path, float] | None:
        file_url = str(rec.get("file") or "").strip()
        if file_url.startswith("//"):
            file_url = "https:" + file_url
        raw_type = str(rec.get("type") or "").strip()
        label = infer_label(raw_type)
        country = str(rec.get("cnt") or "").strip()
        country_code = country_to_iso2(country)
        dest = sp_dir / candidate_filename(xc_id, label, country_code)
        if not dest.exists():
            reuse_src = reuse_map.get(xc_id)
            legacy_src = legacy_cand_dir / f"XC{xc_id}.mp3"
            if reuse_src is not None and reuse_src.is_file():
                shutil.copy2(str(reuse_src), str(dest))
            elif legacy_src.is_file() and legacy_src.stat().st_size > 2048:
                shutil.move(str(legacy_src), str(dest))
            elif stagger_sec > 0:
                time.sleep(stagger_sec)
        if not download_audio(file_url, dest):
            return None
        dur_sec = round(probe_duration(dest), 1)
        if dur_sec < 1.5:
            return None
        return xc_id, slot_hint, rec, dest, dur_sec

    def evaluate_batch(items: list[tuple[str, str, dict[str, Any]]]) -> list[dict[str, Any]]:
        if not items:
            return []
        downloaded: list[tuple[str, str, dict[str, Any], Path, float]] = []
        with ThreadPoolExecutor(max_workers=max(1, download_workers)) as pool:
            futs = [
                pool.submit(prepare_item, xid, sh, rec, (i % max(1, download_workers)) * 0.25)
                for i, (xid, sh, rec) in enumerate(items)
            ]
            for fut in as_completed(futs):
                got = fut.result()
                if got is not None:
                    downloaded.append(got)

        batch_out: list[dict[str, Any]] = []
        for xc_id, slot_hint, rec, dest, dur_sec in downloaded:
            samples = decode_pcm_48k(dest, max_sec=60.0)
            if samples.size < 4800:
                continue
            dsp = analyze_dsp(samples, sci=sci, order_name=order_name)

            # Fast early reject for faint/silent clips before running heavy ONNX
            if dsp["peak_db"] < -38.0:
                sec_speech: list[float] = []
                bn_wins: list[dict[str, Any]] = []
                win = select_best_window(min(dur_sec, 60.0), dsp, bn_wins, sec_speech)
                loud = compute_loudness_stats(samples, dsp["frame_rms_db"], dsp["floor_db"], win["start_sec"], win["end_sec"])
                qa_score, rejected_reason = score_candidate(
                    rec, dsp, win, has_bn_target=has_bn_target, scoring_version=scoring_version
                )
            else:
                if onnx_models is not None:
                    _, sec_speech = onnx_models.run_silero_vad(samples)
                    bn_wins = onnx_models.run_birdnet_windows(samples, target_idxs=target_idxs)
                else:
                    sec_speech = []
                    bn_wins = []
                win = select_best_window(min(dur_sec, 60.0), dsp, bn_wins, sec_speech)
                loud = compute_loudness_stats(samples, dsp["frame_rms_db"], dsp["floor_db"], win["start_sec"], win["end_sec"])
                qa_score, rejected_reason = score_candidate(
                    rec, dsp, win, has_bn_target=has_bn_target, scoring_version=scoring_version
                )

            raw_type = str(rec.get("type") or "").strip()
            label = infer_label(raw_type)
            country = str(rec.get("cnt") or "").strip()
            country_code = country_to_iso2(country)
            loc_parts = [str(rec.get("loc") or "").strip(), country]
            location = ", ".join(p for p in loc_parts if p and not (p == country and str(rec.get("loc") or "").strip().endswith(country)))
            src_name = str(rec.get("source") or "Xeno-canto").strip()
            file_dl = str(rec.get("file") or "").strip()
            if file_dl.startswith("//"):
                file_dl = "https:" + file_dl
            dl_url = f"https://xeno-canto.org/{xc_id}/download" if src_name == "Xeno-canto" else file_dl
            page_url = str(rec.get("url") or f"https://xeno-canto.org/{xc_id}").strip()
            if page_url.startswith("//"):
                page_url = "https:" + page_url
            local_rel = str(dest.relative_to(audio_root))

            batch_out.append(
                {
                    "xc_id": xc_id,
                    "slot_hint": slot_hint,
                    "url": dl_url,
                    "page_url": page_url,
                    "label": label,
                    "raw_type": raw_type,
                    "source": src_name,
                    "recordist": str(rec.get("rec") or "").strip(),
                    "country": country,
                    "country_code": country_code,
                    "location": location,
                    "license": str(rec.get("lic") or "").strip(),
                    "xc_quality": str(rec.get("q") or "").strip().upper(),
                    "also": rec.get("also") or [],
                    "local_path": local_rel,
                    "duration_sec": dur_sec,
                    "start_sec": win["start_sec"],
                    "end_sec": win["end_sec"],
                    "qa_score": qa_score,
                    "snr_db": round(max(dsp["gap_snr_db"], win["win_snr_db"]), 1),
                    "floor_db": dsp["floor_db"],
                    "rumble_db": dsp["rumble_db"],
                    "quiet_flatness": dsp["quiet_flatness"],
                    "active_lufs": loud["active_lufs"],
                    "true_peak_db": loud["true_peak_db"],
                    "gain_db": loud["gain_db"],
                    "clipped_ratio": dsp["clipped_ratio"],
                    "p_target": win["p_target"],
                    "max_other": win["max_other"],
                    "other_species": win["other_species"],
                    "speech_prob": win["speech_prob"],
                    "is_rspb": xc_id == rspb_xc_id,
                    "rejected_reason": rejected_reason,
                    "selected_slot": None,
                }
            )
        return batch_out

    # Wave 1 selection: up to wave1 per slot + RSPB XC ID
    wave1_items: list[tuple[str, str, dict[str, Any]]] = []
    for _, xc_id, r in primary_list[:wave1]:
        if xc_id not in evaluated_ids:
            evaluated_ids.add(xc_id)
            wave1_items.append((xc_id, "song" if song_cands else "call", r))
    cnt_s2 = 0
    for _, xc_id, r in secondary_list:
        if xc_id in evaluated_ids:
            continue
        evaluated_ids.add(xc_id)
        wave1_items.append((xc_id, "call", r))
        cnt_s2 += 1
        if cnt_s2 >= wave1:
            break
    if len(wave1_items) < wave1:
        for _, xc_id, r in sorted(song_cands + sec_cands + other_cands, key=lambda x: x[0], reverse=True):
            if xc_id not in evaluated_ids:
                evaluated_ids.add(xc_id)
                wave1_items.append((xc_id, "call" if is_secondary_vocal(str(r.get("type") or "")) else "song", r))
            if len(wave1_items) >= wave1 * 2:
                break
    if rspb_xc_id and rspb_xc_id in pool_by_id and rspb_xc_id not in evaluated_ids:
        rr = pool_by_id[rspb_xc_id]
        evaluated_ids.add(rspb_xc_id)
        wave1_items.append((rspb_xc_id, "song" if is_primary_song(str(rr.get("type") or "")) else "call", rr))

    evaluated.extend(evaluate_batch(wave1_items))

    def is_clean(c: dict[str, Any]) -> bool:
        return (
            c["rejected_reason"] is None
            and c["qa_score"] >= 88.0
            and c["snr_db"] >= 25.0
            and (not has_bn_target or c["p_target"] >= 0.70)
            and c["max_other"] <= 0.15
            and c["speech_prob"] < 0.20
        )

    if song_cands:
        primary_clean = any(is_clean(c) and is_primary_song(c["raw_type"]) for c in evaluated)
        secondary_clean = any(is_clean(c) and not is_primary_song(c["raw_type"]) and is_secondary_vocal(c["raw_type"]) for c in evaluated)
    else:
        clean_list = [c for c in evaluated if is_clean(c)]
        primary_clean = len(clean_list) >= 1
        secondary_clean = len(clean_list) >= 2

    wave2_items: list[tuple[str, str, dict[str, Any]]] = []
    if wave2 > 0:
        viable_count = sum(1 for c in evaluated if c["rejected_reason"] is None)
        added_primary = 0
        if not primary_clean:
            for _, xc_id, r in primary_list:
                if xc_id in evaluated_ids:
                    continue
                evaluated_ids.add(xc_id)
                wave2_items.append((xc_id, "song" if song_cands else "call", r))
                added_primary += 1
                if added_primary >= wave2:
                    break
        if not secondary_clean or viable_count < 2 or (not primary_clean and added_primary == 0):
            added = 0
            for _, xc_id, r in secondary_list + other_cands:
                if xc_id in evaluated_ids:
                    continue
                evaluated_ids.add(xc_id)
                wave2_items.append((xc_id, "call", r))
                added += 1
                if added >= wave2:
                    break

    if wave2_items:
        evaluated.extend(evaluate_batch(wave2_items))

    winners = select_winners(evaluated, max_winners=max_winners, min_slot_qa=min_slot_qa)

    if process_audio and winners:
        proc_dir = sp_dir / "processed"
        expected_proc_names: set[str] = set()
        for w in winners:
            fname = processed_filename(
                str(w["xc_id"]),
                int(w["slot"]),
                str(w.get("label") or "Recording"),
                str(w.get("country_code") or "XX"),
            )
            expected_proc_names.add(fname)
            src_mp3 = audio_root / str(w.get("local_path") or "")
            out_m4a = proc_dir / fname
            proc_stats = process_winner_audio(
                src_mp3,
                out_m4a,
                sci=sci,
                common=sp.get("common"),
                order_name=order_name,
                winner=w,
            )
            if proc_stats is not None:
                w["processed_path"] = str(out_m4a.relative_to(audio_root))
                w.update(proc_stats)
        if proc_dir.is_dir():
            for old_f in proc_dir.glob("*.m4a"):
                if old_f.name not in expected_proc_names:
                    old_f.unlink()

    elapsed_sec = round(time.monotonic() - t_start, 1)
    return {
        "sci": sci,
        "common": sp.get("common"),
        "taxon_class": taxon_class,
        "order_name": order_name,
        "family": family,
        "processed_at": utc_now_iso(),
        "scoring_version": scoring_version,
        "rspb_xc_id": rspb_xc_id,
        "pool_size": len(pool_by_id),
        "wave1_count": len(wave1_items),
        "wave2_count": len(wave2_items),
        "waves_run": 2 if wave2_items else 1,
        "elapsed_sec": elapsed_sec,
        "winners": winners,
        "candidates": evaluated,
    }


def write_species_metadata(audio_root: Path, rec: dict[str, Any], *, no_onnx: bool, params: dict[str, Any]) -> Path:
    cls = rec.get("taxon_class") or "Aves"
    ord_name = rec.get("order_name")
    fam = rec.get("family")
    sci = rec["sci"]
    sp_dir = species_audio_dir(audio_root, cls, ord_name, fam, sci)
    sp_dir.mkdir(parents=True, exist_ok=True)
    meta_path = sp_dir / "metadata.json"
    payload = {
        "schema_version": 2,
        "processed_at": rec.get("processed_at") or utc_now_iso(),
        "elapsed_sec": rec.get("elapsed_sec"),
        "waves_run": rec.get("waves_run", 1),
        "wave1_count": rec.get("wave1_count"),
        "wave2_count": rec.get("wave2_count"),
        "pipeline": {
            "script": "tool/species_data/curate_audio.py",
            "birdnet_model": None if no_onnx else "bnl_v3_10k_fp16.onnx",
            "vad_model": None if no_onnx else "silero_vad_v5.onnx",
            "sources": ["Xeno-canto API v3", "RSPB Bird A-Z"],
            "parameters": params,
        },
        "species": {
            "sci": sci,
            "common": rec.get("common"),
            "class": cls,
            "order": ord_name,
            "family": fam,
            "rspb_xc_id": rec.get("rspb_xc_id"),
            "xc_pool_size": rec.get("pool_size"),
        },
        "winners": rec.get("winners") or [],
        "candidates": rec.get("candidates") or [],
    }
    tmp = meta_path.with_name(f".{meta_path.name}.tmp.{os.getpid()}")
    tmp.write_text(json.dumps(payload, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    os.replace(tmp, meta_path)
    return meta_path


def write_order_reports(audio_root: Path, existing: dict[str, dict[str, Any]], *, no_onnx: bool, params: dict[str, Any]) -> None:
    by_order: dict[tuple[str, str], list[dict[str, Any]]] = {}
    for rec in existing.values():
        cls = rec.get("taxon_class") or "Aves"
        ord_name = rec.get("order_name") or "Unknown"
        by_order.setdefault((cls, ord_name), []).append(rec)

    now_iso = utc_now_iso()
    models_str = "DSP-only (`--no-onnx`)" if no_onnx else "`bnl_v3_10k_fp16.onnx` + `silero_vad_v5.onnx`"
    for (cls, ord_name), recs in by_order.items():
        recs.sort(key=lambda r: r["sci"])
        order_dir = audio_root / slug_token(cls) / slug_token(ord_name)
        order_dir.mkdir(parents=True, exist_ok=True)
        report_path = order_dir / "REPORT.md"
        lines = [
            f"# Reference Audio QA Report — {ord_name} ({cls})",
            "",
            f"- **Last updated (UTC):** `{now_iso}`",
            f"- **Pipeline & Models:** `tool/species_data/curate_audio.py` ({models_str})",
            f"- **Parameters:** `{json.dumps(params, sort_keys=True)}`",
            "- **Sources:** Xeno-canto API v3 (`q:A` / `q:B` fallback, solo-preferred) + RSPB Bird A–Z cross-check",
            f"- **Curated species:** `{len(recs)}`",
            "",
            "| Species | Family | Waves / Time | Slot 1 Winner | Slot 2 Winner | RSPB XC ID & Comparison | Folder |",
            "|---|---|---|---|---|---|---|",
        ]

        def fmt_winner(w: dict[str, Any] | None) -> str:
            if not w:
                return "—"
            cc = w.get("country_code") or "XX"
            gain_s = f", Gain `{w['gain_db']:+.1f} dB`" if w.get("gain_db") is not None else ""
            norm_s = ""
            if w.get("processed_lufs") is not None:
                kb = round((w.get("processed_bytes") or 0) / 1024.0)
                norm_s = f", Norm `{w['processed_lufs']} LUFS` / `{kb} KB`"
            return (
                f"`XC{w['xc_id']}` ({w.get('label')}, {cc}, "
                f"QA `{w.get('qa_score')}`, SNR `{w.get('snr_db')} dB`, "
                f"BN `{w.get('p_target', 0):.2f}`, VAD `{w.get('speech_prob', 0):.2f}`, "
                f"`{w.get('start_sec')}–{w.get('end_sec')}s`{gain_s}{norm_s})"
            )

        for r in recs:
            ws = {w.get("slot"): w for w in (r.get("winners") or [])}
            w1, w2 = ws.get(1), ws.get(2)
            rspb_id = r.get("rspb_xc_id")
            if rspb_id:
                cand_match = next((c for c in (r.get("candidates") or []) if str(c.get("xc_id")) == str(rspb_id)), None)
                if cand_match:
                    if cand_match.get("selected_slot"):
                        rspb_str = f"`XC{rspb_id}` (Won Slot {cand_match['selected_slot']}, QA `{cand_match.get('qa_score')}`)"
                    else:
                        rspb_str = f"`XC{rspb_id}` (Outscored: QA `{cand_match.get('qa_score')}`)"
                else:
                    rspb_str = f"`XC{rspb_id}`"
            else:
                rspb_str = "None on RSPB"
            sp_rel = f"{slug_token(r.get('family'))}/{slug_token(r['sci'])}/"
            label = f"**{r.get('common') or r['sci']}** (*{r['sci']}*)"
            waves_info = f"W{r.get('waves_run', 1)} ({len(r.get('candidates') or [])}c)" + (f" / {r['elapsed_sec']}s" if r.get("elapsed_sec") is not None else "")
            lines.append(
                f"| {label} | {r.get('family') or '—'} | {waves_info} | {fmt_winner(w1)} | {fmt_winner(w2)} | {rspb_str} | `{sp_rel}` |"
            )

        tmp = report_path.with_name(f".{report_path.name}.tmp.{os.getpid()}")
        tmp.write_text("\n".join(lines) + "\n", encoding="utf-8")
        os.replace(tmp, report_path)


def write_global_manifest(audio_root: Path, existing: dict[str, dict[str, Any]], *, no_onnx: bool, params: dict[str, Any]) -> None:
    audio_root.mkdir(parents=True, exist_ok=True)
    orders_count: dict[str, int] = {}
    species_map: dict[str, Any] = {}
    total_winners = 0
    for sci in sorted(existing):
        rec = existing[sci]
        cls = rec.get("taxon_class") or "Aves"
        ord_name = rec.get("order_name") or "Unknown"
        fam = rec.get("family") or "Unknown"
        orders_count[ord_name] = orders_count.get(ord_name, 0) + 1
        sp_rel = f"{slug_token(cls)}/{slug_token(ord_name)}/{slug_token(fam)}/{slug_token(sci)}"
        ws = rec.get("winners") or []
        total_winners += len(ws)
        species_map[sci] = {
            "common": rec.get("common"),
            "class": cls,
            "order": ord_name,
            "family": fam,
            "dir": sp_rel,
            "metadata_path": f"{sp_rel}/metadata.json",
            "processed_at": rec.get("processed_at"),
            "elapsed_sec": rec.get("elapsed_sec"),
            "waves_run": rec.get("waves_run", 1),
            "rspb_xc_id": rec.get("rspb_xc_id"),
            "winners": [
                {
                    "slot": w.get("slot"),
                    "xc_id": w.get("xc_id"),
                    "label": w.get("label"),
                    "country_code": w.get("country_code"),
                    "local_path": w.get("local_path"),
                    "processed_path": w.get("processed_path"),
                    "processed_bytes": w.get("processed_bytes"),
                    "processed_lufs": w.get("processed_lufs"),
                    "processed_peak_db": w.get("processed_peak_db"),
                    "hpf_hz": w.get("hpf_hz"),
                    "url": w.get("url"),
                    "qa_score": w.get("qa_score"),
                    "snr_db": w.get("snr_db"),
                    "gain_db": w.get("gain_db"),
                    "p_target": w.get("p_target"),
                    "start_sec": w.get("start_sec"),
                    "end_sec": w.get("end_sec"),
                    "license": w.get("license"),
                }
                for w in ws
            ],
        }

    manifest_path = audio_root / "manifest.json"
    payload = {
        "generated_at": utc_now_iso(),
        "pipeline": {
            "script": "tool/species_data/curate_audio.py",
            "birdnet_model": None if no_onnx else "bnl_v3_10k_fp16.onnx",
            "vad_model": None if no_onnx else "silero_vad_v5.onnx",
            "sources": ["Xeno-canto API v3", "RSPB Bird A-Z"],
            "parameters": params,
        },
        "total_species": len(species_map),
        "total_winners": total_winners,
        "orders": dict(sorted(orders_count.items())),
        "species": species_map,
    }
    tmp = manifest_path.with_name(f".{manifest_path.name}.tmp.{os.getpid()}")
    tmp.write_text(json.dumps(payload, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    os.replace(tmp, manifest_path)


def migrate_existing_records(
    db_path: Path,
    audio_root: Path,
    legacy_dir: Path,
    existing: dict[str, dict[str, Any]],
    *,
    no_onnx: bool,
    params: dict[str, Any],
) -> bool:
    """Move legacy `audio_candidates/XC<id>.mp3` into taxonomic folders and emit metadata.json."""
    changed = False
    tax_lookup: dict[str, dict[str, str]] = {}
    conn = sqlite3.connect(str(db_path))
    conn.row_factory = sqlite3.Row
    try:
        for r in conn.execute("SELECT sci, taxon_class, order_name, family, common FROM species"):
            tax_lookup[r["sci"]] = {
                "taxon_class": r["taxon_class"] or "Aves",
                "order_name": r["order_name"] or "",
                "family": r["family"] or "",
                "common": r["common"] or "",
            }
    finally:
        conn.close()

    for sci, rec in existing.items():
        tax = tax_lookup.get(sci, {})
        cls = rec.get("taxon_class") or tax.get("taxon_class") or "Aves"
        ord_name = rec.get("order_name") or tax.get("order_name")
        fam = rec.get("family") or tax.get("family")
        if rec.get("taxon_class") != cls or rec.get("family") != fam:
            rec["taxon_class"] = cls
            rec["order_name"] = ord_name
            rec["family"] = fam
            changed = True
        if not rec.get("processed_at"):
            rec["processed_at"] = utc_now_iso()
            changed = True

        sp_dir = species_audio_dir(audio_root, cls, ord_name, fam, sci)
        for item in [*(rec.get("candidates") or []), *(rec.get("winners") or [])]:
            xc_id = str(item.get("xc_id") or "")
            if not xc_id:
                continue
            country = item.get("country") or country_from_location(item.get("location"))
            cc = item.get("country_code") or country_to_iso2(country)
            lbl = item.get("label") or infer_label(str(item.get("raw_type") or ""))
            expected_dest = sp_dir / candidate_filename(xc_id, lbl, cc)
            expected_rel = str(expected_dest.relative_to(audio_root))
            if item.get("country") != country or item.get("country_code") != cc or item.get("local_path") != expected_rel:
                item["country"] = country
                item["country_code"] = cc
                item["local_path"] = expected_rel
                changed = True
            legacy_src = legacy_dir / f"XC{xc_id}.mp3"
            if not expected_dest.exists() and legacy_src.is_file():
                sp_dir.mkdir(parents=True, exist_ok=True)
                shutil.move(str(legacy_src), str(expected_dest))
                changed = True

        meta_path = sp_dir / "metadata.json"
        if changed or not meta_path.exists():
            write_species_metadata(audio_root, rec, no_onnx=no_onnx, params=params)
            changed = True

    return changed


def main() -> int:
    parser = argparse.ArgumentParser(description="5-Stage Automated Reference Audio QA Pipeline")
    parser.add_argument("--scope", choices=("uk", "all"), default="uk", help="Species scope (default: uk)")
    parser.add_argument("--taxon-class", help="Filter by taxonomic class (e.g. Aves)")
    parser.add_argument("--order", help="Filter by taxonomic order (e.g. Strigiformes)")
    parser.add_argument("--species", help="Comma-separated scientific names to process")
    parser.add_argument("--species-file", help="Path to newline-separated scientific names file")
    parser.add_argument("--rspb-only", action="store_true", help="Restrict to species with RSPB UK Bird A-Z entries")
    parser.add_argument("--order-by", choices=("sci", "abundance"), default="sci", help="Processing order (default: sci)")
    parser.add_argument("--limit", type=int, default=0, help="Max uncached species to process in this run (0 = all)")
    parser.add_argument("--per-slot", type=int, default=6, help="Max candidates to download/score per slot")
    parser.add_argument("--db", default="data/raw/compiled/species.db", help="Compiled SQLite DB path")
    parser.add_argument("--raw-dir", default="data/raw", help="Raw archive directory")
    parser.add_argument("--audio-dir", default="data/raw/audio", help="Output audio archive root directory")
    parser.add_argument("--reuse-dir", help="Optional existing audio dir to copy cached XC MP3s from instead of re-downloading")
    parser.add_argument("--wave1", type=int, default=4, help="Wave 1 candidates per slot before cleanliness check")
    parser.add_argument("--wave2", type=int, default=6, help="Additional Wave 2 candidates per unclean slot")
    parser.add_argument("--download-workers", type=int, default=3, help="Concurrent MP3 download threads")
    parser.add_argument("--max-winners", type=int, default=5, help="Max winners stored per species (Slots 1-2 + alternates)")
    parser.add_argument("--min-slot-qa", type=float, default=79.0, help="Min QA to force a type-matched Slot 1/2 clip before preferring higher QA")
    parser.add_argument("--scoring-version", choices=("v1", "v2"), default="v2", help="Scoring formula version")
    parser.add_argument("--no-process", action="store_true", help="Skip Stage 4 trimming + HPF + active-bird normalisation (.m4a)")
    parser.add_argument("--keep-raw", choices=("all", "winners", "primary", "none"), default="all", help="Which raw MP3s to keep on disk after processing (default: all)")
    parser.add_argument("--reprocess-only", action="store_true", help="Re-render Stage 4 .m4a files from cached winners offline without querying Xeno-canto")
    parser.add_argument("--no-onnx", action="store_true", help="Skip ONNX BirdNET/Silero checks (DSP + metadata only)")
    parser.add_argument("--refresh", action="store_true", help="Re-evaluate species already present in curated_audio.jsonl")
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parents[2]
    api_key = "" if args.reprocess_only else load_api_key(repo_root)

    raw_dir = Path(args.raw_dir)
    if not raw_dir.is_absolute():
        raw_dir = (repo_root / raw_dir).resolve()
    audio_root = Path(args.audio_dir)
    if not audio_root.is_absolute():
        audio_root = (repo_root / audio_root).resolve()
    reuse_dir: Path | None = None
    if args.reuse_dir:
        reuse_dir = Path(args.reuse_dir)
        if not reuse_dir.is_absolute():
            reuse_dir = (repo_root / reuse_dir).resolve()
    db_path = Path(args.db)
    if not db_path.is_absolute():
        db_path = (repo_root / db_path).resolve()

    params = {
        "scoring_version": args.scoring_version,
        "wave1": args.wave1,
        "wave2": args.wave2,
        "download_workers": args.download_workers,
        "max_winners": args.max_winners,
        "min_slot_qa": args.min_slot_qa,
        "max_scan_sec": 60,
        "low_snr_threshold_db": 22.0,
        "low_snr_slope": 1.8,
        "quiet_flatness_penalty_max": 12.0,
        "process_audio": not args.no_process,
        "keep_raw": args.keep_raw,
        "target_bird_db": -14.0,
        "noise_floor_cap_db": -32.0,
        "denoise_snr_threshold_db": 25.0,
        "true_peak_db": -1.5,
    }

    species_set: set[str] = set()
    if args.species:
        species_set.update(s.strip() for s in args.species.split(",") if s.strip())
    if args.species_file:
        sf_path = Path(args.species_file)
        if not sf_path.is_absolute():
            sf_path = (repo_root / sf_path).resolve()
        for ln in sf_path.read_text(encoding="utf-8").splitlines():
            s = ln.strip()
            if s and not s.startswith("#"):
                species_set.add(s)
    species_filter = species_set or None
    targets, aliases, canon_to_aliases, rspb_xc_ids = resolve_targets(
        db_path,
        raw_dir,
        scope=args.scope,
        taxon_class=args.taxon_class,
        order_filter=args.order,
        species_filter=species_filter,
        rspb_only=args.rspb_only,
        order_by=args.order_by,
    )
    if not targets:
        print("No matching target species found.", file=sys.stderr)
        return 1

    out_path = audio_root / "curated_audio.jsonl"
    out_path.parent.mkdir(parents=True, exist_ok=True)
    cand_dir = raw_dir / "audio_candidates"
    reuse_map = index_reuse_audio(reuse_dir)
    if reuse_map:
        print(f"[curate_audio] Indexed {len(reuse_map)} reusable MP3s from {reuse_dir}", flush=True)

    existing: dict[str, dict[str, Any]] = {}
    if out_path.exists():
        with out_path.open("r", encoding="utf-8") as f:
            for ln in f:
                ln = ln.strip()
                if not ln:
                    continue
                try:
                    r = json.loads(ln)
                    if r.get("sci"):
                        existing[r["sci"]] = r
                except json.JSONDecodeError:
                    continue

    def flush_jsonl() -> None:
        tmp_out = out_path.with_name(f".{out_path.name}.tmp.{os.getpid()}")
        with tmp_out.open("w", encoding="utf-8") as wf:
            for k in sorted(existing):
                wf.write(json.dumps(existing[k], separators=(",", ":"), ensure_ascii=False) + "\n")
        os.replace(tmp_out, out_path)

    if existing and migrate_existing_records(db_path, audio_root, cand_dir, existing, no_onnx=args.no_onnx, params=params):
        flush_jsonl()
        write_order_reports(audio_root, existing, no_onnx=args.no_onnx, params=params)
        write_global_manifest(audio_root, existing, no_onnx=args.no_onnx, params=params)

    if args.reprocess_only:
        target_set = {t["sci"] for t in targets} if (species_filter or args.order or args.taxon_class or args.rspb_only) else None
        reproc_scis = sorted(s for s in existing if target_set is None or s in target_set)
        if args.limit and args.limit > 0:
            reproc_scis = reproc_scis[: args.limit]
        print(f"[curate_audio] Offline --reprocess-only on {len(reproc_scis)} species in {audio_root.name}", flush=True)
        for idx, sci in enumerate(reproc_scis, start=1):
            rec = existing[sci]
            cls = rec.get("taxon_class") or "Aves"
            ord_name = rec.get("order_name")
            fam = rec.get("family")
            common = rec.get("common")
            sp_dir = species_audio_dir(audio_root, cls, ord_name, fam, sci)
            proc_dir = sp_dir / "processed"
            winners = select_winners(
                rec.get("candidates") or [],
                max_winners=args.max_winners,
                min_slot_qa=args.min_slot_qa,
            )
            rec["winners"] = winners
            expected_proc_names: set[str] = set()
            norm_cnt = 0
            for w in winners:
                fname = processed_filename(
                    str(w["xc_id"]),
                    int(w["slot"]),
                    str(w.get("label") or "Recording"),
                    str(w.get("country_code") or "XX"),
                )
                expected_proc_names.add(fname)
                src_mp3 = audio_root / str(w.get("local_path") or "")
                out_m4a = proc_dir / fname
                proc_stats = process_winner_audio(
                    src_mp3,
                    out_m4a,
                    sci=sci,
                    common=common,
                    order_name=ord_name,
                    winner=w,
                )
                if proc_stats is not None:
                    w["processed_path"] = str(out_m4a.relative_to(audio_root))
                    w.update(proc_stats)
                    norm_cnt += 1
            if proc_dir.is_dir():
                for old_f in proc_dir.glob("*.m4a"):
                    if old_f.name not in expected_proc_names:
                        old_f.unlink()
            prune_raw_mp3s(audio_root, rec, args.keep_raw)
            rec["processed_at"] = utc_now_iso()
            write_species_metadata(audio_root, rec, no_onnx=args.no_onnx, params=params)
            s_summary = ", ".join(
                f"S{w['slot']}:XC{w['xc_id']}(bird={w.get('processed_lufs')} floor={w.get('processed_floor_db')} G={w.get('applied_gain_db', 0):+.1f} dn={w.get('denoised')})"
                for w in winners
                if (w.get("slot") or 1) <= 2
            )
            print(f"[{idx}/{len(reproc_scis)}] {sci} ({common}) | norm={norm_cnt}/{len(winners)} | {s_summary}", flush=True)
        flush_jsonl()
        write_order_reports(audio_root, existing, no_onnx=args.no_onnx, params=params)
        write_global_manifest(audio_root, existing, no_onnx=args.no_onnx, params=params)
        print(f"\n[curate_audio] Reprocessed {len(reproc_scis)} species in {audio_root}", flush=True)
        return 0

    todo = [t for t in targets if args.refresh or t["sci"] not in existing]
    if args.limit and args.limit > 0:
        todo = todo[: args.limit]
    print(
        f"[curate_audio] Scope={args.scope} class={args.taxon_class or 'all'} order={args.order or 'all'} rspb_only={args.rspb_only} dir={audio_root.name} score={args.scoring_version} | targets={len(targets)} cached={sum(1 for t in targets if t['sci'] in existing)} to_run={len(todo)}",
        flush=True,
    )

    onnx_models: OnnxModels | None = None
    if not args.no_onnx and todo:
        print("[curate_audio] Loading BirdNET+ V3.0 10K + Silero VAD v5 ONNX models ...", flush=True)
        onnx_models = OnnxModels(
            raw_dir / "models",
            raw_dir / "labels" / "bnl_v3_10k_labels.csv",
            aliases,
        )

    for idx, sp in enumerate(todo, start=1):
        sci = sp["sci"]
        try:
            res = curate_species(
                sp,
                api_key=api_key,
                audio_root=audio_root,
                legacy_cand_dir=cand_dir,
                reuse_map=reuse_map,
                onnx_models=onnx_models,
                aliases_for_sci=canon_to_aliases.get(sci, []),
                rspb_xc_id=rspb_xc_ids.get(sci),
                wave1=args.wave1,
                wave2=args.wave2,
                download_workers=args.download_workers,
                max_winners=args.max_winners,
                min_slot_qa=args.min_slot_qa,
                scoring_version=args.scoring_version,
                process_audio=not args.no_process,
            )
        except Exception as exc:
            print(
                f"[{idx}/{len(todo)}] {sci} ({sp.get('common')}) | ERROR: {exc} (continuing)",
                file=sys.stderr,
                flush=True,
            )
            continue
        if res["pool_size"] == 0 and len(res["candidates"]) == 0:
            print(
                f"[{idx}/{len(todo)}] {sci} ({sp.get('common')}) | SKIPPED (0 pool & 0 candidates — keeping retryable)",
                file=sys.stderr,
                flush=True,
            )
            continue
        existing[sci] = res
        prune_raw_mp3s(audio_root, res, args.keep_raw)
        top2 = [w for w in res["winners"] if w["slot"] <= 2]
        w_summary = ", ".join(
            f"S{w['slot']}:XC{w['xc_id']}({w['label']} {w.get('country_code','XX')} QA={w['qa_score']} SNR={w['snr_db']} G={w['gain_db']:+.1f} BN={w['p_target']:.2f})"
            for w in top2
        )
        norm_cnt = sum(1 for w in res["winners"] if w.get("processed_path"))
        norm_s = f" norm={norm_cnt}/{len(res['winners'])}" if not args.no_process else ""
        print(
            f"[{idx}/{len(todo)}] {sci} ({sp.get('common')}) | W{res['waves_run']} cands={len(res['candidates'])}{norm_s} ({res['elapsed_sec']}s) | {w_summary or 'NONE'}",
            flush=True,
        )
        write_species_metadata(audio_root, res, no_onnx=args.no_onnx, params=params)
        flush_jsonl()
        write_order_reports(audio_root, existing, no_onnx=args.no_onnx, params=params)
        write_global_manifest(audio_root, existing, no_onnx=args.no_onnx, params=params)

    if existing and not todo:
        write_order_reports(audio_root, existing, no_onnx=args.no_onnx, params=params)
        write_global_manifest(audio_root, existing, no_onnx=args.no_onnx, params=params)

    print(f"\n[curate_audio] Saved {len(existing)} curated species to {out_path}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
