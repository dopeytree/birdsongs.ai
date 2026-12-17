/// Compile-time feature flags for TestFlight / App Store builds.
///
/// Defaults are release-safe (`false`) so internal curation controls, debug
/// readouts, and unrefined GBIF bird overlays stay hidden in public builds.
/// (This app is non-commercial, so CC BY-NC-SA models such as BirdNET v2.4
/// remain available.)
///
/// To re-enable everything locally during development, pass:
///   --dart-define=DEV_TOOLS=true
/// Or to enable only the GBIF range/nearby overlays:
///   --dart-define=SHOW_GBIF_BIRD_DATA=true
/// Or to enable the experimental Ask Laura conversational voice guide:
///   --dart-define=ASK_LAURA=true
const bool kDevTools = bool.fromEnvironment('DEV_TOOLS', defaultValue: false);

const bool kShowGbifBirdData = bool.fromEnvironment(
  'SHOW_GBIF_BIRD_DATA',
  defaultValue: kDevTools,
);

const bool kEnableAskLaura = bool.fromEnvironment(
  'ASK_LAURA',
  defaultValue: kDevTools,
);
