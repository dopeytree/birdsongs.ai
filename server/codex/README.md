# birdsongs.ai Codex Backend (Unraid + Mac/3060 GPU Pipeline)

Self-hosted, resumable Codex backend that harvests, verifies, indexes, and
packages all **10,048 BirdNET+ species** (plates, 160 px WebP thumbnails,
traits, Wikidata/Wikipedia blurbs, normalized M4A reference calls, automated
BioCLIP visual QA, and compact `int8` semantic search embeddings).

---

## 1. Run 24/7 on Unraid (Docker Compose)

1. Copy `server/codex/` to `/mnt/user/appdata/birdsongs-codex/`.
2. Start via Unraid **Compose Manager** or SSH:
   ```bash
   cd /mnt/user/appdata/birdsongs-codex
   CODEX_HOST_DATA=/mnt/user/appdata/birdsongs-codex/data docker compose up -d --build
   ```
3. Open the Review & Diagnostics UI:
   - `http://<unraid-ip>:8090/review`
   - `http://<unraid-ip>:8090/stats`

### Useful Harvester Commands (Unraid or Local)
```bash
python harvester.py --bootstrap-only          # Index 10,048 species + Fugleramme + AVONET masses
python harvester.py --tier 1 --limit 50       # Harvest 50 UK / Life List species
python harvester.py --retry-errors --limit 50 # Retry only rate-limited/errored species
python harvester.py --retry-missing --tier 1  # Fill missing plates/traits/audio in Tier 1
```

---

## 2. Automated Visual QA on Your 18 GB Mac (MPS) or RTX 3060 (CUDA)

Run **BioCLIP** remotely against Unraid over LAN to automatically flag mismatched
plates (such as marine/wrong-class Wikimedia files) before you review them:

```bash
cd server/codex
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt -r requirements-ml.txt

# Score up to 500 unchecked plates on your Mac (MPS) or 3060 (CUDA) and push verdicts to Unraid:
python qa_plates.py --server http://<unraid-ip>:8090 --tier 1 --limit 500

# Or run the zero-dependency pixel/metadata heuristic check directly on Unraid CPU:
docker compose exec codex-server python qa_plates.py --backend heuristic --tier 1 --limit 500
```

Flagged plates automatically demote below cleaner candidates and appear under
**QA Suspect / Mismatch** in `/review`.

---

## 3. Build Compact `int8` Semantic Search Embeddings & Offline Release Packs

```bash
# Build int8 semantic embeddings (uses BAAI/bge-small-en-v1.5 if sentence-transformers is installed,
# or falls back to the zero-dependency hashed-ngram 384-dim index):
python embeddings.py --tier 1       # UK & Life List
python embeddings.py                # Full 10K (~3.8 MB int8 binary)

# Export vacuumed SQLite snapshot + WebP thumb pack + int8 embeddings + SHA-256 manifest.json:
docker compose exec codex-server python pack.py --tier 1
docker compose exec codex-server python pack.py
```

Outputs land in `data/packs/`:
- `manifest.json` (SHA-256 checksums, counts, download URLs)
- `codex-<tier>.sqlite.gz` (vacuumed, stripped of `harvest_log`)
- `thumbs-<tier>.tar.gz` (160 px WebP wall thumbnails)
- `codex_embeddings.bin` + `codex_embeddings_index.json` (`int8` search vectors)
- `curation-export.json` (human verdicts & overrides ledger)

---

## 4. Unified API Endpoints (Ready for App Cutover)

| Endpoint | Purpose |
| :--- | :--- |
| `GET /api/catalog` | Compact full-catalog metadata feed (`ETag`-cached) |
| `GET /api/species/{sci}/card` | Single-request BirdCard payload (traits, blurb, plates, audio, QA) |
| `GET /api/search?q=...` | Hybrid FTS5 + `int8` semantic search (*"tiny brown wren hedges"*) |
| `GET /thumbs/{sci}.webp` | 160 px WebP wall thumbnail |
| `GET /plates/{sci}` & `/plates/by-id/{id}` | Full-res WebP plate + `X-Plate-Kind` / `X-Plate-Artist` headers |
| `GET /audio/{id}.m4a` | Normalized 64 kbps Apple-playable M4A call |
| `GET/POST /api/curation` | Bidirectional curation sync with `birdsongs.ai` |
| `GET /api/qa/queue` & `POST /api/plates/{id}/qa` | Remote GPU BioCLIP worker queue & submission |
| `POST /api/pack/build` & `GET /pack/manifest.json` | Build & fetch versioned offline release packs |

---

## 5. Run the Automated Backend Test Suite

```bash
python3 -m unittest discover -s server/codex -p "test_*.py" -v
```
