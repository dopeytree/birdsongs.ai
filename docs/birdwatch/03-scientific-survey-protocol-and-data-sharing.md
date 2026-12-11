# Scientific Survey Protocol & Data-Sharing Standards

To make a relaxed 1-hour sit-spot session genuinely useful for ornithologists, wildlife trusts, and global biodiversity repositories, the app needs clean separation between **what the machine heard** and **what the human confirmed** — plus consistent effort metadata.

---

## 1. Aligning Honestly with RSPB Big Garden Birdwatch Rules

| Survey Rule | Acoustic Reality | How `birdsongs.ai` Handles It Scientifically |
|---|---|---|
| **Fixed 1-hour window** | Easy to enforce automatically | Exact `60:00` countdown timer stops session cleanly (`samplingEffort: PT60M`) |
| **Landed birds only (no flyovers)** | Microphone cannot tell a landing pigeon from an overhead gull or swift | Keep automated audio hits tagged as **`acoustic-detection`**; allow optional 1-tap **`Landed`** vs **`Flyover / Overhead only`** human flag during or just after the watch |
| **Max simultaneous count ("at any one time")** | Cumulative detections/visits $\ge$ true simultaneous count (5 calls $\neq$ 5 birds) | Never auto-convert `calls` or `visits` into RSPB individual counts. Provide an optional `+ / −` **`Peak together`** counter (initially blank/`—` unless the user sets it) |
| **Silent visual visitors** | Quiet species (Dunnock, Wren foraging silently, Sparrowhawk perched) are missed by audio | Allow quick **Visual-only / Silent** addition *strictly inside a timed Survey Checklist* (clearly flagged `basisOfRecord: HumanObservation`, separate from live passive detections) |

---

## 2. Effort & Environmental Metadata (What Makes 1hr Data Valuable)

Presence records without effort or conditions are hard for ecologists to analyse. Because `birdsongs.ai` already collects rich context passively, a 1-hour watch needs minimal extra typing:

1. **Sampling Protocol & Effort**
   - `samplingProtocol`: `"Fixed 60-minute stationary acoustic + visual survey (sit-spot)"`
   - `samplingEffort`: `"PT60M"` (exact start/end timestamps)
   - `stationary`: `true` (verify GPS spread $< 25\text{ m}$ across the hour)
   - `completeList`: boolean — did the listener mark visual/silent sightings as well, or acoustic-only? (`Complete Lists` are far more valuable statistically because zero detections represent *true absences*.)

2. **Weather Snapshot (Already Implemented)**
   - `fetchWeather()` records temperature (`°C`), precipitation (`mm/h`), wind speed (`m/s`), wind bearing (`°`), cloud cover (`%`), and pressure (`hPa`) from MET Norway / Open-Meteo — critical covariates because wind $> 15\text{ km/h}$ and rain sharply suppress both birdsong output and microphone detection radius.

3. **Micro-Habitat & Mic Placement Tags (1-time site profile)**
   - Setting type: `Private garden`, `Balcony / courtyard`, `Allotment`, `Park / green space`, `Woodland / rural`.
   - Attractants: `Feeders present (Y/N)`, `Water / birdbath (Y/N)`.
   - Acoustic placement: `Window / indoor ajar`, `Outdoor sheltered`, `Handheld`.

4. **Verification & Provenance**
   - Model version (`BirdNET+ v3.0.1` / `Perch v2`), confidence floor (`>= 0.7`), audio clip availability (`hasClip`), and reviewer curation state (`humanVerified`, `ignored`/`rejected`).

---

## 3. Target Data-Sharing Formats

| Destination | Native Compatibility | Export Format in `birdsongs.ai` |
|---|---|---|
| **RSPB Big Garden Birdwatch** | No API; web form & paper sheet entry | **Birdwatch Tally Sheet card & printable PDF/PNG summary** listing each *Landed* species and its user-entered *Peak together* count alongside detected active minutes |
| **eBird (Cornell Lab)** | Supports strict `Stationary` 1-hour protocol & bulk CSV import | **eBird Record Format CSV**: `Common Name`, `Scientific Name`, `Count` (only where human-entered, else `'X'` for species-present), `Latitude`, `Longitude` (with `CoordinatePrivacy`), `Date`, `Start Time`, `Duration (60)`, `Protocol = Stationary`, `Comments` |
| **BTO BirdTrack / Garden BirdWatch** | Timed *Complete Lists* & weekly garden counts | **BirdTrack Import Spreadsheet / CSV** with species, count/`present`, garden site name, `Complete List` flag, and start/end time |
| **iRecord / NBN Atlas** | Multi-taxa UK biological verification | CSV matching BRC **iRecord** fields (Species, Date, Grid Ref / blurred lat-lon, Observer/Recorder, Verification clip note) |
| **GBIF / Darwin Core Archive (DwC-A)** | International **FAIR bioacoustics** standard (used alongside **BTO Acoustic Pipeline** workflows) | **Event Core** (`eventID` = session UUID, `samplingProtocol`, `samplingEffort`, weather dynamicProperties) + **Occurrence** (`basisOfRecord: MachineObservation` or `HumanObservation`, `scientificName`, confidence) + **Audubon Core / Multimedia** link to WAV clips |

---

## 4. Privacy & Conservation Ethics by Default

Following `birdsongs.ai`'s existing `EcologicalExportDialog` privacy model:
- **Never expose raw home garden coordinates publicly** by default: round public/community shares to ~`1–2 km` (`CoordinatePrivacy.standard1km` / OS 1 km grid square) or opt-in `5 km` / confidential suppression for Schedule 1 / sensitive nesting species.
- Keep audio recordings containing nearby human speech **local-only** unless explicitly exported clip-by-clip by the user.
