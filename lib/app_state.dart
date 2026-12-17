import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'engine/bird_speech.dart';
import 'engine/geo_advisor.dart';
import 'engine/listen_engine.dart';
import 'engine/model_manager.dart';
import 'engine/model_updates.dart';
import 'engine/species_notifier.dart';
import 'settings.dart';
import 'store/codex_curation.dart';
import 'store/detection_store.dart';
import 'store/icloud_sync.dart';
import 'store/journal_store.dart';
import 'store/map_pins.dart';
import 'store/pack_manager.dart';

/// Everything the screens share, made once at start-up.
class AppState {
  AppState._(
    this.dataDir,
    this.settings,
    this.models,
    this.updates,
    this.store,
    this.journal,
    this.pins,
    this.curation,
    this.icloud,
    this.geo,
    this.notifier,
    this.engine,
    this.packs,
    this.speech,
  );

  final Directory dataDir;
  final Settings settings;
  final ModelManager models;
  final ModelUpdates updates;
  final DetectionStore store;
  final JournalStore journal;
  final MapPinStore pins;
  final CodexCurationStore curation;
  final ICloudSync icloud;
  final GeoAdvisor geo;
  final SpeciesNotifier notifier;
  final ListenEngine engine;
  final PackManager packs;
  final BirdSpeech speech;

  static Future<AppState> create() async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    final settings = await Settings.load(dir);
    // On app launch / restart, always open on the home page: Local record mode
    // on View 1 (without altering saved stations or preferences on disk).
    settings.mode = AppMode.listen;
    settings.plateMode = defaultPlateMode;
    settings.nativeSizeBy = 'time';
    final models = ModelManager(Directory('${dir.path}/models'));
    final updates = ModelUpdates(settings, models);
    // Session folders under <app data>/sessions; older data in detections/
    // is moved across on first launch.
    final store = await DetectionStore.open(dir);
    final journal = await JournalStore.open(dir);
    journal.syncFromDetections(store, settings);
    store.onReconcileJournal = () => journal.syncFromDetections(
          store,
          settings,
          reconcileLocal: true,
        );
    final pins = await MapPinStore.open(dir);
    final curation = await CodexCurationStore.open(dir);
    final icloud = ICloudSync(
      dir,
      settings,
      store,
      pins: pins,
      curation: curation,
      journal: journal,
    );
    if (settings.icloudSync) unawaited(icloud.syncNow(manual: false));
    final geo = GeoAdvisor(settings, models, store);
    final notifier = SpeciesNotifier(settings);
    final engine = ListenEngine(
      settings,
      models,
      store,
      journal: journal,
      notifier: notifier,
    );
    final packs = PackManager(dir, settings);
    final speech = BirdSpeech(models.dir);
    return AppState._(
      dir,
      settings,
      models,
      updates,
      store,
      journal,
      pins,
      curation,
      icloud,
      geo,
      notifier,
      engine,
      packs,
      speech,
    );
  }
}
