import 'dart:io';

import 'package:birdsong_app/store/codex_curation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('CodexCurationStore tracks wrong/correct images, metadata overrides, audit log & persistence', () async {
    final tmp = await Directory.systemTemp.createTemp('birdsongs_curation_test_');
    addTearDown(() => tmp.delete(recursive: true));

    final store = await CodexCurationStore.open(tmp);
    const deer = 'Cervus elaphus';
    const jellyfishUrl = 'https://upload.wikimedia.org/jellyfish_mistake.jpg';
    const realDeerUrl = 'https://upload.wikimedia.org/cervus_elaphus_1880.jpg';

    store.setImageVerdict(deer, jellyfishUrl, CurationVerdict.wrong, note: 'Was a jellyfish');
    expect(store.isImageRejected(deer, jellyfishUrl), isTrue);
    expect(store.rejectedImageCount, 1);

    store.setImageVerdict(deer, realDeerUrl, CurationVerdict.correct);
    expect(store.isImageVerified(deer, realDeerUrl), isTrue);
    expect(store.of(deer)?.preferredImageUrl, realDeerUrl);

    store.updateMetadata(
      deer,
      commonOverride: 'Scottish Red Deer',
      familyOverride: 'Cervidae',
      regionOverride: 'Europe & Western Asia',
      wingspanCmOverride: null,
      massGramsOverride: 160000,
      notes: 'Verified vintage plate',
      addedTags: const {'nocturnal'},
    );
    store.setFieldVerdict(deer, 'overall', CurationVerdict.correct);
    await store.saved;

    // Reload from disk and verify everything persisted cleanly
    final reloaded = await CodexCurationStore.open(tmp);
    expect(reloaded.commonName(deer, 'Red Deer'), 'Scottish Red Deer');
    expect(reloaded.isImageRejected(deer, jellyfishUrl), isTrue);
    expect(reloaded.isImageVerified(deer, realDeerUrl), isTrue);
    expect(reloaded.of(deer)?.massGramsOverride, 160000);
    expect(reloaded.of(deer)?.addedTags, contains('nocturnal'));
    expect(reloaded.events.length, greaterThanOrEqualTo(3));
    expect(reloaded.exportJson(), contains('jellyfish_mistake.jpg'));
  });

  test('CodexCurationStore iCloud sync merge unions rejected images across devices', () async {
    final tmpA = await Directory.systemTemp.createTemp('birdsongs_curation_a_');
    final tmpB = await Directory.systemTemp.createTemp('birdsongs_curation_b_');
    addTearDown(() => tmpA.delete(recursive: true));
    addTearDown(() => tmpB.delete(recursive: true));

    final a = await CodexCurationStore.open(tmpA);
    final b = await CodexCurationStore.open(tmpB);

    a.setImageVerdict('Cervus elaphus', 'https://example.com/bad1.jpg', CurationVerdict.wrong);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    b.setImageVerdict('Cervus elaphus', 'https://example.com/bad2.jpg', CurationVerdict.wrong);
    b.updateMetadata('Erithacus rubecula', notes: 'Garden regular');
    await a.saved;
    await b.saved;

    expect(a.mergeFromSyncJson(b.toSyncJson()), isTrue);
    expect(a.isImageRejected('Cervus elaphus', 'https://example.com/bad1.jpg'), isTrue);
    expect(a.isImageRejected('Cervus elaphus', 'https://example.com/bad2.jpg'), isTrue);
    expect(a.of('Erithacus rubecula')?.notes, 'Garden regular');
  });
}
