# Offline Bird Card Speech (Phonon TTS + Laura Voice)

`birdsongs.ai` speaks bird card names, scientific names, descriptions, field notes, and taxonomic/session details entirely offline on Apple devices using Gradium's **Phonon** engine (`gradium-ai/xn-ptts` v0.9.0) with Ed's custom **Laura** voice weights.

---

## 1. Model Version & Comparison

The app uses **Phonon 31m English** (`gradium/phonon-31m-en`, release `v0.9.0`), packaged as the official Core ML bundle (`phonon-31m-en-coreml.zip`, 95,743,095 bytes / ~96 MB, **Apache 2.0**).

| Model | Parameters / Footprint | Voices & Custom Laura Support | Gate / Licence | Used in app? |
|---|---|---|---|---|
| **Phonon 31m EN** (`gradium/phonon-31m-en`) | 31M · ~96 MB Core ML zip | Supports custom `speaker_wavs` / `emb` voices (`ba7a5a45@300`, 512-d) -> **runs Laura** | Public · **Apache 2.0** | **Yes (active)** |
| Phonon 4.5m (`gradium/phonon-4.5m-en-9voices`) | 4.5M · ~7 MB | 9 baked-in voices only (`cfg.voices`); cannot load external Laura `.safetensors` | Gated · CC BY-NC 4.0 | No |
| Phonon 6.8m / 13.3m (`gradium/phonon-6.8m-en`, `phonon-13m-en`) | 6.8M–13.3M | External voices supported on compatible checkpoints | Gated · CC BY-NC 4.0 | No |
| Phonon 40m / 40m-multilingual | 40M | Multilingual / larger voices | Gated · CC BY-NC 4.0 | No |

Why **Phonon 31m**:
- It is the only open, un-gated Apache 2.0 Phonon checkpoint with prebuilt Core ML release assets (`phonon-31m-en-coreml.zip`) and a matching `ba7a5a45@300` 512-d speaker projection for Laura's weights.
- Phonon 4.5m has nine baked-in voices only and cannot accept custom `.safetensors` speaker embeddings; Phonon 4.5m, 6.8m, 13m, and 40m are also gated and non-commercial (`CC BY-NC 4.0`).

---

## 2. Custom Voice ("Laura") Pipeline

Laura's original weights (`8vun6vb9ZnFLXOJY.ba7a5a45@300.safetensors`, 256,136 bytes) store raw speaker-Mimi latents (`speaker_wavs`, `F32`, `[1, 512, 125]`, metadata `sig: ba7a5a45`, `epoch: 300`).

- **Browser / Rust runtime (`ptts-wasm`, `ptts`):** Projects `speaker_wavs` on the fly using `flow_lm.condition_provider.conditioners.speaker_wavs.output_proj.weight` (`BF16`, `[512, 512]`).
- **Apple Core ML runtime (`ptts-ffi/src/coreml.rs`):** Expects pre-projected embeddings stored as tensor `"emb"` (`F32`, `[1, T, 512]`) inside `<bundleDir>/voices/*.safetensors`.
- **Pre-projected app asset (`assets/tts/laura.safetensors`):**
  - Computed offline as `emb = transpose(speaker_wavs, (0, 2, 1)) @ W.T` in float32 -> shape `[1, 125, 512]` (256,080 bytes total, 64,000 finite floats).
  - Declared under `assets/tts/` in `pubspec.yaml` and copied by `BirdSpeech` into `<Application Support>/models/phonon-31m-en/voices/Laura.safetensors` when the Core ML bundle is installed.
  - *Repository privacy note:* Because this repository is public, keep `assets/tts/laura.safetensors` local/gitignored if you prefer not to publish personal voice weights to GitHub.

---

## 3. Native Runtime & Platform Requirements

- **Local Darwin plugin:** `packages/phonon_speech/`
  - `darwin/phonon_speech/Package.swift` links `https://github.com/gradium-ai/xn-ptts.git` (`exact: "0.9.0"`, product `ptts` -> `PhononTTS` + `PhononCore.xcframework`).
  - `PhononSpeechPlugin.swift` wraps `Phonon` inside a Swift `actor SpeechCoordinator` on MethodChannel `uk.co.edstone.birdsong/phonon_speech` and streams 24 kHz mono `Float` chunks (`80 ms` per frame) directly into `AVAudioEngine` + `AVAudioPlayerNode`.
  - On iOS, `AVAudioSession` uses `.playAndRecord` with `[.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP]` so speech mixes cleanly alongside listening/recording.
- **Hardware & OS requirements:**
  - **Apple Silicon (`arm64`) only** (`EXCLUDED_ARCHS = x86_64` in `macos/Runner/Configs/{Debug,Release}.xcconfig`).
  - **iOS 18.0+** and **macOS 15.0+** (Core ML 8 ML Programs running on Apple Neural Engine; typical `< 40 ms` time-to-first-audio and ~12× real-time on iPhone 16 Pro, ~95 MB memory while speaking).
  - **iOS SwiftPM note:** `flutter pub get` regenerates `ios/Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage/Package.swift` with `.iOS("15.0")`. Always run `python3 tool/patch_platforms.py` after `flutter pub get` (as `Run on iPhone.command` does) and avoid overlapping `flutter` commands during an iOS build so `.iOS("18.0")` is preserved.

---

## 4. App Integration & Download Lifecycle

1. **Engine & ZIP installer (`lib/engine/bird_speech.dart`, `lib/app_state.dart`)**
   - `AppState.speech` (`BirdSpeech`) manages capability checks (`checkSupported()`), bundle installation (`install({prewarm, fromNotice})`), tap-to-speak (`toggleSpeak`), interruption (`stop()`), and bundle deletion (`removeBundle()`).
   - `phonon-31m-en-coreml.zip` is downloaded once via `HttpClient`, extracted directly in Dart (`extractZipToDirectory` with path-traversal protection), augmented with `assets/tts/laura.safetensors`, and pre-compiled on Core ML so subsequent taps speak immediately.
2. **Onboarding auto-download (`lib/ui/onboarding_screen.dart`)**
   - Tapping **Download** on the starter bird model automatically begins `app.speech.install(prewarm: true)` in the background and shows progress below the model button without blocking **Continue**.
   - Completing onboarding (`_finishListen`, `_finishStation`) also triggers `app.speech.install(prewarm: true)` if not yet installed.
3. **Existing-user prompt (`lib/ui/home_shell.dart`, `lib/settings.dart`)**
   - `ModelNotice` checks `app.speech` on Apple Silicon when no bird-model update notice is showing and displays a slim paper strip at the top: `"Laura's offline voice is ready to download (96 MB)."` with **Download** and **Skip** (`settings.voiceOfferSkipped`).
4. **Settings → Models (`lib/ui/settings_screen.dart`)**
   - `_voiceModelRow` displays `Laura voice (Phonon 31m)` with download progress, manual download, and delete controls.
5. **BirdCard tap-to-speak (`lib/native/bird_card.dart`)**
   - Tapping the **common name**, **Latin name**, **description** (Wikipedia or curated override), **field note**, or any **Details** cell reads it aloud (`formatDetailForSpeech` converts e.g. `('Family', 'Strigidae')` -> `"Family: Strigidae"`, `94–104 cm` -> `"94 to 104 centimetres"`).
   - Tapping the same section again stops playback; tapping another section switches cleanly; playing a bird recording stops speech, and speech is blocked while the microphone classifier is actively recording.

---

## 5. Browser Evaluation Lab

`tool/tts_lab/` contains a standalone local web test harness (`serve.mjs`, `Start TTS Lab.command`, `index.html`, `app.js`) built around `phonon-tts@0.9.0` with COOP/COEP headers so you can benchmark **WebGPU (`q8`)**, **multi-threaded CPU WASM (`q8` / `f32`)**, and **single-threaded CPU WASM** with `laura.safetensors` directly in Chrome or Safari.

---

## 6. Conversational Guide ("Ask Laura")

The interactive **Ask Laura** prototype turns the offline Phonon voice into a two-way birding guide:

- **Entry points (test-flag gated):** The bottom-left toolbar on `NativePlate` (`Symbols.record_voice_over`) and the header button on `BirdCard` are gated behind `kEnableAskLaura` in [`lib/config/release_flags.dart`](../lib/config/release_flags.dart) (default `false` in main/release builds; enable with `--dart-define=ASK_LAURA=true` or `--dart-define=DEV_TOOLS=true`). When enabled, they open [`lib/ui/ask_laura_sheet.dart`](../lib/ui/ask_laura_sheet.dart), pre-seeded with the active bird when launched from a card. Meanwhile, tap-to-speak TTS on `BirdCard` stays active in main builds.
- **On-device STT (`packages/phonon_speech`):** `PhononSpeechPlugin.swift` streams mic audio through Apple's native `Speech` framework (`SFSpeechRecognizer` with `requiresOnDeviceRecognition = true` when supported) back to Dart (`onTranscript`, `onListenError`), guarded by `NSSpeechRecognitionUsageDescription` in `tool/patch_platforms.py` and paused automatically if `ListenEngine` is actively recording a walk.
- **Grounded Retrieval (`lib/engine/bird_guide.dart`):** `BirdGuide.ask` searches local SQLite (`SpeciesTraits.findSciExact` + `searchSpecies` FTS5 over 33,048 species, Wikipedia blurbs, RSPB-derived UK breeding/months/BoCC5, habitat, and activity), checks the user's own `DetectionStore` walks, pulls `GeoAdvisor` local seasonality, and optionally queries recent `NearbyBirds` sightings, nearby `Landmarks` ancient woods/reserves, or Wikipedia summaries.
- **Answer Composition (`Apple FoundationModels` + Deterministic Fallback):** On iOS 26+ / macOS 26+ with Apple Intelligence available, `PhononSpeech.generateReply` asks Apple's on-device `SystemLanguageModel` to craft a 2–4 sentence spoken reply strictly from those retrieved facts. Otherwise, `BirdGuide` falls back to its deterministic offline prose composer and streams the spoken reply through `AppState.speech`.
