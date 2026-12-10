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
  const PlateArt(this.file, this.from, this.aspect, {this.tint = false, this.cut = false});

  final File file;
  final PlateCandidate from;

  /// Width over height, for the collage.
  final double aspect;

  /// Draw it multiplied with the paper colour.
  final bool tint;

  /// [file] is the figure cut out of the plate on this device.
  final bool cut;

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

  /// `'chosen'`, `'codex_server'`, `'custom'`, `'fugleramme'`, `'commons_hit'`,
  /// `'commons_empty'`, `'http_429'`, `'rejected'`, `'error'`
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
  static const bundledBatCredit = 'Dr. Rose Pipistrelle. Bat cut-out for birdsongs.ai.';

  static const _art = 'https://raw.githubusercontent.com/arnegiacomo/fugleramme/main/assets';
  static const _commons = 'https://commons.wikimedia.org';
  static const _artists = {
    'gould': 'John Gould',
    'vonwright': 'The von Wright brothers, Svenska Fåglar',
    'audubon': 'John James Audubon',
    'fuertes': 'Louis Agassiz Fuertes',
    'dresser': 'H. E. Dresser, A History of the Birds of Europe',
    'keulemans': 'J. G. Keulemans',
    'wilson': 'Alexander Wilson',
    'levaillant': 'François Levaillant',
    'swainson': 'William Swainson',
  };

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
  Future<void>? _manifestLoad;
  final Map<String, List<String>> _cutouts = {}; // slug -> manifest keys, best first
  final Map<String, String> _cutoutSource = {}; // manifest key -> artist key
  final Map<String, String> _cutoutPage = {};
  Map<String, dynamic> _alias = {};
  Map<String, dynamic> _found = {};
  Map<String, dynamic> _choices = {};
  Map<String, dynamic>? _wiki;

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

  /// True when [sci] already has a Codex server configured, saved choice,
  /// ready-made Fugleramme cut-out, or cached Commons lookup (so it can stream
  /// on Codex's fast lane without waiting behind Commons category API calls).
  bool isFastLane(String sci) {
    if (_codexServerUrl.isNotEmpty) return true;
    if (_choices.containsKey(sci)) return true;
    if (hasCutout(sci)) return true;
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
        PlateCandidate(u, ready: false, credit: 'Curated custom illustration.'),
      for (final key in keys)
        PlateCandidate(
          '$_art/artwork/classic/$key',
          ready: true,
          credit: '${_artists[_cutoutSource[key]] == null ? '' : '${_artists[_cutoutSource[key]]}. '}'
              'Cut-out from the Fugleramme project, CC BY-SA 4.0.',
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
        final art = await load(PlateCandidate(prefUrl, ready: false, credit: 'Curated plate.'), style);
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
    // 3. Fallback: look up Wikimedia Commons plates only when no cut-out exists.
    try {
      final commons = await _commonsPlates(sci, common);
      final valid = curation == null
          ? commons
          : [for (final c in commons) if (!curation!.isImageRejected(sci, c.url)) c];
      if (valid.isEmpty) {
        _logDiag(sci, commons.isEmpty ? 'commons_empty' : 'rejected',
            commons.isEmpty ? 'No Commons illustration category found' : 'All candidates rejected');
        return null;
      }
      final art = await load(valid.first, style);
      _logDiag(sci, 'commons_hit', valid.first.credit);
      return art;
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
  /// bundled bat cut-outs, then Fugleramme cut-outs, then up to twelve from
  /// Commons — filtering out any URL flagged as wrong in [curation].
  Future<List<PlateCandidate>> candidates(String sci, String common) async {
    await Future.wait([
      _bundledBatsLoad ??= _loadBundledBats(),
      _manifestLoad ??= _loadManifest(),
    ]);
    final keys = _cutoutKeysFor(sci);
    final customUrls = curation?.of(sci)?.customImageUrls ?? const <String>[];
    final out = <PlateCandidate>[
      for (final u in customUrls)
        PlateCandidate(u, ready: false, credit: 'Curated custom illustration.'),
      ..._bundledBatCandidates(sci),
      for (final key in keys)
        PlateCandidate(
          '$_art/artwork/classic/$key',
          ready: true,
          credit: '${_artists[_cutoutSource[key]] == null ? '' : '${_artists[_cutoutSource[key]]}. '}'
              'Cut-out from the Fugleramme project, CC BY-SA 4.0.',
          page: _cutoutPage[key],
        ),
    ];
    try {
      out.addAll(await _commonsPlates(sci, common));
    } catch (e) {
      debugPrint('commons $sci: $e');
    }
    if (curation != null) {
      out.removeWhere((c) => curation!.isImageRejected(sci, c.url));
    }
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
    return _asked['${style.name}|${parts ? 'p' : ''}|$sci'] =
        load(c, style).then<PlateArt?>((a) => a).catchError((Object e) {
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

  /// Loads bundled bat plates and the Fugleramme cut-out manifest & alias map once.
  Future<void> ensureManifest() => Future.wait([
        _bundledBatsLoad ??= _loadBundledBats(),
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

  /// What Commons has for a species, best first. The species' own
  /// illustrations category, then its genus', then its family's (mammals).
  Future<List<PlateCandidate>> _commonsPlates(String sci, String common) async {
    // kept apart when skulls, wings and eggs are offered, as the page does
    final key = '${parts ? 'p.' : ''}$sci';
    final had = _found[key];
    final now = DateTime.now().millisecondsSinceEpoch;
    if (had is Map && had['v'] is List && now - ((had['t'] as num?) ?? 0) < 30 * 86400000) {
      return [
        for (final v in had['v'] as List)
          if (v is Map) PlateCandidate.fromJson(v.cast<String, dynamic>())
      ];
    }
    final genus = sci.split(RegExp(r'\s+')).first;
    var best = <PlateCandidate>[];
    final family = _family[genus];
    for (final (name, kin) in [
      (sci, ''),
      (genus, ' A plate of the same genus.'),
      if (family != null) (family, ' A plate of the same family.'),
    ]) {
      for (final cat in ['$name (illustrations)', '$name illustrations']) {
        best = await _commonsCategory(cat, sci, common, kin);
        if (best.isNotEmpty) break;
      }
      if (best.isNotEmpty) break;
    }
    _found[key] = {
      't': now,
      'v': [for (final c in best) c.toJson()]
    };
    _scheduleFoundSave();
    return best;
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
      scored.add((
        score,
        PlateCandidate(ii['thumburl'] as String,
            ready: false,
            credit: '${title.replaceFirst(RegExp(r'\.\w+$'), '')}. Wikimedia Commons.$kin',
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
  /// concurrent fetches of the same URL).
  Future<File> _fetch(String url) async {
    final file = File('${dir.path}/${_name(url)}');
    if (await file.exists() && await file.length() > 0) return file;
    return _fetching[url] ??= () async {
      try {
        if (await file.exists() && await file.length() > 0) return file;
        final Uint8List bytes;
        if (url.startsWith('asset:')) {
          final data = await rootBundle.load(url.substring(6));
          bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
        } else {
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
