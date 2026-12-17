import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:birdsong_app/native/bundled_slot1_audio.dart';
import 'package:birdsong_app/native/bundled_sonographs.dart';
import 'package:birdsong_app/native/reference_audio.dart';
import 'package:birdsong_app/native/species_traits.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('ReferenceAudio.extractPeakWindowFromPcm16 keeps short clips and selects loudest window', () {
    Uint8List buildPcm16(int seconds, double Function(int sec) amplitude) {
      const rate = 48000;
      final out = Uint8List(seconds * rate * 2);
      final bd = ByteData.sublistView(out);
      for (var s = 0; s < seconds; s++) {
        final v = (amplitude(s) * 32000).round().clamp(-32768, 32767);
        for (var i = 0; i < rate; i++) {
          final sign = (i % 2 == 0) ? v : -v;
          bd.setInt16((s * rate + i) * 2, sign, Endian.little);
        }
      }
      return out;
    }

    final shortPcm = buildPcm16(3, (_) => 0.4);
    final shortOut = ReferenceAudio.extractPeakWindowFromPcm16(shortPcm);
    expect(shortOut.length, 3 * 48000);

    // 10s buffer where seconds 4..9 are loudest -> should pick 6s starting at 4s
    final longPcm = buildPcm16(10, (s) => (s >= 4 && s <= 9) ? 0.8 : 0.05);
    final longOut = ReferenceAudio.extractPeakWindowFromPcm16(longPcm);
    expect(longOut.length, 6 * 48000);
    expect(longOut.first.abs(), greaterThan(0.5));

    // Curated window slicing picks exact [startSec, endSec] timestamps
    final winOut = ReferenceAudio.extractWindowFromPcm16(longPcm, startSec: 1.0, endSec: 3.0);
    expect(winOut.length, 2 * 48000);
    expect(winOut.first.abs(), lessThan(0.1));

    // Out-of-bounds timestamps on a pre-trimmed 6s clip fall back to peak window
    // instead of returning a 1-sample blank slice.
    final preTrimmed6s = buildPcm16(6, (_) => 0.6);
    final fallbackOut = ReferenceAudio.extractWindowFromPcm16(preTrimmed6s, startSec: 18.0, endSec: 24.0);
    expect(fallbackOut.length, 6 * 48000);
  });

  test('ReferenceAudio.isValidSpectrogramBmp rejects tiny broken BMPs and accepts HD BMPs', () {
    Uint8List bmpHeader(int width, int height) {
      final bytes = Uint8List(54);
      final bd = ByteData.sublistView(bytes);
      bd.setUint8(0, 0x42);
      bd.setUint8(1, 0x4D);
      bd.setInt32(18, width, Endian.little);
      bd.setInt32(22, height, Endian.little);
      return bytes;
    }

    expect(ReferenceAudio.isValidSpectrogramBmp(bmpHeader(1, 400)), isFalse);
    expect(ReferenceAudio.isValidSpectrogramBmp(bmpHeader(1280, 400)), isTrue);
    expect(ReferenceAudio.isValidSpectrogramBmp(Uint8List(10)), isFalse);
  });

  test('BundledSlot1Audio ignores raw untrimmed start/end timestamps for asset: clips', () {
    final bundled = BundledSlot1Audio.fromManifestJson(jsonEncode({
      'version': 1,
      'species': {
        'strix-aluco': {
          'slug': 'strix-aluco',
          'sci': 'Strix aluco',
          'asset': 'assets/audio/slot1/strix-aluco.m4a',
          'url': 'asset:assets/audio/slot1/strix-aluco.m4a',
          'duration_sec': 6.0,
          'start_sec': 18.0,
          'end_sec': 24.0,
        },
      },
    }));
    final clip = bundled.clipFor('Strix aluco');
    expect(clip, isNotNull);
    expect(clip!.startSec, isNull);
    expect(clip.endSec, isNull);
  });

  test('ReferenceAudio.clipsFor prioritises curated SQLite reference_audio clips over network', () async {
    final gzBytes = File('assets/data/species.db.gz').readAsBytesSync();
    final tmp = await Directory.systemTemp.createTemp('ref_audio_sqlite_');
    addTearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });
    final traits = SpeciesTraits.forTesting(File('${tmp.path}/traits.json'));
    traits.loadBundledDatabaseFromGzip(gzBytes, File('${tmp.path}/species.db'));
    try {
      final refAudio = ReferenceAudio.test(tmp);
      final owlClips = await refAudio.clipsFor('Strix aluco', traits: traits, bundled: BundledSlot1Audio.none());
      expect(owlClips, isNotEmpty);
      expect(owlClips.first.url, startsWith('https://xeno-canto.org/'));
      expect(owlClips.first.startSec, isNotNull);
      expect(owlClips.first.endSec, greaterThan(owlClips.first.startSec!));
      expect(owlClips.first.qualityScore, greaterThan(100));

      // Bundled Slot 1 takes Slot 1 priority and deduplicates its matching XC ID against SQLite.
      final bundled = BundledSlot1Audio.fromManifestJson(jsonEncode({
        'version': 1,
        'species': {
          'strix-aluco': {
            'slug': 'strix-aluco',
            'sci': 'Strix aluco',
            'asset': 'assets/audio/slot1/strix-aluco.m4a',
            'url': 'asset:assets/audio/slot1/strix-aluco.m4a',
            'xc_id': '1189421',
            'page_url': 'https://xeno-canto.org/1189421',
            'label': 'Song',
            'source': 'Xeno-canto',
            'recordist': 'Tahvo Repo',
            'start_sec': 18.0,
            'end_sec': 24.0,
            'qa_score': 100,
          },
        },
      }));
      final withBundled = await refAudio.clipsFor('Strix aluco', traits: traits, bundled: bundled);
      expect(withBundled, isNotEmpty);
      expect(withBundled.first.url, 'asset:assets/audio/slot1/strix-aluco.m4a');
      expect(BundledSlot1Audio.slugFromUrl(withBundled.first.url), 'strix-aluco');
      expect(
        withBundled.where((c) => (c.pageUrl ?? '').contains('/1189421') || c.url.contains('/1189421')),
        hasLength(1),
      );
    } finally {
      traits.dispose();
    }
  });

  test('ReferenceAudio.isApplePlayable accepts MP3/M4A/WAV and rejects OGG/Opus', () {
    expect(ReferenceAudio.isApplePlayable('https://xeno-canto.org/12345/download', mime: 'audio/mpeg'), isTrue);
    expect(ReferenceAudio.isApplePlayable('https://static.inaturalist.org/sounds/99.m4a'), isTrue);
    expect(ReferenceAudio.isApplePlayable('https://example.com/clip.wav'), isTrue);
    expect(ReferenceAudio.isApplePlayable('https://upload.wikimedia.org/bird.ogg', mime: 'audio/ogg'), isFalse);
    expect(ReferenceAudio.isApplePlayable('https://example.com/clip.opus'), isFalse);
  });

  test('ReferenceAudio parses GBIF Xeno-canto & iNaturalist sounds and selects diverse Song + Call', () {
    final gbif = ReferenceAudio.parseGbifSounds({
      'results': [
        {
          'datasetName': 'Xeno-canto - Bird sounds from around the world',
          'recordedBy': 'Jane Birder',
          'locality': 'Somerset',
          'country': 'United Kingdom',
          'occurrenceRemarks': 'Morning song from oak tree',
          'references': 'https://xeno-canto.org/1001',
          'media': [
            {
              'type': 'Sound',
              'format': 'audio/mpeg',
              'identifier': 'https://xeno-canto.org/1001/download',
            },
            {
              'type': 'Sound',
              'format': 'audio/ogg',
              'identifier': 'https://example.com/skip.ogg',
            },
          ],
        },
        {
          'datasetName': 'Xeno-canto - Bird sounds from around the world',
          'recordedBy': 'Sam Field',
          'country': 'France',
          'occurrenceRemarks': 'Sharp alarm call',
          'media': [
            {
              'type': 'Sound',
              'format': 'audio/mpeg',
              'identifier': 'https://xeno-canto.org/1002/download',
            },
          ],
        },
      ],
    });
    expect(gbif.length, 2);
    expect(gbif[0].label, 'Song');
    expect(gbif[0].source, 'Xeno-canto');
    expect(gbif[1].label, 'Alarm call');

    final inat = ReferenceAudio.parseInatSounds({
      'results': [
        {
          'place_guess': 'Bristol, UK',
          'description': 'Flight call overhead',
          'uri': 'https://www.inaturalist.org/observations/42',
          'user': {'name': 'Ed'},
          'sounds': [
            {'file_url': 'https://static.inaturalist.org/sounds/42.m4a', 'file_content_type': 'audio/mp4'},
          ],
        },
      ],
    });
    expect(inat.length, 1);
    expect(inat.first.label, 'Flight call');
    expect(inat.first.source, 'iNaturalist');

    final picked = ReferenceAudio.pickDiverseClips([...inat, ...gbif], limit: 2);
    expect(picked.length, 2);
    expect(picked.map((c) => c.label), containsAll(['Song', 'Alarm call']));
  });

  test('ReferenceAudio.pickDiverseClips ranks clean/voted clips above noisy or low-grade clips', () {
    final noisy = ReferenceAudio.parseGbifSounds({
      'results': [
        {
          'datasetName': 'Xeno-canto',
          'occurrenceRemarks': 'Faint nocturnal flight call with wind and traffic noise, quality: D',
          'media': [
            {'type': 'Sound', 'format': 'audio/mpeg', 'identifier': 'https://xeno-canto.org/9001/download'},
          ],
        },
        {
          'datasetName': 'Xeno-canto',
          'occurrenceRemarks': 'Clear morning song close up, quality: A',
          'media': [
            {'type': 'Sound', 'format': 'audio/mpeg', 'identifier': 'https://xeno-canto.org/9002/download'},
          ],
        },
      ],
    });
    final votedInat = ReferenceAudio.parseInatSounds({
      'results': [
        {
          'description': 'Sharp call in hawthorn',
          'faves_count': 4,
          'sounds': [
            {'file_url': 'https://static.inaturalist.org/sounds/88.m4a', 'file_content_type': 'audio/mp4'},
          ],
        },
      ],
    });
    final picked = ReferenceAudio.pickDiverseClips([...noisy, ...votedInat], limit: 2);
    expect(picked.map((c) => c.url), ['https://xeno-canto.org/9002/download', 'https://static.inaturalist.org/sounds/88.m4a']);

    final smallPoolPicked = ReferenceAudio.pickDiverseClips([...noisy, ...votedInat], limit: 4);
    expect(smallPoolPicked.first.url, 'https://xeno-canto.org/9002/download');
    expect(smallPoolPicked.last.url, 'https://xeno-canto.org/9001/download');
  });

  test('ReferenceAudio keeps cached entries usable after schema upgrade', () async {
    final tmp = await Directory.systemTemp.createTemp('ref_audio_schema_');
    addTearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });
    final cacheFile = File('${tmp.path}/reference_audio_cache.json');
    await cacheFile.writeAsString(jsonEncode({
      'schema': 1,
      'Erithacus rubecula': {
        't': DateTime.now().millisecondsSinceEpoch,
        'v': [
          {
            'url': 'https://xeno-canto.org/12345/download',
            'label': 'Song',
            'source': 'Xeno-canto',
          },
        ],
      },
    }));

    final ref = ReferenceAudio.test(tmp);
    await ref.loadCacheForTest();
    final clips = ref.cachedClipsForTest('Erithacus rubecula');
    expect(clips, isNotNull);
    expect(clips!.single.url, 'https://xeno-canto.org/12345/download');
  });

  test('BundledSonographs resolves direct slugs, BirdNET aliases, and ignores unknown species', () {
    final store = BundledSonographs.fromManifestJson(jsonEncode({
      'version': 1,
      'species': {
        'strix-aluco': 'assets/sonographs/uk/strix-aluco.webp',
        'nannus-troglodytes': 'assets/sonographs/uk/nannus-troglodytes.webp',
      },
    }));

    final owl = store.entryFor('Strix aluco');
    expect(owl, isNotNull);
    expect(owl!.slug, 'strix-aluco');
    expect(owl.assetPath, 'assets/sonographs/uk/strix-aluco.webp');

    final wrenAlias = store.entryFor('Troglodytes troglodytes');
    expect(wrenAlias, isNotNull);
    expect(wrenAlias!.slug, 'nannus-troglodytes');
    expect(wrenAlias.assetPath, 'assets/sonographs/uk/nannus-troglodytes.webp');

    expect(store.entryFor('Turdus migratorius'), isNull);
  });

  test('ReferenceAudio.bundledSonogramFileFor resolves downloaded NonUK pack files', () async {
    final tmp = await Directory.systemTemp.createTemp('non_uk_sono_');
    addTearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });
    final packDir = Directory('${tmp.path}/sonographs/non_uk');
    await packDir.create(recursive: true);
    final packFile = File('${packDir.path}/turdus-migratorius.webp')..writeAsBytesSync(const [1, 2, 3, 4]);

    final ref = ReferenceAudio.test(tmp);
    final found = await ref.bundledSonogramFileFor('Turdus migratorius', bundledSonographs: BundledSonographs.none());
    expect(found, isNotNull);
    expect(found!.path, packFile.path);
  });

  test('ReferenceAudio.clipsFor and cachedFileFor serve downloaded UK Slot 1 & 2 audio packs offline', () async {
    final tmp = await Directory.systemTemp.createTemp('uk_audio_pack_');
    addTearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });
    final packDir = Directory('${tmp.path}/audio_packs/uk');
    await packDir.create(recursive: true);
    final s1File = File('${packDir.path}/strix-aluco_slot1.m4a')..writeAsBytesSync(const [1, 2, 3]);
    final s2File = File('${packDir.path}/strix-aluco_slot2.m4a')..writeAsBytesSync(const [4, 5, 6]);
    await File('${packDir.path}/manifest.json').writeAsString(jsonEncode({
      'version': 1,
      'species': {
        'strix-aluco': [
          {
            'slot': 1,
            'file': 'strix-aluco_slot1.m4a',
            'xc_id': '1189421',
            'page_url': 'https://xeno-canto.org/1189421',
            'label': 'Song',
            'source': 'Xeno-canto',
            'qa_score': 100,
          },
          {
            'slot': 2,
            'file': 'strix-aluco_slot2.m4a',
            'xc_id': '1189424',
            'page_url': 'https://xeno-canto.org/1189424',
            'label': 'Call',
            'source': 'Xeno-canto',
            'qa_score': 98,
          },
        ],
      },
    }));

    final bundled = BundledSlot1Audio.fromManifestJson(jsonEncode({
      'version': 1,
      'species': {
        'strix-aluco': {
          'slug': 'strix-aluco',
          'sci': 'Strix aluco',
          'asset': 'assets/audio/slot1/strix-aluco.m4a',
          'url': 'asset:assets/audio/slot1/strix-aluco.m4a',
          'xc_id': '1189421',
          'page_url': 'https://xeno-canto.org/1189421',
          'label': 'Song',
          'qa_score': 100,
        },
      },
    }));

    final ref = ReferenceAudio.test(tmp);
    final clips = await ref.clipsFor('Strix aluco', limit: 2, bundled: bundled);
    expect(clips.length, 2);
    // Slot 1 keeps bundled asset: URL (preserving animated plate sync); Slot 2 comes from offline pack!
    expect(clips[0].url, 'asset:assets/audio/slot1/strix-aluco.m4a');
    expect(clips[1].url, 'file:${s2File.path}');
    final resolvedS2 = await ref.cachedFileFor(clips[1]);
    expect(resolvedS2?.path, s2File.path);
    expect(s1File.existsSync(), isTrue);
  });
}
