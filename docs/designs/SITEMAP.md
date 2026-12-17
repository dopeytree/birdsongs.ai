# EGM Design Specifications (`docs/designs/`)

Index of approved Elephant-Goldfish Model (EGM) design specifications for `birdsongs.ai`, plus links to pre-EGM project documentation.

- **Scratch artifacts (`.dev/docs/`):** Gitignored working folder for in-progress `concepts_brief.md`, `design_draft.md`, and Goldfish review reports (`*_report.md`) prior to approval.
- **Approved specs (`docs/designs/<feature>.md`):** Committed here only after Goldfish review resolution and Ed's explicit approval.
- **Project context skill:** [birdsongs_elephant/SKILL.md](../../_agents/skills/birdsongs_elephant/SKILL.md) loads the app's visual rules, architecture, and traps for Elephant sessions.

## Active & Planned EGM Design Specs

No standalone EGM specifications have been saved under `docs/designs/` yet.

| Spec | Status | Summary |
| :--- | :--- | :--- |
| — | — | Ready for the first `/egm:egm-draft` specification. |

### Upcoming Design Candidates

From [updates-roadmap.md](../updates-roadmap.md) and [flutter-refactor.md](../flutter-refactor.md):

1. **Garden Almanac (Milestone 3):** `lib/native/station_almanac.dart` and `StationAlmanacDialog` (overnight passage / nocmig, migrant phenology, dawn chorus onset).
2. **Ear-Training & 1-Hour Birdwatch Enhancements (Milestone 4):** `song_cues.dart`, `ear_training_dialog.dart`, and 1hr Birdwatch updates.
3. **Codex App Cutover:** Wiring the Flutter client to `/api/catalog`, `/api/species/{sci}/card`, `/api/search`, `/audio/{id}.m4a`, and `/pack/manifest.json` offline packs.
4. **Large-File Refactors:** Splitting `walk_map.dart`, `native_plate.dart`, `bird_card.dart`, `settings_screen.dart`, and `codex_screen.dart`.

## Pre-EGM Reference Documentation

Open only what the task needs (see [cost.md](../cost.md)).

| Document | Covers |
| :--- | :--- |
| [flutter-refactor.md](../flutter-refactor.md) | Current architecture, recent changes, and next steps |
| [decisions.md](../decisions.md) | What Ed approved and rejected, including visual rules |
| [how-we-work.md](../how-we-work.md) | Build workflow, Dart/Flutter traps, versions, and git rules |
| [code-map.md](../code-map.md) | File inventory and approximate line counts across `lib/` and `server/` |
| [updates-roadmap.md](../updates-roadmap.md) | 4-milestone phased roadmap on the `updates` branch |
| [map.md](../map.md) | Vector-tile map layers, pins, contours, landmarks, and performance notes |
| [plate-animations.md](../plate-animations.md) | Animated WebP plate generation (Python elastic warp & image-gen), bundling, and runtime pauses |
| [full-plate-animation-guide.md](../full-plate-animation-guide.md) | Full-plate bird animation recipe (halo/foxing cleanup, blink, sheen, tail whip & foliage sway) |
| [data-sources.md](../data-sources.md) | External APIs, licences, measured timings, and dead ends |
| [testflight.md](../testflight.md) | `DEV_TOOLS` / `SHOW_GBIF_BIRD_DATA` flags, TestFlight config, and diagnostics |
| [remote-station-filtering.md](../remote-station-filtering.md) | Multi-mic / multi-model deduplication and bat-vs-bird weighting |
| [ecological-and-educational-research.md](../ecological-and-educational-research.md) | Ecology exports, BNG/BCT policy, and education research |
| [birdwatch/01](../birdwatch/01-rspb-big-garden-birdwatch-and-app-landscape.md) | RSPB Big Garden Birdwatch and app landscape |
| [birdwatch/02](../birdwatch/02-meditative-sit-spot-and-wellbeing.md) | 1-hour sit-spot wellbeing and UX principles |
| [birdwatch/03](../birdwatch/03-scientific-survey-protocol-and-data-sharing.md) | Scientific survey protocol and data-sharing standards |
| [birdwatch/04](../birdwatch/04-product-blueprint-for-birdsongs-ai.md) | Product blueprint for `1hr Bird Watch` |
| [server/codex/README.md](../../server/codex/README.md) | Self-hosted Unraid Codex harvester, `/review` UI, QA, and offline packs |
| [cost.md](../cost.md) | Token-cost discipline and agent/model selection |
| [dev-tools.md](../dev-tools.md) | Local coding tools (`opencode`, `mtplx`, etc.) on Ed's Mac |
| [site-copy.md](../site-copy.md) | Current and earlier Astro splash-page copy |

## EGM Workflow & Harness Notes

- **Core loop:** `/egm:egm-brainstorm` → `/egm:egm-draft` → `/egm:egm-review` → `/egm:egm-resolve` → Ed's approval → implement → `/egm:egm-drift-report`.
- **Small changes:** use `/egm:egm-lite` for bug fixes, minor refactors, and focused spec updates to avoid spawning a full review swarm unnecessarily.
- **Antigravity (`agy`) harness behaviour:** plugin-bundled personas in `agents/*.md` lack nested `invoke_subagent` and `write_file` tools, so run Goldfish reviewers directly in parallel from the root agent (rather than via `egm-synthesizer`), and run `/egm:egm-bootstrap` sequentially on targeted folders (for example `lib/native/`) if generating directory contracts.
