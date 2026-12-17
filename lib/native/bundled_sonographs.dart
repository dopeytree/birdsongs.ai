import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../engine/taxonomy_canonicalizer.dart';

/// Reads `assets/sonographs/uk/manifest.json` so all curated UK species load
/// pre-rendered 2K (`2048x640`, `0-15 kHz`) white-on-black sonographs offline
/// without audio decoding or FFT latency.
class BundledSonographs {
  BundledSonographs._();

  static final BundledSonographs instance = BundledSonographs._();

  @visibleForTesting
  factory BundledSonographs.none() => BundledSonographs._().._loaded = true;

  @visibleForTesting
  factory BundledSonographs.fromManifestJson(String rawJson) {
    final inst = BundledSonographs._();
    inst.loadFromJson(rawJson);
    return inst;
  }

  Future<void>? _loadFuture;
  bool _loaded = false;
  final Map<String, String> _bySlug = {};

  static String? slugForSci(String sci) {
    final slug = sci.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '-');
    return slug.isEmpty ? null : slug;
  }

  /// Ordered candidate slugs (direct, BirdNET canonical, Fugleramme legacy).
  static List<String> candidateSlugsFor(String sci) {
    final out = <String>[];
    void add(String? s) {
      if (s != null && s.isNotEmpty && !out.contains(s)) out.add(s);
    }

    add(slugForSci(sci));
    final canon = TaxonomyCanonicalizer.canonical(sci);
    if (canon != sci) add(slugForSci(canon));
    add(TaxonomyCanonicalizer.fuglerammeSlug(sci));
    return out;
  }

  Future<void> ensureLoaded() => _loadFuture ??= _load();

  Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final raw = await rootBundle.loadString('assets/sonographs/uk/manifest.json');
      loadFromJson(raw);
    } catch (e) {
      debugPrint('bundled sonographs: $e');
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
      final assetPath = entry.value;
      if (slug.isEmpty || assetPath is! String || assetPath.isEmpty) continue;
      _bySlug[slug] = assetPath;
    }
  }

  ({String slug, String assetPath})? entryFor(String sci) {
    for (final slug in candidateSlugsFor(sci)) {
      final hit = _bySlug[slug];
      if (hit != null) return (slug: slug, assetPath: hit);
    }
    return null;
  }
}
