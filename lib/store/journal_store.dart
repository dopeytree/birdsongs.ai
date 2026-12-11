import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../engine/taxonomy_canonicalizer.dart';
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

  /// Canonical scientific names that have already triggered a "first-ever"
  /// lifer discovery notification on this device (or via sync). Kept separate
  /// from [entries] so taxonomy renames or re-syncs never fire duplicate lifer
  /// alerts.
  final Set<String> alertedSpecies = {};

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
      alertedSpecies.clear();
      var migrated = false;
      for (final raw in (decoded['entries'] as List? ?? const [])) {
        if (raw is! Map) continue;
        try {
          final entry = JournalEntry.fromJson(Map<String, dynamic>.from(raw));
          if (entry != null) {
            final canon = TaxonomyCanonicalizer.canonical(entry.sci);
            if (canon != entry.sci) migrated = true;
            _mergeEntryInto(canon, entry);
            alertedSpecies.add(canon);
          }
        } catch (e) {
          debugPrint('journal entry read: $e');
        }
      }
      for (final raw in (decoded['alertedSpecies'] as List? ?? const [])) {
        if (raw is String && raw.trim().isNotEmpty) {
          final canon = TaxonomyCanonicalizer.canonical(raw);
          if (canon != raw) migrated = true;
          alertedSpecies.add(canon);
        }
      }
      if (migrated) _persist();
    } catch (e) {
      debugPrint('journal read: $e');
    }
  }

  /// Merges [incoming] into [entries] under its canonical scientific name
  /// [canon], preserving earliest discovery, latest sighting, highest count,
  /// and non-null metadata.
  void _mergeEntryInto(String canon, JournalEntry incoming) {
    final existing = entries[canon];
    if (existing == null) {
      entries[canon] = incoming.sci == canon
          ? incoming
          : JournalEntry(
              sci: canon,
              common: incoming.common,
              firstSeenAt: incoming.firstSeenAt,
              lastSeenAt: incoming.lastSeenAt,
              count: incoming.count,
              firstSessionUuid: incoming.firstSessionUuid,
              lat: incoming.lat,
              lon: incoming.lon,
              placeName: incoming.placeName,
              confidence: incoming.confidence,
              updatedAt: incoming.updatedAt,
            );
      return;
    }
    if ((existing.common.isEmpty || existing.common == existing.sci) &&
        incoming.common.isNotEmpty &&
        incoming.common != existing.sci) {
      existing.common = incoming.common;
    }
    if (incoming.firstSeenAt.isBefore(existing.firstSeenAt)) {
      existing.firstSeenAt = incoming.firstSeenAt;
      if (incoming.firstSessionUuid != null && incoming.firstSessionUuid!.isNotEmpty) {
        existing.firstSessionUuid = incoming.firstSessionUuid;
      }
      if (incoming.lat != null) existing.lat = incoming.lat;
      if (incoming.lon != null) existing.lon = incoming.lon;
      if (incoming.placeName != null && incoming.placeName!.isNotEmpty) {
        existing.placeName = incoming.placeName;
      }
      if (incoming.confidence != null) existing.confidence = incoming.confidence;
    } else {
      existing.firstSessionUuid ??= incoming.firstSessionUuid;
      existing.lat ??= incoming.lat;
      existing.lon ??= incoming.lon;
      if ((existing.placeName == null || existing.placeName!.isEmpty) &&
          incoming.placeName != null &&
          incoming.placeName!.isNotEmpty) {
        existing.placeName = incoming.placeName;
      }
      existing.confidence ??= incoming.confidence;
    }
    if (incoming.lastSeenAt.isAfter(existing.lastSeenAt)) {
      existing.lastSeenAt = incoming.lastSeenAt;
    }
    existing.count = math.max(existing.count, incoming.count);
    existing.updatedAt = math.max(existing.updatedAt, incoming.updatedAt);
  }

  JournalEntry? of(String sci) => entries[TaxonomyCanonicalizer.canonical(sci)];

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
  ///
  /// Detections marked `reviewStatus == 'wrong'` are excluded. When
  /// [reconcileLocal] is true (e.g. after marking a detection wrong or
  /// deleting a session), any entry whose detections were all removed or
  /// marked wrong on this device is also pruned from [entries] and
  /// [alertedSpecies] so false positives never linger in Field Notes.
  void syncFromDetections(
    DetectionStore store,
    Settings settings, {
    bool reconcileLocal = false,
  }) {
    final grouped = <String, _DetectionSummary>{};
    final wrongOnlySpecies = <String>{};
    final sessionsByUuid = <String, Session>{
      for (final s in store.sessions) s.uuid: s,
    };
    bool matchesDeletedFolder(String ref) {
      final short = ref.length >= 6 ? ref.substring(0, 6) : '';
      return store.deletedFolders.keys.any(
        (f) => f.contains(ref) || (short.isNotEmpty && f.endsWith('_$short')),
      );
    }
    for (final d in store.all) {
      final sci = TaxonomyCanonicalizer.canonical(d.sci);
      if (sci.isEmpty || settings.isIgnoredSpecies(d.common, sci)) continue;
      if (d.reviewStatus == 'wrong') {
        wrongOnlySpecies.add(sci);
        continue;
      }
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
      alertedSpecies.add(g.sci);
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
        final ref = cur.firstSessionUuid;
        final localRefKnown = ref == null ||
            ref.isEmpty ||
            sessionsByUuid.containsKey(ref) ||
            matchesDeletedFolder(ref);
        if (reconcileLocal && localRefKnown) {
          if (cur.common != g.common && g.common.isNotEmpty) {
            cur.common = g.common;
            entryChanged = true;
          }
          if (cur.firstSeenAt != g.firstSeenAt) {
            cur.firstSeenAt = g.firstSeenAt;
            entryChanged = true;
          }
          if (cur.lastSeenAt != g.lastSeenAt) {
            cur.lastSeenAt = g.lastSeenAt;
            entryChanged = true;
          }
          if (cur.firstSessionUuid != g.firstSessionUuid) {
            cur.firstSessionUuid = g.firstSessionUuid;
            entryChanged = true;
          }
          if (cur.lat != g.lat) {
            cur.lat = g.lat;
            entryChanged = true;
          }
          if (cur.lon != g.lon) {
            cur.lon = g.lon;
            entryChanged = true;
          }
          if (cur.placeName != g.placeName) {
            cur.placeName = g.placeName;
            entryChanged = true;
          }
          if (cur.confidence != g.confidence) {
            cur.confidence = g.confidence;
            entryChanged = true;
          }
        } else {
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
        }
        if (reconcileLocal ? g.count != cur.count : g.count > cur.count) {
          cur.count = g.count;
          entryChanged = true;
        }
        if (entryChanged) {
          cur.updatedAt = math.max(cur.updatedAt, nowMs);
          changed = true;
        }
      }
    }

    if (reconcileLocal) {
      final toRemove = <String>[];
      for (final e in entries.values) {
        if (grouped.containsKey(e.sci)) continue;
        if (settings.isIgnoredSpecies(e.common, e.sci)) continue;
        // Remove only if all local detections were marked wrong, or if the
        // originating local session exists empty / was deleted on this device
        // (never prune entries whose firstSessionUuid belongs to an un-synced remote walk).
        final wasWrong = wrongOnlySpecies.contains(e.sci);
        final ref = e.firstSessionUuid;
        final localSessionRemovedOrEmpty = ref != null &&
            ref.isNotEmpty &&
            (sessionsByUuid.containsKey(ref) || matchesDeletedFolder(ref));
        if (wasWrong || localSessionRemovedOrEmpty) {
          toRemove.add(e.sci);
        }
      }
      for (final sci in toRemove) {
        entries.remove(sci);
        alertedSpecies.remove(sci);
        changed = true;
      }
    }

    if (!changed || jsonEncode(toSyncJson()) == before) return;
    _persist();
    notifyListeners();
  }

  /// Records a live detection during listening. Returns the newly created
  /// [JournalEntry] if this is the first time the species has ever been
  /// recorded (and not previously alerted under any synonym), or `null` if
  /// already known, ignored, or marked wrong.
  JournalEntry? recordLiveDetection(
    Detection d, {
    required Settings settings,
    String? placeName,
  }) {
    final sci = TaxonomyCanonicalizer.canonical(d.sci);
    if (sci.isEmpty ||
        d.reviewStatus == 'wrong' ||
        settings.isIgnoredSpecies(d.common, sci)) {
      return null;
    }

    final common = d.common.trim().isEmpty ? sci : d.common.trim();
    final place = placeName?.trim();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final existing = entries[sci];
    final wasAlreadyAlerted = alertedSpecies.contains(sci);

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
      alertedSpecies.add(sci);
      _persist();
      notifyListeners();
      return wasAlreadyAlerted ? null : created;
    }

    alertedSpecies.add(sci);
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
    final alerted = alertedSpecies.toList()..sort();
    return {
      'version': 1,
      'entries': [for (final e in sorted) e.toJson()],
      if (alerted.isNotEmpty) 'alertedSpecies': alerted,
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
      final canon = TaxonomyCanonicalizer.canonical(r.sci);
      _mergeEntryInto(canon, r);
      alertedSpecies.add(canon);
    }
    for (final raw in (remote['alertedSpecies'] as List? ?? const [])) {
      if (raw is String && raw.trim().isNotEmpty) {
        alertedSpecies.add(TaxonomyCanonicalizer.canonical(raw));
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
