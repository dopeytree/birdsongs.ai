import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../engine/taxonomy_canonicalizer.dart';
import 'reference_audio.dart';

/// Reads `assets/audio/slot1/manifest.json` so species with curated bundled
/// Slot 1 vocalisations play offline without network calls and trigger synced
/// animated plate playback.
class BundledSlot1Audio {
  BundledSlot1Audio._();

  static final BundledSlot1Audio instance = BundledSlot1Audio._();

  /// Empty instance for tests that isolate SQLite/network lookups without assets.
  @visibleForTesting
  factory BundledSlot1Audio.none() => BundledSlot1Audio._().._loaded = true;

  @visibleForTesting
  factory BundledSlot1Audio.fromManifestJson(String rawJson) {
    final inst = BundledSlot1Audio._();
    inst.loadFromJson(rawJson);
    return inst;
  }

  Future<void>? _loadFuture;
  bool _loaded = false;
  final Map<String, ({String slug, ReferenceClip clip})> _bySlug = {};

  static String? slugForSci(String sci) {
    final slug = sci.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '-');
    return slug.isEmpty ? null : slug;
  }

  /// Extracts `<slug>` from a bundled URL (`asset:assets/audio/slot1/<slug>.m4a`).
  static String? slugFromUrl(String url) {
    final m = RegExp(
      r'^asset:assets/audio/slot1/([a-z0-9-]+)\.m4a$',
      caseSensitive: false,
    ).firstMatch(url.trim());
    return m?.group(1)?.toLowerCase();
  }

  Future<void> ensureLoaded() => _loadFuture ??= _load();

  Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final raw = await rootBundle.loadString('assets/audio/slot1/manifest.json');
      loadFromJson(raw);
    } catch (e) {
      debugPrint('bundled slot1 audio: $e');
    }
  }

  @visibleForTesting
  void loadFromJson(String rawJson) {
    _bySlug.clear();
    _loaded = true;
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map<String, dynamic>) return;
    final species = decoded['species'];
    if (species is! Map) return;
    for (final entry in species.entries) {
      final slug = entry.key.toString().trim().toLowerCase();
      final val = entry.value;
      if (slug.isEmpty || val is! Map) continue;
      final m = val.cast<String, dynamic>();
      final asset = m['asset'] as String?;
      final url = (m['url'] as String?) ?? (asset != null ? 'asset:$asset' : null);
      if (url == null || url.isEmpty) continue;
      final isBundledAsset = url.startsWith('asset:');
      final qa = (m['qa_score'] as num?)?.round() ?? 100;
      _bySlug[slug] = (
        slug: slug,
        clip: ReferenceClip(
          url: url,
          label: (m['label'] as String?) ?? 'Song',
          source: (m['source'] as String?) ?? 'Xeno-canto',
          recordist: (m['recordist'] as String?) ?? '',
          location: (m['location'] as String?) ?? '',
          license: (m['license'] as String?) ?? '',
          pageUrl: m['page_url'] as String?,
          qualityScore: 200 + qa,
          startSec: isBundledAsset ? null : (m['start_sec'] as num?)?.toDouble(),
          endSec: isBundledAsset ? null : (m['end_sec'] as num?)?.toDouble(),
        ),
      );
    }
  }

  ReferenceClip? clipFor(String sci) {
    final direct = slugForSci(sci);
    if (direct != null) {
      final hit = _bySlug[direct]?.clip;
      if (hit != null) return hit;
    }
    final canon = TaxonomyCanonicalizer.canonical(sci);
    if (canon != sci) {
      final cslug = slugForSci(canon);
      if (cslug != null) {
        final hit = _bySlug[cslug]?.clip;
        if (hit != null) return hit;
      }
    }
    final fugSlug = TaxonomyCanonicalizer.fuglerammeSlug(sci);
    if (fugSlug != null) {
      final hit = _bySlug[fugSlug]?.clip;
      if (hit != null) return hit;
    }
    return null;
  }
}
