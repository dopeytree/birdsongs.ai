import 'dart:io';

import 'package:birdsong_app/engine/species_notifier.dart';
import 'package:birdsong_app/settings.dart';
import 'package:birdsong_app/store/detection_store.dart';
import 'package:birdsong_app/store/journal_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;

  setUp(() async => root = await Directory.systemTemp.createTemp('birdsong_journal_'));
  tearDown(() async => root.delete(recursive: true));

  test('JournalStore persists entries and backfills silently from DetectionStore', () async {
    final settings = await Settings.load(root);
    final detections = await DetectionStore.open(root);
    final ses = await detections.startSession(at: DateTime(2026, 12, 1, 7, 0));
    ses.placeName = 'Shapwick Heath';
    await detections.saveSession(ses);

    await detections.add(
      model: 'bnl-v3-10k',
      sci: 'Cardinalis cardinalis',
      common: 'Northern Cardinal',
      confidence: 0.92,
      at: DateTime(2026, 12, 1, 7, 5),
      session: ses,
      lat: 51.15,
      lon: -2.83,
    );
    await detections.add(
      model: 'bnl-v3-10k',
      sci: 'Cardinalis cardinalis',
      common: 'Northern Cardinal',
      confidence: 0.88,
      at: DateTime(2026, 12, 1, 7, 12),
      session: ses,
    );
    // Ignored label should never enter active journal counts.
    await detections.add(
      model: 'bnl-v3-10k',
      sci: 'Homo sapiens',
      common: 'Human',
      confidence: 0.95,
      at: DateTime(2026, 12, 1, 7, 15),
      session: ses,
    );
    await detections.endSession(ses, at: DateTime(2026, 12, 1, 7, 20));
    await detections.flush();

    final journal = await JournalStore.open(root);
    journal.syncFromDetections(detections, settings);
    await journal.saved;

    expect(journal.activeCount(settings), 1);
    final cardinal = journal.of('Cardinalis cardinalis');
    expect(cardinal, isNotNull);
    expect(cardinal!.common, 'Northern Cardinal');
    expect(cardinal.count, 2);
    expect(cardinal.firstSeenAt, DateTime(2026, 12, 1, 7, 5));
    expect(cardinal.lastSeenAt, DateTime(2026, 12, 1, 7, 12));
    expect(cardinal.placeName, 'Shapwick Heath');
    expect(journal.of('Homo sapiens'), isNull);

    // Reopening from disk preserves everything cleanly.
    final reopened = await JournalStore.open(root);
    expect(reopened.activeCount(settings), 1);
    expect(reopened.of('Cardinalis cardinalis')?.placeName, 'Shapwick Heath');
    expect(reopened.of('Cardinalis cardinalis')?.count, 2);

    detections.dispose();
  });

  test('recordLiveDetection returns new discovery once and null on repeats or ignored labels', () async {
    final settings = await Settings.load(root);
    final journal = await JournalStore.open(root);

    final first = Detection(
      id: 1,
      sessionUuid: 'ses-1',
      model: 'bnl-v3-10k',
      sci: 'Cardinalis cardinalis',
      common: 'Northern Cardinal',
      confidence: 0.91,
      at: DateTime(2026, 12, 3, 8, 10),
      lat: 51.14,
      lon: -2.82,
    );
    final discovered = journal.recordLiveDetection(
      first,
      settings: settings,
      placeName: 'Ham Wall',
    );
    expect(discovered, isNotNull);
    expect(discovered!.sci, 'Cardinalis cardinalis');
    expect(discovered.placeName, 'Ham Wall');
    expect(journal.activeCount(settings), 1);

    final repeat = Detection(
      id: 2,
      sessionUuid: 'ses-1',
      model: 'bnl-v3-10k',
      sci: 'Cardinalis cardinalis',
      common: 'Northern Cardinal',
      confidence: 0.94,
      at: DateTime(2026, 12, 3, 8, 15),
    );
    final repeatResult = journal.recordLiveDetection(repeat, settings: settings);
    expect(repeatResult, isNull);
    expect(journal.of('Cardinalis cardinalis')?.count, 2);
    expect(journal.of('Cardinalis cardinalis')?.lastSeenAt, DateTime(2026, 12, 3, 8, 15));

    final ignored = Detection(
      id: 3,
      sessionUuid: 'ses-1',
      model: 'bnl-v3-10k',
      sci: 'Canis lupus familiaris',
      common: 'Dog',
      confidence: 0.95,
      at: DateTime(2026, 12, 3, 8, 20),
    );
    expect(journal.recordLiveDetection(ignored, settings: settings), isNull);
    expect(journal.activeCount(settings), 1);
    await journal.saved;
  });

  test('mergeFromSyncJson keeps earliest firstSeenAt, max count, and non-null metadata', () async {
    final settings = await Settings.load(root);
    final journal = await JournalStore.open(root);
    journal.recordLiveDetection(
      Detection(
        id: 1,
        sessionUuid: 'ses-mac',
        model: 'bnl-v3-10k',
        sci: 'Erithacus rubecula',
        common: 'European Robin',
        confidence: 0.85,
        at: DateTime(2026, 12, 2, 9, 0),
      ),
      settings: settings,
    );

    final changed = journal.mergeFromSyncJson({
      'version': 1,
      'entries': [
        {
          'sci': 'Erithacus rubecula',
          'common': 'European Robin',
          'firstSeenAt': DateTime(2026, 11, 20, 7, 30).toUtc().toIso8601String(),
          'lastSeenAt': DateTime(2026, 12, 1, 16, 0).toUtc().toIso8601String(),
          'count': 12,
          'placeName': 'Loxley Wood',
          'updatedAt': 999,
        },
        {
          'sci': 'Strix aluco',
          'common': 'Tawny Owl',
          'firstSeenAt': DateTime(2026, 11, 22, 22, 0).toUtc().toIso8601String(),
          'lastSeenAt': DateTime(2026, 11, 22, 22, 15).toUtc().toIso8601String(),
          'count': 3,
          'updatedAt': 888,
        },
      ],
    });

    expect(changed, isTrue);
    expect(journal.activeCount(settings), 2);
    final robin = journal.of('Erithacus rubecula')!;
    expect(robin.firstSeenAt, DateTime(2026, 11, 20, 7, 30));
    expect(robin.lastSeenAt, DateTime(2026, 12, 2, 9, 0));
    expect(robin.count, 12);
    expect(robin.placeName, 'Loxley Wood');
    expect(journal.of('Strix aluco')?.common, 'Tawny Owl');
    await journal.saved;
  });

  test('SpeciesNotifier formats exact message, respects toggle, and deduplicates per session', () async {
    final settings = await Settings.load(root);
    final delivered = <({String title, String body, String? id, String? sci})>[];
    var permissionCalls = 0;

    final notifier = SpeciesNotifier(
      settings,
      requestPermission: () async {
        permissionCalls++;
        return true;
      },
      deliver: ({required String title, required String body, String? id, String? sci}) async {
        delivered.add((title: title, body: body, id: id, sci: sci));
        return true;
      },
    );

    expect(await notifier.ensurePermission(), isTrue);
    expect(permissionCalls, 1);

    final sent = await notifier.notifyNewSpecies(
      sci: 'Cardinalis cardinalis',
      common: 'Northern Cardinal',
    );
    expect(sent, isTrue);
    expect(delivered, hasLength(1));
    expect(delivered.single.title, 'Birdsongs.ai');
    expect(delivered.single.body, 'Aye lovely a Northern Cardinal! ❤️‍🔥');
    expect(delivered.single.sci, 'Cardinalis cardinalis');

    // Duplicate notification for same species in one session is suppressed.
    expect(
      await notifier.notifyNewSpecies(sci: 'Cardinalis cardinalis', common: 'Northern Cardinal'),
      isFalse,
    );
    expect(delivered, hasLength(1));

    // Disabling notifications prevents delivery.
    settings.notifyNewSpecies = false;
    expect(
      await notifier.notifyNewSpecies(sci: 'Erithacus rubecula', common: 'European Robin'),
      isFalse,
    );
    expect(delivered, hasLength(1));

    // Test mode (notifyAllSpecies) delivers repeated detections with distinct IDs
    // even when notifyNewSpecies is disabled.
    settings.notifyAllSpecies = true;
    expect(await notifier.ensurePermission(force: true), isTrue);
    expect(
      await notifier.notifyAnySpecies(sci: 'Erithacus rubecula', common: 'European Robin'),
      isTrue,
    );
    expect(
      await notifier.notifyAnySpecies(sci: 'Erithacus rubecula', common: 'European Robin'),
      isTrue,
    );
    expect(delivered, hasLength(3));
    expect(delivered[1].body, 'Aye lovely a European Robin! ❤️‍🔥');
    expect(delivered[1].id, isNot(delivered[2].id));

    expect(await notifier.sendTestNotification(), isTrue);
    expect(delivered, hasLength(4));
    expect(delivered[3].body, 'Aye lovely a Northern Cardinal! ❤️‍🔥');
  });

  test('syncFromDetections(reconcileLocal: true) preserves ignored & remote entries and updates local discovery metadata', () async {
    final settings = await Settings.load(root);
    final journal = await JournalStore.open(root);
    final store = await DetectionStore.open(root);

    final ses = await store.startSession(at: DateTime(2026, 12, 5, 7, 0));
    ses.placeName = 'Somerset Levels';
    await store.add(
      model: 'bnl-v3-10k',
      sci: 'Erithacus rubecula',
      common: 'European Robin',
      confidence: 0.72,
      at: DateTime(2026, 12, 5, 7, 5),
      session: ses,
    );
    await store.add(
      model: 'bnl-v3-10k',
      sci: 'Erithacus rubecula',
      common: 'European Robin',
      confidence: 0.94,
      at: DateTime(2026, 12, 5, 8, 15),
      session: ses,
    );
    await store.add(
      model: 'bnl-v3-10k',
      sci: 'Columba palumbus',
      common: 'Woodpigeon',
      confidence: 0.88,
      at: DateTime(2026, 12, 5, 7, 10),
      session: ses,
    );
    await store.endSession(ses, at: DateTime(2026, 12, 5, 8, 30));

    // Seed an entry from a remote session not yet downloaded locally.
    journal.mergeFromSyncJson({
      'version': 1,
      'entries': [
        {
          'sci': 'Alcedo atthis',
          'common': 'Common Kingfisher',
          'firstSeenAt': DateTime(2026, 11, 20, 9, 0).toUtc().toIso8601String(),
          'lastSeenAt': DateTime(2026, 11, 20, 9, 0).toUtc().toIso8601String(),
          'count': 1,
          'firstSessionUuid': 'remote-unfetched-ses',
          'updatedAt': 100,
        },
      ],
    });
    journal.syncFromDetections(store, settings, reconcileLocal: true);

    // Ignore Woodpigeon, and remove the earliest Robin detection locally.
    settings.ignoredSpecies.add('Columba palumbus');
    await store.deleteDetection(store.all.firstWhere((d) => d.sci == 'Erithacus rubecula'));

    journal.syncFromDetections(store, settings, reconcileLocal: true);

    expect(journal.of('Columba palumbus'), isNotNull); // Ignored species preserved in ledger
    expect(journal.of('Alcedo atthis'), isNotNull); // Remote session ref preserved
    final robin = journal.of('Erithacus rubecula')!;
    expect(robin.count, 1);
    expect(robin.firstSeenAt, DateTime(2026, 12, 5, 8, 15));
    expect(robin.confidence, 0.94);
    await journal.saved;
    await store.flush();
  });
}
