import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../settings.dart' show Station;
import '../store/detection_store.dart';
import 'station_feed.dart';
import 'station_filter.dart';

/// What the calendar knows of one of a station's days.
class StationDay {
  const StationDay({required this.species, required this.calls, this.saved = false, this.complete = false});

  final int species;
  final int calls;

  /// Every call is kept in the day's folder.
  final bool saved;

  /// The day was over when it was asked for, so it won't change.
  final bool complete;

  Map<String, dynamic> toJson() => {
        'species': species,
        'calls': calls,
        if (saved) 'saved': true,
        if (complete) 'complete': true,
      };

  static StationDay fromJson(Map<String, dynamic> j) => StationDay(
        species: (j['species'] as num?)?.toInt() ?? 0,
        calls: (j['calls'] as num?)?.toInt() ?? 0,
        saved: j['saved'] == true,
        complete: j['complete'] == true,
      );
}

/// A remote station's days kept on the device, each as a session folder
/// like Listen's own (session.json and detections.jsonl, the same names and
/// fields), so they can be worked with later as the app's sessions are:
///
///     stations/<station>/station.json      the station, as saved
///     stations/<station>/days.json         each day's species and calls
///     stations/<station>/2026-11-21/       one day: session.json,
///                                          detections.jsonl
///
/// Recordings stay on the station: each call keeps a link to its own.
/// A day shown is kept first (today again as it fills, at most every ten
/// minutes); then, while the station is on show and when allowed (a phone
/// asks first), the back days are filled in one at a time, newest first,
/// back to when its records begin.
class StationArchive extends ChangeNotifier {
  StationArchive(Directory root, this.feed, {bool Function()? keepPast})
      : dir = Directory('${root.path}/stations/${safeName(feed.station.id)}'),
        keepPast = keepPast ?? (() => true) {
    _ready = _open();
  }

  final StationFeed feed;
  final Directory dir;

  /// Whether the back days may be filled in (Settings.keepPastOf): a phone
  /// asks first. The days shown are kept either way.
  final bool Function() keepPast;

  /// What is known of each day, by its date ("2026-11-21").
  final Map<String, StationDay> days = {};

  late final Future<void> _ready;
  bool _closed = false;
  bool _working = false;
  final List<DateTime> _wanted = [];
  final Map<String, DateTime> _keptAt = {};
  int _failures = 0;

  /// After a run of failures, no more asking until then.
  DateTime? _restUntil;

  /// The station can't list one day's calls (an older BirdNET-Go): only the
  /// calendar's counts are kept.
  bool unsupported = false;

  /// A station's id as a folder name.
  static String safeName(String id) => id.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');

  StationDay? dayOf(DateTime d) => days[ymd(d)];

  /// The species heard on [d], counted from the day's kept calls, or null
  /// when that day hasn't been kept. The plate uses this rather than the
  /// station's summary, which can leave species out.
  Future<List<StationSpecies>?> speciesOn(DateTime d) async {
    await _ready;
    final f = File('${dir.path}/${ymd(d)}/detections.jsonl');
    if (!await f.exists()) return null;
    return speciesFromCalls(await f.readAsString());
  }

  /// The kept calls on [d], oldest first, or null when that day hasn't been
  /// kept yet (or is incomplete and has no saved calls).
  Future<List<StationCall>?> callsOn(DateTime d, {bool requireComplete = false}) async {
    await _ready;
    final info = days[ymd(d)];
    if (info == null || !info.saved || (requireComplete && !info.complete)) return null;
    final f = File('${dir.path}/${ymd(d)}/detections.jsonl');
    if (!await f.exists()) return null;
    return callsFromJsonl(await f.readAsString());
  }

  /// All kept calls across `[from .. to]` (inclusive) when every day in the
  /// range is saved on disk (past days must also be complete). Returns null if
  /// any day is missing so callers can fall back to the remote summary API.
  Future<List<StationCall>?> callsInRange(DateTime from, DateTime to) async {
    await _ready;
    final today = _day(DateTime.now());
    final out = <StationCall>[];
    for (var d = _day(from); !d.isAfter(_day(to)); d = DateTime(d.year, d.month, d.day + 1)) {
      final info = days[ymd(d)];
      if (info == null || !info.saved || (d.isBefore(today) && !info.complete)) {
        return null;
      }
      if (info.calls == 0) continue;
      final f = File('${dir.path}/${ymd(d)}/detections.jsonl');
      if (!await f.exists()) return null;
      out.addAll(callsFromJsonl(await f.readAsString()));
    }
    out.sort((a, b) => a.at.compareTo(b.at));
    return out;
  }

  /// Saved calls across `[from .. to]` (inclusive) for all complete/saved days
  /// currently on disk, even if older days are still backfilling.
  Future<({List<StationCall> calls, int savedDays, int totalDays, bool complete})> callsInRangePartial(
      DateTime from, DateTime to) async {
    await _ready;
    final today = _day(DateTime.now());
    final out = <StationCall>[];
    var savedDays = 0;
    var totalDays = 0;
    for (var d = _day(from); !d.isAfter(_day(to)); d = DateTime(d.year, d.month, d.day + 1)) {
      totalDays++;
      final info = days[ymd(d)];
      if (info == null || !info.saved || (d.isBefore(today) && !info.complete)) {
        continue;
      }
      if (info.calls == 0) {
        savedDays++;
        continue;
      }
      final f = File('${dir.path}/${ymd(d)}/detections.jsonl');
      if (!await f.exists()) continue;
      savedDays++;
      out.addAll(callsFromJsonl(await f.readAsString()));
    }
    out.sort((a, b) => a.at.compareTo(b.at));
    return (
      calls: out,
      savedDays: savedDays,
      totalDays: totalDays,
      complete: totalDays > 0 && savedDays == totalDays,
    );
  }

  /// Every complete day's kept calls stored on disk (strictly before [before]
  /// when given, so callers can combine with live calls fetched for today).
  Future<({List<StationCall> calls, int savedDays})> allSavedCalls({DateTime? before}) async {
    await _ready;
    final cutoff = before == null ? null : _day(before);
    final entries = days.entries.toList()..sort((a, b) => a.key.compareTo(b.key));
    final out = <StationCall>[];
    var savedDays = 0;
    for (final e in entries) {
      final info = e.value;
      if (!info.saved || !info.complete) continue;
      final parsed = DateTime.tryParse(e.key);
      if (cutoff != null && parsed != null && !_day(parsed).isBefore(cutoff)) continue;
      if (info.calls == 0) {
        savedDays++;
        continue;
      }
      final f = File('${dir.path}/${e.key}/detections.jsonl');
      if (!await f.exists()) continue;
      savedDays++;
      out.addAll(callsFromJsonl(await f.readAsString()));
    }
    out.sort((a, b) => a.at.compareTo(b.at));
    return (calls: out, savedDays: savedDays);
  }

  Future<void> _open() async {
    try {
      await dir.create(recursive: true);
      final f = File('${dir.path}/days.json');
      if (await f.exists()) {
        final j = jsonDecode(await f.readAsString());
        if (j is Map) {
          for (final e in j.entries) {
            if (e.value is Map) days['${e.key}'] = StationDay.fromJson(Map<String, dynamic>.from(e.value as Map));
          }
        }
      }
      await _write(File('${dir.path}/station.json'), const JsonEncoder.withIndent('  ').convert({
        ...feed.station.toJson(),
        'kind': feed.station.kind,
      }));
    } catch (e) {
      debugPrint('station archive: $e');
    }
    if (!_closed) notifyListeners();
  }

  void close() {
    _closed = true;
    dispose();
  }

  /// Write by way of a spare file, so a file is never left half written.
  static Future<void> _write(File f, String text) async {
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(text, flush: true);
    await tmp.rename(f.path);
  }

  /// A line in fill-log.txt, newest last, with when it was written.
  Future<void> _log(String line) async {
    try {
      await File('${dir.path}/fill-log.txt')
          .writeAsString('${DateTime.now().toIso8601String().substring(0, 19)}  $line\n', mode: FileMode.append);
    } catch (_) {}
  }

  Future<void> _saveIndex() => _write(File('${dir.path}/days.json'),
      jsonEncode({for (final e in (days.entries.toList()..sort((a, b) => a.key.compareTo(b.key)))) e.key: e.value}));

  /// The calendar's month: how many species and calls each day not yet
  /// known, from the station's daily lists.
  Future<void> markMonth(DateTime month) async {
    await _ready;
    final today = _day(DateTime.now());
    final from = DateTime(month.year, month.month, 1);
    var to = DateTime(month.year, month.month + 1, 0);
    if (to.isAfter(today)) to = today;
    if (from.isAfter(to)) return;
    final missing = [
      for (var d = from; !d.isAfter(to); d = DateTime(d.year, d.month, d.day + 1))
        if (days[ymd(d)] == null || (d == today && !(days[ymd(d)]!.saved))) d
    ];
    if (missing.isEmpty) return;
    try {
      final sums = await feed.daySums(missing.first, missing.last);
      if (_closed) return;
      for (final e in sums.entries) {
        final had = days[e.key];
        if (had != null && had.saved) continue;
        days[e.key] = StationDay(species: e.value.$1, calls: e.value.$2, complete: e.key != ymd(today));
      }
      await _saveIndex();
      await _log('${ymd(from).substring(0, 7)} counted for the calendar: ${sums.length} days');
      if (!_closed) notifyListeners();
    } catch (e) {
      debugPrint('station archive, month: $e');
      await _log('${ymd(from).substring(0, 7)} could not be counted: $e');
    }
  }

  /// Keep [d] soon, ahead of the back days.
  void want(DateTime d) {
    final day = _day(d);
    final at = _keptAt[ymd(day)];
    if (at != null && DateTime.now().difference(at) < const Duration(minutes: 10)) return;
    if (!_wanted.contains(day)) _wanted.add(day);
    fill();
  }

  /// Keep the days wanted, then the back days, one at a time.
  Future<void> fill() async {
    if (_working || _closed || unsupported) return;
    final rest = _restUntil;
    if (rest != null && DateTime.now().isBefore(rest)) return;
    _working = true;
    var kept = 0;
    final clock = Stopwatch()..start();
    try {
      await _ready;
      while (!_closed) {
        final back = keepPast();
        final d = _wanted.isNotEmpty ? _wanted.removeAt(0) : (back ? _nextBackDay() : null);
        if (d == null) {
          if (kept > 0) {
            await _log(back
                ? 'all past days kept (${days.values.where((k) => k.saved).length} days)'
                : 'past days not kept here: switched off, or not yet answered on this phone');
          }
          break;
        }
        if (kept == 0 && _wanted.isEmpty && back) await _log('filling in past days, from ${ymd(d)} back');
        kept++;
        if (kept % 25 == 0) {
          await _log('$kept days in ${(clock.elapsedMilliseconds / 1000).toStringAsFixed(0)}s');
        }
        try {
          await _keep(d);
          _failures = 0;
        } catch (e) {
          debugPrint('station archive, ${ymd(d)}: $e');
          await _log('${ymd(d)}  failed: $e');
          if ('$e'.contains("can't list")) {
            unsupported = true;
            await _log("stopped: this station can't list one day's calls; only the calendar's counts are kept");
            break;
          }
          // try again in a while; after a run of failures, rest ten minutes
          if (++_failures >= 3) {
            _failures = 0;
            _restUntil = DateTime.now().add(const Duration(minutes: 10));
            await _log('three failures in a row: resting ten minutes');
            break;
          }
          await Future<void>.delayed(const Duration(seconds: 20));
        }
        // a pause between days, to go easy on the station
        await Future<void>.delayed(Duration(milliseconds: feed.station.isBirdWeather ? 3000 : 1200));
      }
    } finally {
      _working = false;
    }
  }

  /// The newest past day not yet kept, back to when the station's records
  /// begin (as far as it has said); days known to be empty are kept without
  /// asking.
  DateTime? _nextBackDay() {
    final today = _day(DateTime.now());
    final since = feed.since == null ? today.subtract(const Duration(days: 365)) : _day(feed.since!);
    for (var d = DateTime(today.year, today.month, today.day - 1);
        !d.isBefore(since);
        d = DateTime(d.year, d.month, d.day - 1)) {
      final k = days[ymd(d)];
      if (k == null || !k.saved || !k.complete) return d;
    }
    return null;
  }

  /// Ask for [d]'s every call and keep them as a session folder.
  Future<void> _keep(DateTime d) async {
    final today = _day(DateTime.now());
    final key = ymd(d);
    final known = days[key];
    if (known != null && known.saved && known.complete) return;
    final complete = d.isBefore(today);
    // a day known to be empty: nothing to ask for
    if (known != null && known.complete && known.calls == 0) {
      days[key] = const StationDay(species: 0, calls: 0, saved: true, complete: true);
      await _saveIndex();
      return;
    }
    final clock = Stopwatch()..start();
    final calls = await feed.callsOn(d);
    final asked = clock.elapsedMilliseconds;
    if (_closed) return;
    final weather = await feed.weatherOn(d);
    final folder = Directory('${dir.path}/$key');
    await folder.create(recursive: true);
    final old = File('${folder.path}/session.json');
    String? uuid;
    if (await old.exists()) {
      try {
        uuid = (jsonDecode(await old.readAsString()) as Map)['uuid'] as String?;
      } catch (_) {}
    }
    final session = stationSessionJson(feed.station, feed.place, d, calls, uuid: uuid ?? newUuid(), complete: complete, weather: weather);
    await _write(File('${folder.path}/detections.jsonl'),
        calls.map((c) => jsonEncode(stationCallJson(feed.station, c))).join('\n') + (calls.isEmpty ? '' : '\n'));
    await _write(old, const JsonEncoder.withIndent('  ').convert(session));
    days[key] = StationDay(
        species: {for (final c in calls) c.sci}.length, calls: calls.length, saved: true, complete: complete);
    _keptAt[key] = DateTime.now();
    await _saveIndex();
    // how long each day takes, to judge filling in a station's history
    await _log('$key  ${calls.length} calls  asked ${asked}ms  '
        'weather ${clock.elapsedMilliseconds - asked}ms  total ${clock.elapsedMilliseconds}ms'
        '${complete ? '' : '  (today, so far)'}');
    if (!_closed) notifyListeners();
  }
}

DateTime _day(DateTime t) => DateTime(t.year, t.month, t.day);
String _utc(DateTime t) => t.toUtc().toIso8601String();

/// A station's day as a session.json: Listen's fields (session.toJson in
/// detection_store.dart), with the station it came from and the day.
Map<String, dynamic> stationSessionJson(Station st, (double, double)? p, DateTime d, List<StationCall> calls,
    {required String uuid, required bool complete, Map<String, dynamic>? weather}) {
  final start = calls.isEmpty ? d : calls.first.at;
  final end = calls.isEmpty ? d.add(const Duration(days: 1)) : calls.last.at;
  return {
    'schemaVersion': sessionSchemaVersion,
    'app': {'name': 'Birdsong', 'platform': Platform.operatingSystem},
    'id': d.year * 10000 + d.month * 100 + d.day,
    'uuid': uuid,
    'startTime': _utc(start),
    'endTime': _utc(end),
    'utcOffsetMinutes': d.timeZoneOffset.inMinutes,
    if (p != null) 'latitude': p.$1,
    if (p != null) 'longitude': p.$2,
    if (p != null) 'locationSource': 'station',
    'station': {
      'id': st.id,
      'name': st.name,
      'kind': st.kind,
      if (st.isBirdWeather) 'birdweather': st.birdweather else 'birdnetUrl': st.birdnetUrl,
    },
    'day': ymd(d),
    'complete': complete,
    if (weather != null) 'weather': weather,
    'summary': {
      'detections': calls.length,
      'species': {for (final c in calls) c.sci}.length,
    },
  };
}

/// One call as a line of detections.jsonl: Listen's fields (Detection.toJson),
/// with the station's own number and links to its recording.
Map<String, dynamic> stationCallJson(Station st, StationCall c) => {
      ...Detection(
        id: c.id,
        model: st.isBirdWeather ? 'BirdWeather' : 'BirdNET-Go',
        sci: c.sci,
        common: c.common,
        confidence: c.confidence,
        at: c.at,
        reviewStatus: switch (c.verified) {
          'correct' => 'correct',
          'false_positive' => 'wrong',
          _ => 'unreviewed',
        },
      ).toJson(),
      'stationDetectionId': c.id,
      if (c.daysKnown > 0) 'daysSinceFirstSeen': c.daysKnown,
      if (c.audioUrl != null) 'audioUrl': c.audioUrl,
      if (c.spectrogramUrl != null) 'spectrogramUrl': c.spectrogramUrl,
      if (c.clip != null) 'clipStart': c.clip!.$1,
      if (c.clip != null) 'clipEnd': c.clip!.$2,
      if (c.sourceId != null && c.sourceId!.isNotEmpty) 'sourceId': c.sourceId,
      if (c.sourceName != null && c.sourceName!.isNotEmpty) 'sourceName': c.sourceName,
      if (c.modelType != null && c.modelType!.isNotEmpty) 'modelType': c.modelType,
      if (c.speciesClass != null && c.speciesClass!.isNotEmpty) 'speciesClass': c.speciesClass,
      if (c.bwSpeciesId != null && c.bwSpeciesId!.isNotEmpty) 'bwSpeciesId': c.bwSpeciesId,
    };

/// Parses every valid [StationCall] from a day's detections.jsonl, oldest first.
List<StationCall> callsFromJsonl(String jsonl) {
  final calls = <StationCall>[];
  for (final line in jsonl.split('\n')) {
    if (line.trim().isEmpty) continue;
    try {
      final j = jsonDecode(line);
      if (j is Map) {
        final c = stationCallFromJson(j);
        if (c != null) calls.add(c);
      }
    } catch (_) {}
  }
  calls.sort((a, b) => a.at.compareTo(b.at));
  return calls;
}

/// A day's species from its raw detections, one line of detections.jsonl
/// each, most heard first. The plate shows this for a station day:
/// BirdNET-Go's own daily summary drops bat species the raw list has, so
/// the calls are counted here instead. A line that won't parse is skipped.
List<StationSpecies> speciesFromCalls(String jsonl) => speciesOfCalls(callsFromJsonl(jsonl));

/// A kept call read back from its detections.jsonl line; null when the line
/// has no species or no time.
StationCall? stationCallFromJson(Map<dynamic, dynamic> j) {
  final sci = '${j['scientificName'] ?? ''}';
  final at = DateTime.tryParse('${j['timestamp'] ?? ''}');
  if (sci.isEmpty || at == null) return null;
  final cs = (j['clipStart'] as num?)?.toDouble();
  final ce = (j['clipEnd'] as num?)?.toDouble();
  return StationCall(
    id: (j['id'] as num?)?.toInt() ?? 0,
    at: at,
    sci: sci,
    common: '${j['commonName'] ?? sci}',
    confidence: (j['confidence'] as num?)?.toDouble() ?? 0,
    verified: switch (j['verified'] ?? j['reviewStatus']) {
      'correct' => 'correct',
      'false_positive' || 'wrong' => 'false_positive',
      _ => null,
    },
    audioUrl: j['audioUrl'] as String?,
    spectrogramUrl: j['spectrogramUrl'] as String?,
    clip: cs != null && ce != null && ce > cs ? (cs, ce) : null,
    daysKnown: ((j['daysSinceFirstSeen'] ?? 0) as num).toInt(),
    sourceId: j['sourceId'] as String?,
    sourceName: j['sourceName'] as String?,
    modelType: j['modelType'] as String?,
    speciesClass: j['speciesClass'] as String?,
    bwSpeciesId: j['bwSpeciesId'] as String?,
  );
}

/// [calls] counted into species, most heard first.
///
/// When [filter] is provided, cross-source and multi-model duplicates are
/// merged and [StationSpecies.displayWeight] is populated according to [filter].
List<StationSpecies> speciesOfCalls(List<StationCall> calls, {StationFilterConfig? filter}) {
  final rawBySci = <String, int>{};
  for (final c in calls) {
    rawBySci[c.sci] = (rawBySci[c.sci] ?? 0) + 1;
  }

  final dedup = filter == null
      ? null
      : deduplicateStationCalls(
          calls,
          crossSource: filter.dedupSources,
          crossSourceWindowSeconds: filter.dedupWindowSeconds,
          multiModelWindowSeconds: filter.multiModelWindowSeconds,
        );
  final effective = dedup?.calls ?? calls;

  final by = <String, ({
    String common,
    int count,
    DateTime? first,
    DateTime? last,
    double max,
    double sum,
    int known,
    List<int> hours,
    List<DateTime> times,
    String? modelType,
    String? speciesClass,
    String? bwSpeciesId,
  })>{};
  for (final c in effective) {
    final had = by[c.sci];
    final hours = had?.hours ?? List.filled(24, 0);
    hours[c.at.hour]++;
    final times = had?.times ?? <DateTime>[];
    times.add(c.at);
    by[c.sci] = (
      common: had?.common ?? c.common,
      count: (had?.count ?? 0) + 1,
      first: had == null || had.first == null || c.at.isBefore(had.first!) ? c.at : had.first,
      last: had == null || had.last == null || c.at.isAfter(had.last!) ? c.at : had.last,
      max: c.confidence > (had?.max ?? 0) ? c.confidence : (had?.max ?? 0),
      sum: (had?.sum ?? 0) + c.confidence,
      known: c.daysKnown > (had?.known ?? 0) ? c.daysKnown : (had?.known ?? 0),
      hours: hours,
      times: times,
      modelType: had?.modelType ?? c.modelType,
      speciesClass: had?.speciesClass ?? c.speciesClass,
      bwSpeciesId: had?.bwSpeciesId ?? c.bwSpeciesId,
    );
  }
  final out = <StationSpecies>[
    for (final e in by.entries)
      () {
        final v = e.value;
        final bat = isBatSpecies(
          e.key,
          common: v.common,
          modelType: v.modelType,
          classification: v.speciesClass,
        );
        final sources = dedup?.sourcesBySci[e.key]?.toList()?..sort();
        return StationSpecies(
          sci: e.key,
          common: v.common,
          count: v.count,
          rawCount: rawBySci[e.key] ?? v.count,
          activeMinutes: activeMinutesOf(v.times),
          visits: countBouts(v.times),
          isBat: bat,
          sources: sources ?? const [],
          first: v.first,
          last: v.last,
          maxConf: v.max,
          avgConf: v.count == 0 ? 0 : v.sum / v.count,
          daysKnown: v.known,
          hourly: v.hours,
          bwId: v.bwSpeciesId,
        );
      }(),
  ];
  if (filter != null) {
    return applyStationWeights(out, filter);
  }
  out.sort((a, b) => b.count.compareTo(a.count));
  return out;
}
