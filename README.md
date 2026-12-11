# birdsongs.ai (test build)

[![Birdsongs.ai, coming soon: the splash page, with a Northern Cardinal notification arriving](docs/media/coming-soon.gif)](docs/media/Coming_soon_compressed.mp4?raw=true)

Birdsong for iPhone, iPad, Mac and Android: a living vintage natural-history
plate of 18th- and 19th-century bird illustrations, drawn natively in Flutter
and fed in one of two ways:

- **Listen here:** listens through the device microphone, runs BirdNET (and
  Perch) on-device via ONNX Runtime / Core ML, records audio clips and
  spectrograms, traces your walk on a paper vector map, and syncs across
  Apple devices via iCloud Drive.
- **Remote stations:** connects directly to your home BirdNET-Go station or
  any public BirdWeather station, with day/week/month/all-time views,
  day/night splits, and automatic local day archives.

This is a **test build**: it can download every model below so they can be
compared side by side, including ones that can't ship in a paid app.

## Set up on a Mac

You need Xcode and Flutter. The iPhone and iPad app needs iOS 18 or later
(iOS 18, 26 and 27).

```sh
brew install --cask flutter      # if `flutter` isn't installed yet
cd ~/birdsongs.ai
./tool/bootstrap.sh              # makes the iOS/macOS/Android projects, once
```

### Run it on the Mac

Double-click `Build on Mac.command` in Finder (writes `build-log.txt`), or:

```sh
flutter run -d macos
```

### Run it on your iPhone

1. Plug the iPhone in, unlock it, and trust the Mac.
2. On the iPhone: Settings > Privacy & Security > Developer Mode > on (it restarts).
3. `open ios/Runner.xcworkspace`, select **Runner** > **Signing & Capabilities**,
   tick *Automatically manage signing* and choose your Apple ID as the Team
   (Xcode > Settings > Accounts to add it). A free Apple ID works; its builds
   expire after 7 days, so just run again.
4. Back in Terminal: `flutter devices`, then
   `flutter run --release -d <the iPhone's id>`.
   Use `--release` (or `--profile`): debug builds run Dart far slower.
5. First launch on the phone: Settings > General > VPN & Device Management >
   trust your developer certificate, if iOS asks.

### Tests

```sh
flutter test
python3 -m unittest discover -s server/codex -p "test_*.py"
```

## Using it

1. **Welcome setup:** first launch walks you through choosing *Listen here*
   or *Remote station*, downloading a model, enabling Core ML, and allowing
   microphone access (*Settings > Data > Show the welcome screens again*
   repeats it without erasing sessions).
2. **The plate & 4-view cycle:** top right holds the glowing record dot (or
   station switcher `±`), the two-part *Listen here | Station* switch, and
   the menu (**Settings**, quick-launch actions, and the **Codex**). Bottom
   left steps through the four views: *Recent ramblings* → *Map* (in Listen
   here) → *Latest & most heard* → *No pecking order* (uncapped grid with
   deep full-res zoom). Bottom centre draws the live song scribble (or
   simple waveform, tapping opens the HD **Sonograph**) and latest bird
   ticket; bottom right shares or saves the plate to Photos.
3. **Collage, filters, Field Notes & BirdCards:** tap a bird to open its
   card (traits, clickable Bird Tags, 2× cached reference calls, seasonal
   range map, nearby sightings, and your recorded clips); drag on the collage
   to bring a bird to the centre (resets after 10 s). Log manual seen/heard
   sightings via *Log sighting*, view your lifetime species gallery in
   **Field Notes**, or open the centred filter/sort panel from *Index of
   Species* (or *No pecking order*) to sort by **Calls**, **Visits**,
   **Latest**, taxonomy, colour, artist, region, active time, wingspan,
   weight, rarity, or local `GeoAdvisor` likelihood and filter by UK BoCC5
   conservation status or species types present in the current session.
4. **The map:** paper-styled vector tiles from OpenFreeMap, terrarium
   contours, ❤️ marks where birds were heard, custom draggable pins,
   nature-first Photon search, and optional heritage/nature layers (Historic
   England, Natural England, NatureScot, NRW, Ancient Woodland, Wikipedia,
   GBIF) feeding *Passed on the way*.
5. **Codex:** a zoomable 10,048-species museum gallery with multi-select
   biological filters, plate/data curation, and optional sync with the
   self-hosted Unraid harvester/review stack in `server/codex/`.
6. **TestFlight & privacy:** see [`docs/testflight.md`](docs/testflight.md)
   for compile-time `--dart-define` flags (`DEV_TOOLS`, `SHOW_GBIF_BIRD_DATA`),
   anonymised diagnostics, and [`https://birdsongs.ai/privacy`](https://birdsongs.ai/privacy).

Music, podcasts and other apps keep playing while it listens. Settings >
*Listening* > *Microphone* picks the phone's own (default: full range, and
Bluetooth headphones stay in stereo music quality) or a wired/Bluetooth
headset. On iPhone the app continues listening and logging the walk's GPS
trail with the screen locked.

## Visits & ecological counting

Raw detection counts are easily skewed by one loud territorial bird singing beside a microphone, by nocturnal bats emitting 10–15+ echolocation pulses per second across sub-second ultrasonic windows (e.g. `BattyBirdNET` alongside `BSG-BAT`), or by four garden microphones hearing the same phrase at once. Alongside raw **Calls**, Birdsongs.ai calculates ecological activity metrics across both local sessions and remote stations (`lib/native/station_filter.dart`):

### How Visits works

- **5-minute bout clustering (`countBouts`):** Timestamps for each species are sorted chronologically and grouped into distinct **Visits** separated by a **5-minute quiet gap** (`>= 5 min` since the previous detection). A blackbird singing for three minutes, or a Common Pipistrelle foraging continuously over a hedge for two minutes (even if triggering 100+ raw hits), each collapse into **1 Visit**; returning ten minutes later counts as a **2nd Visit**.
- **Same rule for birds and bats:** Both birds and bats use the 5-minute Visit gap for plate sorting and `BirdCard` summaries so daytime birds and nocturnal bats stay directly comparable on the same canvas (rather than using BCT's 1-second *bat pass* gap, which stays available as a separate helper for bat-pass reporting).
- **Where you see it:** Sorting *Index of Species* by **Visits** switches the index numbers from raw calls to visit counts. Opening any `BirdCard` displays **Heard** (deduplicated calls), **Active minutes**, **Hours heard** (e.g. `6 of 24 h`), and **Visits** together whenever more than one visit occurs (`1 < visits < calls`).

### Active minutes & multi-mic deduplication

- **Cross-source & multi-model deduplication (`StationFilterConfig`):** On multi-mic BirdNET-Go stations, detections of the same species arriving within **12 seconds** on different audio sources (`sourceId`) — or within **3 seconds** across dual models (e.g. dual bat classifiers) — are merged into a single event, keeping the highest-confidence recording clip.
- **Active minutes (Presence-per-Minute):** Distinct clock minutes (`HH:MM`) in which a species was detected. By default, remote stations size the collage using **Active minutes** (with bats additionally balanced below the top bird) so a bursty bat or multi-mic echo does not shrink every garden bird on the plate.

### Ecological & survey-science backing

- **Passive Acoustic Monitoring (PAM) best practice:** Bioacoustics and camera-trap literature widely treats raw classifier triggers as biased by distance to the sensor, species vocal rate, and overlapping detection windows. Binning into **1-minute presence intervals** (Activity/Presence-per-Minute) and applying **temporal independence gaps** (bouts / independent events, commonly 5–30 minutes in wildlife monitoring) are standard ways to extract a robust **activity index** from continuous acoustic logs.
- **Citizen-science survey parallels:**
  - **RSPB Big Garden Birdwatch & BTO Garden BirdWatch:** Count peak simultaneous individuals rather than repeat visits, preventing one regular robin or starling from registering as dozens of birds.
  - **BTO BirdTrack & eBird:** Normalise by survey effort and presence across discrete visits rather than tallying every note sung.
  - **Bat Conservation Trust (BCT / NBMP):** Explicitly defines acoustic detections as an *activity index* rather than an individual headcount. Where BCT separates consecutive *bat passes* by `>= 1 s` for ultrasonic transect indices, Birdsongs.ai uses a **5-minute Visit gap** on the plate so a single foraging bat doesn't still show tens or hundreds of "visits" next to garden birds.
- **Honest limitation:** Acoustic **Visits** measures *independent bouts of vocal/foraging activity* at a sensor, **not** the number of distinct physical individuals (audio alone cannot tell one robin returning five times from five different robins without array localisation).

For the full research notes and comparison across survey protocols, BirdNET, Merlin, Haikubox, BirdWeather, and BirdNET-Go, see [`docs/remote-station-filtering.md`](docs/remote-station-filtering.md).

## Models

Downloaded by the app at runtime into its own folder; none are committed.
Daily update checks (`lib/engine/model_updates.dart`) offer newer Hugging
Face builds in a slim paper strip along the top of the screen, verified by
SHA-256.

| Model | Size | Licence | In a paid release? |
| --- | --- | --- | --- |
| BirdNET+ V3.0 Global 10K FP16 (BirdNET Live build) | 67 MB | Apache-2.0 | Yes |
| BirdNET+ V3.0 British Isles FP32 | 121 MB | Apache-2.0 | Yes |
| BirdNET+ V3.0 Global FP32 | 361 MB | Apache-2.0 | Yes |
| BirdNET V3.0 preview 3.1 British Isles FP16 | 70 MB | CC BY-SA 4.0 | Yes, superseded |
| Google Perch v2 British Isles FP32 | 68 MB | Apache-2.0 | Yes |
| Google Perch v2 Global FP32 | 413 MB | Apache-2.0 | Yes |
| BirdNET v2.4 FP32 | 54 MB | CC BY-NC-SA 4.0 | **No: testing only** |
| BirdNET+ Geomodel V3.0.4 (location filter) | 8 MB | Apache-2.0 | Yes |

Sources: the BirdNET+ V3.0 10K model and geomodel come from
[BirdNET Live](https://github.com/birdnet-team/birdnet-live-app) (pinned
commit); the rest from the Hugging Face repositories BirdNET-Go's model
gallery uses (`tphakala/BirdNET-Plus-V3.0`, `tphakala/BirdNET-v3.0-Models`,
`tphakala/Perch-v2-Models`, `tphakala/BirdNET-v2.4`). Confirm each licence
with its authors before a release; "Powered by BirdNET" credit is required
for BirdNET models.

## Where detections are kept

One folder per listening session, in the app's private storage
(`sessions/`), mirrored to iCloud Drive on iOS and macOS when enabled:

```
sessions/2026-11-18T221904Z_a91e4c/
  session.json        uuid, start and end (UTC), place, walk area, settings,
                      models, weather, stop reason, summary; schemaVersion 1
  detections.jsonl    one detection per line: timestamp, scientificName,
                      commonName, confidence, model, top-5 scores, clip,
                      latitude and longitude (where it was heard)
  track.jsonl         the walk's trail, one fix per line: timestamp,
                      latitude, longitude, accuracy (metres)
  audio/<id>.m4a      the clip around each detection (AAC 128 kbps default, or .wav)
  spectrograms/<id>.bmp
```

## Testing on the iPhone

`Run on iPhone.command` installs over the app already on the phone and keeps
its sessions, recordings and models. `Run on iPhone as a copy.command`
installs a separate copy (`birdsongs.ai HH:MM`) with its own empty data.

## How it fits together

```
lib/
  main.dart, app_state.dart     palette, typography, theme, shared startup state
  settings.dart                 all settings (JSON + iCloud sync merge), views, stations
  engine/                       mic capture, resampler, ONNX classifiers, models,
                                daily model updates, GeoAdvisor, live scribble trace
  native/                       NativePlate, collage, index, BirdCard, WalkMap,
                                landmarks, remote StationFeed & archive, species
                                traits/tags/sorting, reference audio, range maps,
                                nearby sightings, 10K CodexScreen
  store/                        sessions & clips, iCloud sync, custom map pins,
                                Codex curation ledger, WAV/spectrogram encoding
  ui/                           HomeShell, OnboardingScreen, SettingsScreen,
                                PaperSurface, menus, splash, bird chime
packages/plate_share/           iOS/macOS Swift plugin: share/Photos, AAC, iCloud
server/codex/                   self-hosted Docker harvester, /review UI, BioCLIP QA,
                                int8 semantic search & offline release pack builder
site/                           Astro splash site (https://birdsongs.ai)
assets/fonts/                   IM Fell English & SC typefaces (SIL OFL)
assets/places/os_woods.tsv.gz   OS Open Names woods & heaths
tool/bootstrap.sh               one-time platform set-up
tool/patch_platforms.py         plist, entitlements, iCloud containers, deployment targets
```

See `docs/README.md` and `docs/flutter-refactor.md` for full architecture notes.

## Licence

Copyright © 2026 Ed Stone. **All rights reserved.** Personal use only; see
`LICENSE`.

- You may read, download and run Birdsongs.ai, and change it, for your own
  **personal, noncommercial** use.
- **No sharing:** you may not copy, publish or share it, or a changed
  version, except by linking here.
- **No commercial use:** you may not sell it or anything made from it, or
  use it in or for anything that is sold or earns money (apps, services,
  advertising, paid products).
- **No use by organisations:** companies, charities, schools, universities,
  public and government bodies included, however funded.
- Anything else needs Ed Stone's written permission:
  [ed-stone.co.uk](https://www.ed-stone.co.uk).

This covers Ed Stone's own code, words and artwork. The work of others below
keeps its own licence. Versions published before 23 November 2026 were under
the MIT licence.

## Credits and licences

| Credit | Used for | Licence |
| --- | --- | --- |
| [BirdNET](https://birdnet.cornell.edu): K. Lisa Yang Center for Conservation Bioacoustics, Cornell Lab of Ornithology, and Chemnitz University of Technology. Powered by BirdNET | Bird detection | Per model: Apache-2.0, CC BY-SA 4.0, or CC BY-NC-SA 4.0 (see Models above) |
| Google Perch v2 | Bird detection | Apache-2.0 |
| BirdNET-Go's model gallery (tphakala, Hugging Face) | Where the model files are hosted | As each model |
| [Fugleramme](https://github.com/arnegiacomo/fugleramme) by Arne Giacomo, after Gould, the von Wright brothers, Audubon and others | Bird cut-outs | CC BY-SA 4.0 |
| *Nederlandsche Vogelen* (Nozeman & Sepp, Amsterdam, 1770–1829), digitised by the Koninklijke Bibliotheek | Plates | Public domain |
| Public-domain works on Wikimedia Commons | Further plates & calls | Public domain / CC (see each file's page) |
| Xeno-canto contributors | Reference bird calls | Per-recording CC licences |
| AVONET (Tobias et al.) & Wikidata | Morphological traits & taxonomy | CC BY 4.0 / CC0 |
| Thomas Bewick, from the Wellcome Collection's scans (switched off for now) | Engravings | Public Domain Mark |
| Wikipedia | Bird and place descriptions | CC BY-SA |
| MET Norway Locationforecast | Weather | CC BY 4.0 |
| OpenFreeMap, OpenMapTiles, © OpenStreetMap contributors | The map | ODbL (data); OpenMapTiles schema CC BY 4.0 |
| Mapzen Terrain Tiles (AWS Open Data) | Contours | Open data; attribution to its sources |
| Historic England, Natural England, NatureScot, Natural Resources Wales | Heritage and nature sites | Open Government Licence v3 |
| Ordnance Survey OS Open Names: contains OS data © Crown copyright and database right 2026 | Woods and heaths | Open Government Licence v3 |
| Nominatim and Photon (komoot), from OpenStreetMap data | Place names and map search | ODbL |
| GBIF, iNaturalist, eBird & Birdingplaces.eu | Bird record density, range previews & nearby sightings | Attribution; check per-dataset NC terms |
| IM Fell English by Igino Marini | Typeface | SIL Open Font Licence 1.1 (`assets/fonts/OFL.txt`) |
| Material Symbols (Google) & [Lucide](https://lucide.dev) | App and website icons | Apache-2.0 / ISC |
| Flutter | The app's framework | BSD-3-Clause |
| Astro | Builds the website | MIT |
