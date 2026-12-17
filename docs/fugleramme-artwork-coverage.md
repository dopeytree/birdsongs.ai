# Fugleramme Artwork Coverage & Missing Species Tracker

## Case Study: Dusky Warbler (*Phylloscopus fuscatus*)

### 1. What Fugleramme has (and what Fugleramme itself would show)

Checking `arnegiacomo/fugleramme` (`assets/artwork/classic/manifest.json` and `assets/birdnet_aliases.json`), there is **no cut-out or alias** for *Phylloscopus fuscatus* (nor under its older synonyms *Herbivocula fuscata* or *Oreopneuste fuscata*). Fugleramme includes 14 *Phylloscopus* cut-outs covering 9 other leaf warblers (`bonelli`, `collybita`, `humei`, `inornatus`, `nitidus`, `proregulus`, `sibilatrix`, `trochiloides`, `trochilus`).

Fugleramme **does not have a Wikimedia Commons fallback**. In upstream `src/fugleramme/modes.py` (`_RECENT_SCAN`, lines 44–46), a species without artwork cannot hold the page:

- **Single-plate modes** (latest species heard, bird of the day, newest arrival): Fugleramme skips Dusky Warbler and keeps showing the most recent *other* detected species that does have a cut-out. If no drawable species exists in the scan window, `render_plate()` (`src/fugleramme/render/plate.py`, lines 62–64) draws an **empty perch** on textured paper.
- **Collage mode**: Dusky Warbler is omitted from the collage (and if no detected birds have cut-outs, an empty perch is drawn).

### 2. Why `birdsongs.ai` showed the 1889 Mützel plate instead of a cut-out

The illustration shown in `birdsongs.ai` **is** a Dusky Warbler — specifically [`File:Phylloscopus fuscatus 1889.jpg`](https://commons.wikimedia.org/wiki/File:Phylloscopus_fuscatus_1889.jpg) by Gustav Mützel (1889, originally captioned *Herbivocula fuscata*, figure `4.` cropped from a multi-species plate).

Here is the exact code path `birdsongs.ai` took:

1. **Fugleramme miss → Wikimedia Commons fallback:** `PlateLibrary._find()` (`lib/native/plate_library.dart`) found no Fugleramme cut-out for `Phylloscopus fuscatus`, so it queried Wikimedia Commons via `_commonsPlates()`.
2. **Commons category scoring:** `Category:Phylloscopus fuscatus (illustrations)` returned 6 files. `PlateLibrary.scorePlate()` scored them as:
   - `File:Phylloscopus fuscatus 1889.jpg` → **120** (`+70` for matching `Genus species 18xx.jpg`, `+50` for matching the scientific name)
   - `File:Naumann (II. 1a) (8090115393).jpg` → **75** (`+75` for `naumann`, no species name in filename)
   - `File:Phylloscopus fuscatus illustration, ro.png` → **50** (`+50` for scientific name)
   - The remaining 3 files were rejected (`-1`): a multi-species sheet (` & `), `head pattern` (`head`), and `Wing formula` (`wing`).
3. **Why it rendered as a rectangular plate rather than a cut-out:** `PlateLibrary.load()` passed the `ready: false` Commons image to `cutOutFigure()` (`lib/native/cutout.dart`). Because Mützel's 1889 illustration is a full painted habitat scene (dense reeds and mossy branches filling the background), ink covers over half the frame, so `cutOutFigure()` returns `null` and `PlateLibrary.load()` falls back to rendering the whole plate tinted into the paper (`tint: true`).

> **Code hygiene note:** In `lib/native/plate_library.dart`, `_cutoutKeysFor()` checks `v3FugSynonyms[sci]` directly instead of calling `TaxonomyCanonicalizer.fuglerammeSlug(sci)` (whereas the test helper `resolveCutoutSlug()` checks both). Both maps currently share the same 20 V3.0 synonym entries, so there is no bug today, but aligning `_cutoutKeysFor()` with `TaxonomyCanonicalizer` will prevent future drift.

---

## Checking for Fugleramme Updates

Run `tool/check_fugleramme_coverage.py` from the repository root whenever Fugleramme ships new artwork or model catalogs change:

```bash
python3 tool/check_fugleramme_coverage.py
```

- **What it does:** Fetches Fugleramme's live `manifest.json` and `birdnet_aliases.json` plus all 6 BirdNET / Perch model label lists from `lib/engine/model_catalog.dart`, resolves direct slugs, `V3_FUG_SYNONYMS`, `birdnet_aliases.json`, and bundled bat cut-outs (`assets/plates/bats/`), diffs against `docs/fugleramme-coverage-snapshot.json` to print any **newly covered species**, and regenerates:
  - The summary & Priority 1 British Isles missing table below
  - [fugleramme-missing-global.md](fugleramme-missing-global.md) (complete missing list across all BirdNET & Perch models)
  - [fugleramme-coverage-snapshot.json](fugleramme-coverage-snapshot.json) (machine-readable baseline for future diffs)
- **Check-only mode (no file edits):** `python3 tool/check_fugleramme_coverage.py --check-only`

<!-- GENERATED:START -->
## Live Coverage Snapshot

- **Last checked:** 2026-12-10 11:04 UTC
- **Fugleramme `classic/manifest.json`:** 1,701 image files across **979** unique species slugs
- **Bundled `birdsongs.ai` bat cut-outs (`assets/plates/bats/`):** 21 species
- **Combined BirdNET + Perch species union:** 15,441 species (**1,007** covered by Fugleramme, **3** by bundled bats, **14,431** missing)

### Coverage by Model

| Model | ID | Total Species | Fugleramme Covered | Bundled Bats | Missing | Fugleramme % |
|---|---|---:|---:|---:|---:|---:|
| BirdNET+ V3.0 Global 10K | `bnl-v3-10k` | 9,999 | 967 | 1 | 9,031 | 9.7% |
| BirdNET+ V3.0 British Isles | `plus-v3-uk` | 562 | 405 | 0 | 157 | 72.1% |
| BirdNET+ V3.0 Global Full | `plus-v3-global` | 11,436 | 969 | 1 | 10,466 | 8.5% |
| BirdNET v2.4 | `birdnet-v24` | 6,509 | 953 | 0 | 5,556 | 14.6% |
| Google Perch v2 British Isles | `perch-v2-uk` | 578 | 405 | 0 | 173 | 70.1% |
| Google Perch v2 Global | `perch-v2-global` | 14,594 | 968 | 2 | 13,624 | 6.6% |

### Priority 1: Missing British Isles Species (180 species)

Union of `plus-v3-uk` (BirdNET+ V3.0 British Isles) and `perch-v2-uk` (Google Perch v2 British Isles) species that have no Fugleramme cut-out and no bundled `birdsongs.ai` bat cut-out. For the complete global list across all 6 models, see [fugleramme-missing-global.md](fugleramme-missing-global.md).

| Scientific Name | Common Name | Class | Models | Target Cut-out Slug |
|---|---|---|---|---|
| *Acheta domesticus* | House Cricket | Insecta | `plus-v3-uk`, `perch-v2-uk` | `acheta-domesticus.png` |
| *Acrocephalus agricola* | Paddyfield Warbler | Aves | `plus-v3-uk`, `perch-v2-uk` | `acrocephalus-agricola.png` |
| *Alces alces* | Moose | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `alces-alces.png` |
| *Alytes obstetricans* | Common Midwife Toad | Amphibia | `plus-v3-uk`, `perch-v2-uk` | `alytes-obstetricans.png` |
| *Ammomanes cinctura* | Bar-tailed Lark | Aves | `plus-v3-uk`, `perch-v2-uk` | `ammomanes-cinctura.png` |
| *Anas bahamensis* | White-cheeked Pintail | Aves | `plus-v3-uk`, `perch-v2-uk` | `anas-bahamensis.png` |
| *Anser canagicus* | Emperor Goose | Aves | `plus-v3-uk`, `perch-v2-uk` | `anser-canagicus.png` |
| *Anser cygnoides* | Swan Goose | Aves | `plus-v3-uk`, `perch-v2-uk` | `anser-cygnoides.png` |
| *Anser indicus* | Bar-headed Goose | Aves | `plus-v3-uk`, `perch-v2-uk` | `anser-indicus.png` |
| *Anser rossii* | Ross's Goose | Aves | `plus-v3-uk`, `perch-v2-uk` | `anser-rossii.png` |
| *Anthus godlewskii* | Blyth's Pipit | Aves | `plus-v3-uk`, `perch-v2-uk` | `anthus-godlewskii.png` |
| *Anthus gustavi* | Pechora Pipit | Aves | `plus-v3-uk`, `perch-v2-uk` | `anthus-gustavi.png` |
| *Anthus japonicus* | Siberian Pipit | Aves | `plus-v3-uk` | `anthus-japonicus.png` |
| *Apis mellifera* | Western Honey Bee | Insecta | `plus-v3-uk`, `perch-v2-uk` | `apis-mellifera.png` |
| *Apodemus sylvaticus* | — | Unknown | `perch-v2-uk` | `apodemus-sylvaticus.png` |
| *Ardenna carneipes* | Flesh-footed Shearwater | Aves | `plus-v3-uk`, `perch-v2-uk` | `ardenna-carneipes.png` |
| *Ardenna gravis* | Great Shearwater | Aves | `plus-v3-uk`, `perch-v2-uk` | `ardenna-gravis.png` |
| *Arvicola amphibius* | — | Unknown | `perch-v2-uk` | `arvicola-amphibius.png` |
| *Balaenoptera physalus* | Fin Whale | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `balaenoptera-physalus.png` |
| *Bicolorana bicolor* | Bicolour Meadow Bush-cricket | Insecta | `plus-v3-uk`, `perch-v2-uk` | `bicolorana-bicolor.png` |
| *Bombus terrestris* | — | Insecta | `perch-v2-uk` | `bombus-terrestris.png` |
| *Bos taurus* | Domestic Cattle | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `bos-taurus.png` |
| *Branta sandvicensis* | Nene | Aves | `plus-v3-uk`, `perch-v2-uk` | `branta-sandvicensis.png` |
| *Bufo bufo* | European Toad | Amphibia | `plus-v3-uk`, `perch-v2-uk` | `bufo-bufo.png` |
| *Bufo spinosus* | Spiny Toad | Amphibia | `plus-v3-uk`, `perch-v2-uk` | `bufo-spinosus.png` |
| *Butorides striata* | Striated Heron | Aves | `plus-v3-uk`, `perch-v2-uk` | `butorides-striata.png` |
| *Cairina moschata* | Muscovy Duck | Aves | `plus-v3-uk`, `perch-v2-uk` | `cairina-moschata.png` |
| *Calidris fuscicollis* | White-rumped Sandpiper | Aves | `plus-v3-uk`, `perch-v2-uk` | `calidris-fuscicollis.png` |
| *Callonetta leucophrys* | Ringed Teal | Aves | `plus-v3-uk`, `perch-v2-uk` | `callonetta-leucophrys.png` |
| *Calonectris borealis* | Cory's Shearwater | Aves | `plus-v3-uk`, `perch-v2-uk` | `calonectris-borealis.png` |
| *Capra hircus* | Domestic Goat | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `capra-hircus.png` |
| *Capreolus capreolus* | Western Roe Deer | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `capreolus-capreolus.png` |
| *Carpodacus sibiricus* | Long-tailed Rosefinch | Aves | `plus-v3-uk`, `perch-v2-uk` | `carpodacus-sibiricus.png` |
| *Castor fiber* | Eurasian Beaver | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `castor-fiber.png` |
| *Cecropis rufula* | European Red-rumped Swallow | Aves | `plus-v3-uk`, `perch-v2-uk` | `cecropis-rufula.png` |
| *Cervus elaphus* | Red Deer | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `cervus-elaphus.png` |
| *Cervus nippon* | Sika Deer | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `cervus-nippon.png` |
| *Chorthippus albomarginatus* | Lesser Marsh Grasshopper | Insecta | `plus-v3-uk`, `perch-v2-uk` | `chorthippus-albomarginatus.png` |
| *Chorthippus biguttulus* | Bow-winged Grasshopper | Insecta | `plus-v3-uk`, `perch-v2-uk` | `chorthippus-biguttulus.png` |
| *Chorthippus brunneus* | Common Field Grasshopper | Insecta | `plus-v3-uk`, `perch-v2-uk` | `chorthippus-brunneus.png` |
| *Chorthippus dorsatus* | Steppe Grasshopper | Insecta | `plus-v3-uk`, `perch-v2-uk` | `chorthippus-dorsatus.png` |
| *Chorthippus mollis* | Lesser Grasshopper | Insecta | `plus-v3-uk`, `perch-v2-uk` | `chorthippus-mollis.png` |
| *Chrysochraon dispar* | Gold Grasshopper | Insecta | `plus-v3-uk`, `perch-v2-uk` | `chrysochraon-dispar.png` |
| *Chrysolophus pictus* | Golden Pheasant | Aves | `plus-v3-uk`, `perch-v2-uk` | `chrysolophus-pictus.png` |
| *Conocephalus fuscus* | Long-winged Conehead | Insecta | `plus-v3-uk`, `perch-v2-uk` | `conocephalus-fuscus.png` |
| *Crocidura russula* | — | Unknown | `perch-v2-uk` | `crocidura-russula.png` |
| *Curruca cantillans* | Eastern Subalpine Warbler | Aves | `plus-v3-uk`, `perch-v2-uk` | `curruca-cantillans.png` |
| *Dama dama* | European Fallow Deer | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `dama-dama.png` |
| *Decticus verrucivorus* | Wart-biter | Insecta | `plus-v3-uk`, `perch-v2-uk` | `decticus-verrucivorus.png` |
| *Dendrocygna bicolor* | Fulvous Whistling Duck | Aves | `plus-v3-uk`, `perch-v2-uk` | `dendrocygna-bicolor.png` |
| *Eliomys quercinus* | European Garden Dormouse | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `eliomys-quercinus.png` |
| *Emberiza bruniceps* | Red-headed Bunting | Unknown | `perch-v2-uk` | `emberiza-bruniceps.png` |
| *Emberiza rutila* | — | Unknown | `perch-v2-uk` | `emberiza-rutila.png` |
| *Emberiza spodocephala* | Black-faced Bunting | Unknown | `perch-v2-uk` | `emberiza-spodocephala.png` |
| *Ephippiger diurnus* | Western Saddle Bush-cricket | Insecta | `plus-v3-uk`, `perch-v2-uk` | `ephippiger-diurnus.png` |
| *Epidalea calamita* | Natterjack Toad | Amphibia | `plus-v3-uk`, `perch-v2-uk` | `epidalea-calamita.png` |
| *Equus caballus* | Domestic Horse | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `equus-caballus.png` |
| *Erignathus barbatus* | Bearded Seal | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `erignathus-barbatus.png` |
| *Erinaceus europaeus* | Common Hedgehog | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `erinaceus-europaeus.png` |
| *Euchorthippus declivus* | Common Straw Grasshopper | Insecta | `plus-v3-uk`, `perch-v2-uk` | `euchorthippus-declivus.png` |
| *Eudocimus ruber* | Scarlet Ibis | Aves | `plus-v3-uk`, `perch-v2-uk` | `eudocimus-ruber.png` |
| *Eumodicogryllus bordigalensis* | Verge Cricket | Insecta | `plus-v3-uk`, `perch-v2-uk` | `eumodicogryllus-bordigalensis.png` |
| *Falco eleonorae* | Eleonora's Falcon | Aves | `plus-v3-uk`, `perch-v2-uk` | `falco-eleonorae.png` |
| *Felis catus* | Domestic Cat | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `felis-catus.png` |
| *Glareola nordmanni* | Black-winged Pratincole | Aves | `plus-v3-uk`, `perch-v2-uk` | `glareola-nordmanni.png` |
| *Globicephala melas* | Long-finned Pilot Whale | Mammalia | `plus-v3-uk` | `globicephala-melas.png` |
| *Gomphocerippus rufus* | Rufous Grasshopper | Insecta | `plus-v3-uk`, `perch-v2-uk` | `gomphocerippus-rufus.png` |
| *Gryllotalpa gryllotalpa* | European Mole Cricket | Insecta | `plus-v3-uk`, `perch-v2-uk` | `gryllotalpa-gryllotalpa.png` |
| *Gryllus campestris* | European Field Cricket | Insecta | `plus-v3-uk`, `perch-v2-uk` | `gryllus-campestris.png` |
| *Halichoerus grypus* | Grey Seal | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `halichoerus-grypus.png` |
| *Hydrobates castro* | Band-rumped Storm Petrel | Aves | `plus-v3-uk`, `perch-v2-uk` | `hydrobates-castro.png` |
| *Hydrobates leucorhous* | Leach's Storm Petrel | Aves | `plus-v3-uk`, `perch-v2-uk` | `hydrobates-leucorhous.png` |
| *Hydropotes inermis* | Water Deer | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `hydropotes-inermis.png` |
| *Hyla arborea* | European Tree Frog | Amphibia | `plus-v3-uk`, `perch-v2-uk` | `hyla-arborea.png` |
| *Iduna caligata* | Booted Warbler | Aves | `plus-v3-uk`, `perch-v2-uk` | `iduna-caligata.png` |
| *Lagopus scotica* | Red Grouse | Aves | `plus-v3-uk` | `lagopus-scotica.png` |
| *Lanius cristatus* | Brown Shrike | Aves | `plus-v3-uk`, `perch-v2-uk` | `lanius-cristatus.png` |
| *Larus cachinnans* | Caspian Gull | Aves | `plus-v3-uk`, `perch-v2-uk` | `larus-cachinnans.png` |
| *Larus schistisagus* | Slaty-backed Gull | Aves | `plus-v3-uk`, `perch-v2-uk` | `larus-schistisagus.png` |
| *Leptophyes punctatissima* | Speckled Bush-cricket | Insecta | `plus-v3-uk`, `perch-v2-uk` | `leptophyes-punctatissima.png` |
| *Lepus europaeus* | — | Mammalia | `perch-v2-uk` | `lepus-europaeus.png` |
| *Lilioceris lilii* | Lily Leaf Beetle | Insecta | `plus-v3-uk`, `perch-v2-uk` | `lilioceris-lilii.png` |
| *Limosa haemastica* | Hudsonian Godwit | Aves | `plus-v3-uk`, `perch-v2-uk` | `limosa-haemastica.png` |
| *Locustella lanceolata* | Lanceolated Warbler | Aves | `plus-v3-uk`, `perch-v2-uk` | `locustella-lanceolata.png` |
| *Loxia scotica* | Scottish Crossbill | Aves | `plus-v3-uk`, `perch-v2-uk` | `loxia-scotica.png` |
| *Lutra lutra* | Eurasian Otter | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `lutra-lutra.png` |
| *Marmaronetta angustirostris* | Marbled Duck | Aves | `plus-v3-uk`, `perch-v2-uk` | `marmaronetta-angustirostris.png` |
| *Martes foina* | Stone Marten | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `martes-foina.png` |
| *Martes martes* | Eurasian Pine Marten | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `martes-martes.png` |
| *Megaptera novaeangliae* | Humpback Whale | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `megaptera-novaeangliae.png` |
| *Melanitta americana* | Black Scoter | Aves | `plus-v3-uk`, `perch-v2-uk` | `melanitta-americana.png` |
| *Meles meles* | European Badger | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `meles-meles.png` |
| *Melophus bruniceps* | Red-headed Bunting | Aves | `plus-v3-uk` | `melophus-bruniceps.png` |
| *Metrioptera brachyptera* | Bog Bush-cricket | Insecta | `plus-v3-uk`, `perch-v2-uk` | `metrioptera-brachyptera.png` |
| *Microcarbo pygmaeus* | Pygmy Cormorant | Aves | `plus-v3-uk`, `perch-v2-uk` | `microcarbo-pygmaeus.png` |
| *Microtus agrestis* | — | Unknown | `perch-v2-uk` | `microtus-agrestis.png` |
| *Microtus arvalis* | — | Unknown | `perch-v2-uk` | `microtus-arvalis.png` |
| *Motacilla tschutschensis* | Eastern Yellow Wagtail | Aves | `plus-v3-uk`, `perch-v2-uk` | `motacilla-tschutschensis.png` |
| *Muntiacus reevesi* | Reeves's Muntjac | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `muntiacus-reevesi.png` |
| *Mus musculus* | — | Mammalia | `perch-v2-uk` | `mus-musculus.png` |
| *Mustela erminea* | — | Mammalia | `perch-v2-uk` | `mustela-erminea.png` |
| *Mustela nivalis* | — | Mammalia | `perch-v2-uk` | `mustela-nivalis.png` |
| *Mustela putorius* | — | Mammalia | `perch-v2-uk` | `mustela-putorius.png` |
| *Myocastor coypus* | Coypu | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `myocastor-coypus.png` |
| *Myotis dasycneme* | Pond Bat | Mammalia | `plus-v3-uk` | `myotis-dasycneme.png` |
| *Myrmeleotettix maculatus* | Mottled Grasshopper | Insecta | `plus-v3-uk`, `perch-v2-uk` | `myrmeleotettix-maculatus.png` |
| *Nemobius sylvestris* | Wood Cricket | Insecta | `plus-v3-uk`, `perch-v2-uk` | `nemobius-sylvestris.png` |
| *Neogale vison* | American Mink | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `neogale-vison.png` |
| *Neomys fodiens* | — | Unknown | `perch-v2-uk` | `neomys-fodiens.png` |
| *Numida meleagris* | Helmeted Guineafowl | Aves | `plus-v3-uk`, `perch-v2-uk` | `numida-meleagris.png` |
| *Oceanites oceanicus* | Wilson's Storm Petrel | Aves | `plus-v3-uk`, `perch-v2-uk` | `oceanites-oceanicus.png` |
| *Oecanthus pellucens* | Italian Tree Cricket | Insecta | `plus-v3-uk`, `perch-v2-uk` | `oecanthus-pellucens.png` |
| *Omocestus rufipes* | Woodland Grasshopper | Insecta | `plus-v3-uk`, `perch-v2-uk` | `omocestus-rufipes.png` |
| *Omocestus viridulus* | Common Green Grasshopper | Insecta | `plus-v3-uk`, `perch-v2-uk` | `omocestus-viridulus.png` |
| *Ondatra zibethicus* | Muskrat | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `ondatra-zibethicus.png` |
| *Orcinus orca* | Orca | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `orcinus-orca.png` |
| *Oryctolagus cuniculus* | European Rabbit | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `oryctolagus-cuniculus.png` |
| *Otis tarda* | Great Bustard | Aves | `plus-v3-uk`, `perch-v2-uk` | `otis-tarda.png` |
| *Ovis aries* | Domestic Sheep | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `ovis-aries.png` |
| *Pagophilus groenlandicus* | Harp Seal | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `pagophilus-groenlandicus.png` |
| *Parabuteo unicinctus* | Harris's Hawk | Aves | `plus-v3-uk`, `perch-v2-uk` | `parabuteo-unicinctus.png` |
| *Pelagodroma marina* | — | Unknown | `perch-v2-uk` | `pelagodroma-marina.png` |
| *Pelodytes punctatus* | Common Parsley Frog | Amphibia | `plus-v3-uk`, `perch-v2-uk` | `pelodytes-punctatus.png` |
| *Pelophylax lessonae* | Pool Frog | Amphibia | `plus-v3-uk`, `perch-v2-uk` | `pelophylax-lessonae.png` |
| *Pelophylax ridibundus* | Marsh Frog | Amphibia | `plus-v3-uk`, `perch-v2-uk` | `pelophylax-ridibundus.png` |
| *Phaneroptera falcata* | — | Unknown | `perch-v2-uk` | `phaneroptera-falcata.png` |
| *Phaneroptera nana* | — | Unknown | `perch-v2-uk` | `phaneroptera-nana.png` |
| *Phoca vitulina* | Harbor Seal | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `phoca-vitulina.png` |
| *Phoenicopterus chilensis* | Chilean Flamingo | Aves | `plus-v3-uk`, `perch-v2-uk` | `phoenicopterus-chilensis.png` |
| *Pholidoptera griseoaptera* | Dark Bush-cricket | Insecta | `plus-v3-uk`, `perch-v2-uk` | `pholidoptera-griseoaptera.png` |
| *Phylloscopus borealis* | Arctic Warbler | Aves | `plus-v3-uk`, `perch-v2-uk` | `phylloscopus-borealis.png` |
| *Phylloscopus fuscatus* | Dusky Warbler | Aves | `plus-v3-uk`, `perch-v2-uk` | `phylloscopus-fuscatus.png` |
| *Phylloscopus ibericus* | Iberian Chiffchaff | Aves | `plus-v3-uk`, `perch-v2-uk` | `phylloscopus-ibericus.png` |
| *Phylloscopus plumbeitarsus* | Two-barred Warbler | Aves | `plus-v3-uk`, `perch-v2-uk` | `phylloscopus-plumbeitarsus.png` |
| *Phylloscopus schwarzi* | Radde's Warbler | Aves | `plus-v3-uk`, `perch-v2-uk` | `phylloscopus-schwarzi.png` |
| *Physeter macrocephalus* | Sperm Whale | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `physeter-macrocephalus.png` |
| *Platycleis albopunctata* | Grey Bush-cricket | Insecta | `plus-v3-uk`, `perch-v2-uk` | `platycleis-albopunctata.png` |
| *Pluvialis dominica* | American Golden Plover | Aves | `plus-v3-uk`, `perch-v2-uk` | `pluvialis-dominica.png` |
| *Pluvialis fulva* | Pacific Golden Plover | Aves | `plus-v3-uk`, `perch-v2-uk` | `pluvialis-fulva.png` |
| *Polyphylla fullo* | Pine Chafer | Insecta | `plus-v3-uk`, `perch-v2-uk` | `polyphylla-fullo.png` |
| *Procyon lotor* | Common Raccoon | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `procyon-lotor.png` |
| *Pseudochorthippus parallelus* | Meadow Grasshopper | Insecta | `plus-v3-uk`, `perch-v2-uk` | `pseudochorthippus-parallelus.png` |
| *Psittacula eupatria* | Alexandrine Parakeet | Aves | `plus-v3-uk`, `perch-v2-uk` | `psittacula-eupatria.png` |
| *Pterodroma feae* | — | Unknown | `perch-v2-uk` | `pterodroma-feae.png` |
| *Puffinus baroli* | Barolo Shearwater | Aves | `plus-v3-uk`, `perch-v2-uk` | `puffinus-baroli.png` |
| *Puffinus mauretanicus* | — | Unknown | `perch-v2-uk` | `puffinus-mauretanicus.png` |
| *Rana arvalis* | Moor Frog | Amphibia | `plus-v3-uk`, `perch-v2-uk` | `rana-arvalis.png` |
| *Rana dalmatina* | Agile Frog | Amphibia | `plus-v3-uk`, `perch-v2-uk` | `rana-dalmatina.png` |
| *Rana temporaria* | European Common Frog | Amphibia | `plus-v3-uk`, `perch-v2-uk` | `rana-temporaria.png` |
| *Rangifer tarandus* | Caribou | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `rangifer-tarandus.png` |
| *Rattus norvegicus* | Brown Rat | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `rattus-norvegicus.png` |
| *Rhacocleis annulata* | — | Unknown | `perch-v2-uk` | `rhacocleis-annulata.png` |
| *Rhodostethia rosea* | Ross's Gull | Aves | `plus-v3-uk`, `perch-v2-uk` | `rhodostethia-rosea.png` |
| *Roeseliana roeselii* | Roesel's Bush-cricket | Insecta | `plus-v3-uk`, `perch-v2-uk` | `roeseliana-roeselii.png` |
| *Ruspolia nitidula* | Large Conehead | Insecta | `plus-v3-uk`, `perch-v2-uk` | `ruspolia-nitidula.png` |
| *Saxicola maurus* | Siberian Stonechat | Aves | `plus-v3-uk`, `perch-v2-uk` | `saxicola-maurus.png` |
| *Saxicola stejnegeri* | Amur Stonechat | Unknown | `perch-v2-uk` | `saxicola-stejnegeri.png` |
| *Schoeniclus rutilus* | Chestnut Bunting | Aves | `plus-v3-uk` | `schoeniclus-rutilus.png` |
| *Schoeniclus spodocephalus* | Black-faced Bunting | Aves | `plus-v3-uk` | `schoeniclus-spodocephalus.png` |
| *Sciurus carolinensis* | Eastern Gray Squirrel | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `sciurus-carolinensis.png` |
| *Sciurus vulgaris* | Eurasian Red Squirrel | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `sciurus-vulgaris.png` |
| *Sibirionetta formosa* | Baikal Teal | Aves | `plus-v3-uk`, `perch-v2-uk` | `sibirionetta-formosa.png` |
| *Sorex araneus* | Common Shrew | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `sorex-araneus.png` |
| *Sorex minutus* | Eurasian Pygmy Shrew | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `sorex-minutus.png` |
| *Stenobothrus lineatus* | Stripe-winged Grasshopper | Insecta | `plus-v3-uk`, `perch-v2-uk` | `stenobothrus-lineatus.png` |
| *Stethophyma grossum* | Large Marsh Grasshopper | Insecta | `plus-v3-uk`, `perch-v2-uk` | `stethophyma-grossum.png` |
| *Sus scrofa* | Wild Boar | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `sus-scrofa.png` |
| *Synthliboramphus antiquus* | Ancient Murrelet | Aves | `plus-v3-uk`, `perch-v2-uk` | `synthliboramphus-antiquus.png` |
| *Syrmaticus reevesii* | Reeves's Pheasant | Aves | `plus-v3-uk`, `perch-v2-uk` | `syrmaticus-reevesii.png` |
| *Tadorna cana* | South African Shelduck | Aves | `plus-v3-uk`, `perch-v2-uk` | `tadorna-cana.png` |
| *Talpa europaea* | — | Unknown | `perch-v2-uk` | `talpa-europaea.png` |
| *Tessellana tessellata* | Brown-spotted Bush-cricket | Insecta | `plus-v3-uk`, `perch-v2-uk` | `tessellana-tessellata.png` |
| *Tettigonia viridissima* | Great Green Bush-cricket | Insecta | `plus-v3-uk`, `perch-v2-uk` | `tettigonia-viridissima.png` |
| *Thalassarche melanophris* | Black-browed Albatross | Aves | `plus-v3-uk`, `perch-v2-uk` | `thalassarche-melanophris.png` |
| *Threskiornis aethiopicus* | African Sacred Ibis | Aves | `plus-v3-uk`, `perch-v2-uk` | `threskiornis-aethiopicus.png` |
| *Turdus obscurus* | Eyebrowed Thrush | Aves | `plus-v3-uk`, `perch-v2-uk` | `turdus-obscurus.png` |
| *Tursiops truncatus* | Common Bottlenose Dolphin | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `tursiops-truncatus.png` |
| *Vanellus gregarius* | Sociable Lapwing | Aves | `plus-v3-uk`, `perch-v2-uk` | `vanellus-gregarius.png` |
| *Vulpes lagopus* | Arctic Fox | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `vulpes-lagopus.png` |
| *Vulpes vulpes* | Red Fox | Mammalia | `plus-v3-uk`, `perch-v2-uk` | `vulpes-vulpes.png` |
<!-- GENERATED:END -->
