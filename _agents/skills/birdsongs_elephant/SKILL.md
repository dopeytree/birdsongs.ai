---
name: birdsongs-elephant
description: Load birdsongs.ai architecture, visual rules, engineering traps, and documentation index for Elephant-Goldfish Model (EGM) brainstorming, drafting, and design sessions.
---

# `birdsongs.ai` Elephant Context

Load this skill when acting as the **Elephant** (brainstorming, drafting, or planning changes in `birdsongs.ai`). Open only the task-specific docs listed below to keep token costs down.

## Project Overview

- **App:** `birdsongs.ai`, a Flutter/Dart bird-observation and natural-history plate app (macOS first, iOS TestFlight).
- **Companion stacks:** self-hosted Docker/Unraid Codex backend (`server/codex/`) and Astro splash site (`site/`).
- **Owner & designer:** Ed. Replies in plain British English.

## Non-Negotiable Visual & Product Rules

Read [CLAUDE.md](../../../CLAUDE.md) and [decisions.md](../../../docs/decisions.md) before proposing any visual or UX change:

- **Vintage natural-history look:** paper (`paper`, `paperDeep`), sepia ink, `IM Fell English` serif, engraved plates. Never modern or cartoon.
- **Monochrome `ink` palette:** use black `ink` for standard controls, text, active states, chips, icons, export dialogs, period switchers, and delete/ignore actions. Never use `madder` orange/red on standard UI controls.
- **`heartRed` strictly reserved:** use `heartRed` (`0xFFC82820`) only for heart icons (Field Notes / Heard by me) and live recording indicators.
- **Close buttons:** always use a top-right `✕` (`Symbols.close`) icon button instead of `"Close"` or `"Done"` text buttons.
- **Icon-first minimalism:** prefer crisp monochrome icons with tooltips over text labels wherever the icon is clear.
- **Faithful port & approval gates:** never remove a function or design choice; ask Ed before large, visual, or architectural decisions, and check [decisions.md](../../../docs/decisions.md) so rejected ideas are not retried.

## Architecture & Key Paths

Full file index: [code-map.md](../../../docs/code-map.md).

- `lib/native/` — Plate canvas, collage view/layout, vector-tile `walk_map.dart`, `bird_card.dart`, `sonograph_screen.dart`, `codex_screen.dart`, remote station feed/archive/filter, and `walk_summary_sheet.dart`.
- `lib/engine/` — Audio listening (`listen_engine.dart`, `classifier.dart`, `silero_vad.dart` human-voice privacy filter), model catalogue/updates, `geo_advisor.dart`, `weather.dart`, and `species_notifier.dart`.
- `lib/store/` — `detection_store.dart`, `journal_store.dart` (Field Notes lifetime list), `codex_curation.dart`, `icloud_sync.dart`, `ecological_export.dart`, and `app_diagnostics.dart`.
- `lib/ui/` — Home shell, `settings_screen.dart`, `onboarding_screen.dart`, `paper_surface.dart`, and `bird_watch_screen.dart`.
- `lib/config/release_flags.dart` — Compile-time `DEV_TOOLS` (`kDevTools`) and `SHOW_GBIF_BIRD_DATA` (`kShowGbifBirdData`), both `false` by default for release/TestFlight builds.
- `packages/plate_share/` — iOS/macOS Swift plugin for PNG/text share, AVFoundation AAC 128 kbps `.m4a` encoding, and iCloud Drive access.
- `server/codex/` — Self-hosted Unraid Docker harvester, `/review` UI, BioCLIP visual QA, `int8` semantic embeddings, and offline packs.
- `site/` — Astro splash page (`https://birdsongs.ai/`) and `/privacy` page.

## Engineering Traps & Verification

Full rules: [how-we-work.md](../../../docs/how-we-work.md).

- **Always run both `flutter analyze` and `flutter test`** before declaring work complete; the analyzer alone has missed real compile errors.
- **Map & rendering traps:** never use `const StrokePattern.dashed(...)` on `flutter_map` 8.3; use `ui.Path` rather than `latlong2`'s `Path`; cut dashed polygon edges to the viewport (`clipLine`, `_edgeLines`).
- **Isolates, errors & formatting:** call `Isolate.run` from top-level functions only (never closures inside widget async methods); never swallow errors (`catch (_) {}`); never run `dart format` across whole large files; wrap macOS text fields in `TextFieldTapRegion`.
- **Platform & git rules:** `ios/`, `macos/`, and `android/` are gitignored; do not run iPhone builds unless Ed asks. Keep `/Users/ed/birdsongs.ai` on `codex`/`main` and work on feature branches in sibling git worktrees (e.g. `/Users/ed/birdsongs-updates`). Never commit secrets, `.env`, signing files, `.agents/`, `.harness/`, `.dev/`, `build-log.txt`, or user data.

## Documentation Map

Start with [SITEMAP.md](../../../docs/designs/SITEMAP.md) for EGM specifications, then open only what the current task needs (per [cost.md](../../../docs/cost.md)):

- **Always start with:** [flutter-refactor.md](../../../docs/flutter-refactor.md), [decisions.md](../../../docs/decisions.md), [how-we-work.md](../../../docs/how-we-work.md)
- **Structure & roadmap:** [code-map.md](../../../docs/code-map.md), [updates-roadmap.md](../../../docs/updates-roadmap.md), [cost.md](../../../docs/cost.md)
- **Feature & domain docs:** [map.md](../../../docs/map.md), [data-sources.md](../../../docs/data-sources.md), [testflight.md](../../../docs/testflight.md), [remote-station-filtering.md](../../../docs/remote-station-filtering.md), [ecological-and-educational-research.md](../../../docs/ecological-and-educational-research.md), [server/codex/README.md](../../../server/codex/README.md)
- **1hr Birdwatch research (`docs/birdwatch/`):** [01](../../../docs/birdwatch/01-rspb-big-garden-birdwatch-and-app-landscape.md), [02](../../../docs/birdwatch/02-meditative-sit-spot-and-wellbeing.md), [03](../../../docs/birdwatch/03-scientific-survey-protocol-and-data-sharing.md), [04](../../../docs/birdwatch/04-product-blueprint-for-birdsongs-ai.md)
- **Tooling & copy:** [dev-tools.md](../../../docs/dev-tools.md), [site-copy.md](../../../docs/site-copy.md)

## EGM Workflow & Cost Discipline

- **Small changes, refactors, or bug fixes:** prefer `/egm:egm-lite` instead of a full multi-stage review swarm.
- **New features or architectural shifts:** `/egm:egm-brainstorm` → `/egm:egm-draft` → `/egm:egm-review` → `/egm:egm-resolve` → human approval from Ed → implement → `/egm:egm-drift-report`.
- **Artifact locations:** scratch briefs, drafts, and review reports go in `.dev/docs` (gitignored); approved specs live in `docs/designs/<feature>.md` and are indexed in [SITEMAP.md](../../../docs/designs/SITEMAP.md).
