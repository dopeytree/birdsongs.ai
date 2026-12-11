import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:flutter/foundation.dart';

/// The version of the session folder format written here. Bump it, and add
/// a step to [DetectionStore._upgrade], when a file's meaning changes.
const sessionSchemaVersion = 1;

/// A fresh random UUID (version 4).
String newUuid() {
  final r = Random.secure();
  final b = List<int>.generate(16, (_) => r.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  String hex(int from, int to) =>
      b.sublist(from, to).map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
}

String _utc(DateTime t) => t.toUtc().toIso8601String();
DateTime _local(String s) => DateTime.parse(s).toLocal();

/// One runner-up a model gave for the same window.
typedef RankedScore = ({String sci, double confidence});

class Detection {
  Detection({
    required this.id,
    required this.model,
    required this.sci,
    required this.common,
    required this.confidence,
    required this.at,
    this.endAt,
    String? uuid,
    this.sessionUuid,
    this.windowSeconds,
    this.scores = const [],
    this.hasClip = false,
    this.clipExt = 'wav',
    this.reviewStatus = 'unreviewed',
    this.reviewedAt,
    this.reviewedBy,
    this.source = 'auto',
    this.evidence,
    this.note,
    this.lat,
    this.lon,
  }) : uuid = uuid ?? newUuid();

  /// Short local id, used in the plate's URLs (`/api/v2/audio/<id>`).
  final int id;
  final String uuid;
  String? sessionUuid;
  final String model;
  final String sci;
  final String common;
  double confidence;

  /// When it was first heard: the end of the initial window the model listened to.
  final DateTime at;

  /// When a continuous bout of consecutive windows ended (null for single-window
  /// detections or legacy records).
  DateTime? endAt;

  /// How long that window was, so it began [windowSeconds] before [at].
  double? windowSeconds;

  /// Effective bout duration: `[at .. endAt]` when merged across consecutive
  /// windows, otherwise [windowSeconds] (defaulting to 3 s).
  Duration get duration {
    final e = endAt;
    if (e != null && e.isAfter(at)) return e.difference(at);
    return Duration(milliseconds: ((windowSeconds ?? 3.0) * 1000).round());
  }

  /// The model's best scores for that window, highest first (top 5).
  List<RankedScore> scores;
  bool hasClip;

  /// Audio clip file extension ('m4a' or 'wav').
  String clipExt;

  /// unreviewed, correct, wrong or unsure.
  String reviewStatus;

  /// When [reviewStatus] was last changed by the user.
  DateTime? reviewedAt;

  /// Optional verifier name or initials recorded at review time.
  String? reviewedBy;

  /// How this record originated: `'auto'` (classifier) or `'manual'` (user logged).
  String source;

  /// Optional observation evidence: `'heard'`, `'seen'`, or `'heard_and_seen'`.
  String? evidence;

  /// Optional short field note attached to this detection.
  String? note;

  /// Where it was heard: the phone's latest position fix at the time, for
  /// the map. Null when location was off or no fix had come in yet.
  double? lat;
  double? lon;
  bool get hasPlace => lat != null && lon != null;

  String get clipPath => 'audio/$id.$clipExt';
  String get spectrogramPath => 'spectrograms/$id.bmp';

  /// One line of detections.jsonl. Field names follow BirdNET Live's export.
  Map<String, dynamic> toJson() => {
        'id': id,
        'uuid': uuid,
        if (sessionUuid != null) 'sessionUuid': sessionUuid,
        'timestamp': _utc(at),
        if (endAt != null) 'endTimestamp': _utc(endAt!),
        if (windowSeconds != null) 'windowSeconds': windowSeconds,
        'scientificName': sci,
        'commonName': common,
        'confidence': double.parse(confidence.toStringAsFixed(4)),
        'model': model,
        if (scores.isNotEmpty)
          'scores': [
            for (final s in scores)
              {'scientificName': s.sci, 'confidence': double.parse(s.confidence.toStringAsFixed(4))}
          ],
        'reviewStatus': reviewStatus,
        if (reviewedAt != null) 'reviewedAt': _utc(reviewedAt!),
        if (reviewedBy != null && reviewedBy!.trim().isNotEmpty) 'reviewedBy': reviewedBy!.trim(),
        if (source != 'auto') 'source': source,
        if (evidence != null && evidence!.isNotEmpty) 'evidence': evidence,
        if (note != null && note!.trim().isNotEmpty) 'note': note!.trim(),
        if (lat != null) 'latitude': lat,
        if (lon != null) 'longitude': lon,
        if (hasClip) 'clip': clipPath,
        if (hasClip) 'spectrogram': spectrogramPath,
      };

  static Detection fromJson(Map<String, dynamic> j, {String? fallbackSessionUuid}) => Detection(
        id: j['id'] as int,
        uuid: j['uuid'] as String?,
        sessionUuid: (j['sessionUuid'] as String?) ?? fallbackSessionUuid,
        model: j['model'] as String,
        sci: j['scientificName'] as String,
        common: j['commonName'] as String,
        confidence: (j['confidence'] as num).toDouble(),
        at: _local(j['timestamp'] as String),
        endAt: j['endTimestamp'] is String ? _local(j['endTimestamp'] as String) : null,
        windowSeconds: (j['windowSeconds'] as num?)?.toDouble(),
        scores: [
          for (final s in (j['scores'] as List? ?? const []))
            (
              sci: (s as Map)['scientificName'] as String,
              confidence: (s['confidence'] as num).toDouble()
            )
        ],
        hasClip: j['clip'] != null,
        clipExt: (j['clip'] as String?)?.endsWith('.m4a') == true ? 'm4a' : 'wav',
        reviewStatus: (j['reviewStatus'] as String?) ?? 'unreviewed',
        reviewedAt: j['reviewedAt'] is String ? _local(j['reviewedAt'] as String) : null,
        reviewedBy: (j['reviewedBy'] as String?)?.trim(),
        source: (j['source'] as String?) ?? 'auto',
        evidence: j['evidence'] as String?,
        note: j['note'] as String?,
        lat: (j['latitude'] as num?)?.toDouble(),
        lon: (j['longitude'] as num?)?.toDouble(),
      );

  /// A line from the old detections.jsonl (before session folders).
  static Detection fromLegacyJson(Map<String, dynamic> j) => Detection(
        id: j['id'] as int,
        model: j['model'] as String,
        sci: j['sci'] as String,
        common: j['common'] as String,
        confidence: (j['confidence'] as num).toDouble(),
        at: DateTime.parse(j['at'] as String),
        hasClip: (j['clip'] as bool?) ?? false,
      );
}

/// One position fix on the way, for the map's trail. A line of track.jsonl.
class TrackPoint {
  const TrackPoint({required this.at, required this.lat, required this.lon, this.accuracy});

  final DateTime at;
  final double lat;
  final double lon;

  /// Horizontal accuracy in metres, as the phone reported it.
  final double? accuracy;

  Map<String, dynamic> toJson() => {
        'timestamp': _utc(at),
        'latitude': double.parse(lat.toStringAsFixed(6)),
        'longitude': double.parse(lon.toStringAsFixed(6)),
        if (accuracy != null) 'accuracy': double.parse(accuracy!.toStringAsFixed(1)),
      };

  static TrackPoint fromJson(Map<String, dynamic> j) => TrackPoint(
        at: _local(j['timestamp'] as String),
        lat: (j['latitude'] as num).toDouble(),
        lon: (j['longitude'] as num).toDouble(),
        accuracy: (j['accuracy'] as num?)?.toDouble(),
      );
}

/// One stretch of listening, from Start to Stop, and where it happened.
/// A detection belongs to the session whose time span holds it. On disk a
/// session is a folder: session.json, detections.jsonl, audio/,
/// spectrograms/.
class Session {
  Session({
    required this.id,
    required this.start,
    this.end,
    this.lat,
    this.lon,
    String? uuid,
    int? utcOffsetMinutes,
    this.stopReason,
    this.settings = const {},
    this.models = const [],
    this.weather,
    this.folder,
    this.locationSource,
    this.placeName,
    this.placeArea,
    this.checkpoint = false,
    this.isBirdWatch = false,
  })  : uuid = uuid ?? newUuid(),
        utcOffsetMinutes = utcOffsetMinutes ?? start.timeZoneOffset.inMinutes;

  /// Short local id, for the plate's arrows.
  final int id;
  final String uuid;
  final DateTime start;

  /// Null while still listening.
  DateTime? end;

  /// The clock's offset from UTC where and when the session began.
  final int utcOffsetMinutes;

  double? lat;
  double? lon;

  /// Where [lat] and [lon] came from: gps, or settings (typed in by hand).
  String? locationSource;

  /// manual, speciesLimit, interrupted or legacy.
  String? stopReason;

  /// The listening settings in force (threshold, hop, repeat, filters).
  Map<String, dynamic> settings;

  /// The models listening: id, name, licence, sample rate, window.
  List<Map<String, dynamic>> models;

  /// Conditions when the session began; see engine/weather.dart.
  Map<String, dynamic>? weather;

  /// The nearest town or village (engine/place_names.dart), '' when there
  /// is none; null until looked up.
  String? placeName;

  /// Where the walk went, after [placeName] in the calendar: the reserve,
  /// wood or heath it was most in (native/walk_names.dart), '' when none;
  /// null until looked up, once the session has ended.
  String? placeArea;

  /// Folder name under sessions/, set when first written.
  String? folder;

  /// True while a session is actively recording (cleared on clean stop or
  /// crash-recovery on next launch).
  bool checkpoint;

  /// True when started via the timed 1-hour meditative Bird Watch survey.
  bool isBirdWatch;

  /// Where the phone went while listening, oldest first (track.jsonl).
  /// Recorded about every 30 seconds while moving, and at each detection.
  final List<TrackPoint> track = [];

  bool get live => end == null;
  bool get hasPlace => lat != null && lon != null;

  /// An open session runs to now (with a minute's grace), so a walk dated in
  /// the future (a test or promo copy) never leaks into the live one.
  bool contains(DateTime t) =>
      !t.isBefore(start) &&
      !t.isAfter(end ?? DateTime.now().add(const Duration(minutes: 1)));

  /// "2026-11-18T2219Z_a91e4c": the start in UTC and the start of the UUID,
  /// so folders sort by time and never collide.
  String get folderName {
    final u = start.toUtc();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${u.year}-${two(u.month)}-${two(u.day)}T${two(u.hour)}${two(u.minute)}${two(u.second)}Z'
        '_${uuid.substring(0, 6)}';
  }

  Map<String, dynamic> toJson(List<Detection> inside) => {
        'schemaVersion': sessionSchemaVersion,
        'app': {
          'name': 'Birdsong',
          'platform': Platform.operatingSystem,
          'osVersion': Platform.operatingSystemVersion,
        },
        'id': id,
        'uuid': uuid,
        'startTime': _utc(start),
        'endTime': end == null ? null : _utc(end!),
        'utcOffsetMinutes': utcOffsetMinutes,
        if (lat != null) 'latitude': lat,
        if (lon != null) 'longitude': lon,
        if (locationSource != null) 'locationSource': locationSource,
        if (stopReason != null) 'stopReason': stopReason,
        // When the microphone was on. One span for now; pauses would add more.
        'listening': [
          {'startTime': _utc(start), 'endTime': end == null ? null : _utc(end!)}
        ],
        if (settings.isNotEmpty) 'settings': settings,
        if (models.isNotEmpty) 'models': models,
        if (weather != null) 'weather': weather,
        if (placeName != null) 'placeName': placeName,
        if (placeArea != null) 'placeArea': placeArea,
        if (placeArea != null) 'placeAreaRule': placeAreaRule,
        if (checkpoint) 'checkpoint': true,
        if (isBirdWatch) 'birdWatch': true,
        'summary': {
          'detections': inside.length,
          'species': {for (final d in inside) d.sci}.length,
          if (track.isNotEmpty) 'trackPoints': track.length,
        },
      };

  static Session fromJson(Map<String, dynamic> j, String folder) => Session(
        id: j['id'] as int,
        uuid: j['uuid'] as String?,
        start: _local(j['startTime'] as String),
        end: j['endTime'] == null ? null : _local(j['endTime'] as String),
        utcOffsetMinutes: j['utcOffsetMinutes'] as int?,
        lat: (j['latitude'] as num?)?.toDouble(),
        lon: (j['longitude'] as num?)?.toDouble(),
        locationSource: j['locationSource'] as String?,
        stopReason: j['stopReason'] as String?,
        checkpoint: j['checkpoint'] == true,
        isBirdWatch: j['birdWatch'] == true,
        settings: Map<String, dynamic>.from(j['settings'] as Map? ?? const {}),
        models: [
          for (final m in (j['models'] as List? ?? const []))
            Map<String, dynamic>.from(m as Map)
        ],
        weather: j['weather'] == null ? null : Map<String, dynamic>.from(j['weather'] as Map),
        folder: folder,
        placeName: j['placeName'] as String?,
        // named under an older rule: asked again
        placeArea: j['placeAreaRule'] == placeAreaRule ? j['placeArea'] as String? : null,
      );

  /// Bumped when the way walks are named changes, so saved names are
  /// worked out again. 2: OS names only within 0.5 km (22 Nov).
  static const placeAreaRule = 2;

  /// A line from the old sessions.jsonl.
  static Session fromLegacyJson(Map<String, dynamic> j) => Session(
        id: j['id'] as int,
        start: DateTime.parse(j['start'] as String),
        end: j['end'] == null ? null : DateTime.parse(j['end'] as String),
        lat: (j['lat'] as num?)?.toDouble(),
        lon: (j['lon'] as num?)?.toDouble(),
      );
}

/// Detections heard before sessions existed are grouped into sessions
/// wherever the gap between two calls exceeds this.
const legacySessionGap = Duration(minutes: 30);

/// Split detections (oldest first) into time spans at gaps longer than [gap].
List<(DateTime, DateTime)> groupIntoSpans(List<DateTime> times, Duration gap) {
  final spans = <(DateTime, DateTime)>[];
  DateTime? from, to;
  for (final t in times) {
    if (to != null && t.difference(to) > gap) {
      spans.add((from!, to));
      from = null;
    }
    from ??= t;
    to = t;
  }
  if (from != null) spans.add((from, to!));
  return spans;
}

/// Write [text] to [file] safely: to a .pending file first, then renamed
/// over the old one, so a crash mid-write never leaves half a file.
Future<void> _writeAtomic(File file, String text) async {
  final pending = File('${file.path}.pending');
  await pending.writeAsString(text, flush: true);
  await pending.rename(file.path);
}

/// The listening sessions and their detections, one folder per session:
///
///   sessions/2026-11-18T221904Z_a91e4c/
///     session.json        the session (see [Session.toJson])
///     detections.jsonl    one detection per line (see [Detection.toJson])
///     track.jsonl         position fixes on the way (see [TrackPoint]), if any
///     `audio/<id>.wav`      the clip around each detection
///     `spectrograms/<id>.bmp`
///
/// Everything is held in memory too. A session's files are rewritten as a
/// whole, shortly after a change and at once when it ends.
class DetectionStore extends ChangeNotifier {
  DetectionStore._(this.root);

  /// The app's data folder; sessions live in [sessionsDir] inside it.
  final Directory root;
  Directory get sessionsDir => Directory('${root.path}/sessions');
  File get _tombstonesFile => File('${sessionsDir.path}/deleted.json');

  /// Deleted session folder names -> UTC ISO deletion timestamp, so deletes
  /// propagate cleanly across devices synced via iCloud Drive.
  final Map<String, String> deletedFolders = {};

  /// Before session folders: detections/detections.jsonl and sessions.jsonl.
  Directory get _legacyDir => Directory('${root.path}/detections');

  final List<Detection> all = [];
  int _nextId = 1;

  /// Oldest first.
  final List<Session> sessions = [];
  int _nextSessionId = 1;
  String? _selectedUuid;

  final Set<Session> _dirty = {};
  Timer? _flushTimer;

  static Future<DetectionStore> open(Directory root) async {
    final s = DetectionStore._(root);
    await s.sessionsDir.create(recursive: true);
    await s._load();
    await s._migrateLegacy();
    s.sessions.sort((a, b) => a.start.compareTo(b.start));
    s.all.sort((a, b) => a.at.compareTo(b.at));
    await s._closeInterrupted();
    s.sessions.sort((a, b) => a.start.compareTo(b.start));
    s.all.sort((a, b) => a.at.compareTo(b.at));
    return s;
  }

  Directory dirOf(Session x) => Directory('${sessionsDir.path}/${x.folder ??= x.folderName}');

  Future<void> _loadTombstones() async {
    deletedFolders.clear();
    try {
      if (await _tombstonesFile.exists()) {
        final raw = jsonDecode(await _tombstonesFile.readAsString());
        if (raw is Map) {
          for (final e in raw.entries) {
            if (e.key is String && e.value is String) {
              deletedFolders[e.key as String] = e.value as String;
            }
          }
        }
      }
    } catch (e) {
      debugPrint('tombstones read: $e');
    }
  }

  Future<void> _saveTombstones() async {
    try {
      await sessionsDir.create(recursive: true);
      await _writeAtomic(_tombstonesFile, const JsonEncoder.withIndent('  ').convert(deletedFolders));
    } catch (e) {
      debugPrint('tombstones write: $e');
    }
  }

  /// Apply session deletions received from another device via iCloud sync.
  /// Returns the number of local session folders removed.
  Future<int> applyRemoteTombstones(Map<String, String> remote) async {
    var added = false;
    var removed = 0;
    for (final e in remote.entries) {
      final prev = deletedFolders[e.key];
      if (prev == null || e.value.compareTo(prev) > 0) {
        deletedFolders[e.key] = e.value;
        added = true;
      }
    }
    final liveFolders = {
      for (final s in sessions)
        if (s.live && s.folder != null) s.folder!,
    };
    for (final folder in deletedFolders.keys) {
      if (liveFolders.contains(folder)) continue;
      final dir = Directory('${sessionsDir.path}/$folder');
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
          removed++;
        } catch (e) {
          debugPrint('applyRemoteTombstones $folder: $e');
        }
      }
    }
    if (added) await _saveTombstones();
    if (removed > 0) await reload();
    return removed;
  }

  Future<void> _load() async {
    await _loadTombstones();
    await for (final e in sessionsDir.list()) {
      if (e is! Directory) continue;
      final file = File('${e.path}/session.json');
      if (!await file.exists()) continue;
      try {
        final j = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        final x = Session.fromJson(_upgrade(j), e.uri.pathSegments.where((p) => p.isNotEmpty).last);
        sessions.add(x);
        _nextSessionId = max(_nextSessionId, x.id + 1);
        final lines = File('${e.path}/detections.jsonl');
        if (await lines.exists()) {
          for (final line in await lines.readAsLines()) {
            if (line.trim().isEmpty) continue;
            try {
              final d = Detection.fromJson(
                jsonDecode(line) as Map<String, dynamic>,
                fallbackSessionUuid: x.uuid,
              );
              all.add(d);
              _nextId = max(_nextId, d.id + 1);
            } catch (err) {
              debugPrint('session ${e.path} detection: $err');
            }
          }
        }
        final track = File('${e.path}/track.jsonl');
        if (await track.exists()) {
          for (final line in await track.readAsLines()) {
            if (line.trim().isEmpty) continue;
            try {
              x.track.add(TrackPoint.fromJson(jsonDecode(line) as Map<String, dynamic>));
            } catch (err) {
              debugPrint('session ${e.path} track: $err');
            }
          }
          x.track.sort((a, b) => a.at.compareTo(b.at));
        }
      } catch (e) {
        debugPrint('session ${file.path}: $e');
      }
    }
  }

  /// Bring an older session.json up to [sessionSchemaVersion].
  Map<String, dynamic> _upgrade(Map<String, dynamic> j) {
    // Version 1 is the first; later versions add steps here.
    return j;
  }

  /// Optional callback invoked after a session deletion or review change so
  /// [JournalStore] can reconcile local lifetime entries immediately.
  VoidCallback? onReconcileJournal;

  /// A session left open (or still carrying `checkpoint: true`) by a crash or
  /// force-quit ends at its latest detection or track point.
  Future<void> _closeInterrupted() async {
    for (final x in sessions.where((x) => x.live || x.checkpoint).toList()) {
      final inside = inSession(x);
      if (inside.isEmpty && x.live) {
        // Nothing heard before the app stopped: leave no empty folder.
        sessions.remove(x);
        final dir = dirOf(x);
        if (await dir.exists()) await dir.delete(recursive: true);
        continue;
      }
      var lastAt = x.end ?? x.start;
      for (final d in inside) {
        final t = d.endAt ?? d.at;
        if (t.isAfter(lastAt)) lastAt = t;
      }
      for (final p in x.track) {
        if (p.at.isAfter(lastAt)) lastAt = p.at;
      }
      x.end = lastAt;
      x.stopReason ??= 'interrupted';
      x.checkpoint = false;
      await _write(x);
    }
  }

  /// Move the old single-file logs into session folders, once. The old
  /// files are kept, renamed *.migrated, as a backup.
  Future<void> _migrateLegacy() async {
    final log = File('${_legacyDir.path}/detections.jsonl');
    final sesLog = File('${_legacyDir.path}/sessions.jsonl');
    if (!await log.exists() && !await sesLog.exists()) return;

    final byId = <int, Detection>{};
    if (await log.exists()) {
      for (final line in await log.readAsLines()) {
        if (line.trim().isEmpty) continue;
        try {
          final d = Detection.fromLegacyJson(jsonDecode(line) as Map<String, dynamic>);
          byId[d.id] = d; // a later line for the same id is an update
        } catch (_) {}
      }
    }
    final old = byId.values.toList()..sort((a, b) => a.at.compareTo(b.at));

    final sesById = <int, Session?>{};
    if (await sesLog.exists()) {
      for (final line in await sesLog.readAsLines()) {
        if (line.trim().isEmpty) continue;
        try {
          final j = jsonDecode(line) as Map<String, dynamic>;
          final id = j['id'] as int;
          sesById[id] = j['deleted'] == true ? null : Session.fromLegacyJson(j);
        } catch (_) {}
      }
    }
    final oldSessions = sesById.values.whereType<Session>().toList()
      ..sort((a, b) => a.start.compareTo(b.start));
    for (final x in oldSessions.where((x) => x.live)) {
      final inside = old.where((d) => x.contains(d.at));
      x.end = inside.isEmpty ? x.start : inside.last.at;
    }
    // Detections from before sessions existed: one session per stretch.
    final loose = [for (final d in old) if (!oldSessions.any((x) => x.contains(d.at))) d.at];
    for (final (from, to) in groupIntoSpans(loose, legacySessionGap)) {
      oldSessions.add(Session(id: 0, start: from, end: to));
    }
    oldSessions.sort((a, b) => a.start.compareTo(b.start));

    // Renumber after anything already in folders, so ids stay unique.
    final idMap = <int, int>{};
    for (final x in oldSessions) {
      // Already moved by a run that stopped part way: keep that one.
      if (sessions.any((s) => s.stopReason == 'legacy' && s.start.isAtSameMomentAs(x.start))) {
        continue;
      }
      final moved = Session(
        id: _nextSessionId++,
        start: x.start,
        end: x.end,
        lat: x.lat,
        lon: x.lon,
        stopReason: 'legacy',
      );
      sessions.add(moved);
      final dir = dirOf(moved);
      await Directory('${dir.path}/audio').create(recursive: true);
      await Directory('${dir.path}/spectrograms').create(recursive: true);
      for (final d in old.where((d) => moved.contains(d.at))) {
        final n = idMap[d.id] ??= _nextId++;
        final nd = Detection(
            id: n,
            sessionUuid: moved.uuid,
            model: d.model,
            sci: d.sci,
            common: d.common,
            confidence: d.confidence,
            at: d.at);
        for (final (from, to) in [
          (File('${_legacyDir.path}/clips/${d.id}.wav'), File('${dir.path}/${nd.clipPath}')),
          (File('${_legacyDir.path}/clips/${d.id}.bmp'), File('${dir.path}/${nd.spectrogramPath}')),
        ]) {
          if (await from.exists()) {
            await from.rename(to.path);
            if (to.path.endsWith('.wav')) nd.hasClip = true;
          }
        }
        all.add(nd);
      }
      await _write(moved);
    }
    if (await log.exists()) await log.rename('${log.path}.migrated');
    if (await sesLog.exists()) await sesLog.rename('${sesLog.path}.migrated');
    debugPrint('Moved ${old.length} detections into ${oldSessions.length} session folders');
  }

  // ---- writing --------------------------------------------------------------

  static const int _isolateEncodeThreshold = 200;

  static String _encodeJsonLines(List<Map<String, dynamic>> rows) {
    final sb = StringBuffer();
    for (final r in rows) {
      sb
        ..write(jsonEncode(r))
        ..write('\n');
    }
    return sb.toString();
  }

  Future<void> _write(Session x) async {
    final dir = dirOf(x);
    await dir.create(recursive: true);
    final inside = inSession(x);
    final detMaps = [for (final d in inside) d.toJson()];
    final detText = detMaps.length >= _isolateEncodeThreshold
        ? await Isolate.run(() => _encodeJsonLines(detMaps))
        : _encodeJsonLines(detMaps);
    await _writeAtomic(File('${dir.path}/detections.jsonl'), detText);
    if (x.track.isNotEmpty) {
      final trackMaps = [for (final p in x.track) p.toJson()];
      final trackText = trackMaps.length >= _isolateEncodeThreshold
          ? await Isolate.run(() => _encodeJsonLines(trackMaps))
          : _encodeJsonLines(trackMaps);
      await _writeAtomic(File('${dir.path}/track.jsonl'), trackText);
    }
    await _writeAtomic(File('${dir.path}/session.json'),
        const JsonEncoder.withIndent('  ').convert(x.toJson(inside)));
  }

  /// Write a session soon; changes within the next second share one write.
  void _touch(Session x) {
    _dirty.add(x);
    _flushTimer ??= Timer(const Duration(seconds: 1), () => unawaited(flush()));
  }

  /// Write every changed session now.
  Future<void> flush() async {
    _flushTimer?.cancel();
    _flushTimer = null;
    final todo = _dirty.toList();
    _dirty.clear();
    for (final x in todo) {
      if (sessions.contains(x)) await _write(x);
    }
  }

  // ---- sessions -------------------------------------------------------------

  /// The session the plate shows: the one picked with the arrows, else the
  /// latest that has begun (not one dated in the future).
  Session? get selected {
    if (sessions.isEmpty) return null;
    for (final x in sessions) {
      if (x.uuid == _selectedUuid) return x;
    }
    final now = DateTime.now();
    return liveSession ??
        sessions.lastWhere((x) => !x.start.isAfter(now), orElse: () => sessions.last);
  }

  int get selectedIndex {
    final sel = selected;
    return sel == null ? -1 : sessions.indexOf(sel);
  }

  /// The open session, wherever it sorts (a future-dated walk may follow it).
  Session? get liveSession {
    for (final x in sessions.reversed) {
      if (x.live) return x;
    }
    return null;
  }

  /// Move the plate [delta] sessions back (-1) or on (+1).
  void step(int delta) {
    final i = selectedIndex;
    if (i < 0) return;
    final j = (i + delta).clamp(0, sessions.length - 1).toInt();
    if (j == i) return;
    _selectedUuid = sessions[j].uuid;
    notifyListeners();
  }

  /// Show [x] on the plate (the calendar's choice).
  void select(Session x) {
    if (x.uuid == _selectedUuid || !sessions.contains(x)) return;
    _selectedUuid = x.uuid;
    notifyListeners();
  }

  Future<Session> startSession({
    DateTime? at,
    double? lat,
    double? lon,
    Map<String, dynamic> settings = const {},
    List<Map<String, dynamic>> models = const [],
  }) async {
    final x = Session(
        id: _nextSessionId++,
        start: at ?? DateTime.now(),
        lat: lat,
        lon: lon,
        settings: settings,
        models: models,
        checkpoint: true);
    sessions
      ..add(x)
      ..sort((a, b) => a.start.compareTo(b.start)); // same order as after a relaunch
    _selectedUuid = x.uuid;
    await _write(x);
    notifyListeners();
    return x;
  }

  /// Close a session. One that heard nothing is dropped, folder and all, so
  /// empty recordings never clutter the calendar.
  Future<void> endSession(Session x, {DateTime? at, String reason = 'manual'}) async {
    final inside = inSession(x);
    var endAt = at ?? DateTime.now();
    for (final d in inside) {
      final t = d.endAt ?? d.at;
      if (t.isAfter(endAt)) endAt = t;
    }
    x.end = endAt;
    x.stopReason = reason;
    x.checkpoint = false;
    if (inside.isEmpty) {
      sessions.remove(x);
      _dirty.remove(x);
      if (_selectedUuid == x.uuid) _selectedUuid = null;
      final dir = dirOf(x);
      if (await dir.exists()) await dir.delete(recursive: true);
    } else {
      _dirty.remove(x);
      await _write(x);
    }
    notifyListeners();
  }

  /// Permanently delete a session, its detections, and its recordings folder.
  Future<void> deleteSession(Session x) async {
    if (x.live) return;
    sessions.remove(x);
    _dirty.remove(x);
    all.removeWhere((d) => _belongsTo(d, x));
    if (_selectedUuid == x.uuid) {
      _selectedUuid = sessions.isEmpty ? null : sessions.last.uuid;
    }
    final folder = x.folder;
    if (folder != null && folder.isNotEmpty) {
      deletedFolders[folder] = _utc(DateTime.now());
      await _saveTombstones();
    }
    final dir = dirOf(x);
    if (await dir.exists()) await dir.delete(recursive: true);
    notifyListeners();
    onReconcileJournal?.call();
  }

  /// Give sessions with a place but no name yet the name of their nearest
  /// town or village, one at a time, saving each as it comes (for the
  /// calendar). [lookUp] is engine/place_names.dart nearestPlace.
  Future<void> namePlaces(Future<String?> Function(double lat, double lon) lookUp) async {
    for (final x in [...sessions]) {
      if (!x.hasPlace || x.placeName != null) continue;
      final name = await lookUp(x.lat!, x.lon!);
      if (name == null) return; // offline: try again another time
      x.placeName = name;
      await saveSession(x);
    }
  }

  /// Give ended sessions with a place but no [Session.placeArea] yet the
  /// reserve, wood or heath their walk was most in, one walk at a time,
  /// saving each as it comes (for the calendar). [lookUp] is
  /// native/walk_names.dart areaOfWalk: '' for none, null when offline
  /// (stops; tried again another time).
  Future<void> nameAreas(Future<String?> Function(List<(double, double)> path) lookUp) async {
    for (final x in [...sessions]) {
      if (x.live || !x.hasPlace || x.placeArea != null) continue;
      final walk = walkOf(x);
      if (walk.any((s) => s.live)) continue;
      final path = <(double, double)>[
        for (final s in walk) ...[
          for (final p in s.track) (p.lat, p.lon),
          for (final d in inSession(s))
            if (d.hasPlace) (d.lat!, d.lon!),
        ],
      ];
      if (path.isEmpty) path.add((x.lat!, x.lon!));
      final area = await lookUp(path);
      if (area == null) return;
      for (final s in walk) {
        s.placeArea = area;
        await saveSession(s);
      }
    }
  }

  bool _backfillingWeather = false;

  /// Backfill missing weather snapshots for past/recent sessions that have GPS
  /// coordinates but `weather == null`, newest first. [lookUp] is engine/weather.dart fetchWeather.
  Future<void> backfillWeather(
    Future<Map<String, dynamic>?> Function(double lat, double lon, {DateTime? at}) lookUp,
  ) async {
    if (_backfillingWeather) return;
    _backfillingWeather = true;
    try {
      var consecutiveMisses = 0;
      for (final x in sessions.reversed.toList()) {
        if (!x.hasPlace || x.weather != null) continue;
        final w = await lookUp(x.lat!, x.lon!, at: x.start);
        if (w != null) {
          consecutiveMisses = 0;
          x.weather = w;
          await saveSession(x);
        } else {
          consecutiveMisses++;
          if (consecutiveMisses >= 3) return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
    } finally {
      _backfillingWeather = false;
    }
  }

  /// Record a change to a session (its place or weather found).
  Future<void> saveSession(Session x) async {
    _touch(x);
    notifyListeners();
  }

  bool _belongsTo(Detection d, Session x) =>
      d.sessionUuid != null ? d.sessionUuid == x.uuid : x.contains(d.at);

  List<Detection> inSession(Session x) => all.where((d) => _belongsTo(d, x)).toList();

  /// Add a position fix to a session's trail.
  void addTrackPoint(Session x, TrackPoint p) {
    x.track.add(p);
    _touch(x);
    notifyListeners();
  }

  /// The walk [x] belongs to: [x] and the sessions run straight on from it
  /// or into it because one filled up at [maxSessionSpecies] (stopReason
  /// speciesLimit, the next starting within a few seconds). Oldest first.
  List<Session> walkOf(Session x) {
    final i = sessions.indexOf(x);
    if (i < 0) return [x];
    bool joined(Session a, Session b) =>
        a.stopReason == 'speciesLimit' &&
        a.end != null &&
        b.start.difference(a.end!).abs() <= const Duration(seconds: 5);
    var from = i, to = i;
    while (from > 0 && joined(sessions[from - 1], sessions[from])) {
      from--;
    }
    while (to < sessions.length - 1 && joined(sessions[to], sessions[to + 1])) {
      to++;
    }
    return sessions.sublist(from, to + 1);
  }

  Session? sessionOf(Detection d) {
    final sUuid = d.sessionUuid;
    if (sUuid != null) {
      for (final x in sessions) {
        if (x.uuid == sUuid) return x;
      }
      return null;
    }
    for (var i = sessions.length - 1; i >= 0; i--) {
      if (sessions[i].contains(d.at)) return sessions[i];
    }
    return null;
  }

  // ---- detections -----------------------------------------------------------

  Future<Detection> add({
    required String model,
    required String sci,
    required String common,
    required double confidence,
    required DateTime at,
    DateTime? endAt,
    Session? session,
    double? windowSeconds,
    List<RankedScore> scores = const [],
    String source = 'auto',
    String? evidence,
    String? note,
    double? lat,
    double? lon,
  }) async {
    var x = session;
    if (x == null) {
      for (var i = sessions.length - 1; i >= 0; i--) {
        if (sessions[i].contains(at)) {
          x = sessions[i];
          break;
        }
      }
    }
    final d = Detection(
        id: _nextId++,
        sessionUuid: x?.uuid,
        model: model,
        sci: sci,
        common: common,
        confidence: confidence,
        at: at,
        endAt: endAt,
        windowSeconds: windowSeconds,
        scores: scores,
        source: source,
        evidence: evidence,
        note: note,
        lat: lat,
        lon: lon);
    all.add(d);
    // Heard with no session open (shouldn't happen): give it one.
    if (x == null) {
      x = await startSession(at: at);
      d.sessionUuid = x.uuid;
      await endSession(x, at: at, reason: 'manual');
    } else {
      _touch(x);
    }
    notifyListeners();
    return d;
  }

  /// Record a change to a detection already stored (a clip saved, a higher
  /// confidence on a repeated call, a review).
  Future<void> save(Detection d) async {
    final x = sessionOf(d);
    if (x != null) _touch(x);
    notifyListeners();
  }

  /// Update a detection's review status (`unreviewed`, `correct`, `wrong`,
  /// `unsure`), stamp [Detection.reviewedAt], optionally update its [note],
  /// [evidence], or [reviewedBy], persist, and reconcile [JournalStore].
  Future<void> setReview(
    Detection d,
    String reviewStatus, {
    String? note,
    String? evidence,
    String? reviewedBy,
  }) async {
    d.reviewStatus = reviewStatus;
    d.reviewedAt = DateTime.now();
    if (note != null) d.note = note.trim().isEmpty ? null : note.trim();
    if (evidence != null) d.evidence = evidence;
    if (reviewedBy != null) {
      d.reviewedBy = reviewedBy.trim().isEmpty ? null : reviewedBy.trim();
    }
    final x = sessionOf(d);
    if (x != null) _touch(x);
    notifyListeners();
    onReconcileJournal?.call();
  }

  /// Permanently delete a single detection (and its saved clip/spectrogram
  /// files), update or drop its owning session if empty, and reconcile
  /// [JournalStore].
  Future<void> deleteDetection(Detection d) async {
    final ses = sessionOf(d);
    final clipFile = d.hasClip ? clipFileOf(d) : null;
    final specFile = d.hasClip ? spectrogramFileOf(d) : null;
    all.removeWhere((x) => x.uuid == d.uuid);
    for (final f in [clipFile, specFile]) {
      if (f == null) continue;
      try {
        if (await f.exists()) await f.delete();
      } on FileSystemException {
        // Best-effort cleanup of local clip/spectrogram files.
      }
    }
    if (ses != null && !ses.live && inSession(ses).isEmpty) {
      await deleteSession(ses);
      return;
    }
    if (ses != null) _touch(ses);
    await flush();
    notifyListeners();
    onReconcileJournal?.call();
  }

  /// Permanently delete every detection of [sci] (and its saved clip/spectrogram
  /// files) from [ses] only, dropping [ses] if it becomes empty and isn't live,
  /// and reconciling [JournalStore]. Returns the number of detections removed.
  Future<int> deleteSpeciesFromSession(Session ses, String sci) async {
    final victims = inSession(ses).where((d) => d.sci == sci).toList();
    if (victims.isEmpty) return 0;
    final victimUuids = {for (final d in victims) d.uuid};
    final files = <File>[
      for (final d in victims)
        if (d.hasClip) ...[clipFileOf(d), spectrogramFileOf(d)],
    ];
    all.removeWhere((x) => victimUuids.contains(x.uuid));
    for (final f in files) {
      try {
        if (await f.exists()) await f.delete();
      } on FileSystemException {
        // Best-effort cleanup of local clip/spectrogram files.
      }
    }
    if (!ses.live && inSession(ses).isEmpty) {
      await deleteSession(ses);
      return victims.length;
    }
    _touch(ses);
    await flush();
    notifyListeners();
    onReconcileJournal?.call();
    return victims.length;
  }

  /// Where a detection's clip and spectrogram go, inside its session folder.
  File clipFileOf(Detection d) => _fileOfDetection(d, d.clipPath);
  File spectrogramFileOf(Detection d) => _fileOfDetection(d, d.spectrogramPath);

  File clipFile(int id) {
    final d = byId(id);
    if (d == null) return File('${sessionsDir.path}/missing/$id');
    return clipFileOf(d);
  }

  File spectrogramFile(int id) {
    final d = byId(id);
    if (d == null) return File('${sessionsDir.path}/missing/$id');
    return spectrogramFileOf(d);
  }

  File _fileOfDetection(Detection d, String relPath) {
    final x = sessionOf(d);
    if (x == null) return File('${sessionsDir.path}/missing/${d.uuid}');
    final f = File('${dirOf(x).path}/$relPath');
    f.parent.createSync(recursive: true);
    return f;
  }

  Detection? byId(int id) {
    for (var i = all.length - 1; i >= 0; i--) {
      if (all[i].id == id) return all[i];
    }
    return null;
  }

  /// What the plate draws: one model's detections, or every model's, from
  /// one session when given.
  List<Detection> forPlate(String plateModel, {Session? session}) {
    if (session != null) {
      final inSes = inSession(session);
      if (plateModel == 'all') return inSes;
      final hasPlateModel = inSes.any((d) => d.model == plateModel) ||
          session.models.any((m) => m['id'] == plateModel);
      // If the active plateModel was not running in this session (e.g. a walk
      // synced from another device that used different models), fall back to
      // all session detections so manual sightings don't hide acoustic detections.
      if (hasPlateModel) {
        return inSes.where((d) => d.model == plateModel || d.source == 'manual').toList();
      }
      return inSes;
    }
    if (plateModel == 'all') return List<Detection>.of(all);
    if (sessions.isEmpty) {
      return all.where((d) => d.model == plateModel || d.source == 'manual').toList();
    }
    final byUuid = {for (final s in sessions) s.uuid: s};
    final sesHasModel = <String, bool>{
      for (final s in sessions) s.uuid: s.models.any((m) => m['id'] == plateModel),
    };
    for (final d in all) {
      if (d.model == plateModel && d.sessionUuid != null) {
        sesHasModel[d.sessionUuid!] = true;
      }
    }
    return all.where((d) {
      if (d.model == plateModel || d.source == 'manual') return true;
      Session? ses = d.sessionUuid != null ? byUuid[d.sessionUuid!] : null;
      if (ses == null) {
        for (final s in sessions) {
          if (s.contains(d.at)) {
            ses = s;
            break;
          }
        }
      }
      if (ses != null) return !(sesHasModel[ses.uuid] ?? false);
      return false;
    }).toList();
  }

  /// Disk used by recordings and spectrograms.
  Future<int> clipBytes() async {
    var n = 0;
    await for (final e in sessionsDir.list(recursive: true)) {
      if (e is File &&
          (e.path.endsWith('.wav') || e.path.endsWith('.m4a') || e.path.endsWith('.bmp'))) {
        n += await e.length();
      }
    }
    return n;
  }

  /// Number of saved WAV clips that can be compressed to AAC.
  Future<int> wavClipCount() async {
    var n = 0;
    for (final d in all) {
      if (d.hasClip && d.clipExt == 'wav' && await clipFileOf(d).exists()) {
        n++;
      }
    }
    return n;
  }

  /// Convert all existing WAV recordings to compressed AAC (.m4a) using
  /// [encode] (which takes inputPath and outputPath and returns true on
  /// success). Updates detections.jsonl and deletes the WAV only after
  /// encoding succeeds.
  Future<({int converted, int failed, int savedBytes})> batchConvertWavToAac(
    Future<bool> Function(String wavPath, String m4aPath) encode, {
    void Function(int done, int total)? onProgress,
  }) async {
    final targets = <Detection>[];
    for (final d in all) {
      if (d.hasClip && d.clipExt == 'wav' && await clipFileOf(d).exists()) {
        targets.add(d);
      }
    }
    var converted = 0, failed = 0, savedBytes = 0;
    for (var i = 0; i < targets.length; i++) {
      final d = targets[i];
      final wavFile = clipFileOf(d);
      if (!await wavFile.exists()) continue;
      final wavSize = await wavFile.length();
      final m4aPath = wavFile.path.replaceFirst(RegExp(r'\.wav$'), '.m4a');
      final ok = await encode(wavFile.path, m4aPath);
      final m4aFile = File(m4aPath);
      if (ok && await m4aFile.exists() && await m4aFile.length() > 0) {
        final m4aSize = await m4aFile.length();
        savedBytes += max(0, wavSize - m4aSize);
        d.clipExt = 'm4a';
        final ses = sessionOf(d);
        if (ses != null) _dirty.add(ses);
        try {
          await wavFile.delete();
        } catch (e) {
          debugPrint('batchConvert delete ${wavFile.path}: $e');
        }
        converted++;
      } else {
        failed++;
      }
      onProgress?.call(i + 1, targets.length);
    }
    await flush();
    notifyListeners();
    return (converted: converted, failed: failed, savedBytes: savedBytes);
  }

  /// Re-read all session folders from disk (e.g. after iCloud sync pulls in
  /// sessions recorded on another device).
  Future<void> reload() async {
    await flush();
    final keepSelected = _selectedUuid;
    sessions.clear();
    all.clear();
    _nextId = 1;
    _nextSessionId = 1;
    await _load();
    sessions.sort((a, b) => a.start.compareTo(b.start));
    all.sort((a, b) => a.at.compareTo(b.at));
    if (keepSelected != null && sessions.any((x) => x.uuid == keepSelected)) {
      _selectedUuid = keepSelected;
    } else {
      _selectedUuid = null;
    }
    notifyListeners();
  }

  /// Forget everything except a session still listening (which is emptied).
  Future<void> clear() async {
    await flush();
    for (final x in sessions.where((x) => !x.live).toList()) {
      final folder = x.folder;
      if (folder != null && folder.isNotEmpty) {
        deletedFolders[folder] = _utc(DateTime.now());
      }
      final dir = dirOf(x);
      if (await dir.exists()) await dir.delete(recursive: true);
      sessions.remove(x);
    }
    if (deletedFolders.isNotEmpty) await _saveTombstones();
    all.clear();
    _selectedUuid = null;
    for (final x in sessions) {
      final dir = dirOf(x);
      for (final sub in ['audio', 'spectrograms']) {
        final d = Directory('${dir.path}/$sub');
        if (await d.exists()) await d.delete(recursive: true);
      }
      await _write(x);
    }
    notifyListeners();
  }

  @override
  void dispose() {
    unawaited(flush());
    super.dispose();
  }
}
