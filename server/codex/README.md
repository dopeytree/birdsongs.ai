# birdsongs.ai Codex Server (Unraid Docker Compose)

Polite 24/7 harvester, SQLite + FTS5 catalog, WebP thumbnail/plate/audio cache,
species-by-species browser Review UI, and offline pack exporter for **birdsongs.ai**.

## Quick Start on Unraid

1. Copy `server/codex/` to your Unraid appdata share, e.g. `/mnt/user/appdata/birdsongs-codex/`.
2. Start the stack (via Unraid **Compose Manager** plugin or SSH):
   ```bash
   cd /mnt/user/appdata/birdsongs-codex
   CODEX_HOST_DATA=/mnt/user/appdata/birdsongs-codex/data docker compose up -d --build
   ```
3. Open the Review & Diagnostics UI in your browser:
   - `http://<your-unraid-ip>:8090/review`
   - `http://<your-unraid-ip>:8090/stats`
4. Point the **birdsongs.ai** Mac/iPhone app at your Unraid box:
   - Open **Menu → Data → Codex server URL** and enter `http://<your-unraid-ip>:8090` (or your Tailscale MagicDNS URL).
   - Plates and thumbnails stream directly from Unraid at LAN speed, and your in-app **Correct / Wrong / Edit** curations sync cleanly!

## Local Test on Mac (without Docker)

```bash
cd server/codex
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
python harvester.py --bootstrap-only
python harvester.py --tier 1 --limit 10
uvicorn server:app --reload --port 8090
```

## Export Offline Release Packs

```bash
docker compose exec codex-server python pack.py --tier 1   # UK & Life List pack
docker compose exec codex-server python pack.py            # Full 10K pack
```

Outputs land in `/data/packs/` (`codex-*.sqlite.gz`, `thumbs-*.tar.gz`, `curation-export.json`), ready to feed into your Mac's 18 GB unified memory for **BioCLIP visual verification** and **int8 text/audio embeddings** in Stage 4.
