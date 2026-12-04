"""Automated Visual QA ("No More Red Deer Jellyfish") for Codex plates.

Runs in two modes:
  1. Local SQLite mode (directly on Unraid or a local copy of `data/`):
       python qa_plates.py --tier 1 --limit 250
  2. Remote GPU worker mode (run on your 18 GB Mac MPS or RTX 3060 CUDA laptop
     while Unraid serves the Codex over LAN):
       python qa_plates.py --server http://<unraid-ip>:8090 --limit 500

Backends:
  - `bioclip`: Uses BioCLIP (`hf-hub:imageomics/bioclip` via `open_clip_torch`)
    on CUDA -> MPS -> CPU to score each plate against its species + taxonomic
    class vs. decoy classes (jellyfish/cnidaria, maps/stamps, skulls/eggs, and
    wrong animal classes).
  - `heuristic`: Zero-dependency PIL + NumPy sanity check (image integrity,
    dimensions, extreme aspect ratio, blank/uniform page, and metadata traps).
    Used automatically if PyTorch/open_clip is not installed, or via `--backend heuristic`.
"""

from __future__ import annotations

import argparse
import io
import re
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import httpx
import numpy as np
from PIL import Image

from db import connect, data_dir, init_db, log_harvest, promote_best_plate, utc_now

METADATA_TRAP_RE = re.compile(
    r"jellyfish|medusa|cnidaria|kunstformen|crossley|\bmap\b|distribution|range.?map|"
    r"stamp|postage|coat.?of.?arms|mural|\bskulls?\b|\bskelet|\bcrani|\bteeth\b|"
    r"\btooth\b|\bbrains?\b|anatom|dissect|\beggs?\b|\bnests?\b|spectrogram|sonogram",
    re.IGNORECASE,
)

CLASS_LABELS: dict[str, str] = {
    "Aves": "bird",
    "Mammalia": "mammal",
    "Amphibia": "amphibian frog or toad",
    "Insecta": "insect",
    "Reptilia": "reptile",
}


@dataclass(frozen=True)
class QAResult:
    score: float       # 0.0 .. 1.0 (higher = better match)
    status: str        # 'pass' | 'suspect' | 'mismatch'
    label: str         # short human-readable diagnostic


def heuristic_check_image(
    img: Image.Image,
    *,
    artist: str = "",
    url: str = "",
    source: str = "",
) -> QAResult:
    """Fast zero-dependency pixel + metadata sanity verifier."""
    meta = f"{artist} {url}"
    m = METADATA_TRAP_RE.search(meta)
    if m:
        return QAResult(score=0.05, status="mismatch", label=f"metadata_trap:{m.group(0).lower()}")

    w, h = img.size
    if w < 80 or h < 80:
        return QAResult(score=0.10, status="mismatch", label=f"tiny_image:{w}x{h}")

    aspect = w / max(1, h)
    if aspect > 4.5 or aspect < 0.22:
        return QAResult(score=0.22, status="suspect", label=f"extreme_aspect:{aspect:.2f}")

    rgb = img.convert("RGB")
    rgb.thumbnail((128, 128))
    arr = np.asarray(rgb, dtype=np.float32)
    std = float(arr.std())
    if std < 8.0:
        return QAResult(score=0.12, status="mismatch", label=f"blank_or_flat:std={std:.1f}")

    # Curated Fugleramme plates already passed human cutout curation
    if source == "fugleramme":
        return QAResult(score=0.95, status="pass", label="fugleramme_ok")

    return QAResult(score=0.72, status="pass", label="heuristic_ok")


class BioCLIPScorer:
    """Zero-shot biological plate verifier powered by BioCLIP (MPS / CUDA / CPU)."""

    def __init__(self, model_name: str = "hf-hub:imageomics/bioclip") -> None:
        import open_clip  # type: ignore
        import torch  # type: ignore

        self.torch = torch
        if torch.cuda.is_available():
            self.device = "cuda"
        elif getattr(torch.backends, "mps", None) and torch.backends.mps.is_available():
            self.device = "mps"
        else:
            self.device = "cpu"
        print(f"[qa] Loading {model_name} on {self.device}...", flush=True)
        self.model, _, self.preprocess = open_clip.create_model_and_transforms(model_name)
        self.model = self.model.to(self.device).eval()
        self.tokenizer = open_clip.get_tokenizer(model_name)

    def score_image(
        self,
        img: Image.Image,
        *,
        sci: str,
        common: str,
        taxon_class: str,
        artist: str = "",
        url: str = "",
        source: str = "",
    ) -> QAResult:
        # Always run fast pixel/metadata guard first
        hres = heuristic_check_image(img, artist=artist, url=url, source=source)
        if hres.status == "mismatch":
            return hres

        cls_word = CLASS_LABELS.get(taxon_class, "animal")
        pos_prompts = [
            f"a natural history illustration of {common} ({sci}), a {cls_word}",
            f"a vintage painting or drawing of {common}, a {cls_word}",
            f"a photograph of {common} ({sci}), a {cls_word}",
        ]
        decoy_prompts: list[tuple[str, str]] = [
            ("jellyfish", "a jellyfish, sea anemone, or marine cnidarian"),
            ("map_or_text", "a geographic range map, chart, diagram, or page of text"),
            ("stamp_or_coat", "a postage stamp, emblem, flag, or coat of arms"),
            ("skull_or_egg", "an animal skull, skeleton, bird egg, or empty nest"),
        ]
        for other_cls, other_word in CLASS_LABELS.items():
            if other_cls != taxon_class:
                decoy_prompts.append((f"wrong_class:{other_cls}", f"an illustration or photo of a {other_word}"))

        all_texts = pos_prompts + [p for _, p in decoy_prompts]
        torch = self.torch
        with torch.no_grad():
            image_t = self.preprocess(img.convert("RGB")).unsqueeze(0).to(self.device)
            text_t = self.tokenizer(all_texts).to(self.device)
            img_f = self.model.encode_image(image_t)
            txt_f = self.model.encode_text(text_t)
            img_f = img_f / img_f.norm(dim=-1, keepdim=True)
            txt_f = txt_f / txt_f.norm(dim=-1, keepdim=True)
            logits = (100.0 * img_f @ txt_f.T).softmax(dim=-1)[0].cpu().numpy()

        n_pos = len(pos_prompts)
        pos_prob = float(logits[:n_pos].sum())
        decoy_probs = logits[n_pos:]
        top_decoy_idx = int(np.argmax(decoy_probs))
        top_decoy_prob = float(decoy_probs[top_decoy_idx])
        top_decoy_name = decoy_prompts[top_decoy_idx][0]

        if top_decoy_prob >= 0.45 or pos_prob < 0.22:
            return QAResult(
                score=round(pos_prob, 4),
                status="mismatch",
                label=f"bioclip:{top_decoy_name}({top_decoy_prob:.2f})",
            )
        if pos_prob < 0.48 or top_decoy_prob >= 0.30:
            return QAResult(
                score=round(pos_prob, 4),
                status="suspect",
                label=f"bioclip:low_conf({pos_prob:.2f},{top_decoy_name}={top_decoy_prob:.2f})",
            )
        return QAResult(
            score=round(pos_prob, 4),
            status="pass",
            label=f"bioclip:ok({pos_prob:.2f})",
        )


def build_scorer(backend: str) -> Any:
    if backend == "heuristic":
        return None
    try:
        return BioCLIPScorer()
    except Exception as e:
        if backend == "bioclip":
            raise RuntimeError(
                "BioCLIP requested but PyTorch/open_clip is not installed. "
                "Install `pip install -r requirements-ml.txt` or pass `--backend heuristic`."
            ) from e
        print(f"[qa] BioCLIP unavailable ({e}); using fast heuristic QA backend.", flush=True)
        return None


def score_plate_image(
    scorer: BioCLIPScorer | None,
    img: Image.Image,
    *,
    sci: str,
    common: str,
    taxon_class: str,
    artist: str = "",
    url: str = "",
    source: str = "",
) -> QAResult:
    if scorer is not None:
        return scorer.score_image(
            img,
            sci=sci,
            common=common,
            taxon_class=taxon_class,
            artist=artist,
            url=url,
            source=source,
        )
    return heuristic_check_image(img, artist=artist, url=url, source=source)


def run_local_qa(
    root: Path,
    *,
    backend: str = "auto",
    max_tier: int | None = None,
    limit: int = 500,
    rescore: bool = False,
) -> dict[str, int]:
    """Runs visual QA directly against local `codex.sqlite` and cached plates."""
    init_db(root)
    scorer = build_scorer(backend)
    where = ["p.local_path IS NOT NULL", "COALESCE(p.human_verdict, '') = ''"]
    params: list[Any] = []
    if max_tier is not None:
        where.append("s.tier <= ?")
        params.append(max_tier)
    if not rescore:
        where.append("p.qa_checked_at IS NULL")

    counts = {"checked": 0, "pass": 0, "suspect": 0, "mismatch": 0, "missing_file": 0}
    with connect(root) as conn:
        rows = conn.execute(
            f"""
            SELECT p.id, p.sci, p.url, p.source, p.artist, p.local_path,
                   COALESCE(s.common_override, s.common) AS common, s.taxon_class
            FROM plates p
            JOIN species s ON s.sci = p.sci
            WHERE {' AND '.join(where)}
            ORDER BY s.tier ASC, p.is_primary DESC, p.id ASC
            LIMIT ?
            """,
            [*params, limit],
        ).fetchall()

        now = utc_now()
        touched_scis: set[str] = set()
        for r in rows:
            fpath = root / r["local_path"]
            if not fpath.exists():
                counts["missing_file"] += 1
                continue
            try:
                with Image.open(fpath) as img:
                    res = score_plate_image(
                        scorer,
                        img,
                        sci=r["sci"],
                        common=r["common"],
                        taxon_class=r["taxon_class"],
                        artist=r["artist"] or "",
                        url=r["url"] or "",
                        source=r["source"] or "",
                    )
            except Exception as e:
                res = QAResult(score=0.0, status="mismatch", label=f"corrupt_image:{e}")

            conn.execute(
                """
                UPDATE plates
                SET qa_score = ?, qa_status = ?, qa_label = ?, qa_checked_at = ?
                WHERE id = ?
                """,
                (res.score, res.status, res.label, now, r["id"]),
            )
            touched_scis.add(r["sci"])
            counts["checked"] += 1
            counts[res.status] = counts.get(res.status, 0) + 1
            if res.status != "pass":
                log_harvest(conn, r["sci"], "qa", res.status, detail=f"plate#{r['id']} {res.label}")

        for sci in touched_scis:
            promote_best_plate(conn, sci)
    return counts


def run_remote_qa(
    server_url: str,
    *,
    backend: str = "auto",
    max_tier: int | None = None,
    limit: int = 500,
) -> dict[str, int]:
    """Pulls unchecked plates from a remote Unraid Codex server, scores on local GPU, and posts results."""
    base = server_url.strip().rstrip("/")
    if not base.startswith(("http://", "https://")):
        base = f"http://{base}"
    scorer = build_scorer(backend)
    counts = {"checked": 0, "pass": 0, "suspect": 0, "mismatch": 0, "errors": 0}
    params: dict[str, Any] = {"limit": limit}
    if max_tier is not None:
        params["tier"] = max_tier

    with httpx.Client(timeout=20.0) as client:
        qresp = client.get(f"{base}/api/qa/queue", params=params)
        qresp.raise_for_status()
        items = qresp.json().get("items") or []
        print(f"[qa-remote] Pulled {len(items)} plates from {base}", flush=True)
        for item in items:
            pid = item["id"]
            try:
                img_url = f"{base}/plates/by-id/{pid}"
                r = client.get(img_url)
                if r.status_code != 200:
                    counts["errors"] += 1
                    continue
                with Image.open(io.BytesIO(r.content)) as img:
                    res = score_plate_image(
                        scorer,
                        img,
                        sci=item["sci"],
                        common=item["common"],
                        taxon_class=item["taxon_class"],
                        artist=item.get("artist") or "",
                        url=item.get("url") or "",
                        source=item.get("source") or "",
                    )
                post = client.post(
                    f"{base}/api/plates/{pid}/qa",
                    json={"qa_score": res.score, "qa_status": res.status, "qa_label": res.label},
                )
                post.raise_for_status()
                counts["checked"] += 1
                counts[res.status] = counts.get(res.status, 0) + 1
            except Exception as e:
                counts["errors"] += 1
                print(f"[qa-remote] plate#{pid} error: {e}", flush=True)
    return counts


def main() -> None:
    parser = argparse.ArgumentParser(description="birdsongs.ai Codex Plate Visual QA")
    parser.add_argument("--server", type=str, default=None, help="Remote Unraid Codex URL (e.g. http://192.168.1.50:8090)")
    parser.add_argument("--backend", choices=("auto", "bioclip", "heuristic"), default="auto")
    parser.add_argument("--tier", type=int, default=None, help="Only check species up to this tier")
    parser.add_argument("--limit", type=int, default=500)
    parser.add_argument("--rescore", action="store_true", help="Re-score already checked plates (local mode)")
    args = parser.parse_args()

    if args.server:
        summary = run_remote_qa(args.server, backend=args.backend, max_tier=args.tier, limit=args.limit)
    else:
        summary = run_local_qa(data_dir(), backend=args.backend, max_tier=args.tier, limit=args.limit, rescore=args.rescore)
    print(f"[qa] Done: {summary}")


if __name__ == "__main__":
    main()
