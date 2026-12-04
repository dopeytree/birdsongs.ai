import 'dart:convert';
import 'dart:io';

import 'package:birdsong_app/native/plate_library.dart';
import 'package:birdsong_app/settings.dart';
import 'package:birdsong_app/store/codex_curation.dart';
import 'package:birdsong_app/store/detection_store.dart';
import 'package:birdsong_app/store/icloud_sync.dart';
import 'package:birdsong_app/store/journal_store.dart';
import 'package:birdsong_app/store/map_pins.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart' show LatLng;

void main() {
  test('iCloud sync mirrors sessions, recordings, tombstones, plate choices, map pins, settings, stations and logs',
      () async {
    final tmp = await Directory.systemTemp.createTemp('birdsongs_icloud_test_');
    addTearDown(() => tmp.delete(recursive: true));

    final phoneDir = await Directory('${tmp.path}/phone').create(recursive: true);
    final macDir = await Directory('${tmp.path}/mac').create(recursive: true);
    final cloudDir = await Directory('${tmp.path}/cloud').create(recursive: true);

    // Phone sets up a session with a recording, plate choice, map pin, station, and station log.
    final phoneSettings = await Settings.load(phoneDir);
    expect(phoneSettings.equalSort, 'family');
    expect(phoneSettings.nativeShowLatestDetection, isTrue);
    expect(phoneSettings.nativeBottomTicket, isTrue);
    phoneSettings.update((s) {
      s.icloudSync = true;
      s.useCoreMl = true; // device-local: must NOT overwrite Mac
      s.nativeAllNameTickets = true; // portable preference: MUST sync
      s.equalLabels = true; // per-view No pecking order labels: MUST sync
      s.nativeBottomTicket = false; // portable preference: MUST sync
      s.stations = [Station(id: 'st-garden', name: 'Garden', birdweather: '1234')];
    });
    await phoneSettings.saved;

    final phoneStore = await DetectionStore.open(phoneDir);
    final phonePins = await MapPinStore.open(phoneDir);
    final pin = phonePins.drop(const LatLng(51.501, -0.142), label: 'Owl oak');
    phonePins.move(pin.id, const LatLng(51.502, -0.141));
    phonePins.rename(pin.id, 'Barn Owl oak');
    await phonePins.saved;

    final ses = await phoneStore.startSession(at: DateTime(2026, 11, 25, 8, 0));
    final det = await phoneStore.add(
      model: 'bnl-v3-10k',
      sci: 'Erithacus rubecula',
      common: 'European Robin',
      confidence: 0.94,
      at: DateTime(2026, 11, 25, 8, 5),
      session: ses,
    );
    det.hasClip = true;
    det.clipExt = 'm4a';
    await phoneStore.clipFileOf(det).writeAsBytes([1, 2, 3, 4]);
    await phoneStore.save(det);
    await phoneStore.endSession(ses, at: DateTime(2026, 11, 25, 8, 20));
    await phoneStore.flush();

    // Phone picks a preferred plate illustration for Robin
    await File('${phoneDir.path}/plate_choices.json').writeAsString(jsonEncode({
      'Erithacus rubecula': {
        'url': 'https://example.test/robin-gould.png',
        'ready': true,
        'credit': 'John Gould',
        'chosenAt': 1000,
      },
    }));

    // Phone has a station fill-log
    final phoneStLog = File('${phoneDir.path}/stations/st-garden/fill-log.txt');
    await phoneStLog.parent.create(recursive: true);
    await phoneStLog.writeAsString('2026-11-25 08:00 · filled 14 days\n');

    final phoneSync = ICloudSync(
      phoneDir,
      phoneSettings,
      phoneStore,
      pins: phonePins,
      cloudPathProvider: () async => cloudDir.path,
      supportedOverride: true,
    );
    await phoneSync.syncNow();
    expect(phoneSync.error, isNull);
    expect(await phoneSync.logFile.exists(), isTrue);
    expect(await File('${cloudDir.path}/logs/icloud-sync.log').exists(), isTrue);

    // Mac starts with its own distinct station & a different plate choice (Wren) and useCoreMl = false.
    final macSettings = await Settings.load(macDir);
    macSettings.update((s) {
      s.icloudSync = true;
      s.useCoreMl = false;
      s.stations = [Station(id: 'st-woods', name: 'Woods', birdnetUrl: 'http://192.168.1.9:8080')];
    });
    // Simulate Mac having an older preference timestamp than Phone so Phone's
    // newer scalar preferences win while both stations merge.
    macSettings.syncUpdatedAt = 1;
    await macSettings.saved;
    await File('${macDir.path}/plate_choices.json').writeAsString(jsonEncode({
      'Troglodytes troglodytes': {
        'url': 'https://example.test/wren.png',
        'ready': true,
        'credit': 'Audubon',
        'chosenAt': 2000,
      },
    }));

    final macStore = await DetectionStore.open(macDir);
    final macPins = await MapPinStore.open(macDir);
    final macSync = ICloudSync(
      macDir,
      macSettings,
      macStore,
      pins: macPins,
      cloudPathProvider: () async => cloudDir.path,
      supportedOverride: true,
    );
    await macSync.syncNow();

    // Verify session + recording pulled to Mac
    expect(macStore.sessions.length, 1);
    expect(macStore.all.length, 1);
    expect(macStore.all.single.sci, 'Erithacus rubecula');
    expect(await macStore.clipFileOf(macStore.all.single).readAsBytes(), [1, 2, 3, 4]);

    // Verify dropped map pin synced to Mac with latest moved coords & renamed label
    expect(macPins.pins.length, 1);
    expect(macPins.pins.single.label, 'Barn Owl oak');
    expect(macPins.pins.single.lat, closeTo(51.502, 1e-5));
    expect(macPins.pins.single.lon, closeTo(-0.141, 1e-5));

    // Verify plate choices merged both Robin (from phone) and Wren (from Mac)
    final mergedChoices = jsonDecode(await File('${macDir.path}/plate_choices.json').readAsString()) as Map;
    expect(mergedChoices.keys, containsAll(['Erithacus rubecula', 'Troglodytes troglodytes']));
    expect(macSync.plateChoicesRevision, 1);

    // Verify portable preferences synced, stations unioned, device-local useCoreMl preserved
    expect(macSettings.nativeAllNameTickets, isTrue);
    expect(macSettings.equalLabels, isTrue);
    expect(macSettings.nativeBottomTicket, isFalse);
    expect(macSettings.useCoreMl, isFalse);
    expect(macSettings.stations.map((s) => s.id), containsAll(['st-garden', 'st-woods']));

    // Verify station archive/log pulled to Mac
    expect(await File('${macDir.path}/stations/st-garden/fill-log.txt').readAsString(), contains('filled 14 days'));

    // Now delete the session and map pin on Phone -> tombstones sync to iCloud -> Mac removes both too!
    await phoneStore.deleteSession(phoneStore.sessions.single);
    phonePins.remove(pin.id);
    await phonePins.saved;
    await phoneSync.syncNow();
    await macSync.syncNow();
    expect(macStore.sessions, isEmpty);
    expect(macPins.pins, isEmpty);

    phoneSync.dispose();
    macSync.dispose();
    phoneStore.dispose();
    macStore.dispose();
  });

  test('colliding integer IDs and overlapping walks stay isolated across synced devices', () async {
    final tmp = await Directory.systemTemp.createTemp('birdsongs_icloud_collision_');
    addTearDown(() => tmp.delete(recursive: true));

    final phoneDir = await Directory('${tmp.path}/phone').create(recursive: true);
    final macDir = await Directory('${tmp.path}/mac').create(recursive: true);
    final cloudDir = await Directory('${tmp.path}/cloud').create(recursive: true);

    final phoneSettings = await Settings.load(phoneDir)..update((s) => s.icloudSync = true);
    final macSettings = await Settings.load(macDir)..update((s) => s.icloudSync = true);
    final phoneStore = await DetectionStore.open(phoneDir);
    final macStore = await DetectionStore.open(macDir);

    // Both Phone and Mac start with Session.id == 1 and Detection.id == 1 at overlapping times.
    final pSes = await phoneStore.startSession(at: DateTime(2026, 11, 26, 9, 0));
    final pDet = await phoneStore.add(
      model: 'bnl-v3-10k',
      sci: 'Turdus merula',
      common: 'Blackbird',
      confidence: 0.9,
      at: DateTime(2026, 11, 26, 9, 5),
      session: pSes,
    );
    pDet.hasClip = true;
    pDet.clipExt = 'wav';
    await phoneStore.clipFileOf(pDet).writeAsBytes([10, 11, 12]);
    await phoneStore.endSession(pSes, at: DateTime(2026, 11, 26, 9, 20));
    await phoneStore.flush();

    final mSes = await macStore.startSession(at: DateTime(2026, 11, 26, 9, 2));
    final mDet = await macStore.add(
      model: 'bnl-v3-10k',
      sci: 'Strix aluco',
      common: 'Tawny Owl',
      confidence: 0.92,
      at: DateTime(2026, 11, 26, 9, 7),
      session: mSes,
    );
    mDet.hasClip = true;
    mDet.clipExt = 'wav';
    await macStore.clipFileOf(mDet).writeAsBytes([20, 21, 22]);
    await macStore.endSession(mSes, at: DateTime(2026, 11, 26, 9, 22));
    await macStore.flush();

    expect(pSes.id, 1);
    expect(mSes.id, 1);
    expect(pDet.id, 1);
    expect(mDet.id, 1);

    final phoneSync = ICloudSync(
      phoneDir,
      phoneSettings,
      phoneStore,
      cloudPathProvider: () async => cloudDir.path,
      supportedOverride: true,
    );
    final macSync = ICloudSync(
      macDir,
      macSettings,
      macStore,
      cloudPathProvider: () async => cloudDir.path,
      supportedOverride: true,
    );

    await phoneSync.syncNow();
    await macSync.syncNow();
    await phoneSync.syncNow();

    expect(macStore.sessions, hasLength(2));
    expect(macStore.all, hasLength(2));

    // Selecting each session by UUID works even though both have id == 1.
    final pulledPhoneSes = macStore.sessions.firstWhere((s) => s.uuid == pSes.uuid);
    final ownMacSes = macStore.sessions.firstWhere((s) => s.uuid == mSes.uuid);
    macStore.select(pulledPhoneSes);
    expect(macStore.selected?.uuid, pulledPhoneSes.uuid);
    macStore.select(ownMacSes);
    expect(macStore.selected?.uuid, ownMacSes.uuid);

    // Clip lookup and WAV -> AAC batch conversion resolve each session's own audio file.
    final pulledPhoneDet = macStore.inSession(pulledPhoneSes).single;
    final ownMacDet = macStore.inSession(ownMacSes).single;
    expect(await macStore.clipFileOf(pulledPhoneDet).readAsBytes(), [10, 11, 12]);
    expect(await macStore.clipFileOf(ownMacDet).readAsBytes(), [20, 21, 22]);

    final conv = await macStore.batchConvertWavToAac((wavPath, m4aPath) async {
      final bytes = await File(wavPath).readAsBytes();
      await File(m4aPath).writeAsBytes([...bytes, 99]);
      return true;
    });
    expect(conv.converted, 2);
    expect(await macStore.clipFileOf(pulledPhoneDet).readAsBytes(), [10, 11, 12, 99]);
    expect(await macStore.clipFileOf(ownMacDet).readAsBytes(), [20, 21, 22, 99]);

    // Deleting Phone's overlapping walk leaves Mac's overlapping walk intact.
    await macStore.deleteSession(pulledPhoneSes);
    expect(macStore.sessions.single.uuid, ownMacSes.uuid);
    expect(macStore.inSession(ownMacSes).single.sci, 'Strix aluco');

    phoneSync.dispose();
    macSync.dispose();
    phoneStore.dispose();
    macStore.dispose();
  });

  test('unmaterialized .icloud placeholders trigger download and never get overwritten by a fresh device', () async {
    final tmp = await Directory.systemTemp.createTemp('birdsongs_icloud_stubs_');
    addTearDown(() => tmp.delete(recursive: true));

    final macDir = await Directory('${tmp.path}/mac').create(recursive: true);
    final cloudDir = await Directory('${tmp.path}/cloud').create(recursive: true);

    // Simulate unmaterialized .icloud placeholder stubs on a newly joined Mac.
    await Directory('${cloudDir.path}/preferences').create(recursive: true);
    await Directory('${cloudDir.path}/sessions/2026-11-26T080000Z_abc123').create(recursive: true);
    await File('${cloudDir.path}/preferences/.settings.json.icloud').writeAsString('stub');
    await File('${cloudDir.path}/preferences/.plate_choices.json.icloud').writeAsString('stub');
    await File('${cloudDir.path}/sessions/.deleted.json.icloud').writeAsString('stub');
    await File('${cloudDir.path}/sessions/2026-11-26T080000Z_abc123/.detections.jsonl.icloud')
        .writeAsString('stub');

    final macSettings = await Settings.load(macDir);
    macSettings.icloudSync = true;
    final macStore = await DetectionStore.open(macDir);

    final downloads = <String>[];
    final macSync = ICloudSync(
      macDir,
      macSettings,
      macStore,
      cloudPathProvider: () async => cloudDir.path,
      supportedOverride: true,
      onStartDownload: (path) async {
        downloads.add(path);
        return true;
      },
    );

    await macSync.syncNow(manual: false);

    expect(downloads.any((p) => p.endsWith('.settings.json.icloud')), isTrue);
    expect(downloads.any((p) => p.endsWith('.plate_choices.json.icloud')), isTrue);
    expect(downloads.any((p) => p.endsWith('.deleted.json.icloud')), isTrue);
    expect(downloads.any((p) => p.endsWith('.detections.jsonl.icloud')), isTrue);

    // None of the pending cloud files were overwritten with empty local defaults.
    expect(await File('${cloudDir.path}/preferences/settings.json').exists(), isFalse);
    expect(await File('${cloudDir.path}/preferences/plate_choices.json').exists(), isFalse);
    expect(await File('${cloudDir.path}/sessions/deleted.json').exists(), isFalse);
    expect(macSync.status, contains('waiting for'));

    macSync.dispose();
    macStore.dispose();
  });

  test('station, plate choice, and curation deletions propagate without resurrecting and merge verdicts cleanly',
      () async {
    final tmp = await Directory.systemTemp.createTemp('birdsongs_icloud_tombstones_');
    addTearDown(() => tmp.delete(recursive: true));

    final phoneDir = await Directory('${tmp.path}/phone').create(recursive: true);
    final phoneCache = await Directory('${tmp.path}/phone_cache').create(recursive: true);
    final macDir = await Directory('${tmp.path}/mac').create(recursive: true);
    final macCache = await Directory('${tmp.path}/mac_cache').create(recursive: true);
    final cloudDir = await Directory('${tmp.path}/cloud').create(recursive: true);

    final phoneSettings = await Settings.load(phoneDir);
    phoneSettings.update((s) {
      s.icloudSync = true;
      s.stations = [Station(id: 'st-old', name: 'Old Garden', birdweather: '1234')];
    });
    await phoneSettings.saved;
    final phoneStFile = File('${phoneDir.path}/stations/st-old/fill-log.txt');
    await phoneStFile.parent.create(recursive: true);
    await phoneStFile.writeAsString('ok\n');

    final macSettings = await Settings.load(macDir);
    macSettings.update((s) => s.icloudSync = true);
    await macSettings.saved;

    final phoneStore = await DetectionStore.open(phoneDir);
    final macStore = await DetectionStore.open(macDir);
    final phoneCur = await CodexCurationStore.open(phoneDir);
    final macCur = await CodexCurationStore.open(macDir);
    final phoneLib = await PlateLibrary.open(dataDir: phoneDir, cacheDir: phoneCache)
      ..curation = phoneCur;
    final macLib = await PlateLibrary.open(dataDir: macDir, cacheDir: macCache)
      ..curation = macCur;

    // Seed matching plate choice and curation on Phone, sync to Mac.
    await File('${phoneDir.path}/plate_choices.json').writeAsString(jsonEncode({
      'Erithacus rubecula': {
        'url': 'https://example.test/bad-robin.png',
        'ready': true,
        'credit': 'Test',
        'chosenAt': 1000,
      },
    }));
    await phoneLib.reloadChoices();

    phoneCur.setImageVerdict('Cyanistes caeruleus', 'https://example.test/wrong-tit.jpg', CurationVerdict.wrong);
    phoneCur.updateMetadata('Turdus merula', notes: 'Dawn singer');
    await phoneCur.saved;

    final phoneSync = ICloudSync(
      phoneDir,
      phoneSettings,
      phoneStore,
      curation: phoneCur,
      cloudPathProvider: () async => cloudDir.path,
      supportedOverride: true,
    );
    final macSync = ICloudSync(
      macDir,
      macSettings,
      macStore,
      curation: macCur,
      cloudPathProvider: () async => cloudDir.path,
      supportedOverride: true,
    );

    await phoneSync.syncNow();
    await macSync.syncNow();
    await macLib.reloadChoices();

    expect(macSettings.stations.map((s) => s.id), ['st-old']);
    expect(await File('${macDir.path}/stations/st-old/fill-log.txt').exists(), isTrue);

    // 1. Delete station on Phone -> stays deleted on both devices & iCloud.
    phoneSettings.removeStation('st-old');
    await phoneSettings.saved;

    // 2. Reject chosen plate on Phone -> tombstone clears choice on Mac too.
    await phoneLib.rejectChoice('Erithacus rubecula', 'https://example.test/bad-robin.png');

    // 3. Concurrent curation edits: Phone flags image at t1, Mac edits notes at t2 > t1 -> both kept!
    phoneCur.setImageVerdict('Turdus merula', 'https://example.test/bad-blackbird.jpg', CurationVerdict.wrong);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    macCur.updateMetadata('Turdus merula', notes: 'Singing from oak');

    // 4. Clearing a curated species propagates deletion instead of resurrecting.
    macCur.setImageVerdict('Cyanistes caeruleus', 'https://example.test/wrong-tit.jpg', null);

    await phoneCur.saved;
    await macCur.saved;

    await phoneSync.syncNow();
    await macSync.syncNow();
    await phoneSync.syncNow();
    await macLib.reloadChoices();

    expect(phoneSettings.stations, isEmpty);
    expect(macSettings.stations, isEmpty);
    expect(await Directory('${cloudDir.path}/stations/st-old').exists(), isFalse);
    expect(await Directory('${macDir.path}/stations/st-old').exists(), isFalse);

    final macChoices = jsonDecode(await File('${macDir.path}/plate_choices.json').readAsString()) as Map;
    expect(macChoices['Erithacus rubecula']?['deleted'], isTrue);

    expect(macCur.isImageRejected('Turdus merula', 'https://example.test/bad-blackbird.jpg'), isTrue);
    expect(macCur.of('Turdus merula')?.notes, 'Singing from oak');
    expect(phoneCur.of('Turdus merula')?.notes, 'Singing from oak');
    expect(phoneCur.of('Cyanistes caeruleus'), isNull);
    expect(macCur.of('Cyanistes caeruleus'), isNull);

    phoneSync.dispose();
    macSync.dispose();
    phoneStore.dispose();
    macStore.dispose();
  });

  test('live recording defers background sync and interrupted session never swallows synced walks', () async {
    final tmp = await Directory.systemTemp.createTemp('birdsongs_icloud_live_');
    addTearDown(() => tmp.delete(recursive: true));

    final phoneDir = await Directory('${tmp.path}/phone').create(recursive: true);
    final cloudDir = await Directory('${tmp.path}/cloud').create(recursive: true);

    final phoneSettings = await Settings.load(phoneDir)..update((s) => s.icloudSync = true);
    final store = await DetectionStore.open(phoneDir);

    // Start a live walk and keep it open.
    final live = await store.startSession(at: DateTime(2026, 11, 27, 7, 0));
    await store.add(
      model: 'bnl-v3-10k',
      sci: 'Erithacus rubecula',
      common: 'Robin',
      confidence: 0.9,
      at: DateTime(2026, 11, 27, 7, 5),
      session: live,
    );
    await store.flush();

    // Another device already uploaded a later walk to iCloud.
    final otherDir = await Directory('${tmp.path}/other').create(recursive: true);
    final otherStore = await DetectionStore.open(otherDir);
    final later = await otherStore.startSession(at: DateTime(2026, 11, 27, 8, 0));
    await otherStore.add(
      model: 'bnl-v3-10k',
      sci: 'Bubo scandiacus',
      common: 'Snowy Owl',
      confidence: 0.95,
      at: DateTime(2026, 11, 27, 8, 10),
      session: later,
    );
    await otherStore.endSession(later, at: DateTime(2026, 11, 27, 8, 20));
    await otherStore.flush();

    final cloudSessionDir = Directory('${cloudDir.path}/sessions/${later.folder}');
    await cloudSessionDir.create(recursive: true);
    for (final f in otherStore.dirOf(later).listSync().whereType<File>()) {
      await f.copy('${cloudSessionDir.path}/${f.uri.pathSegments.last}');
    }

    final sync = ICloudSync(
      phoneDir,
      phoneSettings,
      store,
      cloudPathProvider: () async => cloudDir.path,
      supportedOverride: true,
    );

    // Automatic background sync must defer while live recording is active.
    await sync.syncNow(manual: false);
    expect(store.sessions.single.uuid, live.uuid);

    // Manual sync pulls the remote session without clobbering the live Session instance in memory.
    await sync.syncNow(manual: true);
    expect(store.liveSession, same(live));

    // Reopen store simulating a crash of `live` after the remote walk landed on disk:
    // `_closeInterrupted` must end `live` at 07:05 without swallowing 08:10 Snowy Owl.
    await store.flush();
    sync.dispose();
    store.dispose();
    otherStore.dispose();

    final reopened = await DetectionStore.open(phoneDir);
    expect(reopened.sessions, hasLength(2));
    final closedLive = reopened.sessions.firstWhere((s) => s.uuid == live.uuid);
    final syncedLater = reopened.sessions.firstWhere((s) => s.uuid == later.uuid);
    expect(closedLive.stopReason, 'interrupted');
    expect(closedLive.end, DateTime(2026, 11, 27, 7, 5));
    expect(reopened.inSession(closedLive).map((d) => d.sci), ['Erithacus rubecula']);
    expect(reopened.inSession(syncedLater).map((d) => d.sci), ['Bubo scandiacus']);

    reopened.dispose();
  });

  test('syncNow reports live session progress and resets progress when finished', () async {
    final tmp = await Directory.systemTemp.createTemp('birdsongs_icloud_progress_');
    addTearDown(() => tmp.delete(recursive: true));

    final phoneDir = await Directory('${tmp.path}/phone').create(recursive: true);
    final macDir = await Directory('${tmp.path}/mac').create(recursive: true);
    final cloudDir = await Directory('${tmp.path}/cloud').create(recursive: true);

    final phoneSettings = await Settings.load(phoneDir);
    phoneSettings.icloudSync = true;
    final phoneStore = await DetectionStore.open(phoneDir);
    final pSes = await phoneStore.startSession(at: DateTime(2026, 11, 28, 7, 0));
    await phoneStore.add(
      model: 'bnl-v3-10k',
      sci: 'Turdus merula',
      common: 'Common Blackbird',
      confidence: 0.9,
      at: DateTime(2026, 11, 28, 7, 1),
      session: pSes,
    );
    await phoneStore.endSession(pSes, at: DateTime(2026, 11, 28, 7, 10));
    await phoneStore.flush();

    final macSettings = await Settings.load(macDir);
    macSettings.icloudSync = true;
    final macStore = await DetectionStore.open(macDir);
    final mSes = await macStore.startSession(at: DateTime(2026, 11, 28, 8, 0));
    await macStore.add(
      model: 'bnl-v3-10k',
      sci: 'Parus major',
      common: 'Great Tit',
      confidence: 0.91,
      at: DateTime(2026, 11, 28, 8, 2),
      session: mSes,
    );
    await macStore.endSession(mSes, at: DateTime(2026, 11, 28, 8, 12));
    await macStore.flush();

    final phoneSync = ICloudSync(
      phoneDir,
      phoneSettings,
      phoneStore,
      cloudPathProvider: () async => cloudDir.path,
      supportedOverride: true,
    );
    final macSync = ICloudSync(
      macDir,
      macSettings,
      macStore,
      cloudPathProvider: () async => cloudDir.path,
      supportedOverride: true,
    );

    final observed = <({bool syncing, double? progress, String? status})>[];
    void record(ICloudSync s) {
      observed.add((syncing: s.syncing, progress: s.progress, status: s.status));
    }

    phoneSync.addListener(() => record(phoneSync));
    await phoneSync.syncNow(manual: true);

    macSync.addListener(() => record(macSync));
    await macSync.syncNow(manual: true);

    final sessionUpdates = observed.where((e) =>
        e.syncing &&
        e.progress != null &&
        e.progress! >= 0.0 &&
        e.progress! <= 1.0 &&
        e.status != null &&
        (e.status!.contains('Uploading sessions') || e.status!.contains('Downloading sessions')));
    expect(sessionUpdates, isNotEmpty);
    expect(phoneSync.syncing, isFalse);
    expect(phoneSync.progress, isNull);
    expect(macSync.syncing, isFalse);
    expect(macSync.progress, isNull);

    phoneSync.dispose();
    macSync.dispose();
    phoneStore.dispose();
    macStore.dispose();
  });

  test('journal entries sync and merge bidirectionally via preferences/journal.json', () async {
    final tmp = await Directory.systemTemp.createTemp('birdsongs_icloud_journal_');
    addTearDown(() => tmp.delete(recursive: true));

    final phoneDir = await Directory('${tmp.path}/phone').create(recursive: true);
    final macDir = await Directory('${tmp.path}/mac').create(recursive: true);
    final cloudDir = await Directory('${tmp.path}/cloud').create(recursive: true);

    final phoneSettings = await Settings.load(phoneDir)..update((s) => s.icloudSync = true);
    final macSettings = await Settings.load(macDir)..update((s) => s.icloudSync = true);
    final phoneStore = await DetectionStore.open(phoneDir);
    final macStore = await DetectionStore.open(macDir);
    final phoneJournal = await JournalStore.open(phoneDir);
    final macJournal = await JournalStore.open(macDir);

    phoneJournal.recordLiveDetection(
      Detection(
        id: 1,
        sessionUuid: 'p1',
        model: 'bnl-v3-10k',
        sci: 'Cardinalis cardinalis',
        common: 'Northern Cardinal',
        confidence: 0.9,
        at: DateTime(2026, 12, 3, 8, 0),
      ),
      settings: phoneSettings,
      placeName: 'Ham Wall',
    );
    macJournal.recordLiveDetection(
      Detection(
        id: 2,
        sessionUuid: 'm1',
        model: 'bnl-v3-10k',
        sci: 'Strix aluco',
        common: 'Tawny Owl',
        confidence: 0.93,
        at: DateTime(2026, 12, 3, 21, 0),
      ),
      settings: macSettings,
      placeName: 'Loxley Wood',
    );

    final phoneSync = ICloudSync(
      phoneDir,
      phoneSettings,
      phoneStore,
      journal: phoneJournal,
      cloudPathProvider: () async => cloudDir.path,
      supportedOverride: true,
    );
    final macSync = ICloudSync(
      macDir,
      macSettings,
      macStore,
      journal: macJournal,
      cloudPathProvider: () async => cloudDir.path,
      supportedOverride: true,
    );

    await phoneSync.syncNow();
    await macSync.syncNow();
    await phoneSync.syncNow();

    expect(phoneJournal.activeCount(phoneSettings), 2);
    expect(macJournal.activeCount(macSettings), 2);
    expect(macJournal.of('Cardinalis cardinalis')?.placeName, 'Ham Wall');
    expect(phoneJournal.of('Strix aluco')?.placeName, 'Loxley Wood');
    expect(await File('${cloudDir.path}/preferences/journal.json').exists(), isTrue);

    phoneSync.dispose();
    macSync.dispose();
    phoneStore.dispose();
    macStore.dispose();
  });

  test('skips iCloud conflict duplicate folders and files', () async {
    final tmp = await Directory.systemTemp.createTemp('birdsongs_icloud_conflict_');
    addTearDown(() => tmp.delete(recursive: true));

    final phoneDir = await Directory('${tmp.path}/phone').create(recursive: true);
    final cloudDir = await Directory('${tmp.path}/cloud').create(recursive: true);

    final validDir = await Directory('${cloudDir.path}/sessions/2026-12-03T192315Z_d30883/audio').create(recursive: true);
    await File('${validDir.parent.path}/session.json').writeAsString(jsonEncode({
      'schemaVersion': 1,
      'id': 1,
      'uuid': 'd3088382-101a-4118-b7fa-c8620e7cdeb2',
      'startTime': '2026-12-03T19:23:15.000Z',
      'endTime': '2026-12-03T19:24:04.000Z',
    }));
    await File('${validDir.path}/1.m4a').writeAsBytes([1, 2, 3]);
    // Conflict duplicate files & subfolder inside valid session
    await File('${validDir.parent.path}/session 2.json').writeAsString('{}');
    await File('${validDir.parent.path}/detections 2.jsonl').writeAsString('');
    final dupSub = await Directory('${validDir.parent.path}/audio 2').create(recursive: true);
    await File('${dupSub.path}/1.m4a').writeAsBytes([4, 5, 6]);
    // Conflict duplicate session folder
    final dupSession = await Directory('${cloudDir.path}/sessions/2026-11-20T145533Z_04899e 2').create(recursive: true);
    await File('${dupSession.path}/session.json').writeAsString('{}');

    final settings = await Settings.load(phoneDir)..update((s) => s.icloudSync = true);
    final store = await DetectionStore.open(phoneDir);
    final sync = ICloudSync(
      phoneDir,
      settings,
      store,
      cloudPathProvider: () async => cloudDir.path,
      supportedOverride: true,
    );

    await sync.syncNow(manual: true);

    expect(sync.error, isNull);
    expect(await File('${phoneDir.path}/sessions/2026-12-03T192315Z_d30883/session.json').exists(), isTrue);
    expect(await File('${phoneDir.path}/sessions/2026-12-03T192315Z_d30883/session 2.json').exists(), isFalse);
    expect(await File('${phoneDir.path}/sessions/2026-12-03T192315Z_d30883/detections 2.jsonl').exists(), isFalse);
    expect(await Directory('${phoneDir.path}/sessions/2026-12-03T192315Z_d30883/audio 2').exists(), isFalse);
    expect(await Directory('${phoneDir.path}/sessions/2026-11-20T145533Z_04899e 2').exists(), isFalse);

    sync.dispose();
    store.dispose();
  });

  test('triggers download for unmaterialized .icloud session folder stubs and honours onRefreshContainer', () async {
    final tmp = await Directory.systemTemp.createTemp('birdsongs_icloud_stub_folder_');
    addTearDown(() => tmp.delete(recursive: true));

    final phoneDir = await Directory('${tmp.path}/phone').create(recursive: true);
    final cloudDir = await Directory('${tmp.path}/cloud').create(recursive: true);

    final stub = File('${cloudDir.path}/sessions/.2026-12-03T192315Z_d30883.icloud');
    await stub.parent.create(recursive: true);
    await stub.writeAsString('stub');

    final requested = <String>[];
    var refreshed = 0;
    final settings = await Settings.load(phoneDir)..update((s) => s.icloudSync = true);
    final store = await DetectionStore.open(phoneDir);
    final sync = ICloudSync(
      phoneDir,
      settings,
      store,
      cloudPathProvider: () async => cloudDir.path,
      supportedOverride: true,
      onStartDownload: (path) async {
        requested.add(path);
        return true;
      },
      onRefreshContainer: () async {
        refreshed++;
        return 2;
      },
    );

    await sync.syncNow(manual: true);

    expect(refreshed, 1);
    expect(requested, contains(stub.path));
    expect(sync.status, contains('waiting for 3 iCloud files'));

    sync.dispose();
    store.dispose();
  });

  test('skips re-uploading identical files when only mtime drifted by more than 2 seconds', () async {
    final tmp = await Directory.systemTemp.createTemp('birdsongs_icloud_mtime_');
    addTearDown(() => tmp.delete(recursive: true));

    final macDir = await Directory('${tmp.path}/mac').create(recursive: true);
    final cloudDir = await Directory('${tmp.path}/cloud').create(recursive: true);

    final settings = await Settings.load(macDir)..update((s) => s.icloudSync = true);
    final store = await DetectionStore.open(macDir);
    final ses = await store.startSession(at: DateTime(2026, 12, 3, 19, 23));
    final det = await store.add(
      model: 'bnl-v3-10k',
      sci: 'Tyto alba',
      common: 'Western Barn Owl',
      confidence: 0.92,
      at: DateTime(2026, 12, 3, 19, 23, 48),
      session: ses,
    );
    det.hasClip = true;
    det.clipExt = 'm4a';
    await store.clipFileOf(det).writeAsBytes([10, 20, 30, 40]);
    await store.save(det);
    await store.endSession(ses, at: DateTime(2026, 12, 3, 19, 24));
    await store.flush();

    final sync = ICloudSync(
      macDir,
      settings,
      store,
      cloudPathProvider: () async => cloudDir.path,
      supportedOverride: true,
    );
    await sync.syncNow(manual: true);
    expect(sync.status, contains('uploaded'));

    // Backdate iCloud copies by 10 minutes without changing content to simulate
    // APFS / FileProvider timestamp drift.
    final cloudSessionDir = Directory('${cloudDir.path}/sessions/${ses.folder}');
    final older = DateTime.now().subtract(const Duration(minutes: 10));
    await for (final f in cloudSessionDir.list(recursive: true)) {
      if (f is File) await f.setLastModified(older);
    }

    await sync.syncNow(manual: true);
    expect(sync.status, 'Up to date');

    sync.dispose();
    store.dispose();
  });
}
