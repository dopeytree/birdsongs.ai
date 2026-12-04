# The map: what is built and how

Updated 27 Nov 2026. Code: `lib/native/walk_map.dart`, `lib/store/map_pins.dart`,
and friends (see `code-map.md`). Sources and licences: `data-sources.md`.

## Base & view cycle

`flutter_map` with OpenFreeMap vector tiles, contours traced from terrarium
elevation (≥ 10 m), the walk's trail (`+` start, `✕` finish on paper halos,
auto-hidden when tight), ❤️ marks where birds were heard (larger on a
species' first sighting), custom draggable pins, and a remote station's
ring. Islands and cities labelled (Isle of Mull, not just Tobermory).

In Listen here, the map is step 2 of the bottom-left 4-view cycle (*Recent
ramblings* → *Map* → *Latest & most heard* → *No pecking order*), showing a
star preview icon on the bottom-left button to step on to *Latest & most
heard*.

## Controls & pins

- **Button style (`mapButtonStyle` in Settings → Map → More map options):**
  all-black Material Symbols icons with hover-only background (`ink`,
  default), round warm paper with madder icons (`paper`), or solid madder
  (`madder`). Top-right app menu stays visible on the map.
- **Search (Photon):** small-caps search bar, deduped; places first, then
  nature; shops, amenities, streets and addresses dropped (`placesOf`).
  Clicking into it clears the last search.
- **Layers ("On the map" centred modal):** master switch `mapExtras`, plus
  individual toggles for heritage, nature sites, ancient woods, reserves,
  hides & viewpoints, Wikipedia places, and GBIF records.
- **Custom pins (`lib/store/map_pins.dart`):** drop, name, drag to
  reposition, share (name, coordinates & link via `PlateShare.shareText`),
  delete, and sync across devices via iCloud Drive.
- **Full screen:** bird cards open over it; Escape closes. "Passed on the
  way" sits along the bottom of the full-screen map, a line either side, no
  background; a tap opens the list (`_PassedOnMap` in `native_plate.dart`).
- **Labels & taps:** bird names that would overlap keep only the earliest
  heard (re-chosen on zoom); tapping a name opens the card, as its ❤️ does.
  Place labels position cleanly above or below their point and close on a
  second tap. Small map credits sit along the bottom.

## Layers ("On the map" modal; master switch `mapExtras`)

| Layer | Setting | From |
|---|---|---|
| Heritage: listed buildings, monuments, parks and gardens, battlefields, World Heritage Sites | `mapShowHeritage` | Historic England |
| Nature sites: SSSI, SPA, NNR, LNR, Ramsar | `mapShowNature` | Natural England, NatureScot, NRW (each asked only for its own country) |
| Ancient woods | `mapShowAncient` | Natural England's Ancient Woodland Inventory |
| Reserves | `mapShowReserves` | OpenStreetMap, from the map tiles |
| Hides & viewpoints | `mapShowHides` | OpenStreetMap poi |
| Wikipedia places | `mapShowWiki` | Wikipedia |
| Bird records for a chosen species | `mapRecordsSci` | GBIF density tiles (`bird_records.dart`) |

Landmarks follow the view (zoom ≥ 12; Grade II from 15).

## Passed on the way

Above the map when something was passed; 3 + "and N more" on phones. Choose
a line to see it on the map; its label links to Wikipedia, Historic England
or a web search. `reservesAlong` reads the z14 park layer so "RSPB Ham Wall,
walked through" leads. Setting: `mapPassedAbout`.

## Speed (the Falmouth lesson)

`flutter_map` computing dashed outlines along whole polygons on the UI
thread caused 11.5 s frames. Edges are now polylines cut to the view
(`clipLine`); label points cached; lookups on an isolate; no building
footprints; contours ≥ 10 m; outlines no finer than z13; ≤ 150 marks. Debug
timing readout (`mapDebugReadout`, off by default) measured 20–47 ms after.

## Ancient woods & ancient sites

- **Ancient woods:** `#3F5A2A` at 32% over the map's woods (lightened 25 Nov
  from 60%; England only; no edge, no label).
- **Standing stones & drawn monuments:** sepia upright for Historic England
  standing stones (`_StonePainter`, from z12 via `antiquities.dart`), and
  bespoke engravings for **Stonehenge** and **Calanais** (`_SitePainter`,
  from z9 with Heritage on). Other monuments keep dotted edges, hatching and
  names from z13.5.

## Walk names in the calendar

"Ashcott – RSPB Ham Wall", "Shapwick – Loxley Wood" (`walk_names.dart`,
`areaOfWalk`): the OpenStreetMap reserve the walk spent most of its trail
inside (z14 park layer), else the nearest OS Open Names wood or heath within
0.5 km (`osNear`), saved per ended session as `placeArea` (`placeAreaRule` 2).

## Wildlife pictures: switched off

`wildlifePicturesOn = false` in `wildlife.dart` (`engravings.dart` holds
Wellcome IIIF Thomas Bewick woodcuts, uncommitted to the live map). Agreed
future direction: bake real engravings into the vector map style as sprites
and `fill-pattern` textures so they never pop or jump on zoom.
