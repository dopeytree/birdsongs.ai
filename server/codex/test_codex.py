"""Comprehensive automated test suite for the birdsongs.ai Codex backend."""

from __future__ import annotations

import gzip
import io
import json
import os
import sqlite3
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path

from fastapi.testclient import TestClient
from PIL import Image, ImageDraw

sys.path.insert(0, str(Path(__file__).resolve().parent))

import db  # noqa: E402
import embeddings  # noqa: E402
import harvester  # noqa: E402
import pack  # noqa: E402
import qa_plates  # noqa: E402
import server  # noqa: E402


def _make_test_image(color_bg: tuple[int, int, int], *, pattern: bool = True, size: tuple[int, int] = (320, 240)) -> bytes:
    img = Image.new("RGB", size, color_bg)
    if pattern:
        draw = ImageDraw.Draw(img)
        draw.ellipse((40, 30, size[0] - 40, size[1] - 30), fill=(180, 75, 45), outline=(30, 25, 20), width=4)
        draw.line((20, 20, size[0] - 20, size[1] - 20), fill=(250, 240, 210), width=5)
    buf = io.BytesIO()
    img.save(buf, format="WEBP", quality=85)
    return buf.getvalue()


class CodexBackendTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        os.environ["CODEX_DATA_DIR"] = str(self.root)
        server._semantic_cache = (0.0, None)
        db.init_db(self.root)
        self._seed_sample_data()

    def tearDown(self) -> None:
        server._semantic_cache = (0.0, None)
        self._tmp.cleanup()

    def _seed_sample_data(self) -> None:
        now = db.utc_now()
        # Create sample WebP images on disk
        deer_good_raw = _make_test_image((238, 229, 206), pattern=True)
        deer_bad_raw = _make_test_image((240, 240, 240), pattern=False)  # flat blank image
        wren_raw = _make_test_image((238, 229, 206), pattern=True)
        owl_raw = _make_test_image((225, 220, 210), pattern=True)

        deer_good_plate, deer_good_thumb = harvester.save_image_and_thumb(
            self.root, "Cervus elaphus", "https://example.com/red_deer.jpg", deer_good_raw
        )
        deer_bad_plate, deer_bad_thumb = harvester.save_image_and_thumb(
            self.root, "Cervus elaphus", "https://example.com/kunstformen_jellyfish.jpg", deer_bad_raw
        )
        wren_plate, wren_thumb = harvester.save_image_and_thumb(
            self.root, "Nannus troglodytes", "https://example.com/wren.png", wren_raw
        )
        owl_plate, owl_thumb = harvester.save_image_and_thumb(
            self.root, "Tyto alba", "https://example.com/barn_owl.png", owl_raw
        )

        # Fake cached m4a file for wren
        audio_path = self.root / "audio" / "nannus-troglodytes_1.m4a"
        audio_path.write_bytes(b"\x00\x00\x00\x20ftypM4A " + b"\x00" * 2048)

        with db.connect(self.root) as conn:
            conn.executemany(
                """
                INSERT INTO species(
                  sci, common, taxon_class, tier, order_name, family, region,
                  wingspan_cm, mass_g, iucn, blurb, tags_json, harvested_at, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                [
                    (
                        "Cervus elaphus",
                        "Red Deer",
                        "Mammalia",
                        1,
                        "Artiodactyla",
                        "Cervidae",
                        "Europe, Scotland",
                        None,
                        140000.0,
                        "LC",
                        "One of the largest deer species inhabiting European woodlands and moorland.",
                        '["mammal","woodland"]',
                        now,
                        now,
                    ),
                    (
                        "Nannus troglodytes",
                        "Eurasian Wren",
                        "Aves",
                        1,
                        "Passeriformes",
                        "Troglodytidae",
                        "United Kingdom, Europe",
                        15.0,
                        10.0,
                        "LC",
                        "A tiny brown songbird with a stubby cocked tail and loud trilling song in hedgerows.",
                        '["songbird","garden"]',
                        now,
                        now,
                    ),
                    (
                        "Tyto alba",
                        "Barn Owl",
                        "Aves",
                        2,
                        "Strigiformes",
                        "Tytonidae",
                        "Worldwide",
                        85.0,
                        330.0,
                        "LC",
                        "A ghostly white nocturnal hunter with a heart-shaped face that glides silently over meadows.",
                        '["nocturnal","raptor"]',
                        now,
                        now,
                    ),
                ],
            )
            conn.executemany(
                """
                INSERT INTO plates(
                  sci, url, source, kind, artist, license, local_path, thumb_path, auto_score, created_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                [
                    (
                        "Cervus elaphus",
                        "https://example.com/kunstformen_jellyfish.jpg",
                        "commons_cat",
                        "illustration",
                        "Kunstformen der Natur jellyfish",
                        "PD",
                        deer_bad_plate,
                        deer_bad_thumb,
                        95.0,
                        now,
                    ),
                    (
                        "Cervus elaphus",
                        "https://example.com/red_deer.jpg",
                        "commons_cat",
                        "illustration",
                        "Joseph Wolf Red Deer",
                        "PD",
                        deer_good_plate,
                        deer_good_thumb,
                        70.0,
                        now,
                    ),
                    (
                        "Nannus troglodytes",
                        "https://example.com/wren.png",
                        "fugleramme",
                        "cutout",
                        "John Gould",
                        "CC BY-SA 4.0",
                        wren_plate,
                        wren_thumb,
                        500.0,
                        now,
                    ),
                    (
                        "Tyto alba",
                        "https://example.com/barn_owl.png",
                        "fugleramme",
                        "cutout",
                        "The von Wright brothers",
                        "CC BY-SA 4.0",
                        owl_plate,
                        owl_thumb,
                        500.0,
                        now,
                    ),
                ],
            )
            conn.execute(
                """
                INSERT INTO audio_clips(sci, url, label, source, recordist, location, license, local_path, created_at)
                VALUES (?, ?, 'Song', 'Xeno-canto', 'Ed', 'UK', 'CC BY-SA', ?, ?)
                """,
                ("Nannus troglodytes", "https://example.com/wren.mp3", "audio/nannus-troglodytes_1.m4a", now),
            )
            for sci in ("Cervus elaphus", "Nannus troglodytes", "Tyto alba"):
                db.promote_best_plate(conn, sci)

    def test_v3_synonyms_tags_and_plate_scoring(self) -> None:
        self.assertEqual(harvester.V3_FUG_SYNONYMS["Nannus troglodytes"], "troglodytes-troglodytes")
        self.assertEqual(harvester.V3_FUG_SYNONYMS["Curruca communis"], "sylvia-communis")
        self.assertEqual(harvester.score_plate("File:Kunstformen_jellyfish.jpg", "Cervus elaphus", "Red Deer"), -1.0)
        self.assertGreater(
            harvester.score_plate("File:John_Gould_Erithacus_rubecula.jpg", "Erithacus rubecula", "European Robin"),
            100.0,
        )
        self.assertEqual(harvester.compute_species_tags("Tyto alba", "Barn Owl", "Aves", "Tytonidae", "Strigiformes"), ["owls", "nocturnal"])
        self.assertEqual(harvester.compute_species_tags("Astur gentilis", "Eurasian Goshawk", "Aves"), ["raptors"])
        self.assertEqual(harvester.compute_species_tags("Cervus elaphus", "Red Deer", "Mammalia"), ["mammal"])

    def test_wiki_measurement_extractor_handles_units_and_skips_eggs_and_antlers(self) -> None:
        ws, mg = harvester.extract_wiki_measurements(
            "The common kingfisher has a wingspan of 24–26 cm (9.4–10.2 in). "
            "Each egg weighs 4.3 g. Adult birds weigh 34–46 g.",
            taxon_class="Aves",
        )
        self.assertEqual(ws, 25.0)
        self.assertEqual(mg, 40.0)

        ws2, mg2 = harvester.extract_wiki_measurements(
            "Stags carry antlers weighing up to 15 kg. "
            "Adult red deer males typically weigh 160 to 240 kg (350 to 530 lb).",
            taxon_class="Mammalia",
        )
        self.assertIsNone(ws2)
        self.assertEqual(mg2, 200000.0)

        ws3, mg3 = harvester.extract_wiki_measurements(
            "Males have a 89 to 122 cm (35 to 48 in) wingspan and a body mass of 0.8–1.2 kg.",
            taxon_class="Aves",
        )
        self.assertEqual(ws3, 105.5)
        self.assertEqual(mg3, 1000.0)

    def test_local_qa_demotes_jellyfish_and_promotes_good_deer_plate(self) -> None:
        # Initially the higher-auto_score bad jellyfish plate was primary
        with db.connect(self.root) as conn:
            before = conn.execute(
                "SELECT url FROM plates WHERE sci = 'Cervus elaphus' AND is_primary = 1"
            ).fetchone()
            self.assertIn("jellyfish", before["url"])

        summary = qa_plates.run_local_qa(self.root, backend="heuristic", limit=50)
        self.assertEqual(summary["checked"], 4)
        self.assertEqual(summary["mismatch"], 1)
        self.assertEqual(summary["pass"], 3)

        # After QA, the clean Red Deer plate must be promoted automatically!
        with db.connect(self.root) as conn:
            after = conn.execute(
                "SELECT url, qa_status FROM plates WHERE sci = 'Cervus elaphus' AND is_primary = 1"
            ).fetchone()
            self.assertEqual(after["url"], "https://example.com/red_deer.jpg")
            self.assertEqual(after["qa_status"], "pass")

    def test_embeddings_quantization_and_hybrid_search(self) -> None:
        res = embeddings.build_embeddings(self.root, backend="hashed")
        self.assertEqual(res["count"], 3)
        self.assertEqual(res["dim"], 384)
        idx = embeddings.SemanticIndex.load(self.root / "packs")
        self.assertIsNotNone(idx)
        assert idx is not None

        with db.connect(self.root) as conn:
            wren_hits = embeddings.hybrid_search(conn, "tiny brown cocked tail hedgerows", index=idx, limit=5)
            self.assertTrue(wren_hits)
            self.assertEqual(wren_hits[0]["sci"], "Nannus troglodytes")

            owl_hits = embeddings.hybrid_search(conn, "ghostly white nocturnal hunter meadows", index=idx, limit=5)
            self.assertTrue(owl_hits)
            self.assertEqual(owl_hits[0]["sci"], "Tyto alba")

    def test_fastapi_unified_endpoints_remote_qa_and_pack_manifest(self) -> None:
        client = TestClient(server.app)

        # 1. Health & Stats
        h = client.get("/health")
        self.assertEqual(h.status_code, 200)
        self.assertTrue(h.json()["ok"])

        st = client.get("/stats")
        self.assertEqual(st.status_code, 200)
        self.assertEqual(st.json()["total_species"], 3)

        # 2. Compact catalog + dynamic ETag invalidation on update
        cat = client.get("/api/catalog")
        self.assertEqual(cat.status_code, 200)
        self.assertEqual(cat.json()["count"], 3)
        etag1 = cat.headers["ETag"]
        self.assertIn("mammal", cat.json()["items"][0]["tags"] + cat.json()["items"][1]["tags"])

        # 3. Unified BirdCard endpoint
        card = client.get("/api/species/Nannus troglodytes/card")
        self.assertEqual(card.status_code, 200)
        cjson = card.json()
        self.assertEqual(cjson["common"], "Eurasian Wren")
        self.assertEqual(len(cjson["plates"]), 1)
        self.assertEqual(len(cjson["audio"]), 1)
        self.assertTrue(cjson["audio"][0]["url"].startswith("/audio/"))

        # Serve cached plate, thumb, plate-by-id, and audio
        self.assertEqual(client.get("/thumbs/Nannus troglodytes.webp").status_code, 200)
        self.assertEqual(client.get("/plates/Nannus troglodytes").status_code, 200)
        self.assertEqual(client.get(cjson["plates"][0]["url"]).status_code, 200)
        self.assertEqual(client.get(cjson["audio"][0]["url"]).status_code, 200)

        # 4. Remote QA queue + submission
        q = client.get("/api/qa/queue?tier=1")
        self.assertEqual(q.status_code, 200)
        q_items = q.json()["items"]
        bad = next(x for x in q_items if "jellyfish" in x["url"])
        submit = client.post(
            f"/api/plates/{bad['id']}/qa",
            json={"qa_score": 0.04, "qa_status": "mismatch", "qa_label": "bioclip:jellyfish(0.92)"},
        )
        self.assertEqual(submit.status_code, 200)
        # Verify server demoted jellyfish and promoted red_deer.jpg
        deer_card = client.get("/api/species/Cervus elaphus/card").json()
        self.assertEqual(deer_card["plates"][0]["remote_url"], "https://example.com/red_deer.jpg")

        # 5. Build offline pack via API (tier 1 only!) and verify manifest + stripped harvest_log
        built = client.post("/api/pack/build", json={"tier": 1, "include_embeddings": True, "embeddings_backend": "hashed"})
        self.assertEqual(built.status_code, 200)
        manifest = built.json()["manifest"]
        self.assertEqual(manifest["tier"], 1)
        self.assertEqual(manifest["counts"]["species"], 2)  # Tier 1 excludes Tyto alba (tier 2)
        self.assertEqual(manifest["counts"]["thumbs"], 2)
        self.assertIn("embeddings_bin", manifest["artifacts"])

        # Manifest and downloadable artifacts work over HTTP
        mresp = client.get("/pack/manifest.json")
        self.assertEqual(mresp.status_code, 200)
        sqlite_resp = client.get(manifest["artifacts"]["sqlite_gz"]["url"])
        self.assertEqual(sqlite_resp.status_code, 200)
        raw_db = gzip.decompress(sqlite_resp.content)
        tmp_db = self.root / "verify_pack.sqlite"
        tmp_db.write_bytes(raw_db)
        with sqlite3.connect(str(tmp_db)) as conn:
            self.assertEqual(conn.execute("SELECT COUNT(*) FROM species").fetchone()[0], 2)
            self.assertEqual(conn.execute("SELECT COUNT(*) FROM harvest_log").fetchone()[0], 0)

        thumbs_resp = client.get(manifest["artifacts"]["thumbs_tar_gz"]["url"])
        self.assertEqual(thumbs_resp.status_code, 200)
        with tarfile.open(fileobj=io.BytesIO(thumbs_resp.content), mode="r:gz") as tar:
            names = sorted(tar.getnames())
            self.assertEqual(names, ["Cervus elaphus.webp", "Nannus troglodytes.webp"])

        # 6. Hybrid semantic search via /api/search now uses freshly built int8 index and honors tier filter!
        sr = client.get("/api/search", params={"q": "tiny brown cocked tail hedgerows"})
        self.assertEqual(sr.status_code, 200)
        sjson = sr.json()
        self.assertTrue(sjson["semantic"])
        self.assertEqual(sjson["items"][0]["sci"], "Nannus troglodytes")
        # Tyto alba is tier 2, so filtering tier=1 excludes it from Barn Owl search
        sr_t1 = client.get("/api/search", params={"q": "Barn Owl", "tier": 1})
        self.assertEqual(sr_t1.status_code, 200)
        self.assertNotIn("Tyto alba", [x["sci"] for x in sr_t1.json()["items"]])

        # 7. Bidirectional curation sync (verifies ETag also updates on species edit!)
        cur = client.post(
            "/api/curation",
            json={
                "version": 1,
                "species": {
                    "Cervus elaphus": {
                        "sci": "Cervus elaphus",
                        "updatedAt": "2099-01-01T00:00:00Z",
                        "imageVerdicts": {
                            "https://example.com/kunstformen_jellyfish.jpg": "wrong",
                            "https://example.com/red_deer.jpg": "correct",
                        },
                        "notes": "Verified red deer plate",
                    }
                },
                "events": [],
            },
        )
        self.assertEqual(cur.status_code, 200)
        self.assertEqual(cur.json()["updated_species"], 1)
        self.assertIn("Cervus elaphus", cur.json()["merged"]["species"])
        etag2 = client.get("/api/catalog").headers["ETag"]
        self.assertNotEqual(etag1, etag2)

        # 8. Clicking between multiple alternative plates promotes the most recently picked one
        # and clears the 'correct' verdict on previously picked siblings
        plates_before = client.get("/api/species/Cervus elaphus").json()["plates"]
        p1, p2 = plates_before[0]["id"], plates_before[1]["id"]
        self.assertEqual(client.post(f"/api/plates/{p1}/verdict", json={"verdict": "correct"}).json()["primary_plate_id"], p1)
        self.assertEqual(client.post(f"/api/plates/{p2}/verdict", json={"verdict": "correct"}).json()["primary_plate_id"], p2)
        plates_mid = {p["id"]: p for p in client.get("/api/species/Cervus elaphus").json()["plates"]}
        self.assertEqual(plates_mid[p2]["human_verdict"], "correct")
        self.assertIsNone(plates_mid[p1]["human_verdict"])
        self.assertEqual(client.post(f"/api/plates/{p1}/verdict", json={"verdict": "correct"}).json()["primary_plate_id"], p1)

        # 9. Root redirects to /review and Review HTML UI renders cleanly with single <main>
        root_r = client.get("/", follow_redirects=False)
        self.assertIn(root_r.status_code, (302, 307))
        self.assertEqual(root_r.headers["location"], "/review")
        rv = client.get("/review")
        self.assertEqual(rv.status_code, 200)
        self.assertIn("QA Suspect / Mismatch", rv.text)
        self.assertEqual(rv.text.count("<main>"), 1)


if __name__ == "__main__":
    unittest.main()
