# RSPB Big Garden Birdwatch & the App Landscape

**Short answer:** No third-party app has direct API integration to submit counts into the **RSPB Big Garden Birdwatch**. The RSPB does not expose a public developer API for Big Garden Birdwatch submissions — official counts go in through the [RSPB Big Garden Birdwatch portal](https://www.rspb.org.uk/whats-happening/big-garden-birdwatch) web form or posted paper tally sheets during the late-January survey weekend (while the RSPB ArcGIS Open Data Portal publishes spatial conservation boundaries rather than Birdwatch submission endpoints).

However, participants widely use companion identification and citizen-science apps *during* their hour — and there is a clear gap for a **calm, stationary, scientifically structured 1-hour garden listening companion**.

---

## 1. Apps & Platforms Used Around Garden Bird Surveys

| App / Platform | Direct RSPB Submission? | Role During a 1-Hour Survey | Audio / AI Support | Data Export / Open Sharing |
|---|---|---|---|---|
| **RSPB Big Garden Birdwatch Portal** | Official portal | Official late-January web form & downloadable paper pack | None built in | Aggregate annual UK trend reports; no public third-party submission API |
| **RSPB eGuide to British Birds** | No | Offline UK field guide for visual & call lookup | Curated reference calls | None |
| **Merlin Bird ID** (Cornell Lab) | No | Widely used as a live Sound ID & Photo ID spotting aid | Real-time Sound ID; flags species heard | Saves personal Sound ID recordings & eBird links; no simultaneous peak tally |
| **BTO BirdTrack** | No (joint partner) | UK/Ireland *Complete Lists* and timed stationary point counts | Manual entry (no live AI listener) | Feeds **BTO, RSPB, County Recorders & NBN Atlas**; high scientific credibility |
| **BTO Garden BirdWatch (GBW)** | No | Ongoing weekly year-round garden monitoring (birds, mammals, butterflies) | Manual entry | Feeds long-term BTO garden ecology research (paid/member scheme) |
| **eBird** (Cornell Lab) | No | Global *Stationary Count* checklist (`1 hr`, fixed point, species counts) | Integrates with Merlin | Public **eBird API** & bulk scientific download; standard CSV Record Format |
| **ChirpOMatic** | No | Simple tap-to-record regional audio ID, popular with casual garden watchers | Short-clip classifier | Personal device archive |
| **BirdNET / BirdWeather** | No | Continuous soundscape monitoring (phone app or 24/7 PUC hardware stations) | BirdNET neural network | BirdWeather open station map & API; individual hit counts rather than RSPB peak tally |
| **Birda** | No | Social/gamified life-listing, photo challenges, and backyard bioblitzes | Manual + community verification | Social feed; badge/streak-heavy |
| **Dawn Chorus** (BIOTOPIA / art-science) | No | Seasonal early-morning soundscape recording & global sound map | Passive WAV upload + BirdNET tags | Shared public map during seasonal campaigns |
| **iRecord** (UK BRC) | No | Multi-taxa UK biological recording (birds, insects, plants, mammals) | None built in | Flows to **National Biodiversity Network (NBN) Atlas** & local record centres |

---

## 2. Why Acoustic-Only Apps Don't Automatically Qualify for RSPB Submissions

1. **"Landed birds only":** RSPB rules explicitly exclude birds flying straight overhead without landing in your garden, balcony, or park patch. A microphone hears overhead gulls, geese, swifts, or migrating thrushes just as loudly as birds on the feeder.
2. **"Highest number seen together at any one time":** Five separate visits by one Robin over an hour equals **1 Robin**, not 5. Single-microphone audio models cannot reliably separate 1 vocal Robin singing for 20 minutes from 3 neighbouring Robins unless individuals overlap acoustically with distinct spatial separation.
3. **Silent ground feeders:** Dunnocks, Blackbirds foraging under shrubs, Pied Wagtails, or Pheasants frequently land quietly inside the survey hour without triggering an acoustic ID.

---

## 3. The Design Whitespace for `birdsongs.ai`

Every major tool falls into one of three camps:
- **Fast ID utilities** (Merlin, ChirpOMatic) optimised for chasing individual calls on the go.
- **High-friction ornithology forms** (BirdTrack, eBird, iRecord) requiring manual data entry after the event.
- **Gamified social listers** (Birda) packed with streaks, points, and leaderboards.

None are designed around the intersection where **`birdsongs.ai`** already sits:
- **Hands-off, calm presence:** set the phone down on a garden table or window ledge for 60 minutes without staring at a screen.
- **Honest scientific scaffolding:** passive `BirdNET+` / `Perch v2` listening builds the species timeline and active minutes automatically, while lightweight human tally controls handle *Landed* and *Peak seen together* without inventing counts from call volume.
- **Instant shareable artefacts & open exports:** museum-plate visual summaries + weather context + clean exports formatted for RSPB form entry, **eBird Stationary**, **BTO BirdTrack**, and **Darwin Core**.
