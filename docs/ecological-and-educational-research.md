# Ecological, policy, charity & educational research

Updated 7 Dec 2026. Branch: `updates` (worktree `/Users/ed/birdsongs-updates`). Companion to [remote-station-filtering.md](remote-station-filtering.md).

---

## Core design principle: three progressive layers

`birdsongs.ai`'s strength is its calm, vintage natural-history plate. To serve a child, a casual gardener, and a professional ecologist without turning the plate into a busy dashboard, science and detail should sit in **three progressive layers**:

1. **The Plate (serene surface):** Stays visual, uncluttered, and balanced — species sized fairly (e.g. via Active Minutes and bird-balanced bat weighting), never swamped by raw classifier triggers.
2. **One Tap Away (learning & natural history):** BirdCards, the HD Sonograph (`sonograph_screen.dart`), Song Scribble (`song_scribble.dart`), reference calls (`reference_audio.dart`), and end-of-walk / daily **Field Note Summaries**.
3. **Station & Export Tools (rigorous science):** Audit trails, weather/effort logs, ecoacoustic indices, sensitive-species blurring, and standard ecological exports (**Darwin Core**, **BTO**, **GUANO**, **GCSE fieldwork CSV**).

---

## Part 1 — Ecologists, consultants & statutory policy

### 1. Biodiversity Net Gain (BNG — Environment Act 2021, England)
- **The policy reality:** Most developments in England must now deliver at least a **10% Biodiversity Net Gain**, with significant on-site and all off-site habitat gains legally secured and monitored over a **30-year timeframe**.
- **Why Passive Acoustic Monitoring (PAM) fits:** Sending ecologists into the field for 30 years is expensive and intermittent. Defra, Natural England, JNCC, and Forest Research are actively standardising ecoacoustic monitoring as a repeatable, auditable way to prove whether restored woodlands, hedgerows, wetlands, and rewilded plots are actually functioning ecologically.
- **Data points BNG & habitat-condition assessors need:**
  - **Year-on-year species richness** (comparing baseline year 0 against years 1, 3, 5, 10, 30 at the same location and season).
  - **Indicator guilds** rather than raw totals — specifically species contributing to the **UK Farmland Bird Index** and **UK Woodland Bird Index** (and wet/grassland specialists).
  - **Multi-taxa ecosystem proof:** Simultaneous tracking of birds, ultrasonic bats, bush-crickets/orthoptera, and amphibians (`taxonClassOf` in `lib/engine/labels.dart` already distinguishes aves, mammalia, amphibia, insecta).
  - **Verifiable audio evidence:** Permanent, date-stamped clips backing up key species claims so a local planning authority or ecological auditor can inspect them.

### 2. BCT Bat Survey Guidelines (4th edition, Sept 2023 / Mar 2024)
For planning applications and Environmental Impact Assessments (EIAs), the Bat Conservation Trust's 4th edition sets strict standards for static acoustic detectors:

- **Seasonal survey windows & duration:** Spring (Apr–May), Summer (Jun–mid-Aug), and Autumn (mid-Aug–Oct), typically requiring a **minimum of 5 consecutive weather-compliant nights** per season.
- **Sunset-to-sunrise timing & emergence offsets:** Detectors must run across the full dusk-to-dawn window, adjusted for local sunset and sunrise. Recording the **minutes after sunset** (or before sunrise) of each pass is high-value ecological evidence: early pre-sunset or immediate post-sunset passes strongly indicate a nearby maternity or summer roost.
- **Weather qualification per night:** Nights with heavy rain, strong winds, or low temperatures suppress bat flight and cannot count as compliant survey nights. `birdsongs.ai` already logs station hourly weather (`dayWeather` in `station_feed.dart`); flagging each night as *compliant / marginal / non-compliant* against temperature, wind, and rain thresholds makes the data survey-ready.
- **Deployment metadata (CIEEM / GUANO):** Exact coordinates / OS Grid Reference, habitat note, microphone model, mounting height and clearance (≥1.5 m from clutter/surfaces), sample rate (e.g. ≥192 / 256 / 384 kHz), plus classifier name, version, and confidence threshold.
- **Mandatory human verification:** BCT's 4th edition explicitly states that automated software IDs **cannot** be used alone without expert human verification — especially for *Myotis* spp., long-eared bats (*Plecotus*), *Barbastella*, and *Nyctalus* species. `birdsongs.ai` already stores `reviewStatus` (`correct` / `wrong` / `unreviewed`) and provides an HD spectrogram (`sonograph_screen.dart`); adding **verifier name/initials** and **verification notes** completes the audit trail.

### 3. Ecoacoustic & soundscape policy indices (for a 24/7 Docker station)
A permanent station on raw audio can compute lightweight summary indices every hour *without* needing to store terabytes of continuous `.wav` files:

| Index | What it measures | Policy & ecological value |
|---|---|---|
| **NDSI (Normalized Difference Soundscape Index)** | Ratio of biological mid/high-frequency energy (**biophony**, e.g. 2–11 kHz birdsong) to low-frequency human noise (**anthrophony**, e.g. 1–2 kHz traffic/machinery). | Measures urban noise masking, road-scheme impact EIAs, and statutory **Quiet Areas**; shows visually when traffic drowns out dawn chorus. |
| **ACI (Acoustic Complexity Index)** | Temporal variability in intensity per frequency bin — high for birdsong and insect chirps, low for steady engine/wind hum. | Tracks overall biotic activity even when species ID models miss overlapping calls. |
| **ADI (Acoustic Diversity Index)** | Evenness of sound energy spread across frequency bands (Shannon-like index). | Proxy for acoustic niche partitioning and community diversity across habitats. |
| **BI (Bioacoustic Index)** | Area under the curve of sound level across avian frequencies (2–8 kHz). | Simple proxy for dawn/dusk chorus strength and seasonal phenology. |
| **Geophony tagging** | Wind and rain energy signatures alongside weather data. | Explains quiet nights/days so poor weather isn't mistaken for an ecological crash. |

### 4. Scientific exchange formats & sensitive-species protection

#### Darwin Core (`basisOfRecord: MachineObservation`) — NBN Atlas & GBIF
National repositories (the **NBN Atlas** in the UK and **GBIF** globally) use **Darwin Core (DwC)**. Under TDWG best practice for automated acoustic sensors, records should export with:
- `occurrenceID` (unique UUID per detection/event) and `eventID` (station + date or survey session UUID)
- `basisOfRecord`: **`MachineObservation`** (explicitly distinguishing AI/sensor detections from human `HumanObservation`)
- `scientificName`, `vernacularName`, `eventDate` (ISO-8601 with timezone/UTC)
- `decimalLatitude`, `decimalLongitude`, `coordinateUncertaintyInMeters`, `geodeticDatum` (`WGS84`)
- `identificationVerificationStatus` (`unverified`, `verified` — mapped from `reviewStatus`)
- `identifiedBy` (e.g. `BirdNET+ v3.0.1` or human verifier name once reviewed)
- `identificationRemarks` (model name, version, confidence score, threshold, source mic)
- `samplingProtocol` (e.g. `Passive acoustic monitoring; 24/7 static station; 48 kHz` or `384 kHz ultrasonic`)
- `associatedMedia` (clip/spectrogram link) and `license`

#### GUANO metadata in exported `.wav` clips
Embedding **GUANO** chunks in exported `.wav` audio clips makes them directly readable by the **BTO Acoustic Pipeline**, Wildlife Acoustics **Kaleidoscope**, and Cornell's **Raven Pro** without losing timestamp, GPS, species, or hardware fields.

#### Schedule 1 birds & bats — legal location blurring
- Under the **Wildlife and Countryside Act 1981** (Schedule 1 birds — e.g. Barn Owl, Kingfisher, Peregrine, Woodlark, Cetti's Warbler, Brambling/Fieldfare/Redwing in breeding contexts) and the **Conservation of Habitats and Species Regulations** (all UK bats and their roosts), publishing exact high-resolution coordinates risks disturbance or persecution.
- **What `birdsongs.ai` should enforce on exports/shares:**
  - **Public / community exports (NBN public tier, social shares):** Automatically blur sensitive species coordinates to a **2 km tetrad** or **10 km hectad** (and optionally withhold breeding-season months for Schedule 1 birds).
  - **Private / professional exports (LERCs — Local Environmental Records Centres, licensed ecologists):** Allow full-resolution OS Grid Reference / WGS84 export behind an explicit toggle clearly marked for confidential records-centre submission.

---

## Part 2 — Charities, citizen science & community conservation

Wildlife charities (RSPB, BTO, Wildlife Trusts, Bat Conservation Trust, Woodland Trust, local parish nature groups) want **clean, comparable stories and verified records** rather than raw detector dumps:

1. **BoCC5 Conservation Status Tagging (*Birds of Conservation Concern 5*):**
   - Tag every UK species locally with its BoCC5 **Red**, **Amber**, or **Green** status (e.g. **Red:** Swift, House Martin, Greenfinch, Starling, House Sparrow, Song Thrush, Mistle Thrush, Cuckoo, Lapwing, Curlew; **Amber:** Wren, Dunnock, Tawny Owl, Bullfinch, Kestrel, Meadow Pipit).
   - Surfaces immediate conservation insight: *"4 Red-list and 6 Amber-list species recorded here this week"* — invaluable for Wildlife Trust reserve reports, parish biodiversity audits, and grant applications.
2. **Phenology & Climate Tracking (Woodland Trust *Nature's Calendar*):**
   - Automatically track **First-of-Year** and **Last-of-Year** dates for seasonal migrants (Chiffchaff, Blackcap, Swallow, House Martin, Swift, Cuckoo, Willow Warbler, Redwing, Fieldfare) alongside daily temperature and year-on-year comparison.
   - Automatically compute **Dawn Chorus onset** relative to local sunrise across the spring.
3. **Nocturnal Migration ("Nocmig") Digest:**
   - Remote 24/7 stations routinely pick up overnight flight calls (Redwing, Song Thrush, Blackbird, Golden Plover, Curlew, Oystercatcher, Grey Heron) flying overhead in the dark.
   - An *"Overnight Passage"* card (filtering nocturnal avian flight calls between sunset and sunrise, separate from bats) turns any garden station into a backyard migration observatory.
4. **One-Tap Citizen-Science Checklists:**
   - **BTO BirdTrack / eBird export:** Complete checklist format with start time, duration, stationary vs travelling distance (from `track.jsonl`), and effort-normalised species list.
   - **RSPB Big Garden Birdwatch / BTO Garden BirdWatch helper:** 1-hour timer mode combining acoustic presence with quick visual max-simultaneous-count taps via `Log sighting`.
   - **iRecord / LERC CSV:** Pre-formatted with OS Grid Reference, verifier status, and audio evidence link.

---

## Part 3 — Teaching children & adults about birdwatching & nature

Right now, local mode is great at answering *"What bird is singing right now?"* Adding gentle learning loops turns both local walks and remote stations into a field teacher:

### 1. Local mode: End-of-Walk "Field Note Summary"
When a user stops a listening walk (or taps a summary on a past day), present a single calm paper sheet showing:
- **Where & conditions:** Town/reserve/ancient wood (`walk_names.dart`, `landmarks.dart`), duration, distance walked, and weather.
- **Activity snapshot:** Total species, **species per hour**, total **Active Minutes**, and any **new lifetime species** (`JournalStore`).
- **Highlights:** Top 3 most active species, any **BoCC5 Red/Amber** conservation species, and a tiny dawn-to-dusk or walk-timeline bar showing when activity peaked.

### 2. "Listen with Your Eyes" (Spectrogram & Song-Shape Learning)
Bioacoustic education research shows beginners struggle to untangle overlapping songs by ear alone, whereas seeing pitch, rhythm, and syllable shapes on a spectrogram rapidly builds recognition:
- **Plain-English song cues on BirdCard:** One concise sentence describing rhythm and pitch (e.g. Great Tit's two-note *"teacher-teacher"* saw; Song Thrush repeating phrases 2–3× vs Blackbird's unhurried fluty warble; Common vs Soprano Pipistrelle peaking at ~45 kHz vs ~55 kHz).
- **Sound-alike pairs:** Direct side-by-side play + spectrogram comparison (Chiffchaff vs Willow Warbler, Blackcap vs Garden Warbler, Blue Tit vs Coal Tit, Pipistrelle 45 vs 55).
- **"Who Sang This?" Ear-Training from Your Own Recordings:** Pick a verified 3-second clip recorded **in the user's own garden or walk**, show its spectrogram alongside 3–4 vintage plates from species that actually live there, play the clip, and reveal the bird. Learning from *your own garden's Robin and Wren* sticks far faster than generic studio clips.

### 3. Schools, Forest School & Natural History GCSE ("Live School Nature Window")
A single remote station installed in a school wildlife garden or hedge turns a classroom iPad or wall screen into a living science lab:
- **Simple daily counts for younger pupils (KS1–KS2):** *"14 bird species visited the school hedge today; Blackbird was heard in 9 different hours."*
- **Maths & Science (KS3–Natural History GCSE):**
  - Compare **Dawn Chorus onset vs Sunrise** across the spring term.
  - Compare **Biophony vs Traffic Noise (NDSI)** — children can literally see school-run drop-off traffic masking birdsong at 08:45.
  - **RSPB Big Schools' Birdwatch** 1-hour classroom mode.
  - Clean **GCSE Fieldwork CSV export** (hourly species richness, Active Minutes, temperature, weather) ready for hypothesis testing in geography or biology lessons.
- **Child-safe defaults (UK Children's Code):** Local/LAN-only or coordinate-hidden school views with no public sharing and no exact school/home coordinates exposed.

---

## Part 4 — Simple counting vs deep science: master data-points matrix

| Data point | What it tells you | Already in `birdsongs.ai`? | Best audience | Works on |
|---|---|---|---|---|
| **Species Richness** | Total distinct species heard in period | Yes | Everyone | Local, Go, BW, Docker |
| **Active Minutes (Presence/min)** | Distinct 1-min bins heard (defeats 1,200-call bat / close-singer bias) | **New** (timestamps already kept) | Simple counting, Ecologists, Schools | Local, Go (day/archive), BW (day/archive), Docker |
| **Active Hours (`x / 24 h`)** | How many hours of the day a species was present | Partial (hourly arrays fetched) | Simple counting, Gardens, Schools | Local, Go, BW, Docker |
| **Species / Hour & Calls / Hour** | Richness and activity normalised by listening time | **New** | Surveys, Schools, Ecologists | Local, Go, BW, Docker (best with uptime) |
| **Visits / Bouts** | Distinct visits separated by quiet gaps (5 min bird / 30 s bat) | Local (`endAt`); **New** on stations | Simple counting, Garden surveys | Local, Go (day/archive), BW (day/archive), Docker |
| **BCT Bat Passes & Sunset Offset** | ≥2 calls with ≥1 s gap + minutes after sunset / before sunrise | **New** (sunset already calculated) | Ecologists (BCT 4th ed.) | Go (day/archive), BW (day/archive), Docker |
| **Cross-Mic Dedup & Garden Zone** | Merges 4 mics into 1 garden event; keeps best clip + notes zone | **New** (`sourceId` available on Go) | Garden stations, Ecologists | Go, Docker |
| **Station Uptime / Listening Hours** | Exact minutes each mic was online (separates silence from downtime) | **New** (station-side only) | Ecologists, Policy, BNG | **Docker Station only** |
| **BoCC5 Red / Amber Status** | UK conservation priority tagging | **New** (static lookup table) | Charities, Policy, Gardens | Local, Go, BW, Docker |
| **Migrant First / Last Dates** | First & last date each seasonal migrant appears per year | **New** (derivable from `StationArchive`) | Charities (*Nature's Calendar*), Gardens | Go (archive), Docker |
| **Dawn Chorus Onset** | First avian song relative to sunrise + peak chorus hour | **New** | Schools, Phenology, Ecologists | Local, Go (day/archive), Docker |
| **Overnight Passage ("Nocmig")** | Nocturnal avian flight calls between sunset and sunrise | **New** (sunset + avian filter) | Citizen science, Birders | Go (day/archive), BW, Docker |
| **Ecoacoustic Indices (NDSI, ACI, ADI)** | Biophony vs urban noise (anthrophony) & soundscape complexity | **New** (audio-stream DSP) | Policy, EIAs, Schools | **Docker Station only** |
| **Weather-Qualified Nights** | Flags bat nights meeting min temp / low wind / dry conditions | Partial (`weather` already stored) | Ecologists (BCT 4th ed.) | Go (day/archive), Docker |
| **Human Verification Audit Trail** | `reviewStatus` + verifier initials + notes + sonograph link | Partial (`reviewStatus` exists) | Ecologists, LERCs, BNG | Local, Go, Docker |
| **Schedule 1 & Bat Location Blur** | Auto-masks sensitive species to 2 km / 10 km on public exports | **New** | Policy, Charities, NBN Atlas | Local, Go, BW, Docker |
| **Darwin Core (`MachineObservation`) & GUANO** | Standard biodiversity CSV/JSON & metadata-tagged WAV clips | **New** | Ecologists, NBN Atlas, BTO Pipeline | Local, Go, Docker |
| **Walk Summary & Ear-Training Clips** | End-of-walk card + "Who Sang This?" quiz using your own clips | **New** (clips & sonograph exist) | Children, Adult learners, Schools | Local, Go, Docker |

---

## Part 5 — Phased roadmap (what to build first for highest impact)

1. **Phase 1 — Immediate (branch `updates`, inside the Flutter app):**
   - Remote station filtering & birdwatch metrics from [remote-station-filtering.md](remote-station-filtering.md): **Active Minutes**, **10–15 s cross-source deduplication**, **multi-model bat deduplication**, **bird-anchored bat collage weighting**, and **Hours Heard / Species per Hour**.
   - **BoCC5 Red/Amber status** lookup table (tiny bundled asset/map, zero network dependency).
   - **Local End-of-Walk Field Note Summary** card when finishing or viewing a local session.
2. **Phase 2 — Near-term (citizen science, verification & learning):**
   - **Verifier name/notes** on `BirdCard` / `Sonograph` review + **Darwin Core (`MachineObservation`), BTO/eBird checklist, and iRecord CSV exports** with automatic **Schedule 1 & bat coordinate blurring** (full-res LERC mode behind an explicit toggle).
   - **Garden Phenology & Overnight Passage ("Nocmig")** views built directly over `StationArchive`'s local day folders.
   - **"Who Sang This?"** ear-training using the user's own verified recordings + **1-hour RSPB/BTO Birdwatch timer** + **GCSE fieldwork CSV export**.
3. **Phase 3 — Custom Docker station (`server/station/` on Unraid `Moulin-rouge`):**
   - Multi-mic **Garden Array** treating 4 named zones as 1 station (highest-SNR clip selection + zone attribution).
   - Built-in **mic uptime/effort logging** and **hourly NDSI / ACI / ADI soundscape indices**.
   - **BCT-compliant bat night reports** (sunset/sunrise offsets + weather compliance) and live SSE/WebSocket scribble stream into `StationFeed`.
