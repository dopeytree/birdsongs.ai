# Where things are

Updated 7 Dec 2026. Line counts are approximate: read large files in ranges
rather than whole.

## The plate & Codex: `lib/native/`

| File | Lines | Holds |
|---|---|---|
| `walk_map.dart` | 3,550 | The map: vector tiles, layers modal, marks, custom draggable pins, labels, taps, search, full screen, painters |
| `native_plate.dart` | 2,840 | The plate: heading, collage, index, 4-view cycle, filter/sort bar, buttons, share/save, full-screen map route |
| `sonograph_screen.dart` | 2,430 | HD live, replay & remote-station sonograph (2/species default), 200 px bird art toggle |
| `bird_card.dart` | 1,860 | Bird card: traits, clickable Bird Tags, reference audio, seasonal range map, nearby sightings, trend bars, clips |
| `codex_screen.dart` | 1,360 | 10,048-species zoomable museum Codex & Field Notes canvas, multi-select filters, plate/data curation |
| `station_feed.dart` | 990 | Remote stations (BirdNET-Go, BirdWeather): fetching, periods, day/night |
| `collage_view.dart`, `collage_layout.dart` | 1,110 | Collage packing, virtual-focus drag to centre, deep optical zoom, drawing |
| `landmarks.dart` | 955 | Lookups (Historic England, Natural England, NatureScot, NRW, Wikipedia), `Landmarks`, "Passed on the way", reserves from tiles |
| `plate_library.dart` | 930 | Bird plates from Fugleramme, Codex server, and Wikimedia Commons, scored & cut out |
| `species_sort.dart` | 860 | Biological/taxonomic/colour/artist/likelihood sorting & 2-line dismissible filter/search bar |
| `day_picker.dart` | 740 | Responsive calendar dialog with species counts and session delete |
| `index_view.dart` | 530 | Index of species columns, folding, calendar & sort controls |
| `song_scribble.dart` | 490 | Live sound pencil scribble and lighter black waveform visualisers |
| `manual_sighting_dialog.dart` | 380 | Manual seen / heard / both bird sighting logger (`Log sighting`) |
| `place_search.dart` | 425 | Nature-first Photon map search |
| `station_archive.dart` | 420 | Past station days kept on disk as session folders |
| `reference_audio.dart` | 415 | Reference bird calls (Xeno-canto / Commons), disk-cached and Apple-playable |
| `species_traits.dart` | 395 | Species traits (family, size, wingspan, mass, habitat, region, rarity) |
| `passed_view.dart` | 350 | "Passed on the way" list and links |
| `map_style.dart` | 340 | Vector tile styles (paper, woods, water) and sprites |
| `bird_tags.dart` | 330 | Clickable trait/habitat/region Bird Tags |
| `range_map_preview.dart`, `nearby_birds.dart` | 595 | World seasonal range maps; nearby sightings & Birdingplaces.eu |
| `mvt.dart`, `contours.dart`, `cutout.dart` | 735 | Vector tile decoder; terrarium elevation contours; paper background cut-out |
| `walk_names.dart`, `antiquities.dart`, `codex_catalog.dart`, `bird_records.dart` | 520 | Reserve/OS wood walk naming; standing stones & Stonehenge/Calanais; Codex label/count merge; GBIF density |
| `wildlife.dart`, `engravings.dart` | 525 | Map wildlife engravings (switched off: `wildlifePicturesOn = false`) |

## The rest of `lib/`

- `config/release_flags.dart`: compile-time `kDevTools` (`DEV_TOOLS`) and `kShowGbifBirdData` (`SHOW_GBIF_BIRD_DATA`) feature flags for TestFlight/release gating.
- `settings.dart` (890): all settings (`fromJson` / `toJson`, iCloud `toSyncJson` / `mergeFromSyncJson`), `plateModes` (the 3 plate views + map), `Station`.
- `ui/settings_screen.dart` (1,340): icon-tabbed Settings screen and quick-launch bar.
- `ui/onboarding_screen.dart` (740): first-launch welcome and setup screens.
- `ui/home_shell.dart`, `ui/splash.dart`, `ui/paper_surface.dart`, `ui/plate_buttons.dart`, `ui/bird_chime.dart`, `ui/settings_button.dart`, `ui/station_editor.dart`, `ui/station_history.dart`, `ui/format.dart`: app shell, model update strip, cardinal splash, frosted paper surfaces, popover menus, buttons, station dialogs, formatting.
- `engine/`: listening (`listen_engine.dart`, `classifier.dart`, `resampler.dart`, `ring_buffer.dart`, `labels.dart`, `taxonomy_canonicalizer.dart`), model catalogue & daily update checks (`model_catalog.dart`, `model_manager.dart`, `model_updates.dart`), new-species local notifications (`species_notifier.dart`), on-device location likelihood (`geo_advisor.dart`), live sound trace (`scribble_trace.dart`), `place_names.dart` (Nominatim), `weather.dart`.
- `store/`: `detection_store.dart` (1,010; sessions, detections, tracks), `journal_store.dart` (550; lifetime Field Notes species list, iCloud-synced), `codex_curation.dart` (625; plate/trait overrides & server sync), `icloud_sync.dart` (525; iCloud Drive sync), `map_pins.dart` (205; custom map pins), `app_diagnostics.dart` (in-memory anonymised diagnostic ring buffer & report builder), `media.dart` (WAV, spectrogram BMP).
- `lab/plate_lab.dart`: standalone blend/cut-out test target (`Run plate lab.command`).
- `main.dart`, `app_state.dart`: palette (`paper`, `paperDeep`, `ink`, `sepia`, `madder`, `rule`), fonts (`serif`, `caps`), theme, shared startup state.

## Elsewhere

- `packages/plate_share/`: iOS/macOS Swift plugin (`PlateSharePlugin.swift`) for PNG share/save to Photos, plain-text sharing, AVFoundation AAC 128 kbps `.m4a` encoding, and iCloud Drive container access.
- `server/codex/`: self-hosted Docker/Unraid Codex stack (`harvester.py`, `server.py`, `review.html`, `db.py`, `qa_plates.py`, `embeddings.py`, `pack.py`, `test_codex.py`; see `server/codex/README.md`).
- `assets/fonts/`: `IM Fell English` and `IM Fell English SC` (`OFL.txt`). `assets/app/`: `cardinal.png`, `cardinal.webp`, `logo.png`, `splash_plates.jpg`, `startup_bird.mp3` (logo generator: `tool/make_logo.py`). `assets/places/os_woods.tsv.gz`: OS woods and heaths (`tool/os_woods.py`).
- `test/`: Dart test suite (one file per area, plain-sentence names).
- `site/`: Astro splash page (`site/src/pages/index.astro`) and privacy policy (`site/src/pages/privacy.astro`), published to https://birdsongs.ai via `.github/workflows/site.yml`.
- Scripts: `Build on Mac.command`, `Run on iPhone.command`, `Run on iPhone Simulator.command`, `Run plate lab.command`, `Preview splash page.command`, `Publish to GitHub.command`.
