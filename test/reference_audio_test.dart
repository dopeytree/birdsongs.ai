import 'package:birdsong_app/native/reference_audio.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
}
