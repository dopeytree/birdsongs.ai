import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart' as sq;

import '../engine/taxonomy_canonicalizer.dart';

/// Pre-verified reference audio pick stored in bundled SQLite (`reference_audio`).
class CuratedAudioClip {
  const CuratedAudioClip({
    required this.slot,
    required this.xcId,
    required this.url,
    required this.label,
    required this.source,
    this.pageUrl,
    this.recordist = '',
    this.location = '',
    this.license = '',
    this.startSec = 0.0,
    this.endSec = 6.0,
    this.qaScore = 0.0,
  });

  final int slot;
  final String xcId;
  final String url;
  final String? pageUrl;
  final String label;
  final String source;
  final String recordist;
  final String location;
  final String license;
  final double startSec;
  final double endSec;
  final double qaScore;

  factory CuratedAudioClip.fromSqlRow(sq.Row r) => CuratedAudioClip(
        slot: (r['slot'] as num?)?.toInt() ?? 1,
        xcId: (r['xc_id'] as String?) ?? '',
        url: (r['url'] as String?) ?? '',
        pageUrl: r['page_url'] as String?,
        label: (r['label'] as String?) ?? 'Recording',
        source: (r['source'] as String?) ?? 'Xeno-canto',
        recordist: (r['recordist'] as String?) ?? '',
        location: (r['location'] as String?) ?? '',
        license: (r['license'] as String?) ?? '',
        startSec: (r['start_sec'] as num?)?.toDouble() ?? 0.0,
        endSec: (r['end_sec'] as num?)?.toDouble() ?? 6.0,
        qaScore: (r['qa_score'] as num?)?.toDouble() ?? 0.0,
      );
}

/// Circular mean hour of day (`0.0` to `< 24.0`) from a 24-hour count histogram.
/// Uses circular statistics so nocturnal birds active at 23:00 and 01:00 average
/// cleanly to ~00:00 instead of 12:00 noon. Returns null if [hours] has no calls.
double? circularMeanHour(List<int> hours) {
  if (hours.length < 24) return null;
  var sinSum = 0.0, cosSum = 0.0, total = 0;
  for (var h = 0; h < 24; h++) {
    final c = hours[h];
    if (c <= 0) continue;
    // Use the middle of each hour bin (h + 0.5).
    final rad = ((h + 0.5) / 24.0) * 2.0 * math.pi;
    sinSum += c * math.sin(rad);
    cosSum += c * math.cos(rad);
    total += c;
  }
  if (total == 0) return null;
  var angle = math.atan2(sinSum, cosSum);
  if (angle < 0) angle += 2.0 * math.pi;
  return (angle / (2.0 * math.pi)) * 24.0;
}

/// Format a mean activity hour (`0..24`) for the bird card, e.g. `around 06:30 (dawn)`.
String formatActiveHour(double hour) {
  final totalMin = ((hour % 24) * 60).round() % (24 * 60);
  final h = totalMin ~/ 60;
  final m = (totalMin % 60 ~/ 5) * 5; // nearest 5 min reads naturally
  final hh = h.toString().padLeft(2, '0');
  final mm = m.toString().padLeft(2, '0');
  final band = switch (h) {
    >= 4 && < 8 => 'dawn',
    >= 8 && < 12 => 'morning',
    >= 12 && < 17 => 'afternoon',
    >= 17 && < 21 => 'dusk',
    _ => 'night',
  };
  return 'around $hh:$mm ($band)';
}

/// Format body mass in grams cleanly (e.g. `84 mg`, `8.4 g`, `420 g`, `5.5 kg`, `1.2 t`).
String formatWeight(double grams) {
  if (grams >= 1000000) return '${(grams / 1000000).toStringAsFixed(1)} t';
  if (grams >= 1000) return '${(grams / 1000).toStringAsFixed(1)} kg';
  if (grams >= 10) return '${grams.round()} g';
  if (grams >= 1.0) return '${grams.toStringAsFixed(1)} g';
  final mg = grams * 1000.0;
  if (mg >= 10) return '${mg.round()} mg';
  return '${mg.toStringAsFixed(1)} mg';
}

/// Format wingspan in cm cleanly (e.g. `22 cm`, `135 cm`).
String formatWingspan(double cm) {
  if (cm >= 10) return '${cm.round()} cm';
  return '${cm.toStringAsFixed(1)} cm';
}

/// Biological traits, taxonomy, ecology, conservation & media pointers for one species.
/// Primary data is bundled in SQLite (`assets/data/species.db.gz`), with live
/// Wikidata/GBIF enrichment kept as a disk-cached fallback for unlisted taxa.
class SpeciesTrait {
  const SpeciesTrait({
    this.massGrams,
    this.lengthCm,
    this.wingspanCm,
    this.iucnRank,
    this.gbifCount,
    this.order,
    this.family,
    this.region,
    this.commonName,
    this.taxonClass,
    this.authority,
    this.gbifKey,
    this.wikidataId,
    this.massEstimated = false,
    this.wingMm,
    this.beakMm,
    this.tailMm,
    this.tarsusMm,
    this.handWingIndex,
    this.habitat,
    this.habitatDensity,
    this.lifestyle,
    this.diet,
    this.foragingStrata,
    this.activity,
    this.migration,
    this.nestType,
    this.clutchMin,
    this.clutchMax,
    this.incubationDays,
    this.fledgingDays,
    this.broodsPerYear,
    this.lifespanYears,
    this.breedingMonths,
    this.colourTags,
    this.colourSortKey,
    this.bocc5,
    this.schedule1 = false,
    this.fuglerammeSlug,
    this.hasBundledBatPlate = false,
    this.wikiTitle,
    this.wingspanEstimated = false,
    this.massSource,
    this.spanSource,
    this.lenSource,
    this.beakColour,
    this.legColour,
    this.ukBreeding,
    this.ukWintering,
    this.ukMonths,
    this.rspbSlug,
    this.wikiUrl,
    this.wikiBlurb,
    this.wikiParagraph2,
  });

  final double? massGrams;
  final double? lengthCm;
  final double? wingspanCm;

  /// Higher = more threatened: CR=5, EN=4, VU=3, NT=2, LC=1, unknown=null.
  final int? iucnRank;

  /// Total occurrence records in GBIF (fewer = rarer).
  final int? gbifCount;

  /// Taxonomic order and family (from AVONET / GBIF), e.g. Passeriformes / Turdidae.
  final String? order;
  final String? family;

  /// Native range / endemic region (from Wikidata), e.g. "Europe", "Palearctic".
  final String? region;

  final String? commonName;
  final String? taxonClass;
  final String? authority;
  final int? gbifKey;
  final String? wikidataId;
  final bool massEstimated;
  final double? wingMm;
  final double? beakMm;
  final double? tailMm;
  final double? tarsusMm;
  final double? handWingIndex;
  final String? habitat;
  final int? habitatDensity;
  final String? lifestyle;
  final String? diet;
  final String? foragingStrata;
  final String? activity;
  final String? migration;
  final String? nestType;
  final double? clutchMin;
  final double? clutchMax;
  final double? incubationDays;
  final double? fledgingDays;
  final double? broodsPerYear;
  final double? lifespanYears;
  final List<int>? breedingMonths;
  final List<String>? colourTags;
  final double? colourSortKey;
  final String? bocc5;
  final bool schedule1;
  final String? fuglerammeSlug;
  final bool hasBundledBatPlate;
  final String? wikiTitle;
  final bool wingspanEstimated;
  final String? massSource;
  final String? spanSource;
  final String? lenSource;
  final String? beakColour;
  final String? legColour;
  final String? ukBreeding;
  final String? ukWintering;
  final List<int>? ukMonths;
  final String? rspbSlug;
  final String? wikiUrl;
  final String? wikiBlurb;
  final String? wikiParagraph2;

  /// Comparable rarity score: lower = rarer (threatened IUCN species first,
  /// then fewest GBIF records). Null when not yet fetched.
  double? get rarityScore {
    if (gbifCount == null && iucnRank == null) return null;
    final tier = iucnRank != null ? (5 - iucnRank!).toDouble() : 4.5;
    final occ = (gbifCount ?? 10000000).clamp(0, 100000000).toDouble();
    return tier * 1e9 + occ;
  }

  /// Taxonomic sort key grouping related species together (Order | Family | Sci).
  String taxonomicKey(String sci) {
    final o = (order ?? 'zzz').toLowerCase();
    final f = (family ?? 'zzz').toLowerCase();
    return '$o|$f|${sci.toLowerCase()}';
  }

  /// Merge this (e.g. runtime-cached) trait over a bundled [fallback], preserving
  /// any field missing on [this] from [fallback].
  SpeciesTrait mergeOver(SpeciesTrait fallback) => SpeciesTrait(
        massGrams: massGrams ?? fallback.massGrams,
        lengthCm: lengthCm ?? fallback.lengthCm,
        wingspanCm: wingspanCm ?? fallback.wingspanCm,
        iucnRank: iucnRank ?? fallback.iucnRank,
        gbifCount: gbifCount ?? fallback.gbifCount,
        order: order ?? fallback.order,
        family: family ?? fallback.family,
        region: region ?? fallback.region,
        commonName: commonName ?? fallback.commonName,
        taxonClass: taxonClass ?? fallback.taxonClass,
        authority: authority ?? fallback.authority,
        gbifKey: gbifKey ?? fallback.gbifKey,
        wikidataId: wikidataId ?? fallback.wikidataId,
        massEstimated: massGrams != null ? massEstimated : fallback.massEstimated,
        wingMm: wingMm ?? fallback.wingMm,
        beakMm: beakMm ?? fallback.beakMm,
        tailMm: tailMm ?? fallback.tailMm,
        tarsusMm: tarsusMm ?? fallback.tarsusMm,
        handWingIndex: handWingIndex ?? fallback.handWingIndex,
        habitat: habitat ?? fallback.habitat,
        habitatDensity: habitatDensity ?? fallback.habitatDensity,
        lifestyle: lifestyle ?? fallback.lifestyle,
        diet: diet ?? fallback.diet,
        foragingStrata: foragingStrata ?? fallback.foragingStrata,
        activity: activity ?? fallback.activity,
        migration: migration ?? fallback.migration,
        nestType: nestType ?? fallback.nestType,
        clutchMin: clutchMin ?? fallback.clutchMin,
        clutchMax: clutchMax ?? fallback.clutchMax,
        incubationDays: incubationDays ?? fallback.incubationDays,
        fledgingDays: fledgingDays ?? fallback.fledgingDays,
        broodsPerYear: broodsPerYear ?? fallback.broodsPerYear,
        lifespanYears: lifespanYears ?? fallback.lifespanYears,
        breedingMonths: breedingMonths ?? fallback.breedingMonths,
        colourTags: colourTags ?? fallback.colourTags,
        colourSortKey: colourSortKey ?? fallback.colourSortKey,
        bocc5: bocc5 ?? fallback.bocc5,
        schedule1: schedule1 || fallback.schedule1,
        fuglerammeSlug: fuglerammeSlug ?? fallback.fuglerammeSlug,
        hasBundledBatPlate: hasBundledBatPlate || fallback.hasBundledBatPlate,
        wikiTitle: wikiTitle ?? fallback.wikiTitle,
        wingspanEstimated: wingspanCm != null ? wingspanEstimated : fallback.wingspanEstimated,
        massSource: massGrams != null ? (massSource ?? fallback.massSource) : fallback.massSource,
        spanSource: wingspanCm != null ? (spanSource ?? fallback.spanSource) : fallback.spanSource,
        lenSource: lengthCm != null ? (lenSource ?? fallback.lenSource) : fallback.lenSource,
        beakColour: beakColour ?? fallback.beakColour,
        legColour: legColour ?? fallback.legColour,
        ukBreeding: ukBreeding ?? fallback.ukBreeding,
        ukWintering: ukWintering ?? fallback.ukWintering,
        ukMonths: ukMonths ?? fallback.ukMonths,
        rspbSlug: rspbSlug ?? fallback.rspbSlug,
        wikiUrl: wikiUrl ?? fallback.wikiUrl,
        wikiBlurb: wikiBlurb ?? fallback.wikiBlurb,
        wikiParagraph2: wikiParagraph2 ?? fallback.wikiParagraph2,
      );

  Map<String, dynamic> toJson() => {
        if (massGrams != null) 'massGrams': massGrams,
        if (lengthCm != null) 'lengthCm': lengthCm,
        if (wingspanCm != null) 'wingspanCm': wingspanCm,
        if (iucnRank != null) 'iucnRank': iucnRank,
        if (gbifCount != null) 'gbifCount': gbifCount,
        if (order != null) 'order': order,
        if (family != null) 'family': family,
        if (region != null) 'region': region,
      };

  static SpeciesTrait fromJson(Map<String, dynamic> j) => SpeciesTrait(
        massGrams: (j['massGrams'] as num?)?.toDouble(),
        lengthCm: (j['lengthCm'] as num?)?.toDouble(),
        wingspanCm: (j['wingspanCm'] as num?)?.toDouble(),
        iucnRank: (j['iucnRank'] as num?)?.toInt(),
        gbifCount: (j['gbifCount'] as num?)?.toInt(),
        order: j['order'] as String?,
        family: j['family'] as String?,
        region: j['region'] as String?,
      );

  static SpeciesTrait fromSqlRow(sq.Row r) {
    List<int>? parseMonths(Object? raw) {
      if (raw is! String || raw.isEmpty) return null;
      final out = <int>[];
      for (final tok in raw.split(',')) {
        final v = int.tryParse(tok.trim());
        if (v != null) out.add(v);
      }
      return out.isEmpty ? null : out;
    }

    List<String>? parseTags(Object? raw) {
      if (raw is! String || raw.isEmpty) return null;
      final out = [for (final s in raw.split(',')) if (s.trim().isNotEmpty) s.trim()];
      return out.isEmpty ? null : out;
    }

    return SpeciesTrait(
      massGrams: (r['mass_g'] as num?)?.toDouble(),
      lengthCm: (r['length_cm'] as num?)?.toDouble(),
      wingspanCm: (r['wingspan_cm'] as num?)?.toDouble(),
      iucnRank: (r['iucn_rank'] as num?)?.toInt(),
      gbifCount: (r['gbif_count'] as num?)?.toInt(),
      order: r['order_name'] as String?,
      family: r['family'] as String?,
      region: r['region'] as String?,
      commonName: r['common'] as String?,
      taxonClass: r['taxon_class'] as String?,
      authority: r['authority'] as String?,
      gbifKey: (r['gbif_key'] as num?)?.toInt(),
      wikidataId: r['wikidata_id'] as String?,
      massEstimated: (r['mass_est'] as num?)?.toInt() == 1,
      wingMm: (r['wing_mm'] as num?)?.toDouble(),
      beakMm: (r['beak_mm'] as num?)?.toDouble(),
      tailMm: (r['tail_mm'] as num?)?.toDouble(),
      tarsusMm: (r['tarsus_mm'] as num?)?.toDouble(),
      handWingIndex: (r['hwi'] as num?)?.toDouble(),
      habitat: r['habitat'] as String?,
      habitatDensity: (r['habitat_density'] as num?)?.toInt(),
      lifestyle: r['lifestyle'] as String?,
      diet: r['diet'] as String?,
      foragingStrata: r['strata'] as String?,
      activity: r['activity'] as String?,
      migration: r['migration'] as String?,
      nestType: r['nest_type'] as String?,
      clutchMin: (r['clutch_min'] as num?)?.toDouble(),
      clutchMax: (r['clutch_max'] as num?)?.toDouble(),
      incubationDays: (r['incubation_d'] as num?)?.toDouble(),
      fledgingDays: (r['fledging_d'] as num?)?.toDouble(),
      broodsPerYear: (r['broods'] as num?)?.toDouble(),
      lifespanYears: (r['lifespan_y'] as num?)?.toDouble(),
      breedingMonths: parseMonths(r['breeding_months']),
      colourTags: parseTags(r['colour_tags']),
      colourSortKey: (r['colour_sort_key'] as num?)?.toDouble(),
      bocc5: r['bocc5'] as String?,
      schedule1: (r['schedule1'] as num?)?.toInt() == 1,
      fuglerammeSlug: r['fugleramme_slug'] as String?,
      hasBundledBatPlate: (r['bat_plate'] as num?)?.toInt() == 1,
      wikiTitle: r['wiki_title'] as String?,
      wingspanEstimated: (r['span_est'] as num?)?.toInt() == 1,
      massSource: r['mass_source'] as String?,
      spanSource: r['span_source'] as String?,
      lenSource: r['len_source'] as String?,
      beakColour: r['beak_colour'] as String?,
      legColour: r['leg_colour'] as String?,
      ukBreeding: r['uk_breeding'] as String?,
      ukWintering: r['uk_wintering'] as String?,
      ukMonths: parseMonths(r['uk_months']),
      rspbSlug: r['rspb_slug'] as String?,
      wikiUrl: r['wiki_url'] as String?,
      wikiBlurb: r['wiki_blurb'] as String?,
      wikiParagraph2: r['wiki_p2'] as String?,
    );
  }
}

/// Bundled SQLite + on-disk cached trait, taxonomy & rarity lookup for species sorting and cards.
class SpeciesTraits extends ChangeNotifier {
  SpeciesTraits._(this._file);

  @visibleForTesting
  SpeciesTraits.forTesting(File file) : _file = file;

  static const int _maxMemCacheEntries = 2000;

  final File _file;
  final Map<String, SpeciesTrait> _cache = {};
  final Map<String, SpeciesTrait> _fallbackBundled = {};
  final Map<String, SpeciesTrait> _dbMemCache = {};
  final Map<String, String> _resolvedCanonical = {};
  final Map<String, String> _runtimeAliases = {};
  final Set<String> _dbMissCache = {};
  final Set<String> _wikiAsked = {};
  final Set<String> _gbifAsked = {};
  bool _wikiBusy = false;
  bool _gbifBusy = false;
  final List<String> _wikiQueue = [];
  final List<String> _gbifQueue = [];
  Timer? _saveTimer;

  sq.Database? _db;
  sq.PreparedStatement? _stmtSpecies;
  sq.PreparedStatement? _stmtExactCommon;
  sq.PreparedStatement? _stmtExactSci;
  sq.PreparedStatement? _stmtAlias;
  sq.PreparedStatement? _stmtSearch;
  sq.PreparedStatement? _stmtRefAudio;
  sq.PreparedStatement? _stmtKnownSpecies;
  final Map<int, List<({String sci, String common})>> _knownSpeciesCache = {};
  int _dbSpeciesCount = 0;
  int _dbMassCount = 0;

  static SpeciesTraits? _active;
  static SpeciesTraits? get active => _active;

  static Future<SpeciesTraits> open() async {
    final base = await getApplicationCacheDirectory();
    final file = File('${base.path}/species_traits.json');
    final store = SpeciesTraits._(file);
    try {
      final bundledDb = await rootBundle.load('assets/data/species.db.gz');
      final gzBytes = bundledDb.buffer.asUint8List(bundledDb.offsetInBytes, bundledDb.lengthInBytes);
      store.loadBundledDatabaseFromGzip(
        gzBytes,
        File('${base.path}/species.db'),
        digestFile: File('${base.path}/species.db.sha256'),
      );
    } catch (_) {
      // Optional asset in headless unit tests, or fallback to legacy weights JSON if present.
      try {
        final bundledRaw = await rootBundle.loadString('assets/data/species_weights.json');
        store.loadBundledMassFromJson(bundledRaw);
      } catch (_) {}
    }
    try {
      if (await file.exists()) {
        final raw = jsonDecode(await file.readAsString());
        if (raw is Map) {
          for (final e in raw.entries) {
            if (e.key is String && e.value is Map) {
              store._cache[e.key as String] =
                  SpeciesTrait.fromJson((e.value as Map).cast<String, dynamic>());
            }
          }
        }
      }
    } catch (e) {
      debugPrint('species_traits read: $e');
    }
    return store;
  }

  /// Decompress [gzBytes] to [targetDbFile] only when missing or SHA-256 differs,
  /// then open it read-only via SQLite.
  @visibleForTesting
  void loadBundledDatabaseFromGzip(
    Uint8List gzBytes,
    File targetDbFile, {
    File? digestFile,
  }) {
    final digest = sha256.convert(gzBytes).toString();
    final cachedDigest = (digestFile != null && digestFile.existsSync())
        ? digestFile.readAsStringSync().trim()
        : null;
    final wasCached = targetDbFile.existsSync() && cachedDigest == digest;
    void extract() {
      targetDbFile.parent.createSync(recursive: true);
      final rawBytes = gzip.decode(gzBytes);
      final tmp = File('${targetDbFile.path}.tmp');
      tmp.writeAsBytesSync(rawBytes, flush: true);
      tmp.renameSync(targetDbFile.path);
      if (digestFile != null) {
        final dTmp = File('${digestFile.path}.tmp');
        dTmp.writeAsStringSync('$digest\n', flush: true);
        dTmp.renameSync(digestFile.path);
      }
    }

    if (!wasCached) {
      extract();
    }
    try {
      openBundledDatabase(targetDbFile);
    } catch (_) {
      if (!wasCached) rethrow;
      extract();
      openBundledDatabase(targetDbFile);
    }
  }

  /// Open an uncompressed SQLite species database [dbFile] in read-only mode.
  @visibleForTesting
  void openBundledDatabase(File dbFile) {
    _closeDb();
    final db = sq.sqlite3.open(dbFile.path, mode: sq.OpenMode.readOnly);
    sq.PreparedStatement? stmtSpecies;
    sq.PreparedStatement? stmtExactCommon;
    sq.PreparedStatement? stmtExactSci;
    sq.PreparedStatement? stmtAlias;
    sq.PreparedStatement? stmtSearch;
    sq.PreparedStatement? stmtRefAudio;
    sq.PreparedStatement? stmtKnownSpecies;
    var dbSpeciesCount = 0;
    var dbMassCount = 0;
    try {
      stmtSpecies = db.prepare('SELECT * FROM species WHERE sci = ? LIMIT 1');
      stmtExactCommon = db.prepare('SELECT sci FROM species WHERE lower(common) = lower(?) LIMIT 1');
      stmtExactSci = db.prepare('SELECT sci FROM species WHERE lower(sci) = lower(?) LIMIT 1');
      stmtAlias = db.prepare('SELECT canonical FROM aliases WHERE alias = ? LIMIT 1');
      stmtSearch = db.prepare(
        'SELECT s.sci, s.common, s.family, s.habitat '
        'FROM species_fts f JOIN species s ON s.rowid = f.rowid '
        'WHERE species_fts MATCH ? ORDER BY rank LIMIT ?',
      );
      try {
        stmtRefAudio = db.prepare('SELECT * FROM reference_audio WHERE sci = ? ORDER BY slot ASC');
      } catch (_) {
        stmtRefAudio = null;
      }
      try {
        stmtKnownSpecies = db.prepare(
          'SELECT sci, common FROM species '
          "WHERE common IS NOT NULL AND common != '' "
          'ORDER BY (uk_breeding IS NOT NULL OR bocc5 IS NOT NULL OR rspb_slug IS NOT NULL) DESC, '
          '(wiki_blurb IS NOT NULL) DESC, COALESCE(gbif_count, 0) DESC '
          'LIMIT ?',
        );
      } catch (_) {
        stmtKnownSpecies = null;
      }
      final counts = db.select('SELECT COUNT(*) AS c, COUNT(mass_g) AS m FROM species');
      if (counts.isNotEmpty) {
        dbSpeciesCount = (counts.first['c'] as num?)?.toInt() ?? 0;
        dbMassCount = (counts.first['m'] as num?)?.toInt() ?? 0;
      }
    } catch (_) {
      stmtSpecies?.close();
      stmtExactCommon?.close();
      stmtExactSci?.close();
      stmtAlias?.close();
      stmtSearch?.close();
      stmtRefAudio?.close();
      stmtKnownSpecies?.close();
      db.close();
      rethrow;
    }
    _db = db;
    _active = this;
    _stmtSpecies = stmtSpecies;
    _stmtExactCommon = stmtExactCommon;
    _stmtExactSci = stmtExactSci;
    _stmtAlias = stmtAlias;
    _stmtSearch = stmtSearch;
    _stmtRefAudio = stmtRefAudio;
    _stmtKnownSpecies = stmtKnownSpecies;
    _dbSpeciesCount = dbSpeciesCount;
    _dbMassCount = dbMassCount;
  }

  /// Pre-verified A-grade Xeno-canto reference audio picks from bundled SQLite.
  List<CuratedAudioClip> referenceAudioFor(String rawSci) {
    final stmt = _stmtRefAudio;
    if (stmt == null || _db == null) return const [];
    final sci = rawSci.trim();
    if (sci.isEmpty) return const [];
    if (!_resolvedCanonical.containsKey(sci) && !_dbMissCache.contains(sci)) {
      _bundledOf(sci);
    }
    final target = _resolvedCanonical[sci] ?? TaxonomyCanonicalizer.canonical(sci);
    for (final cand in [target, if (target != sci) sci]) {
      final rows = stmt.select([cand]);
      if (rows.isNotEmpty) {
        return [for (final r in rows) CuratedAudioClip.fromSqlRow(r)];
      }
    }
    return const [];
  }

  /// Legacy fallback: populate body mass table from a flat `sci -> grams` JSON map.
  void loadBundledMassFromJson(String rawJson) {
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map) return;
      for (final e in decoded.entries) {
        if (e.key is String && e.value is num) {
          final v = (e.value as num).toDouble();
          if (v > 0 && v.isFinite) {
            _fallbackBundled[e.key as String] = SpeciesTrait(massGrams: v);
          }
        }
      }
    } catch (e) {
      debugPrint('species_weights decode: $e');
    }
  }

  @visibleForTesting
  void putTraitForTest(String sci, SpeciesTrait trait) {
    _cache[sci] = trait;
  }

  @visibleForTesting
  int get bundledSpeciesCount => _db != null ? _dbSpeciesCount : _fallbackBundled.length;

  @visibleForTesting
  int get bundledMassCount => _db != null
      ? _dbMassCount
      : _fallbackBundled.values.where((t) => t.massGrams != null).length;

  void _rememberDbHit(String sci, String canonical, SpeciesTrait trait) {
    if (_dbMemCache.length >= _maxMemCacheEntries) _dbMemCache.clear();
    if (_resolvedCanonical.length >= _maxMemCacheEntries) _resolvedCanonical.clear();
    _dbMemCache[sci] = trait;
    _dbMemCache[canonical] = trait;
    _resolvedCanonical[sci] = canonical;
  }

  SpeciesTrait? _queryDbRow(String candidate) {
    final stmt = _stmtSpecies;
    if (stmt == null) return null;
    final rows = stmt.select([candidate]);
    if (rows.isEmpty) return null;
    return SpeciesTrait.fromSqlRow(rows.first);
  }

  String? _queryAlias(String candidate) {
    final stmt = _stmtAlias;
    if (stmt == null) return null;
    final rows = stmt.select([candidate]);
    if (rows.isEmpty) return null;
    return rows.first['canonical'] as String?;
  }

  SpeciesTrait? _bundledOf(String rawSci) {
    final sci = rawSci.trim();
    if (sci.isEmpty) return null;

    final memHit = _dbMemCache[sci];
    if (memHit != null) return memHit;
    if (_dbMissCache.contains(sci)) return null;

    if (_db != null) {
      final candidates = <String>[
        sci,
        if (_runtimeAliases[sci] case final rt?) rt,
        if (TaxonomyCanonicalizer.canonical(sci) case final c when c != sci) c,
        if (TaxonomyCanonicalizer.v3ToLegacy[sci] case final leg? when leg != sci) leg,
      ];
      for (final cand in candidates) {
        final direct = _queryDbRow(cand);
        if (direct != null) {
          _rememberDbHit(sci, cand, direct);
          return direct;
        }
        final aliased = _queryAlias(cand);
        if (aliased != null) {
          final resolved = _queryDbRow(aliased);
          if (resolved != null) {
            _rememberDbHit(sci, aliased, resolved);
            return resolved;
          }
        }
      }
      if (_dbMissCache.length >= _maxMemCacheEntries) _dbMissCache.clear();
      _dbMissCache.add(sci);
      return null;
    }

    return _fallbackBundled[sci] ??
        _fallbackBundled[TaxonomyCanonicalizer.canonical(sci)] ??
        _fallbackBundled[TaxonomyCanonicalizer.v3ToLegacy[sci] ?? ''];
  }

  SpeciesTrait? of(String sci) {
    final bundled = _bundledOf(sci);
    final canon = _resolvedCanonical[sci.trim()];
    final cached = _cache[sci] ?? (canon != null ? _cache[canon] : null);
    if (cached == null) return bundled;
    if (bundled == null) return cached;
    return cached.mergeOver(bundled);
  }

  /// Offline exact case-insensitive lookup across common name, scientific name,
  /// and scientific aliases. Returns the canonical scientific name, or null.
  String? findSciExact(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty || _db == null) return null;
    try {
      final commonRows = _stmtExactCommon?.select([trimmed]);
      if (commonRows != null && commonRows.isNotEmpty) {
        return commonRows.first['sci'] as String?;
      }
      final sciRows = _stmtExactSci?.select([trimmed]);
      if (sciRows != null && sciRows.isNotEmpty) {
        return sciRows.first['sci'] as String?;
      }
      final aliased = _queryAlias(trimmed);
      if (aliased != null) {
        return _queryDbRow(aliased) != null ? aliased : null;
      }
    } catch (e) {
      debugPrint('species findSciExact: $e');
    }
    return null;
  }

  /// Returns up to [limit] known species prioritised by UK status, guide blurbs,
  /// and observation count (cached in memory per [limit]).
  List<({String sci, String common})> listKnownSpecies({int limit = 2500}) {
    final cached = _knownSpeciesCache[limit];
    if (cached != null) return cached;
    final stmt = _stmtKnownSpecies;
    if (stmt == null || _db == null) return const [];
    try {
      final rows = stmt.select([limit]);
      final list = <({String sci, String common})>[
        for (final r in rows)
          if ((r['common'] as String?)?.trim() case final c? when c.isNotEmpty)
            (sci: r['sci'] as String, common: c),
      ];
      _knownSpeciesCache[limit] = list;
      return list;
    } catch (e) {
      debugPrint('species listKnownSpecies: $e');
      return const [];
    }
  }

  /// Common names ordered for speech recogniser vocabulary biasing (`contextualStrings`).
  List<String> vocabularyNames({int limit = 200}) =>
      [for (final s in listKnownSpecies(limit: limit)) s.common];

  /// Offline full-text search across scientific name, common name, order, family,
  /// authority, habitat, diet, region, and colour tags.
  List<({String sci, String? common, String? family, String? habitat})> searchSpecies(
    String query, {
    int limit = 50,
  }) {
    final stmt = _stmtSearch;
    if (stmt == null) return const [];
    final tokens = RegExp(r'[A-Za-z0-9]+')
        .allMatches(query)
        .map((m) => m.group(0)!)
        .where((t) => t.isNotEmpty)
        .toList();
    if (tokens.isEmpty) return const [];
    final ftsQuery = tokens.map((t) => '"$t"*').join(' ');
    try {
      final rows = stmt.select([ftsQuery, limit]);
      return [
        for (final r in rows)
          (
            sci: r['sci'] as String,
            common: r['common'] as String?,
            family: r['family'] as String?,
            habitat: r['habitat'] as String?,
          ),
      ];
    } catch (e) {
      debugPrint('species_fts search: $e');
      return const [];
    }
  }

  /// Fetch all available Wikidata + GBIF fields for [scis] (used by BirdCard).
  void wantAll(Iterable<String> scis) {
    wantWikidata(scis);
    wantGbif(scis);
  }

  /// Fetch weight, wingspan, length, region & IUCN status from Wikidata when not already bundled.
  void wantWikidata(Iterable<String> scis) {
    var added = false;
    for (final sci in scis) {
      if (_wikiAsked.contains(sci)) continue;
      if (_bundledOf(sci) != null) continue;
      final cur = _cache[sci];
      final complete = cur != null &&
          cur.massGrams != null &&
          cur.wingspanCm != null &&
          cur.region != null &&
          cur.iucnRank != null;
      if (complete) continue;
      _wikiAsked.add(sci);
      _wikiQueue.add(sci);
      added = true;
    }
    if (added && !_wikiBusy) unawaited(_drainWiki());
  }

  /// Fetch taxonomic order, family & occurrence count from GBIF when not already bundled.
  void wantGbif(Iterable<String> scis) {
    var added = false;
    for (final sci in scis) {
      if (_gbifAsked.contains(sci)) continue;
      final bundled = _bundledOf(sci);
      final cur = _cache[sci];
      if ((bundled?.gbifCount != null || cur?.gbifCount != null) &&
          (bundled?.family != null || cur?.family != null)) {
        continue;
      }
      if (bundled != null && bundled.family != null) continue;
      _gbifAsked.add(sci);
      _gbifQueue.add(sci);
      added = true;
    }
    if (added && !_gbifBusy) unawaited(_drainGbif());
  }

  void wantRarity(Iterable<String> scis) => wantAll(scis);
  void wantSizeAndIucn(Iterable<String> scis) => wantWikidata(scis);

  Future<void> _drainWiki() async {
    _wikiBusy = true;
    try {
      while (_wikiQueue.isNotEmpty) {
        final batch = _wikiQueue.take(35).toList();
        _wikiQueue.removeRange(0, batch.length);
        await _fetchWikidataBatch(batch);
      }
    } finally {
      _wikiBusy = false;
    }
  }

  Future<void> _fetchWikidataBatch(List<String> scis) async {
    final values = scis
        .map((s) => '"${s.replaceAll(r'\', '').replaceAll('"', '')}"')
        .join(' ');
    final sparql = '''
SELECT ?sci
  (SAMPLE(?massKg) AS ?mass)
  (SAMPLE(?lenM) AS ?len)
  (SAMPLE(?spanM) AS ?span)
  (SAMPLE(?iucn) AS ?status)
  (SAMPLE(?rangeLabel) AS ?range)
  (SAMPLE(?endemicLabel) AS ?endemic)
WHERE {
  VALUES ?sci { $values }
  ?item wdt:P225 ?sci .
  OPTIONAL { ?item p:P2067/psn:P2067/wikibase:quantityAmount ?massKg . }
  OPTIONAL { ?item p:P2043/psn:P2043/wikibase:quantityAmount ?lenM . }
  OPTIONAL { ?item p:P2050/psn:P2050/wikibase:quantityAmount ?spanM . }
  OPTIONAL { ?item wdt:P141 ?iucn . }
  OPTIONAL {
    ?item wdt:P9714 ?r .
    ?r rdfs:label ?rangeLabel .
    FILTER(LANG(?rangeLabel) = "en")
  }
  OPTIONAL {
    ?item wdt:P183 ?e .
    ?e rdfs:label ?endemicLabel .
    FILTER(LANG(?endemicLabel) = "en")
  }
}
GROUP BY ?sci
''';
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
    try {
      final uri = Uri.https('query.wikidata.org', '/sparql', {'format': 'json', 'query': sparql});
      final req = await client.getUrl(uri);
      req.headers.set(HttpHeaders.userAgentHeader, 'BirdsongApp/0.1 (https://github.com/dopeytree/birdsongs.ai)');
      req.headers.set(HttpHeaders.acceptHeader, 'application/sparql-results+json');
      final res = await req.close().timeout(const Duration(seconds: 22));
      if (res.statusCode != 200) return;
      final body = jsonDecode(await res.transform(utf8.decoder).join()) as Map<String, dynamic>;
      final bindings = ((body['results'] as Map?)?['bindings'] as List?) ?? const [];
      var changed = false;
      for (final row in bindings) {
        if (row is! Map) continue;
        final sci = (row['sci'] as Map?)?['value'] as String?;
        if (sci == null) continue;
        double? numOf(String k) {
          final v = (row[k] as Map?)?['value'];
          return v is String ? double.tryParse(v) : null;
        }
        String? strOf(String k) {
          final v = (row[k] as Map?)?['value'];
          return v is String && v.trim().isNotEmpty ? v.trim() : null;
        }

        final massKg = numOf('mass');
        final lenM = numOf('len');
        final spanM = numOf('span');
        final iucn = _parseIucn(strOf('status'));
        final region = strOf('endemic') ?? strOf('range');
        final prev = _cache[sci];
        _cache[sci] = SpeciesTrait(
          massGrams: massKg != null ? massKg * 1000.0 : prev?.massGrams,
          lengthCm: lenM != null ? lenM * 100.0 : prev?.lengthCm,
          wingspanCm: spanM != null ? spanM * 100.0 : prev?.wingspanCm,
          iucnRank: iucn ?? prev?.iucnRank,
          gbifCount: prev?.gbifCount,
          order: prev?.order,
          family: prev?.family,
          region: region ?? prev?.region,
        );
        changed = true;
      }
      if (changed) {
        _scheduleSave();
        notifyListeners();
      }
    } catch (e) {
      debugPrint('wikidata traits: $e');
    } finally {
      client.close();
    }
  }

  int? _parseIucn(String? url) {
    if (url == null) return null;
    if (url.endsWith('Q219127')) return 5; // CR
    if (url.endsWith('Q11394')) return 4; // EN
    if (url.endsWith('Q278113')) return 3; // VU
    if (url.endsWith('Q719675')) return 2; // NT
    if (url.endsWith('Q211005')) return 1; // LC
    return null;
  }

  Future<void> _drainGbif() async {
    _gbifBusy = true;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      while (_gbifQueue.isNotEmpty) {
        final batch = _gbifQueue.take(6).toList();
        _gbifQueue.removeRange(0, batch.length);
        var changed = false;
        await Future.wait([
          for (final sci in batch)
            () async {
              try {
                final matchUri =
                    Uri.https('api.gbif.org', '/v1/species/match', {'name': sci, 'kingdom': 'Animalia'});
                final mReq = await client.getUrl(matchUri);
                mReq.headers.set(HttpHeaders.userAgentHeader, 'Birdsong/0.1 github.com/dopeytree/birdsong');
                final mRes = await mReq.close().timeout(const Duration(seconds: 12));
                if (mRes.statusCode != 200) return;
                final mJson = jsonDecode(await mRes.transform(utf8.decoder).join()) as Map<String, dynamic>;
                if (mJson['matchType'] == 'NONE' || mJson['matchType'] == null) return;
                final accepted = (mJson['species'] as String?) ?? (mJson['canonicalName'] as String?);
                if (accepted != null && accepted.isNotEmpty && accepted != sci && _db != null) {
                  if (_queryDbRow(accepted) != null) {
                    _runtimeAliases[sci] = accepted;
                    _dbMissCache.remove(sci);
                  }
                }
                final key = (mJson['speciesKey'] ?? mJson['acceptedUsageKey'] ?? mJson['usageKey']) as int?;
                final order = mJson['order'] as String?;
                final family = mJson['family'] as String?;
                int? count;
                if (key != null) {
                  final cUri = Uri.https('api.gbif.org', '/v1/occurrence/count', {'taxonKey': '$key'});
                  final cReq = await client.getUrl(cUri);
                  cReq.headers.set(HttpHeaders.userAgentHeader, 'Birdsong/0.1 github.com/dopeytree/birdsong');
                  final cRes = await cReq.close().timeout(const Duration(seconds: 12));
                  if (cRes.statusCode == 200) {
                    count = int.tryParse((await cRes.transform(utf8.decoder).join()).trim());
                  }
                }
                final prev = _cache[sci];
                _cache[sci] = SpeciesTrait(
                  massGrams: prev?.massGrams,
                  lengthCm: prev?.lengthCm,
                  wingspanCm: prev?.wingspanCm,
                  iucnRank: prev?.iucnRank,
                  gbifCount: count ?? prev?.gbifCount,
                  order: order ?? prev?.order,
                  family: family ?? prev?.family,
                  region: prev?.region,
                );
                changed = true;
              } catch (e) {
                debugPrint('gbif trait $sci: $e');
              }
            }(),
        ]);
        if (changed) {
          _scheduleSave();
          notifyListeners();
        }
      }
    } finally {
      client.close();
      _gbifBusy = false;
    }
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 2), () async {
      try {
        final out = {for (final e in _cache.entries) e.key: e.value.toJson()};
        await _file.writeAsString(jsonEncode(out));
      } catch (e) {
        debugPrint('species_traits save: $e');
      }
    });
  }

  void _closeDb() {
    if (identical(_active, this)) _active = null;
    _stmtSpecies?.close();
    _stmtSpecies = null;
    _stmtExactCommon?.close();
    _stmtExactCommon = null;
    _stmtExactSci?.close();
    _stmtExactSci = null;
    _stmtAlias?.close();
    _stmtAlias = null;
    _stmtSearch?.close();
    _stmtSearch = null;
    _stmtRefAudio?.close();
    _stmtRefAudio = null;
    _stmtKnownSpecies?.close();
    _stmtKnownSpecies = null;
    _knownSpeciesCache.clear();
    _db?.close();
    _db = null;
    _dbMemCache.clear();
    _resolvedCanonical.clear();
    _dbMissCache.clear();
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _closeDb();
    super.dispose();
  }
}
