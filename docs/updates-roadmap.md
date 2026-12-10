# Updates Roadmap (`updates` branch / `/Users/ed/birdsongs-updates`)

Updated 7 Dec 2026. Companion to [ecological-and-educational-research.md](ecological-and-educational-research.md) and [remote-station-filtering.md](remote-station-filtering.md).

This roadmap splits Phase 1 and Phase 2 into four self-contained chat milestones so each chat starts clean without context bloat.

---

## Milestone 1 (Phase 1) — Complete

Implemented and verified on `updates`:
- **Remote station filtering & birdwatch metrics (`lib/native/station_filter.dart`, `lib/settings.dart`, `lib/native/station_feed.dart`, `lib/native/station_archive.dart`, `lib/native/collage_view.dart`, `lib/ui/station_editor.dart`):**
  - Cross-source multi-mic deduplication (`10–20 s`, default `12 s`) and same-source multi-model deduplication (`3 s`), keeping the highest-confidence recording and source attribution while leaving raw `StationArchive` `detections.jsonl` untouched.
  - `isBatSpecies` detector using explicit `modelType` / BirdWeather `classification` plus Chiroptera genera & common-name fallbacks.
  - Hybrid collage weighting (`Active minutes` default with automatic `Balanced calls` fallback on unarchived multi-day summaries, plus `Cap bats` manual ceiling and `Raw calls`).
  - Birdwatch metrics: **Active Minutes**, **Visits / BCT Bat Passes**, **Hours Heard (`x / 24 h`)**, and **Species/hr**.
  - Archive-backed `Week` / `Month` aggregation when all past days in range are cached locally.
- **UK BoCC5 conservation status & Schedule 1 (`lib/native/conservation_status.dart`, `lib/native/bird_tags.dart`, `lib/native/bird_card.dart`):**
  - Zero-network lookup table covering BoCC5 Red (including the September 2024 seabird addendum), BoCC5 Amber (including Song Thrush, Wren, Dunnock, Bullfinch, Tawny Owl, Kestrel, Sparrowhawk), UK Schedule 1 species, and `isSensitiveLocationSpecies` (Schedule 1 + bats).
  - `BoCC5 Red` and `BoCC5 Amber` filter tags (`bird_tags.dart`), `UK conservation` row on `BirdCard`, and `Active minutes` / `Hours heard` / `Visits` on `BirdFacts` and `_StationCard`.
- **Field Note Summary (`lib/native/walk_summary_sheet.dart`, `lib/native/native_plate.dart`, `lib/ui/settings_button.dart`, `lib/ui/settings_screen.dart`):**
  - Calm vintage paper summary sheet shown automatically when stopping a non-empty local walk, and reachable anytime (local or remote station) via Quick Launch → **Summary**.
  - Shows place/date/weather, Haversine walk distance, species richness/hr, Active Minutes, new lifetime species, BoCC5 Red/Amber highlights, top 3 active species, engraved activity sparkbar, and plain-text sharing.

---

## Milestone 2 (Phase 2A) — Complete

Implemented and verified on `updates`:
- **Verifier identity & inline detection audit trail (`lib/settings.dart`, `lib/store/detection_store.dart`, `lib/ui/settings_screen.dart`, `lib/native/bird_card.dart`):**
  - Added iCloud-synced `Settings.verifierName` (editable in Settings → Data) and `Detection.reviewedBy` stamped by `DetectionStore.setReview`.
  - Added subtle inline verify / mark-wrong toggles (`Symbols.check_circle` / `Symbols.cancel`) on local `BirdCard` recordings.
- **Ecological exports, coordinate blurring & GUANO (`lib/store/ecological_export.dart`, `lib/native/walk_summary_sheet.dart`, `lib/native/native_plate.dart`):**
  - `EcologicalExportDialog` reachable directly from `WalkSummarySheet` (**Export CSV**) for both local walks and remote station days.
  - Supports **Darwin Core (`MachineObservation` / `HumanObservation`)**, **BTO BirdTrack / eBird checklist**, **iRecord**, and **GCSE Fieldwork hourly CSV**, plus **RIFF `'guan'` GUANO WAV chunk injection** (`appendGuanoChunk`).
  - Automatically blurs UK Schedule 1 birds & bats (`isSensitiveLocationSpecies`) to 2 km (default) or 10 km, with an explicit confidential full-resolution toggle for LERCs / licensed ecologists.

---

## Milestone 3 (Chat 3 — Phase 2B): Garden Almanac — Phenology, Dawn Chorus & Overnight Passage

**Goal:** Turn `StationArchive`'s local day folders into a calm seasonal natural-history almanac.

**Prompt to paste into Chat 3:**
> Read `docs/updates-roadmap.md` (Milestone 3) and `docs/decisions.md`. Implement Milestone 3 (Phase 2B) inside `/Users/ed/birdsongs-updates`:
> 1. Create `lib/native/station_almanac.dart` reading cached days in `StationArchive` (never blocking UI) to compute:
>    - **Overnight Passage ("Nocmig"):** avian flight calls between sunset and sunrise (`sunHours` / `sunFrom` in `station_feed.dart`), separated from bats (`!isBatSpecies`).
>    - **Migrant Phenology:** First-of-Year and Last-of-Year dates for seasonal migrants (Chiffchaff, Blackcap, Swallow, House Martin, Swift, Cuckoo, Willow Warbler, Redwing, Fieldfare) with year-on-year comparison.
>    - **Dawn Chorus Onset:** daily first avian song offset in minutes relative to local sunrise, plus peak chorus hour.
> 2. Build a calm vintage **Almanac** dialog (`StationAlmanacDialog`) reachable from the remote station menu / Quick Launch, matching `PaperSurface` and `IM Fell English` styling.
> 3. Add tests (`test/station_almanac_test.dart`) and run `flutter analyze` and `flutter test`.

---

## Milestone 4 (Chat 4 — Phase 2C): "Listen with Your Eyes", Ear-Training & 1-Hour Birdwatch Mode

**Goal:** Gentle learning loops for children, adult beginners, and RSPB/BTO 1-hour garden surveys.

**Prompt to paste into Chat 4:**
> Read `docs/updates-roadmap.md` (Milestone 4) and `docs/decisions.md`. Implement Milestone 4 (Phase 2C) inside `/Users/ed/birdsongs-updates`:
> 1. **Plain-English song cues & sound-alike pairs (`lib/native/song_cues.dart`):** concise rhythm/pitch cues on `BirdCard` (e.g. Great Tit, Song Thrush vs Blackbird, Chiffchaff vs Willow Warbler, Pipistrelle 45 vs 55 kHz) with one-tap side-by-side reference playback.
> 2. **"Who Sang This?" ear-training (`lib/native/ear_training_dialog.dart`):** pick a recorded local or cached station clip + spectrogram, present 3–4 vintage plates from species recorded in that walk/station, play the clip, and reveal the bird.
> 3. **1-Hour Birdwatch Timer Mode:** optional 60-minute timed listen mode in Listen here (paired with quick `Log sighting` max-simultaneous taps) that opens `WalkSummarySheet` at 60:00.
> 4. Add tests (`test/song_cues_test.dart`, `test/ear_training_test.dart`) and run `flutter analyze` and `flutter test`.
