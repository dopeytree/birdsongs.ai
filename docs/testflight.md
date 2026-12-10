# TestFlight & Release Configuration

Updated 7 Dec 2026. Covers the compile-time feature flags, Apple TestFlight configuration, privacy policy, anonymised diagnostics, and starter model defaults.

## Compile-time feature flags (`lib/config/release_flags.dart`)

Public and TestFlight builds default both flags to `false`, hiding internal curation controls and unrefined external bird data without deleting code.

| Flag | `--dart-define` | Default | Controls |
|---|---|---|---|
| `kDevTools` | `DEV_TOOLS` | `false` | `BirdCard` curation pills (`Correct image`, `Wrong image`, `Edit data`), reference audio thumbs-up/down, curated/flagged title badges, and Field Notes / Codex top-bar diagnostics & curation JSON export |
| `kShowGbifBirdData` | `SHOW_GBIF_BIRD_DATA` | `kDevTools` | Map GBIF seasonal range tiles, species explorer modal (`travel_explore`), floating range pill, Nearby wild sightings / Birdingplaces.eu sheet & markers, the *Bird records* dropdown in map Layers, and `RangeMapPreview` in `BirdCard` |

When `kShowGbifBirdData` is `false`, the map keeps OpenFreeMap tiles, elevation contours, the walk trail, heard species pins, custom dropped pins, Photon place search, UK landmarks/nature/ancient woods, and *Passed on the way*.

### Re-enabling locally

```bash
# Re-enable all dev/curation tools and GBIF overlays:
flutter run -d macos --dart-define=DEV_TOOLS=true

# Re-enable only GBIF range/nearby overlays:
flutter run -d macos --dart-define=SHOW_GBIF_BIRD_DATA=true

# Release / TestFlight archive (defaults both flags to false):
flutter build ipa
```

## Models & onboarding defaults

* **Starter model (`lib/ui/onboarding_screen.dart`):** `_isUkUser()` checks device locale (`GB` or `*_GB`) or saved UK coordinates (`49.8°–60.9° N`, `-8.7°–1.8° E`). UK users default to **BirdNET+ V3.0 UK (`plus-v3-uk`)** with the *Recommended* badge; non-UK users default to **BirdNET+ V3.0 Global 10K (`bnl-v3-10k`)**.
* **Manual catalogue (`lib/ui/settings_screen.dart`):** `birdnet-v24` (`releaseOk: false`) stays visible in **Settings → Models** for manual download while testing, and is never downloaded automatically.

## Privacy & anonymised diagnostics

* **Privacy policy (`site/src/pages/privacy.astro`):** Published at `https://birdsongs.ai/privacy`, linked from [onboarding_screen.dart](file:///Users/ed/birdsongs.ai/lib/ui/onboarding_screen.dart) and **Settings → About → Credits** in [settings_screen.dart](file:///Users/ed/birdsongs.ai/lib/ui/settings_screen.dart). Covers on-device audio processing, optional location, iCloud Drive sync, public data sources, TestFlight crashes, and data deletion.
* **Anonymised diagnostics (`lib/store/app_diagnostics.dart`):** `AppDiagnostics.instance` keeps an in-memory 120-entry ring buffer wired to `FlutterError.onError` and `PlatformDispatcher.instance.onError` in `lib/main.dart` (preserving OS/TestFlight crash reporting). `AppDiagnostics.anonymise()` scrubs IPv4 addresses (`<ip>`), `.local` hostnames (`<local-host>`), decimal coordinates (`<coords>`), macOS/iOS user & container paths (`<user-path>`), and URL query strings (`?<redacted>`).
* **User-initiated sharing:** **Settings → About → Support → Share anonymised diagnostics** builds a plain-text summary (version, OS, mode, active model IDs, iCloud flag, session count, recent scrubbed events) and opens the native share sheet (or copies to clipboard). Nothing is stored on disk or sent automatically.

## iOS / Apple TestFlight configuration

> [!NOTE]
> `ios/` is listed in `.gitignore`, so platform changes live on disk for Xcode/TestFlight builds and do not appear in `git diff`.

* **`ios/Runner/Info.plist`:** Added `ITSAppUsesNonExemptEncryption = false`; removed `NSAllowsArbitraryLoads = true` while keeping `NSAllowsLocalNetworking = true` (for local BirdNET-Go stations).
* **`ios/Runner/PrivacyInfo.xcprivacy`:** Added Apple privacy manifest (`NSPrivacyTracking = false`, no collected data types, Required Reason APIs: `FileTimestamp` `C617.1`, `DiskSpace` `E174.1`, `UserDefaults` `CA92.1`, `SystemBootTime` `35F9.1`) and registered it in `ios/Runner.xcodeproj/project.pbxproj`.
* **Deployment target:** Currently `IPHONEOS_DEPLOYMENT_TARGET = 18.0` (BirdNET Live supports `15.0+`; lower once tested on older iOS devices).

## Pending before TestFlight upload

* Trim/simplify **Settings** tabs and controls (under Ed's review).
* Verify `Runner` Archive / Distribution signing (`CODE_SIGN_STYLE = Automatic`) in Xcode.
* Decide whether to lower `IPHONEOS_DEPLOYMENT_TARGET` from `18.0` after device testing.
