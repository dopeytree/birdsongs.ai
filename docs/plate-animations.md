# Plate Animations (Birds & Bats)

How `birdsongs.ai` produces compact, transparent animated WebP species plates and plays them organically in the app without distracting loop synchrony.

- **Broader pipeline & Flutter app integration** is below; for the step-by-step full-bird choreography, background/foxing cleanup, eyelid blink, sheen wave, and foliage sway recipe (`render_full_scene.py`), see [full-plate-animation-guide.md](full-plate-animation-guide.md).

---

## 1. Overview & Current Bundle

All bundled animated plates live in `assets/plates/animated/` (declared in `pubspec.yaml` under `assets/plates/animated/`) using the canonical `<genus>-<species>.webp` filename convention:

- **Birds (4 species, Track B `image-generator` + Python patch compositor):**
  - `pica-pica.webp` (Eurasian Magpie)
  - `athene-noctua.webp` (Little Owl)
  - `strix-aluco.webp` (Tawny Owl)
  - `bubo-bubo.webp` (Eurasian Eagle-Owl)
- **Bats (21 European species, Track A local Python elastic warp):**
  - All 21 primary species under `assets/plates/bats/` (`12.08 MiB` total, average `589 KB` per bat, `max_dim = 768 px`, `13` frames, `1600 ms` loop, `border_leak == 0`).

### Format Choice: Lossy Animated RGBA WebP
- Supports **full 8-bit alpha transparency** (essential for Parchment `#F4EFE4`, Dark Slate, and arbitrary card/map paper tints) and native per-frame delays.
- Natively decoded by Flutter's `dart:ui` (`ui.instantiateImageCodec`) without video players or external packages, whereas GIF is restricted to 1-bit binary transparency with harsh fringes and APNG/SMIL SVG carry heavier payloads or inconsistent widget decoders.

---

## 2. Track A — Local Python Elastic Warp (All 21 Bats)

Source tooling and intermediate artefacts live in the gitignored scratch folder `.dev/docs/plate-anim-experiment/bats/`. Ed reviewed A/B tests on three pilot bats (`pipistrellus-pipistrellus`, `pipistrellus-pygmaeus`, `nyctalus-noctula`) and chose **Track A (pure local Python elastic warp)** for all 21 bats because it preserves crisp vintage engraving/lithograph texture, requires zero image-generation tokens, and stays strictly inside each cutout's existing transparent canvas.

### How `render_bat_local.py` Works
1. **Premultiplied RGBA sampling:** Source RGBA pixels are multiplied by `alpha / 255.0` before interpolation and un-premultiplied afterwards (`scipy.ndimage.map_coordinates(..., order=1, mode="constant", cval=0.0)`), preventing dark or pale edge halos on wingtips and ears.
2. **2-step fixed-point warp inversion:** Given a forward displacement field `D(x, y) = wing_flex * wing_d + ear_twitch * ear_d`, the renderer refines `s = x - D(s)` over two iterations before sampling so wing membranes bend smoothly without gaps.
3. **Torso & pin masks:**
   - `torso_anchor` (`[cx, cy, rx, ry]`) keeps the head, chest, and pelage sharp and unwarped via a smoothstep falloff (`0.75..1.25`).
   - `pin_anchors` (`[[px, py, prx, pry], ...]`) lock grounded claws, feet, or tail tips onto their resting points.
4. **Motion modes in `bat_rig.json`:**
   - `rig_size`: Pixel dimensions `[w, h]` at which coordinates were measured; `BatElasticAnimator` auto-scales all coordinates proportionally if `source.png` is resized (`max_dim = 768 px`).
   - `wings` (`shoulder`, `tip`, `flex_vec`, `curl_deg`, `domain_radius`): Directional + radial masked displacement pointing **strictly inward** toward the body midline (`assert leak == 0` in `check_border_leak`).
   - `ears` (`[ex, ey, er, edx, edy]`): Gaussian ear twitches.
   - `body_breath` + `head_tilt` (for perched/crawling species: `eptesicus-nilssonii`, `myotis-alcathoe`, `nyctalus-leisleri`): Subtle radial chest breathing and Gaussian head tilt around a neck pivot while feet stay planted by `pin_anchors`.

### Size Optimization & Timeline (`12.08 MiB` Total)
Because bat wings move across a large fraction of the canvas, inter-frame delta compression saves less than small bird-beak patches (`28.80 MiB` at `960 px`, `21` frames, `quality=82` vs **`12.08 MiB`** at `768 px`, `13` frames, `quality=80`). Since `OrganicAnimatedPlate` renders the full-resolution static PNG whenever a species is paused, shrinking the active animation canvas to `max_dim = 768 px` with a **13-frame, `1600 ms` two-beat timeline** (`8` unique poses, `method=4, minimize_size=True`) cuts bundle weight by **58%** while preserving smooth wingbeats.

### Reproducible Bat Pipeline Commands
1. Stage all 21 shortest primary PNGs and build `100 px / 50 px` coordinate grids (`plate_grid.png`):
   ```bash
   python3 .dev/docs/plate-anim-experiment/bats/prepare_all_bats.py
   ```
2. Visually inspect each species' `plate_grid.png` and write its `.dev/docs/plate-anim-experiment/bats/<slug>/bat_rig.json`.
3. Render all 21 bats in parallel (`ProcessPoolExecutor`):
   ```bash
   python3 .dev/docs/plate-anim-experiment/bats/render_bat_local.py
   ```
4. Visually QA `python/contact_sheet.png` and `python/decoded_qa.png` on Checkerboard, Parchment, and Dark Slate, and inspect all outputs in `.dev/docs/plate-anim-experiment/bats/preview.html`.
5. Verify WebP structure with `/usr/local/bin/webpmux -info`, copy `<slug>-animated.webp` into `assets/plates/animated/<slug>.webp`, and update `test/plate_library_test.dart`.

---

## 3. Track B — `image-generator` Keyframes + Python Compositor (Birds / Owls)

For species-specific timing, see Stage 4, “Loop Choreography”, in the [full animation guide](full-plate-animation-guide.md). The approved small-bird head snaps and Tawny Owl half-turn are examples, not presets. Use local rigs where possible and ask Ed before spending tokens on generated poses.

Bird plates (such as Magpie and the 3 owl species) often face straight-on or three-quarter angle with fine feather barbules around a hooked beak where pure 2D jaw-split rigging exposes internal gaps or smears facial discs. Track B solves this:

1. **Audio envelope (`audio_env.py`):** Extracts a `25 fps` mono `16 kHz` `150–4000 Hz` bandpass RMS envelope, normalizes, noise-gates (`0.08`), shapes (`** 0.65`), and quantizes openness into closed (`0.0`), `half`, and `wide` states paired to an authentic vocalization clip.
2. **Generated keyframes (`image-generator`):** Generates `half` and `wide` beak-open crops over solid paper from the head crop.
3. **Python alignment & RGBA de-contamination (`render_imggen.py`):**
   - Searches scale jitter (`0.98..1.02`) and translation (`±14 px` coarse, `±2 px` fine) outside the beak ellipse so eyes and plumage lock cleanly to the reference plate.
   - Composites only the beak/throat ellipse patch onto the untouched original full-body transparent PNG, preserving exact body silhouette, feather detail, and alpha transparency.
4. **Dual Output & Raw Archive Storage (`data/raw/artwork/Dr_Rose_Pipistrelle/artwork/`):**
   - Whenever a species is cleaned and animated, publish **both** a **`1×` cleaned static plate** into `data/raw/artwork/Dr_Rose_Pipistrelle/artwork/plates/<taxon>/<slug>.<ext>` (so static/resting renders inherit paper-halo and foxing cleanups) and a **`1×` animated WebP** into `data/raw/artwork/Dr_Rose_Pipistrelle/artwork/animated/<taxon>/<slug>.webp`.
   - Call `publish_species_art(...)` from `tool/species_data/sync_artwork.py` (or pass `--publish-raw` to `.dev/docs/plate-anim-experiment/bats/render_bat_local.py`), then run `python3 tool/species_data/sync_artwork.py --local-only` to update `Dr_Rose_Pipistrelle/artwork/manifest.json`, `data/raw/artwork/manifest.json`, and `data/raw/manifest.json` while keeping both bat PNGs and published bird WebPs intact.
   - See [full-plate-animation-guide.md](full-plate-animation-guide.md) for the full cleaning, elastic rigging, and Slot 1 audio-sync specification.
5. **Remaining Fugleramme rollout:** `979` unique primary bird species exist in Fugleramme (`975` remaining after Magpie + 3 owls), planned in visual-QA batches of 10. A local mirror of the full upstream Fugleramme `assets/` catalogue plus our `Dr_Rose_Pipistrelle/artwork/` collection and `custom/` folder can be kept up to date under `data/raw/artwork/` via `python3 tool/species_data/sync_artwork.py`.

---

## 4. Flutter Runtime Integration

- **Automatic discovery (`lib/native/plate_library.dart`):**
  - `PlateLibrary.indexBundledAnimatedAssets` indexes every `assets/plates/animated/<genus>-<species>.webp` entry in Flutter's `AssetManifest`.
  - `_find()` resolves the base `PlateArt` first and attaches `animatedFile` via `_attachAnimated()` whenever no incompatible custom plate overrides it (`shouldAttachBundledAnimated` allows default plates, Fugleramme primary plates, or the species' primary bundled bat plate).
  - `_fetch()` compares bundled `asset:` byte lengths against cached files so updated WebPs in new builds refresh automatically.
- **3-way Settings control (`lib/settings.dart`, `lib/ui/settings_screen.dart`):**
  - `Settings.nativeAnimatedPlates`: `'all'` (`On (all available)`, default), `'center'` (`Largest (centred) only`), or `'off'` (`Off (normal images)`), persisted in settings JSON and synced via iCloud.
- **Organic pauses & turn-taking (`lib/native/collage_view.dart`):**
  - `OrganicPauseSchedule` gives each species deterministic seeded varied pauses (`4.0–17.5 s`, minimum `2.2 s` delta between consecutive pauses) so animations never fire mechanically or together.
  - `PlateAnimationCoordinator` throttles concurrent playback (`1` active when `< 8` animated plates are visible, `2` active at `8+`, minimum `1.8 s` gap between starts).
  - `OrganicAnimatedPlate` stays resting on the crisp static `Image.file(art.file)` until scheduled, decodes the animated WebP frame-by-frame with `ui.instantiateImageCodec(await animFile.readAsBytes())`, plays one cycle, releases the codec, and honors `MediaQuery.disableAnimationsOf(context)`.

---

## 5. Known Traps & Verification Checklist

1. **Pillow duration bug:** `Image.open(path).info['duration']` reads `0` on animated WebPs — always verify frame count, durations, and `animation transparency` flags via `/usr/local/bin/webpmux -info <file.webp>`.
2. **Flutter `ImmutableBuffer` / `Codec` lifecycle:** Do not dispose an `ImmutableBuffer` before decoding finishes or double-dispose `ui.Codec` on teardown; `OrganicAnimatedPlate` loads bytes directly into `ui.instantiateImageCodec(bytes)` and nulls `_codec` before disposal.
3. **Tight cutout edges (`border_leak == 0` is necessary, not sufficient):** Keep all displacement vectors strictly inward (`assert leak == 0` in `check_border_leak`). Note that `border_leak == 0` only checks the 4 outer canvas borders — it will **not** catch leftover Stage 0 cream sticker rims, shaded enclosed branch/tail paper pockets, or mask-edge beak/crest shear. Always verify Stage 0 stills on Dark Slate + Parchment (`1` clean connected foreground component, tight inset plumage-protection polygons) and inspect the `6`-frame head-twitch / beak / tail zoom rows on `qa_sheet.png` by eye (see [Full-Plate Animation Guide](full-plate-animation-guide.md) Stages 0 & 1).
4. **Beak-base crack & first-pass magenta gate (avoid reprocessing):** Never gate `prof_body` beak erasure by radial `d_hinge` alone; always use `head_seal * proj_gate` in `render_bird_batch.py`, set `beak_mode: "none"` whenever a bill overlaps opaque background or is sharply decurved, trace each closed bill's dark painted commissure line via interior minimum-luminance analysis on `<slug>_clean_static.webp` (`6×` zoomed grid) before locking `profile` beak polygons, and run the 1-second single-frame `_render_profile_beak(1.0)` check over **bright magenta (`#FF00DC`)** right after `--mask-only` *before* encoding any multi-frame WebP (see [Full-Plate Animation Guide](full-plate-animation-guide.md) Stage 2).
5. **Tests:** Run `flutter analyze --no-fatal-infos` and `flutter test` (specifically `test/plate_library_test.dart`, `test/animated_plates_test.dart`, and `test/settings_test.dart`).
