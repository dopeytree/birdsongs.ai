# Full-Plate Local Python Animation Guide

A step-by-step recipe for turning a vintage transparent or paper-mounted natural-history plate into a cohesive **full-scene animated RGBA WebP** (beak chatter, eye blink, head nod, chest breath, wing shrug + iridescence sheen, elastic-whip tail balance, and optional breeze-swaying foliage) using a **Nano Banana (`#FF00FF`) matte-only initial cutout (`batch_tools.py nb-stage0`)** followed by **100% local Python** matte alignment, edge decontamination, rigging, rendering, and QA.

Developed and verified on the `Pica pica` (Eurasian Magpie) plate (`859×900`, `40` frames, `2.4 s` seamless loop, `border_leak == 0`).

---

## Architecture & Pipeline Order

Order matters. Always execute these stages in sequence:

1. **Stage 0 — Initial Cutout (`nb-stage0` Matte Transfer + Edge Decontamination):** Generate a `#FF00FF` chroma-key background cutout with Nano Banana (`image-generator`), then run `batch_tools.py nb-stage0` locally in Python to extract **only the alpha matte** (discarding 100% of Nano Banana's RGB so zero pink/purple fringe or lavender tint can enter the artwork), sub-pixel affine-align it to original `source.png`, snap narrow `±3 px` paper/ink boundaries, and decontaminate interior ink edges.
2. **Stage 1 — Coordinate Grid & Region Masks (`--mask-only`):** Trace anatomy and verify every mask visually on checkerboard before rendering a single frame.
3. **Stage 2 — Pre-Warp Micro-Expressions:** Apply beak opening, upper-eyelid blink sweep, and iridescent sheen modulation *before* spatial warping so mouths and eyelids lock seamlessly to moving heads and tails.
4. **Stage 3 — Unified Premultiplied-RGBA Elastic Warp:** Sum all limb/head/breath/tail/foliage displacement fields into a single warp `(dx, dy)`, invert in 2 fixed-point steps, and sample premultiplied RGBA via bilinear interpolation (`order=1`).
5. **Stage 4 — Seamless Loop Choreography:** Drive every sub-motion from coupled phase curves over `[0, T]` so `t = 0 == t = T`.
6. **Stage 5 — QA Sheet, Heatmap & WebP Verification:** Check `border_leak == 0`, `|peak - rest| × 4.5` diff heatmaps, `/usr/local/bin/webpmux -info`, and size/resolution trade-offs for app bundling.

---

## Stage 0 — Initial Cutout, Halo Removal & Edge Decontamination

### Stage 0 (Default) — Nano Banana Matte-Only Cutout (`nb-stage0`)

Starting from `C1-06` repairs (`anthus-campestris`, `calandrella-brachydactyla`) and all subsequent batches, Stage 0 initial cutouts use **Nano Banana (`image-generator`) matte extraction** paired with **100% local Python RGB preservation**:

1. **Generate `#FF00FF` Chroma-Key Plate (`image-generator`):**
   - Pass `<slug>/source.png` (or `prepare_bird_batch.py` `plate_grid.png` / staged reference) to `image-generator` with a strict instruction to **replace only the vintage paper background, enclosed branch/twig/grass gaps, and stray foxing spots with solid pure chroma-key magenta (`#FF00FF`)** while keeping all birds, perches, foliage, ground tufts, and fine feathers untouched.
2. **Matte-Only Affine Transfer (`batch_tools.py nb-stage0`) — Zero Pink/Purple Fringe:**
   - Run `/Users/ed/.pyenv/shims/python3 .../batch_tools.py nb-stage0 --item <slug>=<nb_magenta.jpg> [...]`.
   - **Never use Nano Banana's RGB pixels directly** — Nano Banana adds magenta bounce-light / pinkish fringes along pale feather edges and light rocks. Instead, `nb-stage0`:
     1. Extracts **only the soft foreground matte** (`mag = min(R, B) - G`) from `#FF00FF`.
     2. **Affine-aligns `(sx, sy, tx, ty)`** the matte to native `source.png` ink structure (`scipy.optimize.minimize` Nelder-Mead) so Nano Banana's aspect-bucket rounding causes zero spatial drift.
     3. Projects the aligned matte onto **100% untouched original `source.png` RGB** with narrow `±3 px` paper-edge trim / fine-ink recovery, `25 px` speck removal, `4 px` nearest-interior-ink edge decontamination (`border` zero-halo on Dark Slate `#1e242b`), and `new_magenta_px <= src_magenta_px` assertion.
     4. Writes `<slug>/stage0-review/` (`stage0_still.png/.webp`, `compare_slate/checker/parchment.png`, `nb_magenta_raw.jpg`, `stage0_info.json`) and `<slug>_clean_static.webp`.
3. **Cutout Method Tracking & Future Reprocessing (`cutout_method`):**
   - `nb-stage0` records `"cutout_method": "nano_banana"` in `<slug>/stage0-review/stage0_info.json` and `.dev/docs/plate-anim-experiment/birds/batches.json`.
   - `batch_tools.py approve` automatically propagates `cutout_method` into `data/raw/artwork/Dr_Rose_Pipistrelle/artwork/species_meta.json` and `manifest.json` (`publish_species_art(..., cutout_method=...)` in `tool/species_data/sync_artwork.py`), while all prior birds processed locally carry `"cutout_method": "local_python"`.
   - Query counts or list plates eligible for reprocessing anytime with:
     ```bash
     /Users/ed/.pyenv/shims/python3 .dev/docs/plate-anim-experiment/birds/batch_tools.py cutout-status --list-nb --list-local
     ```

### Legacy Local-Python Stage 0 Reference

Reference implementation (used for the `310` pre-`C1-06` `local_python` birds): `strip_paper_background()` in `.dev/docs/plate-anim-experiment/animate_plate.py`.

1. **Sample true paper tone:** Compute `paper_rgb` as the median RGB of opaque pixels (`alpha > 240`) within `8 px` of originally transparent background pixels (`alpha < 20`). On Fugleramme `pica-pica.webp`, this measured `[242, 238, 227]`.
2. **Exterior flood (`ext_bg`):** Run `scipy.ndimage.label` on `trans | ((dist < 21.0) & (luma > 220.0) & (sat < 24.0))` and mark all connected components touching original `alpha < 20` pixels. Keep small protective boxes over pale bark highlights along outer edges if needed (`top_bark_protect`) so flooding cannot tunnel into bark texture.
3. **Interior enclosed pockets (`int_bg`):** Detect isolated enclosed paper gaps (between leaves, twigs, roots, or tail-to-branch loops) while excluding protected zones over genuine white plumage (`body_protect`) and textured bark (`stump_core`).
4. **Remove foxing spots & dust islands:** Run `label(new_a > 0)` + `scipy.ndimage.find_objects` and clear:
   - Tiny fragments (`area < 25 px`), and
   - Compact isolated foxing spots (`area < 140 px`, `max(bw, bh) <= 18 px`, fill ratio `area / (bw * bh) >= 0.50`) — this catches round vintage spots in transparent air without touching thin, elongated twig tips.
5. **5 px Edge RGB Decontamination (Dark-Mode Halo Prevention):**
   - Dilate `bg_mask` by `5 px` to define `fringe`.
   - Find the nearest **truly solid interior foreground pixel** (`(new_a >= 230) & (~fringe)`) via `scipy.ndimage.distance_transform_edt(..., return_indices=True)`. Remember **never** to allow `solid_fg` to include border pixels themselves, otherwise grey anti-aliased halo pixels get sampled as interior ink.
   - Where `nn_luma < 140` (dark ink/feather edge) and `luma > 85, sat < 35`, attenuate alpha cleanly and blend RGB toward `nn_rgb` + un-matted `(out_rgb - (1 - eff_a) * paper_rgb) / eff_a`.
6. **Zero RGB where `alpha == 0`:** Prevent lossy WebP compression from bleeding cream/background colours across transparent boundaries.
7. **Textured Lithograph Wash Plates (e.g. Owls in `render_owls_full.py`):**
   - For plates sitting inside pale cloud/sky or parchment washes rather than flat cream paper, compute `7×7` local luminance standard deviation (`scipy.ndimage.uniform_filter`) alongside `luma`, `sat`, and `warm = r - b`: smooth background washes have low `lstd` (`< 14.5–22`), while detailed feathers have higher `lstd`.
   - Keep `bird_protect_poly` **strictly inset inside the true feather contour** (`25–35 px` inside outer boundaries, covering white throats/brows/ear tufts): this allows exterior flooding (`ext_bg`) to reach the real plumage edge with zero outer halo while blocking interior floods (`int_bg`) from punching holes into white owl spots.
8. **Stage 0 Protection-Mask Overreach & Shaded Enclosed Pockets (Tit Family Lesson):**
   - **Failure mode ("sticker-border & enclosed-pocket mask lock"):** Drawing coarse rectangular or oversized `bird_protect_poly` / `perch_protect_poly` boxes around a whole bird, beak, or branch spills onto the outer cream sticker margin and enclosed branch-to-belly/toe gaps. That blocks both exterior flooding (`ext_bg`) and interior hole clearing (`int_bg`), leaving thick white sticker strips along backs/crests, square paper tabs under beaks, and opaque cream triangles trapped between legs, tails, and twigs. Meanwhile, a single colour-distance gate against brighter outer sticker paper (`~[242, 239, 231]`) can miss slightly warmer/darker vintage paper wash (`~[227, 223, 207]`) trapped under a tail or belly.
   - **Fix:**
     1. Use **tight polygons strictly inside** unprinted white plumage (cheeks, throat patches, wingbars, eye catchlights, Coal Tit nape spot, Marsh Tit beetle, artist signatures) — **never** bounding boxes that cross feather/beak/twig edges into paper.
     2. Add an explicit pale-wash pocket clear (`luma >= 198–206`, `sat <= 26–29`, `lstd <= 12`, `~protect`) for shaded under-tail/twig loops where interior paper sits darker than the outer margin.
     3. Verify connected components (`scipy.ndimage.label(alpha > 5) == 1`, unless the plate intentionally has a detached element) so zero stray specks survive, and **always inspect a full-resolution Dark Slate + Parchment Stage 0 comparison sheet by eye before encoding any animation**. `border_leak == 0` only checks the outer canvas edge — it does **not** detect sticker paper left inside the canvas.

---

## Stage 1 — Anatomical Regions & `--mask-only` Verification

Reference implementation: `render_full_scene.py` (`save_mask_debug`).

Define all coordinates in native plate space (`1145×1200` for `Pica pica`) and auto-scale proportionally when resizing (`MAX_DIM = 900`, `s = max_dim / max(w, h)`):

| Region / Mask | Role | Mask / Falloff Notes |
|---|---|---|
| **Claw & Stump Pin (`STUMP_PIN_NATIVE`)** | Keeps perched claws and trunk rock-solid | Ellipse `[cx, cy, rx, ry]` with `_smoothstep(0.75, 1.25, pdist)` multiplying movable weights to `0` |
| **Bird Body Silhouette (`BIRD_BODY_POLY`)** | Bounds chest breathing and isolates bird from scenery | Smoothstepped polygon (`blur = 7.0 * s`); subtract `bird_mask * 1.15` from all foliage masks |
| **Head / Neck Pivot (`HEAD_POLY`, `HEAD_PIVOT`)** | Drives alert nod / tilt | Pivots cleanly at neck base with radial gate `_smoothstep(12*s, 55*s, hdist)` |
| **Eye Centre (`EYE_CENTER`, `EYE_RAD`)** | Upper-eyelid blink sweep | Sample median RGB from a ring `1.25 <= edist <= 2.3` around eye specular glint |
| **Folded Wing (`WING_POLY`, `WING_SHOULDER`, `WING_TIP`)** | Shoulder shrug & primary flex | Directional gate along shoulder→tip vector × radial distance × feather blur |
| **Tail Shaft Basis (`TAIL_POLY`, `PIVOT`, `TIP`)** | Unified tail balance-whip | Trace strictly around **all** outer graduated tail rectrices (including lower dark rectrices), staying clear of adjacent branches; compute normalized coordinates `u` (length `0..1`) and `v` (signed cross-shaft width) |
| **Optional Foliage / Twigs (`FOLIAGE_CLUSTERS`)** | Staggered gentle breeze sway | Individual sprig/twig polygons pivoted at stem attachment points (`angle_deg = ±2.4°..3.2°`, distinct `phase` per cluster) |

> Always run `--mask-only` first and inspect `full_scene_mask_debug.png` visually to verify zero overlap between wingtips/tail/foliage and heavy trunk bark before rendering any frames.

### Rigid Extremities Inside Elastic Masks (Beak Tips, Tall Crests & Forked Tails)

- **Failure mode ("mask-edge shear / rubber beak-hook & crest-jelly"):** If `HEAD_POLY` or `TAIL_POLY` stops even a few pixels short of the actual beak tip, tall crest feathers, or forked tail lobes (or hugs them so tightly that the `9 px` mask feathering falls across the engraved strokes), the inner half rotates while the outer tip stays pinned at `0` displacement. On pitch-up or twitch frames, that differential displacement bends a straight beak tip into a drooping hook, ripples tall crest stripes like jelly (e.g. Crested Tit `lophophanes-cristatus`), or curls one lobe of a forked tail.
- **Fix:**
  1. Extend `HEAD_POLY` (and `BODY_POLY` / `TAIL_POLY`) generously **into transparent air (`15–30 px` past the true beak tip, crest apex, and both tail-fork lobes, all the way to `x=0` / `y=0` / `w-1` when near canvas borders)** so the entire rigid structure sits inside the `weight == 1.0` plateau rather than the feathered falloff zone.
  2. On tall-crested birds (`>150 px` from neck pivot to crest tip), widen `head_feather_px` (`16–18 px`), set `crown_lift_px = 0.0` (vertical crown stretch shears tall vertical crest stripes), place `head_pivot` higher in the upper neck, and scale `rot_deg` inversely to lever arm (`~3.5–4.0°` instead of `8°`, with low `singing_pitch_bias = 0.10–0.15`) so linear tip travel stays crisp (`~18–22 px`) without rubbery warping.
  3. Always inspect the `6`-frame head-twitch snap row and peak-beak / peak-tail frames on `qa_sheet.png` at native zoom before signing off.

### Beakless / Occluded-Beak Plate Protocol

Before configuring any beak rig on a plate or variant:

1. **Inspect beak visibility first:** Verify whether a distinct, openable mandible silhouette is actually visible in the illustration. Many plates have the bill buried inside dense facial-disc ruff feathers (e.g. `strix-aluco-2`), turned nearly away from the viewer, or tucked under scapular/breast plumage while sleeping.
2. **Flag immediately — never force a phantom beak:** When no clear openable mandible is visible, **do not** invent a `beak_center` or `gape_poly` (dropping facial feathers creates an artificial dark hole on the cheek). Instead, explicitly flag the spec (`"beak_visible": false`, `"flags": ["no_visible_beak"]`, `"beak_mode": "none"`) so both pre-warp gape darkening and mandible drop warps are completely disabled.
3. **Offer 3 non-beak motion presets to choose from:**
   - **Option A — Vocal Throat & Facial-Disc Hoot Swell:** Audio-synced radial throat/upper-breast puff and subtle feathered facial-disc flare on each syllable, paired with gentle upward head-tilt and silent-gap eye catchlight twinkle.
   - **Option B — Alert Predator Head-Watch & Wing-Shrug:** Expressive listening head-cock/crown-lift, crisp eye-catchlight glance/sparkle, wing-shoulder tuck with scapular feather shiver, and tail balance dip.
   - **Option C — Calm Roost Breathe & Breeze Feather-Ruffle:** Deep slow breast breathing, continuous travelling breeze ripple across mantle/wing/tail feathers (strictly excluding pinned bark/perch), and soft eye gleam.
4. **Never use `beak_mode: "elastic_drop"` with `gape_poly` (prevents black beak marks):**
   - `render_bird_batch.py` paints a `72%`-opacity dark `[32, 20, 18]` patch inside `gape_poly` whenever `ch["beak"] > 0.03`, which leaves artificial black blotches across bills (especially yellow, blue, or pale bills, or bills overlapping plumage — e.g. `anas-rubripes`, `aythya-affinis`, `aythya-nyroca`, `coturnix-coturnix`).
   - Use `"beak_mode": "profile"` **only** when a bird's bill projects cleanly into open transparent air in side profile (on two-bird plates, if the foreground bird's bill overlaps plumage while the companion bird's bill projects cleanly into open air, put the primary `profile` singing head on the open-air bird and move the foreground bird's head to `secondary_birds`).
   - Otherwise set `"beak_mode": "none"` (enforced automatically by `batch_tools.py rig-preflight`).

### Generated Pose Keyframes (Head Turns): Use Stop-Motion Keyframe Snap — No Optical Flow

- **Preferred approach:** When animating discrete AI-generated pose keyframes (such as a `0° → 22.5° → 45° → 67.5° → 90°` owl head turn), **do NOT apply optical flow (`Farneback` / DIS), RBF mesh morphing, or alpha cross-fades** between poses.
- **Why:** Optical flow and cross-fading smear fine engraved feather detail and produce ghosted / double-exposed irises during rotations. Hard **stop-motion keyframe snaps** across tightly aligned, colour-matched keyframes keep the copperplate / lithograph linework sharp while the chest breathing, scapulars, tail, and foliage continue to warp smoothly underneath.
- **Owl eyes rule:** Do **not** draw eyelid blinks on owls (`strix-aluco`, `strix-aluco-2`, etc.); animate only a crisp subtle white catchlight twinkle (`setup_eye_twinkles`) in silent gaps between calls.
- Reference implementation: `option_ht1_snap_keyframes` in `.dev/docs/plate-anim-experiment/owls/render_strix_aluco_2_flow_variants.py`.

### Variant Colour Matching

- When a species has a secondary variant or newly generated keyframes (e.g. `strix-aluco-2` looking slightly green relative to `strix-aluco` Variant 1), match the variant and every aligned keyframe to the species' Variant 1 reference plate in **CIE-Lab colour space** (masked foreground `L`, `a`, `b` mean/std transfer) so all variants for the species share a cohesive tonal balance.
- Save the graded baseline as both `plates/<slug>-2.webp` and the rest state of its animated WebPs.

### Default Animation & Alternative Options

- `Dr_Rose_Pipistrelle/artwork/manifest.json` supports a species-level `default_animation` selector (`primary` or a numbered variant filename such as `strix-aluco-2.webp`), alongside tagged alternative animations in `animated_variants` (`<slug>-<variant>-<tag>.webp`, e.g. `strix-aluco-2-sideprofile.webp` with human-readable `label` and `tag`).
- Use `publish_species_art(..., anim_tag=..., anim_label=..., make_default=True|False)` in `tool/species_data/sync_artwork.py` to promote a specific cleaned plate + animation pair as the species default (Flutter `assets/plates/animated/<slug>.webp` via `bundle_app_art.py`) while keeping alternative animations inspectable side-by-side in the Species Explorer.

---

## Stage 2 — Pre-Warp Micro-Expressions

Apply pixel-level appearance changes **before** spatial warping so expressions deform organically with the bird:

1. **Beak Articulation (`BeakAnimator` / `BirdBatchRig._render_profile_beak`):**
   - Separate tight `UPPER_JAW_POLY` and `LOWER_JAW_POLY` along the mouth split line (`TOMIA`), verified on `head_zoom.png`.
   - **Never use `beak_mode: "profile"` over an opaque background:** If the closed bill overlaps another bird's body (e.g. `sturnus-vulgaris`), a cliff/waterfall (`cinclus-cinclus`), hollow wood (`coloeus-monedula`), a branch (`regulus-regulus`), or is a thin sharply decurved sickle bill (`pyrrhocorax-pyrrhocorax`, `certhia-familiaris`, `certhia-brachydactyla`), erasing the bill punches a visible background hole or shears the curve. Set `"beak_mode": "none"` instead.
   - **Beak-Base Forehead/Chin Crack Fix (`head_seal * proj_gate` — mandatory for all `profile` beaks):**
     * **Failure mode ("beak-base `]` transparent crack"):** Dilating `cut_mask = u_loc ∪ l_loc` with `MaxFilter(5)` pushes the erasure backward into the forehead, cere, lore, and chin. Gating erasure only by radial distance from `hinge` (`d_hinge > 5 px`) fails on medium/large birds because the forehead/chin join sits `20–45 px` above/below `hinge` (`d_hinge >> 18 px`), carving a glowing transparent `]` bracket behind the jaw polygons that opens up whenever the mandibles rotate.
     * **Fix (implemented in `render_bird_batch.py`):**
       1. Morphologically close the jaw union (`beak_closed = binary_closing(u_loc ∪ l_loc, iterations=4)`) so no central split-line sliver survives as a frozen tongue.
       2. Identify solid head plumage outside the closed bill (`raw_head = (alpha > 128) & (~beak_closed) & (proj <= 0.45)`, cleaned with `binary_opening(..., iterations=2)` so 1–3 px stray bill-outline slivers are never mistaken for skull feathers).
       3. Gate `cut_arr` by BOTH **forward beak-axis projection** (`proj_gate = clip((proj - 0.08) / 0.14, 0, 1)`) AND **distance from solid head plumage** (`head_seal = clip((d_head - seal_inner) / seal_span, 0, 1)` where `seal_inner = clamp(0.09 * vlen, 2.2, 5.0)`). That guarantees `prof_body` stays **100% opaque** across the entire forehead/cere/lore/chin join regardless of jaw polygon shape, while erasing cleanly forward of the join to reveal true air between the open tips.
       4. Draw the tucked dark sepia-umber gape cavity (`_build_gape_cavity`, `root` starting `-0.12 * v` behind `hinge`, `pad_deg = ±2.8°`, `alpha_scale = min(1.0, openness * 3.5)`) under both rotated mandibles so zero pinhole appears at the mouth corner.
   - **Mandatory First-Pass Beak Gate (Avoid Reprocessing):** **NEVER** run the slow multi-frame WebP render before verifying every profile beak in `~1 second`:
     1. **Luminance-Guided Dark-Commissure Trace (closed `profile` bills):** Closed painted bills nearly always have a distinct dark painted commissure/tomia line between upper and lower mandibles. **Never** eyeball `hinge`/`tip` solely from the full-plate `plate_grid.png` (which placed `chondestes-grammacus` ~10–13 px too high into the upper mandible, caught face feathers above the culmen, and clipped the lower mandible tip):
        - Before locking `profile` beak coordinates, trace the interior minimum-luminance trough column-by-column across the opaque beak in `<slug>_clean_static.webp` (searching ~25–85% of column height, `>= 2 px` inside culmen/gonys edges) and verify on a `6×` zoomed crop with `5–10 px` grid lines (or one combined `<BATCH>_beak_trace.png` contact sheet).
        - Follow any slight curve along the dark seam using intermediate vertices (`1 px` offset between `upper_jaw_poly` and `lower_jaw_poly`), trace the true **feather base** at forehead/nostril/chin (excluding black lore stripes and white malar bristles), and pad outer culmen/gonys/tip edges by `1–2 px` into transparent air so anti-aliased edge pixels are not left behind.
     2. Run `--mask-only` and `batch_tools.py rig-preflight --batch <BATCH>`, then read **both** `<BATCH>_head_zooms_*.png` and `<BATCH>_beak_gate.png` for EVERY `profile` bird by eye (never rely only on automated `PASS`):
        - `hinge` must sit right at the painted mouth corner / gape base — **never** back on the eye (`hinge_on_eye`) or 15–30 px back in cheek/plumage.
        - `hinge -> tip` (`TOMIA` line) must bisect the bill so **solid painted bill pixels** sit on both sides (`upper_jaw_poly` strictly above the split line, `lower_jaw_poly` strictly below it — never splitting along the chin/throat or bottom bill edge so cheek/throat feathers move).
        - `tip` must reach the outermost painted bill pixel (avoid `tip_past` stopping short on long heron/stork/tern bills), and convex non-intersecting `head_poly` must extend `15–30 px` into air past bill tips.
        - On curved or hooked tips (e.g., eagles, glossy ibis), either keep the tip unsplit inside `upper_jaw_poly` or switch to `beak_mode: "none"` instead of slicing vertically through the hook.
     3. Check `<BATCH>_beak_gate.png` (`BirdBatchRig(spec, clean_nat)._render_profile_beak(1.0)` composited over **bright magenta (`#FF00DC`)** and **parchment (`#F4EFE4`)** at `2–3×` zoom, generated automatically by `rig-preflight` in `< 1 s`) by eye — confirm **zero** magenta crack at forehead/cere/lore/chin, **zero** background hole punched behind the bill, **zero** frozen inner sliver on already-open bills, and solid full-thickness mandibles. Fix any jaw polygon or switch to `beak_mode: "none"` right there *before* rendering any multi-frame animation!
   - Rotate mandibles in native plate space (`render_full_frame(beak)`) and resize to target dimensions before the warp step.
2. **Upper-Eyelid Blink (`eye_mask`):**
   - On small passeres (like `Pica pica`), sweep a soft horizontal eyelid boundary downward (`lid_drop_y = cy + (-0.65 + 1.45 * blink) * ry`) across `eye_mask`, blending toward the sampled surrounding dark plumage `lid_rgb`.
   - On large-eyed species (owls in `render_owls_full.py`), sample real upper-orbital plumage texture strictly **above** the eye socket (`y_src = cy - 1.28 * ry - 0.30 * abs(yy - cy)`), rejecting pitch-black brow stripes (`luma < 68`) and bright iris hues (`r - b > 40 & r > 145`) toward `lid_rgb`, and darken the advancing lower edge (`exp(-((yy - lid_drop_y) / (1.5 * s))^2)`) by `0.42 * blink` so eyelids show natural feather grain and a crisp lid crease.
3. **Iridescent Sheen Wave (`irid_mask`):**
   - Gate existing chromatic plumage pixels inside the folded wing and tail (`sat > 8..26`, `luma < 105..155`, `alpha > 180`).
   - Pass a soft Gaussian light band (`exp(-0.5 * ((u - band_pos) / 0.25)^2)`) during wing/tail motion, gently boosting green/violet channels (`+14% R, +28% G, +22% B`) rather than painting artificial highlights on neutral black feathers.

---

## Stage 3 — Unified Premultiplied-RGBA Elastic Warp

Reference implementation: `FullSceneRig.render_frame` in `.dev/docs/plate-anim-experiment/tail/render_full_scene.py`.

1. **Premultiply before warping:** Convert RGBA to `[R * A, G * A, B * A, A]` (`float32`).
2. **Accumulate all forward displacement fields into one `(dx, dy)` pair:**
   - **Chest breathing:** Gaussian radial expansion (`scale = 0.016`) + subtle lift (`-3.2 * s` px) inside `bird_mask * claw_free`.
   - **Head nod:** Rotation `±2.4°` around `HEAD_PIVOT` masked by `head_weight`.
   - **Wing shrug:** Slight upward-back shoulder rotation (`+2.2°` + `(-4.5 * s)` px y-shift) along `WING_POLY`.
   - **Hybrid Tail Balance-Whip:** Combines cohesive pivot curl (`+3.4° * tail_amp`, upward-left away from stump) with a distal S-wave follow-through (`5.0 * s * tail_amp * (u ** 1.65) * sin(2*pi*1.4*t - 2.4*u + 0.5)`) so the tail feels light and springy rather than rubbery or plank-stiff.
   - **Foliage Sway (`with_foliage=True`, Default):** Add per-cluster small sinusoidal rotation (`setup_foliage_clusters` + `add_foliage_warp`) around each stem pivot, keeping `claw_free` and `bird_mask` excluded and expanding polygon bounds cleanly into transparent paper so no leaf tip is clipped. Use this whenever a plate contains oak leaves, ivy, acorns, or outer twigs.
   - **Large-Eyed Owls — Catchlight Twinkle Instead of Eyelids (`setup_eye_twinkles` + `apply_eye_twinkles`):** Do **not** draw or pull flat eyelids down over large owl eyes — painted lids smear against ringed/feathered brows. Instead, anchor `(hl_x, hl_y)` strictly inside the pupil/iris interior (`inner_edist <= 1.0` within `0.56 * rx/ry` so bright white brow rings are never sampled), then animate a gentle catchlight scale/brightness pulse (`1.0 + 0.65 * tw`), subtle micro-glance shift, and warm iris gleam. Keep flat blinks only for tiny dark bead eyes (e.g. `Pica pica`).
3. **2-step Fixed-Point Inversion & Sampling:**
   ```python
   sx, sy = xx - dx, yy - dy
   for _ in range(2):
       sx_c = np.clip(sx, 0.0, w - 1.0)
       sy_c = np.clip(sy, 0.0, h - 1.0)
       dx_s = map_coordinates(dx, [sy_c, sx_c], order=1, mode="nearest")
       dy_s = map_coordinates(dy, [sy_c, sx_c], order=1, mode="nearest")
       sx, sy = xx - dx_s, yy - dy_s
   # Sample premultiplied channels with order=1, mode="constant", cval=0.0, then un-premultiply
   ```

---

## Stage 4 — Loop Choreography (`2.4 s` / `40` Frames @ `60 ms`)

**Choose a movement that reads at plate size.** In the approved Blue Tit and Wren pilots, a small bird snaps its head round, then holds the new pose. Vary the direction, timing and length of the hold to suit the individual bird and its perch; constant jitter loses the effect. Exaggerate a characteristic gesture, as with a bat’s wing stroke, rather than speeding up the whole plate. Leave the eyes alone unless a lid has been checked against the eyeball throughout the movement.

The Tawny Owl’s stylised half-turn is one owl’s gesture, not a template. Owls can turn their heads up to about 270°, not a full revolution; for another plate, a small tilt followed by a long watch may read better. Keep the clean static cut-out alongside each animation. Ask Ed before starting another batch or spending tokens on generated poses.

Tie secondary motions around a natural primary beat so limbs react to each other organically:

- **`0.00–0.24 s`:** Quiet settle / baseline chest inhale.
- **`0.24–1.08 s`:** **3-syllable chatter call + head nod + wing shrug + tail balance-whip** (plus optional iridescent sheen sweep).
- **`1.08–1.50 s`:** Wing and tail glide smoothly back to rest.
- **`1.50–1.76 s`:** Crisp eye catchlight twinkle (`setup_eye_twinkles` / `apply_eye_twinkles` for owls) or tiny dark-eye blink (`sin(pi * u) ** 1.6` for passerines) followed by calm baseline settle at `2.40 s`.
- **Two comparable presets:**
  - **Bird Only (`with_foliage=False`):** Use when plates sit edge-to-edge in a tight collage and foliage must stay stationary.
  - **Bird + Foliage (`with_foliage=True`, Default for Standalone Plates):** Use for `Pica pica` (`09_slot1_full_scene_foliage.webp`), owls, and hero plates where swaying leaves/twigs bring the whole botanical illustration to life while the perch trunk/claws stay locked.

### Slot 1 Audio-Synced Timing (Preferred for Singing/Calling Species)

Reference implementation: `.dev/docs/plate-anim-experiment/tail/render_slot1_audio_sync.py`.

1. **Locate the species' Slot 1 clip:**
   - Look up the species in `data/raw/audio_v2/<class>/<order>/<family>/<slug>/metadata.json` and read the `winners` entry with `slot == 1` → `processed_path` (e.g. `processed/XC*_slot1_*.m4a`, honouring any `slot1` override recorded via `tool/species_data/explore_db.py`).
2. **Extract the vocalisation envelope:**
   - Run `extract_openness_curve(audio_path, fps=15, low_hz=300.0, high_hz=5000.0)` from `.dev/docs/plate-anim-experiment/owls/audio_env.py` to obtain the per-frame `[0.0..1.0]` beak openness curve and exact audio clip length `total_ms`.
3. **Lock WebP timing to the exact audio duration:**
   - Assign `step_ms = total_ms // n_frames` across all `n_frames` and add the remainder `total_ms - step_ms * n_frames` to the final frame (`assert sum(durations) == total_ms`) so audio playback and beak movement never drift apart on repeats.
4. **Drive coupled full-body choreography from `beak_curve`:**
   - `beak`: `float(beak_curve[i])` quantized cleanly (`round(b * 20) / 20.0`, noise floor `< 0.03 -> 0.0`).
   - `call_drive` follower: smooth asymmetric envelope (`0.65 * b + 0.35 * follower` on attack, `0.12 * b + 0.88 * follower` on release) so head, wing, and tail react naturally to syllables and settle smoothly in silences.
   - Coupled channels: `head_deg = 2.6 * follower + 0.35 * sin(2*pi*2*t/T)`, `wing = min(1.0, 0.85 * follower)`, and `tail_amp = min(1.0, 0.95 * follower)`.
   - Silent-gap blinks & seamless background loops: place crisp `0.24 s` upper-eyelid blinks (`sin(pi * u) ** 1.6`) inside silent gaps between vocalisations, and set chest breathing (`3` full cycles) and optional foliage sway (`2` full cycles) to integer multiples of `total_s` (`T`).
5. **Worked example (`Pica pica` Slot 1):**
   - Clip: `data/raw/audio_v2/aves/passeriformes/corvidae/pica-pica/processed/XC1039731_slot1_song_DE.m4a` (`6696 ms`, `100` frames @ `15 fps`: `99 × 66 ms + 162 ms = 6696 ms`, `4` detected bursts at `0.55–1.20 s`, `3.65–3.95 s`, `4.80–5.05 s`, and `6.05–6.40 s`, blinks placed in the gaps at `2.25 s` & `5.45 s`).

---

## Stage 5 — Visual QA & Production Bundle Tuning

1. **Automated assertions on every frame:**
   - `check_border_leak(rest, frame) == 0` (zero pixels pushed outside canvas edge).
   - Zero pixels in cleaned-out foxing coordinates across all frames.
2. **Diff Heatmap Sheet (`full_scene_qa_sheet.png`):**
   - Render `rest (checkerboard) | peak call (dark slate) | blink zoom (dark slate) | |peak - rest| × 4.5 heatmap`.
   - Verify the trunk, perched claws, and (for Bird Only) leaves/twigs remain solid black (`0` diff) in the heatmap, and zero halo outlines appear on Dark Slate.
3. **WebP inspection:** Run `/usr/local/bin/webpmux -info <file.webp>` to verify `animation transparency`, frame count, and exact total loop duration (`assert sum(durations) == total_ms`).
4. **Dual Output & Raw Archive Storage (`data/raw/artwork/Dr_Rose_Pipistrelle/artwork/`):**
   - Every processed species MUST publish **two** matching artifacts into `data/raw/artwork/Dr_Rose_Pipistrelle/artwork/`:
     1. **`1×` cleaned static plate** (`plates/<taxon>/<slug>.webp` or `.png` cutouts): always save the de-haloed/cleaned static baseline (`clean_nat`, lossless or `quality=92` WebP) alongside the animation so clean-up fixes (halo removal, foxing cleanup) are never lost between static and animated views.
     2. **`1×` animated WebP** (`animated/<taxon>/<slug>.webp`): the transparent Slot 1 audio-synced (or bat flight) loop.
   - Use `publish_species_art(raw_dir, slug, static_path_or_bytes=..., anim_path=..., common=..., sci=..., taxon=..., variant=None)` in `tool/species_data/sync_artwork.py` (passing `variant=2`, `variant=3`, etc. for numbered variant plates `<slug>-2.webp`, `<slug>-3.webp`), or run `python3 tool/species_data/sync_artwork.py --local-only`, which:
     - preserves published cleaned birds (`pica-pica`, owls, and numbered variants) alongside the 21 primary + 6 variant bat plates in `Dr_Rose_Pipistrelle/artwork/plates/{birds,bats}/` (plus `plates/perches/` placeholder) and `Dr_Rose_Pipistrelle/artwork/animated/{birds,bats}/`;
     - updates `data/raw/artwork/Dr_Rose_Pipistrelle/artwork/species_meta.json` and `data/raw/artwork/Dr_Rose_Pipistrelle/artwork/manifest.json`; and
     - refreshes `data/raw/artwork/manifest.json` and `data/raw/manifest.json` (`sources["dr_rose_pipistrelle_bats"]`).
5. **App Bundling Size Guidance:**
   - Preview renders at `859×900`, `40` frames (`60 ms`), `quality=82` weigh ~`3.3 MB` (Bird Only) to `4.2 MB` (Bird + Foliage) because moving body/wing/foliage regions defeat WebP inter-frame delta compression; full `6.7 s` audio-synced `733×768` (`100` frames @ `15 fps`, `quality=80`) renders weigh `7.03 MiB` (`08_slot1_full_bird_only.webp`) to `8.41 MiB` (`09_slot1_full_scene_foliage.webp`).
   - For shipping many species in Flutter (`assets/plates/animated/<slug>.webp`), note that `OrganicAnimatedPlate` already shows the **full-resolution static plate** while resting between pauses — so encoding the animated loop at `max_dim = 640–768 px`, run-length collapsing consecutive silent-gap rest frames (`beak == 0` / freezing subtle rest sway in long silences) into single longer-duration hold frames, and tuning `quality = 78–80`, `method = 6` cuts long `6–9 s` audio-synced payloads dramatically (`~1.2–2.0 MB` for full-bird motion, or `~280–450 KB` for beak-only birds).

---

## Low-Token Hybrid Batch Workflow (`batch_tools.py`)

Stage 0 uses Nano Banana (`image-generator`) matte extraction (`nb-stage0`); everything from matte alignment onward runs locally in `.dev/docs/plate-anim-experiment/birds/batch_tools.py` (`/Users/ed/.pyenv/shims/python3`), capping visual reads at compact contact-sheet PNGs:

1. **Plate Inventory (`plate-sheet` → Sheet 1 of 4):**
   - Run `python3 .../batch_tools.py plate-sheet --batch <BATCH>` to print sizes, edge padding, and audio durations plus stitch `<BATCH>_plate_sheet.png`. Read **only** that 1 combined sheet to trace masks/rigs.
2. **Stage 0 Nano Banana Cutout & Audit (`nb-stage0` -> `stage0-check` -> HD Dark Slate `2×2` Sheets):**
   - Generate `#FF00FF` chroma-key cutouts with `image-generator`, convert them with `python3 .../batch_tools.py nb-stage0 --item <slug>=<jpg> ...` (which transfers only the affine-aligned matte onto untouched `source.png` RGB and records `"cutout_method": "nano_banana"`), then run `python3 .../batch_tools.py stage0-check --batch <BATCH>`. Python locally checks `pale_rim_px == 0`, `components == 1`, edge padding, interior low-alpha pinhole bounding boxes, and bright outer `paper_blobs`, and writes HD `2×2` Dark Slate (`#1e242b`) sheets (`<BATCH>_stage0_slate_1.png`, `<BATCH>_stage0_slate_2.png` at `720 px` per bird). **Always re-inspect the affected HD Dark Slate sheet after any Stage 0 edit** — never rely on stdout alone.
3. **Rig Preflight & Beak Gate (`rig-preflight`):**
   - First trace closed `profile` beaks via the dark-commissure interior minimum-luminance check on `<slug>_clean_static.webp` (`6×` zoomed crop), verify every `tail_poly` encloses the full `alpha > 80` tail-tip pixel on `<BATCH>_masks_*.png` so long tails never kink mid-feather, remember `pin` is `[cx, cy, r_in, r_out]` (not `[x0, x1, y0, y1]`), and target `tail_tip_peak_px >= 14.0` so the full render assertion passes on the first try. After `write_<batch>_rigs.py` and `--mask-only`, run `python3 .../batch_tools.py rig-preflight --batch <BATCH>`. Python locally validates `eye_lid_mode == "none"`, generous `head_poly` margins, detached pixels past profile beak tips, and sampled extrema `border_leak == 0` / `head_peak_px >= 8.0` / `tail_tip_peak_px >= 8.0`, and writes **1** combined `<BATCH>_beak_gate.png` (Magenta + Parchment) plus HD `2×2` mask sheets (`<BATCH>_masks_1/2.png`).
4. **Render, HD QA (`qa-check` → HD Dark Slate `2×2` QA Sheets) & Preview:**
   - Render with `render_bird_batch.py --batch <BATCH> --max-dim 768 --fps 15 --quality 80 --method 4 --no-preview`.
   - Run `python3 .../batch_tools.py qa-check --batch <BATCH>` to validate all WebPs via `/usr/local/bin/webpmux -info`, print the Markdown summary table, and write HD `2×2` Dark Slate QA sheets (`<BATCH>_qa_slate_1.png`, `<BATCH>_qa_slate_2.png`) showing peak Dark Slate frames + `diffx4.5` heatmaps at high clarity.
   - Stage in `preview.html` via `python3 .../batch_tools.py preview --batch <BATCH> --title "<TITLE>" --status review` (adds `?v=<mtime>` cache-busters and verifies `missing=0`).
5. **Approve & Bundle (`approve`) + Cutout Ledger (`cutout-status`):**
   - Once Ed approves, run `python3 .../batch_tools.py approve --batch <BATCH> --title "<TITLE>"` to publish to `Dr_Rose_Pipistrelle` (automatically propagating `cutout_method` into `species_meta.json` & `manifest.json`), run `sync_artwork.py --local-only`, run `bundle_app_art.py`, re-verify bundled WebPs via `webpmux -info`, mark `batches.json` `"approved"`, and update `preview.html` to `#3d5a45`.
   - Use `python3 .../batch_tools.py cutout-status` to inspect `"nano_banana"` vs `"local_python"` counts across `batches.json` and `species_meta.json`.
6. **Hard PNG Read & Thread Hygiene Rules:**
   - **Never load individual per-species PNGs** (`plate_grid.png`, `mask_debug.png`, `head_zoom.png`, `compare_*.png`, `zoom_*.png`, `qa_sheet.png`) during a normal batch unless `batch_tools.py` or a contact sheet flags a specific species.
   - **One fresh chat per batch**, and **start a new thread for any targeted single-species repairs** so accumulated batch images are not re-sent across turns.

---

## Related Scripts & Docs
- Prototype scripts & preview gallery: [render_slot1_audio_sync.py](file:///Users/ed/@git_projects/birdsongs-updates/.dev/docs/plate-anim-experiment/tail/render_slot1_audio_sync.py), [render_full_scene.py](file:///Users/ed/@git_projects/birdsongs-updates/.dev/docs/plate-anim-experiment/tail/render_full_scene.py), [render_tail_experiments.py](file:///Users/ed/@git_projects/birdsongs-updates/.dev/docs/plate-anim-experiment/tail/render_tail_experiments.py), [animate_plate.py](file:///Users/ed/@git_projects/birdsongs-updates/.dev/docs/plate-anim-experiment/animate_plate.py), [tail/preview.html](file:///Users/ed/@git_projects/birdsongs-updates/.dev/docs/plate-anim-experiment/tail/preview.html).
- Broader pipeline & Flutter app integration: [plate-animations.md](plate-animations.md).
