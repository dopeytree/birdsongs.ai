import 'package:birdsong_app/native/station_archive.dart';
import 'package:birdsong_app/native/station_feed.dart';
import 'package:birdsong_app/native/station_filter.dart';
import 'package:birdsong_app/store/detection_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  StationCall call({
    int id = 1,
    required DateTime at,
    required String sci,
    String common = '',
    double conf = 0.8,
    String? sourceId,
    String? sourceName,
    String? modelType,
    String? speciesClass,
    String? audioUrl,
  }) =>
      StationCall(
        id: id,
        at: at,
        sci: sci,
        common: common.isEmpty ? sci : common,
        confidence: conf,
        sourceId: sourceId,
        sourceName: sourceName,
        modelType: modelType,
        speciesClass: speciesClass,
        audioUrl: audioUrl,
      );

  test('isBatSpecies detects explicit metadata, Chiroptera genera, and excludes bird false positives', () {
    expect(isBatSpecies('Pipistrellus pipistrellus', common: 'Common Pipistrelle'), isTrue);
    expect(isBatSpecies('Nyctalus noctula', common: 'Noctule'), isTrue);
    expect(isBatSpecies('Myotis daubentonii', common: 'Daubenton'), isTrue);
    expect(isBatSpecies('Barbastella barbastellus', common: 'Barbastelle'), isTrue);
    expect(isBatSpecies('Tadarida teniotis', common: 'European Free-tailed Bat'), isTrue);
    expect(isBatSpecies('Unknownus sp', modelType: 'bat'), isTrue);
    expect(isBatSpecies('Unknownus sp', classification: 'bat'), isTrue);

    expect(isBatSpecies('Erithacus rubecula', common: 'European Robin'), isFalse);
    expect(isBatSpecies('Macheiramphus alcinus', common: 'Bat Hawk'), isFalse);
    expect(isBatSpecies('Falco rufigularis', common: 'Bat Falcon'), isFalse);
    // Mislabelled bat species (e.g. BattyBirdNET reporting modelType: 'bird') still counts as a bat.
    expect(isBatSpecies('Pipistrellus pipistrellus', modelType: 'bird'), isTrue);
    expect(isBatSpecies('Unknownus sp', modelType: 'bird'), isFalse);
    expect(isBatSpecies('Unknownus sp', classification: 'avian'), isFalse);
  });

  test('cross-source dedup merges 4 mics hearing 1 Robin into 1 best call, keeps separate phrases on same mic', () {
    final t0 = DateTime(2026, 12, 7, 7, 30, 0);
    final calls = [
      call(id: 1, at: t0, sci: 'Erithacus rubecula', common: 'European Robin', conf: 0.72, sourceId: 'mic1', sourceName: 'Hedgerow', audioUrl: 'http://s/1'),
      call(id: 2, at: t0.add(const Duration(seconds: 2)), sci: 'Erithacus rubecula', common: 'European Robin', conf: 0.91, sourceId: 'mic2', sourceName: 'Oak', audioUrl: 'http://s/2'),
      call(id: 3, at: t0.add(const Duration(seconds: 4)), sci: 'Erithacus rubecula', common: 'European Robin', conf: 0.80, sourceId: 'mic3', sourceName: 'Pond'),
      call(id: 4, at: t0.add(const Duration(seconds: 5)), sci: 'Erithacus rubecula', common: 'European Robin', conf: 0.76, sourceId: 'mic4', sourceName: 'Patio'),
      // Same mic (mic1) hears a genuinely new phrase 6s later (> 3s multi-model window)
      call(id: 5, at: t0.add(const Duration(seconds: 6)), sci: 'Erithacus rubecula', common: 'European Robin', conf: 0.85, sourceId: 'mic1', sourceName: 'Hedgerow'),
    ];

    final res = deduplicateStationCalls(calls, crossSource: true, crossSourceWindowSeconds: 12);
    expect(res.rawCount, 5);
    expect(res.calls.length, 2);
    expect(res.mergedCount, 3);
    expect(res.calls.first.id, 2); // highest confidence representative kept
    expect(res.calls.last.id, 5);
    expect(res.sourcesBySci['Erithacus rubecula'], {'Hedgerow', 'Oak', 'Pond', 'Patio'});
  });

  test('multi-model dedup merges dual bat models within 3s even on same source or missing sourceId', () {
    final t0 = DateTime(2026, 12, 7, 21, 15, 0);
    final calls = [
      call(id: 10, at: t0, sci: 'Pipistrellus pipistrellus', common: 'Common Pipistrelle', conf: 0.78, sourceId: 'ultra1', modelType: 'batdetect2'),
      call(id: 11, at: t0.add(const Duration(seconds: 1)), sci: 'Pipistrellus pipistrellus', common: 'Common Pipistrelle', conf: 0.93, sourceId: 'ultra1', modelType: 'birdnet_bat'),
      call(id: 14, at: t0.add(const Duration(seconds: 5)), sci: 'Pipistrellus pipistrellus', common: 'Common Pipistrelle', conf: 0.85, sourceId: 'ultra1', modelType: 'batdetect2'),
      call(id: 12, at: t0.add(const Duration(seconds: 15)), sci: 'Pipistrellus pipistrellus', common: 'Common Pipistrelle', conf: 0.88),
      call(id: 13, at: t0.add(const Duration(seconds: 17)), sci: 'Pipistrellus pipistrellus', common: 'Common Pipistrelle', conf: 0.94),
    ];

    final res = deduplicateStationCalls(calls, crossSource: true, crossSourceWindowSeconds: 12, multiModelWindowSeconds: 3);
    expect(res.calls.map((c) => c.id).toList(), [11, 14, 13]);
  });

  test('activeMinutes, bouts, bat passes, hours heard, and rates per hour', () {
    final base = DateTime(2026, 12, 7, 6, 0, 0);
    final birdTimes = [
      base,
      base.add(const Duration(seconds: 20)),
      base.add(const Duration(seconds: 40)),
      base.add(const Duration(minutes: 2)),
      base.add(const Duration(minutes: 10)),
      base.add(const Duration(hours: 1, minutes: 5)),
    ];
    expect(activeMinutesOf(birdTimes), 4);
    expect(countBouts(birdTimes), 3); // 06:00-06:02, 06:10, 07:05
    expect(totalActiveHoursOf(birdTimes), 2);

    final batTimes = [
      base,
      base.add(const Duration(milliseconds: 200)),
      base.add(const Duration(milliseconds: 500)),
      base.add(const Duration(seconds: 3)),
      base.add(const Duration(seconds: 6)),
    ];
    expect(countBatPasses(batTimes), 3);

    final dets = [
      Detection(
        id: 1,
        model: 'm',
        sci: 'Erithacus rubecula',
        common: 'European Robin',
        confidence: 0.9,
        at: base,
        endAt: base.add(const Duration(minutes: 3)),
      ),
    ];
    expect(activeMinutesForDetections(dets), 4); // mins 0, 1, 2, 3

    expect(speciesPerHour(12, const Duration(minutes: 30)), closeTo(24.0, 0.01));
    expect(speciesPerHour(5, const Duration(seconds: 30)), isNull);
    expect(callsPerHour(30, const Duration(hours: 2)), closeTo(15.0, 0.01));
  });

  test('hybrid weighting prevents 1,200 bat triggers from dwarfing Robin across activeMinutes, balancedCalls, and manualCap', () {
    final t0 = DateTime(2026, 12, 7, 21, 0, 0);
    final rawCalls = <StationCall>[
      // 200 bat calls clustered inside 2 distinct active minutes
      for (var i = 0; i < 200; i++)
        call(
          id: i + 1,
          at: t0.add(Duration(milliseconds: i * 500)),
          sci: 'Pipistrellus pipistrellus',
          common: 'Common Pipistrelle',
          modelType: 'bat',
        ),
      // 15 Robin calls across 10 distinct active minutes
      for (var i = 0; i < 15; i++)
        call(
          id: 1000 + i,
          at: DateTime(2026, 12, 7, 7, i * 2, 0),
          sci: 'Erithacus rubecula',
          common: 'European Robin',
          modelType: 'bird',
        ),
    ];

    final activeSpecies = speciesOfCalls(
      rawCalls,
      filter: const StationFilterConfig(weightingMode: StationWeightingMode.activeMinutes),
    );
    expect(activeSpecies.first.sci, 'Erithacus rubecula');
    expect(activeSpecies.first.activeMinutes, 15);
    expect(activeSpecies.last.sci, 'Pipistrellus pipistrellus');
    expect(activeSpecies.last.activeMinutes, 2);
    expect(activeSpecies.last.visits, 1);
    expect(activeSpecies.last.isBat, isTrue);

    // Unarchived multi-day summary (activeMinutes == 0) falls back to bird-anchored cap
    final unarchived = [
      StationSpecies(sci: 'Pipistrellus pipistrellus', common: 'Common Pipistrelle', count: 1200, isBat: true),
      StationSpecies(sci: 'Erithacus rubecula', common: 'European Robin', count: 250, isBat: false),
      StationSpecies(sci: 'Nannus troglodytes', common: 'Eurasian Wren', count: 30, isBat: false),
    ];
    final fallbackWeighted = applyStationWeights(
      unarchived,
      const StationFilterConfig(weightingMode: StationWeightingMode.activeMinutes),
    );
    expect(fallbackWeighted.first.sci, 'Erithacus rubecula');
    final bat = fallbackWeighted.firstWhere((s) => s.sci == 'Pipistrellus pipistrellus');
    expect(bat.displayWeight!, lessThanOrEqualTo(250 * 0.22));

    // Even when a bat has more active minutes than the top bird, activeMinutes caps it below the hero bird.
    final busyBatNight = [
      StationSpecies(sci: 'Pipistrellus pipistrellus', common: 'Common Pipistrelle', count: 900, activeMinutes: 120, isBat: true),
      StationSpecies(sci: 'Erithacus rubecula', common: 'European Robin', count: 80, activeMinutes: 30, isBat: false),
    ];
    final cappedActive = applyStationWeights(
      busyBatNight,
      const StationFilterConfig(weightingMode: StationWeightingMode.activeMinutes),
    );
    expect(cappedActive.first.sci, 'Erithacus rubecula');
    expect(cappedActive.last.sci, 'Pipistrellus pipistrellus');
    expect(cappedActive.last.displayWeight!, closeTo(30 * 0.22, 0.01));

    // Manual cap
    final capped = applyStationWeights(
      unarchived,
      const StationFilterConfig(weightingMode: StationWeightingMode.manualCap, manualBatCap: 50),
    );
    expect(capped.first.sci, 'Erithacus rubecula');
    expect(capped.firstWhere((s) => s.isBat).displayWeight, 50.0);

    // Raw mode leaves raw bat dominance untouched
    final raw = applyStationWeights(
      unarchived,
      const StationFilterConfig(weightingMode: StationWeightingMode.raw),
    );
    expect(raw.first.sci, 'Pipistrellus pipistrellus');
    expect(raw.first.displayWeight, 1200.0);
  });

  test('Long-eared Owl is never misclassified as a bat while long-eared bats still are', () {
    expect(isBatSpecies('Asio otus', common: 'Long-eared Owl'), isFalse);
    expect(isBatSpecies('Plecotus auritus', common: 'Brown long-eared bat'), isTrue);
    expect(isBatSpecies('Plecotus austriacus', common: 'Grey Long-eared'), isTrue);
  });

  test('same-source multi-model dedup is bounded from cluster anchor rather than chaining', () {
    final t0 = DateTime(2026, 12, 7, 10, 0, 0);
    final calls = [
      call(id: 1, at: t0, sci: 'Erithacus rubecula', sourceId: 'mic1', conf: 0.70),
      call(id: 2, at: t0.add(const Duration(seconds: 2)), sci: 'Erithacus rubecula', sourceId: 'mic1', conf: 0.90),
      call(id: 3, at: t0.add(const Duration(seconds: 4)), sci: 'Erithacus rubecula', sourceId: 'mic1', conf: 0.80),
      call(id: 4, at: t0.add(const Duration(seconds: 6)), sci: 'Erithacus rubecula', sourceId: 'mic1', conf: 0.95),
    ];
    final res = deduplicateStationCalls(
      calls,
      crossSource: true,
      crossSourceWindowSeconds: 12,
      multiModelWindowSeconds: 3,
    );
    expect(res.calls.length, 2);
    expect(res.calls[0].id, 2); // t0 + 2s merged into anchor t0
    expect(res.calls[1].id, 4); // t0 + 6s merged into new anchor t0 + 4s
  });
}
