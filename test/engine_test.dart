import 'dart:math' as math;
import 'dart:typed_data';

import 'package:birdsong_app/engine/labels.dart';
import 'package:birdsong_app/engine/listen_engine.dart';
import 'package:birdsong_app/engine/resampler.dart';
import 'package:birdsong_app/engine/ring_buffer.dart';
import 'package:birdsong_app/engine/silero_vad.dart';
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

    test('spectrogramBmp suppresses stationary floor to paper while keeping tonal burst dark', () {
      // Uniform noise floor across 1s -> should render clean paper (#EFE9D8 -> B=216, G=233, R=239)
      final quiet = Float32List(48000);
      for (var i = 0; i < quiet.length; i++) {
        quiet[i] = ((i % 17) - 8) * 0.0005;
      }
      final quietBmp = spectrogramBmp(quiet, 48000, fftSize: 1024, maxHz: 15000, maxWidth: 128, height: 64);
      var minLumQuiet = 255;
      for (var i = 54; i + 2 < quietBmp.length; i += 3) {
        final lum = (quietBmp[i] + quietBmp[i + 1] + quietBmp[i + 2]) ~/ 3;
        if (lum < minLumQuiet) minLumQuiet = lum;
      }
      expect(minLumQuiet, greaterThan(190));

      // Tonal burst in the middle -> produces dark ink pixels on clean paper background
      final burst = Float32List(48000);
      for (var i = 16000; i < 28000; i++) {
        burst[i] = 0.5 * ((i % 16) < 8 ? 1.0 : -1.0);
      }
      final burstBmp = spectrogramBmp(burst, 48000, fftSize: 1024, maxHz: 15000, maxWidth: 128, height: 64);
      var minLumBurst = 255;
      var maxLumBurst = 0;
      for (var i = 54; i + 2 < burstBmp.length; i += 3) {
        final lum = (burstBmp[i] + burstBmp[i + 1] + burstBmp[i + 2]) ~/ 3;
        if (lum < minLumBurst) minLumBurst = lum;
        if (lum > maxLumBurst) maxLumBurst = lum;
      }
      expect(minLumBurst, lessThan(80));
      expect(maxLumBurst, greaterThan(210));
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

  test('human voice audio privacy detects speech classes without flagging birds', () {
    const labels = [
      SpeciesLabel('Erithacus rubecula', 'European Robin'),
      SpeciesLabel('Homo sapiens', 'Human vocal', animal: false),
      SpeciesLabel('Environmental', 'Speech', animal: false),
    ];
    expect(isHumanVoiceLabel(labels[0]), isFalse);
    expect(isHumanVoiceLabel(labels[1]), isTrue);
    expect(isHumanVoiceLabel(labels[2]), isTrue);
    expect(hasHumanVoiceInScores(labels, [0.95, 0.05, 0.02]), isFalse);
    expect(hasHumanVoiceInScores(labels, [0.85, 0.25, 0.01]), isTrue);
  });

  test('Session preserves isBirdWatch flag in JSON serialization', () {
    final s = Session(id: 7, start: DateTime(2026, 12, 7, 9, 0), isBirdWatch: true);
    final json = s.toJson(const []);
    expect(json['birdWatch'], isTrue);
    final restored = Session.fromJson(json, 'folder');
    expect(restored.isBirdWatch, isTrue);
  });

  test('SileroVad resamples 48kHz to 16kHz and requires consecutive speech frames', () {
    // 1 second of 48 kHz -> ~16,000 samples at 16 kHz.
    final pcm48 = Float32List(48000);
    for (var i = 0; i < pcm48.length; i++) {
      pcm48[i] = math.sin(2 * math.pi * 440 * i / 48000);
    }
    final pcm16 = SileroVad.resampleTo16k(pcm48, inRate: 48000);
    expect(pcm16.length, inInclusiveRange(15900, 16050));

    // Single brief spike should not trigger speech run, whereas 2+ consecutive frames do.
    expect(SileroVad.hasSpeechRun([0.05, 0.72, 0.10, 0.80, 0.08]), isFalse);
    expect(SileroVad.hasSpeechRun([0.10, 0.52, 0.68, 0.15]), isTrue);
  });
}
