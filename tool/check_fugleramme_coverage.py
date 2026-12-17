#!/usr/bin/env python3
"""Check BirdNET and Perch model label coverage against Fugleramme cut-outs.

Fetches the latest Fugleramme classic artwork manifest and BirdNET aliases,
compares them against all BirdNET and Google Perch v2 model label files defined
in `lib/engine/model_catalog.dart` (plus bundled bat cut-outs in
`assets/plates/bats/`), diffs against the previous snapshot to highlight newly
added Fugleramme species, and writes updated Markdown reports and snapshot JSON.

Stdlib only (no third-party packages required). Run from the repo root:
    python3 tool/check_fugleramme_coverage.py
    python3 tool/check_fugleramme_coverage.py --check-only
    python3 tool/check_fugleramme_coverage.py --cache-dir .dev/fug_cache
"""

from __future__ import annotations

import argparse
import csv
import io
import json
import re
import ssl
import sys
import urllib.parse
import urllib.request
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path

USER_AGENT = "birdsongs.ai-coverage-checker/1.0 (https://github.com/dopeytree/birdsongs.ai)"

FUGLERAMME_BASE = "https://raw.githubusercontent.com/arnegiacomo/fugleramme/main/assets"
FUG_MANIFEST_URL = f"{FUGLERAMME_BASE}/artwork/classic/manifest.json"
FUG_ALIASES_URL = f"{FUGLERAMME_BASE}/birdnet_aliases.json"

BNL_COMMIT = "02bd0150b66fbf07f6c91d99802975822dd4d9fc"
BNL_BASE = f"https://raw.githubusercontent.com/birdnet-team/birdnet-live-app/{BNL_COMMIT}/assets/models"


@dataclass(frozen=True)
class ModelSource:
    id: str
    name: str
    url: str
    kind: str  # "csv" | "birdnet_txt" | "perch_txt"
    is_uk: bool = False


MODELS: tuple[ModelSource, ...] = (
    ModelSource(
        id="bnl-v3-10k",
        name="BirdNET+ V3.0 Global 10K",
        url=f"{BNL_BASE}/BirdNET%2B_V3.0_Global_10K_FP16_BNL_Labels.csv",
        kind="csv",
    ),
    ModelSource(
        id="plus-v3-uk",
        name="BirdNET+ V3.0 British Isles",
        url="https://huggingface.co/tphakala/BirdNET-Plus-V3.0/resolve/main/regional/british-isles/birdnet-plus-v3.0-british-isles-labels-b1.txt",
        kind="birdnet_txt",
        is_uk=True,
    ),
    ModelSource(
        id="plus-v3-global",
        name="BirdNET+ V3.0 Global Full",
        url="https://huggingface.co/tphakala/BirdNET-Plus-V3.0/resolve/main/full/birdnet-plus-v3.0-labels-b1.txt",
        kind="birdnet_txt",
    ),
    ModelSource(
        id="birdnet-v24",
        name="BirdNET v2.4",
        url="https://huggingface.co/tphakala/BirdNET-v2.4/resolve/main/labels.txt",
        kind="birdnet_txt",
    ),
    ModelSource(
        id="perch-v2-uk",
        name="Google Perch v2 British Isles",
        url="https://huggingface.co/tphakala/Perch-v2-Models/resolve/main/regional/british-isles/perch_v2_british-isles_labels.txt",
        kind="perch_txt",
        is_uk=True,
    ),
    ModelSource(
        id="perch-v2-global",
        name="Google Perch v2 Global",
        url="https://huggingface.co/tphakala/Perch-v2-Models/resolve/main/full/perch_v2_labels.txt",
        kind="perch_txt",
    ),
)

# Mirrors `PlateLibrary.v3FugSynonyms` in `lib/native/plate_library.dart`
# and `TaxonomyCanonicalizer.v3ToLegacy` in `lib/engine/taxonomy_canonicalizer.dart`.
V3_FUG_SYNONYMS: dict[str, str] = {
    "Schoeniclus schoeniclus": "emberiza-schoeniclus",
    "Schoeniclus pusillus": "emberiza-pusilla",
    "Schoeniclus rusticus": "emberiza-rustica",
    "Schoeniclus aureolus": "emberiza-aureola",
    "Granativora melanocephala": "emberiza-melanocephala",
    "Nannus troglodytes": "troglodytes-troglodytes",
    "Setophaga aestiva": "setophaga-petechia",
    "Icterus bullockiorum": "icterus-bullockii",
    "Acanthis flammea": "acanthis-cabaret",
    "Acanthis hornemanni": "acanthis-flammea",
    "Curruca curruca": "sylvia-curruca",
    "Curruca communis": "sylvia-communis",
    "Curruca nisoria": "sylvia-nisoria",
    "Curruca melanocephala": "sylvia-melanocephala",
    "Curruca hortensis": "sylvia-hortensis",
    "Curruca cantillans": "sylvia-cantillans",
    "Curruca undata": "sylvia-undata",
    "Curruca sarda": "sylvia-sarda",
    "Curruca conspicillata": "sylvia-conspicillata",
    "Curruca ruppeli": "sylvia-ruppeli",
}

BINOMIAL_RE = re.compile(r"^[A-Z][a-zA-Z-]+ [a-z][a-z-]+$")
FUG_KEY_RE = re.compile(r"^birds/(.+?)(?:-(\d+))?\.(webp|png)$")
BAT_ASSET_RE = re.compile(r"\(([a-z]+[_-][a-z]+)\)(?:-(\d+))?\.png$", re.IGNORECASE)

SOUND_CLASS_WORDS = {"Human", "Power", "Motor", "Domestic", "Home", "Background"}
NON_ANIMAL_CLASSES = (
    "sound",
    "noise",
    "human",
    "environmental",
    "mechanical",
    "anthropogenic",
    "music",
    "vehicle",
    "weather",
    "abiotic",
    "non-animal",
    "background",
    "other",
    "unknown",
)

# Minimal fallback genus hints aligned with `lib/engine/labels.dart` for
# species that only appear in Perch or v2.4 without a class column.
MAMMAL_GENERA = {
    "Felis", "Canis", "Vulpes", "Cervus", "Capreolus", "Dama", "Muntiacus",
    "Sciurus", "Meles", "Lutra", "Mustela", "Martes", "Erinaceus", "Lepus",
    "Oryctolagus", "Ovis", "Bos", "Equus", "Sus", "Rattus", "Mus",
    "Pipistrellus", "Nyctalus", "Myotis", "Plecotus", "Eptesicus", "Rhinolophus",
    "Barbastella", "Hypsugo", "Miniopterus", "Tadarida", "Vespertilio",
    "Phoca", "Halichoerus", "Tursiops", "Delphinus", "Alouatta", "Tamias", "Tamiasciurus",
}
AMPHIBIAN_GENERA = {
    "Rana", "Pelophylax", "Bufo", "Epidalea", "Hyla", "Lissotriton", "Triturus",
    "Salamandra", "Alytes", "Bombina", "Xenopus", "Lithobates", "Pseudacris",
    "Anaxyrus", "Acris", "Dryophytes", "Eleutherodactylus", "Gastrophryne",
    "Hyliola", "Incilius", "Scaphiopus", "Spea",
}
INSECT_GENERA = {
    "Gryllus", "Acheta", "Tettigonia", "Chorthippus", "Omocestus", "Pholidoptera",
    "Metrioptera", "Cicada", "Magicicada", "Neotibicen", "Oecanthus", "Nemobius",
    "Conocephalus", "Bombus", "Apis", "Vespa", "Allonemobius", "Amblycorypha",
    "Anaxipha", "Atlanticus", "Cyrtoxipha", "Eunemobius", "Hapithus", "Microcentrum",
    "Miogryllus", "Neoconocephalus", "Neonemobius", "Orchelimum", "Orocharis",
    "Phyllopalpus", "Pterophylla", "Scudderia",
}


@dataclass
class SpeciesRecord:
    sci: str
    common: str = ""
    taxon_class: str = ""  # "Aves", "Mammalia", "Amphibia", "Insecta", etc. or ""
    models: list[str] = field(default_factory=list)


def slugify(sci: str) -> str:
    return sci.strip().lower().replace(" ", "-")


def normalize_taxon_class(raw: str) -> str:
    c = raw.strip().lower()
    if not c:
        return ""
    if "aves" in c or "bird" in c:
        return "Aves"
    if "mammal" in c:
        return "Mammalia"
    if "amphib" in c:
        return "Amphibia"
    if "insect" in c:
        return "Insecta"
    return raw.strip().title()


def is_animal_label(sci: str, common: str = "", raw_cls: str = "", *, allow_same_common: bool = False) -> bool:
    if not BINOMIAL_RE.match(sci):
        return False
    if not allow_same_common and sci == common:
        return False
    if sci == "Homo sapiens":
        return False
    if sci.split(" ", 1)[0] in SOUND_CLASS_WORDS:
        return False
    c = raw_cls.lower()
    if c and any(tok in c for tok in NON_ANIMAL_CLASSES):
        return False
    return True


def fetch_text(url: str, cache_path: Path | None = None) -> str:
    if cache_path and cache_path.exists():
        return cache_path.read_text(encoding="utf-8", errors="replace")
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    ctx = ssl.create_default_context()
    with urllib.request.urlopen(req, timeout=60, context=ctx) as resp:
        text = resp.read().decode("utf-8", errors="replace")
    if cache_path:
        cache_path.parent.mkdir(parents=True, exist_ok=True)
        cache_path.write_text(text, encoding="utf-8")
    return text


def parse_model_labels(src: ModelSource, text: str) -> list[tuple[str, str, str]]:
    """Return list of (sci, common, taxon_class) for valid species rows."""
    out: list[tuple[str, str, str]] = []
    seen: set[str] = set()

    if src.kind == "csv":
        reader = csv.reader(io.StringIO(text), delimiter=";")
        header = [h.strip().lower() for h in next(reader, [])]
        i_sci = header.index("sci_name") if "sci_name" in header else 1
        i_com = header.index("com_name") if "com_name" in header else 2
        i_cls = header.index("class") if "class" in header else -1
        for row in reader:
            if len(row) <= i_sci:
                continue
            sci = " ".join(row[i_sci].strip().split())
            common = row[i_com].strip() if i_com < len(row) else ""
            raw_cls = row[i_cls].strip() if 0 <= i_cls < len(row) else ""
            if not is_animal_label(sci, common, raw_cls):
                continue
            if sci not in seen:
                seen.add(sci)
                out.append((sci, common if common != sci else "", normalize_taxon_class(raw_cls)))
        return out

    for raw_line in text.splitlines():
        line = raw_line.replace("\r", "").strip()
        if not line:
            continue
        if src.kind == "birdnet_txt":
            if "_" in line:
                parts = line.split("_")
                sci = " ".join(parts[0].strip().split())
                common = parts[1].strip() if len(parts) > 1 else ""
            else:
                sci = " ".join(line.split())
                common = ""
            if not is_animal_label(sci, common, allow_same_common=False):
                continue
        else:  # perch_txt
            sci = " ".join(line.split())
            common = ""
            if not is_animal_label(sci, allow_same_common=True):
                continue
        if sci not in seen:
            seen.add(sci)
            out.append((sci, common if common != sci else "", ""))
    return out


def load_bundled_bat_slugs(repo_root: Path) -> set[str]:
    bats_dir = repo_root / "assets" / "plates" / "bats"
    slugs: set[str] = set()
    if not bats_dir.is_dir():
        return slugs
    for path in bats_dir.iterdir():
        if path.suffix.lower() != ".png":
            continue
        decoded = urllib.parse.unquote(path.name)
        m = BAT_ASSET_RE.search(decoded)
        if m:
            slugs.add(m.group(1).lower().replace("_", "-"))
    return slugs


def resolve_fugleramme_slug(sci: str, fug_slugs: set[str], aliases: dict[str, object]) -> str | None:
    direct = slugify(sci)
    if direct in fug_slugs:
        return direct
    syn = V3_FUG_SYNONYMS.get(sci)
    if syn and syn in fug_slugs:
        return syn
    aliased = aliases.get(sci)
    if isinstance(aliased, str):
        a_slug = slugify(aliased)
        if a_slug in fug_slugs:
            return a_slug
    return None


def infer_class(sci: str, known_class: str) -> str:
    if known_class:
        return known_class
    genus = sci.split(" ", 1)[0]
    if genus in MAMMAL_GENERA:
        return "Mammalia"
    if genus in AMPHIBIAN_GENERA:
        return "Amphibia"
    if genus in INSECT_GENERA:
        return "Insecta"
    return ""


def md_escape(val: str) -> str:
    return val.replace("|", "\\|").replace("\n", " ").strip()


def update_generated_section(doc_path: Path, generated_md: str) -> None:
    start_marker = "<!-- GENERATED:START -->"
    end_marker = "<!-- GENERATED:END -->"
    if doc_path.exists():
        content = doc_path.read_text(encoding="utf-8")
        if start_marker in content and end_marker in content:
            before = content.split(start_marker, 1)[0]
            after = content.split(end_marker, 1)[1]
            new_content = f"{before}{start_marker}\n{generated_md.rstrip()}\n{end_marker}{after}"
            doc_path.write_text(new_content, encoding="utf-8")
            return
    doc_path.write_text(f"{start_marker}\n{generated_md.rstrip()}\n{end_marker}\n", encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser(description="Check BirdNET & Perch artwork coverage against Fugleramme.")
    parser.add_argument("--check-only", action="store_true", help="Print coverage summary & diff without writing docs.")
    parser.add_argument("--cache-dir", type=Path, default=None, help="Optional directory to cache downloaded manifests/labels.")
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parent.parent
    docs_dir = repo_root / "docs"
    coverage_doc = docs_dir / "fugleramme-artwork-coverage.md"
    global_doc = docs_dir / "fugleramme-missing-global.md"
    snapshot_path = docs_dir / "fugleramme-coverage-snapshot.json"

    def cache_file(name: str) -> Path | None:
        return (args.cache_dir / name) if args.cache_dir else None

    print("[fugleramme] Fetching manifest & aliases...", flush=True)
    manifest_raw = json.loads(fetch_text(FUG_MANIFEST_URL, cache_file("fug_manifest.json")))
    aliases_raw = json.loads(fetch_text(FUG_ALIASES_URL, cache_file("fug_aliases.json")))

    fug_slugs: set[str] = set()
    for key in manifest_raw:
        m = FUG_KEY_RE.match(key)
        if m:
            fug_slugs.add(m.group(1))
    bat_slugs = load_bundled_bat_slugs(repo_root)

    records: dict[str, SpeciesRecord] = {}
    model_species: dict[str, list[str]] = {}

    for src in MODELS:
        print(f"[models] Fetching {src.id} ({src.name})...", flush=True)
        txt = fetch_text(src.url, cache_file(f"{src.id}.txt"))
        parsed = parse_model_labels(src, txt)
        if not parsed:
            print(f"ERROR: parsed 0 species for {src.id}", file=sys.stderr)
            return 1
        scis: list[str] = []
        for sci, common, cls in parsed:
            scis.append(sci)
            rec = records.get(sci)
            if rec is None:
                rec = SpeciesRecord(sci=sci, common=common, taxon_class=cls)
                records[sci] = rec
            else:
                if not rec.common and common:
                    rec.common = common
                if not rec.taxon_class and cls:
                    rec.taxon_class = cls
            if src.id not in rec.models:
                rec.models.append(src.id)
        model_species[src.id] = scis
        print(f"         -> {len(scis):,} valid species", flush=True)

    # Backfill inferred non-bird classes where CSV metadata wasn't present
    for rec in records.values():
        rec.taxon_class = infer_class(rec.sci, rec.taxon_class)

    # Compute per-model coverage & missing sets
    model_stats: list[dict[str, object]] = []
    species_status: dict[str, str] = {}  # sci -> "fugleramme" | "bundled_bat" | "missing"

    for sci in records:
        if resolve_fugleramme_slug(sci, fug_slugs, aliases_raw) is not None:
            species_status[sci] = "fugleramme"
        elif slugify(sci) in bat_slugs:
            species_status[sci] = "bundled_bat"
        else:
            species_status[sci] = "missing"

    for src in MODELS:
        scis = model_species[src.id]
        fug_n = sum(1 for s in scis if species_status[s] == "fugleramme")
        bat_n = sum(1 for s in scis if species_status[s] == "bundled_bat")
        miss_n = sum(1 for s in scis if species_status[s] == "missing")
        total = len(scis)
        pct = (fug_n / total * 100.0) if total else 0.0
        model_stats.append({
            "id": src.id,
            "name": src.name,
            "is_uk": src.is_uk,
            "total": total,
            "fugleramme": fug_n,
            "bundled_bats": bat_n,
            "missing": miss_n,
            "coverage_pct": round(pct, 1),
        })

    uk_model_ids = {m.id for m in MODELS if m.is_uk}
    missing_all = sorted(
        (rec for rec in records.values() if species_status[rec.sci] == "missing"),
        key=lambda r: r.sci,
    )
    missing_uk = [rec for rec in missing_all if any(mid in uk_model_ids for mid in rec.models)]
    missing_birds_or_unknown = [rec for rec in missing_all if rec.taxon_class in ("Aves", "")]
    missing_non_birds = [rec for rec in missing_all if rec.taxon_class not in ("Aves", "")]

    # Compare against previous snapshot if it exists
    new_fug_slugs: list[str] = []
    newly_covered_models: list[str] = []
    newly_covered_uk: list[str] = []
    prev_snapshot: dict[str, object] | None = None
    if snapshot_path.exists():
        try:
            prev_snapshot = json.loads(snapshot_path.read_text(encoding="utf-8"))
        except Exception as exc:
            print(f"[warn] Could not read previous snapshot: {exc}", file=sys.stderr)

    if isinstance(prev_snapshot, dict):
        prev_slugs = set(prev_snapshot.get("fugleramme_slugs") or [])
        new_fug_slugs = sorted(fug_slugs - prev_slugs)
        prev_missing_all = set(prev_snapshot.get("missing_all_species") or [])
        prev_missing_uk = set(prev_snapshot.get("missing_uk_species") or [])
        if prev_missing_all:
            newly_covered_models = sorted(s for s in prev_missing_all if species_status.get(s) == "fugleramme")
        if prev_missing_uk:
            newly_covered_uk = sorted(s for s in prev_missing_uk if species_status.get(s) == "fugleramme")

    now_iso = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
    total_union = len(records)
    union_fug = sum(1 for s in records if species_status[s] == "fugleramme")
    union_bat = sum(1 for s in records if species_status[s] == "bundled_bat")
    union_miss = len(missing_all)

    print("\n=== Fugleramme Coverage Summary ===")
    print(f"Fugleramme classic assets: {len(manifest_raw):,} files / {len(fug_slugs):,} unique species slugs")
    print(f"Bundled birdsongs.ai bat cut-outs: {len(bat_slugs):,} unique species")
    print(f"Combined model union: {total_union:,} species ({union_fug:,} Fugleramme, {union_bat:,} bundled bats, {union_miss:,} missing)")
    for st in model_stats:
        print(
            f"  - {st['name']} ({st['id']}): {st['fugleramme']:,}/{st['total']:,} "
            f"({st['coverage_pct']}%) | bundled bats: {st['bundled_bats']} | missing: {st['missing']:,}"
        )
    print(f"British Isles missing (union of UK models): {len(missing_uk):,}")

    if prev_snapshot is not None:
        print("\n=== Diff Since Previous Snapshot ===")
        print(f"New Fugleramme slugs added upstream: {len(new_fug_slugs)}")
        if new_fug_slugs:
            print("  " + ", ".join(new_fug_slugs[:30]) + (" ..." if len(new_fug_slugs) > 30 else ""))
        print(f"Previously missing model species now covered: {len(newly_covered_models)}")
        if newly_covered_models:
            print("  " + ", ".join(newly_covered_models[:30]) + (" ..." if len(newly_covered_models) > 30 else ""))
        print(f"Previously missing UK species now covered: {len(newly_covered_uk)}")
        if newly_covered_uk:
            print("  " + ", ".join(newly_covered_uk))

    if args.check_only:
        return 0

    # Build generated section for docs/fugleramme-artwork-coverage.md
    lines: list[str] = [
        "## Live Coverage Snapshot",
        "",
        f"- **Last checked:** {now_iso}",
        f"- **Fugleramme `classic/manifest.json`:** {len(manifest_raw):,} image files across **{len(fug_slugs):,}** unique species slugs",
        f"- **Bundled `birdsongs.ai` bat cut-outs (`assets/plates/bats/`):** {len(bat_slugs):,} species",
        f"- **Combined BirdNET + Perch species union:** {total_union:,} species "
        f"(**{union_fug:,}** covered by Fugleramme, **{union_bat:,}** by bundled bats, **{union_miss:,}** missing)",
        "",
        "### Coverage by Model",
        "",
        "| Model | ID | Total Species | Fugleramme Covered | Bundled Bats | Missing | Fugleramme % |",
        "|---|---|---:|---:|---:|---:|---:|",
    ]
    for st in model_stats:
        lines.append(
            f"| {st['name']} | `{st['id']}` | {st['total']:,} | {st['fugleramme']:,} | "
            f"{st['bundled_bats']:,} | {st['missing']:,} | {st['coverage_pct']}% |"
        )

    lines.extend([
        "",
        f"### Priority 1: Missing British Isles Species ({len(missing_uk):,} species)",
        "",
        "Union of `plus-v3-uk` (BirdNET+ V3.0 British Isles) and `perch-v2-uk` (Google Perch v2 British Isles) "
        "species that have no Fugleramme cut-out and no bundled `birdsongs.ai` bat cut-out. "
        "For the complete global list across all 6 models, see [fugleramme-missing-global.md](fugleramme-missing-global.md).",
        "",
        "| Scientific Name | Common Name | Class | Models | Target Cut-out Slug |",
        "|---|---|---|---|---|",
    ])
    for rec in missing_uk:
        cls_disp = rec.taxon_class or "Unknown"
        models_disp = ", ".join(f"`{m}`" for m in rec.models if m in uk_model_ids)
        lines.append(
            f"| *{md_escape(rec.sci)}* | {md_escape(rec.common or '—')} | {md_escape(cls_disp)} | "
            f"{models_disp} | `{slugify(rec.sci)}.png` |"
        )

    update_generated_section(coverage_doc, "\n".join(lines))

    # Build docs/fugleramme-missing-global.md
    g_lines: list[str] = [
        "# Missing Fugleramme Artworks — Global BirdNET & Perch Species List",
        "",
        f"Generated on **{now_iso}** by `tool/check_fugleramme_coverage.py`.",
        "",
        f"- **Total missing across BirdNET & Perch union:** **{union_miss:,}** species "
        f"(excluding **{union_fug:,}** covered by Fugleramme and **{union_bat:,}** covered by bundled `assets/plates/bats/`).",
        f"- **Birds & Unclassified (Aves / unknown class from Perch/v2.4):** **{len(missing_birds_or_unknown):,}**",
        f"- **Known Non-Birds (Mammalia, Amphibia, Insecta, etc.):** **{len(missing_non_birds):,}**",
        "- For the Dusky Warbler analysis, methodology, and Priority 1 British Isles table, see [fugleramme-artwork-coverage.md](fugleramme-artwork-coverage.md).",
        "",
        f"## Birds & Unclassified Species ({len(missing_birds_or_unknown):,})",
        "",
        "> Note: `birdnet-v24`, `perch-v2-uk`, and `perch-v2-global` label files do not include a taxonomic class column, "
        "so species appearing only in those models without a BirdNET+ V3.0 CSV match or known non-bird genus appear with Class = `Unknown`.",
        "",
        "| Scientific Name | Common Name | Class | Models | Target Slug |",
        "|---|---|---|---|---|",
    ]
    for rec in missing_birds_or_unknown:
        cls_disp = rec.taxon_class or "Unknown"
        models_disp = ", ".join(rec.models)
        g_lines.append(
            f"| *{md_escape(rec.sci)}* | {md_escape(rec.common or '—')} | {md_escape(cls_disp)} | "
            f"{models_disp} | `{slugify(rec.sci)}.png` |"
        )

    g_lines.extend([
        "",
        f"## Known Non-Bird Species ({len(missing_non_birds):,})",
        "",
        "| Scientific Name | Common Name | Class | Models | Target Slug |",
        "|---|---|---|---|---|",
    ])
    for rec in missing_non_birds:
        models_disp = ", ".join(rec.models)
        g_lines.append(
            f"| *{md_escape(rec.sci)}* | {md_escape(rec.common or '—')} | {md_escape(rec.taxon_class)} | "
            f"{models_disp} | `{slugify(rec.sci)}.png` |"
        )

    global_doc.write_text("\n".join(g_lines) + "\n", encoding="utf-8")

    # Write machine-readable snapshot for future update diffs
    snapshot = {
        "checked_at": now_iso,
        "fugleramme_manifest_count": len(manifest_raw),
        "fugleramme_slug_count": len(fug_slugs),
        "fugleramme_slugs": sorted(fug_slugs),
        "bundled_bat_slugs": sorted(bat_slugs),
        "model_stats": model_stats,
        "union_total": total_union,
        "union_fugleramme": union_fug,
        "union_bundled_bats": union_bat,
        "union_missing": union_miss,
        "missing_uk_species": [rec.sci for rec in missing_uk],
        "missing_all_species": [rec.sci for rec in missing_all],
    }
    snapshot_path.write_text(json.dumps(snapshot, indent=2) + "\n", encoding="utf-8")
    print(f"\n[done] Updated {coverage_doc.relative_to(repo_root)}, {global_doc.relative_to(repo_root)}, and {snapshot_path.relative_to(repo_root)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
