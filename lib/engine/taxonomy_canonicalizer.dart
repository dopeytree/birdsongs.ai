/// Canonicalizes legacy scientific names across BirdNET model revisions
/// (e.g. BirdNET V2.4 → BirdNET+ V3.0) so lifetime species lists, lifer alerts,
/// and vintage plate lookups agree on one canonical name per species.
class TaxonomyCanonicalizer {
  const TaxonomyCanonicalizer._();

  /// Current BirdNET+ V3.0 scientific name → legacy/Fugleramme scientific name.
  static const Map<String, String> v3ToLegacy = {
    'Schoeniclus schoeniclus': 'Emberiza schoeniclus',
    'Schoeniclus pusillus': 'Emberiza pusilla',
    'Schoeniclus rusticus': 'Emberiza rustica',
    'Schoeniclus aureolus': 'Emberiza aureola',
    'Granativora melanocephala': 'Emberiza melanocephala',
    'Nannus troglodytes': 'Troglodytes troglodytes',
    'Setophaga aestiva': 'Setophaga petechia',
    'Icterus bullockiorum': 'Icterus bullockii',
    'Acanthis flammea': 'Acanthis cabaret',
    'Acanthis hornemanni': 'Acanthis flammea',
    'Curruca curruca': 'Sylvia curruca',
    'Curruca communis': 'Sylvia communis',
    'Curruca nisoria': 'Sylvia nisoria',
    'Curruca melanocephala': 'Sylvia melanocephala',
    'Curruca hortensis': 'Sylvia hortensis',
    'Curruca cantillans': 'Sylvia cantillans',
    'Curruca undata': 'Sylvia undata',
    'Curruca sarda': 'Sylvia sarda',
    'Curruca conspicillata': 'Sylvia conspicillata',
    'Curruca ruppeli': 'Sylvia ruppeli',
  };

  /// Legacy scientific name → current BirdNET+ V3.0 canonical scientific name.
  /// Note: `Acanthis flammea` is intentionally not remapped to `hornemanni`
  /// because `Acanthis flammea` itself is a valid current V3.0 species name.
  static const Map<String, String> legacyToCanonical = {
    'Emberiza schoeniclus': 'Schoeniclus schoeniclus',
    'Emberiza pusilla': 'Schoeniclus pusillus',
    'Emberiza rustica': 'Schoeniclus rusticus',
    'Emberiza aureola': 'Schoeniclus aureolus',
    'Emberiza melanocephala': 'Granativora melanocephala',
    'Troglodytes troglodytes': 'Nannus troglodytes',
    'Setophaga petechia': 'Setophaga aestiva',
    'Icterus bullockii': 'Icterus bullockiorum',
    'Acanthis cabaret': 'Acanthis flammea',
    'Sylvia curruca': 'Curruca curruca',
    'Sylvia communis': 'Curruca communis',
    'Sylvia nisoria': 'Curruca nisoria',
    'Sylvia melanocephala': 'Curruca melanocephala',
    'Sylvia hortensis': 'Curruca hortensis',
    'Sylvia cantillans': 'Curruca cantillans',
    'Sylvia undata': 'Curruca undata',
    'Sylvia sarda': 'Curruca sarda',
    'Sylvia conspicillata': 'Curruca conspicillata',
    'Sylvia ruppeli': 'Curruca ruppeli',
  };

  /// Returns the canonical scientific name for [sci], collapsing known legacy
  /// synonyms into their current BirdNET+ V3.0 name. Unknown names pass
  /// through trimmed unchanged.
  static String canonical(String sci) {
    final trimmed = sci.trim();
    if (trimmed.isEmpty) return '';
    return legacyToCanonical[trimmed] ?? trimmed;
  }

  /// Fugleramme asset slug (`genus-species`) for a V3.0 renamed species, or
  /// `null` if [sci] is not in [v3ToLegacy].
  static String? fuglerammeSlug(String sci) {
    final legacy = v3ToLegacy[sci.trim()];
    if (legacy == null) return null;
    return legacy.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-|-$'), '');
  }
}
