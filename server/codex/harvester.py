"""Polite, resumable 24/7 Codex harvester for Unraid Docker Compose.

Bootstraps the full ~10,048 BirdNET+ species list, ingests Fugleramme's
manifest + 10,661-species bird_sizes.csv, assigns Tiers 1..4 (UK & Ireland
first -> Fugleramme 896 -> Global 10K), and harvests:
  1. Vintage plates (Fugleramme -> Wikimedia Commons categories -> Commons
     illustration search -> Wikidata P18 -> optional iNaturalist CC photo),
     generating 160 px WebP thumbnails for 100+ birds/sec Codex streaming.
  2. GBIF taxonomy, Wikidata wingspan/range/IUCN, and Wikipedia blurbs.
  3. Up to 2 Apple-playable normalized M4A reference calls (GBIF/Xeno-canto +
     iNaturalist) via ffmpeg.
  4. Full structured `harvest_log` diagnostics for every species & error.
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import io
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path
from typing import Any

import httpx
from PIL import Image

from db import connect, data_dir, init_db, log_harvest, promote_best_plate, utc_now

USER_AGENT = "BirdsongCodexHarvester/0.1 (https://github.com/dopeytree/birdsongs.ai)"

BNL_COMMIT = "02bd0150b66fbf07f6c91d99802975822dd4d9fc"
SHARED_LABELS_URL = (
    f"https://raw.githubusercontent.com/birdnet-team/birdnet-live-app/{BNL_COMMIT}"
    "/assets/models/BirdNET%2B_V3.0_Global_10K_FP16_BNL_Labels.csv"
)
UK_LABELS_URL = (
    "https://huggingface.co/tphakala/BirdNET-Plus-V3.0/resolve/main/"
    "regional/british-isles/birdnet-plus-v3.0-british-isles-labels-b1.txt"
)
TIER3_REGIONAL_URLS: tuple[tuple[str, str], ...] = (
    (
        "western_palearctic.txt",
        "https://huggingface.co/tphakala/BirdNET-Plus-V3.0/resolve/main/"
        "regional/western-palearctic/birdnet-plus-v3.0-western-palearctic-labels-b1.txt",
    ),
    (
        "north_america_east.txt",
        "https://huggingface.co/tphakala/BirdNET-Plus-V3.0/resolve/main/"
        "regional/north-america-east/birdnet-plus-v3.0-north-america-east-labels-b1.txt",
    ),
    (
        "north_america_west.txt",
        "https://huggingface.co/tphakala/BirdNET-Plus-V3.0/resolve/main/"
        "regional/north-america-west/birdnet-plus-v3.0-north-america-west-labels-b1.txt",
    ),
)
FUGLERAMME_BASE = "https://raw.githubusercontent.com/arnegiacomo/fugleramme/main/assets"
FUG_MANIFEST_URL = f"{FUGLERAMME_BASE}/artwork/classic/manifest.json"
FUG_ALIASES_URL = f"{FUGLERAMME_BASE}/birdnet_aliases.json"
FUG_SIZES_URL = f"{FUGLERAMME_BASE}/bird_sizes.csv"

# BirdNET+ V3.0 -> Fugleramme slug bridge (recovering classic European/NA species
# renamed between BirdNET v2.4 and BirdNET+ V3.0).
V3_FUG_SYNONYMS: dict[str, str] = {
    "Schoeniclus schoeniclus": "emberiza-schoeniclus",
    "Schoeniclus pusillus": "emberiza-pusilla",
    "Schoeniclus rusticus": "emberiza-rustica",
    "Schoeniclus aureolus": "emberiza-aureola",
    "Granativora melanocephala": "emberiza-melanocephala",
    "Melophus melanocephalus": "emberiza-melanocephala",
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

IUCN_QIDS: dict[str, str] = {
    "Q211005": "LC",
    "Q719675": "NT",
    "Q278113": "VU",
    "Q11394": "EN",
    "Q219127": "CR",
    "Q239509": "EW",
    "Q237350": "EX",
    "Q3245245": "DD",
}

LENGTH_TO_CM: dict[str, float] = {
    "Q174728": 1.0,      # centimetre
    "Q11573": 100.0,     # metre
    "Q174789": 0.1,      # millimetre
    "Q218593": 2.54,     # inch
}

MASS_TO_G: dict[str, float] = {
    "Q41803": 1.0,       # gram
    "Q11570": 1000.0,    # kilogram
    "Q3241121": 0.001,   # milligram
    "Q100995": 453.592,  # pound
}

_NUM = r"(\d+(?:,\d{3})*(?:\.\d+)?)"
_RANGE = rf"{_NUM}(?:\s*(?:[-–—]|to)\s*{_NUM})?"
_LEN_UNIT = r"(mm|millimet(?:re|er)s?|cm|centimet(?:re|er)s?|m|met(?:re|er)s?|in|inch(?:es)?|ft|feet|foot)\b"
_MASS_UNIT = r"(mg|milligrams?|g|grams?|kg|kilograms?|oz|ounces?|lbs?|pounds?)\b"

_WINGSPAN_AFTER_RE = re.compile(
    rf"\bwingspans?\b[^.;\n]{{0,45}}?{_RANGE}\s*{_LEN_UNIT}",
    re.IGNORECASE,
)
_WINGSPAN_BEFORE_RE = re.compile(
    rf"{_RANGE}\s*{_LEN_UNIT}(?:\s*\([^)]{{1,35}}\))?\s+(?:in\s+)?wingspan\b",
    re.IGNORECASE,
)
_MASS_AFTER_RE = re.compile(
    rf"\b(?:weigh(?:s|ing)?|body\s+mass|adult\s+weight|weight|mass)\b[^.;\n]{{0,55}}?{_RANGE}\s*{_MASS_UNIT}",
    re.IGNORECASE,
)
_BAD_MASS_CONTEXT_RE = re.compile(
    r"\b(?:egg|eggs|clutch|chick|chicks|nestling|fledgling|hatchling|brain|heart|liver|"
    r"newborn|birth|calf|fawn|antler|antlers|horn|horns|tusk|skull|feather|nest)\b",
    re.IGNORECASE,
)


def _to_float(raw: str) -> float:
    return float(raw.replace(",", ""))


def _convert_length_cm(val: float, unit: str) -> float:
    u = unit.lower()
    if u.startswith("mm") or u.startswith("millimet"):
        return val * 0.1
    if u.startswith("cm") or u.startswith("centimet"):
        return val
    if u == "m" or u.startswith("met"):
        return val * 100.0
    if u.startswith("in"):
        return val * 2.54
    if u.startswith("f"):
        return val * 30.48
    return val


def _convert_mass_g(val: float, unit: str) -> float:
    u = unit.lower()
    if u.startswith("mg") or u.startswith("milligram"):
        return val * 0.001
    if u.startswith("kg") or u.startswith("kilogram"):
        return val * 1000.0
    if u == "g" or u.startswith("gram"):
        return val
    if u.startswith("oz") or u.startswith("ounce"):
        return val * 28.3495
    if u.startswith("lb") or u.startswith("pound"):
        return val * 453.592
    return val


def extract_wiki_measurements(
    text: str,
    taxon_class: str = "Aves",
) -> tuple[float | None, float | None]:
    """Extracts adult (wingspan_cm, mass_g) from Wikipedia plain-text article prose."""
    if not text:
        return None, None
    # Scan lead + Description sections (up to 20k chars covers long bird articles)
    snippet = text[:20000]

    wingspan_cm: float | None = None
    if taxon_class != "Amphibia":
        lo_ws, hi_ws = (5.0, 370.0) if taxon_class == "Aves" else ((0.3, 35.0) if taxon_class == "Insecta" else (10.0, 180.0))
        for pat in (_WINGSPAN_AFTER_RE, _WINGSPAN_BEFORE_RE):
            for m in pat.finditer(snippet):
                v1 = _to_float(m.group(1))
                v2 = _to_float(m.group(2)) if m.group(2) else v1
                unit = m.group(3)
                cm = _convert_length_cm((v1 + v2) / 2.0, unit)
                if lo_ws <= cm <= hi_ws:
                    wingspan_cm = round(cm, 1)
                    break
            if wingspan_cm is not None:
                break

    mass_g: float | None = None
    lo_m, hi_m = (
        (1.5, 160_000.0) if taxon_class == "Aves"
        else ((1.5, 200_000_000.0) if taxon_class == "Mammalia" else (0.01, 5_000.0))
    )
    for m in _MASS_AFTER_RE.finditer(snippet):
        # Only inspect the same sentence immediately before the mass phrase
        ctx_before = snippet[max(0, m.start() - 55) : m.start()].rsplit(".", 1)[-1].rsplit("\n", 1)[-1]
        if _BAD_MASS_CONTEXT_RE.search(ctx_before):
            continue
        v1 = _to_float(m.group(1))
        v2 = _to_float(m.group(2)) if m.group(2) else v1
        unit = m.group(3)
        g = _convert_mass_g((v1 + v2) / 2.0, unit)
        if lo_m <= g <= hi_m:
            mass_g = round(g, 1)
            break

    return wingspan_cm, mass_g


_AVONET_MASS_CACHE: dict[str, dict[str, float]] = {}


def _load_avonet_masses(root: Path) -> dict[str, float]:
    cache_file = (root / "packs" / "_bootstrap_cache" / "bird_sizes.csv").resolve()
    key = str(cache_file)
    if key in _AVONET_MASS_CACHE:
        return _AVONET_MASS_CACHE[key]
    out: dict[str, float] = {}
    if cache_file.exists():
        try:
            for row in csv.DictReader(io.StringIO(cache_file.read_text(encoding="utf-8"))):
                sci = (row.get("scientific_name") or "").strip()
                mg = row.get("mass_g")
                if sci and mg:
                    try:
                        out[sci] = float(mg)
                    except ValueError:
                        pass
        except Exception:
            pass
    if out:
        _AVONET_MASS_CACHE[key] = out
    return out


# Taxonomic & contextual tag rules aligned 1:1 with `lib/native/bird_tags.dart`
_ORDER_TO_TAG: dict[str, str] = {
    "accipitriformes": "raptors", "falconiformes": "raptors", "cathartiformes": "raptors",
    "strigiformes": "owls", "anseriformes": "waterfowl", "pelecaniformes": "herons",
    "ciconiiformes": "herons", "piciformes": "woodpeckers", "columbiformes": "pigeons",
    "apodiformes": "swallows",
}
_FAMILY_TO_TAG: dict[str, str] = {
    "accipitridae": "raptors", "falconidae": "raptors", "pandionidae": "raptors", "cathartidae": "raptors",
    "strigidae": "owls", "tytonidae": "owls", "anatidae": "waterfowl",
    "charadriidae": "waders", "scolopacidae": "waders", "haematopodidae": "waders",
    "recurvirostridae": "waders", "burhinidae": "waders",
    "laridae": "gulls", "stercorariidae": "gulls",
    "ardeidae": "herons", "ciconiidae": "herons", "threskiornithidae": "herons",
    "corvidae": "corvids", "paridae": "tits", "aegithalidae": "tits", "remizidae": "tits",
    "fringillidae": "finches", "turdidae": "thrushes", "muscicapidae": "thrushes",
    "sylviidae": "warblers", "phylloscopidae": "warblers", "acrocephalidae": "warblers",
    "locustellidae": "warblers", "cettiidae": "warblers", "parulidae": "warblers",
    "picidae": "woodpeckers", "hirundinidae": "swallows", "apodidae": "swallows",
    "columbidae": "pigeons", "troglodytidae": "songbirds", "sittidae": "songbirds",
    "certhiidae": "songbirds", "regulidae": "songbirds", "sturnidae": "songbirds",
    "passeridae": "songbirds", "emberizidae": "songbirds", "motacillidae": "songbirds",
    "alaudidae": "songbirds", "prunellidae": "songbirds", "cardinalidae": "songbirds",
    "icteridae": "songbirds",
}
_GENUS_TO_TAG: dict[str, str] = {
    "accipiter": "raptors", "astur": "raptors", "buteo": "raptors", "falco": "raptors",
    "aquila": "raptors", "haliaeetus": "raptors", "circus": "raptors", "milvus": "raptors",
    "pandion": "raptors", "pernis": "raptors", "gyps": "raptors", "elanus": "raptors",
    "strix": "owls", "tyto": "owls", "asio": "owls", "bubo": "owls", "athene": "owls",
    "otus": "owls", "megascops": "owls", "glaucidium": "owls", "aegolius": "owls",
    "anas": "waterfowl", "anser": "waterfowl", "branta": "waterfowl", "cygnus": "waterfowl",
    "aythya": "waterfowl", "mareca": "waterfowl", "spatula": "waterfowl", "tadorna": "waterfowl",
    "mergus": "waterfowl", "bucephala": "waterfowl", "melanitta": "waterfowl", "somateria": "waterfowl",
    "charadrius": "waders", "anarhynchus": "waders", "pluvialis": "waders", "vanellus": "waders",
    "calidris": "waders", "tringa": "waders", "numenius": "waders", "limosa": "waders",
    "gallinago": "waders", "scolopax": "waders", "haematopus": "waders", "recurvirostra": "waders",
    "himantopus": "waders", "actitis": "waders", "arenaria": "waders",
    "larus": "gulls", "chroicocephalus": "gulls", "ichthyaetus": "gulls", "rissa": "gulls",
    "sterna": "gulls", "sternula": "gulls", "thalasseus": "gulls", "chlidonias": "gulls",
    "ardea": "herons", "egretta": "herons", "bubulcus": "herons", "botaurus": "herons",
    "ixobrychus": "herons", "nycticorax": "herons", "ciconia": "herons", "platalea": "herons",
    "threskiornis": "herons", "plegadis": "herons",
    "corvus": "corvids", "coloeus": "corvids", "pica": "corvids", "garrulus": "corvids",
    "cyanocitta": "corvids", "pyrrhocorax": "corvids", "nucifraga": "corvids",
    "parus": "tits", "cyanistes": "tits", "periparus": "tits", "lophophanes": "tits",
    "poecile": "tits", "baeolophus": "tits", "aegithalos": "tits",
    "fringilla": "finches", "carduelis": "finches", "chloris": "finches", "spinus": "finches",
    "linaria": "finches", "acanthis": "finches", "pyrrhula": "finches", "loxia": "finches",
    "coccothraustes": "finches", "haemorhous": "finches", "carpodacus": "finches", "serinus": "finches",
    "turdus": "thrushes", "erithacus": "thrushes", "luscinia": "thrushes", "phoenicurus": "thrushes",
    "saxicola": "thrushes", "oenanthe": "thrushes", "sialia": "thrushes", "catharus": "thrushes",
    "muscicapa": "thrushes", "ficedula": "thrushes",
    "sylvia": "warblers", "curruca": "warblers", "phylloscopus": "warblers", "acrocephalus": "warblers",
    "locustella": "warblers", "cettia": "warblers", "hippolais": "warblers", "setophaga": "warblers",
    "dendrocopos": "woodpeckers", "dryobates": "woodpeckers", "dryocopus": "woodpeckers",
    "picus": "woodpeckers", "picoides": "woodpeckers", "melanerpes": "woodpeckers", "colaptes": "woodpeckers",
    "hirundo": "swallows", "delichon": "swallows", "riparia": "swallows", "apus": "swallows", "tachymarptis": "swallows",
    "columba": "pigeons", "streptopelia": "pigeons", "zenaida": "pigeons",
    "troglodytes": "songbirds", "nannus": "songbirds", "sitta": "songbirds", "certhia": "songbirds",
    "regulus": "songbirds", "sturnus": "songbirds", "passer": "songbirds", "emberiza": "songbirds",
    "schoeniclus": "songbirds", "motacilla": "songbirds", "anthus": "songbirds", "alauda": "songbirds",
    "prunella": "songbirds", "cardinalis": "songbirds",
}
_COMMON_TAG_PATTERNS: list[tuple[re.Pattern[str], str]] = [
    (re.compile(r"\b(owl|owlet|boobook)\b", re.I), "owls"),
    (re.compile(r"\b(hawk|eagle|falcon|buzzard|kite|harrier|kestrel|osprey|vulture|merlin|hobby|goshawk|sparrowhawk|caracara|condor)\b", re.I), "raptors"),
    (re.compile(r"\b(duck|goose|swan|teal|wigeon|mallard|pintail|shoveler|gadwall|pochard|scaup|eider|scoter|merganser|goldeneye|shelduck)\b", re.I), "waterfowl"),
    (re.compile(r"\b(plover|sandpiper|curlew|snipe|woodcock|lapwing|oystercatcher|avocet|stilt|godwit|whimbrel|redshank|greenshank|dunlin|dotterel|killdeer)\b", re.I), "waders"),
    (re.compile(r"\b(gull|tern|kittiwake|skua|jaeger)\b", re.I), "gulls"),
    (re.compile(r"\b(heron|egret|bittern|stork|ibis|spoonbill)\b", re.I), "herons"),
    (re.compile(r"\b(crow|raven|rook|jackdaw|magpie|jay|chough|nutcracker)\b", re.I), "corvids"),
    (re.compile(r"\b(tit|titmouse|chickadee|bushtit)\b", re.I), "tits"),
    (re.compile(r"\b(finch|linnet|siskin|crossbill|redpoll|brambling|serin|grosbeak|hawfinch|bullfinch|greenfinch|goldfinch|chaffinch)\b", re.I), "finches"),
    (re.compile(r"\b(thrush|blackbird|robin|redwing|fieldfare|nightingale|redstart|wheatear|stonechat|whinchat|bluebird|flycatcher|chat)\b", re.I), "thrushes"),
    (re.compile(r"\b(warbler|chiffchaff|blackcap|whitethroat|yellowthroat|parula|goldcrest|firecrest)\b", re.I), "warblers"),
    (re.compile(r"\b(woodpecker|sapsucker|flicker|wryneck|piculet)\b", re.I), "woodpeckers"),
    (re.compile(r"\b(swallow|martin|swift|swiftlet)\b", re.I), "swallows"),
    (re.compile(r"\b(pigeon|dove)\b", re.I), "pigeons"),
    (re.compile(r"\b(wren|nuthatch|treecreeper|starling|sparrow|bunting|lark|wagtail|pipit|dunnock|cardinal|junco|oriole|tanager|vireo|kinglet|shrike|waxwing|dipper)\b", re.I), "songbirds"),
]
_NOCTURNAL_RE = re.compile(
    r"\b(owl|owlet|boobook|nightjar|nighthawk|poorwill|whip-poor-will|potoo|frogmouth|oilbird|night heron|bittern|stone-curlew|thick-knee|corncrake|bat)\b",
    re.I,
)


def compute_species_tags(
    sci: str,
    common: str,
    taxon_class: str = "Aves",
    family: str | None = None,
    order_name: str | None = None,
) -> list[str]:
    """Computes canonical tag IDs matching `lib/native/bird_tags.dart`."""
    tags: list[str] = []
    if taxon_class == "Mammalia":
        tags.append("mammal")
    elif taxon_class == "Amphibia":
        tags.append("amphibian")
    elif taxon_class == "Insecta":
        tags.append("insect")
    else:
        group: str | None = None
        fam = (family or "").strip().lower()
        ord_n = (order_name or "").strip().lower()
        if fam and fam in _FAMILY_TO_TAG:
            group = _FAMILY_TO_TAG[fam]
        elif ord_n and ord_n in _ORDER_TO_TAG:
            group = _ORDER_TO_TAG[ord_n]
        if not group and sci.strip():
            genus = sci.strip().split()[0].lower()
            group = _GENUS_TO_TAG.get(genus)
        if not group:
            for pat, tid in _COMMON_TAG_PATTERNS:
                if pat.search(common):
                    group = tid
                    break
        if group:
            tags.append(group)

    if "owls" in tags or _NOCTURNAL_RE.search(common):
        tags.append("nocturnal")
    return tags

BAD_PLATE_RE = re.compile(
    r"crossley|\bmap\b|stamp|mural|distribution|taxiderm|kunstformen|jellyfish|medusa|cnidaria|"
    r"\bskulls?\b|\bskelet|\bcrani|\bteeth\b|\btooth\b|\bbrains?\b|anatom|dissect|\beggs?\b|\bnests?\b|"
    r"\.svg$|\.ogg$|\.pdf$|\.webm$| & ",
    re.IGNORECASE,
)

GOOD_ARTISTS = [
    (re.compile(r"albin|selby|frivald|bewick|edwards|donovan|lewin|martinet|nederlandsche vogelen", re.I), 100.0),
    (re.compile(r"keulemans", re.I), 85.0),
    (re.compile(r"naumann|gould", re.I), 75.0),
    (re.compile(r"buffon|audubon|lilford|thorburn|jardine|dresser|wolf|fuertes|wilson", re.I), 60.0),
    (re.compile(r"wellcome|engraving|lithograph|bhl|biodiversity", re.I), 40.0),
]

FUG_ARTISTS = {
    "gould": "John Gould",
    "vonwright": "The von Wright brothers, Svenska Fåglar",
    "audubon": "John James Audubon",
    "fuertes": "Louis Agassiz Fuertes",
    "dresser": "H. E. Dresser, A History of the Birds of Europe",
    "keulemans": "J. G. Keulemans",
    "wilson": "Alexander Wilson",
    "levaillant": "François Levaillant",
    "swainson": "William Swainson",
}


def slugify(sci: str) -> str:
    return re.sub(r"\s+", "-", sci.strip().lower())


def url_hash(url: str) -> str:
    return hashlib.sha1(url.encode("utf-8")).hexdigest()[:16]


def score_plate(title: str, sci: str, common: str, *, wide: bool = False) -> float:
    t = re.sub(r"^File:", "", title)
    if BAD_PLATE_RE.search(t):
        return -1.0
    low = t.lower()
    squashed = re.sub(r"[\s_-]", "", low)
    s = 10.0
    for pattern, bonus in GOOD_ARTISTS:
        if pattern.search(t):
            s += bonus
            break
    if re.sub(r"\s+", "", sci.lower()) in squashed:
        s += 150.0 if wide else 50.0
    elif common and re.sub(r"[\s_-]", "", common.lower()) in squashed:
        s += 110.0 if wide else 25.0
    if re.search(r" (and|et|und) ", low):
        s -= 35.0
    return max(0.0, s)


def make_client() -> httpx.Client:
    return httpx.Client(
        timeout=httpx.Timeout(20.0, connect=10.0),
        follow_redirects=True,
        headers={"User-Agent": USER_AGENT},
    )


def _fetch_text_cached(client: httpx.Client, url: str, cache_file: Path) -> str:
    """Fetches a bootstrap metadata file with 2 retries and local cache fallback."""
    cache_file.parent.mkdir(parents=True, exist_ok=True)
    last_err: Exception | None = None
    for attempt in range(2):
        try:
            r = client.get(url)
            if r.status_code == 200 and r.text.strip():
                cache_file.write_text(r.text, encoding="utf-8")
                return r.text
            last_err = RuntimeError(f"HTTP {r.status_code}")
        except Exception as e:
            last_err = e
        if attempt == 0:
            time.sleep(1.0)
    if cache_file.exists() and cache_file.stat().st_size > 0:
        return cache_file.read_text(encoding="utf-8")
    raise last_err or RuntimeError(f"Failed to fetch {url}")


def bootstrap_catalog(root: Path, client: httpx.Client) -> dict[str, Any]:
    """Loads BirdNET+ 10K species, UK Tier-1 list, Fugleramme manifest & 10,661 body masses."""
    init_db(root)
    cache_dir = root / "packs" / "_bootstrap_cache"
    print("[bootstrap] Downloading BirdNET+ 10K labels, UK list, Fugleramme manifest & bird_sizes.csv...")

    labels_txt = _fetch_text_cached(client, SHARED_LABELS_URL, cache_dir / "birdnet_labels.csv")
    uk_scis: set[str] = set()
    try:
        uk_txt = _fetch_text_cached(client, UK_LABELS_URL, cache_dir / "uk_labels.txt")
        for line in uk_txt.splitlines():
            line = line.strip()
            if "_" in line:
                uk_scis.add(line.split("_", 1)[0].strip())
    except Exception as e:
        print(f"[bootstrap] UK list skipped: {e}")

    tier3_scis: set[str] = set()
    for cache_name, reg_url in TIER3_REGIONAL_URLS:
        try:
            reg_txt = _fetch_text_cached(client, reg_url, cache_dir / cache_name)
            for line in reg_txt.splitlines():
                line = line.strip()
                if "_" in line:
                    tier3_scis.add(line.split("_", 1)[0].strip())
        except Exception as e:
            print(f"[bootstrap] Regional list {cache_name} skipped: {e}")

    fug_manifest: dict[str, Any] = {}
    fug_aliases: dict[str, str] = {}
    masses: dict[str, float] = {}
    try:
        fug_manifest = json.loads(_fetch_text_cached(client, FUG_MANIFEST_URL, cache_dir / "fug_manifest.json"))
    except Exception as e:
        print(f"[bootstrap] Fugleramme manifest warning: {e}")
    try:
        fug_aliases = json.loads(_fetch_text_cached(client, FUG_ALIASES_URL, cache_dir / "fug_aliases.json"))
    except Exception as e:
        print(f"[bootstrap] Fugleramme aliases warning: {e}")
    try:
        sizes_txt = _fetch_text_cached(client, FUG_SIZES_URL, cache_dir / "bird_sizes.csv")
        for row in csv.DictReader(io.StringIO(sizes_txt)):
            sci = (row.get("scientific_name") or "").strip()
            mg = row.get("mass_g")
            if sci and mg:
                try:
                    masses[sci] = float(mg)
                except ValueError:
                    pass
    except Exception as e:
        print(f"[bootstrap] Fugleramme sizes warning: {e}")

    # Index Fugleramme manifest files by slug
    fug_by_slug: dict[str, list[tuple[str, dict[str, Any]]]] = {}
    for key, info in fug_manifest.items():
        m = re.match(r"^birds/(.+?)(?:-(\d+))?\.(webp|png)$", key)
        if m:
            fug_by_slug.setdefault(m.group(1), []).append((key, info if isinstance(info, dict) else {}))

    now = utc_now()
    inserted = 0
    fug_linked = 0

    with connect(root) as conn:
        reader = csv.DictReader(io.StringIO(labels_txt), delimiter=";")
        for row in reader:
            sci = (row.get("sci_name") or "").strip()
            common = (row.get("com_name") or "").strip() or sci
            cls = (row.get("class") or "Aves").strip()
            if not sci or " " not in sci or cls.lower() in ("anthropogenic", "geophony", "music", "human/noise"):
                continue

            sl = slugify(sci)
            fug_entries = fug_by_slug.get(sl)
            if not fug_entries and sci in fug_aliases:
                fug_entries = fug_by_slug.get(slugify(fug_aliases[sci]))
            if not fug_entries and sci in V3_FUG_SYNONYMS:
                fug_entries = fug_by_slug.get(V3_FUG_SYNONYMS[sci])

            if sci in uk_scis:
                tier = 1
            elif fug_entries:
                tier = 2
            elif sci in tier3_scis:
                tier = 3
            else:
                tier = 4

            mass_g = masses.get(sci)
            if mass_g is None and sci in fug_aliases:
                mass_g = masses.get(fug_aliases[sci])
            if mass_g is None and sci in V3_FUG_SYNONYMS:
                syn_sci = V3_FUG_SYNONYMS[sci].replace("-", " ").capitalize()
                mass_g = masses.get(syn_sci)
            tags_json = json.dumps(compute_species_tags(sci, common, cls))
            conn.execute(
                """
                INSERT INTO species(sci, common, taxon_class, tier, mass_g, tags_json, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(sci) DO UPDATE SET
                  common = excluded.common,
                  taxon_class = excluded.taxon_class,
                  tier = excluded.tier,
                  mass_g = COALESCE(species.mass_g, excluded.mass_g),
                  tags_json = CASE WHEN species.tags_json = '[]' THEN excluded.tags_json ELSE species.tags_json END
                """,
                (sci, common, cls, tier, mass_g, tags_json, now),
            )
            inserted += 1

            if fug_entries:
                for idx, (fkey, finfo) in enumerate(sorted(fug_entries, key=lambda x: len(x[0]))):
                    url = f"{FUGLERAMME_BASE}/artwork/classic/{fkey}"
                    src_code = finfo.get("source") or ""
                    artist = FUG_ARTISTS.get(src_code, src_code.title() if src_code else "Fugleramme")
                    conn.execute(
                        """
                        INSERT OR IGNORE INTO plates(
                          sci, url, source, kind, artist, license, page_url, auto_score, created_at
                        ) VALUES (?, ?, 'fugleramme', 'cutout', ?, 'CC BY-SA 4.0', ?, ?, ?)
                        """,
                        (sci, url, artist, finfo.get("url"), 500.0 - idx, now),
                    )
                promote_best_plate(conn, sci)
                fug_linked += 1

    print(f"[bootstrap] Indexed {inserted} species (UK Tier 1: {len(uk_scis)}, Fugleramme linked: {fug_linked}, AVONET masses: {len(masses)}).")
    return {"species": inserted, "uk": len(uk_scis), "fugleramme": fug_linked, "masses": len(masses)}


def save_image_and_thumb(root: Path, sci: str, url: str, raw: bytes) -> tuple[str, str]:
    h = url_hash(url)
    sl = slugify(sci)
    img = Image.open(io.BytesIO(raw))
    if img.mode not in ("RGBA", "RGB"):
        img = img.convert("RGBA")

    # Full plate (capped at 1200 px long edge WebP lossless/high-quality for crisp zoom)
    full_img = img.copy()
    full_img.thumbnail((1200, 1200), Image.Resampling.LANCZOS)
    plate_rel = f"plates/{sl}_{h}.webp"
    full_img.save(root / plate_rel, format="WEBP", quality=88, method=4)

    # 160 px WebP thumbnail (~3-6 KB each -> 100+ images/sec Codex wall!)
    thumb_img = img.copy()
    thumb_img.thumbnail((160, 160), Image.Resampling.LANCZOS)
    thumb_rel = f"thumbs/{sl}_{h}.webp"
    thumb_img.save(root / thumb_rel, format="WEBP", quality=78, method=4)
    return plate_rel, thumb_rel


def _log(root: Path, sci: str, stage: str, outcome: str, *, http_status: int | None = None, detail: str = "") -> None:
    with connect(root) as conn:
        log_harvest(conn, sci, stage, outcome, http_status=http_status, detail=detail)


def harvest_plates_for(
    root: Path,
    client: httpx.Client,
    sci: str,
    common: str,
    *,
    allow_photo: bool,
    delay: float,
) -> None:
    # 1. Check if we already have a non-rejected plate candidate (and load rejected URLs to skip!)
    with connect(root) as conn:
        existing = conn.execute(
            "SELECT id FROM plates WHERE sci = ? AND COALESCE(human_verdict, '') != 'wrong' LIMIT 1",
            (sci,),
        ).fetchone()
        rejected_urls = {
            r["url"]
            for r in conn.execute("SELECT url FROM plates WHERE sci = ? AND human_verdict = 'wrong'", (sci,))
        }

    # If no vintage candidates yet, search Wikimedia Commons categories -> Commons search -> iNaturalist photo
    # (skipping any URLs previously rejected by the curator so we fall through to fresh candidates!)
    if not existing:
        found: list[tuple[float, str, str, str, str, str | None]] = []

        # 1a. Wikimedia Commons illustrations category (species, then genus)
        genus = sci.split()[0]
        for target_name, wide in [(sci, False), (genus, True)]:
            for cat in (f"{target_name} (illustrations)", f"{target_name} illustrations"):
                try:
                    time.sleep(delay)
                    r = client.get(
                        "https://commons.wikimedia.org/w/api.php",
                        params={
                            "format": "json",
                            "action": "query",
                            "generator": "categorymembers",
                            "gcmtype": "file",
                            "gcmlimit": "30",
                            "prop": "imageinfo",
                            "iiprop": "url|size|mime",
                            "iiurlwidth": "800",
                            "gcmtitle": f"Category:{cat}",
                        },
                    )
                    if r.status_code == 429:
                        _log(root, sci, "plate_commons_cat", "rate_limited", http_status=429, detail=cat)
                        time.sleep(5.0)
                        continue
                    if r.status_code != 200:
                        continue
                    pages = (r.json().get("query") or {}).get("pages") or {}
                    for p in pages.values():
                        ii = (p.get("imageinfo") or [None])[0]
                        if not isinstance(ii, dict):
                            continue
                        if not re.match(r"^image/(jpeg|png|tiff)$", ii.get("mime") or ""):
                            continue
                        thumb = ii.get("thumburl")
                        if (ii.get("width") or 0) < 350 or not thumb or thumb in rejected_urls:
                            continue
                        title = re.sub(r"^File:", "", p.get("title") or "")
                        sc = score_plate(title, sci, common, wide=wide)
                        if sc < 0:
                            continue
                        found.append((sc, thumb, "commons_cat", "illustration", title.rsplit(".", 1)[0], ii.get("descriptionurl")))
                    if found:
                        break
                except Exception as e:
                    _log(root, sci, "plate_commons_cat", "error", detail=f"{cat}: {e}")
            if found:
                break

        # 1b. Broader Wikimedia Commons illustration search (catches plates not placed in an illustrations subcategory)
        if not found:
            try:
                time.sleep(delay)
                r = client.get(
                    "https://commons.wikimedia.org/w/api.php",
                    params={
                        "format": "json",
                        "action": "query",
                        "generator": "search",
                        "gsrnamespace": "6",
                        "gsrlimit": "15",
                        "gsrsearch": f'"{sci}" (illustration OR plate OR lithograph OR Gould OR Keulemans OR Naumann OR Audubon OR BHL)',
                        "prop": "imageinfo",
                        "iiprop": "url|size|mime",
                        "iiurlwidth": "800",
                    },
                )
                if r.status_code == 200:
                    pages = (r.json().get("query") or {}).get("pages") or {}
                    for p in pages.values():
                        ii = (p.get("imageinfo") or [None])[0]
                        if not isinstance(ii, dict):
                            continue
                        if not re.match(r"^image/(jpeg|png|tiff)$", ii.get("mime") or ""):
                            continue
                        thumb = ii.get("thumburl")
                        if (ii.get("width") or 0) < 350 or not thumb or thumb in rejected_urls:
                            continue
                        title = re.sub(r"^File:", "", p.get("title") or "")
                        sc = score_plate(title, sci, common, wide=False)
                        if sc >= 25:
                            found.append((sc, thumb, "commons_search", "illustration", title.rsplit(".", 1)[0], ii.get("descriptionurl")))
            except Exception as e:
                _log(root, sci, "plate_commons_search", "error", detail=str(e))

        # 1c. Clearly-tagged CC photo fallback from iNaturalist (only when no vintage plate was found)
        if not found and allow_photo:
            try:
                time.sleep(delay)
                r = client.get(
                    "https://api.inaturalist.org/v1/taxa",
                    params={"q": sci, "rank": "species", "per_page": "3"},
                )
                if r.status_code == 200:
                    for tx in r.json().get("results") or []:
                        if (tx.get("name") or "").lower() != sci.lower():
                            continue
                        dp = tx.get("default_photo") or {}
                        u = dp.get("medium_url") or dp.get("url")
                        if u and dp.get("license_code") and u not in rejected_urls:
                            found.append((5.0, u, "inat_photo", "photo", dp.get("attribution") or "iNaturalist", tx.get("wikipedia_url")))
                            break
            except Exception as e:
                _log(root, sci, "plate_inat_photo", "error", detail=str(e))

        found.sort(key=lambda x: -x[0])
        now = utc_now()
        with connect(root) as conn:
            for sc, url, source, kind, artist, page in found[:6]:
                conn.execute(
                    """
                    INSERT OR IGNORE INTO plates(sci, url, source, kind, artist, license, page_url, auto_score, created_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    (sci, url, source, kind, artist, "Open / CC", page, sc, now),
                )
            if not found:
                log_harvest(conn, sci, "plate", "missing", detail="No Fugleramme, Commons illustration, or photo found")
            else:
                log_harvest(conn, sci, "plate", "discovered", detail=f"{len(found)} candidates via {found[0][2]}")

    # 2. Download & thumbnail the primary plate if not cached locally yet
    with connect(root) as conn:
        best_row = promote_best_plate(conn, sci)
        best = dict(best_row) if best_row else None

    if best and (not best["local_path"] or not (root / best["local_path"]).exists()):
        try:
            time.sleep(delay * 0.5)
            resp = client.get(best["url"])
            if resp.status_code == 200 and resp.content:
                plate_rel, thumb_rel = save_image_and_thumb(root, sci, best["url"], resp.content)
                with connect(root) as conn:
                    conn.execute(
                        "UPDATE plates SET local_path = ?, thumb_path = ? WHERE id = ?",
                        (plate_rel, thumb_rel, best["id"]),
                    )
                    log_harvest(conn, sci, "plate_download", "ok", http_status=200, detail=best["source"])
            else:
                _log(root, sci, "plate_download", "http_error", http_status=resp.status_code, detail=best["url"])
        except Exception as e:
            _log(root, sci, "plate_download", "error", detail=f"{best['url']}: {e}")


def _extract_wd_quantity(claims: dict[str, Any], prop: str, units: dict[str, float]) -> float | None:
    for c in claims.get(prop) or []:
        dv = ((c.get("mainsnak") or {}).get("datavalue") or {}).get("value")
        if not isinstance(dv, dict):
            continue
        amt = dv.get("amount")
        unit_url = dv.get("unit") or ""
        qid = unit_url.rsplit("/", 1)[-1] if "/" in unit_url else ""
        factor = units.get(qid)
        if amt is None or factor is None:
            continue
        try:
            val = float(amt) * factor
            if val > 0:
                return round(val, 2)
        except ValueError:
            continue
    return None


def _commons_thumb_url(filename: str, width: int = 800) -> str:
    clean = filename.strip().replace(" ", "_")
    return f"https://commons.wikimedia.org/wiki/Special:FilePath/{clean}?width={width}"


def harvest_wikidata_for(
    root: Path,
    client: httpx.Client,
    sci: str,
    common: str,
    qid: str | None,
    *,
    allow_photo: bool,
    delay: float,
) -> tuple[str | None, float | None, float | None, str | None, str | None]:
    """Pulls wingspan (P2050), mass (P2067), IUCN (P141), endemic/range (P183), and P18 image."""
    try:
        if not qid:
            time.sleep(delay * 0.4)
            sr = client.get(
                "https://www.wikidata.org/w/api.php",
                params={
                    "action": "wbsearchentities",
                    "search": sci,
                    "language": "en",
                    "type": "item",
                    "limit": "3",
                    "format": "json",
                },
            )
            if sr.status_code == 200:
                for hit in sr.json().get("search") or []:
                    desc = (hit.get("description") or "").lower()
                    if any(k in desc for k in ("species", "bird", "mammal", "frog", "toad", "insect", "taxon", "animal")):
                        qid = hit.get("id")
                        break
        if not qid:
            return None, None, None, None, None

        time.sleep(delay * 0.4)
        er = client.get(f"https://www.wikidata.org/wiki/Special:EntityData/{qid}.json")
        if er.status_code != 200:
            return qid, None, None, None, None
        entity = (er.json().get("entities") or {}).get(qid) or {}
        claims = entity.get("claims") or {}

        wingspan_cm = _extract_wd_quantity(claims, "P2050", LENGTH_TO_CM)
        mass_g = _extract_wd_quantity(claims, "P2067", MASS_TO_G)

        iucn = None
        for c in claims.get("P141") or []:
            iq = (((c.get("mainsnak") or {}).get("datavalue") or {}).get("value") or {}).get("id")
            if iq in IUCN_QIDS:
                iucn = IUCN_QIDS[iq]
                break

        region = None
        endemic_qids: list[str] = []
        range_qids: list[str] = []
        for c in (claims.get("P183") or [])[:3]:
            rq = (((c.get("mainsnak") or {}).get("datavalue") or {}).get("value") or {}).get("id")
            if rq and rq not in endemic_qids:
                endemic_qids.append(rq)
        for c in (claims.get("P9714") or [])[:12]:
            rq = (((c.get("mainsnak") or {}).get("datavalue") or {}).get("value") or {}).get("id")
            if rq and rq not in range_qids and rq not in endemic_qids:
                range_qids.append(rq)
        region_qids = (endemic_qids + range_qids)[:12]
        if region_qids:
            try:
                time.sleep(delay * 0.3)
                lr = client.get(
                    "https://www.wikidata.org/w/api.php",
                    params={
                        "action": "wbgetentities",
                        "ids": "|".join(region_qids),
                        "props": "labels",
                        "languages": "en",
                        "format": "json",
                    },
                )
                if lr.status_code == 200:
                    ents = lr.json().get("entities") or {}
                    broad_regions = {
                        "Europe", "Asia", "Africa", "North America", "South America",
                        "Central America", "Oceania", "Australia", "Antarctica",
                        "Eurasia", "Palearctic", "Holarctic", "Afrotropical realm",
                        "Indomalayan realm", "Neotropical realm", "Nearctic realm",
                        "Australasian realm", "British Isles", "United Kingdom",
                        "Great Britain", "Ireland", "Mediterranean", "Arctic",
                    }
                    all_names = [
                        ((ents.get(rq) or {}).get("labels") or {}).get("en", {}).get("value")
                        for rq in region_qids
                    ]
                    all_names = [n for n in all_names if n]
                    # Prefer endemic labels (P183) or broad continents/realms over noisy micro-localities
                    endemic_names = [
                        ((ents.get(rq) or {}).get("labels") or {}).get("en", {}).get("value")
                        for rq in endemic_qids
                    ]
                    endemic_names = [n for n in endemic_names if n]
                    broad = [n for n in all_names if n in broad_regions]
                    picked = list(dict.fromkeys(endemic_names + broad))[:3] or all_names[:2]
                    if picked:
                        region = ", ".join(picked)
            except Exception:
                pass

        # Optional P18 image candidate if the species still has no plate
        with connect(root) as conn:
            has_plate = conn.execute(
                "SELECT 1 FROM plates WHERE sci = ? AND COALESCE(human_verdict, '') != 'wrong' LIMIT 1", (sci,)
            ).fetchone()
            rejected_urls = {
                r["url"]
                for r in conn.execute("SELECT url FROM plates WHERE sci = ? AND human_verdict = 'wrong'", (sci,))
            }
            if not has_plate:
                for c in (claims.get("P18") or [])[:3]:
                    fname = ((c.get("mainsnak") or {}).get("datavalue") or {}).get("value")
                    if not isinstance(fname, str) or BAD_PLATE_RE.search(fname):
                        continue
                    is_illus = bool(
                        re.search(
                            r"gould|keulemans|audubon|naumann|buffon|lilford|thorburn|jardine|lithograph|engraving|plate|illustration|bhl",
                            fname,
                            re.I,
                        )
                    )
                    if not is_illus and not allow_photo:
                        continue
                    url = _commons_thumb_url(fname, 800)
                    if url in rejected_urls:
                        continue
                    sc = score_plate(fname, sci, common) if is_illus else 12.0
                    if sc < 0:
                        continue
                    conn.execute(
                        """
                        INSERT OR IGNORE INTO plates(
                          sci, url, source, kind, artist, license, page_url, auto_score, created_at
                        ) VALUES (?, ?, 'wikidata_p18', ?, ?, 'Wikimedia / CC', ?, ?, ?)
                        """,
                        (
                            sci,
                            url,
                            "illustration" if is_illus else "photo",
                            fname.rsplit(".", 1)[0],
                            f"https://commons.wikimedia.org/wiki/File:{fname.replace(' ', '_')}",
                            sc,
                            utc_now(),
                        ),
                    )
                    promote_best_plate(conn, sci)
                    log_harvest(conn, sci, "plate_wikidata", "discovered", detail=fname)
                    break

        return qid, wingspan_cm, mass_g, iucn, region
    except Exception as e:
        _log(root, sci, "wikidata", "error", detail=str(e))
        return qid, None, None, None, None


def harvest_traits_and_blurb(
    root: Path,
    client: httpx.Client,
    sci: str,
    common: str,
    *,
    allow_photo: bool,
    delay: float,
) -> int | None:
    with connect(root) as conn:
        row = conn.execute(
            "SELECT taxon_class, gbif_key, wikidata_id, family, order_name, region, wingspan_cm, mass_g, iucn, blurb FROM species WHERE sci = ?",
            (sci,),
        ).fetchone()
    taxon_class = row["taxon_class"] if row else "Aves"
    gbif_key = row["gbif_key"] if row else None
    wikidata_id = row["wikidata_id"] if row else None
    family = row["family"] if row else None
    order_name = row["order_name"] if row else None
    region = row["region"] if row else None
    wingspan_cm = row["wingspan_cm"] if row else None
    mass_g = row["mass_g"] if row else None
    iucn = row["iucn"] if row else None
    blurb = row["blurb"] if row else None
    blurb_url = None
    wiki_title: str | None = None

    if gbif_key is None or not family:
        try:
            time.sleep(delay * 0.5)
            r = client.get("https://api.gbif.org/v1/species/match", params={"name": sci, "kingdom": "Animalia"})
            if r.status_code == 200:
                j = r.json()
                if j.get("matchType") not in (None, "NONE"):
                    gbif_key = j.get("speciesKey") or j.get("acceptedUsageKey") or j.get("usageKey")
                    family = j.get("family") or family
                    order_name = j.get("order") or order_name
                    # Check AVONET mass under GBIF's accepted canonicalName if missing
                    if mass_g is None and taxon_class == "Aves" and j.get("canonicalName"):
                        mass_g = _load_avonet_masses(root).get(j["canonicalName"])
        except Exception as e:
            _log(root, sci, "gbif", "error", detail=str(e))

    # If a bird is still missing AVONET mass due to a genus split, check its GBIF synonyms
    if mass_g is None and taxon_class == "Aves" and gbif_key:
        avonet = _load_avonet_masses(root)
        if avonet:
            try:
                time.sleep(delay * 0.3)
                sr = client.get(f"https://api.gbif.org/v1/species/{gbif_key}/synonyms", params={"limit": "20"})
                if sr.status_code == 200:
                    for syn in sr.json().get("results") or []:
                        cname = (syn.get("canonicalName") or "").strip()
                        if cname in avonet:
                            mass_g = avonet[cname]
                            break
            except Exception:
                pass

    if not blurb or not wikidata_id:
        try:
            time.sleep(delay * 0.5)
            r = client.get(f"https://en.wikipedia.org/api/rest_v1/page/summary/{sci.replace(' ', '_')}?redirect=true")
            if r.status_code == 200:
                j = r.json()
                if j.get("wikibase_item"):
                    wikidata_id = wikidata_id or j["wikibase_item"]
                if j.get("title"):
                    wiki_title = j["title"]
                if not blurb and j.get("type") != "disambiguation" and j.get("extract"):
                    blurb = j["extract"].strip()
                    blurb_url = ((j.get("content_urls") or {}).get("desktop") or {}).get("page")
        except Exception as e:
            _log(root, sci, "wiki", "error", detail=str(e))

    if wingspan_cm is None or not iucn or not region or mass_g is None:
        wd_qid, wd_ws, wd_mass, wd_iucn, wd_reg = harvest_wikidata_for(
            root, client, sci, common, wikidata_id, allow_photo=allow_photo, delay=delay
        )
        wikidata_id = wikidata_id or wd_qid
        wingspan_cm = wingspan_cm if wingspan_cm is not None else wd_ws
        mass_g = mass_g if mass_g is not None else wd_mass
        iucn = iucn or wd_iucn
        region = region or wd_reg

    # Fill missing wingspan or adult body mass from full Wikipedia article prose (official MediaWiki API)
    need_ws = wingspan_cm is None and taxon_class in ("Aves", "Insecta")
    need_mass = mass_g is None
    if need_ws or need_mass:
        try:
            for title_try in dict.fromkeys([t for t in (wiki_title, sci, common) if t]):
                time.sleep(delay * 0.4)
                wr = client.get(
                    "https://en.wikipedia.org/w/api.php",
                    params={
                        "action": "query",
                        "prop": "extracts",
                        "explaintext": "1",
                        "redirects": "1",
                        "format": "json",
                        "titles": title_try,
                    },
                )
                if wr.status_code == 200:
                    pages = (wr.json().get("query") or {}).get("pages") or {}
                    ext = next((p.get("extract") or "" for p in pages.values() if p.get("extract")), "")
                    if ext:
                        w_ws, w_mass = extract_wiki_measurements(ext, taxon_class=taxon_class)
                        if wingspan_cm is None and w_ws is not None:
                            wingspan_cm = w_ws
                        if mass_g is None and w_mass is not None:
                            mass_g = w_mass
                        break
        except Exception as e:
            _log(root, sci, "wiki_measures", "error", detail=str(e))

    status = "complete" if (family and blurb) else ("partial" if (family or blurb) else "missing")
    tags_json = json.dumps(compute_species_tags(sci, common, taxon_class, family=family, order_name=order_name))
    with connect(root) as conn:
        conn.execute(
            """
            UPDATE species SET
              gbif_key = COALESCE(?, gbif_key),
              wikidata_id = COALESCE(?, wikidata_id),
              family = COALESCE(?, family),
              order_name = COALESCE(?, order_name),
              region = COALESCE(?, region),
              wingspan_cm = COALESCE(?, wingspan_cm),
              mass_g = COALESCE(?, mass_g),
              iucn = COALESCE(?, iucn),
              blurb = COALESCE(?, blurb),
              blurb_url = COALESCE(?, blurb_url),
              tags_json = ?,
              traits_status = ?,
              updated_at = ?
            WHERE sci = ?
            """,
            (
                gbif_key,
                wikidata_id,
                family,
                order_name,
                region,
                wingspan_cm,
                mass_g,
                iucn,
                blurb,
                blurb_url,
                tags_json,
                status,
                utc_now(),
                sci,
            ),
        )
    return gbif_key


def transcode_audio_m4a(src_bytes: bytes, dest: Path) -> bool:
    tmp_in = dest.with_suffix(".src")
    tmp_out = dest.with_suffix(".tmp.m4a")
    try:
        tmp_in.write_bytes(src_bytes)
        res = subprocess.run(
            [
                "ffmpeg",
                "-y",
                "-i",
                str(tmp_in),
                "-t",
                "12",
                "-af",
                "loudnorm=I=-16:TP=-1.5:LRA=11",
                "-ac",
                "1",
                "-ar",
                "32000",
                "-c:a",
                "aac",
                "-b:a",
                "64k",
                str(tmp_out),
            ],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=30,
        )
        if res.returncode == 0 and tmp_out.exists() and tmp_out.stat().st_size > 1024:
            tmp_out.replace(dest)
            return True
        return False
    except Exception:
        return False
    finally:
        tmp_in.unlink(missing_ok=True)
        tmp_out.unlink(missing_ok=True)


def harvest_audio_for(
    root: Path,
    client: httpx.Client,
    sci: str,
    gbif_key: int | None,
    *,
    download_audio: bool,
    delay: float,
) -> None:
    with connect(root) as conn:
        existing_count = conn.execute(
            "SELECT COUNT(*) FROM audio_clips WHERE sci = ? AND COALESCE(human_verdict, '') != 'wrong'", (sci,)
        ).fetchone()[0]
        rejected_audio = {
            r["url"]
            for r in conn.execute("SELECT url FROM audio_clips WHERE sci = ? AND human_verdict = 'wrong'", (sci,))
        }
        if existing_count >= 2:
            conn.execute("UPDATE species SET audio_status = '2_clips' WHERE sci = ?", (sci,))
            return

    clips: list[dict[str, Any]] = []
    seen: set[str] = set(rejected_audio)

    if gbif_key:
        try:
            time.sleep(delay * 0.5)
            r = client.get(
                "https://api.gbif.org/v1/occurrence/search",
                params={"taxonKey": str(gbif_key), "mediaType": "Sound", "limit": "20"},
            )
            if r.status_code == 200:
                for item in r.json().get("results") or []:
                    remarks = f"{item.get('occurrenceRemarks') or ''} {item.get('behavior') or ''}".lower()
                    label = "Song" if "song" in remarks else ("Call" if "call" in remarks else "Recording")
                    for m in item.get("media") or []:
                        url = (m.get("identifier") or "").strip()
                        mime = (m.get("format") or "").lower()
                        if not url.startswith("http") or url in seen:
                            continue
                        if any(x in url.lower() or x in mime for x in (".ogg", ".opus", ".flac", "ogg", "opus")):
                            continue
                        seen.add(url)
                        clips.append(
                            {
                                "url": url,
                                "label": label,
                                "source": "Xeno-canto" if "xeno-canto" in url else "GBIF",
                                "recordist": (m.get("creator") or item.get("recordedBy") or "").strip(),
                                "location": (item.get("country") or "").strip(),
                                "license": (m.get("license") or item.get("license") or "").strip(),
                                "page_url": m.get("references") or item.get("references"),
                            }
                        )
        except Exception as e:
            _log(root, sci, "audio_gbif", "error", detail=str(e))

    if len(clips) < 2:
        try:
            time.sleep(delay * 0.5)
            r = client.get(
                "https://api.inaturalist.org/v1/observations",
                params={"taxon_name": sci, "sounds": "true", "quality_grade": "research", "per_page": "8"},
            )
            if r.status_code == 200:
                for obs in r.json().get("results") or []:
                    for s in obs.get("sounds") or []:
                        url = (s.get("file_url") or "").strip()
                        if not url.startswith("http") or url in seen:
                            continue
                        if any(x in url.lower() for x in (".ogg", ".opus", ".flac")):
                            continue
                        seen.add(url)
                        clips.append(
                            {
                                "url": url,
                                "label": "Song" if "song" in (obs.get("description") or "").lower() else "Call",
                                "source": "iNaturalist",
                                "recordist": ((obs.get("user") or {}).get("name") or "").strip(),
                                "location": (obs.get("place_guess") or "").strip(),
                                "license": (s.get("license_code") or "").strip(),
                                "page_url": obs.get("uri"),
                            }
                        )
        except Exception as e:
            _log(root, sci, "audio_inat", "error", detail=str(e))

    # Pick up to 2 diverse clips (Song + Call when available)
    chosen: list[dict[str, Any]] = []
    for want in ("Song", "Call"):
        for c in clips:
            if c["label"] == want and c not in chosen:
                chosen.append(c)
                break
    for c in clips:
        if len(chosen) >= 2:
            break
        if c not in chosen:
            chosen.append(c)

    prepared: list[tuple[dict[str, Any], str | None]] = []
    for c in chosen:
        local_rel = None
        if download_audio:
            dest = root / "audio" / f"{slugify(sci)}_{url_hash(c['url'])}.m4a"
            if dest.exists() and dest.stat().st_size > 1024:
                local_rel = f"audio/{dest.name}"
            else:
                try:
                    time.sleep(delay * 0.5)
                    resp = client.get(c["url"])
                    if resp.status_code == 200 and resp.content and transcode_audio_m4a(resp.content, dest):
                        local_rel = f"audio/{dest.name}"
                except Exception as e:
                    _log(root, sci, "audio_download", "error", detail=f"{c['url']}: {e}")
        prepared.append((c, local_rel))

    now = utc_now()
    with connect(root) as conn:
        for c, local_rel in prepared:
            conn.execute(
                """
                INSERT OR IGNORE INTO audio_clips(
                  sci, url, label, source, recordist, location, license, page_url, local_path, created_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    sci,
                    c["url"],
                    c["label"],
                    c["source"],
                    c["recordist"],
                    c["location"],
                    c["license"],
                    c["page_url"],
                    local_rel,
                    now,
                ),
            )
        st = "2_clips" if len(prepared) >= 2 else ("1_clip" if len(prepared) == 1 else "missing")
        conn.execute("UPDATE species SET audio_status = ?, updated_at = ? WHERE sci = ?", (st, now, sci))


def harvest_one(
    root: Path,
    client: httpx.Client,
    sci: str,
    common: str,
    *,
    allow_photo: bool,
    download_audio: bool,
    delay: float,
) -> None:
    harvest_plates_for(root, client, sci, common, allow_photo=allow_photo, delay=delay)
    gbif_key = harvest_traits_and_blurb(root, client, sci, common, allow_photo=allow_photo, delay=delay)
    # If Wikidata discovered a P18 fallback plate, make sure it gets cached & thumbnailed too.
    harvest_plates_for(root, client, sci, common, allow_photo=allow_photo, delay=delay)
    harvest_audio_for(root, client, sci, gbif_key, download_audio=download_audio, delay=delay)
    with connect(root) as conn:
        conn.execute("UPDATE species SET harvested_at = ? WHERE sci = ?", (utc_now(), sci))


def run_batch(
    root: Path,
    *,
    max_tier: int,
    limit: int,
    allow_photo: bool,
    download_audio: bool,
    delay: float,
    only_species: str | None = None,
    retry_missing: bool = False,
    retry_errors: bool = False,
) -> int:
    with make_client() as client:
        with connect(root) as conn:
            total = conn.execute("SELECT COUNT(*) FROM species").fetchone()[0]
        if total == 0:
            bootstrap_catalog(root, client)

        with connect(root) as conn:
            if only_species:
                todo = conn.execute(
                    "SELECT sci, common, tier FROM species WHERE sci = ? OR lower(common) = lower(?)",
                    (only_species, only_species),
                ).fetchall()
            elif retry_errors:
                todo = conn.execute(
                    """
                    SELECT DISTINCT s.sci, s.common, s.tier
                    FROM species s
                    JOIN harvest_log h ON h.sci = s.sci
                    WHERE s.tier <= ? AND h.outcome IN ('rate_limited', 'error', 'http_error')
                    ORDER BY s.tier ASC, s.common ASC
                    LIMIT ?
                    """,
                    (max_tier, limit),
                ).fetchall()
            elif retry_missing:
                todo = conn.execute(
                    """
                    SELECT sci, common, tier FROM species
                    WHERE tier <= ? AND (
                      plate_status IN ('missing', 'pending', 'rejected')
                      OR traits_status != 'complete'
                      OR audio_status = 'missing'
                      OR mass_g IS NULL
                      OR (taxon_class = 'Aves' AND wingspan_cm IS NULL)
                    )
                    ORDER BY tier ASC, common ASC
                    LIMIT ?
                    """,
                    (max_tier, limit),
                ).fetchall()
            else:
                todo = conn.execute(
                    """
                    SELECT sci, common, tier FROM species
                    WHERE tier <= ? AND harvested_at IS NULL
                    ORDER BY tier ASC, common ASC
                    LIMIT ?
                    """,
                    (max_tier, limit),
                ).fetchall()

        done = 0
        for row in todo:
            sci, common, tier = row["sci"], row["common"], row["tier"]
            print(f"[harvest T{tier}] {common} ({sci})...", flush=True)
            harvest_one(
                root,
                client,
                sci,
                common,
                allow_photo=allow_photo,
                download_audio=download_audio,
                delay=delay,
            )
            done += 1
        return done


def main() -> None:
    parser = argparse.ArgumentParser(description="birdsongs.ai Unraid Codex Harvester")
    parser.add_argument("--bootstrap-only", action="store_true", help="Only load labels/Fugleramme/masses and exit")
    parser.add_argument("--daemon", action="store_true", help="Run continuously, harvesting pending species by Tier")
    parser.add_argument("--tier", type=int, default=int(os.environ.get("HARVEST_MAX_TIER", "4")))
    parser.add_argument("--limit", type=int, default=25)
    parser.add_argument("--species", type=str, default=None, help="Harvest one specific species")
    parser.add_argument("--retry-missing", action="store_true", help="Retry species missing plate, traits, or audio")
    parser.add_argument("--retry-errors", action="store_true", help="Retry species that hit rate-limits or errors")
    args = parser.parse_args()

    root = data_dir()
    init_db(root)
    allow_photo = os.environ.get("ALLOW_PHOTO_FALLBACK", "true").lower() in ("1", "true", "yes")
    download_audio = os.environ.get("DOWNLOAD_AUDIO", "true").lower() in ("1", "true", "yes")
    delay = float(os.environ.get("REQUEST_DELAY_SEC", "0.75"))

    if args.bootstrap_only:
        with make_client() as client:
            bootstrap_catalog(root, client)
        return

    if args.daemon:
        print(f"[harvester] Daemon started (max_tier={args.tier}, allow_photo={allow_photo}, delay={delay}s)")
        while True:
            n = run_batch(
                root,
                max_tier=args.tier,
                limit=20,
                allow_photo=allow_photo,
                download_audio=download_audio,
                delay=delay,
            )
            if n == 0:
                print("[harvester] All species up to tier harvested. Sleeping 15 minutes...", flush=True)
                time.sleep(900)
    else:
        n = run_batch(
            root,
            max_tier=args.tier,
            limit=args.limit,
            allow_photo=allow_photo,
            download_audio=download_audio,
            delay=delay,
            only_species=args.species,
            retry_missing=args.retry_missing,
            retry_errors=args.retry_errors,
        )
        print(f"[harvester] Finished batch ({n} species).")


if __name__ == "__main__":
    main()
