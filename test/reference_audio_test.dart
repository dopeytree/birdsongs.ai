import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:birdsong_app/native/reference_audio.dart';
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
}
