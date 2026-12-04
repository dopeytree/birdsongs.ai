"""SQLite + FTS5 storage layer for the birdsongs.ai Unraid Codex stack."""

from __future__ import annotations

import json
import os
import sqlite3
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Iterator

SCHEMA_SQL = """
PRAGMA journal_mode = WAL;
PRAGMA synchronous = NORMAL;
PRAGMA foreign_keys = ON;

CREATE TABLE IF NOT EXISTS species (
  sci TEXT PRIMARY KEY,
  common TEXT NOT NULL,
  taxon_class TEXT NOT NULL DEFAULT 'Aves',
  tier INTEGER NOT NULL DEFAULT 4,
  order_name TEXT,
  family TEXT,
  region TEXT,
  wingspan_cm REAL,
  mass_g REAL,
  iucn TEXT,
  gbif_key INTEGER,
  wikidata_id TEXT,
  blurb TEXT,
  blurb_url TEXT,
  tags_json TEXT NOT NULL DEFAULT '[]',
  common_override TEXT,
  family_override TEXT,
  region_override TEXT,
  wingspan_override REAL,
  mass_override REAL,
  blurb_override TEXT,
  notes TEXT,
  status TEXT NOT NULL DEFAULT 'unreviewed',
  plate_status TEXT NOT NULL DEFAULT 'pending',
  audio_status TEXT NOT NULL DEFAULT 'pending',
  traits_status TEXT NOT NULL DEFAULT 'pending',
  harvested_at TEXT,
  updated_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_species_tier ON species(tier, status, plate_status);
CREATE INDEX IF NOT EXISTS idx_species_status ON species(status);

CREATE TABLE IF NOT EXISTS plates (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  sci TEXT NOT NULL REFERENCES species(sci) ON DELETE CASCADE,
  url TEXT NOT NULL,
  source TEXT NOT NULL,
  kind TEXT NOT NULL DEFAULT 'illustration',
  artist TEXT NOT NULL DEFAULT '',
  license TEXT NOT NULL DEFAULT '',
  page_url TEXT,
  local_path TEXT,
  thumb_path TEXT,
  auto_score REAL NOT NULL DEFAULT 0.0,
  qa_score REAL,
  qa_status TEXT,
  qa_label TEXT,
  qa_checked_at TEXT,
  human_verdict TEXT,
  picked_at TEXT,
  reject_reason TEXT,
  is_primary INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL,
  UNIQUE(sci, url)
);

CREATE INDEX IF NOT EXISTS idx_plates_sci ON plates(sci, is_primary DESC, auto_score DESC);
CREATE INDEX IF NOT EXISTS idx_plates_qa ON plates(qa_status, human_verdict);

CREATE TABLE IF NOT EXISTS audio_clips (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  sci TEXT NOT NULL REFERENCES species(sci) ON DELETE CASCADE,
  url TEXT NOT NULL,
  label TEXT NOT NULL DEFAULT 'Recording',
  source TEXT NOT NULL,
  recordist TEXT NOT NULL DEFAULT '',
  location TEXT NOT NULL DEFAULT '',
  license TEXT NOT NULL DEFAULT '',
  page_url TEXT,
  local_path TEXT,
  human_verdict TEXT,
  created_at TEXT NOT NULL,
  UNIQUE(sci, url)
);

CREATE INDEX IF NOT EXISTS idx_audio_sci ON audio_clips(sci);

CREATE TABLE IF NOT EXISTS harvest_log (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  at TEXT NOT NULL,
  sci TEXT NOT NULL,
  stage TEXT NOT NULL,
  outcome TEXT NOT NULL,
  http_status INTEGER,
  detail TEXT
);

CREATE INDEX IF NOT EXISTS idx_harvest_log_at ON harvest_log(id DESC);
CREATE INDEX IF NOT EXISTS idx_harvest_log_sci ON harvest_log(sci, id DESC);

CREATE TABLE IF NOT EXISTS curation_events (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  at TEXT NOT NULL,
  sci TEXT NOT NULL,
  kind TEXT NOT NULL,
  target TEXT NOT NULL,
  verdict TEXT NOT NULL,
  note TEXT
);

CREATE VIRTUAL TABLE IF NOT EXISTS species_fts USING fts5(
  sci,
  common,
  family,
  order_name,
  region,
  blurb,
  notes
);

CREATE TRIGGER IF NOT EXISTS species_ai AFTER INSERT ON species BEGIN
  INSERT INTO species_fts(rowid, sci, common, family, order_name, region, blurb, notes)
  VALUES (new.rowid, new.sci, coalesce(new.common_override, new.common),
          coalesce(new.family_override, new.family, ''), coalesce(new.order_name, ''),
          coalesce(new.region_override, new.region, ''),
          coalesce(new.blurb_override, new.blurb, ''), coalesce(new.notes, ''));
END;

CREATE TRIGGER IF NOT EXISTS species_au AFTER UPDATE ON species BEGIN
  DELETE FROM species_fts WHERE rowid = old.rowid;
  INSERT INTO species_fts(rowid, sci, common, family, order_name, region, blurb, notes)
  VALUES (new.rowid, new.sci, coalesce(new.common_override, new.common),
          coalesce(new.family_override, new.family, ''), coalesce(new.order_name, ''),
          coalesce(new.region_override, new.region, ''),
          coalesce(new.blurb_override, new.blurb, ''), coalesce(new.notes, ''));
END;

CREATE TRIGGER IF NOT EXISTS species_ad AFTER DELETE ON species BEGIN
  DELETE FROM species_fts WHERE rowid = old.rowid;
END;
"""


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")


def data_dir() -> Path:
    p = Path(os.environ.get("CODEX_DATA_DIR", "./data")).resolve()
    p.mkdir(parents=True, exist_ok=True)
    for sub in ("thumbs", "plates", "audio", "packs"):
        (p / sub).mkdir(exist_ok=True)
    return p


def db_path(root: Path | None = None) -> Path:
    return (root or data_dir()) / "codex.sqlite"


@contextmanager
def connect(root: Path | None = None) -> Iterator[sqlite3.Connection]:
    path = db_path(root)
    conn = sqlite3.connect(str(path), timeout=30.0)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA busy_timeout = 30000")
    conn.execute("PRAGMA journal_mode = WAL")
    conn.execute("PRAGMA synchronous = NORMAL")
    conn.execute("PRAGMA foreign_keys = ON")
    try:
        yield conn
        conn.commit()
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()


def _ensure_column(conn: sqlite3.Connection, table: str, column: str, ddl: str) -> None:
    cols = {r["name"] for r in conn.execute(f"PRAGMA table_info({table})")}
    if column not in cols:
        conn.execute(f"ALTER TABLE {table} ADD COLUMN {column} {ddl}")


def init_db(root: Path | None = None) -> Path:
    base = root or data_dir()
    base.mkdir(parents=True, exist_ok=True)
    for sub in ("thumbs", "plates", "audio", "packs"):
        (base / sub).mkdir(exist_ok=True)
    with connect(base) as conn:
        conn.executescript(SCHEMA_SQL)
        # Idempotent schema migrations for existing Unraid SQLite databases.
        _ensure_column(conn, "species", "wikidata_id", "TEXT")
        _ensure_column(conn, "plates", "qa_score", "REAL")
        _ensure_column(conn, "plates", "qa_status", "TEXT")
        _ensure_column(conn, "plates", "qa_label", "TEXT")
        _ensure_column(conn, "plates", "qa_checked_at", "TEXT")
        _ensure_column(conn, "plates", "picked_at", "TEXT")
        conn.execute("CREATE INDEX IF NOT EXISTS idx_plates_qa ON plates(qa_status, human_verdict)")
    return db_path(base)


def log_harvest(
    conn: sqlite3.Connection,
    sci: str,
    stage: str,
    outcome: str,
    *,
    http_status: int | None = None,
    detail: str = "",
) -> None:
    conn.execute(
        "INSERT INTO harvest_log(at, sci, stage, outcome, http_status, detail) VALUES (?, ?, ?, ?, ?, ?)",
        (utc_now(), sci, stage, outcome, http_status, detail[:500]),
    )


def promote_best_plate(conn: sqlite3.Connection, sci: str) -> sqlite3.Row | None:
    """Marks the best non-rejected plate as primary and updates species.plate_status.

    Deprioritizes plates flagged as `qa_status = 'mismatch'` unless no cleaner
    candidate exists, and marks the species `plate_status = 'suspect'` when its
    primary plate was flagged by automated visual QA (and not yet human-verified).
    """
    conn.execute("UPDATE plates SET is_primary = 0 WHERE sci = ?", (sci,))
    best = conn.execute(
        """
        SELECT * FROM plates
        WHERE sci = ? AND COALESCE(human_verdict, '') != 'wrong'
        ORDER BY
          CASE WHEN human_verdict = 'correct' THEN 0 ELSE 1 END,
          COALESCE(picked_at, '') DESC,
          CASE COALESCE(qa_status, '') WHEN 'mismatch' THEN 2 WHEN 'suspect' THEN 1 ELSE 0 END,
          CASE kind WHEN 'cutout' THEN 0 WHEN 'illustration' THEN 1 ELSE 2 END,
          auto_score DESC,
          id ASC
        LIMIT 1
        """,
        (sci,),
    ).fetchone()
    if best is None:
        has_wrong = conn.execute(
            "SELECT 1 FROM plates WHERE sci = ? AND human_verdict = 'wrong' LIMIT 1", (sci,)
        ).fetchone()
        status = "rejected" if has_wrong else "missing"
        conn.execute("UPDATE species SET plate_status = ?, updated_at = ? WHERE sci = ?", (status, utc_now(), sci))
        return None
    conn.execute("UPDATE plates SET is_primary = 1 WHERE id = ?", (best["id"],))
    if best["human_verdict"] == "correct":
        status = "verified"
    elif best["qa_status"] in ("mismatch", "suspect"):
        status = "suspect"
    elif best["source"] == "fugleramme":
        status = "fugleramme"
    elif best["kind"] == "photo":
        status = "photo_fallback"
    else:
        status = "commons_plate"
    conn.execute("UPDATE species SET plate_status = ?, updated_at = ? WHERE sci = ?", (status, utc_now(), sci))
    return best


def apply_curation_payload(conn: sqlite3.Connection, payload: dict[str, Any]) -> int:
    """Merges an app `codex_curation.json` export into SQLite. Returns count of updated species."""
    now = utc_now()
    species_map = payload.get("species") or {}
    updated = 0
    for sci, entry in species_map.items():
        if not isinstance(entry, dict):
            continue
        exists = conn.execute("SELECT 1 FROM species WHERE sci = ?", (sci,)).fetchone()
        if not exists:
            continue
        field_verdicts = entry.get("fieldVerdicts") or {}
        overall = field_verdicts.get("overall")
        new_status = "verified" if overall == "correct" else ("flagged" if overall == "wrong" else None)

        conn.execute(
            """
            UPDATE species SET
              common_override = COALESCE(?, common_override),
              family_override = COALESCE(?, family_override),
              region_override = COALESCE(?, region_override),
              wingspan_override = COALESCE(?, wingspan_override),
              mass_override = COALESCE(?, mass_override),
              blurb_override = COALESCE(?, blurb_override),
              notes = COALESCE(?, notes),
              status = COALESCE(?, status),
              updated_at = ?
            WHERE sci = ?
            """,
            (
                entry.get("commonOverride"),
                entry.get("familyOverride"),
                entry.get("regionOverride"),
                entry.get("wingspanCmOverride"),
                entry.get("massGramsOverride"),
                entry.get("blurbOverride"),
                entry.get("notes"),
                new_status,
                now,
                sci,
            ),
        )
        pref_in = (entry.get("preferredImageUrl") or "").strip()
        chosen_correct_url: str | None = pref_in or None
        for url, verdict in (entry.get("imageVerdicts") or {}).items():
            if verdict not in ("correct", "wrong"):
                continue
            if verdict == "correct" and not chosen_correct_url:
                chosen_correct_url = url
            row = conn.execute("SELECT id FROM plates WHERE sci = ? AND url = ?", (sci, url)).fetchone()
            if row:
                conn.execute(
                    "UPDATE plates SET human_verdict = ?, picked_at = CASE WHEN ? = 'correct' THEN ? ELSE NULL END WHERE id = ?",
                    (verdict, verdict, now, row["id"]),
                )
            else:
                conn.execute(
                    """
                    INSERT OR IGNORE INTO plates(sci, url, source, kind, human_verdict, picked_at, created_at)
                    VALUES (?, ?, 'curated', 'illustration', ?, ?, ?)
                    """,
                    (sci, url, verdict, now if verdict == "correct" else None, now),
                )
        for url in entry.get("customImageUrls") or []:
            chosen_correct_url = url
            conn.execute(
                """
                INSERT INTO plates(sci, url, source, kind, artist, human_verdict, picked_at, auto_score, created_at)
                VALUES (?, ?, 'custom', 'illustration', 'Curated custom', 'correct', ?, 999.0, ?)
                ON CONFLICT(sci, url) DO UPDATE SET
                  human_verdict = 'correct',
                  picked_at = excluded.picked_at
                """,
                (sci, url, now, now),
            )
        if chosen_correct_url:
            conn.execute(
                "UPDATE plates SET human_verdict = NULL, picked_at = NULL WHERE sci = ? AND url != ? AND human_verdict = 'correct'",
                (sci, chosen_correct_url),
            )
        promote_best_plate(conn, sci)

        for url, verdict in (entry.get("audioVerdicts") or {}).items():
            if verdict in ("correct", "wrong"):
                conn.execute("UPDATE audio_clips SET human_verdict = ? WHERE sci = ? AND url = ?", (verdict, sci, url))
        updated += 1

    for ev in payload.get("events") or []:
        if not isinstance(ev, dict):
            continue
        if not all(isinstance(ev.get(k), str) for k in ("at", "sci", "kind", "target", "verdict")):
            continue
        dup = conn.execute(
            "SELECT 1 FROM curation_events WHERE at=? AND sci=? AND kind=? AND target=? AND verdict=? LIMIT 1",
            (ev["at"], ev["sci"], ev["kind"], ev["target"], ev["verdict"]),
        ).fetchone()
        if not dup:
            conn.execute(
                "INSERT INTO curation_events(at, sci, kind, target, verdict, note) VALUES (?, ?, ?, ?, ?, ?)",
                (ev["at"], ev["sci"], ev["kind"], ev["target"], ev["verdict"], ev.get("note")),
            )
    return updated


def export_curation_payload(conn: sqlite3.Connection) -> dict[str, Any]:
    """Exports SQLite human verdicts & overrides back into app `codex_curation.json` format."""
    species_out: dict[str, Any] = {}
    rows = conn.execute(
        """
        SELECT * FROM species
        WHERE status != 'unreviewed'
           OR common_override IS NOT NULL OR family_override IS NOT NULL
           OR region_override IS NOT NULL OR wingspan_override IS NOT NULL
           OR mass_override IS NOT NULL OR blurb_override IS NOT NULL
           OR notes IS NOT NULL
           OR sci IN (SELECT DISTINCT sci FROM plates WHERE human_verdict IS NOT NULL)
           OR sci IN (SELECT DISTINCT sci FROM audio_clips WHERE human_verdict IS NOT NULL)
        """
    ).fetchall()
    for r in rows:
        sci = r["sci"]
        img_verdicts: dict[str, str] = {}
        custom_urls: list[str] = []
        pref_url: str | None = None
        for p in conn.execute("SELECT url, source, human_verdict, is_primary FROM plates WHERE sci = ?", (sci,)):
            if p["human_verdict"] in ("correct", "wrong"):
                img_verdicts[p["url"]] = p["human_verdict"]
                if p["human_verdict"] == "correct" and p["is_primary"]:
                    pref_url = p["url"]
            if p["source"] == "custom":
                custom_urls.append(p["url"])
        aud_verdicts = {
            a["url"]: a["human_verdict"]
            for a in conn.execute("SELECT url, human_verdict FROM audio_clips WHERE sci = ? AND human_verdict IS NOT NULL", (sci,))
        }
        field_verdicts: dict[str, str] = {}
        if r["status"] == "verified":
            field_verdicts["overall"] = "correct"
        elif r["status"] == "flagged":
            field_verdicts["overall"] = "wrong"
        entry: dict[str, Any] = {"sci": sci, "updatedAt": r["updated_at"]}
        if r["common_override"]:
            entry["commonOverride"] = r["common_override"]
        if r["family_override"]:
            entry["familyOverride"] = r["family_override"]
        if r["region_override"]:
            entry["regionOverride"] = r["region_override"]
        if r["wingspan_override"] is not None:
            entry["wingspanCmOverride"] = r["wingspan_override"]
        if r["mass_override"] is not None:
            entry["massGramsOverride"] = r["mass_override"]
        if r["blurb_override"]:
            entry["blurbOverride"] = r["blurb_override"]
        if r["notes"]:
            entry["notes"] = r["notes"]
        if img_verdicts:
            entry["imageVerdicts"] = img_verdicts
        if pref_url:
            entry["preferredImageUrl"] = pref_url
        if custom_urls:
            entry["customImageUrls"] = custom_urls
        if aud_verdicts:
            entry["audioVerdicts"] = aud_verdicts
        if field_verdicts:
            entry["fieldVerdicts"] = field_verdicts
        species_out[sci] = entry

    events = [
        {
            "at": e["at"],
            "sci": e["sci"],
            "kind": e["kind"],
            "target": e["target"],
            "verdict": e["verdict"],
            **({"note": e["note"]} if e["note"] else {}),
        }
        for e in conn.execute("SELECT at, sci, kind, target, verdict, note FROM curation_events ORDER BY id ASC LIMIT 2000")
    ]
    return {"version": 1, "species": species_out, "events": events}
