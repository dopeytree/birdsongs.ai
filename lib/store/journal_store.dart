import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../settings.dart';
import 'detection_store.dart';

String _utcIso(DateTime d) => d.toUtc().toIso8601String();

DateTime _parseLocal(String raw) {
  final parsed = DateTime.parse(raw);
  return parsed.isUtc ? parsed.toLocal() : parsed;
}

/// One species in the user's lifetime Species Journal: records when and where
/// it was first heard, the latest sighting, and total calls logged.
class JournalEntry {
  JournalEntry({
    required this.sci,
    required this.common,
    required this.firstSeenAt,
    required this.lastSeenAt,
    this.count = 1,
    this.firstSessionUuid,
    this.lat,
    this.lon,
    this.placeName,
    this.confidence,
    this.updatedAt = 0,
  });

  final String sci;
  String common;
  DateTime firstSeenAt;
  DateTime lastSeenAt;
  int count;
  String? firstSessionUuid;
  double? lat;
  double? lon;
  String? placeName;
  double? confidence;
  int updatedAt;

  Map<String, dynamic> toJson() => {
        'sci': sci,
        'common': common,
        'firstSeenAt': _utcIso(firstSeenAt),
        'lastSeenAt': _utcIso(lastSeenAt),
        'count': count,
        if (firstSessionUuid != null && firstSessionUuid!.isNotEmpty)
          'firstSessionUuid': firstSessionUuid,
        if (lat != null) 'lat': double.parse(lat!.toStringAsFixed(6)),
        if (lon != null) 'lon': double.parse(lon!.toStringAsFixed(6)),
        if (placeName != null && placeName!.trim().isNotEmpty) 'placeName': placeName!.trim(),
        if (confidence != null) 'confidence': double.parse(confidence!.toStringAsFixed(4)),
        'updatedAt': updatedAt,
      };

  static JournalEntry? fromJson(Map<String, dynamic> j) {
    final rawSci = (j['sci'] as String?)?.trim() ?? '';
    if (rawSci.isEmpty) return null;
    final rawCommon = (j['common'] as String?)?.trim() ?? '';
    final firstRaw = j['firstSeenAt'] as String?;
    final lastRaw = j['lastSeenAt'] as String?;
    if (firstRaw == null) return null;
    final firstAt = _parseLocal(firstRaw);
    final lastAt = lastRaw != null ? _parseLocal(lastRaw) : firstAt;
    return JournalEntry(
      sci: rawSci,
      common: rawCommon.isEmpty ? rawSci : rawCommon,
      firstSeenAt: firstAt,
      lastSeenAt: lastAt.isBefore(firstAt) ? firstAt : lastAt,
      count: math.max(1, (j['count'] as num?)?.toInt() ?? 1),
      firstSessionUuid: (j['firstSessionUuid'] as String?)?.trim(),
      lat: (j['lat'] as num?)?.toDouble(),
      lon: (j['lon'] as num?)?.toDouble(),
      placeName: (j['placeName'] as String?)?.trim(),
      confidence: (j['confidence'] as num?)?.toDouble(),
      updatedAt: (j['updatedAt'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Persistent lifetime ledger of every species discovered by the user
/// (`<appData>/journal.json`), synced across devices via iCloud Drive.
class JournalStore extends ChangeNotifier {
  JournalStore._(this._file);

  final File _file;
  final Map<String, JournalEntry> entries = {};
  Future<void> _saving = Future.value();
  bool applyingRemoteSync = false;

  Future<void> get saved => _saving;

  static Future<JournalStore> open(Directory dataDir) async {
    final store = JournalStore._(File('${dataDir.path}/journal.json'));
    await store._load();
    return store;
  }

  Future<void> _load() async {
    try {
      if (!await _file.exists()) return;
      final decoded = jsonDecode(await _file.readAsString());
      if (decoded is! Map) return;
      entries.clear();
      for (final raw in (decoded['entries'] as List? ?? const [])) {
        if (raw is! Map) continue;
        try {
          final entry = JournalEntry.fromJson(Map<String, dynamic>.from(raw));
          if (entry != null) {
            entries[entry.sci] = entry;
          }
        } catch (e) {
          debugPrint('journal entry read: $e');
        }
      }
    } catch (e) {
      debugPrint('journal read: $e');
    }
  }

  JournalEntry? of(String sci) => entries[sci.trim()];

  /// Number of unique lifetime species excluding any currently ignored labels.
  int activeCount(Settings settings) {
    var count = 0;
    for (final e in entries.values) {
      if (!settings.isIgnoredSpecies(e.common, e.sci)) count++;
    }
    return count;
  }

  /// All non-ignored journal entries, newest discovery first.
  List<JournalEntry> activeEntries(Settings settings) {
    final list = [
      for (final e in entries.values)
        if (!settings.isIgnoredSpecies(e.common, e.sci)) e,
    ];
    list.sort((a, b) => b.firstSeenAt.compareTo(a.firstSeenAt));
    return list;
  }

  /// Silent backfill and reconciliation from recorded local detections.
  /// Never triggers new-species notifications.
  void syncFromDetections(DetectionStore store, Settings settings) {
    final grouped = <String, _DetectionSummary>{};
    final sessionsByUuid = <String, Session>{
      for (final s in store.sessions) s.uuid: s,
    };
    for (final d in store.all) {
      final sci = d.sci.trim();
      if (sci.isEmpty || settings.isIgnoredSpecies(d.common, sci)) continue;
      final common = d.common.trim();
      final ses = (d.sessionUuid != null ? sessionsByUuid[d.sessionUuid] : null) ?? store.sessionOf(d);
      final place = ses?.placeName?.trim();
      final existing = grouped[sci];
      if (existing == null) {
        grouped[sci] = _DetectionSummary(
          sci: sci,
          common: common.isEmpty ? sci : common,
          firstSeenAt: d.at,
          lastSeenAt: d.at,
          count: 1,
          firstSessionUuid: d.sessionUuid,
          lat: d.lat ?? ses?.lat,
          lon: d.lon ?? ses?.lon,
          placeName: (place != null && place.isNotEmpty) ? place : null,
          confidence: d.confidence,
        );
      } else {
        existing.count++;
        if ((existing.common == sci || existing.common.isEmpty) && common.isNotEmpty && common != sci) {
          existing.common = common;
        }
        if (d.at.isBefore(existing.firstSeenAt)) {
          existing.firstSeenAt = d.at;
          existing.firstSessionUuid = d.sessionUuid ?? existing.firstSessionUuid;
          existing.lat = d.lat ?? ses?.lat ?? existing.lat;
          existing.lon = d.lon ?? ses?.lon ?? existing.lon;
          if (place != null && place.isNotEmpty) existing.placeName = place;
          existing.confidence = d.confidence;
        } else {
          existing.lat ??= d.lat ?? ses?.lat;
          existing.lon ??= d.lon ?? ses?.lon;
          if ((existing.placeName == null || existing.placeName!.isEmpty) &&
              place != null &&
              place.isNotEmpty) {
            existing.placeName = place;
          }
        }
        if (d.at.isAfter(existing.lastSeenAt)) {
          existing.lastSeenAt = d.at;
        }
      }
    }

    final before = jsonEncode(toSyncJson());
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    var changed = false;

    for (final g in grouped.values) {
      final cur = entries[g.sci];
      if (cur == null) {
        entries[g.sci] = JournalEntry(
          sci: g.sci,
          common: g.common,
          firstSeenAt: g.firstSeenAt,
          lastSeenAt: g.lastSeenAt,
          count: g.count,
          firstSessionUuid: g.firstSessionUuid,
          lat: g.lat,
          lon: g.lon,
          placeName: g.placeName,
          confidence: g.confidence,
          updatedAt: nowMs,
        );
        changed = true;
      } else {
        var entryChanged = false;
        if ((cur.common.isEmpty || cur.common == cur.sci) &&
            g.common.isNotEmpty &&
            g.common != cur.sci) {
          cur.common = g.common;
          entryChanged = true;
        }
        if (g.firstSeenAt.isBefore(cur.firstSeenAt)) {
          cur.firstSeenAt = g.firstSeenAt;
          if (g.firstSessionUuid != null && g.firstSessionUuid!.isNotEmpty) {
            cur.firstSessionUuid = g.firstSessionUuid;
          }
          if (g.lat != null) cur.lat = g.lat;
          if (g.lon != null) cur.lon = g.lon;
          if (g.placeName != null && g.placeName!.isNotEmpty) {
            cur.placeName = g.placeName;
          }
          if (g.confidence != null) cur.confidence = g.confidence;
          entryChanged = true;
        } else {
          if (cur.firstSessionUuid == null && g.firstSessionUuid != null) {
            cur.firstSessionUuid = g.firstSessionUuid;
            entryChanged = true;
          }
          if (cur.lat == null && g.lat != null) {
            cur.lat = g.lat;
            entryChanged = true;
          }
          if (cur.lon == null && g.lon != null) {
            cur.lon = g.lon;
            entryChanged = true;
          }
          if ((cur.placeName == null || cur.placeName!.isEmpty) &&
              g.placeName != null &&
              g.placeName!.isNotEmpty) {
            cur.placeName = g.placeName;
            entryChanged = true;
          }
          if (cur.confidence == null && g.confidence != null) {
            cur.confidence = g.confidence;
            entryChanged = true;
          }
        }
        if (g.lastSeenAt.isAfter(cur.lastSeenAt)) {
          cur.lastSeenAt = g.lastSeenAt;
          entryChanged = true;
        }
        if (g.count > cur.count) {
          cur.count = g.count;
          entryChanged = true;
        }
        if (entryChanged) {
          cur.updatedAt = math.max(cur.updatedAt, nowMs);
          changed = true;
        }
      }
    }

    if (!changed || jsonEncode(toSyncJson()) == before) return;
    _persist();
    notifyListeners();
  }

  /// Records a live detection during listening. Returns the newly created
  /// [JournalEntry] if this is the first time the species has ever been
  /// recorded, or `null` if the species was already in the journal (or ignored).
  JournalEntry? recordLiveDetection(
    Detection d, {
    required Settings settings,
    String? placeName,
  }) {
    final sci = d.sci.trim();
    if (sci.isEmpty || settings.isIgnoredSpecies(d.common, sci)) return null;

    final common = d.common.trim().isEmpty ? sci : d.common.trim();
    final place = placeName?.trim();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final existing = entries[sci];

    if (existing == null) {
      final created = JournalEntry(
        sci: sci,
        common: common,
        firstSeenAt: d.at,
        lastSeenAt: d.at,
        count: 1,
        firstSessionUuid: d.sessionUuid,
        lat: d.lat,
        lon: d.lon,
        placeName: (place != null && place.isNotEmpty) ? place : null,
        confidence: d.confidence,
        updatedAt: nowMs,
      );
      entries[sci] = created;
      _persist();
      notifyListeners();
      return created;
    }

    if ((existing.common.isEmpty || existing.common == existing.sci) &&
        common.isNotEmpty &&
        common != existing.sci) {
      existing.common = common;
    }
    if (d.at.isBefore(existing.firstSeenAt)) {
      existing.firstSeenAt = d.at;
    }
    if (d.at.isAfter(existing.lastSeenAt)) {
      existing.lastSeenAt = d.at;
    }
    existing.count += 1;
    existing.firstSessionUuid ??= d.sessionUuid;
    existing.lat ??= d.lat;
    existing.lon ??= d.lon;
    if ((existing.placeName == null || existing.placeName!.isEmpty) &&
        place != null &&
        place.isNotEmpty) {
      existing.placeName = place;
    }
    existing.confidence ??= d.confidence;
    existing.updatedAt = math.max(existing.updatedAt, nowMs);
    _persist();
    notifyListeners();
    return null;
  }

  Map<String, dynamic> toSyncJson() {
    final sorted = entries.values.toList()..sort((a, b) => a.sci.compareTo(b.sci));
    return {
      'version': 1,
      'entries': [for (final e in sorted) e.toJson()],
    };
  }

  /// Bidirectionally merges [remote] journal entries, preserving earliest
  /// discovery dates, highest call counts, and non-null metadata.
  /// Returns `true` if local entries changed.
  bool mergeFromSyncJson(Map<String, dynamic> remote) {
    final before = jsonEncode(toSyncJson());
    for (final raw in (remote['entries'] as List? ?? const [])) {
      if (raw is! Map) continue;
      final r = JournalEntry.fromJson(Map<String, dynamic>.from(raw));
      if (r == null) continue;
      final l = entries[r.sci];
      if (l == null) {
        entries[r.sci] = r;
      } else {
        if ((l.common.isEmpty || l.common == l.sci) && r.common.isNotEmpty && r.common != l.sci) {
          l.common = r.common;
        }
        if (r.firstSeenAt.isBefore(l.firstSeenAt)) {
          l.firstSeenAt = r.firstSeenAt;
          if (r.firstSessionUuid != null && r.firstSessionUuid!.isNotEmpty) {
            l.firstSessionUuid = r.firstSessionUuid;
          }
          if (r.lat != null) l.lat = r.lat;
          if (r.lon != null) l.lon = r.lon;
          if (r.placeName != null && r.placeName!.isNotEmpty) {
            l.placeName = r.placeName;
          }
          if (r.confidence != null) l.confidence = r.confidence;
        } else {
          l.firstSessionUuid ??= r.firstSessionUuid;
          l.lat ??= r.lat;
          l.lon ??= r.lon;
          if ((l.placeName == null || l.placeName!.isEmpty) &&
              r.placeName != null &&
              r.placeName!.isNotEmpty) {
            l.placeName = r.placeName;
          }
          l.confidence ??= r.confidence;
        }
        if (r.lastSeenAt.isAfter(l.lastSeenAt)) {
          l.lastSeenAt = r.lastSeenAt;
        }
        l.count = math.max(l.count, r.count);
        l.updatedAt = math.max(l.updatedAt, r.updatedAt);
      }
    }
    final after = jsonEncode(toSyncJson());
    if (before == after) return false;
    applyingRemoteSync = true;
    try {
      notifyListeners();
    } finally {
      applyingRemoteSync = false;
    }
    _persist();
    return true;
  }

  void _persist() {
    final json = const JsonEncoder.withIndent('  ').convert(toSyncJson());
    _saving = _saving.then((_) async {
      await _file.parent.create(recursive: true);
      final tmp = File('${_file.path}.pending');
      await tmp.writeAsString(json, flush: true);
      await tmp.rename(_file.path);
    }).catchError((Object e) {
      debugPrint('journal save: $e');
    });
  }
}

class _DetectionSummary {
  _DetectionSummary({
    required this.sci,
    required this.common,
    required this.firstSeenAt,
    required this.lastSeenAt,
    required this.count,
    this.firstSessionUuid,
    this.lat,
    this.lon,
    this.placeName,
    this.confidence,
  });

  final String sci;
  String common;
  DateTime firstSeenAt;
  DateTime lastSeenAt;
  int count;
  String? firstSessionUuid;
  double? lat;
  double? lon;
  String? placeName;
  double? confidence;
}
