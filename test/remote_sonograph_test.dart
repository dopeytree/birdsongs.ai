import 'package:birdsong_app/native/sonograph_screen.dart';
import 'package:birdsong_app/native/station_archive.dart';
import 'package:birdsong_app/native/station_feed.dart';
import 'package:birdsong_app/settings.dart';
import 'package:flutter_test/flutter_test.dart';

StationCall _call({
  required int id,
  required DateTime at,
  required String sci,
  String? common,
  double conf = 0.85,
  String? verified,
  String? audioUrl = 'https://station.test/api/v2/audio/1',
  (double, double)? clip,
}) =>
    StationCall(
      id: id,
      at: at,
      sci: sci,
      common: common ?? sci,
      confidence: conf,
      verified: verified,
      audioUrl: audioUrl,
      clip: clip,
    );

void main() {
  test('selectRemoteSonographCalls defaults to 2 high-confidence spaced calls per species in chronological order', () {
    final t0 = DateTime(2026, 12, 4, 8, 0);
    final calls = [
      // Robin: 4 calls, two clustered at 08:00/08:01 (high conf), one at 09:30 (good conf), one low conf
      _call(id: 1, at: t0, sci: 'Erithacus rubecula', common: 'European Robin', conf: 0.96),
      _call(id: 2, at: t0.add(const Duration(minutes: 1)), sci: 'Erithacus rubecula', common: 'European Robin', conf: 0.94),
      _call(id: 3, at: t0.add(const Duration(minutes: 90)), sci: 'Erithacus rubecula', common: 'European Robin', conf: 0.88),
      _call(id: 4, at: t0.add(const Duration(minutes: 120)), sci: 'Erithacus rubecula', common: 'European Robin', conf: 0.50),
      // Blackbird: 1 call in between
      _call(id: 5, at: t0.add(const Duration(minutes: 30)), sci: 'Turdus merula', common: 'Eurasian Blackbird', conf: 0.91),
      // Skipped: no audio, false positive, ignored species
      _call(id: 6, at: t0.add(const Duration(minutes: 10)), sci: 'Parus major', common: 'Great Tit', audioUrl: null),
      _call(id: 7, at: t0.add(const Duration(minutes: 15)), sci: 'Parus major', common: 'Great Tit', verified: 'false_positive'),
      _call(id: 8, at: t0.add(const Duration(minutes: 20)), sci: 'Corvus corone', common: 'Carrion Crow'),
    ];

    final filtered = selectRemoteSonographCalls(
      calls,
      maxPerSpecies: 2,
      isIgnored: (common, sci) => sci == 'Corvus corone',
    );
    // Robin picks #1 (0.96 at 08:00) + #3 (0.88 at 09:30, >=5m apart) rather than #2 (08:01),
    // plus Blackbird #5 at 08:30, sorted chronologically: 1, 5, 3.
    expect(filtered.map((c) => c.id).toList(), [1, 5, 3]);

    // Turning filter off returns all 5 eligible calls chronologically.
    final all = selectRemoteSonographCalls(
      calls,
      maxPerSpecies: null,
      isIgnored: (common, sci) => sci == 'Corvus corone',
    );
    expect(all.map((c) => c.id).toList(), [1, 2, 5, 3, 4]);
  });

  test('stationCallFromJson preserves audioUrl, spectrogramUrl, and BirdWeather clip window', () {
    final st = Station(id: 'bw-1', name: 'Garden', birdweather: '123');
    final orig = StationCall(
      id: 42,
      at: DateTime(2026, 12, 4, 7, 15, 30),
      sci: 'Erithacus rubecula',
      common: 'European Robin',
      confidence: 0.92,
      verified: 'correct',
      audioUrl: 'https://bw.test/soundscape.wav',
      spectrogramUrl: 'https://bw.test/spec.png',
      clip: (12.5, 15.5),
      daysKnown: 14,
    );
    final parsed = stationCallFromJson(stationCallJson(st, orig));
    expect(parsed, isNotNull);
    expect(parsed!.audioUrl, orig.audioUrl);
    expect(parsed.spectrogramUrl, orig.spectrogramUrl);
    expect(parsed.clip, (12.5, 15.5));
    expect(parsed.verified, 'correct');
  });
}
