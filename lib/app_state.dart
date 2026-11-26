import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'engine/geo_advisor.dart';
import 'engine/listen_engine.dart';
import 'engine/model_manager.dart';
import 'engine/model_updates.dart';
import 'server/local_server.dart';
import 'server/page_control.dart';
import 'settings.dart';
import 'store/codex_curation.dart';
import 'store/detection_store.dart';
import 'store/icloud_sync.dart';
import 'store/map_pins.dart';

/// Everything the screens share, made once at start-up.
class AppState {
  AppState._(
    this.dataDir,
    this.settings,
    this.models,
    this.updates,
    this.store,
    this.pins,
    this.curation,
    this.icloud,
    this.geo,
    this.engine,
    this.server,
  );

  final Directory dataDir;
  final Settings settings;
  final ModelManager models;
  final ModelUpdates updates;
  final DetectionStore store;
  final MapPinStore pins;
  final CodexCurationStore curation;
  final ICloudSync icloud;
  final GeoAdvisor geo;
  final ListenEngine engine;
  final LocalServer server;

  /// The plate page, once it is showing, for Settings' Display section.
  PageControl? page;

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
    final pins = await MapPinStore.open(dir);
    final curation = await CodexCurationStore.open(dir);
    final icloud = ICloudSync(dir, settings, store, pins: pins, curation: curation);
    if (settings.icloudSync) unawaited(icloud.syncNow(manual: false));
    final geo = GeoAdvisor(settings, models, store);
    final engine = ListenEngine(settings, models, store);
    final server = LocalServer(settings, store, plateModel: () => settings.plateModel);
    await server.start();
    return AppState._(dir, settings, models, updates, store, pins, curation, icloud, geo, engine, server);
  }
}
