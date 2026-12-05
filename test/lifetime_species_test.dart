import 'dart:convert';
import 'dart:io';

import 'package:birdsong_app/engine/taxonomy_canonicalizer.dart';
import 'package:birdsong_app/settings.dart';
import 'package:birdsong_app/store/detection_store.dart';
import 'package:birdsong_app/store/journal_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Phase 1: taxonomy canonicalizer collapses V2.4/V3.0 synonyms and prevents duplicate lifer alerts', () async {
    final dir = await Directory.systemTemp.createTemp('bs_phase1_');
    addTearDown(() => dir.delete(recursive: true));

    expect(TaxonomyCanonicalizer.canonical('Emberiza schoeniclus'), 'Schoeniclus schoeniclus');
    expect(TaxonomyCanonicalizer.canonical('Troglodytes troglodytes'), 'Nannus troglodytes');
    expect(TaxonomyCanonicalizer.canonical('Erithacus rubecula'), 'Erithacus rubecula');

    final settings = await Settings.load(dir);
    final journal = await JournalStore.open(dir);

    final first = Detection(
      id: 1,
      model: 'birdnet-v24',
      sci: 'Emberiza schoeniclus',
      common: 'Common Reed Bunting',
      confidence: 0.88,
      at: DateTime(2026, 5, 1, 7, 0),
    );
    final discovered1 = journal.recordLiveDetection(first, settings: settings);
    expect(discovered1, isNotNull);
    expect(discovered1!.sci, 'Schoeniclus schoeniclus');
    expect(journal.of('Emberiza schoeniclus'), isNotNull);
    expect(journal.of('Schoeniclus schoeniclus'), isNotNull);

    // Later detection under the V3.0 name must NOT fire a second lifer alert.
    final second = Detection(
      id: 2,
      model: 'birdnet-v30',
      sci: 'Schoeniclus schoeniclus',
      common: 'Common Reed Bunting',
      confidence: 0.93,
      at: DateTime(2026, 5, 2, 7, 30),
    );
    final discovered2 = journal.recordLiveDetection(second, settings: settings);
    expect(discovered2, isNull);
    expect(journal.entries.length, 1);
    expect(journal.of('Schoeniclus schoeniclus')!.count, 2);
    await journal.saved;
  });

  test('Phase 1 & 3: marking sole detection wrong or deleting session reconciles JournalStore', () async {
    final dir = await Directory.systemTemp.createTemp('bs_phase13_');
    addTearDown(() => dir.delete(recursive: true));

    final settings = await Settings.load(dir);
    final store = await DetectionStore.open(dir);
    final journal = await JournalStore.open(dir);
    store.onReconcileJournal = () => journal.syncFromDetections(store, settings, reconcileLocal: true);

    final t0 = DateTime(2026, 6, 1, 8, 0);
    final ses = await store.startSession(at: t0);
    final d1 = await store.add(
      model: 'birdnet-v30',
      sci: 'Erithacus rubecula',
      common: 'European Robin',
      confidence: 0.90,
      at: t0.add(const Duration(seconds: 5)),
      session: ses,
    );
    final d2 = await store.add(
      model: 'birdnet-v30',
      sci: 'Turdus merula',
      common: 'Eurasian Blackbird',
      confidence: 0.85,
      at: t0.add(const Duration(seconds: 15)),
      session: ses,
      source: 'manual',
      evidence: 'seen',
      note: 'Perched on garden fence',
    );
    await store.endSession(ses, at: t0.add(const Duration(minutes: 1)));

    journal.syncFromDetections(store, settings);
    expect(journal.entries.length, 2);

    // Mark Robin as wrong -> drops from Field Notes and stamps reviewedAt.
    await store.setReview(d1, 'wrong', note: 'Was a squeaky gate');
    expect(d1.reviewedAt, isNotNull);
    expect(d1.note, 'Was a squeaky gate');
    expect(journal.of('Erithacus rubecula'), isNull);
    expect(journal.alertedSpecies.contains('Erithacus rubecula'), isFalse);
    expect(journal.of('Turdus merula'), isNotNull);

    // Verify metadata round-trip on reload.
    await store.flush();
    final reopened = await DetectionStore.open(dir);
    final reloaded2 = reopened.all.firstWhere((d) => d.uuid == d2.uuid);
    expect(reloaded2.source, 'manual');
    expect(reloaded2.evidence, 'seen');
    expect(reloaded2.note, 'Perched on garden fence');
    final reloaded1 = reopened.all.firstWhere((d) => d.uuid == d1.uuid);
    expect(reloaded1.reviewStatus, 'wrong');
    expect(reloaded1.reviewedAt, isNotNull);

    // Deleting the session reconciles Blackbird out of Field Notes too.
    await store.deleteSession(ses);
    expect(journal.of('Turdus merula'), isNull);
    await journal.saved;
    await store.flush();
  });

  test('Phase 2: Detection endAt serializes as endTimestamp and computes bout duration', () async {
    final t0 = DateTime(2026, 6, 1, 9, 0, 0);
    final t1 = t0.add(const Duration(seconds: 14));
    final d = Detection(
      id: 7,
      model: 'birdnet-v30',
      sci: 'Sylvia atricapilla',
      common: 'Eurasian Blackcap',
      confidence: 0.91,
      at: t0,
      endAt: t1,
      windowSeconds: 3.0,
    );
    expect(d.duration, const Duration(seconds: 14));

    final json = d.toJson();
    expect(json['endTimestamp'], isNotNull);
    final parsed = Detection.fromJson(json);
    expect(parsed.endAt, t1);
    expect(parsed.duration, const Duration(seconds: 14));
  });

  test('Phase 4: checkpointed session recovers cleanly on reopen with latest detection/track time', () async {
    final dir = await Directory.systemTemp.createTemp('bs_phase4_');
    addTearDown(() => dir.delete(recursive: true));

    final t0 = DateTime(2026, 6, 2, 6, 30, 0);
    final store = await DetectionStore.open(dir);
    final ses = await store.startSession(at: t0);
    expect(ses.checkpoint, isTrue);

    await store.add(
      model: 'birdnet-v30',
      sci: 'Fringilla coelebs',
      common: 'Common Chaffinch',
      confidence: 0.89,
      at: t0.add(const Duration(minutes: 2)),
      endAt: t0.add(const Duration(minutes: 2, seconds: 12)),
      session: ses,
    );
    store.addTrackPoint(ses, TrackPoint(at: t0.add(const Duration(minutes: 3)), lat: 51.5, lon: -0.1));
    await store.flush();

    // Simulate process kill (never called endSession): session.json has checkpoint: true.
    final rawJson = jsonDecode(
      await File('${store.dirOf(ses).path}/session.json').readAsString(),
    ) as Map<String, dynamic>;
    expect(rawJson['checkpoint'], isTrue);

    // Reopen recovers the session cleanly.
    final reopened = await DetectionStore.open(dir);
    expect(reopened.sessions.length, 1);
    final recovered = reopened.sessions.first;
    expect(recovered.live, isFalse);
    expect(recovered.checkpoint, isFalse);
    expect(recovered.stopReason, 'interrupted');
    expect(recovered.end, t0.add(const Duration(minutes: 3)));
  });
}
