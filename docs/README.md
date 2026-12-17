# Docs: which file holds what

Read `flutter-refactor.md` first (short). Then open only the one the task
needs: every file read costs tokens.

| File | Holds | Open it when |
|---|---|---|
| `flutter-refactor.md` | Current architecture, recent changes, and next steps | Every session |
| `designs/SITEMAP.md` | EGM design specifications index, workflow notes, and links to pre-EGM docs | Starting an EGM brainstorm, draft, review, or drift check |
| `testflight.md` | Compile-time feature flags, iOS TestFlight config, privacy policy, and anonymised diagnostics | TestFlight builds or toggling dev/GBIF flags |
| `how-we-work.md` | Ed's rules, builds, versions, the traps that have bitten | Before changing code |
| `cost.md` | Keeping sessions cheap: which model and which agent does what | Before a long or multi-part task |
| `code-map.md` | Which file holds what, and how big it is | Looking for something |
| `map.md` | Everything built on the map and how it works | Map work |
| `plate-animations.md` | Bat & bird animated WebP pipeline, rig schemas, runtime pauses, and QA | Adding or tuning animated plates |
| `tts-voice.md` | Offline Phonon 31m TTS, Laura voice weights, Core ML setup, onboarding/notice download, and future STT Q&A | Working on spoken bird cards or voice Q&A |
| `full-plate-animation-guide.md` | Step-by-step recipe for full-bird choreography, blinks, tail whip, halo/foxing cleanup & foliage sway | Recreating full-scene bird animations |
| `data-sources.md` | Every outside source: endpoint, licence, what was measured, dead ends | Adding or checking data |
| `remote-station-filtering.md` | Bird/bat survey research, competitor apps, multi-mic & bat filtering plan | Remote station filtering work |
| `ecological-and-educational-research.md` | Ecology, BNG/BCT policy, charity exports, schools & learning data research | Policy, science, exports or education features |
| `birdwatch/` (`01`–`04`) | RSPB Big Garden Birdwatch app landscape, meditative sit-spot wellbeing studies, scientific protocols, and 1hr Watch product blueprint | Big Garden Birdwatch / Sit-Spot survey design |
| `updates-roadmap.md` | 4-milestone phased implementation roadmap across chats | Continuing `updates` milestones |
| `decisions.md` | What Ed approved and rejected, in his words | Any visual or design choice |
| `server/codex/README.md` | Self-hosted Unraid Codex harvester, `/review` UI, BioCLIP QA, embeddings & offline packs | Codex backend or app cutover |
| `dev-tools.md` | opencode, Grok, mtplx, OMO on Ed's Mac: what's installed, a proposed mixed setup | Setting up other coding tools |
| `site/` | Astro splash page, shots, GitHub Pages workflow | Web page work |
| `site-copy.md` | The splash page's wording, current and earlier | Changing the page's words |
| `upstream-whole-plate-blend.md` | Archived patch note from the retired web plate | Historical reference only |

Agents are in `.claude/agents/`, project skills in `.claude/skills/`
(their `README.md` also lists the plugin skills we use).
