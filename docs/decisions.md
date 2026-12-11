# Ed's decisions

What Ed approved and rejected, so it isn't tried twice. Newest first. Add
to this whenever he gives a verdict; use his words where you have them.

## The standing rule

Vintage natural history: paper, sepia ink, serif (IM Fell English),
engraved plates. "Vintage illustrations, not modern cartoon." Show an idea
or a small test before building it.

## 7 Dec 2026

- **`updates` branch (`birdsongs-updates`) — Visits, Filters, Navigation & Vintage UI Refinements:**
  - **Visits unification & sort-driven collage:** 5-minute bout clustering (`countBouts`) across both birds and bats (`station_archive.dart`, `bird_card.dart`, `native_plate.dart`); default `Count = Visits`, sorted by `Latest (Desc)` locally and `Visits (Desc)` on remote stations. Collage sizes and the centre hero follow the active filter & sort (so e.g. bats don't dominate via raw ultrasonic call bursts, and reversing sort flips the collage); `Index of Species` dynamically renders metric labels (`wingspan`, `weight`, `recent`, `active`, `rare`).
  - **Remote `All` Visits, period stepping & standalone `DateRangeDialog` (`station_archive.dart`, `station_feed.dart`, `date_range_dialog.dart`):**
    - `StationArchive.callsInRangePartial` & `allSavedCalls` plus `mergeArchivedVisits` attach archived `visits`, `activeMinutes`, and bat species onto remote summaries for `All`, `Month`, and `Custom` even while background backfill is still running (and compute 100% locally once every day is cached).
    - `<` and `>` step arrows move by the active unit: days in `Today`/single-day view, 7-day windows in `Week`, calendar months in `Month`, and custom-span length in `Custom`.
    - Standalone reusable `DateRangeDialog` (`lib/native/date_range_dialog.dart`) kept decoupled from `StationFeed` for future Local / ecological survey reuse.
  - **Unified `Filters` modal & `Index of Species` chrome (`species_sort.dart`, `index_view.dart`, `bird_tags.dart`):**
    - Main view and *No pecking order* share a single centred frosted modal titled **Filters**, opened via `Symbols.filter_list` when enlarged.
    - Top header row puts **Filters**, the compact `Visits | Calls` pill styled identically to `SourcePill` (solid `ink` active half on a hairline `ink` capsule over `paper`), `Symbols.refresh` reset, and `✕` close on one line; section descriptions (`pick one`, `tap to toggle`, etc.) align flush right.
    - Custom 16 monochrome species PNG silhouettes (`assets/icons/species/*.png`, `BirdTagIcon`); BoCC5 labelled `Endangered` / `At risk`.
    - **Menu Quick Launch (3×3) & Settings collapsed:** `Home / Best walk / Calendar`, `Sonograph / Finds / Recent & heard`, `Summary / Field Notes / Map` (`_tab = null` on open until an icon is tapped). Removed manual sighting (`Log sighting`) to prevent faked bird detections.
    - BoCC5 `Endangered` uses `Symbols.pulse_alert`, `At risk` uses `Symbols.exclamation`, and `Wingspan` uses `Symbols.arrow_range`.
    - Filters modal puts `Labels` beside `Visits | Calls` at top and moves `Symbols.refresh` reset to bottom-right; *Index of Species* keeps `Symbols.lens_blur` for quick filter cycling (removed `Symbols.motion_mode`).
    - **Summary (`WalkSummarySheet`) & Weather backfill:** Omits the top `SUMMARY` title and hides `BIRDSONGS.AI` unless exporting a screenshot. Both walk/station summaries and Field Notes Summary use a unified header with `_SummaryMiniMap` far left; walk/station summaries show full location headline + date/time + coordinates/distance, place the normal-weight `ink` mic/remote icon + number/name bottom-right of the header, place weather beside the rarest-bird image in `_SnapshotRow` matching the metric font stack (`19 pt` serif temp + `10.5 pt` small-caps condition), make the `Species / Visits / Calls` metrics strip open **Finds** directly (removing separate `Finds` & `Map` buttons), use `Nx Red-list` / `Nx Amber-list` counts, and replace `Done` and text labels (`Export CSV`, `Share`) with icon-only footer buttons beside longer `< ——— [calendar] ——— >` navigation rules. Tapping species cards, `Map`, or `Calendar` from Summary keeps the Summary underneath so `✕` always steps back one stage (`Map → BirdCard → Summary → Plate`, and `Calendar cancel → Summary`). Field Notes Summary places `"Hooray – N [red heart] species discovered so far!"`, date, and latest discovery location beside the mini-map. Also adds `Sessions` to `_SnapshotRow`, uses `135°` hatched `ink` stripes, omits rare-bird lists on Field Notes Summary, and keeps `FIELD NOTES ❤️ N` visible even when filters are applied.
    - **Screenshots (`screenshotPixelRatio` in `paper_surface.dart`):** All Share/Save image exports (plates, Finds, Field Notes, Codex, Summaries, Map, Sonograph) capture at `2×` device resolution capped at a `3840 px` (4K) longest edge, keeping native resolution on 4K+ displays; **Finds** shows a centred `Finds` heading and top-left `BIRDSONGS.AI` branding in screenshots.
    - **Weather backfill (`weather.dart`, `detection_store.dart`):** falls back to Open-Meteo historical hourly API/archive for past walks or sessions where GPS/network missed initial MET Norway forecast (`backfillWeather` runs after plate load and on opening Summary).
    - **Monochrome `ink` icons & `heartRed` hearts (`main.dart`):** non-recording, non-destructive icons (including `Endangered`, `At risk`, `Likely today` [`Symbols.visibility`], labels, reset, and map controls) use `ink` black, while all `Symbols.favorite` heart icons (plate header, Field Notes title/badge, Summaries, Mini-map, full-screen Map bird pins, and Menu) use `heartRed` (`0xFFC82820`, matching `RecordButton`).
    - **Source icons, compact Home heading & Summary back-navigation (`native_plate.dart`, `walk_summary_sheet.dart`, `day_picker.dart`, `sonograph_screen.dart`, `bird_card.dart`, `settings_button.dart`):** Local session numbers and remote station names lead with `Symbols.mic` / `Symbols.sensors` icons instead of `#`. Home heading shows `[icon] number/name · date` (no time/duration or coordinates), species count, and weather, and tapping anywhere on the heading opens Summary; closing Map or Finds opened from Summary returns directly to that Summary. Desktop `BirdCard` renders fullscreen cleanly clear of `✕`, and the desktop Menu drawer matches modern mobile width (`393 px`).
    - **Menu Quick Launch & Tools (`settings_screen.dart`, `native_plate.dart`, `bird_watch_screen.dart`):** Quick Launch buttons share uniform `62 px` height with inline badges (Field Notes puts `heartRed` heart + count side by side), displays an open frameless large plate cutout (`240 × 164`) + common name for the **Latest heard** bird above the grid (with a Display setting to choose `Blend`, `Local only`, or `Remote only`), adds **Weather** (condition, wind, humidity, cloud cover, pressure, Open-Meteo/MET refresh) and **1hr Watch** (`BirdWatchScreen` full-screen meditative sit-spot survey that stops recording *before* playing a gentle synthesised `BirdChime.playCuckoo()` wake-up call, marks `Session.isBirdWatch` with a Calendar `All | 1hr Watch` filter pill + session icon, and notes anonymised research use) beside `Codex` in Row 4, and places **Summary · Filters · Labels** quick-toggles inside a slim hairline pill top-left in the Menu `AppBar` beside `birdsongs.ai`.
    - **Human voice privacy & playback guard (`silero_vad.dart`, `listen_engine.dart`, `bird_card.dart`, `sonograph_screen.dart`):** Runs BirdNET-Go's dedicated **Silero VAD v5** ONNX voice-activity detector (`silero_vad_v5.onnx`, MIT, ~2.2 MB, auto-downloaded via `ModelManager` under CPU ONNX Runtime with `Resampler` 48→16 kHz and `hasSpeechRun` multi-frame gate + label fallback) when **Human voice privacy** is on (default), skipping WAV/M4A & spectrogram saving whenever speech is heard while still keeping bird detections; live VAD probability, latency, and blocked-clip count render in **Listening** and **Models** settings for testing, and bird call playback on `BirdCard` and `SonographScreen` is blocked until active recording ends.
    - **Starred Favourites & `BirdCard` layout (`bird_card.dart`, `bird_tags.dart`, `species_sort.dart`, `settings.dart`):** Adds persistent & iCloud-synced `Symbols.star` + reference-call play/stop buttons flush right on the species common-name line in `BirdCard` and a **Favourites** filter across all views; renames `'Latest recordings'` → `'Latest'`, removes duplicate `'Last heard'`, places `Family`, `Native range`, `Wingspan`, `Weight`, and clickable `Conservation status` (`Symbols.pulse_alert`) at the top in a uniform 2-column facts grid (`Today (GPS)` using `Symbols.visibility`), uses `Symbols.priority_high` for `At risk`, defaults the Visits filter preset to `Visits · Visits`, switches reference-call `Play`/`Stop` controls to icons, and makes card sections collapsible (`Reference calls` & `Other plates` collapsed by default).
    - **Home, Index of Species & Field Notes (`codex_screen.dart`, `native_plate.dart`, `settings_screen.dart`):** Home loads the last recorded session (or today's remote station feed); bottom-left keeps **Sonograph** (`Symbols.graphic_eq`); closing full-screen **Map** returns to the active session/date rather than resetting to Home; Field Notes defaults to labels ON + fit-to-screen zoom (`initialFitAll`), puts `Filters` far left beside `Symbols.lens_blur` preset cycling and conditional reset, places red heart + count to the right of `FIELD NOTES`, keeps `Symbols.fit_screen` top-right beside `✕`, adds centred `PlateNote` notifications (both *Index of Species* and *Field Notes* announce `'Filters reset'` when `Symbols.lens_blur` wraps back to default or Reset is tapped), and adds bottom-right screenshot `Symbols.ios_share` with top-left `BIRDSONGS.AI` branding.
    - **Main & Map navigation:** main bottom-left view-cycle icon replaced with **Sonograph** (`Symbols.graphic_eq`); full-screen **Map** moves its zoom/layers/pin controls to bottom-left and hides its old bottom-left return button (top-right `✕` returns to main view).
    - *Index of Species* defaults to number-only count to the left of filter (`indexCountMarker = 10`, style #11) with a Display setting dropdown to switch markers (`·`, `◇`, `◆`, `◈`, `◊`, `✦`, `~`, `-`, `|`, `:`); calendar icon removed from the index line.
  - **Bird Card, Sonograph strip, Notifications & `PageCloseButton` (`bird_card.dart`, `bird_tags.dart`, `station_filter.dart`, `detection_store.dart`, `song_scribble.dart`, `plate_buttons.dart`, `native_plate.dart`):**
    - `BirdCard` sonographs render as transparent sepia ink faded directly into the card `paper` background (no separate coloured box); tapping `Heard by me` opens Field Notes; Ignore (`Symbols.block`) sits top-left beside a new madder `Symbols.delete` icon (`deleteSpeciesFromSession`) that deletes all detections of that species from **this session only**. Tag chips order: species group 1st, then `Nocturnal`, `Likely today`, `Heard by me`, `Endangered` / `At risk`.
    - Fixed `Long-eared Owl` (`Asio otus`, `Strigidae`) being misclassified as a bat by checking avian GBIF family/order before `isBatSpecies` and removing bare `long-eared` / `whiskered` substrings from `_batCommonRe`.
    - Bottom `SongScribble` keeps the bird label centred on the sonograph strip without a bordered box (Sonograph trigger moved to bottom-left).
    - Reusable `PageCloseButton` (`lib/ui/plate_buttons.dart`) hides Menu, Heart counter, and Source controls and shows only top-right `✕` on *No pecking order*, *Latest & most heard*, and full-screen *Map*, returning directly to the active mode's main view.
    - Notifications (`PlateNote`) appear centred on screen over a soft sepia backdrop fade (`Color(0x3D2A241C)`), with a `'Filters reset'` notification on reset.
  - **Explicit pushback / dropped ideas (do not retry):**
    - Removed `+` manual sighting button from *Index of Species* (first beside heading, then below list — Ed noted it took too much space; remains in Menu).
    - Removed `Likely` and `Heard by me` from plate **Filters** (those belong on `BirdCard`).
    - Removed floating tag context badges (`Endangered`, `Bats`, `Owls`, `Nocturnal` / `"All <Tag> ->"`) from the plate.
    - Replaced the madder-red `Visits | Calls` pill with the `ink` `SourcePill`-matching capsule in the **Filters** header.
    - Removed the bordered box around the bottom latest-bird label.

- **Sonograph, Field Notes & manual sightings (`998ba7c`, `316a78e`, `4811764`, `f9189f3`):**
  - **Hide full Codex UI from main plate:** keep the 10K Codex out of the main
    menu/plate for now and expose **Field Notes** (`JournalStore` lifetime
    species list with BirdNET Live adoption, bout `endAt`, and checkpointing).
  - **HD Sonograph (`sonograph_screen.dart`):** live, replay, and remote
    station sonograph defaulting to 2 clips per species on remote stations,
    plus a 200 px bird art toggle.
  - **Manual sightings, local delete & class filters:** `Log sighting` modal
    (seen / heard / both), local detection deletion, Domestic Cat ignored by
    default, and mammal/amphibian/insect class toggles.
- **TestFlight readiness & compile-time gating (`docs/testflight.md`):**
  - **Feature flags (`lib/config/release_flags.dart`):** `DEV_TOOLS` (`kDevTools`)
    and `SHOW_GBIF_BIRD_DATA` (`kShowGbifBirdData`) both default to `false` so
    TestFlight builds hide `BirdCard` curation pills/reference audio thumbs,
    Field Notes diagnostics/JSON export, and GBIF range/nearby overlays (including
    `RangeMapPreview`), while keeping Stations, UK landmarks/*Passed on the way*,
    and manual `birdnet-v24` download intact.
  - **Onboarding starter default:** UK users (locale `GB` or saved UK coords)
    default to `plus-v3-uk`; non-UK users default to `bnl-v3-10k`.
  - **Privacy & anonymised diagnostics:** privacy policy at
    `https://birdsongs.ai/privacy` (`site/src/pages/privacy.astro`) and
    in-memory `AppDiagnostics` ring buffer with user-initiated sharing.

## 3 Dec 2026

- **Species Journal, lifetime heart counter & new-species notifications:**
  - **No points for now:** skip scoring/points in the app, keeping just the
    celebratory message when a brand-new lifetime species is heard.
  - **New-species notification copy:** title `Birdsongs.ai`, body
    `Aye lovely a [species]! ❤️‍🔥` (local notification on iOS/macOS, controlled
    by *New species notifications* in Settings → Listening).
  - **Species Journal (`journal_store.dart`, `codex_screen.dart`):** a
    Codex-style zoomable plate gallery showing only the species the user has
    discovered, backed by `journal.json` (synced via iCloud Drive) and
    accessible from the Menu quick-launch bar with a heart icon (`Journal`),
    as well as by tapping the heart counter on the plate.
  - **Heart counter placement:** moved from the left heading (under weather)
    to the right edge directly under the Menu (`☰`) icon, always showing the
    true lifetime unique species count (not a per-session or station count)
    while keeping its 2-second red lub-dub heartbeat animation on detections.
  - **Optional vertical source pill swap (`verticalSourcePill`):** Display
    setting (off by default) that moves the `SourcePill` vertically under the
    Menu (`☰`) icon (upright `sensors` over `mic`, with the Record dot /
    Stations button beneath it) and swaps the lifetime heart counter to the
    left of the Menu icon.
  - **Field Notes & Codex titles (`codex_screen.dart`):** centred top
    small-caps title (`Field Notes` for the lifetime journal, `Codex` for the
    full species gallery), hiding cleanly while the filter bar or narrow mobile
    filter chips are open.
  - **Opening splash (`splash.dart`):** multi-bird plate image tried and
    dropped; back to the Northern Cardinal (scaled ~15% larger when space
    allows) above the right-aligned quote (`I add my love to / beautiful
    things / singing out brilliantly / from the wreck of time`) with the user's
    lifetime heart species count below it and a tap icon (`Symbols.touch_app`,
    no text). (`useImageSplash = false`, keeping `_buildImageSplash` for easy
    swap if needed.)

## 27 Nov 2026

- **Old web plate retired:** removed `assets/web/index.html`, `PlateView`,
  `LocalServer`, `local_api.dart`, `page_control.dart`, `webview_flutter`,
  `Update web page.command`, `tool/sync_web.py`, and `tool/web_contract.json`.
  `IM Fell English` moved to `assets/fonts/`, and `PlateShare` dropped its
  WebKit snapshot fallback. `NativePlate` is now the sole plate.

## 26 Nov 2026

- **4-view cycle:** replaced the 7 lettered views (`a`–`g`) with a single
  bottom-left preview button cycling *Recent ramblings* → *Map* (in Listen
  here) → *Latest & most heard* → *No pecking order* (uncapped even grid
  with deep full-res optical zoom). Resets to *Recent ramblings* in Listen
  here on cold app launch.
- **Collage interaction & tickets:** split tap vs drag — tapping a bird
  opens its card directly; dragging promotes a bird to the centre with a
  10 s idle reset. Optional paper name tickets on the centre bird or all
  birds (`nativeAllNameTickets`), plus a bottom paper ticket for the latest
  detection (`nativeBottomTicket`).
- **Modernised vintage shell:** edge-to-edge mobile/iOS layout, frosted
  `PaperSurface` blur on popovers/bars, unified all-black Material Symbols
  icons with ink hover fills, glowing red record dot, startup/detection bird
  chime (`bird_chime.dart`), heart species counter with pulse, welcome
  onboarding (`onboarding_screen.dart`), responsive calendar with session
  delete, and icon-tabbed Settings with a quick-launch bar.
- **Per-view filters, Bird Tags & richer cards:** dismissible 2-line
  filter/sort/search bar (`species_sort.dart`) covering taxonomy, colour,
  artist, region, active time, wingspan, weight, rarity, and on-device
  `GeoAdvisor` likelihood. BirdCards add clickable Bird Tags, 2× cached
  reference calls (`reference_audio.dart`), world seasonal range maps
  (`range_map_preview.dart`), and nearby sightings / Birdingplaces.eu
  (`nearby_birds.dart`).
- **Map pins & controls:** custom user map pins (`map_pins.dart`) that can
  be dropped, named, dragged, shared, and synced; configurable map button
  style (`ink` default, `paper`, `madder`), centred layers modal, small-caps
  search, and smart label placement.
- **AAC clips & iCloud Drive sync:** saved clips default to AAC 128 kbps
  `.m4a` via `PlateShare.encodeAac` (`wav` optional), and `ICloudSync`
  mirrors sessions, recordings, tombstones, plate choices, map pins,
  settings, and stations across iOS and macOS.
- **Codex & Unraid stack:** 10,048-species zoomable museum Codex
  (`codex_screen.dart`) matching *No pecking order* gestures, backed by a
  local curation ledger (`codex_curation.dart`) and the self-hosted Unraid
  harvester, `/review` UI, BioCLIP/heuristic QA, `int8` semantic search
  (including `/v1/embeddings` Matryoshka support), and offline pack builder
  in `server/codex/`.

## 25 Nov 2026

- **Ancient woods:** 60% (`#3F5A2A`) looked too dark against the rest of
  the map; lightened to 32% (`#3F5A2A`).
- **Map controls:** remove the extra inner paper hairline on the search bar
  and full-screen button so they match the clean zoom buttons on the left.
- **Song scribble backup mode & remote stations:** keep the sepia pencil
  scribble as default, add a lighter single-pass black waveform mode
  (`Simple wave`) and `Off` in Settings → Display (`songScribbleMode`). On
  remote stations, show the same resting line with the station's latest
  detected species kept in the gap until the next bird arrives.
- **Remote stations button:** `±` instead of `+` (opens the stations list to
  switch or add a station); strip `#` from BirdWeather station numbers/URLs.
- **Settings close button:** `✕` top right instead of `<` top left.
- **Tooltips:** hidden app-wide (`TooltipVisibility(visible: false)` in
  `main.dart`; accessibility labels stay).
- **Notifications:** default style and placement unified to the slim paper
  top strip used by model updates (`PlateNote` at top centre). Kept:
  share/save-to-Photos results, recording errors, model updates, and
  station log copied. Hidden: station switch, view mode switch, map/plate
  toggle, session start/split/end, and Listen-here switch. "Nothing
  recorded yet." moved inside the calendar dialog itself.
- **Bird hover info:** off by default (`nativeHoverInfo`, Settings →
  Display → *Show bird info on hover*) to encourage clicking to open the
  bird card as on touch devices.
- **Ignored species list:** ignore `Human`, `Humans`, `Dog`, `Engine`,
  `Domestic sounds`, `Home sounds`, `Harbor Seal` by default, editable in
  Settings → Listening (`ignoredSpecies`). Applied everywhere — live
  listening, plates, index of species, maps, calendar counts, and remote
  stations.

## 23 Nov 2026

- **Song scribble (on trial):** Ed asked for "a sort of almost pencil
  scribble drawing but representing the organic noise", between the bottom
  buttons, with the live species named in it. Stills shown first (sepia
  pencil, a fainter second pass, loops tighter for high song and rounder
  for low, the name in italic in a gap): "love it". Live sessions only for
  now; a faint resting line when not listening; on by default with a
  switch (Settings → Display).

## 22 Nov 2026

- **Blackletter names and a symbol for every kind of ancient site: no.**
  "Put the font back, get rid of the icon. It's changed the font on
  irrelevant things." What he wants instead: "a slight icon for standing
  stones", and a drawing only for the special ones: Stonehenge, and
  Calanais on Lewis ("the only other big one like that that I know of
  deserving its own illustration"). Built that way; "ok nice".
- **Ancient woods:** his idea: "darker green than the normal woods,
  something subtle to make it more obvious it's ancient". 23 Nov: "much
  darker"; chose "C very deep" (#3F5A2A at 60%) from a swatch page.
- **Session names:** keep the town and add where the walk was: "Ashcott –
  RSPB Ham Wall", "Ashcott – Loxley Woods". 23 Nov: an OS wood or moor
  only within 0.5 km ("no good showing a nature reserve that's miles away").
- **Full-screen map:** no "Passed on the way" strip under it. 23 Nov: the
  words on the bottom of the map, a line either side, no background; a tap
  opens the list.
- **Map controls (23 Nov):** search bar and buttons mid grey (#8C877D) to
  stand out on the yellowish map; the plain grey box "looks a bit 1990s",
  so an "engraved label": radius 4, a paper hairline inside, a shadow
  (chose A over a pill, a double-rule label and a cartouche). Full-screen
  button to the right of the search.
- **Map names (23 Nov):** where bird names overlap, show one; tapping a
  name does what tapping its heart does.
- **Search (23 Nov):** "this is about nature": places (isles, towns,
  villages) first, then nature; no shops, pharmacies or addresses. A click
  in the box clears the last search.
- **Map timing readout:** a switch, off by default.
- **Flutter plate as the default:** yes, with the web plate kept as a
  fallback and the options moved into Display.
- **Companion server:** parked.
- **Next pieces of the refactor:** "check with me first".
- **Cost:** development was costing too much (about £200 in 48 hours). Use
  cheaper models for routine work: see `cost.md`.

## Earlier

- **Wildlife silhouettes on the map: no.** Too modern; they also popped in
  and jumped on zoom. Real engravings (Bewick) are the direction, shown to
  Ed before building.
- **The refactor is a faithful port:** "this doesn't mean you are removing
  functions or design choices."
- **RSPB data:** not used without their permission.
- **No iPhone builds** until the app is complete.
- **Astro splash page:** Ed chose Astro over plain HTML and Flutter web.
  "Flutter web too slow to load and poor for search." Built with the app's
  palette (paper #EEE5CE, ink, sepia, madder) and IM Fell English fonts.
  Shows the app in a CSS-drawn iPhone frame. The iPhone | iPad pill (styled
  like the app's mic pill) switches device; the iPad shows sideways.
  Clicking the screen opens it full size in a popup over the page faded to
  black at 90%. The upright iPad shot is hidden for now (commented out in
  the shots list). Shots live in `site/public/shots/`.
- **Splash page extras (Ed, Nov 2026):** murmuration text effect on the
  tagline, title and paragraphs (`site/src/scripts/text-fx.js`; letters
  scatter from the pointer and settle; ink colour only; off with Reduce
  Motion). Chosen over "ink in water", still there with `?fx=ink`. An
  iPhone-style notification slides down 1.2 s after load and stays until clicked:
  "Birdsongs.ai / I just spotted Northern Cardinal! ❤️‍🔥 50 points". iOS look (frosted
  glass, system font); its icon is the
  cardinal from the app's loading screen (`assets/app/cardinal.png`) on paper.
- **Splash page background (Ed, Nov 2026):** the page is a darker paper,
  #C8B68C (`--page`), so the app's lighter screens stand out. Chosen over
  #E3D7B8, #D6C6A0 and #B8A479.
- **Splash page modes (Ed, Nov 2026):** black (#0E0D0C; ink and paper swap,
  the app's screens stay as they are) and white. The page follows the
  device's light or dark setting, live, until the visitor picks; the round
  button top right (Lucide sun and moon, ISC) switches and remembers it.
  `?bg=white` / `?bg=black` picks one. The paper mode (#C8B68C) was dropped.
- **Splash page credits (Ed, Nov 2026):** the footer cycles 16 credits, Nederlandsche Vogelen first
  (list in `index.astro`, `credits`), each flocking in letter by letter, then
  fading out (`site/src/scripts/credits.js`). Left out: the model
  gallery (tphakala) and the MIT code licence. Screen readers get the full list.
- **Notifications name the full species (Ed, Nov 2026):** e.g. "Northern
  Cardinal", not "cardinal", matching the species index. An iPhone banner
  shows about four lines (~160 characters), so even the longest names fit.
- **Splash notifications (Ed, Nov 2026):** only the Northern Cardinal
  ("Birdsongs.ai / Aye lovely a Northern Cardinal! ❤️‍🔥 +50points"), with its
  song (`site/public/sounds/northern_cardinal.mp3`, 4.4 s), and only when the
  visitor does something: taps "Tap to Enter", presses the bell (top right),
  clicks Coming Soon, or stirs the text (pointer over or click; then a 10 s
  rest). Nothing arrives by itself: arriving with the "Powered by BirdNET"
  credit (song 2 s ahead) was tried and dropped. Browsers allow sound only
  after a click, tap or key, which entering gives. A banner leaves after ~5 s
  or when tapped. Points are a stand-in. Other rhythms (a run through walk
  #20's 42 species, a round of five, random) are archived in
  `docs/splash-notification-modes.md`; the walk's data stays in
  `site/src/data/walk-20.json` (made by `tool/export_site_walk.py`). The icon
  stays the app's: iOS doesn't allow a per-notification icon.
- **Splash "Coming soon" (Ed, Nov 2026):** the App Store and Google Play
  badges were tried and removed (with their trademark lines in the credits).
  "Coming Soon" sits in a thin rounded outline in the pill's red-orange (madder, #8C3B2A, both modes), a label
  rather than a button. The badges (official, from developer.apple.com and
  play.google.com) can come back at launch, linking to the listings.
- **Splash page on phones and iPads (Ed, Nov 2026):** two layouts only.
  Desktop, over 820px wide: text left, device right. Mobile, 820px and under
  (phones, upright iPads, narrow windows): one column with the tagline and
  title, then the device at most half the screen height, then the paragraphs
  and Coming Soon (centred between the quote and the credits), credits at
  the foot of the screen; smaller text and buttons. Held sideways, the device
  gets about 82% of the screen height. The "Tap the screen to see it full
  size" hint is hidden on every screen.
  On touch screens the first shot is the opposite shape to the screen: held
  upright, the sideways iPad; held sideways, the upright iPhone. Turning the
  device switches it, until the visitor uses the pill. Desktops open on the
  iPhone.
- **Splash page maker's mark (Ed, Nov 2026):** Ed's animated amber lion from
  ed-stone.co.uk, bottom left (70px; 56px on mobile), linking to his site.
  Copied into the site at 140px wide (`site/public/ed-stone-lion.gif`).
- **Licence (Ed, 23 Nov 2026):** all rights reserved, personal use only: a
  short licence of our own in `LICENSE` (personal, noncommercial use and
  changes for yourself; no sharing beyond linking; no commercial use; no use
  by any organisation; anything else by Ed's written permission). Tried and
  dropped the same day: CC BY-NC 4.0 (CC advise against it for code) and
  PolyForm Noncommercial 1.0.0 (it lets charities, schools and public bodies
  use it). Earlier copies keep MIT. Others' work keeps its own licence; the
  README lists them under "Credits and licences".
- **Splash murmuration's reach (Ed, Nov 2026):** the text, Coming Soon (its
  letters, and its outline swaying as one) and the credits (their letters,
  and the side rules). The round buttons and icons, the pill, the device
  pictures, the lion and the notifications stay still: murmuring them was
  tried and dropped, as was scattering icon strokes. Only the text brings the
  notification.
- **Splash gate (Ed, Nov 2026):** the site opens under a veil, the page faded
  (98% of the page colour, no blur) behind a "Tap to Enter" pill styled as
  Coming Soon (italic, madder, thin outline).
  A click, tap, Enter or Space lifts it with a fade; that tap also lets the page
  play sound, brings the cardinal (song and notification) at once, and starts
  the credits.
- **Gate video (on trial, Ed, Nov 2026):** the 22 s preview
  (`site/public/media/coming-soon.mp4`, black bands cropped) plays once
  above Tap to Enter. It tries to play with sound; browsers mostly refuse
  before a tap, so it plays silently with a "Sound on" label (sound on, from
  where it is). It has the browser's controls (pause, scrub, volume); clicks
  on it never enter. Entering stops it.
- **Gate texture (on trial, Ed, Nov 2026):** the veil carries the Northern
  Cardinal's own spectrogram (made from its song with ffmpeg, the 1.5–7.5 kHz
  band, cleaned; `site/public/media/cardinal-spectrogram.png`) along the
  bottom in the ink colour, faint, plus fine grain. `?veil=song`, `?veil=grain`
  or `?veil=both` (default) to compare.
- **Model updates (Ed, Nov 2026):** the app looks for newer builds of the
  models you have installed, once a day: on opening, on coming back to it,
  and every 3 h while open (1 h wait after a failed try). A slim paper strip
  along the top of the screen, not a card or a system notification: "A newer
  {model} is ready ({version}, {MB} MB)." Download (madder) and Skip, set
  well apart (Ed). It sits outside the share capture. Settings →
  Models shows "Newer build ready" and Check now. Downloads are checked by
  sha256; the old files go once the new ones check out.
- **Page spectrogram (Ed, Nov 2026):** the cardinal's spectrogram from the
  veil also lies faint along the foot of the main page, fixed behind
  everything, in the ink colour (7% on black, 9% on white).
- **iOS and Android buttons (Ed, Nov 2026):** either side of Coming Soon, on one line, outlined like
  it but in the quote's colour, each with its logo (Apple, Android; from
  Simple Icons). Plain-word versions were tried and dropped. Labels only, no
  links yet. Apple's rules don't allow its logo on its own in others'
  marketing; revisit (or use the official badge) at launch.
- **Text links (Ed, Nov 2026):** "Index of Species" opens the sideways iPad
  (its index) full size; "walk" opens the sideways iPad playing a walk (the
  map, then a bird's card): `site/public/media/walk.mp4`, 8 s, silent,
  looping, 2.7 MB, made from Ed's screen recording. These clicks don't also
  bring the cardinal.
- **Walk map marks (Ed, Nov 2026):** each bird is a small ❤️ (larger for a
  species' first sighting; was a madder hand-drawn ✕, then ❤️‍🔥), the start a hand-drawn
  + and the finish a ✕, both in ink on a paper halo. A listening station keeps
  its ring. (`walk_map.dart`: `_birds`, `_ends`, `_StartFinishPainter`.)
- **Map labels (Ed, Nov 2026):** a place's label takes the app's dialog look
  (deeper paper, rounded, soft shadow, no ring); tapping the same thing again,
  or the label, closes it. Bird names on the map are in ink, apart from the red
  hearts.
- **Corner icons (Ed, Nov 2026):** the bell (top right) and sun/moon (bottom
  right) are filled icons on their own, no circle round them.
- **Heartbeat (Ed, Nov 2026):** once the visitor has entered, "Time" (in "Aye
  Old as Time.") beats on its own: the strong lub-dub of ripples a click gives, through the
  murmuring page at about 70 a minute, resting while the tab is hidden. A
  click on it gives four strong beats; it doesn't also bring the cardinal.
- **Button icons (Ed, Nov 2026):** Coming Soon carries a filled heart and Tap
  to Enter a tapping hand, both Phosphor (MIT); a bird and a speaker were tried. Tap to
  Enter is in the iOS/Android colour (sepia), not madder.
- **Intro video v2 (Ed, Nov 2026):** `site/public/media/coming-soon.mp4` is now
  Ed's v2 file as is (21 s, 1920×1460, 60 fps, 8 MB; the black bands are cropped
  off by the page), shown as large as the screen allows with Tap to Enter below.
- **Glass notifications (Ed, Nov 2026):** more see-through, a strong blur (44 px) with colour lift (saturate 2.4), a
  light sheen and bright hairline edge; on the black page dark glass with light
  text, as iOS in dark mode.
- **Three dots and the film (Ed, Nov 2026):** the iphone | ipad pill became
  three dots under the device: the film, iPhone, iPad. The film is the first
  dot and opens first, on a loop, the size of the sideways iPad but with no
  frame (rounded corners, soft shadow), trying to play
  with sound (as the old veil video did) and silent if the browser refuses;
  a click on it turns the sound on, then pauses and plays. No gate by default:
  straight in, credits and heartbeat start at once. On trial: `?gate=play` (a
  play button over the page faded to 75%; a click anywhere plays the film with
  sound) and `?gate=video` (the earlier film with Tap to Enter).
- **Leaving the film (Ed, Nov 2026):** choosing another dot stops the film
  and sends it back to the start.
- **The film large (Ed, Nov 2026):** a click on the film opens it in the popup,
  as large as the screen allows, with sound, carrying on from where it was;
  closing returns it to the page, carrying on from there. No Tap to Enter.
- **Opens on the film (Ed, Nov 2026):** the page opens with the film large in
  the popup, from the start, trying sound (silent if refused). When it ends
  the popup closes itself and the page's film loops from the start; a click
  closes it sooner. Opening the film later by a click also closes at its end.
- **Popup (Ed, Nov 2026):** an ✕ top right instead of "Click anywhere to close"
  (a click anywhere still closes). ‹ › at the sides and the arrow keys step
  through the film, iPhone and iPad full size; the page's dots follow. The film
  always opens from the beginning, with sound; small on the page it is muted.
  The film's soft picture edges are trimmed (rows 113–1388 of Ed's 1460) and
  its corners sit on the film's own dark, so no pale rim.
- **Popup fade (Ed, Nov 2026):** black at 96% (was 90%), the same for the film
  and the shots.
- **Dots go round (Ed, Nov 2026):** when the film popup closes, the page moves
  to the next dot, then the dots go round by themselves every 3 s (film,
  iPhone, iPad). They wait while the popup is open and stop for good once the
  visitor picks a dot.
- **Popup fade, light mode (Ed, Nov 2026):** white at 97%, with the ✕ and ‹ ›
  in ink; dark mode stays black at 96%.
- **The map dot, and the round (Ed, Nov 2026):** a fourth dot, the map: the
  walk film (map, then a bird's card) in the sideways iPad, silent and
  looping, full size in the popup too. The dots now go round from page load
  (waiting while the popup is open); a dot tapped by hand holds the round for
  10 s instead of stopping it for good.
- **Intro video v3 (Ed, Nov 2026):** `coming-soon.mp4` is Ed's v3 as is (HEVC,
  1820×1460, 60 fps, 13.7 MB; picture rows 143–1358, cropped by the page).
  Browsers that can't play HEVC get v2 (`coming-soon-v2.mp4`, H.264) via
  <source>, with its own crop (`html[data-film='v2']`, set in the head).
- **No film popup on touch screens (Ed, Nov 2026):** phones and tablets never
  allow sound before a tap, so there the page opens without the popup; the
  film plays small and silent, and a tap opens it large with sound. Desktop
  still opens on the film.
