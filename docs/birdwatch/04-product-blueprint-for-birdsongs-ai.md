# Product Blueprint: `1hr Bird Watch` & Sit-Spot Practice in `birdsongs.ai`

Built directly on top of our existing Flutter components (`NativePlate`, `WalkSummarySheet`, `EcologicalExportDialog`, `fetchWeather`, `JournalStore`, and the v1 `1hr Watch` timer in [native_plate.dart](file:///Users/ed/birdsongs-updates/lib/native/native_plate.dart)), this roadmap takes the feature from v1 countdown to a deeply restful yet scientifically shareable survey tool ahead of late-January's **RSPB Big Garden Birdwatch**.

---

## Phase 1 — Ahead of RSPB Big Garden Birdwatch (High-Impact MVP)

1. **Richer `1hr Watch` Start Sheet (replaces basic briefing dialog)**
   - Choose or reuse a **Sit Spot** name (e.g. *Back Garden*, *Balcony*, defaults cleanly to `nearestPlace`).
   - Quick 1-tap survey context chips: `Garden`, `Balcony`, `Park`, plus `Feeders (Y/N)` and `Mic sheltered / Outdoor`.
   - Optional **"Quiet sit-spot mode"** toggle: dims plate chrome after 10 seconds to a calm countdown pill (`47 min left`) + subtle Song Scribble trace so the user sits peacefully without screen distraction.
   - Reliable 60-minute execution on iOS/macOS (keep recording wake-lock alive; gentle optional single chime at `60:00`).

2. **Post-Watch "Birdwatch Tally" Review in `WalkSummarySheet`**
   - When a `1hr Watch` session ends (`session.targetMinutes == 60` / survey metadata saved on `Session`), `WalkSummarySheet` adds a **Birdwatch Tally** card alongside *Most active species*:
     - Each acoustically detected species lists `Calls`, `Active min`, and `First–Last` timestamp + quick audio play check.
     - User can toggle **`Landed`** (vs *Flyover only*) and tap `+ / −` to set **`Peak together`** (simultaneous maximum count for RSPB submission), or tap **+ Add silent species seen** for non-calling garden visitors (e.g. Dunnock, Wren, Sparrowhawk) tagged strictly as visual-only (`HumanObservation`).

3. **One-Tap Birdwatch Tally Card Export**
   - Clean share/copy view formatted directly to mirror the RSPB online form (species name + Peak count, excluding Flyover-only audio hits), plus updated `EcologicalExportDialog` CSV columns (`samplingEffort`, `peakSimultaneous`, `landedConfirmed`).

---

## Phase 2 — Year-Round Sit-Spot Habit & Longitudinal Science

1. **Saved Sit Spots (`SitSpotStore` / `JournalStore` link)**
   - Group recurring 1-hour stationary sessions at the same coordinates (within `~50 m`) under one named spot (*"Allotment Bench"*).
   - **Sit-Spot Timeline Card:** see morning vs afternoon weather sensitivity, seasonal species accumulation, dawn-onset drift across spring, and first-of-year migrants at that exact bench.

2. **Scientific Export Presets (`lib/store/ecological_export.dart`)**
   - **eBird Stationary CSV** preset (`Protocol = Stationary`, `Duration = 60`, `Count` or `X` for audio-only presence).
   - **BTO BirdTrack Complete List** CSV preset.
   - **Darwin Core JSON/CSV bundle** (`Event` + `Occurrence` + audio verification confidence).

---

## Phase 3 — Community Sit-Spot Soundscape Sharing (Opt-In)

1. **Anonymised Hourly Summary Sharing**
   - Users can opt in to share verified 1-hour sit-spot summaries to a collective conservation/wellbeing map (`1 km` grid square fuzzing):
     - Species richness, active minutes per species, wind/weather snapshot, and acoustic habitat tags (*garden*, *park*, *woodland*).
   - Combined with acoustic soundscape indices (NDSI bio-vs-anthro ratio, Acoustic Complexity Index) from the station/local recorder, every quiet hour sitting outdoors contributes structured open data to UK biodiversity monitoring without sacrificing user stillness or home privacy.
