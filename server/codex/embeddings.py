"""Offline int8 semantic embeddings & hybrid FTS5+vector search for the Codex.

Encodes every species in `codex.sqlite` (common name, scientific name, family,
order, native range, size bucket, Wikipedia/curated blurb, tags, curator notes)
into compact per-vector quantized int8 embeddings (~3.8 MB for all 10,048
species at 384 dims):
  - `packs/codex_embeddings.bin`       (int8 matrix + float16 scales)
  - `packs/codex_embeddings_index.json` (species ordering + model metadata)

Backends:
  - `bge` (`BAAI/bge-small-en-v1.5`, 384-dim via `sentence-transformers` on
    Apple Silicon MPS, NVIDIA CUDA, or CPU)
  - `hashed` (zero-dependency pure-NumPy 384-dim word+char n-gram TF-IDF
    random-sign projection, available everywhere out of the box)
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import re
import sqlite3
from pathlib import Path
from typing import Any

import httpx
import numpy as np

from db import connect, data_dir, init_db, utc_now

TOKEN_RE = re.compile(r"[a-z0-9]+")
DEFAULT_DIM = 384


def _size_words(mass_g: float | None, wingspan_cm: float | None) -> str:
    parts: list[str] = []
    if mass_g is not None and mass_g > 0:
        if mass_g < 25:
            parts.append("tiny small")
        elif mass_g < 120:
            parts.append("small")
        elif mass_g < 600:
            parts.append("medium")
        elif mass_g < 2500:
            parts.append("large")
        else:
            parts.append("huge giant")
    if wingspan_cm is not None and wingspan_cm > 0:
        parts.append(f"wingspan {round(wingspan_cm)} cm")
    return " ".join(parts)


def species_document(row: sqlite3.Row | dict[str, Any]) -> str:
    """Builds the rich field-guide text document embedded for one species."""
    common = row["common_override"] or row["common"] or ""
    sci = row["sci"] or ""
    family = row["family_override"] or row["family"] or ""
    order_name = row["order_name"] or ""
    region = row["region_override"] or row["region"] or ""
    blurb = row["blurb_override"] or row["blurb"] or ""
    notes = row["notes"] or ""
    mass = row["mass_override"] if row["mass_override"] is not None else row["mass_g"]
    wingspan = row["wingspan_override"] if row["wingspan_override"] is not None else row["wingspan_cm"]
    taxon_class = row["taxon_class"] or "Aves"
    size_txt = _size_words(mass, wingspan)
    tags_raw = row["tags_json"] or "[]"
    try:
        tags = " ".join(str(t) for t in json.loads(tags_raw))
    except Exception:
        tags = ""
    fields = [
        common,
        sci,
        taxon_class,
        family,
        order_name,
        region,
        size_txt,
        tags,
        blurb,
        notes,
    ]
    return " · ".join(f.strip() for f in fields if f and f.strip())


def _extract_features(text: str) -> list[str]:
    low = text.lower()
    words = TOKEN_RE.findall(low)
    feats: list[str] = []
    for w in words:
        feats.append(f"w:{w}")
        if len(w) >= 4:
            padded = f"<{w}>"
            for i in range(len(padded) - 3):
                feats.append(f"c:{padded[i:i+4]}")
    for i in range(len(words) - 1):
        feats.append(f"b:{words[i]}_{words[i+1]}")
    return feats


def _hash_bucket(feat: str, dim: int) -> tuple[int, float]:
    h = hashlib.blake2b(feat.encode("utf-8"), digest_size=8).digest()
    val = int.from_bytes(h, "little")
    idx = val % dim
    sign = 1.0 if ((val >> 32) & 1) == 0 else -1.0
    return idx, sign


def _encode_hashed(docs: list[str], dim: int = DEFAULT_DIM) -> np.ndarray:
    """Pure-NumPy signed-hash feature projection with sublinear TF and IDF weighting."""
    n = len(docs)
    if n == 0:
        return np.zeros((0, dim), dtype=np.float32)
    doc_feats = [_extract_features(d) for d in docs]
    df: dict[str, int] = {}
    for feats in doc_feats:
        for f in set(feats):
            df[f] = df.get(f, 0) + 1

    mat = np.zeros((n, dim), dtype=np.float32)
    for i, feats in enumerate(doc_feats):
        if not feats:
            continue
        tf: dict[str, int] = {}
        for f in feats:
            tf[f] = tf.get(f, 0) + 1
        row = mat[i]
        for f, count in tf.items():
            idx, sign = _hash_bucket(f, dim)
            idf = math.log((n + 1.0) / (df[f] + 1.0)) + 1.0
            w = (1.0 + math.log(count)) * idf
            if f.startswith("w:"):
                w *= 1.35
            row[idx] += sign * w
    norms = np.linalg.norm(mat, axis=1, keepdims=True)
    norms = np.where(norms > 1e-8, norms, 1.0)
    return (mat / norms).astype(np.float32)


def _encode_hashed_query(query: str, dim: int = DEFAULT_DIM) -> np.ndarray:
    feats = _extract_features(query)
    vec = np.zeros((dim,), dtype=np.float32)
    for f in feats:
        idx, sign = _hash_bucket(f, dim)
        vec[idx] += sign * (1.35 if f.startswith("w:") else 1.0)
    norm = float(np.linalg.norm(vec))
    return vec / norm if norm > 1e-8 else vec


def quantize_int8(vectors: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    """Symmetric per-row int8 quantization with float16 scale factors."""
    if vectors.shape[0] == 0:
        return np.zeros((0, vectors.shape[1]), dtype=np.int8), np.zeros((0,), dtype=np.float16)
    max_abs = np.max(np.abs(vectors), axis=1)
    scales = np.where(max_abs > 1e-8, max_abs / 127.0, 1.0).astype(np.float16)
    denom = scales.astype(np.float32)[:, None]
    q = np.clip(np.round(vectors / denom), -127, 127).astype(np.int8)
    return q, scales


def dequantize_int8(q: np.ndarray, scales: np.ndarray) -> np.ndarray:
    return q.astype(np.float32) * scales.astype(np.float32)[:, None]


def _normalize_rows(mat: np.ndarray, target_dim: int | None = None) -> np.ndarray:
    if mat.ndim == 1:
        mat = mat[None, :]
    if target_dim is not None and mat.shape[1] > target_dim:
        mat = mat[:, :target_dim]
    norms = np.linalg.norm(mat, axis=1, keepdims=True)
    return (mat / np.where(norms > 1e-8, norms, 1.0)).astype(np.float32)


def _encode_openai_api(
    texts: list[str],
    *,
    api_url: str,
    model: str,
    api_key: str | None = None,
    batch_size: int = 64,
    target_dim: int | None = None,
) -> np.ndarray:
    """Calls any OpenAI-compatible `/v1/embeddings` server (MLX, LM Studio, Ollama, vLLM)."""
    base = api_url.strip().rstrip("/")
    endpoint = base if base.endswith("/embeddings") else (f"{base}/embeddings" if base.endswith("/v1") else f"{base}/v1/embeddings")
    headers = {"Content-Type": "application/json"}
    if api_key:
        headers["Authorization"] = f"Bearer {api_key}"

    chunks: list[np.ndarray] = []
    with httpx.Client(timeout=httpx.Timeout(60.0, connect=10.0), headers=headers) as client:
        for i in range(0, len(texts), batch_size):
            batch = texts[i : i + batch_size]
            body: dict[str, Any] = {"model": model, "input": batch}
            r = client.post(endpoint, json=body)
            r.raise_for_status()
            data = r.json().get("data") or []
            data.sort(key=lambda item: item.get("index", 0))
            arr = np.asarray([item["embedding"] for item in data], dtype=np.float32)
            chunks.append(arr)
    if not chunks:
        return np.zeros((0, target_dim or DEFAULT_DIM), dtype=np.float32)
    return _normalize_rows(np.vstack(chunks), target_dim=target_dim)


def build_embeddings(
    root: Path,
    *,
    backend: str = "auto",
    model_name: str = "BAAI/bge-small-en-v1.5",
    max_tier: int | None = None,
    api_url: str | None = None,
    api_key: str | None = None,
    target_dim: int | None = None,
) -> dict[str, Any]:
    """Builds and saves int8 semantic embeddings under `<root>/packs/`."""
    init_db(root)
    packs = root / "packs"
    packs.mkdir(parents=True, exist_ok=True)

    where = "WHERE tier <= ?" if max_tier is not None else ""
    params = [max_tier] if max_tier is not None else []
    with connect(root) as conn:
        rows = conn.execute(
            f"""
            SELECT sci, common, taxon_class, tier, order_name, family, region,
                   wingspan_cm, mass_g, blurb, tags_json,
                   common_override, family_override, region_override,
                   wingspan_override, mass_override, blurb_override, notes
            FROM species
            {where}
            ORDER BY tier ASC, sci ASC
            """,
            params,
        ).fetchall()

    scis = [r["sci"] for r in rows]
    docs = [species_document(r) for r in rows]

    used_backend = "hashed"
    used_model = "hashed-ngram-384"
    used_api_url: str | None = None
    vecs: np.ndarray

    resolved_api_url = (api_url or os.environ.get("EMBEDDINGS_API_URL") or "").strip()
    resolved_api_key = api_key or os.environ.get("EMBEDDINGS_API_KEY")

    if backend == "openai" or (backend == "auto" and resolved_api_url):
        if not resolved_api_url:
            raise RuntimeError("OpenAI-compatible backend requested but `--api-url` / EMBEDDINGS_API_URL is empty.")
        print(f"[embed] Encoding {len(docs)} species via {resolved_api_url} ({model_name})...", flush=True)
        vecs = _encode_openai_api(
            docs,
            api_url=resolved_api_url,
            model=model_name,
            api_key=resolved_api_key,
            target_dim=target_dim,
        )
        used_backend = "openai"
        used_model = model_name
        used_api_url = resolved_api_url
    elif backend in ("auto", "bge"):
        try:
            from sentence_transformers import SentenceTransformer  # type: ignore

            st = SentenceTransformer(model_name)
            print(f"[embed] Encoding {len(docs)} species with {model_name}...", flush=True)
            vecs = st.encode(docs, batch_size=64, normalize_embeddings=True, show_progress_bar=False)
            vecs = _normalize_rows(np.asarray(vecs, dtype=np.float32), target_dim=target_dim)
            used_backend = "bge"
            used_model = model_name
        except Exception as e:
            if backend == "bge":
                raise RuntimeError(
                    "BGE backend requested but sentence-transformers is not installed. "
                    "Install `pip install -r requirements-ml.txt` or use `--backend hashed`."
                ) from e
            print(f"[embed] sentence-transformers unavailable ({e}); using zero-dependency hashed-ngram backend.", flush=True)
            vecs = _encode_hashed(docs, dim=target_dim or DEFAULT_DIM)
    else:
        vecs = _encode_hashed(docs, dim=target_dim or DEFAULT_DIM)

    dim = int(vecs.shape[1]) if vecs.ndim == 2 and vecs.shape[0] > 0 else (target_dim or DEFAULT_DIM)
    q, scales = quantize_int8(vecs)

    bin_path = packs / "codex_embeddings.bin"
    idx_path = packs / "codex_embeddings_index.json"
    with bin_path.open("wb") as f:
        f.write(q.tobytes())
        f.write(scales.tobytes())

    meta: dict[str, Any] = {
        "version": 1,
        "backend": used_backend,
        "model": used_model,
        "dim": dim,
        "count": len(scis),
        "built_at": utc_now(),
        "scis": scis,
    }
    if used_api_url:
        meta["api_url"] = used_api_url
    idx_path.write_text(json.dumps(meta), encoding="utf-8")
    print(
        f"[embed] Built {bin_path.name} ({bin_path.stat().st_size // 1024} KB) "
        f"for {len(scis)} species ({used_model}, dim={dim}, int8).",
        flush=True,
    )
    return {
        "bin_path": str(bin_path),
        "index_path": str(idx_path),
        "count": len(scis),
        "dim": dim,
        "backend": used_backend,
        "model": used_model,
        "bytes": bin_path.stat().st_size,
    }


class SemanticIndex:
    """In-memory int8 vector index for instant natural-language species search."""

    def __init__(
        self,
        scis: list[str],
        vectors: np.ndarray,
        backend: str,
        model: str,
        api_url: str | None = None,
    ) -> None:
        self.scis = scis
        self.vectors = vectors  # float32 normalized [N, dim]
        self.backend = backend
        self.model = model
        self.api_url = api_url
        self._st_model: Any = None

    @classmethod
    def load(cls, packs_dir: Path) -> SemanticIndex | None:
        bin_path = packs_dir / "codex_embeddings.bin"
        idx_path = packs_dir / "codex_embeddings_index.json"
        if not bin_path.exists() or not idx_path.exists():
            return None
        meta = json.loads(idx_path.read_text(encoding="utf-8"))
        scis: list[str] = meta.get("scis") or []
        dim = int(meta.get("dim") or DEFAULT_DIM)
        n = len(scis)
        raw = bin_path.read_bytes()
        q_bytes = n * dim
        s_bytes = n * 2
        if len(raw) < q_bytes + s_bytes:
            return None
        q = np.frombuffer(raw[:q_bytes], dtype=np.int8).reshape((n, dim))
        scales = np.frombuffer(raw[q_bytes : q_bytes + s_bytes], dtype=np.float16)
        vecs = dequantize_int8(q, scales)
        norms = np.linalg.norm(vecs, axis=1, keepdims=True)
        vecs = vecs / np.where(norms > 1e-8, norms, 1.0)
        return cls(
            scis,
            vecs.astype(np.float32),
            meta.get("backend", "hashed"),
            meta.get("model", "hashed-ngram-384"),
            api_url=meta.get("api_url"),
        )

    def _encode_query(self, query: str) -> np.ndarray | None:
        dim = int(self.vectors.shape[1])
        if self.backend == "openai":
            url = (os.environ.get("EMBEDDINGS_API_URL") or self.api_url or "").strip()
            if not url:
                return None
            try:
                arr = _encode_openai_api(
                    [query],
                    api_url=url,
                    model=self.model,
                    api_key=os.environ.get("EMBEDDINGS_API_KEY"),
                    batch_size=1,
                    target_dim=dim,
                )
                return arr[0] if len(arr) else None
            except Exception:
                # Gracefully fall back to FTS5 if the Mac/MLX server is asleep
                return None
        if self.backend == "bge":
            if self._st_model is None:
                from sentence_transformers import SentenceTransformer  # type: ignore

                self._st_model = SentenceTransformer(self.model)
            v = self._st_model.encode([query], normalize_embeddings=True, show_progress_bar=False)[0]
            return _normalize_rows(np.asarray(v, dtype=np.float32), target_dim=dim)[0]
        return _encode_hashed_query(query, dim=dim)

    def search(self, query: str, top_k: int = 30) -> list[tuple[str, float]]:
        if not self.scis or not query.strip():
            return []
        qv = self._encode_query(query)
        if qv is None:
            return []
        scores = self.vectors @ qv
        k = min(top_k, len(self.scis))
        top_idx = np.argpartition(-scores, k - 1)[:k]
        top_idx = top_idx[np.argsort(-scores[top_idx])]
        return [(self.scis[int(i)], round(float(scores[int(i)]), 4)) for i in top_idx if float(scores[int(i)]) > 0.02]


def hybrid_search(
    conn: sqlite3.Connection,
    query: str,
    *,
    index: SemanticIndex | None = None,
    tier: int | None = None,
    status: str | None = None,
    plate_status: str | None = None,
    limit: int = 30,
) -> list[dict[str, Any]]:
    """Reciprocal Rank Fusion of SQLite FTS5 BM25 + int8 vector semantic search."""
    q = query.strip()
    if not q:
        return []

    rrf: dict[str, float] = {}
    reasons: dict[str, list[str]] = {}
    cand_limit = max(limit * 3, 60)

    # 1. Exact/prefix LIKE match on common/scientific name (highest boost)
    like = f"%{q.lower()}%"
    exact_rows = conn.execute(
        """
        SELECT sci FROM species
        WHERE lower(sci) LIKE ? OR lower(COALESCE(common_override, common)) LIKE ?
        ORDER BY tier ASC, common ASC
        LIMIT ?
        """,
        (like, like, cand_limit),
    ).fetchall()
    for rank, r in enumerate(exact_rows):
        sci = r["sci"]
        rrf[sci] = rrf.get(sci, 0.0) + 2.0 / (25.0 + rank)
        reasons.setdefault(sci, []).append("name")

    # 2. SQLite FTS5 match across common, sci, family, region, blurb, notes
    tokens = TOKEN_RE.findall(q.lower())
    if tokens:
        fts_query = " OR ".join(f'"{t}"*' for t in tokens[:8])
        try:
            fts_rows = conn.execute(
                """
                SELECT sci FROM species_fts
                WHERE species_fts MATCH ?
                ORDER BY bm25(species_fts)
                LIMIT ?
                """,
                (fts_query, cand_limit),
            ).fetchall()
            for rank, r in enumerate(fts_rows):
                sci = r["sci"]
                rrf[sci] = rrf.get(sci, 0.0) + 1.2 / (40.0 + rank)
                reasons.setdefault(sci, []).append("fts")
        except sqlite3.OperationalError:
            pass

    # 3. Semantic int8 cosine similarity search
    if index is not None:
        for rank, (sci, sim) in enumerate(index.search(q, top_k=cand_limit)):
            rrf[sci] = rrf.get(sci, 0.0) + (1.0 + sim) / (45.0 + rank)
            reasons.setdefault(sci, []).append(f"vec:{sim:.2f}")

    if not rrf:
        return []

    ranked_scis = sorted(rrf.keys(), key=lambda s: -rrf[s])[:cand_limit]
    placeholders = ",".join("?" for _ in ranked_scis)
    where = [f"s.sci IN ({placeholders})"]
    params: list[Any] = list(ranked_scis)
    if tier is not None:
        where.append("s.tier = ?")
        params.append(tier)
    if status:
        where.append("s.status = ?")
        params.append(status)
    if plate_status:
        if plate_status == "missing":
            where.append("s.plate_status IN ('missing', 'rejected')")
        else:
            where.append("s.plate_status = ?")
            params.append(plate_status)

    rows = conn.execute(
        f"""
        SELECT s.sci, COALESCE(s.common_override, s.common) AS common, s.taxon_class, s.tier,
               COALESCE(s.family_override, s.family) AS family,
               COALESCE(s.region_override, s.region) AS region,
               COALESCE(s.wingspan_override, s.wingspan_cm) AS wingspan_cm,
               COALESCE(s.mass_override, s.mass_g) AS mass_g,
               s.status, s.plate_status, s.audio_status,
               p.thumb_path, p.local_path, p.kind AS plate_kind, p.qa_status
        FROM species s
        LEFT JOIN plates p ON p.sci = s.sci AND p.is_primary = 1
        WHERE {' AND '.join(where)}
        """,
        params,
    ).fetchall()
    by_sci = {r["sci"]: dict(r) for r in rows}
    out: list[dict[str, Any]] = []
    for sci in ranked_scis:
        item = by_sci.get(sci)
        if not item:
            continue
        item["score"] = round(rrf[sci], 5)
        item["matched_by"] = reasons.get(sci, [])
        out.append(item)
        if len(out) >= limit:
            break
    return out


def main() -> None:
    parser = argparse.ArgumentParser(description="Build compact int8 semantic embeddings for birdsongs.ai Codex")
    parser.add_argument("--backend", choices=("auto", "openai", "bge", "hashed"), default="auto")
    parser.add_argument("--model", type=str, default="BAAI/bge-small-en-v1.5")
    parser.add_argument("--api-url", type=str, default=None, help="OpenAI-compatible /v1/embeddings base URL (MLX / LM Studio / Ollama)")
    parser.add_argument("--api-key", type=str, default=None, help="Optional Bearer token for the embeddings server")
    parser.add_argument("--dim", type=int, default=None, help="Optional Matryoshka dimension slice (e.g. 384 or 512 for Qwen3-Embedding)")
    parser.add_argument("--tier", type=int, default=None, help="Only embed species up to this tier")
    args = parser.parse_args()
    build_embeddings(
        data_dir(),
        backend=args.backend,
        model_name=args.model,
        max_tier=args.tier,
        api_url=args.api_url,
        api_key=args.api_key,
        target_dim=args.dim,
    )


if __name__ == "__main__":
    main()
