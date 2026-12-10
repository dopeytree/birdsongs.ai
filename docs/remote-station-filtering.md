# Remote station filtering: research & plan

Updated 7 Dec 2026. Branch: `updates` (worktree `/Users/ed/birdsongs-updates`). See also [ecological-and-educational-research.md](ecological-and-educational-research.md) for policy, BNG/BCT, charity, and educational data points.

---

## Context in `birdsongs.ai`

- **No night-time plate toggle:** The night-time view toggle has been removed from the plate UI (`Light` still exists in `lib/native/station_feed.dart`, defaulting to `Light.all`, with no day/night switch in `lib/native/native_plate.dart`). Every remote-station plate therefore shows daytime birds and nocturnal bats together on the same canvas.
- **How the collage sizes species (`lib/native/collage_layout.dart`):** In *Latest & most heard*, `layoutCollage` scales each species by `(weight / maxWeight) ^ 0.45` with a `0.2` linear floor (`area = scale * scale`). Whoever has the highest `weight` sets `maxWeight`, takes the centre spot, and shrinks every quieter species relative to itself.
- **How remote stations currently count (`lib/native/station_feed.dart`, `lib/native/station_archive.dart`):**
  - For a single day (`Today` or a picked date), `_callsGo` already fetches every raw detection from BirdNET-Go (`/api/v2/detections`), and `StationArchive` saves them locally as `stations/<id>/<day>/detections.jsonl` before counting `speciesOfCalls`.
  - For `Week`, `Month`, and `All`, `_speciesGo` currently asks BirdNET-Go's `/api/v2/analytics/species/summary`, which reports raw database totals across all audio sources and models.

---

## Part 1 — How birdwatching & ecological surveys count wildlife

Field ornithologists and bat surveyors almost never treat **raw call counts** as a measure of abundance or prominence, because one loud territorial individual near an observer or microphone easily drowns out quieter or scarcer species.

| Scheme / Protocol | Timeframe & effort | What is actually counted | Why it avoids call-count distortion |
|---|---|---|---|
| **RSPB Big Garden Birdwatch** | 1 hour snapshot | **Maximum simultaneous individuals** of each species seen at any one time (birds that land only; fly-overs excluded). | A single robin returning to a feeder 30 times in an hour still counts as `1`, never `30`. |
| **BTO Garden BirdWatch (GBW)** | Weekly recording period | **Weekly maximum count** seen together at one time in the garden. | Tracks typical peak flock/individual numbers rather than cumulative visits or noise. |
| **BTO Breeding Bird Survey (BBS)** | Two early-morning spring visits along two 1 km transects (200 m sections) | Individual birds seen or heard, placed in perpendicular **distance bands** (`0–25 m`, `25–100 m`, `>100 m`, plus fly-overs). | Separates nearby loud singers from distant ones and avoids double-counting the same bird across bands. |
| **BTO BirdTrack** | Complete lists of a visit (with start/end time) | Species **presence/absence** on complete checklists (yielding **reporting rate %**) plus estimated individuals. | Measures how reliably a species is encountered across visits rather than how chatty one bird is. |
| **eBird** | Stationary or travelling checklist (duration, distance, party size) | Estimated number of **distinct physical individuals** seen or heard (or `X` for presence). | Effort-normalised presence and individual headcounts, never raw song counts. |
| **Bat Conservation Trust (BCT) / NBMP** | Dusk-to-dawn / transect acoustic monitoring | **Bat passes** per night or per hour (a continuous sequence of ≥2 echolocation calls separated by **≥1 s** of silence). | Explicitly treated as an *activity index*, never an individual count or directly comparable to bird tallies. |
| **Passive Acoustic Monitoring (PAM) research** | Continuous 24/7 AudioMoth / ARU logs (BirdNET, etc.) | **Presence-per-Minute ("Active Minutes")** (`1` or `0` per 1-minute bin), **Presence-per-Hour**, **Vocal Activity Rate (VAR)**, or **Acoustic Occupancy**. | Literature flags raw BirdNET detection counts as severely biased by distance to mic, species vocal rate, and chunk overlap; **Active Minutes** neutralises burst singing and rapid echolocation. |

### Key takeaway from survey science
The acoustic equivalent of a human birdwatcher's checklist or "max at once" rule is **Presence-per-Minute (Active Minutes)** — counting how many distinct 1-minute (or 5-minute) intervals a species was heard in, rather than how many model windows fired.

---

## Part 2 — How other bird & bat apps count and display detections

| App / Platform | How detections are captured | How counts / lists are presented | How it handles repeats, confidence, or bats |
|---|---|---|---|
| **Merlin Bird ID (Sound ID)** | Live scrolling spectrogram evaluated in short temporal frames; filtered by GPS + date against eBird occurrence data. | Shows a clean **unique species checklist** (no raw call totals on the main list) with orange/yellow activity highlights showing *when* each species sang. | Never lets a prolific singer inflate a species' visual dominance on the list. |
| **BirdNET App & BirdNET Live** | Analyses audio in 3-second segments above a confidence threshold, filtered by location/week. | Ranked or chronological species list with peak confidence, segment count, and session logs. | BirdNET Live merges consecutive windows of the same species into **bouts** (`endAt`) — `birdsongs.ai` already uses this pattern for local listening in `lib/store/detection_store.dart`. |
| **whoBIRD** | Real-time offline BirdNET TFLite feed on Android. | Minimal live list with colour-coded confidence (`Green` / `Yellow` / `Red`) and chronological log. | Simple log view; no abundance-weighted visual sizing. |
| **ChirpOMatic** | On-demand short snippets (~12 s) recorded manually. | Ranked shortlist of likely matches with photos and audio clips. | Short-burst design avoids 24/7 accumulation altogether. |
| **Haikubox (incl. Birds & Bats)** | 24/7 backyard station cross-verifying with **BirdNET + HaikuNet**; ultrasonic variant pitch-shifts bat calls down. | Live feed, High/Medium/Low confidence filters, 24 h totals, "New/Notable" highlights. | Groups continuous detections into **Active Minutes / Visits** and applies time-window cooldowns so one persistent bird doesn't flood logs. |
| **BirdWeather (PUC, incl. Birds + Bats)** | 24/7 station logging per-window detections with confidence and soundscape clips; tags bat feeding buzzes. | Species totals, hourly/daily charts, and recording timeline; separate **Birds Only**, **Birds + Bats**, and **Bats Only** modes. | Separates birds and bats via hardware listening modes; raw totals still favour frequent vocalisers unless binned. |
| **BirdNET-Go** | Multi-source 24/7 station running independent pipelines per audio input (`sourceId` / `sourceName`) and per model (`modelType`: `"bird"` / `"bat"`). | Web UI links overlapping multi-mic hits with an *"Also heard by"* card, plus daily/summary analytics. | Still stores **separate database rows per mic and per model** — `/api/v2/detections` and `/api/v2/analytics/species/summary` count every row independently. |

---

## Part 3 — Why bats swamp birds (Bats vs European Robin baseline)

In a UK garden, comparing a **Common Pipistrelle** (*Pipistrellus pipistrellus*) with the noisiest garden bird — the **European Robin** (*Erithacus rubecula*) — explains why raw counts hit `1,200+` overnight:

1. **Biology (continuous radar vs spaced song bouts):**
   - A foraging **Common Pipistrelle** emits **10–15 echolocation pulses per second** continuously while commuting or looping around a garden hedge (spiking to **100–200 pulses/s** in a terminal feeding buzz). One bat feeding for 20 minutes triggers detections almost every fraction of a second.
   - A vocal **European Robin** sings structured territorial phrases (~3–8 phrases/minute during active dawn, dusk, or daytime spells), pausing between phrases and largely resting at night — typically **~150–400** BirdNET 3-second detections on a busy day.
2. **Ultrasonic "slow-down" window size & dual models:**
   - Standard BirdNET expects 144,000 samples (3.0 s at 48 kHz). **BattyBirdNET** feeds 144,000 samples captured at **256–384 kHz** straight into that input without downsampling — meaning each "window" is only **0.375–0.56 s** of real time (**5×–8× faster** than a 3 s bird window).
   - Running **both** BSG-BAT and BattyBirdNET on the same station multiplies hits again for every bat pass.
3. **What that does to `birdsongs.ai`'s collage:**
   - Take a realistic garden day: **Common Pipistrelle = 1,200**, **Robin = 250**, **Wren = 30**.
   - With `scale = max(0.2, (weight / maxWeight) ^ 0.45)` and `area = scale ^ 2`:
     - Pipistrelle (`1,200`): `scale = 1.00`, `area = 1.00` (takes the centre).
     - Robin (`250`): `scale = (250 / 1200) ^ 0.45 = 0.49`, `area = 0.24` (a quarter the area of the bat).
     - Wren (`30`): `(30 / 1200) ^ 0.45 = 0.19` → clamped to the `0.20` floor, `area = 0.04`.
   - One bat foraging for 20 minutes shrinks every garden bird on the plate.

---

## Part 4 — Four BirdNET-Go audio sources: station level vs visualiser level

### What BirdNET-Go does today
- Each of the 4 garden microphones / RTSP streams runs its own analysis pipeline and writes its own detection row tagged with `sourceId` (e.g. `audio_card_...` or `rtsp_...`, plus `sourceName` when authenticated) in the v2 schema.
- BirdNET-Go's *"Also heard by"* UI correlates simultaneous hits across sources, **but** `/api/v2/detections` and `/api/v2/analytics/species/summary` still return and sum every source's row separately.
- One loud Robin singing at the bottom of the garden can therefore log **up to 4×** the true count.

### Where to filter: visualiser (`birdsongs.ai`), not BirdNET-Go
Filtering at the **visualiser level** (leaving BirdNET-Go logging all 4 sources untouched) is the better architecture:
- Keeps full 4-mic coverage, cross-mic corroboration, and all 4 raw recordings intact in BirdNET-Go (and avoids maintaining a custom BirdNET-Go fork).
- Lets `birdsongs.ai` pick the **highest-confidence audio clip** out of the mics that heard each phrase.
- Works naturally with `StationArchive`, which already fetches and stores raw daily detections (`_callsGo` → `detections.jsonl`).

### Proposed cross-source & multi-model deduplication algorithm
1. **Capture metadata on every `StationCall`:** Parse and persist `sourceId`, `sourceName`, and `modelType` (`"bird"` / `"bat"`).
2. **Cluster overlapping cross-source detections (default window: 10–15 s):**
   - Walk calls sorted by timestamp `at` for each `sci`.
   - Maintain the current event cluster for `(sci, activeSources)`.
   - If the next call for `sci` arrives within `window` seconds **from a different `sourceId`**, merge it into the active event (and replace the representative clip/id if the new call has higher `confidence`).
   - If it arrives **from the same `sourceId`**, start a new event — so **two real Robin phrases 6 s apart stay 2 detections**, while **one phrase heard across all 4 mics becomes 1 detection**.
   - *(Fallback if `sourceId` is missing on older/unauthenticated feeds: optionally collapse identical `sci` within a shorter 2–3 s window so multi-model hits still merge.)*
3. **Multi-model deduplication (bats & dual models):**
   - Merge detections of the same `sci` within ~2–3 s on the *same* source (e.g. BSG-BAT + BattyBirdNET firing on the same bat pass).
4. **Multi-day spans (`Week` / `Month`):**
   - Aggregate from `StationArchive`'s saved days wherever present (giving deduplicated multi-day counts too), falling back to BirdNET-Go's summary endpoint only for unarchived days.

---

## Part 5 — Candidate strategies for balancing the plate

Because the night-time view toggle has been removed, birds and bats always share the same plate. Four ways to handle sizing and counts:

### Strategy 1 — Active Minutes (Presence-per-Minute) for collage weight
- Count how many **distinct minutes** (`HH:MM`, `0–1440` per day) each species was heard, and use that as the collage `weight` (while optionally still showing raw or deduplicated call counts in text).
- **What happens to our garden example:**
  - Pipistrelle foraging continuously for 20 minutes = **~20 active minutes** (`1,200` raw calls collapse cleanly).
  - Robin singing in bouts across dawn, daytime, and dusk = **~60–90 active minutes**.
  - 4 mics hearing 1 Robin in the same minute = **1 active minute**.
  - 2 bat models firing in the same minute = **1 active minute**.
- **Strength:** Directly matches PAM ecological best practice (and Haikubox's model) and solves bats, burst singing, multi-mic duplication, and dual bat models in **one simple rule**.
- **Caveat:** Needs raw timestamps (available on `Today`, any single picked day, and any cached day in `StationArchive`). Unarchived multi-day BirdNET-Go summary responses only carry total counts, so those still need a fallback cap (Strategy 2).

### Strategy 2 — Cross-source dedup + Bird-anchored bat cap
- Deduplicate across mics (`10–15 s` window) and multi-model hits (`2–3 s`), then for collage sizing only, scale bat weights down (e.g. `÷ 10`) and **cap every bat at e.g. 50–60% of the top bird's weight** whenever at least one bird is present.
- **Strength:** Works identically on `Today`, `Week`, `Month`, and `All`, and adapts automatically between a quiet winter day (Robin = `15`, bat capped at `8–9`) and a busy summer month (Robin = `6,000`, bat capped at `3,000–3,600`).

### Strategy 3 — Cross-source dedup + Manual bat cap (e.g. `50`)
- Deduplicate across mics, then clamp any bat's collage `weight` to a user-chosen ceiling (such as `50` per bat species).
- **Caveat:** A fixed number doesn't scale across spans or seasons — on a quiet winter day (Robin = `15`), `50` still puts the bat in the centre; over a 30-day `Month` (Robin = `6,000`), `50` shrinks bats to the `0.2` floor.

### Strategy 4 — Hybrid (Recommended)
1. **Never throw away raw data:** Keep raw detections and counts intact in `StationArchive` and on the BirdCard so nothing is lost.
2. **Clean the signal first:** Run cross-source (`10–15 s`) and multi-model (`2–3 s`) deduplication on `BirdNET-Go` stations in `birdsongs.ai`.
3. **Offer a clear weighting choice for the plate:**
   - **Active minutes** (recommended default when timestamps are available, falling back to bird-anchored bat scaling on unarchived multi-day summaries), **or**
   - **Balanced calls** (deduplicated calls with a bird-anchored bat cap — or an optional manual ceiling such as `50` if preferred).

---

## Part 6 — Why BirdNET-Go doesn't do this

1. **Event-logger heritage (BirdNET-Pi DNA):** BirdNET-Go was built around a raw detection event log where 1 database row equals 1 classifier trigger. Its charts, SQL queries, MQTT payloads, and BirdWeather exports all assume raw hits.
2. **Multi-source and bats bolted on later:** `sourceId` and ultrasonic bat models were layered onto that single-mic bird-log architecture. Collapsing rows at ingestion would break per-source diagnostics and clip storage, while retrofitting ecological aggregation across every `/api/v2/analytics/*` endpoint would require a major overhaul.
3. **Telemetry tool vs visual plate:** BirdNET-Go focuses on hardware/model throughput and broad integrations (Raspberry Pi, RTSP, Home Assistant, MQTT) shown in tables and line charts — it has no proportional collage where a 1,200-hit bat physically shrinks every bird on screen.
4. **Acoustic headcount ambiguity:** Audio alone cannot prove whether 10 calls came from 1 bird or 2 without microphone-array localisation, so telemetry tools default to logging raw model triggers.

---

## Part 7 — Birdwatch-style counting for both local & remote (including BirdNET-Go & BirdWeather)

`birdsongs.ai` already uses closely aligned session storage locally (`Session` + `Detection` bouts with `start`/`end`, GPS `track.jsonl`, and manual `Log sighting`) and remotely (`StationCall` + `StationArchive` in `detections.jsonl`). That lets us apply the same birdwatch metrics across both modes:

- **Active Minutes (Presence-per-Minute):** Distinct minutes in which a species was heard (`0–60` per hour, `0–1440` per day). Works identically on local walks, single remote days, and archived remote weeks/months.
- **Hours Heard / Species per Hour / Calls per Hour:** Effort-normalised activity (e.g. *"heard in 9 of 24 hours"*, *"28 species · 3.2/hr"*). Works across **all** sources, including BirdNET-Go hourly summaries (`_hoursGo` / `hourly_counts`) and BirdWeather (`detectionCounts(group: 60)`).
- **Visits / Bouts:** Grouping detections separated by a quiet gap (e.g. 5 minutes for garden visits, 30 seconds for bat foraging bouts).
- **Optional 1-hour Garden Birdwatch mode (RSPB/BTO style):** A timed 60-minute stationary listen (recorded locally or sliced from a remote station) pairing acoustic species presence with quick visual max-simultaneous-count taps via `Log sighting`.

### What overlays we can layer onto any BirdNET-Go or BirdWeather station today

| Capability / Overlay | BirdNET-Go station | Public BirdWeather station |
|---|---|---|
| **Raw single-day calls** | Full access via `_callsGo` (`/api/v2/detections`), archived per day in `StationArchive`. | Full access via `_callsBW` (GraphQL cursor pagination; slower on very busy stations). |
| **Active Minutes & Visits/Bouts** | Yes — on `Today`, any picked day, and all cached days in `StationArchive`. | Yes — on fetched/archived single days (and hourly presence on longer spans). |
| **Cross-source dedup (`10–15 s`) & multi-model bat dedup** | Yes — `sourceId`, `sourceName`, and `modelType` are available per detection. | Partial — BirdWeather stations are typically single-device, though multi-model/close hits can still be clustered by timestamp. |
| **Bat detection & weighting balance** | Yes — `modelType == "bat"` plus Chiroptera genus fallback. | Yes — BirdWeather exposes `species.classification` (`"bat"` vs `"avian"`, a one-line addition to our GraphQL query) plus Chiroptera fallback. |
| **Hours Heard / Species & Calls per Hour** | Yes — across all spans via `_hoursGo` (`time/succession` and `species/daily/batch`). | Yes — via `detectionCounts(group: 60)` (up to 7 days in one query, or per-day archives). |
| **What neither API gives us** | True station uptime/listening-hours (to tell quiet hours apart from dropped RTSP streams), cross-mic SNR/loudness comparison for best-clip picking, or instant server-side ecological digests over `All time`. | Same — no stream-uptime telemetry, no multi-mic array metadata, and no pre-aggregated Active Minutes over `All time`. |

---

## Part 8 — Building our own Docker station ("Birdsongs Station"): how to be better than BirdNET-Go

Rather than rebuilding BirdNET-Go's Home Assistant/MQTT/admin Swiss-army knife, a dedicated Docker station (`server/station/`) can focus on what makes a remote station genuinely better for a naturalist and for `birdsongs.ai`:

1. **Multi-mic "Garden Array" as one logical station:** Treat 4 microphones as 4 named zones (*Hedgerow*, *Pond*, *Oak*, *Patio*) inside one garden. Simultaneous hits merge into **1 garden event** (`heardBy: [...]`), automatically keeping the **highest-SNR / highest-confidence** audio clip and noting which zone the bird is in.
2. **Ecological counts + Uptime/Effort built into the database:** Store **Bouts/Visits**, **BCT Bat Passes**, **Active Minutes**, and exact **listening-uptime logs per mic** as first-class metrics, so `species/hour` and `active minutes / listening hour` stay accurate even when an RTSP stream drops.
3. **Smarter false-positive hygiene (no dynamic-threshold latching floods):** Pair `BirdNET+ v3.0` + `Perch v2` + `Geomodel v3.0.4` with cross-mic corroboration (two mics agreeing = instant trust) and singleton handling that *exempts* infrequent callers (owls, woodcocks, raptors) instead of blindly suppressing them.
4. **Native `birdsongs.ai` format & Codex integration:** Writes the app's own `session.json` / `detections.jsonl` / `.m4a` schema directly, streams live updates and lightweight scribble envelopes over SSE/WebSocket, and runs alongside `server/codex/` on Unraid (`Moulin-rouge`).
5. **Clean commercial-friendly licence:** Built purely on `Apache-2.0` (`BirdNET+ v3`, `Perch v2`, `Geomodel v3`) and `CC BY 4.0` (`BSG-BAT`) models — avoiding BirdNET-Go's `CC BY-NC-SA 4.0` restriction.
6. **Naturalist daily digests & survey exports:** Plain-English summaries (dawn peak, first-of-year arrivals, bat foraging bouts) plus BTO BirdTrack and RSPB 1-hour survey exports.

### Recommended two-stage path
- **Stage 1 (now, in the Flutter app):** Build the shared filtering and birdwatch metric layer inside `birdsongs.ai` so it works immediately across local walks, any BirdNET-Go station, and any public BirdWeather station.
- **Stage 2 (later, Docker on Unraid):** Once the metrics and presentation feel right in real garden use, build `server/station/` using the exact same local models + Garden Array dedup + uptime tracking, plugging straight into `StationFeed` as a third station kind alongside BirdNET-Go and BirdWeather.

---

## Part 9 — Proposed implementation plan (for `updates` once confirmed)

No Dart files have been modified yet. Once Ed confirms his choices, Stage 1 implementation in `/Users/ed/birdsongs-updates` will touch:

- **`lib/settings.dart`:** Per-station filter settings on `Station` (iCloud-synced): cross-source dedup toggle & window (`10–15 s`), plus bat/weighting mode (`activeMinutes` / `balancedCalls` / `manualCap` / `off`) and optional manual cap value.
- **`lib/native/station_feed.dart` & `lib/native/station_archive.dart`:** Parse and persist `sourceId`, `sourceName`, and `modelType` on `StationCall` and in `detections.jsonl` (plus `classification` on BirdWeather species); carry `isBat`, `rawCount`, and `activeMinutes` on `StationSpecies`.
- **`lib/native/station_filter.dart` (new pure module):** `isBatSpecies(...)` (using `modelType == 'bat'` / BirdWeather `classification` plus expanded Chiroptera genera fallback), `deduplicateStationCalls(...)`, `activeMinutesOf(...)`, `batCollageWeight(...)`, and shared hourly/effort helpers (`speciesPerHour`, `callsPerHour`, `hoursHeard`).
- **`lib/native/collage_view.dart` & `lib/native/native_plate.dart`:** Add optional `displayWeight` on `CollageBird` so collage layout uses the balanced weight while the Index of Species and BirdCard can keep true counts (or filtered counts, as Ed prefers).
- **`lib/ui/station_editor.dart`:** Clean per-station filter controls for remote stations.
- **Tests:** `test/station_filter_test.dart`, plus updates to `test/station_feed_test.dart` and `test/station_archive_test.dart`.

---

## Part 10 — Decisions needed from Ed before coding

1. **Scope order:** Happy to build **Stage 1 in the app first** (covering local walks + any BirdNET-Go / BirdWeather station) before scoping Stage 2 Docker?
2. **Plate weighting mode:** Do you prefer **Active Minutes** (with bird-anchored fallback on unarchived multi-day summaries), **Balanced calls** (bird-anchored cap, e.g. max 50–60% of the top bird), a **manual cap** (e.g. `50`), or a switch between them?
3. **Numbers shown in Index & BirdCard:** Should the text counts show the **deduplicated call count** (e.g. 4 mics merged to 1), **active minutes**, or **raw total** (with only the collage picture size balanced)?
4. **Cross-source dedup window:** Default to **10 s** or **15 s** (depending on your 4 RTSP streams' delay), and enable by default for BirdNET-Go stations?
5. **Field check (optional):** If handy, paste 1–2 raw JSON items from your BirdNET-Go `/api/v2/detections?numResults=2` so we match your exact `sourceId` / `sourceName` / `modelType` field names first try.
