import 'dart:math' as math;

import '../store/detection_store.dart';
import 'station_feed.dart';

/// How a remote station balances species sizes on the collage.
enum StationWeightingMode {
  activeMinutes(
    'activeMinutes',
    'Active minutes',
    'Sizes each species by distinct minutes heard — balances chatty bats and multi-mic repeats.',
  ),
  balancedCalls(
    'balancedCalls',
    'Balanced calls',
    'Deduplicates calls and caps bats below the most active garden bird.',
  ),
  manualCap(
    'manualCap',
    'Cap bats',
    'Deduplicates calls and caps every bat species at a chosen call ceiling.',
  ),
  raw(
    'raw',
    'Raw calls',
    'Sizes directly by call count without balancing bats.',
  );

  const StationWeightingMode(this.key, this.label, this.summary);

  final String key;
  final String label;
  final String summary;

  static StationWeightingMode fromKey(String? raw) {
    for (final m in StationWeightingMode.values) {
      if (m.key == raw) return m;
    }
    return StationWeightingMode.activeMinutes;
  }
}

/// Per-station deduplication and collage balancing configuration.
class StationFilterConfig {
  const StationFilterConfig({
    this.dedupSources = true,
    int dedupWindowSeconds = 12,
    int multiModelWindowSeconds = 3,
    this.weightingMode = StationWeightingMode.activeMinutes,
    int manualBatCap = 50,
  })  : dedupWindowSeconds = dedupWindowSeconds < 3
            ? 3
            : (dedupWindowSeconds > 60 ? 60 : dedupWindowSeconds),
        multiModelWindowSeconds = multiModelWindowSeconds < 1
            ? 1
            : (multiModelWindowSeconds > 10 ? 10 : multiModelWindowSeconds),
        manualBatCap = manualBatCap < 1 ? 1 : (manualBatCap > 10000 ? 10000 : manualBatCap);

  final bool dedupSources;
  final int dedupWindowSeconds;
  final int multiModelWindowSeconds;
  final StationWeightingMode weightingMode;
  final int manualBatCap;

  String get signature =>
      '$dedupSources|$dedupWindowSeconds|$multiModelWindowSeconds|${weightingMode.key}|$manualBatCap';
}

const _batGenera = <String>{
  'Pipistrellus',
  'Nyctalus',
  'Myotis',
  'Plecotus',
  'Eptesicus',
  'Rhinolophus',
  'Barbastella',
  'Vespertilio',
  'Hypsugo',
  'Miniopterus',
  'Tadarida',
  'Lasiurus',
  'Lasionycteris',
  'Perimyotis',
  'Corynorhinus',
  'Euderma',
  'Antrozous',
  'Molossus',
  'Desmodus',
  'Pteropus',
  'Rousettus',
  'Artibeus',
  'Carollia',
  'Glossophaga',
  'Sturnira',
  'Mormoops',
  'Pteronotus',
  'Taphozous',
  'Hipposideros',
  'Saccopteryx',
  'Nycticeius',
  'Parastrellus',
  'Aeorestes',
  'Dasypterus',
  'Mops',
  'Chaerephon',
  'Scotophilus',
  'Otomops',
  'Mormopterus',
  'Chalinolobus',
  'Idionycteris',
  'Macrotus',
  'Choeronycteris',
  'Leptonycteris',
  'Anoura',
  'Eumops',
  'Nyctinomops',
  'Asellia',
  'Noctilio',
};

final _batCommonRe = RegExp(
  r'\b(bat|bats|pipistrelle|noctule|serotine|barbastelle|horseshoe|daubenton|natterer|brandt|bechstein|alcathoe|leisler|nathusius|myotis|free-tailed|parti-coloured|bent-winged|flying fox)\b',
  caseSensitive: false,
);

final _nonBatBirdExceptionRe = RegExp(
  r'\b(bat\s+hawk|bat\s+falcon)\b',
  caseSensitive: false,
);

/// Returns true if a detected taxon is a bat (Chiroptera).
///
/// Respects explicit station metadata ([modelType] from BirdNET-Go or
/// [classification] from BirdWeather) before falling back to Chiroptera genera
/// and common-name patterns.
bool isBatSpecies(
  String sci, {
  String common = '',
  String? modelType,
  String? classification,
}) {
  final mt = modelType?.trim().toLowerCase() ?? '';
  if (mt == 'bat') return true;

  final cls = classification?.trim().toLowerCase() ?? '';
  if (cls == 'bat') return true;

  final trimmedSci = sci.trim();
  if (trimmedSci.isNotEmpty) {
    final lowerSci = trimmedSci.toLowerCase();
    if (lowerSci.startsWith('macheiramphus ') || lowerSci.startsWith('falco rufigularis')) {
      return false;
    }
    final genus = trimmedSci.split(RegExp(r'\s+')).first;
    if (_batGenera.contains(genus)) return true;
  }

  final trimmedCommon = common.trim();
  if (trimmedCommon.isNotEmpty) {
    if (_nonBatBirdExceptionRe.hasMatch(trimmedCommon)) return false;
    if (_batCommonRe.hasMatch(trimmedCommon)) return true;
  }
  return false;
}

/// Result of clustering overlapping multi-mic / multi-model station detections.
class DedupResult {
  const DedupResult({
    required this.calls,
    required this.rawCount,
    required this.mergedCount,
    required this.sourcesBySci,
  });

  final List<StationCall> calls;
  final int rawCount;
  final int mergedCount;
  final Map<String, Set<String>> sourcesBySci;
}

class _Cluster {
  _Cluster({
    required this.anchorAt,
    required this.representative,
    required String sourceKey,
  })  : seenSources = {if (sourceKey.isNotEmpty) sourceKey},
        lastAtBySource = {if (sourceKey.isNotEmpty) sourceKey: representative.at};

  final DateTime anchorAt;
  StationCall representative;
  final Set<String> seenSources;
  final Map<String, DateTime> lastAtBySource;
}

/// Deduplicates simultaneous detections of the same species across multiple
/// audio sources ([crossSourceWindowSeconds]) and multiple models on the same
/// source ([multiModelWindowSeconds]), retaining the highest-confidence call.
///
/// Raw input [calls] is never mutated.
DedupResult deduplicateStationCalls(
  List<StationCall> calls, {
  bool crossSource = true,
  int crossSourceWindowSeconds = 12,
  int multiModelWindowSeconds = 3,
}) {
  if (calls.isEmpty) {
    return const DedupResult(
      calls: [],
      rawCount: 0,
      mergedCount: 0,
      sourcesBySci: {},
    );
  }

  final bySci = <String, List<StationCall>>{};
  final sourcesBySci = <String, Set<String>>{};
  for (final c in calls) {
    bySci.putIfAbsent(c.sci, () => []).add(c);
    final srcLabel = (c.sourceName?.trim().isNotEmpty == true)
        ? c.sourceName!.trim()
        : (c.sourceId?.trim() ?? '');
    if (srcLabel.isNotEmpty) {
      sourcesBySci.putIfAbsent(c.sci, () => <String>{}).add(srcLabel);
    }
  }

  final out = <StationCall>[];
  final crossMs = crossSourceWindowSeconds * 1000;
  final multiMs = multiModelWindowSeconds * 1000;

  for (final group in bySci.values) {
    group.sort((a, b) => a.at.compareTo(b.at));
    _Cluster? active;
    for (final c in group) {
      final srcKey = c.sourceId?.trim() ?? '';
      var merged = false;
      if (active != null) {
        final sinceAnchorMs = c.at.difference(active.anchorAt).inMilliseconds;
        if (srcKey.isEmpty) {
          if (sinceAnchorMs <= multiMs) {
            merged = true;
          }
        } else if (active.lastAtBySource.containsKey(srcKey)) {
          final sinceSameSrcMs = c.at.difference(active.lastAtBySource[srcKey]!).inMilliseconds;
          if (sinceSameSrcMs <= multiMs) {
            merged = true;
          }
        } else if (crossSource && !active.seenSources.contains(srcKey) && sinceAnchorMs <= crossMs) {
          merged = true;
        }
      }

      if (merged && active != null) {
        final rep = active.representative;
        final betterConf = c.confidence > rep.confidence;
        final sameConfBetterAudio =
            c.confidence == rep.confidence && c.audioUrl != null && rep.audioUrl == null;
        if (betterConf || sameConfBetterAudio) {
          active.representative = c;
        }
        if (srcKey.isNotEmpty) {
          active.seenSources.add(srcKey);
          active.lastAtBySource[srcKey] = c.at;
        }
      } else {
        if (active != null) out.add(active.representative);
        active = _Cluster(
          anchorAt: c.at,
          representative: c,
          sourceKey: srcKey,
        );
      }
    }
    if (active != null) out.add(active.representative);
  }

  out.sort((a, b) => a.at.compareTo(b.at));
  return DedupResult(
    calls: out,
    rawCount: calls.length,
    mergedCount: calls.length - out.length,
    sourcesBySci: sourcesBySci,
  );
}

/// Distinct 1-minute wall-clock bins touched by [times] (`Presence-per-Minute`).
int activeMinutesOf(Iterable<DateTime> times) {
  final bins = <int>{};
  for (final t in times) {
    bins.add(t.millisecondsSinceEpoch ~/ 60000);
  }
  return bins.length;
}

/// Distinct 1-minute bins covered by local [detections] (spanning `at`..`endAt`).
int activeMinutesForDetections(Iterable<Detection> detections) {
  final bins = <int>{};
  for (final d in detections) {
    final startMin = d.at.millisecondsSinceEpoch ~/ 60000;
    final end = d.endAt;
    if (end == null || !end.isAfter(d.at)) {
      bins.add(startMin);
      continue;
    }
    final endMin = end.millisecondsSinceEpoch ~/ 60000;
    final span = (endMin - startMin).clamp(0, 120);
    for (var m = 0; m <= span; m++) {
      bins.add(startMin + m);
    }
  }
  return bins.length;
}

/// Counts distinct visits/bouts separated by at least [gap] of silence.
int countBouts(
  Iterable<DateTime> times, {
  Duration gap = const Duration(minutes: 5),
}) {
  final sorted = times.toList()..sort();
  if (sorted.isEmpty) return 0;
  var bouts = 1;
  var prev = sorted.first;
  for (var i = 1; i < sorted.length; i++) {
    final t = sorted[i];
    if (t.difference(prev) >= gap) {
      bouts++;
    }
    prev = t;
  }
  return bouts;
}

/// BCT 4th-edition bat pass count: sequences separated by >= 1 s of silence.
int countBatPasses(
  Iterable<DateTime> times, {
  Duration gap = const Duration(seconds: 1),
}) =>
    countBouts(times, gap: gap);

/// How many distinct hours of the 24-hour clock had at least one call (`0..24`).
int distinctClockHoursOf(List<int>? hourly) {
  if (hourly == null || hourly.isEmpty) return 0;
  var n = 0;
  for (final h in hourly) {
    if (h > 0) n++;
  }
  return n;
}

/// Distinct 1-hour wall-clock bins touched across [times].
int totalActiveHoursOf(Iterable<DateTime> times) {
  final bins = <int>{};
  for (final t in times) {
    bins.add(t.millisecondsSinceEpoch ~/ 3600000);
  }
  return bins.length;
}

/// Effort-normalised species richness per hour, or null under 1 minute / empty.
double? speciesPerHour(int speciesCount, Duration duration) {
  if (speciesCount <= 0 || duration.inSeconds < 60) return null;
  return speciesCount / (duration.inSeconds / 3600.0);
}

/// Effort-normalised call rate per hour, or null under 1 minute / empty.
double? callsPerHour(int callCount, Duration duration) {
  if (callCount <= 0 || duration.inSeconds < 60) return null;
  return callCount / (duration.inSeconds / 3600.0);
}

String formatRatePerHour(double rate) =>
    rate >= 10 ? '${rate.round()}/hr' : '${rate.toStringAsFixed(1)}/hr';

/// Assigns balanced [StationSpecies.displayWeight] values according to [config]
/// and sorts highest weight first (tie-broken by count desc, then common name).
List<StationSpecies> applyStationWeights(
  List<StationSpecies> rows,
  StationFilterConfig config,
) {
  if (rows.isEmpty) return rows;

  final hasActiveMinutes = rows.any((r) => r.activeMinutes > 0);
  final effectiveMode = config.weightingMode == StationWeightingMode.activeMinutes && !hasActiveMinutes
      ? StationWeightingMode.balancedCalls
      : config.weightingMode;

  var maxBirdCount = 0;
  var maxBirdActiveMinutes = 0;
  for (final r in rows) {
    if (!r.isBat) {
      if (r.count > maxBirdCount) maxBirdCount = r.count;
      if (r.activeMinutes > maxBirdActiveMinutes) maxBirdActiveMinutes = r.activeMinutes;
    }
  }

  final weighted = <StationSpecies>[
    for (final r in rows)
      r.withDisplayWeight(switch (effectiveMode) {
        StationWeightingMode.raw => (r.rawCount > 0 ? r.rawCount : r.count).toDouble(),
        StationWeightingMode.activeMinutes => !r.isBat || maxBirdActiveMinutes <= 0
            ? math.max(1, r.activeMinutes).toDouble()
            : math.min(
                math.max(1, r.activeMinutes).toDouble(),
                math.max(1.0, maxBirdActiveMinutes * 0.22),
              ),
        StationWeightingMode.balancedCalls => !r.isBat || maxBirdCount <= 0
            ? r.count.toDouble()
            : math.max(1.0, math.min(r.count / 10.0, maxBirdCount * 0.22)),
        StationWeightingMode.manualCap => !r.isBat
            ? r.count.toDouble()
            : math.max(1, math.min(r.count, config.manualBatCap)).toDouble(),
      }),
  ];

  weighted.sort((a, b) {
    final wa = a.displayWeight ?? a.count.toDouble();
    final wb = b.displayWeight ?? b.count.toDouble();
    final cmpW = wb.compareTo(wa);
    if (cmpW != 0) return cmpW;
    final cmpC = b.count.compareTo(a.count);
    if (cmpC != 0) return cmpC;
    return a.common.toLowerCase().compareTo(b.common.toLowerCase());
  });
  return weighted;
}
