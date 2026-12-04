import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Verdict recorded by the user/curator for an image, audio clip, or fact.
enum CurationVerdict {
  correct('correct'),
  wrong('wrong');

  const CurationVerdict(this.key);
  final String key;

  static CurationVerdict? parse(Object? raw) {
    if (raw == 'correct') return CurationVerdict.correct;
    if (raw == 'wrong') return CurationVerdict.wrong;
    return null;
  }
}

/// One timestamped audit event in the Codex curation ledger, designed so the
/// full curation history can be exported to feed our offline `codex.sqlite`
/// builder and future embeddings/training datasets.
class CurationEvent {
  const CurationEvent({
    required this.at,
    required this.sci,
    required this.kind,
    required this.target,
    required this.verdict,
    this.note,
  });

  final DateTime at;
  final String sci;

  /// `'image'`, `'audio'`, `'fact'`, `'edit'`
  final String kind;

  /// URL, field name, or `'plate'`
  final String target;

  /// `'correct'`, `'wrong'`, `'edited'`, `'preferred'`
  final String verdict;
  final String? note;

  Map<String, dynamic> toJson() => {
        'at': at.toUtc().toIso8601String(),
        'sci': sci,
        'kind': kind,
        'target': target,
        'verdict': verdict,
        if (note != null && note!.isNotEmpty) 'note': note,
      };

  static CurationEvent? fromJson(Map<String, dynamic> j) {
    final sci = j['sci'];
    final kind = j['kind'];
    final target = j['target'];
    final verdict = j['verdict'];
    final at = DateTime.tryParse('${j['at'] ?? ''}');
    if (sci is! String || kind is! String || target is! String || verdict is! String || at == null) {
      return null;
    }
    return CurationEvent(
      at: at,
      sci: sci,
      kind: kind,
      target: target,
      verdict: verdict,
      note: j['note'] is String ? j['note'] as String : null,
    );
  }
}

/// Human-curated data, overrides, and image/audio verdicts for one species.
class SpeciesCuration {
  const SpeciesCuration({
    required this.sci,
    required this.updatedAt,
    this.commonOverride,
    this.familyOverride,
    this.regionOverride,
    this.wingspanCmOverride,
    this.massGramsOverride,
    this.blurbOverride,
    this.notes,
    this.addedTags = const {},
    this.removedTags = const {},
    this.imageVerdicts = const {},
    this.preferredImageUrl,
    this.customImageUrls = const [],
    this.audioVerdicts = const {},
    this.fieldVerdicts = const {},
  });

  final String sci;
  final DateTime updatedAt;
  final String? commonOverride;
  final String? familyOverride;
  final String? regionOverride;
  final double? wingspanCmOverride;
  final double? massGramsOverride;
  final String? blurbOverride;
  final String? notes;
  final Set<String> addedTags;
  final Set<String> removedTags;

  /// Plate image URL -> `'correct'` | `'wrong'`.
  final Map<String, String> imageVerdicts;
  final String? preferredImageUrl;
  final List<String> customImageUrls;

  /// Reference audio URL -> `'correct'` | `'wrong'`.
  final Map<String, String> audioVerdicts;

  /// Fact section (`'overall'`, `'blurb'`, `'traits'`, `'tags'`) -> `'correct'` | `'wrong'`.
  final Map<String, String> fieldVerdicts;

  bool get isEmpty =>
      (commonOverride == null || commonOverride!.isEmpty) &&
      (familyOverride == null || familyOverride!.isEmpty) &&
      (regionOverride == null || regionOverride!.isEmpty) &&
      wingspanCmOverride == null &&
      massGramsOverride == null &&
      (blurbOverride == null || blurbOverride!.isEmpty) &&
      (notes == null || notes!.isEmpty) &&
      addedTags.isEmpty &&
      removedTags.isEmpty &&
      imageVerdicts.isEmpty &&
      (preferredImageUrl == null || preferredImageUrl!.isEmpty) &&
      customImageUrls.isEmpty &&
      audioVerdicts.isEmpty &&
      fieldVerdicts.isEmpty;

  bool get hasVerified =>
      fieldVerdicts.values.contains('correct') || imageVerdicts.values.contains('correct');

  bool get hasFlagged =>
      fieldVerdicts.values.contains('wrong') ||
      imageVerdicts.values.contains('wrong') ||
      audioVerdicts.values.contains('wrong');

  SpeciesCuration copyWith({
    DateTime? updatedAt,
    String? commonOverride,
    bool clearCommon = false,
    String? familyOverride,
    bool clearFamily = false,
    String? regionOverride,
    bool clearRegion = false,
    double? wingspanCmOverride,
    bool clearWingspan = false,
    double? massGramsOverride,
    bool clearMass = false,
    String? blurbOverride,
    bool clearBlurb = false,
    String? notes,
    bool clearNotes = false,
    Set<String>? addedTags,
    Set<String>? removedTags,
    Map<String, String>? imageVerdicts,
    String? preferredImageUrl,
    bool clearPreferredImage = false,
    List<String>? customImageUrls,
    Map<String, String>? audioVerdicts,
    Map<String, String>? fieldVerdicts,
  }) {
    return SpeciesCuration(
      sci: sci,
      updatedAt: updatedAt ?? DateTime.now().toUtc(),
      commonOverride: clearCommon ? null : (commonOverride ?? this.commonOverride),
      familyOverride: clearFamily ? null : (familyOverride ?? this.familyOverride),
      regionOverride: clearRegion ? null : (regionOverride ?? this.regionOverride),
      wingspanCmOverride: clearWingspan ? null : (wingspanCmOverride ?? this.wingspanCmOverride),
      massGramsOverride: clearMass ? null : (massGramsOverride ?? this.massGramsOverride),
      blurbOverride: clearBlurb ? null : (blurbOverride ?? this.blurbOverride),
      notes: clearNotes ? null : (notes ?? this.notes),
      addedTags: addedTags ?? this.addedTags,
      removedTags: removedTags ?? this.removedTags,
      imageVerdicts: imageVerdicts ?? this.imageVerdicts,
      preferredImageUrl: clearPreferredImage ? null : (preferredImageUrl ?? this.preferredImageUrl),
      customImageUrls: customImageUrls ?? this.customImageUrls,
      audioVerdicts: audioVerdicts ?? this.audioVerdicts,
      fieldVerdicts: fieldVerdicts ?? this.fieldVerdicts,
    );
  }

  Map<String, dynamic> toJson() => {
        'sci': sci,
        'updatedAt': updatedAt.toUtc().toIso8601String(),
        if (commonOverride != null) 'commonOverride': commonOverride,
        if (familyOverride != null) 'familyOverride': familyOverride,
        if (regionOverride != null) 'regionOverride': regionOverride,
        if (wingspanCmOverride != null) 'wingspanCmOverride': wingspanCmOverride,
        if (massGramsOverride != null) 'massGramsOverride': massGramsOverride,
        if (blurbOverride != null) 'blurbOverride': blurbOverride,
        if (notes != null) 'notes': notes,
        if (addedTags.isNotEmpty) 'addedTags': addedTags.toList()..sort(),
        if (removedTags.isNotEmpty) 'removedTags': removedTags.toList()..sort(),
        if (imageVerdicts.isNotEmpty) 'imageVerdicts': imageVerdicts,
        if (preferredImageUrl != null) 'preferredImageUrl': preferredImageUrl,
        if (customImageUrls.isNotEmpty) 'customImageUrls': customImageUrls,
        if (audioVerdicts.isNotEmpty) 'audioVerdicts': audioVerdicts,
        if (fieldVerdicts.isNotEmpty) 'fieldVerdicts': fieldVerdicts,
      };

  static SpeciesCuration? fromJson(String sci, Map<String, dynamic> j) {
    final updatedAt = DateTime.tryParse('${j['updatedAt'] ?? ''}') ?? DateTime.fromMillisecondsSinceEpoch(0);
    Map<String, String> strMap(Object? raw) {
      if (raw is! Map) return const {};
      return {
        for (final e in raw.entries)
          if (e.key is String && e.value is String) e.key as String: e.value as String,
      };
    }

    Set<String> strSet(Object? raw) {
      if (raw is! List) return const {};
      return {for (final x in raw) if (x is String && x.isNotEmpty) x};
    }

    List<String> strList(Object? raw) {
      if (raw is! List) return const [];
      return [for (final x in raw) if (x is String && x.isNotEmpty) x];
    }

    return SpeciesCuration(
      sci: sci,
      updatedAt: updatedAt,
      commonOverride: j['commonOverride'] is String ? j['commonOverride'] as String : null,
      familyOverride: j['familyOverride'] is String ? j['familyOverride'] as String : null,
      regionOverride: j['regionOverride'] is String ? j['regionOverride'] as String : null,
      wingspanCmOverride: (j['wingspanCmOverride'] as num?)?.toDouble(),
      massGramsOverride: (j['massGramsOverride'] as num?)?.toDouble(),
      blurbOverride: j['blurbOverride'] is String ? j['blurbOverride'] as String : null,
      notes: j['notes'] is String ? j['notes'] as String : null,
      addedTags: strSet(j['addedTags']),
      removedTags: strSet(j['removedTags']),
      imageVerdicts: strMap(j['imageVerdicts']),
      preferredImageUrl: j['preferredImageUrl'] is String ? j['preferredImageUrl'] as String : null,
      customImageUrls: strList(j['customImageUrls']),
      audioVerdicts: strMap(j['audioVerdicts']),
      fieldVerdicts: strMap(j['fieldVerdicts']),
    );
  }
}

/// Persistent, iCloud-synced store for human-curated Codex corrections:
/// - Marking plate images Correct / Wrong (instantly blacklists wrong images like
///   mismatched Commons plates so they never appear again)
/// - Marking reference audio clips Correct / Wrong
/// - Editing & verifying species names, taxonomy, native range, wingspan, weight,
///   blurb, tags, and field notes
/// - Full timestamped curation event log exportable as JSON for offline DB/ML builds.
class CodexCurationStore extends ChangeNotifier {
  CodexCurationStore._(this._file);

  final File _file;
  final Map<String, SpeciesCuration> _bySci = {};
  final Map<String, String> _deletedSpecies = {};
  final List<CurationEvent> _events = [];
  Future<void> _saving = Future.value();

  /// True while applying a remote iCloud merge so sync does not bounce back.
  bool applyingRemoteSync = false;

  Future<void> get saved => _saving;

  static Future<CodexCurationStore> open(Directory dataDir) async {
    final store = CodexCurationStore._(File('${dataDir.path}/codex_curation.json'));
    await store._load();
    return store;
  }

  SpeciesCuration? of(String sci) => _bySci[sci];

  Iterable<SpeciesCuration> get all => _bySci.values;
  List<CurationEvent> get events => List.unmodifiable(_events);

  int get curatedCount => _bySci.length;
  int get deletedCount => _deletedSpecies.length;
  int get verifiedCount => _bySci.values.where((c) => c.hasVerified).length;
  int get rejectedImageCount =>
      _bySci.values.fold<int>(0, (n, c) => n + c.imageVerdicts.values.where((v) => v == 'wrong').length);

  /// Display common name with user override applied when present.
  String commonName(String sci, String fallback) {
    final ov = _bySci[sci]?.commonOverride?.trim();
    return (ov != null && ov.isNotEmpty) ? ov : fallback;
  }

  bool isImageRejected(String sci, String url) => _bySci[sci]?.imageVerdicts[url] == 'wrong';
  bool isImageVerified(String sci, String url) => _bySci[sci]?.imageVerdicts[url] == 'correct';
  CurationVerdict? imageVerdict(String sci, String url) =>
      CurationVerdict.parse(_bySci[sci]?.imageVerdicts[url]);

  bool isAudioRejected(String sci, String url) => _bySci[sci]?.audioVerdicts[url] == 'wrong';
  CurationVerdict? audioVerdict(String sci, String url) =>
      CurationVerdict.parse(_bySci[sci]?.audioVerdicts[url]);

  CurationVerdict? fieldVerdict(String sci, String field) =>
      CurationVerdict.parse(_bySci[sci]?.fieldVerdicts[field]);

  /// Marks an image URL as Correct or Wrong (or clears the verdict when null).
  void setImageVerdict(String sci, String url, CurationVerdict? verdict, {String? note}) {
    final cur = _bySci[sci] ?? SpeciesCuration(sci: sci, updatedAt: DateTime.now().toUtc());
    final map = Map<String, String>.from(cur.imageVerdicts);
    if (verdict == null) {
      map.remove(url);
    } else {
      map[url] = verdict.key;
    }
    var next = cur.copyWith(
      imageVerdicts: map,
      preferredImageUrl: verdict == CurationVerdict.correct ? url : null,
      clearPreferredImage: verdict == CurationVerdict.wrong && cur.preferredImageUrl == url,
    );
    _put(sci, next);
    if (verdict != null) {
      _record(CurationEvent(
        at: DateTime.now().toUtc(),
        sci: sci,
        kind: 'image',
        target: url,
        verdict: verdict.key,
        note: note,
      ));
    }
    _persist();
  }

  /// Adds a user-supplied custom plate image URL and marks it preferred/correct.
  void addCustomImageUrl(String sci, String url) {
    final u = url.trim();
    if (u.isEmpty) return;
    final cur = _bySci[sci] ?? SpeciesCuration(sci: sci, updatedAt: DateTime.now().toUtc());
    final urls = [if (!cur.customImageUrls.contains(u)) u, ...cur.customImageUrls];
    final verdicts = Map<String, String>.from(cur.imageVerdicts)..[u] = 'correct';
    _put(
      sci,
      cur.copyWith(
        customImageUrls: urls,
        imageVerdicts: verdicts,
        preferredImageUrl: u,
      ),
    );
    _record(CurationEvent(
      at: DateTime.now().toUtc(),
      sci: sci,
      kind: 'image',
      target: u,
      verdict: 'preferred',
      note: 'Custom image URL added',
    ));
    _persist();
  }

  /// Marks a reference audio clip URL as Correct or Wrong (or clears when null).
  void setAudioVerdict(String sci, String url, CurationVerdict? verdict, {String? note}) {
    final cur = _bySci[sci] ?? SpeciesCuration(sci: sci, updatedAt: DateTime.now().toUtc());
    final map = Map<String, String>.from(cur.audioVerdicts);
    if (verdict == null) {
      map.remove(url);
    } else {
      map[url] = verdict.key;
    }
    _put(sci, cur.copyWith(audioVerdicts: map));
    if (verdict != null) {
      _record(CurationEvent(
        at: DateTime.now().toUtc(),
        sci: sci,
        kind: 'audio',
        target: url,
        verdict: verdict.key,
        note: note,
      ));
    }
    _persist();
  }

  /// Marks a data field or overall entry (`'overall'`, `'blurb'`, `'traits'`) Correct or Wrong.
  void setFieldVerdict(String sci, String field, CurationVerdict? verdict, {String? note}) {
    final cur = _bySci[sci] ?? SpeciesCuration(sci: sci, updatedAt: DateTime.now().toUtc());
    final map = Map<String, String>.from(cur.fieldVerdicts);
    if (verdict == null) {
      map.remove(field);
    } else {
      map[field] = verdict.key;
    }
    _put(sci, cur.copyWith(fieldVerdicts: map));
    if (verdict != null) {
      _record(CurationEvent(
        at: DateTime.now().toUtc(),
        sci: sci,
        kind: 'fact',
        target: field,
        verdict: verdict.key,
        note: note,
      ));
    }
    _persist();
  }

  /// Saves edited metadata overrides for a species.
  void updateMetadata(
    String sci, {
    String? commonOverride,
    String? familyOverride,
    String? regionOverride,
    double? wingspanCmOverride,
    double? massGramsOverride,
    String? blurbOverride,
    String? notes,
    Set<String>? addedTags,
    Set<String>? removedTags,
  }) {
    final cur = _bySci[sci] ?? SpeciesCuration(sci: sci, updatedAt: DateTime.now().toUtc());
    String? clean(String? v) {
      final t = v?.trim();
      return (t == null || t.isEmpty) ? null : t;
    }

    final cCommon = clean(commonOverride);
    final cFamily = clean(familyOverride);
    final cRegion = clean(regionOverride);
    final cBlurb = clean(blurbOverride);
    final cNotes = clean(notes);

    final next = cur.copyWith(
      commonOverride: cCommon,
      clearCommon: cCommon == null,
      familyOverride: cFamily,
      clearFamily: cFamily == null,
      regionOverride: cRegion,
      clearRegion: cRegion == null,
      wingspanCmOverride: wingspanCmOverride,
      clearWingspan: wingspanCmOverride == null,
      massGramsOverride: massGramsOverride,
      clearMass: massGramsOverride == null,
      blurbOverride: cBlurb,
      clearBlurb: cBlurb == null,
      notes: cNotes,
      clearNotes: cNotes == null,
      addedTags: addedTags ?? cur.addedTags,
      removedTags: removedTags ?? cur.removedTags,
    );
    _put(sci, next);
    _record(CurationEvent(
      at: DateTime.now().toUtc(),
      sci: sci,
      kind: 'edit',
      target: 'metadata',
      verdict: 'edited',
      note: cNotes,
    ));
    _persist();
  }

  void _put(String sci, SpeciesCuration entry) {
    if (entry.isEmpty) {
      _bySci.remove(sci);
      _deletedSpecies[sci] = DateTime.now().toUtc().toIso8601String();
    } else {
      _deletedSpecies.remove(sci);
      _bySci[sci] = entry;
    }
  }

  void _record(CurationEvent event) {
    _events.add(event);
    if (_events.length > 2000) {
      _events.removeRange(0, _events.length - 2000);
    }
  }

  /// Exports the full curation ledger & overrides as formatted JSON for
  /// feeding into offline Codex SQLite / embeddings training builds.
  String exportJson() => const JsonEncoder.withIndent('  ').convert(toSyncJson());

  /// Bidirectionally syncs curation overrides and image/audio/fact verdicts
  /// with a self-hosted Codex server (`POST <baseUrl>/api/curation`).
  Future<({bool ok, String message})> syncWithCodexServer(String baseUrl) async {
    var base = baseUrl.trim();
    if (base.isEmpty) return (ok: false, message: 'No Codex server URL configured.');
    if (!base.startsWith('http://') && !base.startsWith('https://')) base = 'http://$base';
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final uri = Uri.parse('$base/api/curation');
      final req = await client.postUrl(uri);
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(toSyncJson()));
      final res = await req.close().timeout(const Duration(seconds: 12));
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode != 200) {
        return (ok: false, message: 'Codex server returned HTTP ${res.statusCode}.');
      }
      final decoded = jsonDecode(body);
      if (decoded is! Map) {
        return (ok: false, message: 'Unexpected response from Codex server.');
      }
      final merged = decoded['merged'];
      var pulled = false;
      if (merged is Map) {
        pulled = mergeFromSyncJson(Map<String, dynamic>.from(merged), fromICloud: false);
      }
      final updatedOnServer = (decoded['updated_species'] as num?)?.toInt() ?? 0;
      return (
        ok: true,
        message: 'Synced with Codex server ($curatedCount species locally'
            '${updatedOnServer > 0 ? ', $updatedOnServer pushed' : ''}'
            '${pulled ? ', updates pulled' : ''}).',
      );
    } catch (e) {
      return (ok: false, message: 'Could not reach Codex server: $e');
    } finally {
      client.close(force: true);
    }
  }

  Map<String, dynamic> toSyncJson() => {
        'version': 1,
        'species': {
          for (final e in _bySci.entries) e.key: e.value.toJson(),
        },
        if (_deletedSpecies.isNotEmpty) 'deletedSpecies': Map<String, String>.of(_deletedSpecies),
        'events': [for (final ev in _events) ev.toJson()],
      };

  /// Merges remote iCloud curation data per-species by `updatedAt` timestamp
  /// and unions audit events. Returns true when local state changed.
  bool mergeFromSyncJson(Map<String, dynamic> remote, {bool fromICloud = true}) {
    var changed = false;

    final rawDeleted = remote['deletedSpecies'];
    if (rawDeleted is Map) {
      for (final e in rawDeleted.entries) {
        if (e.key is! String || e.value is! String) continue;
        final sci = e.key as String;
        final delAt = DateTime.tryParse(e.value as String);
        if (delAt == null) continue;
        final prev = _deletedSpecies[sci];
        final prevAt = prev == null ? null : DateTime.tryParse(prev);
        if (prevAt == null || delAt.isAfter(prevAt)) {
          _deletedSpecies[sci] = delAt.toUtc().toIso8601String();
        }
        final cur = _bySci[sci];
        if (cur != null && !cur.updatedAt.isAfter(delAt)) {
          _bySci.remove(sci);
          changed = true;
        }
      }
    }

    final rawSpecies = remote['species'];
    if (rawSpecies is Map) {
      for (final e in rawSpecies.entries) {
        if (e.key is! String || e.value is! Map) continue;
        final sci = e.key as String;
        final inc = SpeciesCuration.fromJson(sci, Map<String, dynamic>.from(e.value as Map));
        if (inc == null || inc.isEmpty) continue;
        final delIso = _deletedSpecies[sci];
        final delAt = delIso == null ? null : DateTime.tryParse(delIso);
        if (delAt != null && !inc.updatedAt.isAfter(delAt)) {
          continue;
        }
        _deletedSpecies.remove(sci);
        final cur = _bySci[sci];
        if (cur == null) {
          _bySci[sci] = inc;
          changed = true;
          continue;
        }
        final incNewer = inc.updatedAt.isAfter(cur.updatedAt);
        // Union verdicts across devices regardless of which edited scalar notes last,
        // letting the newer timestamp win only on conflicting verdicts for the same URL.
        final mergedImages = incNewer
            ? <String, String>{...cur.imageVerdicts, ...inc.imageVerdicts}
            : <String, String>{...inc.imageVerdicts, ...cur.imageVerdicts};
        final mergedAudio = incNewer
            ? <String, String>{...cur.audioVerdicts, ...inc.audioVerdicts}
            : <String, String>{...inc.audioVerdicts, ...cur.audioVerdicts};
        final mergedCustom = <String>{...cur.customImageUrls, ...inc.customImageUrls}.toList();
        final base = incNewer ? inc : cur;
        final next = base.copyWith(
          updatedAt: incNewer ? inc.updatedAt : cur.updatedAt,
          imageVerdicts: mergedImages,
          audioVerdicts: mergedAudio,
          customImageUrls: mergedCustom,
        );
        if (jsonEncode(next.toJson()) != jsonEncode(cur.toJson())) {
          _bySci[sci] = next;
          changed = true;
        }
      }
    }
    final rawEvents = remote['events'];
    if (rawEvents is List) {
      final seen = {for (final ev in _events) '${ev.at.toIso8601String()}|${ev.sci}|${ev.kind}|${ev.target}|${ev.verdict}'};
      for (final x in rawEvents) {
        if (x is! Map) continue;
        final ev = CurationEvent.fromJson(Map<String, dynamic>.from(x));
        if (ev == null) continue;
        final sig = '${ev.at.toIso8601String()}|${ev.sci}|${ev.kind}|${ev.target}|${ev.verdict}';
        if (seen.add(sig)) {
          _events.add(ev);
          changed = true;
        }
      }
      if (changed) {
        _events.sort((a, b) => a.at.compareTo(b.at));
        if (_events.length > 2000) {
          _events.removeRange(0, _events.length - 2000);
        }
      }
    }
    if (changed) {
      if (fromICloud) applyingRemoteSync = true;
      _persist();
      applyingRemoteSync = false;
    }
    return changed;
  }

  Future<void> _load() async {
    try {
      if (!await _file.exists()) return;
      final decoded = jsonDecode(await _file.readAsString());
      if (decoded is! Map) return;
      final sp = decoded['species'];
      if (sp is Map) {
        for (final e in sp.entries) {
          if (e.key is String && e.value is Map) {
            final parsed = SpeciesCuration.fromJson(e.key as String, Map<String, dynamic>.from(e.value as Map));
            if (parsed != null && !parsed.isEmpty) _bySci[e.key as String] = parsed;
          }
        }
      }
      final del = decoded['deletedSpecies'];
      if (del is Map) {
        for (final e in del.entries) {
          if (e.key is! String || e.value is! String) continue;
          final sci = e.key as String;
          final delAt = DateTime.tryParse(e.value as String);
          if (delAt == null) continue;
          final cur = _bySci[sci];
          if (cur == null || !cur.updatedAt.isAfter(delAt)) {
            _bySci.remove(sci);
            _deletedSpecies[sci] = delAt.toUtc().toIso8601String();
          }
        }
      }
      final evs = decoded['events'];
      if (evs is List) {
        for (final x in evs) {
          if (x is Map) {
            final parsed = CurationEvent.fromJson(Map<String, dynamic>.from(x));
            if (parsed != null) _events.add(parsed);
          }
        }
      }
    } catch (e) {
      debugPrint('codex curation load: $e');
    }
  }

  void _persist() {
    notifyListeners();
    final payload = exportJson();
    _saving = _saving.then((_) async {
      try {
        await _file.parent.create(recursive: true);
        final tmp = File('${_file.path}.pending');
        await tmp.writeAsString(payload, flush: true);
        await tmp.rename(_file.path);
      } catch (e) {
        debugPrint('codex curation save: $e');
      }
    });
  }
}
