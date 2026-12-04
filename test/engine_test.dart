import 'dart:math' as math;
import 'dart:typed_data';

import 'package:birdsong_app/engine/labels.dart';
import 'package:birdsong_app/engine/resampler.dart';
import 'package:birdsong_app/engine/ring_buffer.dart';
import 'package:birdsong_app/store/detection_store.dart';
import 'package:birdsong_app/store/media.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:birdsong_app/ui/format.dart';

void main() {
  group('labels', () {
    test('BirdNET underscore format, sound classes marked', () {
      final l = parseLabels('Turdus merula_Eurasian Blackbird\nEngine_Engine\nHuman vocal_Human vocal\n');
      expect(l.length, 3);
      expect(l[0].sci, 'Turdus merula');
      expect(l[0].common, 'Eurasian Blackbird');
      expect(l[0].animal, isTrue);
      expect(l[1].animal, isFalse);
      expect(l[2].animal, isFalse);
    });

    test('BirdNET Live CSV with header', () {
      final l = parseLabels('idx;birdnet_id;sci_name;com_name;class\n'
          '0;BN00001;Abeillia abeillei;Emerald-chinned Hummingbird;Aves\n'
          '1;BN00002;Music;Music;Environmental\n'
          '2;BN00003;Siren;Siren;Environmental\n'
          '3;BN00004;Motor vehicle;Motor vehicle;Mechanical\n'
          '4;BN00005;Homo sapiens;Human;Mammalia\n');
      expect(l.length, 5);
      expect(l[0].sci, 'Abeillia abeillei');
      expect(l[0].common, 'Emerald-chinned Hummingbird');
      expect(l[0].animal, isTrue);
      expect(l[1].animal, isFalse);
      expect(l[2].animal, isFalse);
      expect(l[3].animal, isFalse);
      expect(l[4].animal, isFalse);
    });

    test('geomodel tab rows', () {
      final l = parseLabels('BN00001\tAbeillia abeillei\tEmerald-chinned Hummingbird\n');
      expect(l.single.sci, 'Abeillia abeillei');
      expect(l.single.common, 'Emerald-chinned Hummingbird');
    });

    test('Perch scientific names only', () {
      final l = parseLabels('Strix aluco\nDog\n');
      expect(l[0].sci, 'Strix aluco');
      expect(l[0].animal, isTrue);
      expect(l[1].animal, isFalse);
      expect(namesOf(parseLabels('Strix aluco_Tawny Owl'))['Strix aluco'], 'Tawny Owl');
    });
  });

  group('resampler', () {
    test('48 kHz to 32 kHz keeps a 1 kHz tone and the length', () {
      final r = Resampler(48000, 32000);
      final input = Float32List(48000);
      for (var i = 0; i < input.length; i++) {
        input[i] = 0.5 * math.sin(2 * math.pi * 1000 * i / 48000);
      }
      // Feed in uneven chunks, as the microphone does.
      final out = <double>[];
      var at = 0;
      for (final n in [1000, 4096, 333, 20000, 22571]) {
        out.addAll(r.process(Float32List.sublistView(input, at, at + n)));
        at += n;
      }
      expect(out.length, closeTo(32000, 40));
      // Amplitude after the filter has settled.
      var peak = 0.0;
      for (final v in out.skip(1000).take(30000)) {
        peak = math.max(peak, v.abs());
      }
      expect(peak, closeTo(0.5, 0.03));
    });
  });

  group('ring buffer', () {
    test('latest wraps round', () {
      final b = RingBuffer(5);
      b.add(Float32List.fromList([1, 2, 3]));
      b.add(Float32List.fromList([4, 5, 6, 7]));
      expect(b.latest(4), [4, 5, 6, 7]);
      expect(b.latest(6), isNull);
    });
  });

  group('media', () {
    test('wav header', () {
      final wav = encodeWav(Float32List(100), 48000);
      expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
      expect(wav.length, 44 + 200);
    });

    test('spectrogram is a BMP', () {
      final bmp = spectrogramBmp(Float32List(48000), 48000);
      expect(String.fromCharCodes(bmp.sublist(0, 2)), 'BM');
    });
  });

  group('sessions', () {
    test('older detections split at gaps of over 30 minutes', () {
      final t0 = DateTime(2026, 11, 18, 6);
      final times = [
        t0,
        t0.add(const Duration(minutes: 10)),
        t0.add(const Duration(minutes: 35)), // 25 min gap: same session
        t0.add(const Duration(hours: 3)), // new session
      ];
      final spans = groupIntoSpans(times, legacySessionGap);
      expect(spans.length, 2);
      expect(spans.first.$2, times[2]);
      expect(spans.last.$1, times[3]);
    });

    test('a live session holds everything after its start', () {
      final s = Session(id: 1, start: DateTime(2026, 11, 18, 6));
      expect(s.contains(DateTime(2026, 11, 19)), isTrue);
      s.end = DateTime(2026, 11, 18, 7);
      expect(s.contains(DateTime(2026, 11, 18, 8)), isFalse);
      expect(s.contains(DateTime(2026, 11, 18, 6, 30)), isTrue);
    });

    test('a full session hands over without sharing the moment', () {
      final now = DateTime(2026, 11, 18, 7);
      final old = Session(id: 1, start: DateTime(2026, 11, 18, 6),
          end: now.subtract(const Duration(milliseconds: 1)));
      final next = Session(id: 2, start: now);
      expect(old.contains(now), isFalse);
      expect(next.contains(now), isTrue);
    });
  });

  test('session lengths read as 13m, 1hr32, 2hr', () {
    expect(lasting(const Duration(seconds: 40)), '<1m');
    expect(lasting(const Duration(minutes: 13)), '13m');
    expect(lasting(const Duration(minutes: 92)), '1hr32');
    expect(lasting(const Duration(minutes: 65)), '1hr05');
    expect(lasting(const Duration(hours: 2)), '2hr');
    final t = DateTime(2026, 11, 18, 22, 19);
    expect(span(t, t.add(const Duration(minutes: 13))), endsWith('.  22:19 ~ 13m'));
  });
}
