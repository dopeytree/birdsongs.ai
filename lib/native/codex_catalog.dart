import 'dart:io';

import 'package:flutter/foundation.dart';

import '../engine/labels.dart';
import '../engine/model_catalog.dart';
import '../engine/model_manager.dart';
import '../store/detection_store.dart';

/// One species entry in the full Codex database.
class CodexSpecies {
  const CodexSpecies({
    required this.sci,
    required this.common,
    this.heardCount = 0,
    this.lastHeard,
  });

  final String sci;
  final String common;

  /// Total times heard locally across all sessions (0 if never heard yet).
  final int heardCount;
  final DateTime? lastHeard;

  bool get heard => heardCount > 0;
}

/// Loads the complete species database for the Codex (~10,000+ animal species)
/// from installed model labels, the shared BirdNET+ 10K labels file, and any
/// species the user has already heard locally or on a station.
class CodexCatalog {
  /// Builds the deduplicated species list from [models], [store], and optional
  /// extra species (e.g. from an active remote station).
  ///
  /// When no local label files exist yet (brand-new install before downloading
  /// a model), optionally fetches just the tiny 586 KB [sharedNames] CSV so
  /// the Codex is immediately populated.
  static Future<List<CodexSpecies>> load({
    required ModelManager models,
    required DetectionStore store,
    Iterable<({String sci, String common, int count, DateTime? last})> extra = const [],
    bool allowDownloadLabels = true,
  }) async {
    final bySci = <String, ({String common, int heard, DateTime? last})>{};

    void addLabel(String sci, String common) {
      final s = sci.trim();
      final c = common.trim();
      if (s.isEmpty) return;
      final prev = bySci[s];
      if (prev == null) {
        bySci[s] = (common: c.isEmpty ? s : c, heard: 0, last: null);
      } else if ((prev.common == s || prev.common.isEmpty) && c.isNotEmpty && c != s) {
        bySci[s] = (common: c, heard: prev.heard, last: prev.last);
      }
    }

    // 1. Read any installed label files, preferring the richest 10K label set first.
    final candidateFiles = <File>[
      models.fileFor(sharedNames),
      models.fileFor(geomodel.labels),
      for (final spec in catalog) models.fileFor(spec.labels),
    ];
    var loadedAnyLabels = false;
    final seenPaths = <String>{};
    for (final file in candidateFiles) {
      if (!seenPaths.add(file.path)) continue;
      if (!await file.exists()) continue;
      try {
        final labels = parseLabels(await file.readAsString());
        for (final l in labels) {
          if (!l.animal) continue;
          addLabel(l.sci, l.common);
        }
        if (labels.isNotEmpty) loadedAnyLabels = true;
      } catch (e) {
        debugPrint('codex labels ${file.path}: $e');
      }
    }

    // 2. If no label files exist on disk yet, fetch only the 586 KB sharedNames CSV.
    if (!loadedAnyLabels && allowDownloadLabels) {
      final target = models.fileFor(sharedNames);
      final ok = await _downloadSharedLabels(target);
      if (ok && await target.exists()) {
        try {
          for (final l in parseLabels(await target.readAsString())) {
            if (!l.animal) continue;
            addLabel(l.sci, l.common);
          }
        } catch (e) {
          debugPrint('codex downloaded labels: $e');
        }
      }
    }

    // 3. Overlay user's own local detections (counts + latest timestamp).
    for (final d in store.all) {
      final s = d.sci.trim();
      if (s.isEmpty) continue;
      final prev = bySci[s];
      final common = (prev != null && prev.common != s) ? prev.common : d.common;
      final last = prev?.last == null || d.at.isAfter(prev!.last!) ? d.at : prev.last;
      bySci[s] = (common: common, heard: (prev?.heard ?? 0) + 1, last: last);
    }

    // 4. Include any extra species (e.g. currently viewed remote station).
    for (final r in extra) {
      final s = r.sci.trim();
      if (s.isEmpty) continue;
      final prev = bySci[s];
      if (prev == null) {
        bySci[s] = (common: r.common, heard: 0, last: r.last);
      } else if (prev.common == s && r.common.isNotEmpty && r.common != s) {
        bySci[s] = (common: r.common, heard: prev.heard, last: prev.last);
      }
    }

    final list = [
      for (final e in bySci.entries)
        CodexSpecies(
          sci: e.key,
          common: e.value.common,
          heardCount: e.value.heard,
          lastHeard: e.value.last,
        ),
    ];
    list.sort((a, b) => a.common.toLowerCase().compareTo(b.common.toLowerCase()));
    return list;
  }

  static Future<bool> _downloadSharedLabels(File target) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      await target.parent.create(recursive: true);
      final req = await client.getUrl(Uri.parse(sharedNames.url));
      req.headers.set(HttpHeaders.userAgentHeader, 'BirdsongApp/0.1 (https://github.com/dopeytree/birdsongs.ai)');
      final res = await req.close().timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) return false;
      final part = File('${target.path}.part');
      final sink = part.openWrite();
      await res.pipe(sink);
      await part.rename(target.path);
      return true;
    } catch (e) {
      debugPrint('codex fetch sharedNames: $e');
      return false;
    } finally {
      client.close();
    }
  }
}
