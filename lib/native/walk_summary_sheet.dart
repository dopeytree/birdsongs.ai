import 'dart:async' show unawaited;
import 'dart:io' show Directory, File, Platform;
import 'dart:math' as math;
import 'dart:typed_data' show Uint8List;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_map_vector_tiles/flutter_map_vector_tiles.dart' as vt;
import 'package:latlong2/latlong.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:path_provider/path_provider.dart';
import 'package:plate_share/plate_share.dart';

import '../main.dart' show caps, heartRed, ink, paper, paperDeep, rule, sepia, serif;
import '../settings.dart' show Station;
import '../store/detection_store.dart';
import '../store/ecological_export.dart';
import '../store/journal_store.dart';
import '../ui/format.dart' show clock, day, place, span, weatherIcon, weatherWords;
import '../ui/paper_surface.dart' show PaperSurface, hapticTap, screenshotPixelRatio;
import '../ui/plate_buttons.dart' show ModernMenuItem, showModernMenu, showPlateNoteOverlay;
import 'bird_tags.dart';
import 'collage_view.dart' show PlateImage, calls;
import 'conservation_status.dart';
import 'index_view.dart' show thousands;
import 'plate_library.dart';
import 'sonograph_grid.dart' show SonographPalette, SpectrogramBand, showFullScreenSpectrogram;
import 'species_traits.dart';
import 'walk_map.dart' show MiniMapKit, loadMiniMapContours, loadMiniMapKit;
import 'station_feed.dart';
import 'station_filter.dart' as sf;

/// Computes total trail distance in kilometres from GPS [track] points using
/// the Haversine formula, ignoring micro-jitter (< 3 m) and obvious GPS jumps
/// (> 500 m between consecutive fixes or fixes worse than 100 m accuracy).
double? trackDistanceKm(List<TrackPoint> track) {
  final valid = [
    for (final p in track)
      if (p.accuracy == null || p.accuracy! <= 100.0) p,
  ];
  if (valid.length < 2) return null;

  const earthKm = 6371.0;
  double rad(double deg) => deg * math.pi / 180.0;

  var totalKm = 0.0;
  for (var i = 1; i < valid.length; i++) {
    final a = valid[i - 1];
    final b = valid[i];
    final dLat = rad(b.lat - a.lat);
    final dLon = rad(b.lon - a.lon);
    final h = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(rad(a.lat)) * math.cos(rad(b.lat)) * math.sin(dLon / 2) * math.sin(dLon / 2);
    final distKm = 2 * earthKm * math.asin(math.min(1.0, math.sqrt(h)));
    if (distKm >= 0.003 && distKm <= 0.5) {
      totalKm += distKm;
    }
  }
  return totalKm >= 0.05 ? totalKm : null;
}

class SummarySpecies {
  const SummarySpecies({
    required this.sci,
    required this.common,
    required this.count,
    required this.activeMinutes,
    this.visits = 0,
  });

  final String sci;
  final String common;
  final int count;
  final int activeMinutes;
  final int visits;
}

String? _combinePlace(String? town, String? area) {
  final cleanTown = town?.trim() ?? '';
  final cleanArea = area?.trim() ?? '';
  if (cleanTown.isNotEmpty && cleanArea.isNotEmpty) {
    return cleanArea == cleanTown ? cleanTown : '$cleanTown – $cleanArea';
  }
  if (cleanTown.isNotEmpty) return cleanTown;
  if (cleanArea.isNotEmpty) return cleanArea;
  return null;
}

class FieldNoteSummary {
  const FieldNoteSummary({
    required this.title,
    required this.subtitle,
    required this.whenText,
    this.isRemote = false,
    this.isJournal = false,
    this.sourceTag,
    this.whereText,
    this.encouragementText,
    this.weatherText = '',
    this.weatherSymbol,
    this.rarestSpecies,
    this.mapCenter,
    this.mapTrack = const [],
    this.mapPoints = const [],
    this.duration,
    this.distanceKm,
    required this.speciesCount,
    this.sessionCount = 0,
    this.totalVisits = 0,
    required this.totalCalls,
    required this.rawCalls,
    required this.totalActiveMinutes,
    this.speciesPerHour,
    required this.hoursHeard,
    this.newLifers = const [],
    this.redListSpecies = const [],
    this.amberListSpecies = const [],
    this.topSpecies = const [],
    this.categoryBreakdown = const [],
    this.journalHighlights = const [],
    this.timelineBins = const [],
    this.timelineLabels = const [],
    this.peakLabel,
    this.dawnOnsetLabel,
  });

  final String title;
  final String subtitle;
  final String whenText;
  final bool isRemote;
  final bool isJournal;
  final String? sourceTag;
  final String? whereText;
  final String? encouragementText;
  final String weatherText;
  final String? weatherSymbol;
  final ({String sci, String common})? rarestSpecies;
  final (double, double)? mapCenter;
  final List<(double, double)> mapTrack;
  final List<(double, double)> mapPoints;
  final Duration? duration;
  final double? distanceKm;
  final int speciesCount;
  final int sessionCount;
  final int totalVisits;
  final int totalCalls;
  final int rawCalls;
  final int totalActiveMinutes;
  final double? speciesPerHour;
  final int hoursHeard;
  final List<({String sci, String common})> newLifers;
  final List<({String sci, String common})> redListSpecies;
  final List<({String sci, String common})> amberListSpecies;
  final List<SummarySpecies> topSpecies;
  final List<({BirdTag tag, int count})> categoryBreakdown;
  final List<({String label, String sci, String common, String detail})> journalHighlights;
  final List<int> timelineBins;
  final List<String> timelineLabels;
  final String? peakLabel;
  final String? dawnOnsetLabel;

  factory FieldNoteSummary.fromLocalSession({
    required Session session,
    required List<Detection> detections,
    required JournalStore journal,
    int? sessionNumber,
    ({String sci, String common})? rarestSpecies,
    String Function(String sci, String fallback)? displayName,
  }) {
    String nameOf(String sci, String fallback) =>
        displayName != null ? displayName(sci, fallback) : fallback;

    final sorted = [...detections]..sort((a, b) => a.at.compareTo(b.at));
    final end = session.end ?? (sorted.isNotEmpty ? sorted.last.at : DateTime.now());
    final rawDuration = end.difference(session.start);
    final dur = rawDuration.isNegative ? Duration.zero : rawDuration;

    final bySci = <String, List<Detection>>{};
    for (final d in sorted) {
      bySci.putIfAbsent(d.sci, () => []).add(d);
    }

    final summaries = <SummarySpecies>[];
    final red = <({String sci, String common, int rank})>[];
    final amber = <({String sci, String common, int rank})>[];
    final lifers = <({String sci, String common})>[];
    var totalVisits = 0;

    for (final e in bySci.entries) {
      final sci = e.key;
      final list = e.value;
      final common = nameOf(sci, list.first.common);
      final activeMin = sf.activeMinutesForDetections(list);
      final visits = sf.countBouts(list.map((d) => d.at));
      totalVisits += visits;
      final count = list.length;
      summaries.add(SummarySpecies(
        sci: sci,
        common: common,
        count: count,
        activeMinutes: activeMin,
        visits: visits,
      ));

      final bocc = boccStatusOf(sci);
      final rank = activeMin * 1000 + count;
      if (bocc == BoccStatus.red) {
        red.add((sci: sci, common: common, rank: rank));
      } else if (bocc == BoccStatus.amber) {
        amber.add((sci: sci, common: common, rank: rank));
      }

      final jEntry = journal.of(sci);
      final isLifer = jEntry != null &&
          (jEntry.firstSessionUuid == session.uuid ||
              (jEntry.firstSessionUuid == null &&
                  !jEntry.firstSeenAt.isBefore(session.start) &&
                  !jEntry.firstSeenAt.isAfter(end.add(const Duration(minutes: 1)))));
      if (isLifer) {
        lifers.add((sci: sci, common: common));
      }
    }

    summaries.sort((a, b) {
      final cMin = b.activeMinutes.compareTo(a.activeMinutes);
      if (cMin != 0) return cMin;
      final cCnt = b.count.compareTo(a.count);
      return cCnt != 0 ? cCnt : a.common.compareTo(b.common);
    });
    red.sort((a, b) => b.rank.compareTo(a.rank));
    amber.sort((a, b) => b.rank.compareTo(a.rank));
    lifers.sort((a, b) => a.common.compareTo(b.common));

    final distinctHours = <int>{for (final d in sorted) d.at.hour}.length;
    final totalActiveMin = sf.activeMinutesForDetections(sorted);

    // 12-bin timeline across the walk (or 24 hourly bins for tiny < 2 min walks).
    List<int> bins;
    List<String> labels;
    String? peak;
    if (sorted.isEmpty) {
      bins = const [];
      labels = const [];
    } else if (dur.inMinutes >= 2) {
      const binCount = 12;
      bins = List<int>.filled(binCount, 0);
      final totalMs = math.max(1, dur.inMilliseconds);
      for (final d in sorted) {
        final offsetMs = d.at.difference(session.start).inMilliseconds.clamp(0, totalMs);
        final idx = ((offsetMs * binCount) ~/ totalMs).clamp(0, binCount - 1);
        bins[idx]++;
      }
      final mid = session.start.add(Duration(milliseconds: totalMs ~/ 2));
      labels = [clock(session.start), clock(mid), clock(end)];
      var bestIdx = 0;
      for (var i = 1; i < binCount; i++) {
        if (bins[i] > bins[bestIdx]) bestIdx = i;
      }
      if (bins[bestIdx] > 0) {
        final peakAt = session.start.add(Duration(
          milliseconds: ((bestIdx + 0.5) * totalMs / binCount).round(),
        ));
        peak = 'Peak activity around ${clock(peakAt)}';
      }
    } else {
      bins = List<int>.filled(24, 0);
      for (final d in sorted) {
        bins[d.at.hour]++;
      }
      labels = const ['00:00', '06:00', '12:00', '18:00', '24:00'];
    }

    String? firstBird;
    for (final d in sorted) {
      if (!sf.isBatSpecies(d.sci, common: d.common)) {
        firstBird = 'First birdsong at ${clock(d.at)}';
        break;
      }
    }

    final combinedPlace = _combinePlace(session.placeName, session.placeArea);
    final where = combinedPlace ?? (session.hasPlace ? place(session.lat!, session.lon!) : null);
    final fallbackRarest = red.isNotEmpty
        ? (sci: red.first.sci, common: red.first.common)
        : (amber.isNotEmpty
            ? (sci: amber.first.sci, common: amber.first.common)
            : (summaries.isNotEmpty ? (sci: summaries.last.sci, common: summaries.last.common) : null));

    return FieldNoteSummary(
      title: 'Summary',
      subtitle: where ?? 'Listening walk',
      whenText: span(session.start, end),
      isRemote: false,
      sourceTag: sessionNumber != null ? '$sessionNumber' : null,
      whereText: combinedPlace != null && session.hasPlace
          ? place(session.lat!, session.lon!)
          : null,
      weatherText: weatherWords(session.weather),
      weatherSymbol: session.weather?['symbol'] as String?,
      rarestSpecies: rarestSpecies ?? fallbackRarest,
      mapCenter: session.hasPlace ? (session.lat!, session.lon!) : null,
      mapTrack: [for (final p in session.track) (p.lat, p.lon)],
      duration: dur,
      distanceKm: trackDistanceKm(session.track),
      speciesCount: bySci.length,
      totalVisits: totalVisits,
      totalCalls: sorted.length,
      rawCalls: sorted.length,
      totalActiveMinutes: totalActiveMin,
      speciesPerHour: sf.speciesPerHour(bySci.length, dur),
      hoursHeard: distinctHours,
      newLifers: lifers,
      redListSpecies: [for (final r in red) (sci: r.sci, common: r.common)],
      amberListSpecies: [for (final a in amber) (sci: a.sci, common: a.common)],
      topSpecies: summaries.take(3).toList(),
      timelineBins: bins,
      timelineLabels: labels,
      peakLabel: peak,
      dawnOnsetLabel: firstBird,
    );
  }

  factory FieldNoteSummary.fromStationDay({
    required Station station,
    required String dateLabel,
    required List<StationSpecies> species,
    List<StationCall>? calls,
    Map<String, dynamic>? weather,
    (double, double)? stationPlace,
    String? placeName,
    String? placeArea,
    ({String sci, String common})? rarestSpecies,
    required bool isSingleDay,
    String Function(String sci, String fallback)? displayName,
  }) {
    String nameOf(String sci, String fallback) =>
        displayName != null ? displayName(sci, fallback) : fallback;

    var totalCalls = 0;
    var rawCalls = 0;
    var totalVisits = 0;
    final hourActive = List<bool>.filled(24, false);
    final hourlyTotal = List<int>.filled(24, 0);

    final summaries = <SummarySpecies>[];
    final red = <({String sci, String common, int rank})>[];
    final amber = <({String sci, String common, int rank})>[];

    for (final s in species) {
      totalCalls += s.count;
      rawCalls += s.rawCount;
      totalVisits += s.visits;
      final common = nameOf(s.sci, s.common);
      summaries.add(SummarySpecies(
        sci: s.sci,
        common: common,
        count: s.count,
        activeMinutes: s.activeMinutes,
        visits: s.visits,
      ));
      if (s.hourly != null && s.hourly!.length == 24) {
        for (var h = 0; h < 24; h++) {
          if (s.hourly![h] > 0) {
            hourActive[h] = true;
            hourlyTotal[h] += s.hourly![h];
          }
        }
      }
      final bocc = boccStatusOf(s.sci);
      final rank = (s.activeMinutes > 0 ? s.activeMinutes * 1000 : 0) + s.count;
      if (bocc == BoccStatus.red) {
        red.add((sci: s.sci, common: common, rank: rank));
      } else if (bocc == BoccStatus.amber) {
        amber.add((sci: s.sci, common: common, rank: rank));
      }
    }

    summaries.sort((a, b) {
      final aPrimary = a.activeMinutes > 0 ? a.activeMinutes : a.count;
      final bPrimary = b.activeMinutes > 0 ? b.activeMinutes : b.count;
      final cPrim = bPrimary.compareTo(aPrimary);
      if (cPrim != 0) return cPrim;
      final cCnt = b.count.compareTo(a.count);
      return cCnt != 0 ? cCnt : a.common.compareTo(b.common);
    });
    red.sort((a, b) => b.rank.compareTo(a.rank));
    amber.sort((a, b) => b.rank.compareTo(a.rank));

    String? firstBird;
    var totalActiveMin = 0;
    if (calls != null && calls.isNotEmpty) {
      final dedupCalls = sf.deduplicateStationCalls(
        calls,
        crossSource: station.dedupSources,
        crossSourceWindowSeconds: station.dedupWindowSeconds,
        multiModelWindowSeconds: station.filterConfig.multiModelWindowSeconds,
      ).calls;
      totalActiveMin = sf.activeMinutesOf(dedupCalls.map((c) => c.at));
      if (isSingleDay) {
        for (final c in dedupCalls) {
          hourActive[c.at.hour] = true;
          if (firstBird == null &&
              !sf.isBatSpecies(
                c.sci,
                common: c.common,
                modelType: c.modelType,
                classification: c.speciesClass,
              )) {
            firstBird = 'First birdsong at ${clock(c.at)}';
          }
        }
      }
    }

    final hoursCount = hourActive.where((x) => x).length;
    final hasTimeline = hourlyTotal.any((n) => n > 0);
    String? peak;
    if (hasTimeline) {
      var bestHour = 0;
      for (var h = 1; h < 24; h++) {
        if (hourlyTotal[h] > hourlyTotal[bestHour]) bestHour = h;
      }
      if (hourlyTotal[bestHour] > 0) {
        final hh = bestHour.toString().padLeft(2, '0');
        peak = 'Peak hour around $hh:00';
      }
    }

    final combinedPlace = _combinePlace(placeName, placeArea);
    final coordsText = stationPlace != null ? place(stationPlace.$1, stationPlace.$2) : null;
    final where = combinedPlace != null
        ? (coordsText == null ? combinedPlace : '$combinedPlace · $coordsText')
        : coordsText;
    final fallbackRarest = red.isNotEmpty
        ? (sci: red.first.sci, common: red.first.common)
        : (amber.isNotEmpty
            ? (sci: amber.first.sci, common: amber.first.common)
            : (summaries.isNotEmpty ? (sci: summaries.last.sci, common: summaries.last.common) : null));

    return FieldNoteSummary(
      title: 'Summary',
      subtitle: station.name,
      whenText: dateLabel,
      isRemote: true,
      sourceTag: station.name,
      whereText: where,
      weatherText: weatherWords(weather),
      weatherSymbol: weather?['symbol'] as String?,
      rarestSpecies: rarestSpecies ?? fallbackRarest,
      mapCenter: stationPlace,
      speciesCount: species.length,
      totalVisits: totalVisits,
      totalCalls: totalCalls,
      rawCalls: rawCalls,
      totalActiveMinutes: totalActiveMin,
      hoursHeard: hoursCount,
      redListSpecies: [for (final r in red) (sci: r.sci, common: r.common)],
      amberListSpecies: [for (final a in amber) (sci: a.sci, common: a.common)],
      topSpecies: summaries.take(3).toList(),
      timelineBins: hasTimeline ? hourlyTotal : const [],
      timelineLabels: hasTimeline ? const ['00:00', '06:00', '12:00', '18:00', '24:00'] : const [],
      peakLabel: peak,
      dawnOnsetLabel: firstBird,
    );
  }

  /// Lifetime discovery summary across the user's Field Notes journal.
  factory FieldNoteSummary.fromJournal({
    required List<JournalEntry> entries,
    Map<String, ({double lat, double lon})> fallbackLocations = const {},
    SpeciesTraits? traits,
    int sessionCount = 0,
    String Function(String sci, String fallback)? displayName,
  }) {
    String nameOf(String sci, String fallback) =>
        displayName != null ? displayName(sci, fallback) : fallback;

    DateTime? earliest;
    DateTime? latest;
    JournalEntry? firstEntry;
    JournalEntry? latestEntry;
    JournalEntry? lastLocated;
    (double, double)? lastCoord;
    var totalCalls = 0;

    final mapPointKeys = <String>{};
    final points = <(double, double)>[];
    final catCounts = <String, int>{};
    final catFirstSeen = <String, DateTime>{};
    final catOrder = {for (var i = 0; i < allBirdTags.length; i++) allBirdTags[i].id: i};

    ({String sci, String common, double value})? maxSpan;
    ({String sci, String common, double value})? maxMass;
    ({String sci, String common, double value})? minMass;

    for (final e in entries) {
      totalCalls += e.count;
      if (earliest == null || e.firstSeenAt.isBefore(earliest)) {
        earliest = e.firstSeenAt;
        firstEntry = e;
      }
      if (latestEntry == null || e.firstSeenAt.isAfter(latestEntry.firstSeenAt)) {
        latestEntry = e;
      }
      if (latest == null || e.lastSeenAt.isAfter(latest)) {
        latest = e.lastSeenAt;
      }

      final common = nameOf(e.sci, e.common);
      final tr = traits?.of(e.sci);
      if (tr?.wingspanCm != null && tr!.wingspanCm! > 0) {
        if (maxSpan == null || tr.wingspanCm! > maxSpan.value) {
          maxSpan = (sci: e.sci, common: common, value: tr.wingspanCm!);
        }
      }
      if (tr?.massGrams != null && tr!.massGrams! > 0) {
        if (maxMass == null || tr.massGrams! > maxMass.value) {
          maxMass = (sci: e.sci, common: common, value: tr.massGrams!);
        }
        if (minMass == null || tr.massGrams! < minMass.value) {
          minMass = (sci: e.sci, common: common, value: tr.massGrams!);
        }
      }

      final coord = (e.lat != null && e.lon != null)
          ? (e.lat!, e.lon!)
          : () {
              final fb = fallbackLocations[e.sci];
              return fb == null ? null : (fb.lat, fb.lon);
            }();
      if (coord != null) {
        final key = '${coord.$1.toStringAsFixed(3)},${coord.$2.toStringAsFixed(3)}';
        if (mapPointKeys.add(key)) points.add(coord);
        if (lastLocated == null || e.firstSeenAt.isAfter(lastLocated.firstSeenAt)) {
          lastLocated = e;
          lastCoord = coord;
        }
      }

      final tags = tagsForSpecies(
        sci: e.sci,
        common: common,
        trait: tr,
      );
      for (final t in tags) {
        if (!t.isContext) {
          catCounts[t.id] = (catCounts[t.id] ?? 0) + 1;
          final prevDate = catFirstSeen[t.id];
          if (prevDate == null || e.firstSeenAt.isBefore(prevDate)) {
            catFirstSeen[t.id] = e.firstSeenAt;
          }
        }
      }
    }

    final highlights = <({String label, String sci, String common, String detail})>[
      if (firstEntry != null)
        (
          label: 'First find',
          sci: firstEntry.sci,
          common: nameOf(firstEntry.sci, firstEntry.common),
          detail: day(firstEntry.firstSeenAt),
        ),
      if (latestEntry != null && (firstEntry == null || latestEntry.sci != firstEntry.sci || entries.length > 1))
        (
          label: 'Latest find',
          sci: latestEntry.sci,
          common: nameOf(latestEntry.sci, latestEntry.common),
          detail: day(latestEntry.firstSeenAt),
        ),
      if (maxSpan != null)
        (
          label: 'Largest wingspan',
          sci: maxSpan.sci,
          common: maxSpan.common,
          detail: formatWingspan(maxSpan.value),
        ),
      if (maxMass != null)
        (
          label: 'Heaviest',
          sci: maxMass.sci,
          common: maxMass.common,
          detail: formatWeight(maxMass.value),
        ),
      if (minMass != null && (maxMass == null || minMass.sci != maxMass.sci))
        (
          label: 'Smallest',
          sci: minMass.sci,
          common: minMass.common,
          detail: formatWeight(minMass.value),
        ),
    ];

    final whenText = earliest == null || latest == null
        ? 'Nothing recorded yet'
        : (earliest.year == latest.year && earliest.month == latest.month && earliest.day == latest.day)
            ? day(earliest)
            : '${day(earliest)} – ${day(latest)}';

    final lastPlace = lastLocated?.placeName?.trim() ?? '';
    final lastCoordsText = lastCoord != null ? place(lastCoord.$1, lastCoord.$2) : null;
    final where = lastCoordsText == null
        ? (lastPlace.isEmpty ? null : 'Last discovery · $lastPlace')
        : (lastPlace.isEmpty
            ? 'Last discovery · $lastCoordsText'
            : 'Last discovery · $lastPlace · $lastCoordsText');

    final categories = <({BirdTag tag, int count})>[
      for (final tag in allBirdTags)
        if (!tag.isContext) (tag: tag, count: catCounts[tag.id] ?? 0),
    ]..sort((a, b) {
        final aFound = a.count > 0;
        final bFound = b.count > 0;
        if (aFound != bFound) return aFound ? -1 : 1;
        if (aFound && bFound) {
          final aDate = catFirstSeen[a.tag.id];
          final bDate = catFirstSeen[b.tag.id];
          if (aDate != null && bDate != null) {
            final cmp = aDate.compareTo(bDate);
            if (cmp != 0) return cmp;
          }
        }
        return (catOrder[a.tag.id] ?? 0).compareTo(catOrder[b.tag.id] ?? 0);
      });

    final n = entries.length;
    final subtitle = n == 0
        ? 'Your field notes await'
        : 'Hooray — $n ${n == 1 ? 'species' : 'species'} discovered so far!';

    return FieldNoteSummary(
      title: 'Summary',
      subtitle: subtitle,
      whenText: whenText,
      isJournal: true,
      sourceTag: '$n',
      whereText: where,
      encouragementText:
          n == 0 ? 'Step outside and press record to log your first wild encounter.' : null,
      mapCenter: lastCoord,
      mapPoints: points,
      speciesCount: n,
      sessionCount: sessionCount,
      totalCalls: totalCalls,
      rawCalls: totalCalls,
      totalActiveMinutes: 0,
      hoursHeard: 0,
      categoryBreakdown: categories,
      journalHighlights: highlights,
    );
  }

  /// Plain-English field note ready to copy or share.
  String toPlainText() {
    final buf = StringBuffer()
      ..writeln('$title — $subtitle')
      ..writeln(whenText);
    final meta = <String>[
      if (whereText != null && whereText!.isNotEmpty) whereText!,
      if (weatherText.isNotEmpty) weatherText,
      if (distanceKm != null) '${distanceKm!.toStringAsFixed(1)} km walked',
    ];
    if (meta.isNotEmpty) buf.writeln(meta.join(' · '));
    buf.writeln();

    final stats = <String>[
      '$speciesCount ${speciesCount == 1 ? 'species' : 'species'}',
      if (totalVisits > 0) '$totalVisits ${totalVisits == 1 ? 'visit' : 'visits'}',
      if (speciesPerHour != null) '${sf.formatRatePerHour(speciesPerHour!)} richness',
      if (totalActiveMinutes > 0) '$totalActiveMinutes active min',
      if (hoursHeard > 0) '$hoursHeard/24 h active',
      calls(totalCalls),
    ];
    buf.writeln(stats.join(' · '));

    if (newLifers.isNotEmpty) {
      buf.writeln('New lifetime species: ${newLifers.map((e) => e.common).join(', ')}');
    }
    if (redListSpecies.isNotEmpty || amberListSpecies.isNotEmpty) {
      final parts = <String>[
        if (redListSpecies.isNotEmpty)
          '${redListSpecies.length} BoCC5 Red (${redListSpecies.map((e) => e.common).join(', ')})',
        if (amberListSpecies.isNotEmpty)
          '${amberListSpecies.length} BoCC5 Amber (${amberListSpecies.map((e) => e.common).join(', ')})',
      ];
      buf.writeln('Conservation: ${parts.join('; ')}');
    }
    if (topSpecies.isNotEmpty) {
      buf.writeln('Most active:');
      for (final s in topSpecies) {
        final metric = [
          if (s.visits > 0) '${s.visits} ${s.visits == 1 ? 'visit' : 'visits'}',
          if (s.activeMinutes > 0) '${s.activeMinutes} active min',
          calls(s.count),
        ].join(' · ');
        buf.writeln('  • ${s.common} — $metric');
      }
    }
    if (dawnOnsetLabel != null || peakLabel != null) {
      buf.writeln([if (dawnOnsetLabel != null) dawnOnsetLabel!, if (peakLabel != null) peakLabel!].join(' · '));
    }
    return buf.toString().trimRight();
  }
}

/// Calm vintage paper dialog presenting [summary] after stopping a listening
/// walk or when opened from Quick Launch.
class WalkSummarySheet extends StatefulWidget {
  const WalkSummarySheet({
    super.key,
    required this.summary,
    this.artOf,
    this.loadArt,
    this.onOpenSpecies,
    this.onOpenMap,
    this.onOpenFinds,
    this.onSelectCategory,
    this.onExport,
    this.canStepPrev = false,
    this.canStepNext = false,
    this.onStepPrev,
    this.onStepNext,
    this.onOpenCalendar,
    this.featuredSonograph,
    this.loadSonograph,
  });

  final FieldNoteSummary summary;
  final PlateArt? Function(String sci)? artOf;
  final Future<PlateArt?> Function(String sci, String common)? loadArt;
  final ValueChanged<String>? onOpenSpecies;
  final VoidCallback? onOpenMap;
  final VoidCallback? onOpenFinds;
  final ValueChanged<BirdTag>? onSelectCategory;
  final Future<void> Function(BuildContext context)? onExport;
  final bool canStepPrev;
  final bool canStepNext;
  final VoidCallback? onStepPrev;
  final VoidCallback? onStepNext;
  final VoidCallback? onOpenCalendar;
  final ({String sci, String common, String reason, File? file, String? url, File? audioFile, String? audioUrl})?
      featuredSonograph;
  final Future<({File? file, String? url, File? audioFile, String? audioUrl})?> Function(String sci)? loadSonograph;

  static Future<void> show(
    BuildContext context, {
    required FieldNoteSummary summary,
    PlateArt? Function(String sci)? artOf,
    Future<PlateArt?> Function(String sci, String common)? loadArt,
    ValueChanged<String>? onOpenSpecies,
    VoidCallback? onOpenMap,
    VoidCallback? onOpenFinds,
    ValueChanged<BirdTag>? onSelectCategory,
    Future<void> Function(BuildContext context)? onExport,
    bool canStepPrev = false,
    bool canStepNext = false,
    VoidCallback? onStepPrev,
    VoidCallback? onStepNext,
    VoidCallback? onOpenCalendar,
    ({String sci, String common, String reason, File? file, String? url, File? audioFile, String? audioUrl})?
        featuredSonograph,
    Future<({File? file, String? url, File? audioFile, String? audioUrl})?> Function(String sci)? loadSonograph,
  }) {
    return showDialog<void>(
      context: context,
      barrierColor: const Color(0x8C2A241C),
      builder: (_) => WalkSummarySheet(
        summary: summary,
        artOf: artOf,
        loadArt: loadArt,
        onOpenSpecies: onOpenSpecies,
        onOpenMap: onOpenMap,
        onOpenFinds: onOpenFinds,
        onSelectCategory: onSelectCategory,
        onExport: onExport,
        canStepPrev: canStepPrev,
        canStepNext: canStepNext,
        onStepPrev: onStepPrev,
        onStepNext: onStepNext,
        onOpenCalendar: onOpenCalendar,
        featuredSonograph: featuredSonograph,
        loadSonograph: loadSonograph,
      ),
    );
  }

  @override
  State<WalkSummarySheet> createState() => _WalkSummarySheetState();
}

class _WalkSummarySheetState extends State<WalkSummarySheet> {
  final _shotKey = GlobalKey();
  final _shareBtnKey = GlobalKey();
  final _miniMapKey = GlobalKey();
  final Map<String, PlateArt> _loadedArt = {};
  bool _capturing = false;
  bool _showAllRedList = false;
  bool _showAllAmberList = false;
  SonographPalette _sonographPalette = SonographPalette.dark;
  ({String sci, String common, String reason, File? file, String? url, File? audioFile, String? audioUrl})?
      _featuredSonograph;

  static const int _conservationPreviewLimit = 7;

  FieldNoteSummary get summary => widget.summary;

  PlateArt? _artFor(String sci) => _loadedArt[sci] ?? widget.artOf?.call(sci);

  @override
  void initState() {
    super.initState();
    _featuredSonograph = widget.featuredSonograph;
    _loadMissingArt();
    if (_featuredSonograph == null && widget.loadSonograph != null) {
      unawaited(_loadFeaturedSonograph());
    }
  }

  Future<void> _loadFeaturedSonograph() async {
    final loader = widget.loadSonograph;
    if (loader == null) return;
    final candidates = <({String sci, String common, String reason})>[
      for (final s in summary.redListSpecies) (sci: s.sci, common: s.common, reason: 'Red-listed'),
      for (final s in summary.amberListSpecies) (sci: s.sci, common: s.common, reason: 'Amber-listed'),
      if (summary.rarestSpecies != null)
        (sci: summary.rarestSpecies!.sci, common: summary.rarestSpecies!.common, reason: 'Rarest'),
    ];
    for (final c in candidates) {
      try {
        final media = await loader(c.sci);
        if (!mounted) return;
        if (media != null && (media.file != null || (media.url != null && media.url!.isNotEmpty))) {
          setState(() {
            _featuredSonograph = (
              sci: c.sci,
              common: c.common,
              reason: c.reason,
              file: media.file,
              url: media.url,
              audioFile: media.audioFile,
              audioUrl: media.audioUrl,
            );
          });
          if (_artFor(c.sci) == null && widget.loadArt != null) {
            unawaited(widget.loadArt!(c.sci, c.common).then((art) {
              if (mounted && art != null) setState(() => _loadedArt[c.sci] = art);
            }).catchError((_) {}));
          }
          return;
        }
      } catch (_) {}
    }
  }

  Future<void> _loadMissingArt() async {
    final loader = widget.loadArt;
    if (loader == null) return;
    final needed = <String, String>{};
    void consider(String sci, String common) {
      if (_artFor(sci) != null) return;
      needed.putIfAbsent(sci, () => common);
    }

    final rarest = summary.rarestSpecies;
    if (rarest != null) consider(rarest.sci, rarest.common);
    final feat = _featuredSonograph;
    if (feat != null) consider(feat.sci, feat.common);
    final redFirst = summary.redListSpecies.firstOrNull;
    if (redFirst != null) consider(redFirst.sci, redFirst.common);
    final amberFirst = summary.amberListSpecies.firstOrNull;
    if (amberFirst != null) consider(amberFirst.sci, amberFirst.common);
    for (final sp in summary.topSpecies) {
      consider(sp.sci, sp.common);
    }
    for (final h in summary.journalHighlights) {
      consider(h.sci, h.common);
    }
    if (needed.isEmpty) return;

    await Future.wait([
      for (final e in needed.entries)
        loader(e.key, e.value).then((art) {
          if (art != null) _loadedArt[e.key] = art;
        }).catchError((_) {}),
    ]);
    if (mounted && _loadedArt.isNotEmpty) setState(() {});
  }

  void _popIfModal() {
    final nav = Navigator.of(context);
    if (nav.canPop()) nav.pop();
  }

  Future<Uint8List?> _captureImage() async {
    final box = _shotKey.currentContext?.findRenderObject();
    if (box is! RenderRepaintBoundary) return null;
    final ratio = screenshotPixelRatio(box.size, MediaQuery.devicePixelRatioOf(context));
    final image = await box.toImage(pixelRatio: ratio);
    try {
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      return png?.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  }

  Future<void> _shareScreenshot() async {
    if (_capturing) return;
    final box = _shareBtnKey.currentContext?.findRenderObject() as RenderBox?;
    final from = box == null ? null : box.localToGlobal(Offset.zero) & box.size;
    Uint8List? png;
    setState(() => _capturing = true);
    try {
      await WidgetsBinding.instance.endOfFrame;
      await Future<void>.delayed(const Duration(milliseconds: 60));
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) png = await _captureImage();
    } finally {
      if (mounted) setState(() => _capturing = false);
    }

    var shared = false;
    if (png != null && PlateShare.supported) {
      try {
        shared = await PlateShare.share(text: 'Field note from birdsongs.ai', from: from, png: png);
      } catch (_) {}
    }
    if (!shared && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Couldn't share summary screenshot.")),
      );
    }
  }

  Future<void> _saveScreenshot() async {
    if (_capturing) return;
    Uint8List? png;
    setState(() => _capturing = true);
    try {
      await WidgetsBinding.instance.endOfFrame;
      await Future<void>.delayed(const Duration(milliseconds: 60));
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) png = await _captureImage();
    } finally {
      if (mounted) setState(() => _capturing = false);
    }

    if (png == null || !PlateShare.supported || !mounted) return;
    var res = 'failed';
    try {
      res = await PlateShare.saveToPhotos(png: png);
    } catch (_) {}
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(switch (res) {
          'saved' => 'Saved to Photos.',
          'denied' => 'birdsongs.ai may not add to Photos: allow it in Settings.',
          _ => "Couldn't save summary to Photos.",
        }),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final pad = MediaQuery.paddingOf(context);
    final narrow = screen.width <= 720;
    final wideBody = screen.width >= 880;
    final topPad = narrow ? (pad.top > 24 ? math.max(16.0, pad.top - 16.0) : math.max(8.0, pad.top)) : 0.0;
    final bottomPad = narrow ? math.max(16.0, pad.bottom) : 0.0;

    final leftMeta = <String>[
      if (summary.whereText != null && summary.whereText!.isNotEmpty) summary.whereText!,
      if (summary.distanceKm != null) '${summary.distanceKm!.toStringAsFixed(1)} km walked',
    ];
    final hasMap = summary.mapCenter != null || summary.mapTrack.isNotEmpty || summary.mapPoints.isNotEmpty;

    final headlineStyle = TextStyle(
      fontFamily: serif,
      fontSize: narrow ? 20 : 24,
      height: 1.15,
      color: ink,
    );

    final headerDetails = summary.isJournal
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              summary.speciesCount == 0
                  ? Text(summary.subtitle, style: headlineStyle)
                  : Text.rich(
                      TextSpan(
                        style: headlineStyle,
                        children: [
                          TextSpan(text: 'Hooray – ${summary.speciesCount} '),
                          const WidgetSpan(
                            alignment: PlaceholderAlignment.middle,
                            child: Padding(
                              padding: EdgeInsets.only(bottom: 2),
                              child: Icon(Symbols.favorite, fill: 1.0, size: 19, color: heartRed),
                            ),
                          ),
                          const TextSpan(text: ' species discovered so far!'),
                        ],
                      ),
                    ),
              const SizedBox(height: 6),
              Text(
                summary.whenText,
                style: const TextStyle(
                  fontFamily: serif,
                  fontStyle: FontStyle.italic,
                  fontSize: 14.5,
                  color: ink,
                ),
              ),
              if (leftMeta.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  leftMeta.join(' · '),
                  style: const TextStyle(
                    fontFamily: serif,
                    fontStyle: FontStyle.italic,
                    fontSize: 13.5,
                    color: ink,
                  ),
                ),
              ],
              if (summary.encouragementText != null && summary.encouragementText!.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  summary.encouragementText!,
                  style: const TextStyle(
                    fontFamily: serif,
                    fontStyle: FontStyle.italic,
                    fontSize: 14.5,
                    color: ink,
                  ),
                ),
              ],
            ],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                summary.subtitle,
                style: headlineStyle,
              ),
              const SizedBox(height: 6),
              Text(
                summary.whenText,
                style: const TextStyle(
                  fontFamily: serif,
                  fontStyle: FontStyle.italic,
                  fontSize: 14.5,
                  color: ink,
                ),
              ),
              if (leftMeta.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  leftMeta.join(' · '),
                  style: const TextStyle(
                    fontFamily: serif,
                    fontStyle: FontStyle.italic,
                    fontSize: 13.5,
                    color: ink,
                  ),
                ),
              ],
            ],
          );

    final headerLeft = hasMap
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SummaryMiniMap(
                key: _miniMapKey,
                center: summary.mapCenter,
                track: summary.mapTrack,
                points: summary.mapPoints,
                onTap: widget.onOpenMap,
              ),
              SizedBox(width: narrow ? 12 : 20),
              Expanded(child: headerDetails),
            ],
          )
        : headerDetails;

    final rightItems = summary.isJournal
        ? const <Widget>[]
        : <Widget>[
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 220),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    summary.isRemote ? Symbols.sensors : Symbols.mic,
                    size: 16,
                    weight: 500,
                    color: ink,
                  ),
                  if (summary.sourceTag != null && summary.sourceTag!.isNotEmpty) ...[
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        summary.sourceTag!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontFamily: serif,
                          fontSize: 14.5,
                          color: ink,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ];

    final hasLifers = summary.newLifers.isNotEmpty;
    final hasConservation = summary.redListSpecies.isNotEmpty || summary.amberListSpecies.isNotEmpty;
    final hasCategories = summary.categoryBreakdown.isNotEmpty;
    final hasJournalHighlights = summary.journalHighlights.isNotEmpty;
    final hasTopSpecies = summary.topSpecies.isNotEmpty && !hasCategories;
    final hasTimeline = summary.timelineBins.isNotEmpty && summary.timelineBins.any((n) => n > 0);

    final lifersWidget = !hasLifers
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SectionTitle('New lifetime species (${summary.newLifers.length})'),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final sp in summary.newLifers)
                    _SpeciesPill(
                      label: sp.common,
                      icon: Symbols.favorite,
                      iconColor: heartRed,
                      onTap: widget.onOpenSpecies == null ? null : () => widget.onOpenSpecies!(sp.sci),
                    ),
                ],
              ),
            ],
          );

    final conservationWidget = !hasConservation
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const _SectionTitle('Conservation status'),
              const SizedBox(height: 4),
              Text(
                _conservationLine(),
                style: const TextStyle(
                  fontFamily: serif,
                  fontStyle: FontStyle.italic,
                  fontSize: 14.5,
                  color: ink,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final sp in (_showAllRedList
                      ? summary.redListSpecies
                      : summary.redListSpecies.take(_conservationPreviewLimit)))
                    _SpeciesPill(
                      label: sp.common,
                      icon: Symbols.pulse_alert,
                      iconColor: ink,
                      onTap: widget.onOpenSpecies == null ? null : () => widget.onOpenSpecies!(sp.sci),
                    ),
                  if (summary.redListSpecies.length > _conservationPreviewLimit)
                    _SpeciesPill(
                      label: _showAllRedList
                          ? 'Show less'
                          : 'Show ${summary.redListSpecies.length - _conservationPreviewLimit} more',
                      icon: _showAllRedList ? Symbols.expand_less : Symbols.expand_more,
                      iconColor: ink,
                      onTap: () => setState(() => _showAllRedList = !_showAllRedList),
                    ),
                  for (final sp in (_showAllAmberList
                      ? summary.amberListSpecies
                      : summary.amberListSpecies.take(_conservationPreviewLimit)))
                    _SpeciesPill(
                      label: sp.common,
                      icon: Symbols.priority_high,
                      iconColor: ink,
                      onTap: widget.onOpenSpecies == null ? null : () => widget.onOpenSpecies!(sp.sci),
                    ),
                  if (summary.amberListSpecies.length > _conservationPreviewLimit)
                    _SpeciesPill(
                      label: _showAllAmberList
                          ? 'Show less'
                          : 'Show ${summary.amberListSpecies.length - _conservationPreviewLimit} more',
                      icon: _showAllAmberList ? Symbols.expand_less : Symbols.expand_more,
                      iconColor: ink,
                      onTap: () => setState(() => _showAllAmberList = !_showAllAmberList),
                    ),
                ],
              ),
            ],
          );

    final featSonograph = _featuredSonograph;
    final featuredSonographWidget = featSonograph == null ||
            (featSonograph.file == null && (featSonograph.url == null || featSonograph.url!.isEmpty))
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SectionTitle('${featSonograph.reason} sonograph · ${featSonograph.common}'),
              const SizedBox(height: 6),
              SpectrogramBand(
                file: featSonograph.file,
                url: featSonograph.url,
                audioFile: featSonograph.audioFile,
                audioUrl: featSonograph.audioUrl,
                speciesName: featSonograph.common,
                sciName: featSonograph.sci,
                art: _artFor(featSonograph.sci),
                height: 92,
                padding: EdgeInsets.zero,
                darkBackground: _sonographPalette.isDark,
                palette: _sonographPalette,
                showPlayButton: true,
                onToggleInvert: () => setState(() => _sonographPalette = _sonographPalette.next),
                allowFullscreen: false,
                onTap: () => showFullScreenSpectrogram(
                  context,
                  file: featSonograph.file,
                  url: featSonograph.url,
                  audioFile: featSonograph.audioFile,
                  audioUrl: featSonograph.audioUrl,
                  speciesName: featSonograph.common,
                  sciName: featSonograph.sci,
                  art: _artFor(featSonograph.sci),
                  artFuture: widget.loadArt?.call(featSonograph.sci, featSonograph.common),
                  onOpenSpecies: widget.onOpenSpecies == null ? null : () => widget.onOpenSpecies!(featSonograph.sci),
                  darkBackground: _sonographPalette.isDark,
                  palette: _sonographPalette,
                ),
              ),
            ],
          );

    final categoriesWidget = !hasCategories
        ? null
        : _CategoryBreakdownSection(
            categories: summary.categoryBreakdown,
            onSelectCategory: widget.onSelectCategory == null
                ? null
                : (tag) {
                    _popIfModal();
                    widget.onSelectCategory!(tag);
                  },
          );

    final topSpeciesWidget = !hasTopSpecies
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const _SectionTitle('Most active species'),
              const SizedBox(height: 8),
              for (final sp in summary.topSpecies)
                _TopSpeciesRow(
                  species: sp,
                  art: _artFor(sp.sci),
                  onTap: widget.onOpenSpecies == null ? null : () => widget.onOpenSpecies!(sp.sci),
                ),
            ],
          );

    final timelineWidget = !hasTimeline
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const _SectionTitle('Activity over time'),
              const SizedBox(height: 8),
              _ActivitySparkbar(bins: summary.timelineBins),
              if (summary.timelineLabels.isNotEmpty) ...[
                const SizedBox(height: 4),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    for (final label in summary.timelineLabels)
                      Text(
                        label,
                        style: const TextStyle(fontFamily: serif, fontSize: 12, color: ink),
                      ),
                  ],
                ),
              ],
              if (summary.dawnOnsetLabel != null || summary.peakLabel != null) ...[
                const SizedBox(height: 4),
                Text(
                  [
                    if (summary.dawnOnsetLabel != null) summary.dawnOnsetLabel!,
                    if (summary.peakLabel != null) summary.peakLabel!,
                  ].join(' · '),
                  style: const TextStyle(
                    fontFamily: serif,
                    fontStyle: FontStyle.italic,
                    fontSize: 13.5,
                    color: ink,
                  ),
                ),
              ],
            ],
          );

    final highlightsWidget = !hasJournalHighlights
        ? null
        : _JournalHighlightsSection(
            highlights: summary.journalHighlights,
            artOf: _artFor,
            onOpenSpecies: widget.onOpenSpecies,
          );

    Widget buildBodySections() {
      final hasRightHighlights =
          lifersWidget != null || conservationWidget != null || featuredSonographWidget != null || highlightsWidget != null;
      final primaryLeft = categoriesWidget ?? topSpeciesWidget;
      if (wideBody && primaryLeft != null && (hasRightHighlights || timelineWidget != null)) {
        final leftWidgets = <Widget>[
          primaryLeft,
          if (hasRightHighlights && timelineWidget != null) ...[
            const SizedBox(height: 18),
            timelineWidget,
          ],
        ];
        final rightWidgets = <Widget>[
          if (highlightsWidget != null) highlightsWidget,
          if (lifersWidget != null) lifersWidget,
          if (lifersWidget != null && conservationWidget != null) const SizedBox(height: 18),
          if (conservationWidget != null) conservationWidget,
          if (conservationWidget != null && featuredSonographWidget != null) const SizedBox(height: 14),
          if (featuredSonographWidget != null) featuredSonographWidget,
          if (!hasRightHighlights && timelineWidget != null) timelineWidget,
        ];
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: leftWidgets),
            ),
            SizedBox(
              width: 52,
              child: Center(
                child: Container(width: 1, height: 110, color: rule.withValues(alpha: 0.45)),
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(left: 4),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rightWidgets),
              ),
            ),
          ],
        );
      }
      final all = <Widget>[
        if (highlightsWidget != null) highlightsWidget,
        if (lifersWidget != null) lifersWidget,
        if (conservationWidget != null) conservationWidget,
        if (featuredSonographWidget != null) featuredSonographWidget,
        if (categoriesWidget != null) categoriesWidget,
        if (topSpeciesWidget != null) topSpeciesWidget,
        if (timelineWidget != null) timelineWidget,
      ];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < all.length; i++) ...[
            if (i > 0) const SizedBox(height: 18),
            all[i],
          ],
        ],
      );
    }

    final hasNav = widget.onStepPrev != null || widget.onStepNext != null || widget.onOpenCalendar != null;
    final calendarNav = !hasNav
        ? null
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                padding: EdgeInsets.zero,
                iconSize: 20,
                tooltip: 'Earlier',
                color: widget.canStepPrev ? ink : sepia.withValues(alpha: 0.4),
                icon: const Icon(Symbols.chevron_left),
                onPressed: widget.canStepPrev && widget.onStepPrev != null
                    ? () {
                        hapticTap();
                        _popIfModal();
                        widget.onStepPrev!();
                      }
                    : null,
              ),
              Container(width: narrow ? 28 : 56, height: 1, color: rule.withValues(alpha: 0.85)),
              IconButton(
                constraints: const BoxConstraints.tightFor(width: 34, height: 32),
                padding: EdgeInsets.zero,
                iconSize: 18,
                tooltip: 'Calendar',
                color: ink,
                icon: const Icon(Symbols.calendar_today),
                onPressed: widget.onOpenCalendar == null
                    ? null
                    : () {
                        hapticTap();
                        widget.onOpenCalendar!();
                      },
              ),
              Container(width: narrow ? 28 : 56, height: 1, color: rule.withValues(alpha: 0.85)),
              IconButton(
                constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                padding: EdgeInsets.zero,
                iconSize: 20,
                tooltip: 'Later',
                color: widget.canStepNext ? ink : sepia.withValues(alpha: 0.4),
                icon: const Icon(Symbols.chevron_right),
                onPressed: widget.canStepNext && widget.onStepNext != null
                    ? () {
                        hapticTap();
                        _popIfModal();
                        widget.onStepNext!();
                      }
                    : null,
              ),
            ],
          );

    final footerActions = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Builder(
          builder: (bc) => IconButton(
            key: _shareBtnKey,
            tooltip: 'Share',
            icon: const Icon(Symbols.ios_share, size: 20, color: ink),
            onPressed: () async {
              hapticTap();
              final picked = await showModernMenu<String>(
                anchorContext: bc,
                minWidth: 184,
                items: [
                  const ModernMenuItem(value: 'share', icon: Symbols.ios_share, label: 'Share'),
                  const ModernMenuItem(value: 'save', icon: Symbols.photo_library, label: 'Save to Photos'),
                  if (widget.onExport != null)
                    const ModernMenuItem(value: 'export', icon: Symbols.download, label: 'Export data'),
                ],
              );
              if (picked == 'share') unawaited(_shareScreenshot());
              if (picked == 'save') unawaited(_saveScreenshot());
              if (picked == 'export' && widget.onExport != null && bc.mounted) {
                unawaited(widget.onExport!(bc));
              }
            },
          ),
        ),
      ],
    );

    final content = ColoredBox(
      color: paper,
      child: Stack(
        children: [
          SingleChildScrollView(
            child: RepaintBoundary(
              key: _shotKey,
              child: ColoredBox(
                color: paper,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    narrow ? 20 : 32,
                    narrow ? topPad + 20 : 28,
                    narrow ? 20 : 32,
                    narrow ? bottomPad + 24 : 26,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                  if (_capturing) ...[
                    const Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'BIRDSONGS.AI',
                        style: TextStyle(
                          fontFamily: caps,
                          fontSize: 12.5,
                          letterSpacing: 1.8,
                          color: ink,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  Padding(
                    padding: const EdgeInsets.only(right: 28),
                    child: !narrow && rightItems.isNotEmpty
                        ? Row(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Expanded(child: headerLeft),
                              const SizedBox(width: 20),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  for (var i = 0; i < rightItems.length; i++) ...[
                                    if (i > 0) const SizedBox(width: 14),
                                    rightItems[i],
                                  ],
                                ],
                              ),
                            ],
                          )
                        : headerLeft,
                  ),
                  if (narrow && rightItems.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Align(
                      alignment: Alignment.centerRight,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: rightItems,
                      ),
                    ),
                  ],
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 14),
                    child: Divider(height: 1, color: rule),
                  ),
                  _SnapshotRow(
                    summary: summary,
                    artOf: _artFor,
                    onOpenSpecies: widget.onOpenSpecies,
                    onOpenFinds: widget.onOpenFinds == null
                        ? null
                        : () {
                            _popIfModal();
                            widget.onOpenFinds!();
                          },
                  ),
                  if (hasLifers || hasConservation || hasCategories || hasJournalHighlights || hasTopSpecies || hasTimeline) ...[
                    const SizedBox(height: 18),
                    buildBodySections(),
                  ],
                  if (!_capturing) ...[
                    const SizedBox(height: 20),
                    const Divider(height: 1, color: rule),
                    const SizedBox(height: 12),
                    if (calendarNav != null)
                      Row(
                        children: [
                          calendarNav,
                          const Spacer(),
                          footerActions,
                        ],
                      )
                    else
                      Align(alignment: Alignment.centerRight, child: footerActions),
                  ],
                ],
                  ),
                ),
              ),
            ),
          ),
            if (!_capturing)
              Positioned(
                top: narrow ? topPad + 4 : 8,
                right: narrow ? 6 : 8,
                child: IconButton(
                  tooltip: 'Close',
                  icon: const Icon(Symbols.close),
                  color: ink,
                  onPressed: _popIfModal,
                ),
              ),
        ],
      ),
    );

    if (narrow) {
      return Dialog.fullscreen(backgroundColor: paper, child: content);
    }
    return Dialog(
      backgroundColor: paper.withValues(alpha: 0.98),
      surfaceTintColor: Colors.transparent,
      elevation: 10,
      shadowColor: const Color(0x382A241C),
      insetPadding: EdgeInsets.symmetric(horizontal: screen.width * 0.03, vertical: screen.height * 0.04),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: rule.withValues(alpha: 0.7)),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: math.min(screen.width * 0.92, 1120.0),
          maxHeight: screen.height * 0.90,
        ),
        child: content,
      ),
    );
  }

  String _conservationLine() {
    final r = summary.redListSpecies.length;
    final a = summary.amberListSpecies.length;
    final parts = <String>[
      if (r > 0) '${r}x Red-list',
      if (a > 0) '${a}x Amber-list',
    ];
    return '${parts.join(' and ')} species recorded here.';
  }
}

class _RarestBirdTile extends StatelessWidget {
  const _RarestBirdTile({
    required this.species,
    this.art,
    this.onTap,
  });

  final ({String sci, String common}) species;
  final PlateArt? art;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Rarest: ${species.common}',
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap == null
              ? null
              : () {
                  hapticTap();
                  onTap!();
                },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 58,
                  height: 52,
                  child: art == null
                      ? Icon(Symbols.flutter_dash, size: 28, color: ink.withValues(alpha: 0.75))
                      : PlateImage(art: art!, width: 58),
                ),
                const SizedBox(height: 2),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 96),
                  child: Text(
                    species.common,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontFamily: serif,
                      fontStyle: FontStyle.italic,
                      fontSize: 11.5,
                      color: ink,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CategoryBreakdownSection extends StatelessWidget {
  const _CategoryBreakdownSection({
    required this.categories,
    this.onSelectCategory,
  });

  final List<({BirdTag tag, int count})> categories;
  final ValueChanged<BirdTag>? onSelectCategory;

  @override
  Widget build(BuildContext context) {
    final found = [for (final c in categories) if (c.count > 0) c];
    final missing = [for (final c in categories) if (c.count == 0) c];

    Widget chip(({BirdTag tag, int count}) c, {required bool active}) {
      return Opacity(
        opacity: active ? 1.0 : 0.42,
        child: Material(
          color: paperDeep.withValues(alpha: active ? 0.55 : 0.28),
          borderRadius: BorderRadius.circular(12),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: active && onSelectCategory != null
                ? () {
                    hapticTap();
                    onSelectCategory!(c.tag);
                  }
                : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (active) ...[
                    Text(
                      '${c.count}×',
                      style: const TextStyle(fontFamily: caps, fontSize: 12, color: ink),
                    ),
                    const SizedBox(width: 5),
                  ],
                  BirdTagIcon(tag: c.tag, size: 15, color: ink),
                  const SizedBox(width: 5),
                  Text(
                    c.tag.label,
                    style: const TextStyle(fontFamily: serif, fontSize: 13.5, color: ink),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _SectionTitle('Species categories'),
        const SizedBox(height: 8),
        if (found.isNotEmpty)
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final c in found) chip(c, active: true),
            ],
          ),
        if (missing.isNotEmpty) ...[
          const SizedBox(height: 10),
          const Text(
            'Still to find',
            style: TextStyle(
              fontFamily: serif,
              fontStyle: FontStyle.italic,
              fontSize: 13,
              color: ink,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final c in missing) chip(c, active: false),
            ],
          ),
        ],
      ],
    );
  }
}

class _JournalHighlightsSection extends StatelessWidget {
  const _JournalHighlightsSection({
    required this.highlights,
    this.artOf,
    this.onOpenSpecies,
  });

  final List<({String label, String sci, String common, String detail})> highlights;
  final PlateArt? Function(String sci)? artOf;
  final ValueChanged<String>? onOpenSpecies;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _SectionTitle('Milestones & records'),
        const SizedBox(height: 8),
        for (final h in highlights)
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: onOpenSpecies == null
                ? null
                : () {
                    hapticTap();
                    onOpenSpecies!(h.sci);
                  },
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
              child: Row(
                children: [
                  SizedBox(
                    width: 44,
                    height: 44,
                    child: artOf?.call(h.sci) == null
                        ? Icon(Symbols.flutter_dash, size: 24, color: ink.withValues(alpha: 0.7))
                        : PlateImage(art: artOf!(h.sci)!, width: 44),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          h.label,
                          style: const TextStyle(fontFamily: caps, fontSize: 12.5, letterSpacing: 0.5, color: ink),
                        ),
                        Text(
                          h.common,
                          style: const TextStyle(
                            fontFamily: serif,
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                            color: ink,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    h.detail,
                    style: const TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 13.5, color: ink),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _SummaryMiniMap extends StatefulWidget {
  const _SummaryMiniMap({
    super.key,
    this.center,
    this.track = const [],
    this.points = const [],
    this.onTap,
  });

  final (double, double)? center;
  final List<(double, double)> track;
  final List<(double, double)> points;
  final VoidCallback? onTap;

  @override
  State<_SummaryMiniMap> createState() => _SummaryMiniMapState();
}

class _SummaryMiniMapState extends State<_SummaryMiniMap> {
  final _map = MapController();
  MiniMapKit? _kit;
  List<Polyline> _contours = const [];
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    if (!Platform.environment.containsKey('FLUTTER_TEST')) {
      loadMiniMapKit().then((k) {
        if (mounted) setState(() => _kit = k);
      }).catchError((_) {});
    }
  }

  @override
  void dispose() {
    _map.dispose();
    super.dispose();
  }

  Future<void> _loadContours([LatLng? fallbackCenter]) async {
    if (!mounted || !_ready || Platform.environment.containsKey('FLUTTER_TEST')) return;
    try {
      var bounds = _map.camera.visibleBounds;
      var zoom = _map.camera.zoom;
      if ((bounds.east - bounds.west).abs() < 1e-5 || (bounds.north - bounds.south).abs() < 1e-5) {
        final c = fallbackCenter ?? _map.camera.center;
        bounds = LatLngBounds(
          LatLng(c.latitude - 0.015, c.longitude - 0.025),
          LatLng(c.latitude + 0.015, c.longitude + 0.025),
        );
        zoom = math.max(zoom, 12.0);
      }
      final lines = await loadMiniMapContours(bounds, zoom);
      if (mounted) setState(() => _contours = lines);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final trackPts = <LatLng>[for (final p in widget.track) LatLng(p.$1, p.$2)];
    final spotPts = <LatLng>[for (final p in widget.points) LatLng(p.$1, p.$2)];
    final fitPts = trackPts.length >= 2 ? trackPts : spotPts;
    final dot = widget.center != null
        ? LatLng(widget.center!.$1, widget.center!.$2)
        : (fitPts.isNotEmpty ? fitPts.first : null);
    if (dot == null && fitPts.isEmpty) return const SizedBox.shrink();

    void onReady() {
      _ready = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _loadContours(dot));
    }

    final mapOptions = fitPts.length >= 2
        ? MapOptions(
            initialCameraFit: CameraFit.bounds(
              bounds: LatLngBounds.fromPoints(fitPts),
              padding: const EdgeInsets.all(14),
              maxZoom: 15.0,
            ),
            backgroundColor: paper,
            interactionOptions: const InteractionOptions(flags: InteractiveFlag.none),
            onMapReady: onReady,
          )
        : MapOptions(
            initialCenter: dot!,
            initialZoom: 12.5,
            backgroundColor: paper,
            interactionOptions: const InteractionOptions(flags: InteractiveFlag.none),
            onMapReady: onReady,
          );

    return Tooltip(
      message: 'Open map',
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: widget.onTap == null
            ? null
            : () {
                hapticTap();
                widget.onTap!();
              },
        child: Container(
          width: 148,
          height: 96,
          decoration: BoxDecoration(
            color: paperDeep.withValues(alpha: 0.45),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: rule.withValues(alpha: 0.7)),
          ),
          clipBehavior: Clip.antiAlias,
          child: AbsorbPointer(
            child: FlutterMap(
              mapController: _map,
              options: mapOptions,
              children: [
                if (_kit != null)
                  vt.VectorTileLayer(
                    theme: _kit!.theme,
                    tileProviders: _kit!.providers,
                    sprites: _kit!.sprites,
                    glyphs: _kit!.glyphs,
                  ),
                if (_contours.isNotEmpty) PolylineLayer(polylines: _contours),
                if (_kit != null)
                  vt.VectorTileLayer(
                    theme: _kit!.reserves,
                    tileProviders: _kit!.providers,
                    sprites: _kit!.sprites,
                    glyphs: _kit!.glyphs,
                  ),
                if (trackPts.length >= 2)
                  PolylineLayer(
                    polylines: [
                      Polyline(points: trackPts, strokeWidth: 2.0, color: ink),
                    ],
                  ),
                MarkerLayer(
                  markers: [
                    for (final pt in spotPts)
                      Marker(
                        point: pt,
                        width: 11,
                        height: 11,
                        child: const Icon(Symbols.favorite, fill: 1.0, size: 10, color: heartRed),
                      ),
                    if (dot != null)
                      Marker(
                        point: dot,
                        width: 16,
                        height: 16,
                        child: const Icon(Symbols.favorite, fill: 1.0, size: 14, color: heartRed),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
        text,
        style: const TextStyle(
          fontFamily: caps,
          fontSize: 13,
          letterSpacing: 0.8,
          color: ink,
        ),
      );
}

class _SnapshotRow extends StatelessWidget {
  const _SnapshotRow({
    required this.summary,
    this.artOf,
    this.onOpenSpecies,
    this.onOpenFinds,
  });

  final FieldNoteSummary summary;
  final PlateArt? Function(String sci)? artOf;
  final ValueChanged<String>? onOpenSpecies;
  final VoidCallback? onOpenFinds;

  @override
  Widget build(BuildContext context) {
    final items = <({String value, String label})>[
      (value: thousands(summary.speciesCount), label: 'Species'),
      if (summary.sessionCount > 0)
        (value: thousands(summary.sessionCount), label: summary.sessionCount == 1 ? 'Session' : 'Sessions'),
      if (summary.totalVisits > 0)
        (value: thousands(summary.totalVisits), label: summary.totalVisits == 1 ? 'Visit' : 'Visits'),
      if (summary.speciesPerHour != null)
        (value: sf.formatRatePerHour(summary.speciesPerHour!), label: 'Richness'),
      if (summary.totalActiveMinutes > 0)
        (value: '${thousands(summary.totalActiveMinutes)} min', label: 'Active min')
      else if (summary.hoursHeard > 0)
        (value: '${summary.hoursHeard} / 24 h', label: 'Hours heard'),
      (
        value: thousands(summary.totalCalls),
        label: summary.rawCalls > summary.totalCalls
            ? 'Events (${thousands(summary.rawCalls)} raw)'
            : 'Calls',
      ),
    ];

    final rarest = summary.rarestSpecies;
    final rarestTile = rarest == null
        ? null
        : _RarestBirdTile(
            species: rarest,
            art: artOf?.call(rarest.sci),
            onTap: onOpenSpecies == null ? null : () => onOpenSpecies!(rarest.sci),
          );
    final weatherTile = (summary.isJournal || summary.weatherText.isEmpty)
        ? null
        : () {
            final comma = summary.weatherText.indexOf(',');
            final tempPart = comma < 0 ? summary.weatherText : summary.weatherText.substring(0, comma).trim();
            final condPart = comma < 0 ? '' : summary.weatherText.substring(comma + 1).trim();
            return ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 112),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (summary.weatherSymbol != null && summary.weatherSymbol!.isNotEmpty) ...[
                          Icon(weatherIcon(summary.weatherSymbol!), size: 17, color: ink),
                          const SizedBox(width: 4),
                        ],
                        Text(
                          tempPart,
                          style: const TextStyle(fontFamily: serif, fontSize: 19, color: ink),
                        ),
                      ],
                    ),
                    if (condPart.isNotEmpty) ...[
                      const SizedBox(height: 1),
                      Text(
                        condPart,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontFamily: caps,
                          fontSize: 10.5,
                          letterSpacing: 0.4,
                          color: ink,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          }();

    return LayoutBuilder(builder: (context, box) {
      final hasTopExtras = rarestTile != null || weatherTile != null;
      final stackTop = hasTopExtras && box.maxWidth < 520;
      final metricCells = Row(
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) Container(width: 1, height: 32, color: paper.withValues(alpha: 0.22)),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    items[i].value,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontFamily: serif, fontSize: 19, color: paper),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    items[i].label,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: caps,
                      fontSize: 10.5,
                      letterSpacing: 0.4,
                      color: paper.withValues(alpha: 0.80),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      );
      final clickableMetrics = onOpenFinds == null
          ? metricCells
          : Tooltip(
              message: 'Open Finds',
              child: Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(10),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  hoverColor: paper.withValues(alpha: 0.08),
                  highlightColor: paper.withValues(alpha: 0.14),
                  onTap: () {
                    hapticTap();
                    onOpenFinds!();
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: metricCells,
                  ),
                ),
              ),
            );
      final darkMetricsBox = Container(
        decoration: BoxDecoration(
          color: ink,
          borderRadius: BorderRadius.circular(14),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        alignment: Alignment.center,
        child: clickableMetrics,
      );
      if (!hasTopExtras) return darkMetricsBox;

      final extrasBox = PaperSurface(
        borderRadius: 14,
        opacity: 0.65,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (rarestTile != null) rarestTile,
            if (rarestTile != null && weatherTile != null) ...[
              const SizedBox(width: 10),
              Container(width: 1, height: 44, color: rule.withValues(alpha: 0.5)),
              const SizedBox(width: 6),
            ],
            if (weatherTile != null) weatherTile,
          ],
        ),
      );
      if (stackTop) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            extrasBox,
            const SizedBox(height: 10),
            darkMetricsBox,
          ],
        );
      }
      return IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            extrasBox,
            const SizedBox(width: 10),
            Expanded(child: darkMetricsBox),
          ],
        ),
      );
    });
  }
}

class _SpeciesPill extends StatelessWidget {
  const _SpeciesPill({
    required this.label,
    required this.icon,
    required this.iconColor,
    this.onTap,
  });

  final String label;
  final IconData icon;
  final Color iconColor;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: paperDeep.withValues(alpha: 0.52),
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap == null
            ? null
            : () {
                hapticTap();
                onTap!();
              },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: iconColor),
              const SizedBox(width: 5),
              Text(
                label,
                style: const TextStyle(fontFamily: serif, fontSize: 13.5, color: ink),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TopSpeciesRow extends StatelessWidget {
  const _TopSpeciesRow({
    required this.species,
    this.art,
    this.onTap,
  });

  final SummarySpecies species;
  final PlateArt? art;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final metric = [
      if (species.visits > 0) '${species.visits} ${species.visits == 1 ? 'visit' : 'visits'}',
      if (species.activeMinutes > 0) '${species.activeMinutes} min',
      calls(species.count),
    ].join(' · ');
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap == null
          ? null
          : () {
              hapticTap();
              onTap!();
            },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 4),
        child: Row(
          children: [
            SizedBox(
              width: 38,
              height: 38,
              child: art == null
                  ? Icon(Symbols.flutter_dash, size: 22, color: sepia.withValues(alpha: 0.7))
                  : PlateImage(art: art!, width: 38),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    species.common,
                    style: const TextStyle(fontFamily: serif, fontSize: 16, color: ink),
                  ),
                  Text(
                    species.sci,
                    style: const TextStyle(
                      fontFamily: serif,
                      fontStyle: FontStyle.italic,
                      fontSize: 13,
                      color: ink,
                    ),
                  ),
                ],
              ),
            ),
            Text(
              metric,
              style: const TextStyle(fontFamily: serif, fontSize: 14.5, color: ink),
            ),
          ],
        ),
      ),
    );
  }
}

class _ActivitySparkbar extends StatelessWidget {
  const _ActivitySparkbar({required this.bins});

  final List<int> bins;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 44,
      width: double.infinity,
      child: CustomPaint(painter: _SparkbarPainter(bins)),
    );
  }
}

class _SparkbarPainter extends CustomPainter {
  const _SparkbarPainter(this.bins);

  final List<int> bins;

  @override
  void paint(Canvas canvas, Size size) {
    if (bins.isEmpty) return;
    final peak = bins.fold<int>(0, math.max);
    if (peak <= 0) return;

    canvas.drawLine(
      Offset(0, size.height - 0.5),
      Offset(size.width, size.height - 0.5),
      Paint()
        ..color = ink
        ..strokeWidth = 1,
    );

    final slotW = size.width / bins.length;
    final barW = math.max(3.0, slotW * 0.72);
    final gap = (slotW - barW) / 2;
    final stripePaint = Paint()
      ..color = ink
      ..strokeWidth = 1;

    for (var i = 0; i < bins.length; i++) {
      final v = bins[i];
      if (v <= 0) continue;
      final h = math.max(3.0, (v / peak) * (size.height - 4));
      final rect = Rect.fromLTWH(i * slotW + gap, size.height - 1 - h, barW, h);
      canvas.save();
      canvas.clipRect(rect);
      for (var x = rect.left - rect.height; x < rect.right; x += 3 * math.sqrt2) {
        canvas.drawLine(Offset(x, rect.bottom), Offset(x + rect.height, rect.top), stripePaint);
      }
      canvas.restore();
      canvas.drawLine(rect.topLeft, rect.topRight, stripePaint);
    }
  }

  @override
  bool shouldRepaint(_SparkbarPainter old) => old.bins != bins;
}

enum _ExportFormat {
  dwc('Darwin Core', 'NBN Atlas / GBIF (MachineObservation)'),
  bto('Species Checklist', 'Effort-normalised intermediate CSV for BirdTrack / eBird (with BoCC5)'),
  irecord('iRecord', 'Verification status & precision CSV'),
  gcse('GCSE Hourly', '24-hour richness, active minutes & weather');

  const _ExportFormat(this.label, this.description);
  final String label;
  final String description;
}

/// Vintage paper export sheet for Darwin Core, BTO/eBird, iRecord, and GCSE CSVs
/// with automatic Schedule 1 & bat coordinate blurring.
class EcologicalExportDialog extends StatefulWidget {
  const EcologicalExportDialog({
    super.key,
    required this.records,
    required this.locationName,
    required this.dateLabel,
    required this.start,
    this.duration,
    this.distanceKm,
    this.lat,
    this.lon,
    required this.species,
    required this.hourlySpecies,
    required this.hourlyActiveMinutes,
    required this.hourlyCalls,
    this.weather,
    this.verifierName = '',
  });

  final List<EcologicalRecord> records;
  final String locationName;
  final String dateLabel;
  final DateTime start;
  final Duration? duration;
  final double? distanceKm;
  final double? lat;
  final double? lon;
  final List<ChecklistSpecies> species;
  final List<int>? hourlySpecies;
  final List<int>? hourlyActiveMinutes;
  final List<int>? hourlyCalls;
  final Map<String, dynamic>? weather;
  final String verifierName;

  static Future<void> show(
    BuildContext context, {
    required List<EcologicalRecord> records,
    required String locationName,
    required String dateLabel,
    required DateTime start,
    Duration? duration,
    double? distanceKm,
    double? lat,
    double? lon,
    required List<ChecklistSpecies> species,
    List<int>? hourlySpecies,
    List<int>? hourlyActiveMinutes,
    List<int>? hourlyCalls,
    Map<String, dynamic>? weather,
    String verifierName = '',
  }) {
    return showDialog<void>(
      context: context,
      barrierColor: const Color(0x8C2A241C),
      builder: (_) => EcologicalExportDialog(
        records: records,
        locationName: locationName,
        dateLabel: dateLabel,
        start: start,
        duration: duration,
        distanceKm: distanceKm,
        lat: lat,
        lon: lon,
        species: species,
        hourlySpecies: hourlySpecies,
        hourlyActiveMinutes: hourlyActiveMinutes,
        hourlyCalls: hourlyCalls,
        weather: weather,
        verifierName: verifierName,
      ),
    );
  }

  @override
  State<EcologicalExportDialog> createState() => _EcologicalExportDialogState();
}

enum _ExportFileType {
  csv('CSV', 'csv'),
  json('JSON', 'json');

  const _ExportFileType(this.label, this.ext);
  final String label;
  final String ext;
}

class _EcologicalExportDialogState extends State<EcologicalExportDialog> {
  _ExportFormat _format = _ExportFormat.dwc;
  _ExportFileType _fileType = _ExportFileType.csv;
  CoordinatePrivacy _privacy = CoordinatePrivacy.publicBlurred2km;

  bool get _hasOccurrences => widget.records.isNotEmpty;
  bool get _hasChecklist => widget.species.isNotEmpty;
  bool get _hasHourly =>
      widget.hourlySpecies != null ||
      widget.hourlyActiveMinutes != null ||
      widget.hourlyCalls != null;

  bool _isAvailable(_ExportFormat fmt) => switch (fmt) {
        _ExportFormat.dwc || _ExportFormat.irecord => _hasOccurrences,
        _ExportFormat.bto => _hasChecklist,
        _ExportFormat.gcse => _hasHourly,
      };

  String _unavailableReason(_ExportFormat fmt) => switch (fmt) {
        _ExportFormat.dwc ||
        _ExportFormat.irecord =>
          'Individual call records are unavailable for multi-day summaries — use Species Checklist or open a single day.',
        _ExportFormat.bto => 'No species recorded in this period.',
        _ExportFormat.gcse => 'Hourly breakdown is unavailable for this period.',
      };

  @override
  void initState() {
    super.initState();
    for (final fmt in _ExportFormat.values) {
      if (_isAvailable(fmt)) {
        _format = fmt;
        break;
      }
    }
  }

  String _buildPayload() => switch ((_format, _fileType)) {
        (_ExportFormat.dwc, _ExportFileType.csv) => exportDarwinCoreCsv(
            widget.records,
            privacy: _privacy,
            defaultObserver: widget.verifierName,
          ),
        (_ExportFormat.dwc, _ExportFileType.json) => exportDarwinCoreJson(
            widget.records,
            privacy: _privacy,
            defaultObserver: widget.verifierName,
          ),
        (_ExportFormat.bto, _ExportFileType.csv) => exportBirdTrackChecklistCsv(
            locationName: widget.locationName,
            start: widget.start,
            duration: widget.duration,
            distanceKm: widget.distanceKm,
            lat: widget.lat,
            lon: widget.lon,
            species: widget.species,
            privacy: _privacy,
            observer: widget.verifierName,
          ),
        (_ExportFormat.bto, _ExportFileType.json) => exportBirdTrackChecklistJson(
            locationName: widget.locationName,
            start: widget.start,
            duration: widget.duration,
            distanceKm: widget.distanceKm,
            lat: widget.lat,
            lon: widget.lon,
            species: widget.species,
            privacy: _privacy,
            observer: widget.verifierName,
          ),
        (_ExportFormat.irecord, _ExportFileType.csv) => exportIRecordCsv(
            widget.records,
            privacy: _privacy,
            recorder: widget.verifierName,
          ),
        (_ExportFormat.irecord, _ExportFileType.json) => exportIRecordJson(
            widget.records,
            privacy: _privacy,
            recorder: widget.verifierName,
          ),
        (_ExportFormat.gcse, _ExportFileType.csv) => exportGcseFieldworkCsv(
            dateLabel: widget.dateLabel,
            hourlySpecies: widget.hourlySpecies,
            hourlyActiveMinutes: widget.hourlyActiveMinutes,
            hourlyCalls: widget.hourlyCalls,
            weather: widget.weather,
          ),
        (_ExportFormat.gcse, _ExportFileType.json) => exportGcseFieldworkJson(
            dateLabel: widget.dateLabel,
            hourlySpecies: widget.hourlySpecies,
            hourlyActiveMinutes: widget.hourlyActiveMinutes,
            hourlyCalls: widget.hourlyCalls,
            weather: widget.weather,
          ),
      };

  String _exportBaseName() {
    final dateSlug =
        '${widget.start.year}-${widget.start.month.toString().padLeft(2, '0')}-${widget.start.day.toString().padLeft(2, '0')}';
    return 'birdsongs_${_format.name}_$dateSlug';
  }

  File _uniqueExportFile(Directory dir, String baseName, String ext) {
    var candidate = File('${dir.path}/$baseName.$ext');
    var n = 2;
    while (candidate.existsSync()) {
      candidate = File('${dir.path}/${baseName}_$n.$ext');
      n++;
    }
    return candidate;
  }

  Future<void> _downloadExport(BuildContext context) async {
    final payload = _buildPayload();
    final baseName = _exportBaseName();
    Future<String?> tryWrite(Directory? dir) async {
      if (dir == null) return null;
      await dir.create(recursive: true);
      final target = _uniqueExportFile(dir, baseName, _fileType.ext);
      await target.writeAsString(payload);
      return target.uri.pathSegments.last;
    }

    try {
      String? savedName;
      String? savedIn;
      try {
        savedName = await tryWrite(await getDownloadsDirectory());
        if (savedName != null) savedIn = 'Downloads';
      } catch (_) {}
      if (savedIn == null) {
        savedName = await tryWrite(await getApplicationDocumentsDirectory());
        if (savedName != null) savedIn = 'Documents';
      }
      if (!context.mounted) return;
      showPlateNoteOverlay(
        context,
        savedIn != null && savedName != null
            ? 'Saved $savedName to $savedIn'
            : 'Could not save ${_fileType.label}.',
      );
    } catch (e) {
      if (!context.mounted) return;
      showPlateNoteOverlay(context, 'Could not save ${_fileType.label}: $e');
    }
  }

  Future<void> _shareExport(BuildContext context) async {
    final payload = _buildPayload();
    var shared = false;
    if (PlateShare.supported) {
      try {
        final box = context.findRenderObject() as RenderBox?;
        final from = box == null ? null : box.localToGlobal(Offset.zero) & box.size;
        final tmpFile = File('${Directory.systemTemp.path}/${_exportBaseName()}.${_fileType.ext}');
        await tmpFile.writeAsString(payload);
        shared = await PlateShare.shareFile(tmpFile.path, from: from);
      } catch (_) {}
    }
    if (!shared && context.mounted) {
      await _downloadExport(context);
    }
  }

  Widget _chip(String label, bool selected, VoidCallback onTap) {
    return Material(
      color: selected ? ink : paperDeep.withValues(alpha: 0.6),
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () {
          hapticTap();
          onTap();
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: Text(
            label,
            style: TextStyle(
              fontFamily: caps,
              fontSize: 12,
              letterSpacing: 0.35,
              color: selected ? paper : ink,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final canExport = _isAvailable(_format);
    final showPrivacy = _format != _ExportFormat.gcse;
    return AlertDialog(
      backgroundColor: paper,
      title: Row(
        children: [
          const Expanded(
            child: Text(
              'Export ecological records',
              style: TextStyle(fontFamily: serif, color: ink),
            ),
          ),
          IconButton(
            tooltip: 'Close',
            icon: const Icon(Symbols.close, size: 20, color: ink),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const _SectionTitle('Format'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final fmt in _ExportFormat.values)
                    _chip(fmt.label, _format == fmt, () => setState(() => _format = fmt)),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                canExport ? _format.description : _unavailableReason(_format),
                style: TextStyle(
                  fontFamily: serif,
                  fontStyle: FontStyle.italic,
                  fontSize: 13,
                  color: canExport ? sepia : heartRed,
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final ft in _ExportFileType.values)
                    _chip(ft.label, _fileType == ft, () => setState(() => _fileType = ft)),
                ],
              ),
              if (showPrivacy) ...[
                const Divider(height: 22, color: rule),
                const _SectionTitle('Sensitive species locations'),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final p in CoordinatePrivacy.values)
                      _chip(p.label, _privacy == p, () => setState(() => _privacy = p)),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  _privacy.summary,
                  style: TextStyle(
                    fontFamily: serif,
                    fontStyle: FontStyle.italic,
                    fontSize: 13,
                    color: _privacy == CoordinatePrivacy.confidentialFull ? ink : sepia,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        IconButton(
          tooltip: 'Download ${_fileType.label}',
          icon: Icon(Symbols.download, size: 20, color: canExport ? ink : ink.withValues(alpha: 0.35)),
          onPressed: canExport ? () => _downloadExport(context) : null,
        ),
        IconButton(
          tooltip: 'Share ${_fileType.label}',
          icon: Icon(Symbols.ios_share, size: 20, color: canExport ? ink : ink.withValues(alpha: 0.35)),
          onPressed: canExport ? () => _shareExport(context) : null,
        ),
      ],
    );
  }
}
