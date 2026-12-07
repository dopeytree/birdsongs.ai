# The Flutter refactor: where things stand

Read this first in any new session. Then open only the doc the task needs
(`docs/README.md` says which). Updated 7 Dec 2026.

Branch: `codex` (built on `collage-drag` and `flutter-plate-default`).

## Refactor complete (web plate retired, 27 Nov)

The app's plate (collage, index, heading, buttons, walk map, bird card)
began as a web page (`assets/web/index.html`, from `dopeytree/birdsong`) in
a web view fed by a loopback HTTP server. Everything now runs natively in
Flutter (`lib/native/`), and the old web plate fallback (`PlateView`,
`LocalServer`, `webview_flutter`, `assets/web/`, `tool/sync_web.py`,
`tool/web_contract.json`, `Update web page.command`) has been removed.
`IM Fell English` lives in `assets/fonts/`.

## Current state of the app

- **4-view cycle & collage (`native_plate.dart`, `collage_view.dart`):**
  a single bottom-left preview button steps through *Recent ramblings* →
  *Map* (in Listen here) → *Latest & most heard* → *No pecking order*
  (uncapped even grid with deep full-res optical zoom). On the collage, a
  tap opens the bird card directly while a drag promotes a bird to the
  centre (resetting after 10 s idle). Optional paper name tickets on the
  centre bird or all birds.
- **Shell, controls & onboarding (`main.dart`, `paper_surface.dart`, `onboarding_screen.dart`, `settings_screen.dart`):**
  edge-to-edge layout, frosted `PaperSurface` popovers and menus, all-black
  Material Symbols icons with subtle ink hover states, glowing red record
  dot, startup/detection bird chime, heart species counter with pulse,
  song scribble (`scribble`, `wave`, or `off`) with latest bird ticket,
  first-run welcome flow (`OnboardingScreen`), responsive calendar with
  session delete (`day_picker.dart`), and icon-tabbed Settings (`✕` top
  right) with a quick-launch bar.
- **Filters, traits & BirdCards (`species_sort.dart`, `species_traits.dart`, `bird_tags.dart`, `bird_card.dart`, `geo_advisor.dart`):**
  dismissible 2-line per-view filter/sort/search bar (taxonomy, colour,
  artist, region, active time, wingspan, weight, IUCN/GBIF rarity, and
  on-device `GeoAdvisor` local likelihood/seasonality). BirdCards carry
  clickable Bird Tags, 2× disk-cached reference calls (`reference_audio.dart`),
  world seasonal range maps (`range_map_preview.dart`), nearby sightings &
  Birdingplaces.eu (`nearby_birds.dart`), and editable `ignoredSpecies`.
- **Storage, audio & iCloud sync (`detection_store.dart`, `icloud_sync.dart`, `map_pins.dart`):**
  AAC 128 kbps `.m4a` clips by default (`wav` optional), draggable custom
  map pins, remote station day archives (`stations/<id>/<day>/`), and
  automatic iCloud Drive sync on iOS and macOS (sessions, clips, tombstones,
  plate choices, pins, settings, stations).
- **HD Sonograph (`sonograph_screen.dart`):**
  full-screen live, replay, and remote-station sonograph (defaulting to 2
  clips per species on remote stations) with a 200 px bird art toggle.
- **Field Notes, lifetime list & manual sightings (`journal_store.dart`, `taxonomy_canonicalizer.dart`, `manual_sighting_dialog.dart`):**
  BirdNET Live lifetime-list adoption, bout `endAt`, detection checkpointing,
  local deletion, manual seen/heard sightings (`Log sighting`), Domestic Cat
  default ignore, mammal/amphibian/insect class filters, and hiding the
  Codex UI from the main plate.
- **Notifications & branding (`species_notifier.dart`, `splash.dart`):**
  new-species local notifications (`SpeciesNotifier`), 5 s collage grace,
  and splash logo/plate assets (`assets/app/logo.png`, `splash_plates.jpg`).
- **Codex gallery & Unraid backend (`codex_screen.dart`, `codex_curation.dart`, `server/codex/`):**
  zoomable 10,048-species museum Codex in the app with curation overrides,
  paired with a self-hosted Docker backend (`server/codex/README.md`) for
  tiered harvesting, `/review` UI, BioCLIP/heuristic visual QA, `int8`
  semantic search embeddings (including OpenAI-compatible `/v1/embeddings`
  with Matryoshka slicing), and versioned offline packs.
- **Splash site (`site/`):** Astro page live at https://birdsongs.ai/ via
  GitHub Pages (`site.yml`), with `privacy.astro` at `/privacy`.
- **TestFlight readiness (`docs/testflight.md`, `lib/config/release_flags.dart`, `lib/store/app_diagnostics.dart`):**
  compile-time `DEV_TOOLS` and `SHOW_GBIF_BIRD_DATA` flags (both `false` by
  default) gate curation UI, diagnostics export, and GBIF range/nearby map
  overlays; `AppDiagnostics` collects scrubbed in-memory logs for manual
  sharing; onboarding defaults UK users to `plus-v3-uk` and non-UK users to
  `bnl-v3-10k` while keeping `birdnet-v24` available for manual download.

## Next steps

**Ask Ed before starting each piece** (his rule).

1. **Codex app cutover:** wire the Flutter client to the unified Codex
   server endpoints (`/api/catalog`, `/api/species/{sci}/card`,
   `/api/search`, `/audio/{id}.m4a`, and `/pack/manifest.json` offline
   packs) — currently `codexServerUrl` is used for `/thumbs`, `/plates`,
   `/api/curation`, and opening `/review`.
2. **Branches & large files:** push `codex`, fast-forward/merge `main`,
   prune old merged branches, and split the largest files (`walk_map.dart`,
   `native_plate.dart`, `bird_card.dart`, `settings_screen.dart`,
   `codex_screen.dart`) before adding major features.
3. **Later:** on-device achievements and UK Children's Code age check / safe
   mode; Flutter web; Bewick woodcut sprites in the map style; ancient woods
   & monuments for Scotland and Wales; RSPB permission; per-request timeout
   on slow stations; ultrasonic bat capture (≥ 192 kHz mic).
4. **Parked:** BirdNET-Go companion server (`birdnet.db` reader) — the
   station's own API is fast enough (`data-sources.md`).
