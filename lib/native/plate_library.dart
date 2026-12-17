import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../engine/taxonomy_canonicalizer.dart';
import '../store/codex_curation.dart';
import 'cutout.dart';
import 'species_traits.dart';

/// A picture that could stand for a species: where it is, not yet fetched.
class PlateCandidate {
  const PlateCandidate(this.url, {required this.ready, required this.credit, this.page});

  final String url;

  /// A transparent cut-out, drawn as it is. Otherwise a plate still on its
  /// paper, which the screen tints into the page (multiply with the paper).
  final bool ready;
  final String credit;

  /// Where the picture is described, for the card's credit.
  final String? page;

  Map<String, dynamic> toJson() => {'url': url, 'ready': ready, 'credit': credit, if (page != null) 'page': page};

  static PlateCandidate fromJson(Map<String, dynamic> j) => PlateCandidate(j['url'] as String,
      ready: j['ready'] == true, credit: (j['credit'] as String?) ?? '', page: j['page'] as String?);
}

/// What is done to a plate that is still on its paper.
enum PlateStyle {
  /// The bird is lifted off the page on this device, as the web plate does.
  cutout('Cut out'),

  /// The whole plate, multiplied with the page's paper colour.
  tint('Tinted'),

  /// The whole plate, untouched.
  plain('As it comes');

  const PlateStyle(this.label);
  final String label;

  static PlateStyle named(String? name) =>
      values.firstWhere((v) => v.name == name, orElse: () => PlateStyle.cutout);
}

/// A picture of one species, on this device.
class PlateArt {
  const PlateArt(
    this.file,
    this.from,
    this.aspect, {
    this.tint = false,
    this.cut = false,
    this.animatedFile,
    this.syncSlug,
  });

  final File file;
  final PlateCandidate from;

  /// Width over height, for the collage.
  final double aspect;

  /// Draw it multiplied with the paper colour.
  final bool tint;

  /// [file] is the figure cut out of the plate on this device.
  final bool cut;

  /// Optional bundled animated WebP for this species (the normal still plate
  /// stays in [file]).
  final File? animatedFile;

  /// Species slug (e.g. `'strix-aluco'`) matched against [PlateAnimationSync].
  final String? syncSlug;

  PlateArt withAnimated(File? animated, {String? syncSlug}) => PlateArt(
        file,
        from,
        aspect,
        tint: tint,
        cut: cut,
        animatedFile: animated,
        syncSlug: syncSlug ?? this.syncSlug,
      );

  String get credit => from.credit;
}

/// Diagnostic entry recorded for every plate lookup so missing plates,
/// rate-limits (HTTP 429), and fallback sources are visible in the Codex UI.
class PlateDiagnostic {
  const PlateDiagnostic({
    required this.at,
    required this.sci,
    required this.outcome,
    this.detail = '',
  });

  final DateTime at;
  final String sci;

  /// `'chosen'`, `'codex_server'`, `'custom'`, `'fugleramme'`, `'fugleramme_genus'`,
  /// `'commons_hit'`, `'commons_empty'`, `'http_429'`, `'rejected'`, `'error'`
  final String outcome;
  final String detail;
}

/// Finds plates for a species and keeps them on the device, so each picture
/// is fetched once: the Fugleramme cut-outs first, then the engraved plates
/// on Wikimedia Commons, as the web page chooses them (a shorter version of
/// its scoreCandidate and commonsPlates).
///
/// Everything lives in the app's cache folder under plates/: the pictures,
/// the cut-outs' manifest (kept a week), found.json, which remembers what
/// Commons answered for each species (kept 30 days), and choices.json, the
/// plate picked by hand on a bird's card.
class PlateLibrary {
  PlateLibrary._(this.dir, this.choicesFile);

  final Directory dir;

  /// Durable location for user-chosen bird illustrations (`<appData>/plate_choices.json`),
  /// kept outside the OS cache directory and synced via iCloud Drive.
  final File choicesFile;

  /// Incremented whenever the user picks a plate locally (so [ICloudSync] pushes
  /// the choice) or remote choices are merged from iCloud.
  static final ValueNotifier<int> choicesChanged = ValueNotifier<int>(0);

  static const bundledBatAuthor = 'Dr. Rose Pipistrelle';
  static const bundledBatCredit = 'Dr. Rose Pipistrelle';
  static const bundledDrpCredit = 'Dr. Rose Pipistrelle';
  static const bundledAnimatedCredit = 'Fugleramme';

  /// Capitalises every word in a credit string (e.g. `The Von Wright Brothers`).
  static String titleCaseCredit(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return '';
    return s.replaceAllMapped(
      RegExp(r"(^|[\s\-/'])(\p{L})", unicode: true),
      (m) => '${m.group(1)}${m.group(2)!.toUpperCase()}',
    );
  }

  static const _art = 'https://raw.githubusercontent.com/arnegiacomo/fugleramme/main/assets';
  static const _commons = 'https://commons.wikimedia.org';
  static const _artists = {
    'arnoul': 'Gustave Arnoul',
    'audubon': 'John James Audubon',
    'baird': 'Spencer Fullerton Baird',
    'barbiers': 'Pieter Barbiers',
    'bonaparte': 'Charles Lucien Bonaparte',
    'bree': 'Charles Robert Bree',
    'brehm': 'Alfred Brehm',
    'brodtmann': 'Karl Joseph Brodtmann',
    'cassin': 'John Cassin',
    'catesby': 'Mark Catesby',
    'collins': 'Charles Collins',
    'curtis': 'John Curtis',
    'dawson': 'William Leon Dawson',
    'dekay': 'James Ellsworth De Kay',
    'descourtilz': 'Jean Théodore Descourtilz',
    'desmurs': 'Marc Athanase Parfait Œillet Des Murs',
    'dorbigny': "Charles Henry Dessalines D'Orbigny",
    'dresser': 'H. E. Dresser',
    'edwards': 'George Edwards',
    'elliot': 'Daniel Giraud Elliot',
    'emory': 'William Hemsley Emory',
    'finchdavies': 'Claude Gibney Finch-Davies',
    'frohawk': 'Frederick William Frohawk',
    'fuertes': 'Louis Agassiz Fuertes',
    'gordon': 'Seton Gordon',
    'gosse': 'Philip Henry Gosse',
    'gould': 'John Gould',
    'gray': 'George Robert Gray',
    'greene': 'W. T. Greene',
    'gronvold': 'Henrik Grönvold',
    'gwillim': 'Elizabeth Gwillim',
    'hahn': 'Carl Wilhelm Hahn',
    'hardwicke': 'Thomas Hardwicke',
    'hines': 'Theodore Hines',
    'holmes': 'E. Holmes',
    'horsfall': 'Robert Bruce Horsfall',
    'horsfield': 'Thomas Horsfield',
    'jardine': 'William Jardine',
    'jerdon': 'Thomas Caverhill Jerdon',
    'jlridgway': 'John Livzey Ridgway',
    'keulemans': 'J. G. Keulemans',
    'knip': 'Pauline Knip',
    'koehler': 'Fr. Eugen Köhler',
    'latham': 'John Latham',
    'lawrence': 'George Newbold Lawrence',
    'lear': 'Edward Lear',
    'legge': 'William Vincent Legge',
    'lesson': 'René Primevère Lesson',
    'levaillant': 'François Levaillant',
    'lilford': 'Lord Lilford',
    'madarasz': 'Gyula Madarász',
    'malherbe': 'Alfred Malherbe',
    'martinet': 'François-Nicolas Martinet',
    'mershon': 'W. B. Mershon',
    'michaux': 'André Michaux',
    'morris': 'Beverley R. Morris',
    'naumann': 'Johann Friedrich Naumann',
    'npm': 'National Portrait Museum',
    'nuttall': 'Thomas Nuttall',
    'palmstruch': 'Johan Wilhelm Palmstruch',
    'prang': 'Louis Prang',
    'pretre': 'Jean-Gabriel Prêtre',
    'prevost': 'Florent Prévost',
    'prr': 'P. R. R. Survey',
    'reed': 'Chester A. Reed',
    'reichenbach': 'Ludwig Reichenbach',
    'ridgway': 'Robert Ridgway',
    'ruppell': 'Eduard Rüppell',
    'sagra': 'Ramón De La Sagra',
    'sclater': 'Philip Lutley Sclater',
    'sharpe': 'Richard Bowdler Sharpe',
    'siebold': 'Philipp Franz Von Siebold',
    'smit': 'Joseph Smit',
    'smith': 'Andrew Smith',
    'swainson': 'William Swainson',
    'sydneybirdpainter': 'Sydney Bird Painter',
    'temminck': 'Coenraad Jacob Temminck',
    'vieillot': 'Louis Pierre Vieillot',
    'vonwright': 'The Von Wright Brothers',
    'werner': 'Jacques Christophe Werner',
    'whitaker': 'Joseph I. S. Whitaker',
    'wilson': 'Alexander Wilson',
    'wolf': 'Joseph Wolf',
  };

  static String? _artistName(String? sourceKey) {
    final key = (sourceKey ?? '').trim().toLowerCase();
    if (key.isEmpty) return null;
    return _artists[key] ?? titleCaseCredit(key);
  }

  final _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..maxConnectionsPerHost = 12
    // Wikimedia asks for a User-Agent that says who is calling.
    ..userAgent = 'BirdsongApp/0.1 (https://github.com/dopeytree/birdsongs.ai)';

  final Map<String, Future<PlateArt?>> _asked = {};
  final Map<String, Future<File>> _fetching = {};
  Timer? _foundSaveTimer;
  Future<void>? _bundledBatsLoad;
  final Map<String, List<String>> _bundledBats = {}; // slug (genus-species) -> asset paths, primary first
  Future<void>? _bundledAnimatedLoad;
  final Map<String, String> _bundledAnimated = {}; // slug (genus-species) -> animated WebP asset path
  Future<void>? _bundledStillLoad;
  final Map<String, String> _bundledStill = {}; // slug (genus-species) -> matching clean still WebP asset path
  final Map<String, ({String credit, String? page})> _bundledStillCredits = {}; // slug -> credit & source URL
  Future<void>? _manifestLoad;
  final Map<String, List<String>> _cutouts = {}; // slug -> manifest keys, best first
  final Map<String, String> _cutoutSource = {}; // manifest key -> artist key
  final Map<String, String> _cutoutPage = {};
  Map<String, dynamic> _alias = {};
  Map<String, dynamic> _found = {};
  Map<String, dynamic> _choices = {};
  Map<String, dynamic>? _wiki;

  static const int _foundCacheVersion = 2;
  static const int _maxGenusCutoutCandidates = 6;

  /// Optional lookup for a species' taxonomic family (e.g. from [SpeciesTraits]).
  /// Falls back to [SpeciesTraits.active] when null.
  String? Function(String sci)? familyLookup;

  /// Offer plates of skulls, wings and eggs too (Settings), as the page's
  /// "Offer skulls, wings and eggs among the plates". Never chosen first.
  bool parts = false;

  static Future<PlateLibrary> open({Directory? dataDir, Directory? cacheDir}) async {
    final base = cacheDir ?? await getApplicationCacheDirectory();
    final dir = Directory('${base.path}/plates');
    await dir.create(recursive: true);
    final support = dataDir ?? await getApplicationSupportDirectory();
    await support.create(recursive: true);
    final choicesFile = File('${support.path}/plate_choices.json');
    final lib = PlateLibrary._(dir, choicesFile);
    lib._found = await lib._readMap('found.json');
    if (await choicesFile.exists()) {
      lib._choices = await _readJsonMap(choicesFile);
    } else {
      // Migrate choices from the old cache-only choices.json into durable storage.
      final legacy = await lib._readMap('choices.json');
      if (legacy.isNotEmpty) {
        lib._choices = legacy;
        try {
          await choicesFile.writeAsString(const JsonEncoder.withIndent('  ').convert(legacy));
        } catch (_) {}
      }
    }
    return lib;
  }

  static Future<Map<String, dynamic>> _readJsonMap(File file) async {
    try {
      if (await file.exists()) return jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    } catch (_) {}
    return {};
  }

  static bool _isActiveChoice(Object? v) =>
      v is Map && v['deleted'] != true && v['url'] is String && (v['url'] as String).isNotEmpty;

  /// Reloads user-chosen plates from [choicesFile] (e.g. after an iCloud sync
  /// pulls newer choices from another device) and returns the scientific names
  /// whose chosen illustration URL changed.
  Future<Set<String>> reloadChoices() async {
    final fresh = await _readJsonMap(choicesFile);
    final changed = <String>{};
    final allKeys = <String>{..._choices.keys, ...fresh.keys};
    for (final sci in allKeys) {
      final oldUrl = _isActiveChoice(_choices[sci]) ? (_choices[sci] as Map)['url'] : null;
      final newUrl = _isActiveChoice(fresh[sci]) ? (fresh[sci] as Map)['url'] : null;
      if (oldUrl != newUrl) {
        changed.add(sci);
        _asked.removeWhere((key, _) => key.endsWith('|$sci'));
      }
    }
    _choices = fresh;
    return changed;
  }

  Future<Map<String, dynamic>> _readMap(String name) async {
    try {
      final f = File('${dir.path}/$name');
      if (await f.exists()) return jsonDecode(await f.readAsString()) as Map<String, dynamic>;
    } catch (_) {}
    return {};
  }

  /// The plate for a species: the one picked on its card, else the best
  /// found, treated in [style]. Null when there is none (or no connection
  /// and it isn't on the device yet). Asked once a run for each style.
  Future<PlateArt?> plateFor(String sci, String common, PlateStyle style) =>
      _asked['${style.name}|${parts ? 'p' : ''}|$sci'] ??= _find(sci, common, style).catchError((Object e) {
        debugPrint('plate $sci: $e');
        return null;
      });

  /// Optional human curation store so images marked 'wrong' are permanently
  /// skipped and custom image URLs appear first.
  CodexCurationStore? curation;

  /// BirdNET+ V3.0 scientific names that were renamed relative to Fugleramme's
  /// older asset slugs (recovering ~20 vintage cut-outs such as Eurasian Wren,
  /// Common Reed Bunting, Yellow Warbler, Bullock's Oriole, Lesser Redpoll).
  @visibleForTesting
  static const v3FugSynonyms = <String, String>{
    'Schoeniclus schoeniclus': 'emberiza-schoeniclus',
    'Schoeniclus pusillus': 'emberiza-pusilla',
    'Schoeniclus rusticus': 'emberiza-rustica',
    'Schoeniclus aureolus': 'emberiza-aureola',
    'Granativora melanocephala': 'emberiza-melanocephala',
    'Nannus troglodytes': 'troglodytes-troglodytes',
    'Setophaga aestiva': 'setophaga-petechia',
    'Icterus bullockiorum': 'icterus-bullockii',
    'Acanthis flammea': 'acanthis-cabaret',
    'Acanthis hornemanni': 'acanthis-flammea',
    'Curruca curruca': 'sylvia-curruca',
    'Curruca communis': 'sylvia-communis',
    'Curruca nisoria': 'sylvia-nisoria',
    'Curruca melanocephala': 'sylvia-melanocephala',
    'Curruca hortensis': 'sylvia-hortensis',
    'Curruca cantillans': 'sylvia-cantillans',
    'Curruca undata': 'sylvia-undata',
    'Curruca sarda': 'sylvia-sarda',
    'Curruca conspicillata': 'sylvia-conspicillata',
    'Curruca ruppeli': 'sylvia-ruppeli',
  };

  /// Resolves the Fugleramme cut-out slug for [sci] using exact slug match,
  /// BirdNET+ V3.0 synonym bridge, and upstream `birdnet_aliases.json`.
  @visibleForTesting
  static String? resolveCutoutSlug(String sci, Set<String> availableSlugs, Map<String, dynamic> aliases) {
    final direct = _slug(sci);
    if (availableSlugs.contains(direct)) return direct;
    final syn = TaxonomyCanonicalizer.fuglerammeSlug(sci) ?? v3FugSynonyms[sci];
    if (syn != null && availableSlugs.contains(syn)) return syn;
    final aliased = aliases[sci];
    if (aliased is String) {
      final aSlug = _slug(aliased);
      if (availableSlugs.contains(aSlug)) return aSlug;
    }
    return null;
  }

  /// Resolves deterministic same-genus Fugleramme cut-out slugs for [sci] when
  /// the exact species has no cut-out, excluding any exact-species slugs.
  @visibleForTesting
  static List<String> resolveGenusCutoutSlugs(
    String sci,
    Iterable<String> availableSlugs,
    Map<String, dynamic> aliases, {
    int maxResults = _maxGenusCutoutCandidates,
  }) {
    final trimmed = sci.trim();
    if (trimmed.isEmpty || maxResults <= 0) return const [];

    final canon = TaxonomyCanonicalizer.canonical(trimmed);
    final fugSyn = TaxonomyCanonicalizer.fuglerammeSlug(trimmed);
    final v3Syn = v3FugSynonyms[trimmed];
    final aliased = aliases[trimmed];

    final candidateSlugs = <String>[
      _slug(trimmed),
      if (canon != trimmed) _slug(canon),
      if (fugSyn != null) fugSyn,
      if (v3Syn != null) v3Syn,
      if (aliased is String && aliased.trim().isNotEmpty) _slug(aliased),
    ];

    final exactSlugs = candidateSlugs.toSet();
    final genera = <String>[];
    void addGenus(String g) {
      if (g.length >= 3 && !genera.contains(g)) genera.add(g);
    }

    for (final s in candidateSlugs) {
      final dash = s.indexOf('-');
      if (dash > 0) {
        addGenus(s.substring(0, dash));
      } else if (s.isNotEmpty) {
        addGenus(s);
      }
    }

    // Also bridge renamed BirdNET+ V3.0 genera (e.g. Curruca -> Sylvia) even
    // when the specific epithet is not listed in v3FugSynonyms.
    final rawGenus = trimmed.split(RegExp(r'\s+')).first.toLowerCase();
    for (final entry in v3FugSynonyms.entries) {
      final v3Genus = entry.key.split(RegExp(r'\s+')).first.toLowerCase();
      if (v3Genus == rawGenus) {
        final dash = entry.value.indexOf('-');
        if (dash > 0) addGenus(entry.value.substring(0, dash));
      }
    }

    if (genera.isEmpty) return const [];

    final sortedSlugs = availableSlugs.toList()..sort();
    final out = <String>[];
    final seen = <String>{};
    for (final g in genera) {
      final prefix = '$g-';
      for (final slug in sortedSlugs) {
        if (!slug.startsWith(prefix)) continue;
        if (exactSlugs.contains(slug) || !seen.add(slug)) continue;
        out.add(slug);
        if (out.length >= maxResults) return out;
      }
    }
    return out;
  }

  String _codexServerUrl = '';
  DateTime? _codexServerBackoffUntil;
  final List<PlateDiagnostic> _diagnostics = [];
  static const _maxDiagnostics = 500;

  /// Optional self-hosted Unraid / LAN Codex server base URL.
  String get codexServerUrl => _codexServerUrl;
  set codexServerUrl(String raw) {
    var u = raw.trim();
    if (u.isNotEmpty) {
      if (!u.startsWith('http://') && !u.startsWith('https://')) u = 'http://$u';
      while (u.endsWith('/')) {
        u = u.substring(0, u.length - 1);
      }
    }
    if (u == _codexServerUrl) return;
    _codexServerUrl = u;
    _codexServerBackoffUntil = null;
    _asked.clear();
  }

  /// Recent plate lookup diagnostics (newest first, capped at 500 entries).
  List<PlateDiagnostic> get diagnostics => List.unmodifiable(_diagnostics);

  void clearDiagnostics() => _diagnostics.clear();

  void _logDiag(String sci, String outcome, [String detail = '']) {
    _diagnostics.insert(0, PlateDiagnostic(at: DateTime.now(), sci: sci, outcome: outcome, detail: detail));
    if (_diagnostics.length > _maxDiagnostics) {
      _diagnostics.removeRange(_maxDiagnostics, _diagnostics.length);
    }
  }

  List<String> _bundledBatPathsFor(String sci) {
    final direct = _bundledBats[_slug(sci)];
    if (direct != null && direct.isNotEmpty) return direct;
    final syn = v3FugSynonyms[sci];
    if (syn != null) {
      final bySyn = _bundledBats[syn];
      if (bySyn != null && bySyn.isNotEmpty) return bySyn;
    }
    final aliased = _alias[sci];
    if (aliased is String) {
      final byAlias = _bundledBats[_slug(aliased)];
      if (byAlias != null && byAlias.isNotEmpty) return byAlias;
    }
    return const [];
  }

  /// Whether [sci] has a bundled transparent bat cut-out under `assets/plates/bats/`.
  bool hasBundledBat(String sci) => _bundledBatPathsFor(sci).isNotEmpty;

  Iterable<String> _slugCandidates(String sci) {
    final canon = TaxonomyCanonicalizer.canonical(sci);
    return [
      _slug(sci),
      if (canon != sci) _slug(canon),
      if (TaxonomyCanonicalizer.fuglerammeSlug(sci) case final syn?) syn,
      if (v3FugSynonyms[sci] case final syn?) syn,
      if (_alias[sci] case final String aliased) _slug(aliased),
    ];
  }

  ({String slug, String path})? _lookupSlugAsset(Map<String, String> index, String sci) {
    for (final slug in _slugCandidates(sci)) {
      final path = index[slug];
      if (path != null && path.isNotEmpty) return (slug: slug, path: path);
    }
    return null;
  }

  ({String slug, String path})? _bundledAnimatedEntryFor(String sci) =>
      _lookupSlugAsset(_bundledAnimated, sci);

  ({String slug, String path})? _bundledStillEntryFor(String sci) =>
      _lookupSlugAsset(_bundledStill, sci);

  /// Whether [sci] has a bundled animated WebP under `assets/plates/animated/`.
  bool hasBundledAnimated(String sci) => _bundledAnimatedEntryFor(sci) != null;

  List<String> _cutoutKeysFor(String sci) {
    final direct = _cutouts[_slug(sci)];
    if (direct != null && direct.isNotEmpty) return direct;
    final syn = v3FugSynonyms[sci];
    if (syn != null) {
      final bySyn = _cutouts[syn];
      if (bySyn != null && bySyn.isNotEmpty) return bySyn;
    }
    final aliased = _alias[sci];
    if (aliased is String) {
      final byAlias = _cutouts[_slug(aliased)];
      if (byAlias != null && byAlias.isNotEmpty) return byAlias;
    }
    return const [];
  }

  List<String> _genusCutoutKeysFor(String sci) {
    final slugs = resolveGenusCutoutSlugs(sci, _cutouts.keys, _alias);
    return [
      for (final slug in slugs)
        if (_cutouts[slug] case final keys? when keys.isNotEmpty) keys.first,
    ];
  }

  List<PlateCandidate> _genusFuglerammeCandidates(String sci) {
    final keys = _genusCutoutKeysFor(sci);
    final out = <PlateCandidate>[
      for (final key in keys)
        PlateCandidate(
          '$_art/artwork/classic/$key',
          ready: true,
          credit: switch (_artistName(_cutoutSource[key])) {
            final artist? => 'Fugleramme (Same Genus) → $artist',
            null => 'Fugleramme (Same Genus)',
          },
          page: _cutoutPage[key],
        ),
    ];
    if (curation != null) {
      out.removeWhere((c) => curation!.isImageRejected(sci, c.url));
    }
    return out;
  }

  /// True when [sci] already has a Codex server configured, saved choice,
  /// ready-made Fugleramme cut-out, or cached Commons lookup (so it can stream
  /// on Codex's fast lane without waiting behind Commons category API calls).
  bool isFastLane(String sci) {
    if (_codexServerUrl.isNotEmpty) return true;
    if (_choices.containsKey(sci)) return true;
    if (hasCutout(sci)) return true;
    if (hasBundledAnimated(sci)) return true;
    if ((curation?.of(sci)?.customImageUrls ?? const []).isNotEmpty) return true;
    final key = '${parts ? 'p.' : ''}$sci';
    return _found.containsKey(key);
  }

  List<PlateCandidate> _bundledBatCandidates(String sci) {
    final out = <PlateCandidate>[
      for (final path in _bundledBatPathsFor(sci))
        PlateCandidate('asset:$path', ready: true, credit: bundledBatCredit),
    ];
    if (curation != null) {
      out.removeWhere((c) => curation!.isImageRejected(sci, c.url));
    }
    return out;
  }

  List<PlateCandidate> _instantCandidates(String sci) {
    final keys = _cutoutKeysFor(sci);
    final customUrls = curation?.of(sci)?.customImageUrls ?? const <String>[];
    final out = <PlateCandidate>[
      for (final u in customUrls)
        PlateCandidate(u, ready: false, credit: 'Curated Custom Illustration'),
      for (final key in keys)
        PlateCandidate(
          '$_art/artwork/classic/$key',
          ready: true,
          credit: switch (_artistName(_cutoutSource[key])) {
            final artist? => 'Fugleramme → $artist',
            null => 'Fugleramme',
          },
          page: _cutoutPage[key],
        ),
    ];
    if (curation != null) {
      out.removeWhere((c) => curation!.isImageRejected(sci, c.url));
    }
    return out;
  }

  /// Returns true when [bytes] decode as a valid raster image header.
  static Future<bool> _isValidImageBytes(Uint8List bytes) async {
    if (bytes.isEmpty) return false;
    ui.ImmutableBuffer? buf;
    ui.ImageDescriptor? desc;
    try {
      buf = await ui.ImmutableBuffer.fromUint8List(bytes);
      desc = await ui.ImageDescriptor.encoded(buf);
      return desc.width > 0 && desc.height > 0;
    } catch (_) {
      return false;
    } finally {
      desc?.dispose();
      buf?.dispose();
    }
  }

  /// Returns true when [file] decodes as a valid raster image header.
  static Future<bool> _isValidImageFile(File file) async {
    ui.ImmutableBuffer? buf;
    ui.ImageDescriptor? desc;
    try {
      buf = await ui.ImmutableBuffer.fromFilePath(file.path);
      desc = await ui.ImageDescriptor.encoded(buf);
      return desc.width > 0 && desc.height > 0;
    } catch (_) {
      return false;
    } finally {
      desc?.dispose();
      buf?.dispose();
    }
  }

  Future<PlateArt?> _tryCodexServer(String sci, PlateStyle style) async {
    final base = _codexServerUrl;
    if (base.isEmpty) return null;
    final backoff = _codexServerBackoffUntil;
    if (backoff != null && DateTime.now().isBefore(backoff)) return null;

    final url = '$base/plates/${Uri.encodeComponent(sci)}';
    if (curation?.isImageRejected(sci, url) ?? false) return null;

    final file = File('${dir.path}/${_name(url)}');
    final metaFile = File('${file.path}.meta.json');
    if (await file.exists() && await file.length() > 0) {
      if (await _isValidImageFile(file)) {
        var ready = true;
        var credit = 'Cached on Codex server.';
        try {
          if (await metaFile.exists()) {
            final meta = jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
            ready = meta['ready'] != false;
            if (meta['credit'] is String && (meta['credit'] as String).isNotEmpty) {
              credit = meta['credit'] as String;
            }
          }
        } catch (_) {}
        final cand = PlateCandidate(url, ready: ready, credit: credit);
        _logDiag(sci, 'codex_server', 'cache');
        return load(cand, style);
      }
      // Evict invalid cached response (e.g. proxy HTML) and re-fetch/fallback.
      try {
        await file.delete();
        if (await metaFile.exists()) await metaFile.delete();
      } catch (_) {}
    }

    try {
      final req = await _client.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 4));
      final res = await req.close().timeout(const Duration(seconds: 4));
      if (res.statusCode == 404) {
        await res.drain<void>();
        return null;
      }
      if (res.statusCode != 200) {
        await res.drain<void>();
        _logDiag(sci, 'error', 'Codex server HTTP ${res.statusCode}');
        return null;
      }
      final kind = (res.headers.value('x-plate-kind') ?? 'illustration').toLowerCase();
      final artist = (res.headers.value('x-plate-artist') ?? '').trim();
      final bytes = await () async {
        final all = BytesBuilder(copy: false);
        await for (final chunk in res.timeout(const Duration(seconds: 6))) {
          all.add(chunk);
        }
        return all.takeBytes();
      }()
          .timeout(const Duration(seconds: 10));
      if (!await _isValidImageBytes(bytes)) {
        _logDiag(sci, 'error', 'Codex server returned invalid image bytes');
        return null;
      }
      final part = File('${file.path}.part');
      await part.writeAsBytes(bytes, flush: true);
      await part.rename(file.path);
      final ready = kind == 'cutout' || kind == 'photo';
      final credit = artist.isNotEmpty ? '$artist. Cached on Codex server.' : 'Cached on Codex server.';
      try {
        await metaFile.writeAsString(jsonEncode({'ready': ready, 'credit': credit}));
      } catch (_) {}
      final cand = PlateCandidate(url, ready: ready, credit: credit);
      _logDiag(sci, 'codex_server', kind);
      return await load(cand, style);
    } catch (e) {
      // LAN server unreachable (e.g. away from home): back off 30 s so walks stay fast.
      _codexServerBackoffUntil = DateTime.now().add(const Duration(seconds: 30));
      _logDiag(sci, 'error', 'Codex server unreachable (fallback active): $e');
      return null;
    }
  }

  Future<PlateArt?> _find(String sci, String common, PlateStyle style) async {
    PlateArt? base;
    Object? err;
    StackTrace? st;
    try {
      base = await _findBase(sci, common, style);
    } catch (e, s) {
      err = e;
      st = s;
    }
    final withAnim = await _attachAnimated(sci, base);
    if (withAnim != null) return withAnim;
    if (err != null && st != null) Error.throwWithStackTrace(err, st);
    return null;
  }

  /// Whether a bundled animated WebP for [slug] may animate over a plate whose
  /// saved user choice points to [chosenUrl]. Returns `true` when there is no
  /// override or when [chosenUrl] already selects the bundled animated WebP,
  /// the primary Fugleramme cut-out, or the species' primary bundled bat plate.
  @visibleForTesting
  static bool shouldAttachBundledAnimated({
    required String? chosenUrl,
    required String slug,
    String? primaryBundledBatAsset,
    String? bundledAnimatedAsset,
    String? bundledStillAsset,
  }) {
    if (chosenUrl == null || chosenUrl.isEmpty) return true;
    final animAsset = bundledAnimatedAsset ?? 'assets/plates/animated/$slug.webp';
    final stillAsset = bundledStillAsset ?? 'assets/plates/animated_still/$slug.webp';
    if (chosenUrl == 'asset:$animAsset') return true;
    if (chosenUrl == 'asset:$stillAsset') return true;
    if (chosenUrl == '$_art/artwork/classic/birds/$slug.webp') return true;
    if (primaryBundledBatAsset != null && chosenUrl == 'asset:$primaryBundledBatAsset') {
      return true;
    }
    return false;
  }

  Future<PlateArt?> _attachAnimated(String sci, PlateArt? base) async {
    await Future.wait([
      _bundledAnimatedLoad ??= _loadBundledAnimated(),
      _bundledStillLoad ??= _loadBundledStill(),
    ]);
    final entry = _bundledAnimatedEntryFor(sci);
    if (entry == null) return base;
    final stillEntry = _bundledStillEntryFor(sci);
    final chosen = _choices[sci];
    if (_isActiveChoice(chosen)) {
      await (_bundledBatsLoad ??= _loadBundledBats());
      final chosenUrl = (chosen as Map)['url'] as String?;
      if (!shouldAttachBundledAnimated(
        chosenUrl: chosenUrl,
        slug: entry.slug,
        primaryBundledBatAsset: _bundledBatPathsFor(sci).firstOrNull,
        bundledAnimatedAsset: entry.path,
        bundledStillAsset: stillEntry?.path,
      )) {
        return base;
      }
    }
    try {
      final animUrl = 'asset:${entry.path}';
      if (curation?.isImageRejected(sci, animUrl) ?? false) {
        return base;
      }
      final animFile = await _fetch(animUrl);
      if (stillEntry != null) {
        final stillUrl = 'asset:${stillEntry.path}';
        if (!(curation?.isImageRejected(sci, stillUrl) ?? false)) {
          final stillFile = await _fetch(stillUrl);
          final stillMeta = _bundledStillCredits[stillEntry.slug];
          return PlateArt(
            stillFile,
            PlateCandidate(
              stillUrl,
              ready: true,
              credit: stillMeta?.credit ?? bundledDrpCredit,
              page: stillMeta?.page,
            ),
            await _aspect(stillFile),
            cut: true,
            animatedFile: animFile,
            syncSlug: entry.slug,
          );
        }
      }
      if (base != null) return base.withAnimated(animFile, syncSlug: entry.slug);
      return PlateArt(
        animFile,
        PlateCandidate(animUrl, ready: true, credit: bundledAnimatedCredit),
        await _aspect(animFile),
        animatedFile: animFile,
        syncSlug: entry.slug,
      );
    } catch (e) {
      debugPrint('animated plate $sci: $e');
      return base;
    }
  }

  Future<PlateArt?> _findBase(String sci, String common, PlateStyle style) async {
    final chosen = _choices[sci];
    if (_isActiveChoice(chosen)) {
      final chosenMap = chosen as Map;
      final url = chosenMap['url'] as String?;
      if (url == null || !(curation?.isImageRejected(sci, url) ?? false)) {
        try {
          final art = await load(PlateCandidate.fromJson(chosenMap.cast<String, dynamic>()), style);
          _logDiag(sci, 'chosen', url ?? '');
          return art;
        } catch (e) {
          debugPrint('chosen plate $sci: $e');
        }
      }
    }
    // 0. Honor synced curated preferred image URL before server defaults.
    final prefUrl = curation?.of(sci)?.preferredImageUrl;
    if (prefUrl != null && prefUrl.isNotEmpty && !(curation?.isImageRejected(sci, prefUrl) ?? false)) {
      try {
        final art = await load(PlateCandidate(prefUrl, ready: false, credit: 'Curated Plate'), style);
        _logDiag(sci, 'preferred', prefUrl);
        return art;
      } catch (e) {
        debugPrint('preferred plate $sci ($prefUrl): $e');
      }
    }
    // 1. Bundled transparent bat cut-outs take top priority over server/Fugleramme/Commons.
    await (_bundledBatsLoad ??= _loadBundledBats());
    for (final cand in _bundledBatCandidates(sci)) {
      try {
        final art = await load(cand, style);
        _logDiag(sci, 'bundled_bat', cand.url);
        return art;
      } catch (e) {
        debugPrint('bundled bat plate $sci (${cand.url}): $e');
      }
    }
    // 1b. Bundled cleaned Dr. Rose Pipistrelle still plates matching animated birds.
    await (_bundledStillLoad ??= _loadBundledStill());
    final stillEntry = _bundledStillEntryFor(sci);
    if (stillEntry != null) {
      final stillUrl = 'asset:${stillEntry.path}';
      if (!(curation?.isImageRejected(sci, stillUrl) ?? false)) {
        final stillMeta = _bundledStillCredits[stillEntry.slug];
        try {
          final art = await load(
            PlateCandidate(
              stillUrl,
              ready: true,
              credit: stillMeta?.credit ?? bundledDrpCredit,
              page: stillMeta?.page,
            ),
            style,
          );
          _logDiag(sci, 'bundled_still', stillUrl);
          return art;
        } catch (e) {
          debugPrint('bundled still plate $sci ($stillUrl): $e');
        }
      }
    }
    // 2. Optional self-hosted Unraid / LAN Codex server (instant local cache).
    if (_codexServerUrl.isNotEmpty) {
      final fromServer = await _tryCodexServer(sci, style);
      if (fromServer != null) return fromServer;
    }
    // 3. Fast path: use curated custom URLs or ready-made Fugleramme cut-outs
    // immediately without hitting Wikimedia Commons API at all. Try each
    // candidate in order so a failing custom URL falls back to Fugleramme.
    await (_manifestLoad ??= _loadManifest());
    final instant = _instantCandidates(sci);
    for (final cand in instant) {
      try {
        final art = await load(cand, style);
        _logDiag(sci, cand.ready ? 'fugleramme' : 'custom', cand.url);
        return art;
      } catch (e) {
        debugPrint('instant plate $sci (${cand.url}): $e');
      }
    }
    // 4. Exact-species Wikimedia Commons lookup before any genus/family fallback.
    var anyRejectedCandidate = false;
    try {
      final exactCommons = await _commonsSpeciesPlates(sci, common);
      if (exactCommons.isNotEmpty) {
        final validExact = curation == null
            ? exactCommons
            : [for (final c in exactCommons) if (!curation!.isImageRejected(sci, c.url)) c];
        if (validExact.isNotEmpty) {
          final art = await load(validExact.first, style);
          _logDiag(sci, 'commons_hit', validExact.first.credit);
          return art;
        }
        anyRejectedCandidate = true;
      }

      // 5. Same-genus Fugleramme cut-out fallback when exact species has no plate.
      final genusCutouts = _genusFuglerammeCandidates(sci);
      for (final cand in genusCutouts) {
        try {
          final art = await load(cand, style);
          _logDiag(sci, 'fugleramme_genus', cand.url);
          return art;
        } catch (e) {
          debugPrint('genus cutout $sci (${cand.url}): $e');
        }
      }

      // 6. Broad Wikimedia Commons fallback (genus -> family).
      final broadCommons = await _commonsBroadPlates(sci, common);
      final validBroad = curation == null
          ? broadCommons
          : [for (final c in broadCommons) if (!curation!.isImageRejected(sci, c.url)) c];
      if (validBroad.isNotEmpty) {
        final art = await load(validBroad.first, style);
        _logDiag(sci, 'commons_hit', validBroad.first.credit);
        return art;
      }
      if (broadCommons.isNotEmpty) anyRejectedCandidate = true;

      _logDiag(
        sci,
        anyRejectedCandidate ? 'rejected' : 'commons_empty',
        anyRejectedCandidate ? 'All candidates rejected' : 'No Commons illustration category found',
      );
      return null;
    } on HttpException catch (e) {
      if (e.message.contains('429')) {
        _logDiag(sci, 'http_429', 'Wikimedia Commons rate limit (HTTP 429)');
      } else {
        _logDiag(sci, 'error', 'HTTP ${e.message}');
      }
      rethrow;
    } catch (e) {
      _logDiag(sci, 'error', '$e');
      rethrow;
    }
  }

  /// Records a rejection verdict for [badUrl] and writes a deletion tombstone if
  /// it was the saved choice for [sci].
  Future<void> rejectChoice(String sci, String badUrl) async {
    curation?.setImageVerdict(sci, badUrl, CurationVerdict.wrong);
    final chosen = _choices[sci];
    if (_isActiveChoice(chosen) && (chosen as Map)['url'] == badUrl) {
      _choices[sci] = {
        'deleted': true,
        'chosenAt': DateTime.now().millisecondsSinceEpoch,
      };
      final encoded = const JsonEncoder.withIndent('  ').convert(_choices);
      try {
        await choicesFile.writeAsString(encoded);
        choicesChanged.value++;
      } catch (e) {
        debugPrint('reject choice save: $e');
      }
      File('${dir.path}/choices.json').writeAsString(encoded).catchError((Object _) => File(''));
    }
    _asked.removeWhere((key, _) => key.endsWith('|$sci'));
  }

  /// Marks [badUrl] rejected for [sci], clears any matching saved choice or
  /// in-memory plate cache, and returns the next valid [PlateArt] (or null).
  Future<PlateArt?> rejectImage(String sci, String badUrl, String common, PlateStyle style) async {
    await rejectChoice(sci, badUrl);
    return plateFor(sci, common, style);
  }

  /// Every plate on offer for a species, best first: user custom URLs, then
  /// bundled bat cut-outs, then exact Fugleramme cut-outs, then exact Commons
  /// plates, then same-genus Fugleramme cut-outs, then Commons genus/family
  /// plates — filtering out any URL flagged as wrong in [curation].
  Future<List<PlateCandidate>> candidates(String sci, String common) async {
    await Future.wait([
      _bundledBatsLoad ??= _loadBundledBats(),
      _manifestLoad ??= _loadManifest(),
    ]);
    final keys = _cutoutKeysFor(sci);
    final customUrls = curation?.of(sci)?.customImageUrls ?? const <String>[];
    final out = <PlateCandidate>[
      for (final u in customUrls)
        PlateCandidate(u, ready: false, credit: 'Curated Custom Illustration'),
      ..._bundledBatCandidates(sci),
      for (final key in keys)
        PlateCandidate(
          '$_art/artwork/classic/$key',
          ready: true,
          credit: switch (_artistName(_cutoutSource[key])) {
            final artist? => 'Fugleramme → $artist',
            null => 'Fugleramme',
          },
          page: _cutoutPage[key],
        ),
    ];
    var exactCommonsEmpty = true;
    try {
      final exact = await _commonsSpeciesPlates(sci, common);
      if (exact.isNotEmpty) {
        exactCommonsEmpty = false;
        out.addAll(exact);
      }
    } catch (e) {
      debugPrint('commons species $sci: $e');
    }
    if (keys.isEmpty) {
      out.addAll(_genusFuglerammeCandidates(sci));
    }
    if (exactCommonsEmpty) {
      try {
        out.addAll(await _commonsBroadPlates(sci, common));
      } catch (e) {
        debugPrint('commons broad $sci: $e');
      }
    }
    final seenUrls = <String>{};
    out.removeWhere((c) {
      if (!seenUrls.add(c.url)) return true;
      return curation != null && curation!.isImageRejected(sci, c.url);
    });
    return out;
  }

  /// Fetch a candidate (once), treat it in [style] and measure it. A
  /// ready-made cut-out is the same in every style.
  Future<PlateArt> load(PlateCandidate c, PlateStyle style) async {
    final file = await _fetch(c.url);
    if (!c.ready && style == PlateStyle.cutout) {
      final cut = await _cutOut(file);
      if (cut != null) return PlateArt(cut, c, await _aspect(cut), cut: true);
      // A painted scene, or nothing found: the whole plate, tinted.
      return PlateArt(file, c, await _aspect(file), tint: true);
    }
    return PlateArt(file, c, await _aspect(file), tint: !c.ready && style == PlateStyle.tint);
  }

  /// Width over height, from the picture's header only.
  Future<double> _aspect(File file) async {
    try {
      final buffer = await ui.ImmutableBuffer.fromFilePath(file.path);
      final about = await ui.ImageDescriptor.encoded(buffer);
      final aspect = about.height > 0 ? about.width / about.height : 1.2;
      about.dispose();
      buffer.dispose();
      return aspect;
    } catch (e) {
      debugPrint('measure ${file.path}: $e');
      return 1.2;
    }
  }

  /// The figure cut out of the plate in [file], as a PNG beside it, made
  /// once (cutout.dart, on another isolate). Null when the plate is better
  /// left whole, which is remembered too.
  Future<File?> _cutOut(File file) async {
    final cut = File('${file.path}.cut.png'), whole = File('${file.path}.whole');
    if (await cut.exists() && await cut.length() > 0) return cut;
    if (await whole.exists()) return null;
    try {
      // The page works on a copy at most 420 wide; so does this.
      final buffer = await ui.ImmutableBuffer.fromFilePath(file.path);
      final about = await ui.ImageDescriptor.encoded(buffer);
      final codec = await about.instantiateCodec(targetWidth: about.width > 420 ? 420 : null);
      final frame = (await codec.getNextFrame()).image;
      final pixels = await frame.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
      final w = frame.width, h = frame.height;
      frame.dispose();
      codec.dispose();
      about.dispose();
      buffer.dispose();
      if (pixels == null) return null;
      final out = await compute(_cutOutOnIsolate, (pixels.buffer.asUint8List(), w, h));
      if (out == null) {
        await whole.writeAsString('');
        return null;
      }
      final done = Completer<ui.Image>();
      ui.decodeImageFromPixels(out.rgba, out.width, out.height, ui.PixelFormat.rgba8888, done.complete);
      final image = await done.future;
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      if (png == null) return null;
      final part = File('${cut.path}.part');
      await part.writeAsBytes(png.buffer.asUint8List(), flush: true);
      return await part.rename(cut.path);
    } catch (e) {
      debugPrint('cut out ${file.path}: $e');
      return null;
    }
  }

  /// A line or two about a species from the opening of its Wikipedia
  /// article (CC BY-SA), and the article's address; as the web plate does
  /// it (blurbFrom in bird_card.dart). Remembered 90 days in wiki.json, a
  /// missing article too. Null with no connection and nothing remembered.
  Future<({String text, String url})?> blurb(String sci) async {
    final wiki = _wiki ??= await _readMap('wiki.json');
    final kept = wiki[sci];
    if (kept is Map &&
        DateTime.now().millisecondsSinceEpoch - ((kept['t'] as num?) ?? 0) < 90 * 86400000) {
      return (text: (kept['text'] as String?) ?? '', url: (kept['url'] as String?) ?? '');
    }
    final url = 'https://en.wikipedia.org/api/rest_v1/page/summary/'
        '${Uri.encodeComponent(sci.replaceAll(' ', '_'))}?redirect=true';
    var text = '', page = '';
    try {
      final req = await _client.getUrl(Uri.parse(url));
      req.headers.set('Accept', 'application/json');
      final res = await req.close().timeout(const Duration(seconds: 15));
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode == 200) {
        final j = jsonDecode(body) as Map<String, dynamic>;
        final extract = j['extract'] as String?;
        if (j['type'] != 'disambiguation' && extract != null && extract.isNotEmpty) {
          text = blurbFrom(extract);
          page = ((j['content_urls'] as Map?)?['desktop'] as Map?)?['page'] as String? ?? '';
        }
      } else if (res.statusCode != 404) {
        return null;
      }
    } catch (_) {
      return null;
    }
    wiki[sci] = {'t': DateTime.now().millisecondsSinceEpoch, 'text': text, 'url': page};
    File('${dir.path}/wiki.json').writeAsString(jsonEncode(wiki)).catchError((Object e) {
      debugPrint('wiki: $e');
      return File('');
    });
    return (text: text, url: page);
  }

  /// Use [c] for a species from now on (its card's choice), and say what it is.
  Future<PlateArt?> choose(String sci, PlateCandidate c, PlateStyle style) {
    _choices[sci] = {
      ...c.toJson(),
      'chosenAt': DateTime.now().millisecondsSinceEpoch,
    };
    final encoded = const JsonEncoder.withIndent('  ').convert(_choices);
    choicesFile.writeAsString(encoded).then((_) {
      choicesChanged.value++;
    }).catchError((Object e) {
      debugPrint('choices: $e');
    });
    File('${dir.path}/choices.json').writeAsString(encoded).catchError((Object _) => File(''));
    _asked.removeWhere((key, _) => key.endsWith('|$sci'));
    return _asked['${style.name}|${parts ? 'p' : ''}|$sci'] = load(c, style)
        .then<PlateArt?>((a) => _attachAnimated(sci, a))
        .catchError((Object e) {
      debugPrint('plate $sci: $e');
      return null;
    });
  }

  static String _slug(String name) => name.trim().toLowerCase().replaceAll(' ', '-');

  /// Indexes bundled bat cut-out assets named `<common>_(<genus_species>).png`
  /// (plus optional `-2`/`-3` variants), sorting the primary plate first.
  @visibleForTesting
  static Map<String, List<String>> indexBundledBatAssets(Iterable<String> assetPaths) {
    final re = RegExp(r'\(([a-z]+[_-][a-z]+)\)(?:-(\d+))?\.png$', caseSensitive: false);
    final out = <String, List<String>>{};
    for (final raw in assetPaths) {
      if (!raw.startsWith('assets/plates/bats/') || !raw.toLowerCase().endsWith('.png')) continue;
      final decoded = Uri.decodeFull(raw);
      final m = re.firstMatch(decoded);
      if (m == null) continue;
      final slug = m.group(1)!.toLowerCase().replaceAll('_', '-');
      (out[slug] ??= []).add(raw);
    }
    for (final list in out.values) {
      list.sort((a, b) => a.length != b.length ? a.length - b.length : a.compareTo(b));
    }
    return out;
  }

  Future<void> _loadBundledBats() async {
    try {
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      _bundledBats
        ..clear()
        ..addAll(indexBundledBatAssets(manifest.listAssets()));
    } catch (e) {
      debugPrint('bundled bats: $e');
    }
  }

  static Map<String, String> _indexBundledSlugWebpAssets(
    Iterable<String> assetPaths, {
    required String prefix,
  }) {
    final re = RegExp('^${RegExp.escape(prefix)}([a-z]+-[a-z]+)\\.webp\$', caseSensitive: false);
    final out = <String, String>{};
    for (final raw in assetPaths) {
      final m = re.firstMatch(raw);
      if (m == null) continue;
      out[m.group(1)!.toLowerCase()] = raw;
    }
    return out;
  }

  /// Indexes bundled animated WebP plates named `<genus>-<species>.webp`
  /// under `assets/plates/animated/`.
  @visibleForTesting
  static Map<String, String> indexBundledAnimatedAssets(Iterable<String> assetPaths) =>
      _indexBundledSlugWebpAssets(assetPaths, prefix: 'assets/plates/animated/');

  /// Indexes bundled cleaned still WebP plates named `<genus>-<species>.webp`
  /// under `assets/plates/animated_still/`.
  @visibleForTesting
  static Map<String, String> indexBundledStillAssets(Iterable<String> assetPaths) =>
      _indexBundledSlugWebpAssets(assetPaths, prefix: 'assets/plates/animated_still/');

  Future<void> _loadBundledAnimated() async {
    try {
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      _bundledAnimated
        ..clear()
        ..addAll(indexBundledAnimatedAssets(manifest.listAssets()));
    } catch (e) {
      debugPrint('bundled animated plates: $e');
    }
  }

  Future<void> _loadBundledStill() async {
    try {
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      _bundledStill
        ..clear()
        ..addAll(indexBundledStillAssets(manifest.listAssets()));
    } catch (e) {
      debugPrint('bundled still plates: $e');
    }
    try {
      final raw = await rootBundle.loadString('assets/plates/animated_still/manifest.json');
      final decoded = jsonDecode(raw);
      if (decoded is Map && decoded['species'] is Map) {
        _bundledStillCredits.clear();
        for (final entry in (decoded['species'] as Map).entries) {
          final v = entry.value;
          if (v is! Map) continue;
          final creditRaw = (v['credit'] as String?)?.trim() ?? '';
          final origUrl = (v['original_url'] as String?)?.trim();
          _bundledStillCredits[entry.key.toString().toLowerCase()] = (
            credit: creditRaw.isNotEmpty ? titleCaseCredit(creditRaw) : bundledDrpCredit,
            page: (origUrl != null && origUrl.isNotEmpty) ? origUrl : null,
          );
        }
      }
    } catch (e) {
      debugPrint('bundled still manifest: $e');
    }
  }

  /// Loads bundled bat plates, bundled animated/still plates, and the Fugleramme cut-out manifest & alias map once.
  Future<void> ensureManifest() => Future.wait([
        _bundledBatsLoad ??= _loadBundledBats(),
        _bundledAnimatedLoad ??= _loadBundledAnimated(),
        _bundledStillLoad ??= _loadBundledStill(),
        _manifestLoad ??= _loadManifest(),
      ]);

  /// Whether [sci] has a ready-made vintage cut-out in bundled bats or the loaded manifest.
  bool hasCutout(String sci) => hasBundledBat(sci) || _cutoutKeysFor(sci).isNotEmpty;

  /// Number of species with ready-made vintage cut-outs in the loaded manifest.
  int get cutoutCount => _cutouts.length;

  Future<void> _loadManifest() async {
    try {
      final m = await _json('$_art/artwork/classic/manifest.json', 'manifest.json') as Map<String, dynamic>;
      final keys = m.keys.toList()
        ..sort((a, b) => a.length != b.length ? a.length - b.length : a.compareTo(b));
      final name = RegExp(r'^birds/(.+?)(?:-(\d+))?\.(webp|png)$');
      for (final key in keys) {
        final mm = name.firstMatch(key);
        if (mm == null) continue;
        (_cutouts[mm.group(1)!] ??= []).add(key);
        final info = m[key];
        if (info is Map) {
          if (info['source'] is String) _cutoutSource[key] = info['source'] as String;
          if (info['url'] is String) _cutoutPage[key] = info['url'] as String;
        }
      }
    } catch (e) {
      debugPrint('cut-outs: $e');
    }
    try {
      _alias = await _json('$_art/birdnet_aliases.json', 'aliases.json') as Map<String, dynamic>;
    } catch (_) {}
  }

  /// Parses a cached `found.json` entry if it is fresh (within 30 days) and
  /// valid for the current cache schema. Legacy v1 empty entries are treated as
  /// stale so newly added fallbacks (same-genus Fugleramme, bird families) run.
  @visibleForTesting
  static ({String scope, List<PlateCandidate> candidates})? parseFreshFoundEntry(
    Object? raw,
    int nowMs,
  ) {
    if (raw is! Map) return null;
    final t = (raw['t'] as num?)?.toInt() ?? 0;
    if (nowMs - t >= 30 * 86400000) return null;
    final vRaw = raw['v'];
    if (vRaw is! List) return null;
    final candidates = <PlateCandidate>[
      for (final item in vRaw)
        if (item is Map && item['url'] is String)
          PlateCandidate.fromJson(item.cast<String, dynamic>()),
    ];
    final ver = (raw['ver'] as num?)?.toInt() ?? 1;
    if (candidates.isEmpty && ver != _foundCacheVersion) return null;
    final rawScope = raw['scope'];
    final String scope;
    if (rawScope is String && rawScope.isNotEmpty) {
      scope = rawScope;
    } else if (candidates.isEmpty) {
      return null;
    } else {
      final credit = candidates.first.credit.toLowerCase();
      if (credit.contains('same family')) {
        scope = 'family';
      } else if (credit.contains('same genus')) {
        scope = 'genus';
      } else {
        scope = 'species';
      }
    }
    return (scope: scope, candidates: candidates);
  }

  ({String scope, List<PlateCandidate> candidates})? _readFreshFound(String key) =>
      parseFreshFoundEntry(_found[key], DateTime.now().millisecondsSinceEpoch);

  void _writeFound(String key, String scope, List<PlateCandidate> list) {
    _found[key] = {
      't': DateTime.now().millisecondsSinceEpoch,
      'ver': _foundCacheVersion,
      'scope': scope,
      'v': [for (final c in list) c.toJson()],
    };
    _scheduleFoundSave();
  }

  String get _foundPrefix => parts ? 'p.' : '';

  /// Exact-species Commons illustration lookup (`Category:<sci> (illustrations)`
  /// / `Category:<sci> illustrations`).
  Future<List<PlateCandidate>> _commonsSpeciesPlates(String sci, String common) async {
    final key = '$_foundPrefix$sci';
    final cached = _readFreshFound(key);
    if (cached != null) {
      return cached.scope == 'species' ? cached.candidates : const [];
    }
    var best = <PlateCandidate>[];
    for (final cat in ['$sci (illustrations)', '$sci illustrations']) {
      best = await _commonsCategory(cat, sci, common, '');
      if (best.isNotEmpty) break;
    }
    if (best.isNotEmpty) {
      _writeFound(key, 'species', best);
    } else {
      _writeFound(key, 'species_miss', const []);
    }
    return best;
  }

  /// Broad Wikimedia Commons fallback: the species' genus, then its taxonomic
  /// family (from `_family`, [SpeciesTraits], and taxonomic family synonyms).
  Future<List<PlateCandidate>> _commonsBroadPlates(String sci, String common) async {
    final key = '$_foundPrefix$sci';
    final cached = _readFreshFound(key);
    if (cached != null) {
      if (cached.scope == 'genus' || cached.scope == 'family') return cached.candidates;
      if (cached.scope == 'none') return const [];
    }
    final genus = sci.trim().split(RegExp(r'\s+')).first;
    var best = <PlateCandidate>[];
    if (genus.isNotEmpty) {
      for (final cat in ['$genus (illustrations)', '$genus illustrations']) {
        best = await _commonsCategory(cat, sci, common, ' A plate of the same genus.');
        if (best.isNotEmpty) {
          _writeFound(key, 'genus', best);
          return best;
        }
      }
    }
    final traitsFam = familyLookup?.call(sci) ?? SpeciesTraits.active?.of(sci)?.family;
    final families = resolveFamilyNames(sci, traitsFamily: traitsFam);
    for (final family in families) {
      for (final cat in ['$family (illustrations)', '$family illustrations']) {
        best = await _commonsCategory(cat, sci, common, ' A plate of the same family.');
        if (best.isNotEmpty) {
          _writeFound(key, 'family', best);
          return best;
        }
      }
    }
    if (families.isNotEmpty || familyLookup != null || SpeciesTraits.active != null) {
      _writeFound(key, 'none', const []);
    }
    return const [];
  }

  void _scheduleFoundSave() {
    _foundSaveTimer?.cancel();
    _foundSaveTimer = Timer(const Duration(seconds: 2), _flushFound);
  }

  void _flushFound() {
    _foundSaveTimer?.cancel();
    _foundSaveTimer = null;
    try {
      final body = jsonEncode(_found);
      final target = File('${dir.path}/found.json');
      final part = File('${target.path}.part');
      part.writeAsString(body).then((_) => part.rename(target.path)).catchError((Object _) => target);
    } catch (_) {}
  }

  Future<List<PlateCandidate>> _commonsCategory(String cat, String sci, String common, String kin) async {
    final u = '$_commons/w/api.php?format=json&action=query&generator=categorymembers&gcmtype=file'
        '&gcmlimit=50&prop=imageinfo&iiprop=url|size|mime&iiurlwidth=500'
        '&gcmtitle=${Uri.encodeQueryComponent('Category:$cat')}';
    final j = jsonDecode(utf8.decode(await _bytes(u)));
    final pages = (j is Map ? j['query'] : null) is Map ? (j['query']['pages'] as Map?) : null;
    if (pages == null) return [];
    final scored = <(double, PlateCandidate)>[];
    for (final p in pages.values) {
      final ii = (p['imageinfo'] as List?)?.firstOrNull;
      if (ii is! Map) continue;
      final mime = ii['mime'] as String? ?? '';
      if (!RegExp(r'^image/(jpeg|png|tiff)$').hasMatch(mime)) continue;
      if (((ii['width'] as num?) ?? 0) < 400 || ii['thumburl'] is! String) continue;
      final title = (p['title'] as String).replaceFirst(RegExp(r'^File:'), '');
      final score = scorePlate(title, sci, common, wide: kin.isNotEmpty, parts: parts);
      if (score < 0) continue;
      final cleanTitle = title.replaceFirst(RegExp(r'\.\w+$'), '').replaceAll('_', ' ');
      scored.add((
        score,
        PlateCandidate(ii['thumburl'] as String,
            ready: false,
            credit: 'Wikimedia Commons → ${titleCaseCredit(cleanTitle)}${titleCaseCredit(kin)}',
            page: ii['descriptionurl'] as String?)
      ));
    }
    scored.sort((a, b) => b.$1.compareTo(a.$1));
    return [for (final s in scored.take(12)) s.$2];
  }

  /// A plate of a part rather than the whole creature: the page's
  /// PLATE_PART. Naming the kinds leaves room to ask for one later.
  static const plateParts = <(String, String)>[
    ('skull', r'\bskulls?\b|\bskelet|\bcrania?\b|\bcranium\b'),
    ('teeth', r'\bteeth\b|\btooth\b|dentition'),
    ('anatomy', r'\bbrains?\b|viscera|anatom|dissect'),
    ('wing', r'\bwings?\b|\bfeathers?\b|\bplumes?\b'),
    ('foot', r'\bfoot\b|\bfeet\b|\bclaws?\b|\btalons?\b'),
    ('head', r'\bheads?\b|\bkop\b|\beyes?\b'),
    ('egg', r'\beggs?\b|\bnests?\b'),
  ];

  /// Which part a file's title says it shows, or '' for the whole creature.
  static String plateKind(String title) {
    for (final (kind, re) in plateParts) {
      if (RegExp(re, caseSensitive: false).hasMatch(title)) return kind;
    }
    return '';
  }

  /// How well a Commons file suits the plate: -1 to pass it over. The web
  /// page's scoreCandidate, line for line. A plate of a part (skull, wing,
  /// egg...) is passed over unless [parts] (Settings: skulls, wings and
  /// eggs), and then offered but never chosen first.
  @visibleForTesting
  static double scorePlate(String title, String sci, String common, {bool wide = false, bool parts = false}) {
    final t = title.replaceFirst(RegExp(r'^File:'), '');
    final low = t.toLowerCase(), squashed = low.replaceAll(RegExp(r'[\s_-]'), '');
    bool has(String re, [String? s]) => RegExp(re, caseSensitive: false).hasMatch(s ?? t);
    if (has(r'crossley|\bmap\b|stamp|mural|distribution|taxiderm|kunstformen|jellyfish|medusa|cnidaria|\.svg$|\.ogg$|\.pdf$|\.webm$| & ')) return -1;
    final kind = plateKind(t);
    if (kind.isNotEmpty && !parts) return -1;
    var s = 0.0;
    if (has(r'dr\.?\s*rose\s*pipistrelle|rose\s*pipistrelle')) {
      s += 200; // bundled/curated bat artworks weighted above all other plates
    } else if (has(r'albin|selby|frivald|bewick|edwards|donovan|lewin|martinet|natural history of birds|nederlandsche vogelen')) {
      s += 100; // figures on plain paper
    } else if (has('buffon')) {
      s += has('oiseaux|birds') ? 100 : 55; // he ran to mammals too, on busier pages
    } else if (has('keulemans onze vogels')) {
      s += 90;
    } else if (has('keulemans')) {
      s += 80;
    } else if (has('naumann')) {
      s += 75;
    } else if (RegExp(r'^[A-Z][a-z]+ [a-z]+ 18\d\d\.jpe?g$').hasMatch(t)) {
      s += 70;
    } else if (has('gould')) {
      s += 60;
    } else if (has('lilford|thorburn')) {
      s += 55;
    } else if (has('audubon')) {
      s += 55;
    } else if (has(r'jardine|naturalist.?s library|british quadrupeds|macgillivray')) {
      s += 60;
    } else if (has(r'british mammals|\bdobson\b|chiroptera')) {
      s += 55;
    } else if (has('brehm|mivart|lydekker|joseph wolf|harrison weir|royal natural history')) {
      s += 50; // the same age, drawing animals
    } else if (has('wellcome|engraving|lithograph')) {
      s += 40;
    } else if (has('zwarts')) {
      s += 30;
    } else if (has('iconographia zoologica')) {
      s += 20;
    }
    // Which animal the plate is of matters more than who drew it: a famous
    // hand on the wrong creature is no use here.
    final name = common.toLowerCase().replaceFirst(RegExp(r'\s*/.*$'), '').trim();
    final genus = sci.split(RegExp(r'\s+')).first.toLowerCase();
    if (squashed.contains(sci.toLowerCase().replaceAll(RegExp(r'\s'), ''))) {
      s += wide ? 150 : 50;
    } else if (name.isNotEmpty && squashed.contains(name.replaceAll(RegExp(r'[\s_-]'), ''))) {
      s += wide ? 120 : 25;
    } else if (wide && genus.length > 5 && low.contains(genus.substring(0, 6))) {
      s += 40;
    }
    if (has(' (and|et|und) ', low)) s -= 35; // two creatures to a page, as a rule
    s = s < 0 ? 0 : s; // only the list above throws a plate out
    return kind.isNotEmpty ? s / 100 : s; // a part is offered, never chosen first
  }

  static const Map<String, List<String>> _familySynonyms = {
    'Scotocercidae': ['Cettiidae'],
    'Cettiidae': ['Scotocercidae'],
    'Passerellidae': ['Emberizidae'],
    'Psittaculidae': ['Psittacidae'],
    'Leiothrichidae': ['Timaliidae'],
    'Pellorneidae': ['Timaliidae'],
    'Phylloscopidae': ['Sylviidae'],
    'Acrocephalidae': ['Sylviidae'],
    'Locustellidae': ['Sylviidae'],
    'Paradoxornithidae': ['Sylviidae', 'Timaliidae'],
  };

  /// Resolves deduplicated Commons-searchable taxonomic family names for [sci],
  /// combining `_family`, [traitsFamily], and taxonomic family synonyms.
  @visibleForTesting
  static List<String> resolveFamilyNames(String sci, {String? traitsFamily}) {
    final genus = sci.trim().split(RegExp(r'\s+')).first;
    final base = <String>[];
    void addUnique(String? name) {
      final t = name?.trim() ?? '';
      if (t.isNotEmpty && !base.contains(t)) base.add(t);
    }

    addUnique(_family[genus]);
    addUnique(traitsFamily);

    final out = <String>[...base];
    for (final fam in base) {
      final syns = _familySynonyms[fam];
      if (syns == null) continue;
      for (final syn in syns) {
        if (!out.contains(syn)) out.add(syn);
      }
    }
    return out;
  }

  /// Commons files much of the older work beyond birds by genus or by
  /// family; this is the way back up to them (the page's FAMILY).
  static const _family = {
    'Pipistrellus': 'Vespertilionidae', 'Myotis': 'Vespertilionidae', 'Nyctalus': 'Vespertilionidae',
    'Plecotus': 'Vespertilionidae', 'Eptesicus': 'Vespertilionidae', 'Barbastella': 'Vespertilionidae',
    'Rhinolophus': 'Rhinolophidae',
    'Vulpes': 'Canidae', 'Canis': 'Canidae',
    'Meles': 'Mustelidae', 'Martes': 'Mustelidae', 'Mustela': 'Mustelidae', 'Lutra': 'Mustelidae',
    'Erinaceus': 'Erinaceidae', 'Talpa': 'Talpidae', 'Sorex': 'Soricidae',
    'Sciurus': 'Sciuridae', 'Oryctolagus': 'Leporidae', 'Lepus': 'Leporidae',
    'Capreolus': 'Cervidae', 'Cervus': 'Cervidae', 'Dama': 'Cervidae', 'Muntiacus': 'Cervidae',
    'Apodemus': 'Muridae', 'Rattus': 'Muridae', 'Microtus': 'Cricetidae',
    'Rana': 'Ranidae', 'Bufo': 'Bufonidae', 'Pelophylax': 'Ranidae',
  };

  // ---- fetching, once ------------------------------------------------------

  /// The picture at [url], from the device if it is here already (deduplicates
  /// concurrent fetches of the same URL, and refreshes bundled `asset:` files
  /// whenever their byte length changes across app builds).
  Future<File> _fetch(String url) async {
    final file = File('${dir.path}/${_name(url)}');
    final isAsset = url.startsWith('asset:');
    if (!isAsset && await file.exists() && await file.length() > 0) return file;
    return _fetching[url] ??= () async {
      try {
        final Uint8List bytes;
        if (isAsset) {
          final data = await rootBundle.load(url.substring(6));
          if (await file.exists() && await file.length() == data.lengthInBytes) {
            return file;
          }
          bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
        } else {
          if (await file.exists() && await file.length() > 0) return file;
          bytes = await _bytes(url);
        }
        final part = File('${file.path}.part');
        await part.writeAsBytes(bytes, flush: true);
        return await part.rename(file.path);
      } finally {
        _fetching.remove(url);
      }
    }();
  }

  /// JSON kept a week under [name]; an older copy is better than none.
  Future<dynamic> _json(String url, String name) async {
    final file = File('${dir.path}/$name');
    final fresh = await file.exists() &&
        DateTime.now().difference(await file.lastModified()) < const Duration(days: 7);
    if (!fresh) {
      try {
        await file.writeAsBytes(await _bytes(url), flush: true);
      } catch (e) {
        if (!await file.exists()) rethrow;
      }
    }
    return jsonDecode(await file.readAsString());
  }

  Future<Uint8List> _bytes(String url) async {
    final req = await _client.getUrl(Uri.parse(url));
    final res = await req.close().timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) {
      await res.drain<void>();
      throw HttpException('${res.statusCode}', uri: Uri.parse(url));
    }
    final all = BytesBuilder(copy: false);
    await for (final chunk in res) {
      all.add(chunk);
    }
    return all.takeBytes();
  }

  /// A file name for a URL: two FNV-1a hashes of it, in hex.
  static String _name(String url) {
    int fnv(int seed) {
      var h = seed;
      for (final c in url.codeUnits) {
        h = ((h ^ c) * 0x01000193) & 0xFFFFFFFF;
      }
      return h;
    }

    String hex(int v) => v.toRadixString(16).padLeft(8, '0');
    return '${hex(fnv(0x811C9DC5))}${hex(fnv(0x9747B28C))}';
  }

  void close() {
    if (_foundSaveTimer != null) _flushFound();
    _client.close(force: true);
  }
}

// compute() takes one argument: the pixels and their size.
CutOut? _cutOutOnIsolate((Uint8List, int, int) a) => cutOutFigure(a.$1, a.$2, a.$3);

/// The page's blurbFrom: the second and third sentences of a Wikipedia
/// summary (the first is mostly other names), or just the second when the
/// two run past 340 characters.
String blurbFrom(String t) {
  t = t.replaceAll(RegExp(r'\s+'), ' ').trim();
  final found = RegExp(r'.+?[a-z\)\]"’”]\.(?=\s+[A-Z]|$)').allMatches(t).map((m) => m.group(0)!.trim()).toList();
  final parts = found.isEmpty ? [t] : found;
  if (parts.length < 2) return parts.first;
  final two = parts[1] + (parts.length > 2 ? ' ${parts[2]}' : '');
  return two.length <= 340 ? two : parts[1];
}
