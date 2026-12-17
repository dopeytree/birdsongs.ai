import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';
import 'package:phonon_speech/phonon_speech.dart';

import '../native/landmarks.dart';
import '../native/nearby_birds.dart';
import '../native/species_traits.dart';
import '../store/detection_store.dart';
import 'geo_advisor.dart';

/// Species referenced in a conversational turn.
typedef GuideSpeciesRef = ({String sci, String common});

/// Nearby named habitat or nature reserve returned by local spatial lookup.
typedef GuideHabitatSpot = ({String name, String kind, double distanceKm});

/// A single turn in the Ask Laura conversation history.
class GuideTurn {
  GuideTurn({
    required this.role,
    required this.text,
    this.species,
    this.sources = const [],
    this.usedLocalModel = false,
    this.correctedFrom,
    this.suggestions = const [],
    DateTime? at,
  }) : at = at ?? DateTime.now();

  /// `'user'` or `'assistant'`.
  final String role;
  final String text;
  final GuideSpeciesRef? species;
  final List<String> sources;
  final bool usedLocalModel;
  final String? correctedFrom;
  final List<GuideSpeciesRef> suggestions;
  final DateTime at;
}

/// Grounded response returned by [BirdGuide.ask].
class GuideAnswer {
  const GuideAnswer({
    required this.text,
    required this.spokenText,
    this.species,
    this.sources = const [],
    this.usedLocalModel = false,
    this.correctedFrom,
    this.suggestions = const [],
  });

  final String text;
  final String spokenText;
  final GuideSpeciesRef? species;
  final List<String> sources;
  final bool usedLocalModel;
  final String? correctedFrom;
  final List<GuideSpeciesRef> suggestions;
}

enum _QueryFocus {
  overview,
  whereWhen,
  sizeFacts,
  diet,
  status,
  personalWalk,
}

const _monthNames = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December',
];

const _stopWords = <String>{
  'a', 'about', 'all', 'an', 'and', 'any', 'are', 'around', 'ask', 'at', 'be',
  'big', 'bird', 'birds', 'by', 'call', 'calling', 'calls', 'can', 'closest',
  'common', 'conservation', 'could', 'day', 'did', 'do', 'does', 'eat', 'eats',
  'egg', 'eggs', 'endangered', 'fact', 'facts', 'family', 'feed', 'feeds', 'find',
  'food', 'for', 'from', 'get', 'give', 'go', 'guide', 'habitat', 'habitats',
  'have', 'heard', 'hear', 'heavy', 'here', 'how', 'i', 'in', 'info', 'information',
  'is', 'it', 'its', 'know', 'last', 'latin', 'laura', 'length', 'life', 'lifespan',
  'likely', 'live', 'lives', 'local', 'look', 'many', 'me', 'mean', 'migration',
  'month', 'months', 'more', 'most', 'much', 'my', 'name', 'near', 'nearby',
  'nearest', 'nest', 'night', 'nocturnal', 'of', 'often', 'old', 'on', 'one', 'or',
  'our', 'place', 'places', 'please', 'population', 'prey', 'rare', 'rarest',
  'recently', 'red', 'region', 'say', 'season', 'see', 'seen', 'session', 'she',
  'should', 'show', 'sing', 'sings', 'size', 'some', 'song', 'songs', 'sound',
  'sounds', 'species', 'spot', 'spotted', 'status', 'summer', 'tall', 'tell',
  'than', 'that', 'the', 'their', 'them', 'there', 'these', 'they', 'this', 'time',
  'times', 'to', 'today', 'uk', 'usually', 'walk', 'walks', 'was', 'weigh',
  'weight', 'were', 'what', 'whats', 'when', 'where', 'which', 'who', 'why',
  'wild', 'wingspan', 'winter', 'with', 'wood', 'woodland', 'woods', 'you', 'your',
};

/// Approximate English phonetic key so speech-recogniser sound-alikes
/// such as `'tony'` / `'tawny'` or `'chef chaff'` / `'chiffchaff'` align.
@visibleForTesting
String guidePhoneticKey(String word) {
  var s = word.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
  if (s.isEmpty) return '';
  if (s.startsWith('kn') || s.startsWith('gn') || s.startsWith('pn')) {
    s = s.substring(1);
  } else if (s.startsWith('wr')) {
    s = s.substring(1);
  } else if (s.startsWith('wh')) {
    s = 'w${s.substring(2)}';
  }
  s = s
      .replaceAll('ph', 'f')
      .replaceAll('ght', 't')
      .replaceAll('dge', 'j')
      .replaceAll('dg', 'j')
      .replaceAll('tch', 'x')
      .replaceAll('sh', 'x')
      .replaceAll('ch', 'x')
      .replaceAll(RegExp(r'(?:ti|ci|si)(?=[aeiou])'), 'x')
      .replaceAll('ck', 'k')
      .replaceAll('q', 'k')
      .replaceAll(RegExp(r'c(?=[eiy])'), 's')
      .replaceAll('c', 'k')
      .replaceAll('v', 'f')
      .replaceAll('z', 's')
      .replaceAll('g', 'k')
      .replaceAll(RegExp(r'([aeiouy])(?:w|h)(?![aeiou])'), r'$1');
  // Preserve leading vowel sound only when word starts with a vowel, and fold
  // remaining vowels so 'tony' and 'tawny' both yield 'TN'.
  final buf = StringBuffer();
  final first = s[0];
  if ('aeiouy'.contains(first)) {
    buf.write('A');
  } else {
    buf.write(first.toUpperCase());
  }
  String prev = buf.toString();
  for (var i = 1; i < s.length; i++) {
    final ch = s[i];
    if ('aeiouyh'.contains(ch)) continue;
    final up = ch.toUpperCase();
    if (up != prev) {
      buf.write(up);
      prev = up;
    }
  }
  return buf.toString();
}

int _levenshtein(String a, String b) {
  if (a == b) return 0;
  if (a.isEmpty) return b.length;
  if (b.isEmpty) return a.length;
  var prev = List<int>.generate(b.length + 1, (j) => j);
  var curr = List<int>.filled(b.length + 1, 0);
  for (var i = 1; i <= a.length; i++) {
    curr[0] = i;
    final ca = a.codeUnitAt(i - 1);
    for (var j = 1; j <= b.length; j++) {
      final cost = ca == b.codeUnitAt(j - 1) ? 0 : 1;
      curr[j] = math.min(
        math.min(curr[j - 1] + 1, prev[j] + 1),
        prev[j - 1] + cost,
      );
    }
    final tmp = prev;
    prev = curr;
    curr = tmp;
  }
  return prev[b.length];
}

double _wordSimilarity(String q, String c) {
  if (q == c) return 1.0;
  if (q.isEmpty || c.isEmpty) return 0.0;
  final maxLen = math.max(q.length, c.length);
  final editSim = 1.0 - (_levenshtein(q, c) / maxLen);
  final pq = guidePhoneticKey(q);
  final pc = guidePhoneticKey(c);
  double phonSim = 0.0;
  if (pq.isNotEmpty && pc.isNotEmpty) {
    if (pq == pc) {
      phonSim = 1.0;
    } else {
      phonSim = 1.0 - (_levenshtein(pq, pc) / math.max(pq.length, pc.length));
    }
  }
  if (pq.length >= 2 && pq == pc) {
    return math.max(0.84, 0.55 + 0.45 * editSim);
  }
  var score = 0.60 * editSim + 0.40 * phonSim;
  if (q.length >= 4 && c.length >= 4 && (c.startsWith(q) || q.startsWith(c))) {
    score = math.max(score, 0.80);
  }
  return score;
}

double _phraseSimilarity(List<String> queryTokens, String candidateCommon) {
  if (queryTokens.isEmpty) return 0.0;
  final rawCandTokens = RegExp(r'[a-z0-9]+')
      .allMatches(candidateCommon.toLowerCase())
      .map((m) => m.group(0)!)
      .toList();
  if (rawCandTokens.isEmpty) return 0.0;
  final candTokens = [for (final t in rawCandTokens) BirdGuide._singulariseWord(t)];

  var tokenSum = 0.0;
  for (final q in queryTokens) {
    var best = 0.0;
    for (final c in candTokens) {
      final sim = _wordSimilarity(q, c);
      if (sim > best) best = sim;
    }
    tokenSum += best;
  }
  final extraWords = math.max(0, candTokens.length - queryTokens.length);
  final aligned = (tokenSum / queryTokens.length) - (extraWords * 0.025);

  final joinedQ = queryTokens.join();
  var bestJoined = 0.0;
  for (var i = 0; i < candTokens.length; i++) {
    final s1 = _wordSimilarity(joinedQ, candTokens[i]);
    if (s1 > bestJoined) bestJoined = s1;
    if (i + 1 < candTokens.length) {
      final s2 = _wordSimilarity(joinedQ, '${candTokens[i]}${candTokens[i + 1]}');
      if (s2 > bestJoined) bestJoined = s2;
    }
  }
  final joinedExtra = math.max(0, candTokens.length - (queryTokens.length > 1 ? 1 : 0));
  final joinedScore = bestJoined - (joinedExtra * 0.02);
  return math.max(aligned, joinedScore).clamp(0.0, 1.0);
}

String _humaniseDiet(String raw) {
  final clean = raw.trim();
  switch (clean.toLowerCase()) {
    case 'vertivore':
      return 'small mammals, birds, and other vertebrates';
    case 'invertivore':
      return 'insects, worms, and other invertebrates';
    case 'omnivore':
      return 'a varied omnivorous diet';
    case 'granivore':
      return 'seeds and grain';
    case 'frugivore':
      return 'berries and fruit';
    case 'herbivore':
    case 'herbivore aquatic':
    case 'herbivore terrestrial':
      return 'plants, shoots, and foliage';
    case 'aquatic predator':
      return 'fish and aquatic prey';
    case 'nectarivore':
      return 'nectar and small insects';
    case 'scavenger':
      return 'carrion';
    default:
      return clean;
  }
}

/// Normalises reply prose for clean Phonon TTS reading (strips markdown, expands
/// abbreviations and measurement units).
String formatGuideReplyForSpeech(String raw) {
  var text = raw
      .replaceAllMapped(RegExp(r'\*\*([^*]+)\*\*'), (m) => m[1]!)
      .replaceAllMapped(RegExp(r'\*([^*]+)\*'), (m) => m[1]!)
      .replaceAllMapped(RegExp(r'`([^`]+)`'), (m) => m[1]!)
      .replaceAll(RegExp(r'^#{1,6}\s*', multiLine: true), '')
      .replaceAll(RegExp(r'^\s*[-•]\s+', multiLine: true), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  text = text
      .replaceAll(RegExp(r'\bBoCC5\b'), 'Birds of Conservation Concern')
      .replaceAll(RegExp(r'\bSchedule 1\b'), 'Schedule One')
      .replaceAllMapped(
        RegExp(r'(\d+(?:\.\d+)?)\s*[–-]\s*(\d+(?:\.\d+)?)\s*cm\b'),
        (m) => '${m[1]} to ${m[2]} centimetres',
      )
      .replaceAllMapped(RegExp(r'(\d+(?:\.\d+)?)\s*cm\b'), (m) => '${m[1]} centimetres')
      .replaceAllMapped(
        RegExp(r'(\d+(?:\.\d+)?)\s*[–-]\s*(\d+(?:\.\d+)?)\s*mm\b'),
        (m) => '${m[1]} to ${m[2]} millimetres',
      )
      .replaceAllMapped(RegExp(r'(\d+(?:\.\d+)?)\s*mm\b'), (m) => '${m[1]} millimetres')
      .replaceAllMapped(
        RegExp(r'(\d+(?:\.\d+)?)\s*[–-]\s*(\d+(?:\.\d+)?)\s*km\b'),
        (m) => '${m[1]} to ${m[2]} kilometres',
      )
      .replaceAllMapped(RegExp(r'(\d+(?:\.\d+)?)\s*km\b'), (m) => '${m[1]} kilometres')
      .replaceAllMapped(
        RegExp(r'(\d+(?:\.\d+)?)\s*[–-]\s*(\d+(?:\.\d+)?)\s*m\b'),
        (m) => '${m[1]} to ${m[2]} metres',
      )
      .replaceAllMapped(RegExp(r'(\d+(?:\.\d+)?)\s*m\b'), (m) => '${m[1]} metres')
      .replaceAllMapped(
        RegExp(r'(\d+(?:\.\d+)?)\s*[–-]\s*(\d+(?:\.\d+)?)\s*kg\b'),
        (m) => '${m[1]} to ${m[2]} kilograms',
      )
      .replaceAllMapped(RegExp(r'(\d+(?:\.\d+)?)\s*kg\b'), (m) => '${m[1]} kilograms')
      .replaceAllMapped(
        RegExp(r'(\d+(?:\.\d+)?)\s*[–-]\s*(\d+(?:\.\d+)?)\s*g\b'),
        (m) => '${m[1]} to ${m[2]} grams',
      )
      .replaceAllMapped(RegExp(r'(\d+(?:\.\d+)?)\s*g\b'), (m) => '${m[1]} grams');
  return text;
}

/// Conversational retrieval and response engine for Ask Laura.
///
/// Grounds replies on local SQLite [SpeciesTraits], user walks in
/// [DetectionStore], local seasonality from [GeoAdvisor], plus optional live
/// [NearbyBirds] sightings, [Landmarks] woodland/reserve lookups, and
/// Wikipedia summaries, phrasing answers with Apple Foundation Models when
/// available or a deterministic offline composer otherwise.
class BirdGuide {
  BirdGuide({
    required this.store,
    required this.geo,
    SpeciesTraits? Function()? getTraits,
    GuideSpeciesRef? initialSpecies,
    Future<List<NearbySighting>> Function({
      required String sci,
      required String common,
      required LatLng center,
    })? fetchNearbySightings,
    Future<List<GuideHabitatSpot>> Function(LatLng center, {required bool woodland})?
        fetchNearbyHabitats,
    Future<({String title, String extract})?> Function(String query)? fetchWikiFallback,
    Future<bool> Function()? canUseLocalLlm,
    Future<String?> Function({required String systemPrompt, required String prompt})?
        generateLocalLlm,
  })  : _getTraits = getTraits ?? (() => SpeciesTraits.active),
        _activeSpecies = initialSpecies,
        _fetchNearbySightings = fetchNearbySightings ?? _defaultNearbySightings,
        _fetchNearbyHabitats = fetchNearbyHabitats ?? _defaultNearbyHabitats,
        _fetchWikiFallback = fetchWikiFallback ?? _defaultWikiFallback,
        _canUseLocalLlm = canUseLocalLlm ?? PhononSpeech.canGenerateReply,
        _generateLocalLlm = generateLocalLlm ?? PhononSpeech.generateReply;

  final DetectionStore store;
  final GeoAdvisor geo;
  final SpeciesTraits? Function() _getTraits;
  final Future<List<NearbySighting>> Function({
    required String sci,
    required String common,
    required LatLng center,
  }) _fetchNearbySightings;
  final Future<List<GuideHabitatSpot>> Function(LatLng center, {required bool woodland})
      _fetchNearbyHabitats;
  final Future<({String title, String extract})?> Function(String query) _fetchWikiFallback;
  final Future<bool> Function() _canUseLocalLlm;
  final Future<String?> Function({required String systemPrompt, required String prompt})
      _generateLocalLlm;

  final List<GuideTurn> _history = [];
  GuideSpeciesRef? _activeSpecies;

  List<GuideTurn> get history => List.unmodifiable(_history);
  GuideSpeciesRef? get activeSpecies => _activeSpecies;

  static Future<List<NearbySighting>> _defaultNearbySightings({
    required String sci,
    required String common,
    required LatLng center,
  }) async {
    return NearbyBirds.sightingsNear(sci: sci, common: common, center: center, radiusKm: 35)
        .timeout(const Duration(seconds: 3), onTimeout: () => const []);
  }

  static Future<List<GuideHabitatSpot>> _defaultNearbyHabitats(
    LatLng center, {
    required bool woodland,
  }) async {
    const delta = 0.05; // ~5 km box
    final frame = [
      center.longitude - delta,
      center.latitude - delta,
      center.longitude + delta,
      center.latitude + delta,
    ];
    final layers = <String>{
      'nature',
      if (woodland && touches(frame, 'england')) 'ancient',
    };
    try {
      final landmarks = await lookUpAway(
        frame,
        wikiLimit: 0,
        detail: 0.0005,
        layers: layers,
      ).timeout(const Duration(seconds: 3));
      final spots = <GuideHabitatSpot>[];
      final seen = <String>{};
      for (final a in [...landmarks.ancient, ...landmarks.nature]) {
        final key = a.name.trim().toLowerCase();
        if (key.isEmpty || key == 'unnamed' || !seen.add(key)) continue;
        final (metres, _) = metresToEdge(center, a.shape);
        if (!metres.isFinite) continue;
        spots.add((
          name: a.name.trim(),
          kind: a.kind == 'AW' ? 'Ancient woodland' : a.about,
          distanceKm: metres / 1000.0,
        ));
      }
      spots.sort((a, b) => a.distanceKm.compareTo(b.distanceKm));
      return spots.take(3).toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<({String title, String extract})?> _defaultWikiFallback(String query) async {
    final cleaned = query.trim();
    if (cleaned.isEmpty) return null;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    try {
      final titleSlug = Uri.encodeComponent(cleaned.replaceAll(RegExp(r'\s+'), '_'));
      final uri = Uri.parse('https://en.wikipedia.org/api/rest_v1/page/summary/$titleSlug?redirect=true');
      final req = await client.getUrl(uri);
      req.headers.set('Accept', 'application/json');
      req.headers.set(HttpHeaders.userAgentHeader, 'BirdsongApp/0.1');
      final res = await req.close().timeout(const Duration(seconds: 3));
      if (res.statusCode != 200) return null;
      final raw = jsonDecode(await res.transform(utf8.decoder).join()) as Map<String, dynamic>;
      final extract = (raw['extract'] as String?)?.trim() ?? '';
      if (raw['type'] == 'disambiguation' || extract.isEmpty) return null;
      return (title: (raw['title'] as String?) ?? cleaned, extract: _firstSentences(extract, maxSentences: 3));
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  static String _singulariseWord(String word) {
    final w = word.toLowerCase();
    if (w == 'geese') return 'goose';
    if (w.endsWith('shes') || w.endsWith('ches') || w.endsWith('xes') || w.endsWith('zes')) {
      return w.substring(0, w.length - 2);
    }
    if (w.endsWith('ies') && w.length > 4) {
      return '${w.substring(0, w.length - 3)}y';
    }
    if (w.endsWith('s') && !w.endsWith('ss') && !w.endsWith('us') && w.length > 3) {
      return w.substring(0, w.length - 1);
    }
    return w;
  }

  static _QueryFocus _detectFocus(String lower) {
    final hasPersonal = RegExp(
      r'\b(what did i|have i heard|heard today|heard most|most common|my walks|my sessions|life list|last bird|rarest|how many species)\b',
    ).hasMatch(lower);
    if (hasPersonal) return _QueryFocus.personalWalk;
    if (RegExp(r'\b(where|find|hear one|hear a|hear an|spot|see one|near|habitat|when|time of day|season|month|months)\b')
        .hasMatch(lower)) {
      return _QueryFocus.whereWhen;
    }
    if (RegExp(r'\b(eat|eats|diet|food|prey|feed|feeds)\b').hasMatch(lower)) {
      return _QueryFocus.diet;
    }
    if (RegExp(r'\b(big|size|wingspan|weight|weigh|heavy|length|lifespan|live|old|egg|eggs|clutch|nest|family|latin)\b')
        .hasMatch(lower)) {
      return _QueryFocus.sizeFacts;
    }
    if (RegExp(r'\b(rare|endangered|red list|amber|conservation|population|bocc5|status|breeding|uk)\b')
        .hasMatch(lower)) {
      return _QueryFocus.status;
    }
    return _QueryFocus.overview;
  }

  List<String> _extractContentTokens(String question) {
    final words = RegExp(r"[A-Za-z0-9'-]+")
        .allMatches(question.toLowerCase())
        .map((m) => m.group(0)!)
        .map((w) => w.replaceAll(RegExp(r"^'+|'+$"), ''))
        .where((w) => w.isNotEmpty)
        .toList();
    return [
      for (final w in words)
        if (!_stopWords.contains(w) && !_stopWords.contains(_singulariseWord(w))) w,
    ];
  }

  Iterable<Detection> get _validDetections =>
      store.all.where((d) => d.reviewStatus != 'wrong');

  ({GuideSpeciesRef? species, String? correctedFrom, List<GuideSpeciesRef> suggestions})
      _resolveSpecies(String question, SpeciesTraits? traits, _QueryFocus focus) {
    final tokens = _extractContentTokens(question);
    final heardScis = {for (final d in _validDetections) d.sci};
    final knownScis = <String>{
      if (traits != null)
        for (final s in traits.listKnownSpecies(limit: 400)) s.sci,
    };

    if (traits != null && tokens.isNotEmpty) {
      // 1. Exact case-insensitive match across common name, scientific name, and aliases.
      final singularTokens = [for (final t in tokens) _singulariseWord(t)];
      final candidates = <String>[];
      for (var n = math.min(4, tokens.length); n >= 1; n--) {
        for (var i = 0; i + n <= tokens.length; i++) {
          final rawPhrase = tokens.sublist(i, i + n).join(' ');
          final singPhrase = singularTokens.sublist(i, i + n).join(' ');
          candidates.add(singPhrase);
          if (rawPhrase != singPhrase) candidates.add(rawPhrase);
        }
      }
      for (final cand in candidates) {
        final sci = traits.findSciExact(cand);
        if (sci != null) {
          final t = traits.of(sci);
          return (
            species: (sci: sci, common: t?.commonName ?? cand),
            correctedFrom: null,
            suggestions: const [],
          );
        }
      }

      // 2. Build fuzzy/phonetic candidate pool: all FTS matches per token + top known
      //    UK/local birds + species recorded by the user.
      final pool = <String, String>{};
      final fullQuery = singularTokens.join(' ');
      for (final hit in traits.searchSpecies(fullQuery, limit: 40)) {
        if (hit.common != null && hit.common!.isNotEmpty) {
          pool.putIfAbsent(hit.sci, () => hit.common!);
        }
      }
      for (final tok in singularTokens) {
        for (final hit in traits.searchSpecies(tok, limit: 400)) {
          if (hit.common != null && hit.common!.isNotEmpty) {
            pool.putIfAbsent(hit.sci, () => hit.common!);
          }
        }
      }
      for (final known in traits.listKnownSpecies(limit: 2500)) {
        pool.putIfAbsent(known.sci, () => known.common);
      }
      for (final d in _validDetections) {
        if (d.common.trim().isNotEmpty) pool.putIfAbsent(d.sci, () => d.common.trim());
      }
      for (final sci in geo.todayScores.keys) {
        if (!pool.containsKey(sci)) {
          final c = traits.of(sci)?.commonName;
          if (c != null && c.isNotEmpty) pool[sci] = c;
        }
      }

      if (pool.isNotEmpty) {
        final ranked = <({GuideSpeciesRef ref, double sim, double total})>[];
        for (final e in pool.entries) {
          final sim = _phraseSimilarity(singularTokens, e.value);
          if (sim < 0.35) continue;
          final likelihood = geo.likelihoodToday(e.key);
          final boost = (likelihood != null ? likelihood * 18.0 : 0.0) +
              (heardScis.contains(e.key) ? 8.0 : 0.0) +
              (knownScis.contains(e.key) ? 4.0 : 0.0);
          ranked.add((
            ref: (sci: e.key, common: e.value),
            sim: sim,
            total: sim * 100.0 + boost,
          ));
        }
        ranked.sort((a, b) => b.total.compareTo(a.total));

        if (ranked.isNotEmpty) {
          final best = ranked.first;
          final rawQueryPhrase = tokens.join(' ');
          final isExactText = best.ref.common.toLowerCase() == singularTokens.join(' ') ||
              best.ref.common.toLowerCase() == rawQueryPhrase.toLowerCase() ||
              best.ref.common.toLowerCase().endsWith(' ${singularTokens.join(' ')}');

          if (best.sim >= 0.72) {
            return (
              species: best.ref,
              correctedFrom: isExactText ? null : rawQueryPhrase,
              suggestions: const [],
            );
          }
          if (best.sim >= 0.46) {
            return (
              species: null,
              correctedFrom: rawQueryPhrase,
              suggestions: [for (final item in ranked.take(3)) item.ref],
            );
          }
        }
      }
    }

    // 3. Fallback check over locally heard species.
    if (tokens.isNotEmpty) {
      final normQuery = tokens.map(_singulariseWord).join(' ');
      for (final d in _validDetections.toList().reversed) {
        final dc = d.common.toLowerCase();
        final ds = d.sci.toLowerCase();
        if (dc == normQuery || ds == normQuery || dc.contains(normQuery)) {
          return (
            species: (sci: d.sci, common: d.common),
            correctedFrom: null,
            suggestions: const [],
          );
        }
      }
    }

    // 4. Follow-up pronoun or implicit question about the active bird in chat.
    final lower = question.toLowerCase();
    final hasPronoun =
        RegExp(r'\b(it|its|they|them|their|one|this bird|that bird)\b').hasMatch(lower);
    final hasAggregateKeyword = RegExp(
      r'\b(what did i|heard most|most common|my walks|my sessions|life list|last bird|rarest|how many species)\b',
    ).hasMatch(lower);
    final isPronounFollowUp =
        (focus != _QueryFocus.personalWalk && (tokens.isEmpty || hasPronoun)) ||
            (focus == _QueryFocus.personalWalk && hasPronoun && !hasAggregateKeyword);
    if (isPronounFollowUp && _activeSpecies != null) {
      return (species: _activeSpecies, correctedFrom: null, suggestions: const []);
    }
    return (species: null, correctedFrom: null, suggestions: const []);
  }

  /// Prioritised common bird names to bias Apple Speech-to-Text (`contextualStrings`).
  List<String> speechVocabularyHints({int limit = 200}) {
    final traits = _getTraits();
    final seen = <String>{};
    final out = <String>[];
    void addName(String? raw) {
      final clean = raw?.trim() ?? '';
      if (clean.isEmpty) return;
      if (seen.add(clean.toLowerCase()) && out.length < limit) {
        out.add(clean);
      }
    }

    addName(_activeSpecies?.common);
    for (final d in _validDetections.toList().reversed) {
      addName(d.common);
      if (out.length >= limit) return out;
    }
    if (geo.todayScores.isNotEmpty && traits != null) {
      final topLocal = geo.todayScores.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      for (final e in topLocal) {
        addName(traits.of(e.key)?.commonName);
        if (out.length >= limit) return out;
      }
    }
    if (traits != null) {
      for (final name in traits.vocabularyNames(limit: limit)) {
        addName(name);
        if (out.length >= limit) return out;
      }
    }
    return out;
  }

  LatLng? _currentCenter() {
    final g = geo.location;
    if (g != null) return LatLng(g.$1, g.$2);
    for (var i = store.sessions.length - 1; i >= 0; i--) {
      final s = store.sessions[i];
      if (s.hasPlace) return LatLng(s.lat!, s.lon!);
    }
    return null;
  }

  Future<GuideAnswer> ask(String rawQuestion) async {
    final question = rawQuestion.trim();
    if (question.isEmpty) {
      return const GuideAnswer(
        text: 'Ask me about any bird, where to hear it, or what you have heard on your walks.',
        spokenText: 'Ask me about any bird, where to hear it, or what you have heard on your walks.',
      );
    }

    _history.add(GuideTurn(role: 'user', text: question));
    final lower = question.toLowerCase();
    final focus = _detectFocus(lower);
    final traits = _getTraits();
    final resolution = _resolveSpecies(question, traits, focus);
    final species = resolution.species;
    if (species != null) {
      _activeSpecies = species;
    }

    late GuideAnswer answer;
    if (species != null) {
      answer = await _answerForSpecies(
        question: question,
        species: species,
        trait: traits?.of(species.sci),
        focus: focus,
        correctedFrom: resolution.correctedFrom,
      );
    } else if (resolution.suggestions.isNotEmpty) {
      final names = resolution.suggestions.map((s) => s.common).toList();
      final listPhrase = names.length == 1
          ? names.first
          : names.length == 2
              ? '${names[0]} or ${names[1]}'
              : '${names.sublist(0, names.length - 1).join(', ')}, or ${names.last}';
      final msg =
          "I heard '${resolution.correctedFrom ?? question}' and wasn't sure which bird you meant. Did you mean $listPhrase?";
      answer = GuideAnswer(
        text: msg,
        spokenText: formatGuideReplyForSpeech(msg),
        suggestions: resolution.suggestions,
      );
    } else if (focus == _QueryFocus.personalWalk) {
      answer = await _answerForWalks(question);
    } else {
      answer = await _answerGeneral(question);
    }

    _history.add(GuideTurn(
      role: 'assistant',
      text: answer.text,
      species: answer.species,
      sources: answer.sources,
      usedLocalModel: answer.usedLocalModel,
      correctedFrom: answer.correctedFrom,
      suggestions: answer.suggestions,
    ));
    return answer;
  }

  Future<GuideAnswer> _answerForSpecies({
    required String question,
    required GuideSpeciesRef species,
    required SpeciesTrait? trait,
    required _QueryFocus focus,
    String? correctedFrom,
  }) async {
    final sources = <String>[if (trait != null) 'Species DB'];
    final center = _currentCenter();
    final woodland = _isWoodlandSpecies(trait);
    final needsPlaceDetails = focus == _QueryFocus.whereWhen || focus == _QueryFocus.overview;

    List<NearbySighting> sightings = const [];
    List<GuideHabitatSpot> habitats = const [];
    if (center != null && needsPlaceDetails) {
      final results = await Future.wait([
        _fetchNearbySightings(sci: species.sci, common: species.common, center: center)
            .catchError((_) => const <NearbySighting>[]),
        _fetchNearbyHabitats(center, woodland: woodland)
            .catchError((_) => const <GuideHabitatSpot>[]),
      ]);
      sightings = results[0] as List<NearbySighting>;
      habitats = results[1] as List<GuideHabitatSpot>;
    }

    final myDetections = [for (final d in _validDetections) if (d.sci == species.sci) d];
    if (myDetections.isNotEmpty) sources.add('Your walks');
    final likelihoodToday = geo.likelihoodToday(species.sci);
    final monthly = geo.monthlyLikelihood(species.sci);
    if (likelihoodToday != null || monthly != null) sources.add('Local likelihood');
    if (sightings.isNotEmpty) sources.add('Nearby sightings');
    if (habitats.isNotEmpty) {
      sources.add(woodland ? 'Nearby woods & reserves' : 'Nearby reserves');
    }

    final whereAdvice = _listeningAdvice(species, trait);
    final nearestSighting = sightings.isNotEmpty ? sightings.first : null;
    final nearestHabitat = habitats.isNotEmpty ? habitats.first : null;
    final myLatest = myDetections.isNotEmpty
        ? (myDetections..sort((a, b) => b.at.compareTo(a.at))).first
        : null;
    final myLatestSession = myLatest == null
        ? null
        : store.sessions.where((s) => s.uuid == myLatest.sessionUuid).firstOrNull;

    final contextLines = <String>[
      'Species: ${species.common} (${species.sci})',
      if (trait?.family != null) 'Family: ${trait!.family}',
      if (trait?.order != null) 'Order: ${trait!.order}',
      if (trait?.wikiBlurb?.isNotEmpty ?? false) 'Summary: ${trait!.wikiBlurb}',
      if (trait?.wikiParagraph2?.isNotEmpty ?? false) 'Extra notes: ${trait!.wikiParagraph2}',
      if (trait?.habitat != null) 'Habitat: ${trait!.habitat}',
      if (trait?.activity != null) 'Activity pattern: ${trait!.activity}',
      if (trait?.diet != null) 'Diet: ${_humaniseDiet(trait!.diet!)}',
      if (trait?.wingspanCm != null) 'Wingspan: ${formatWingspan(trait!.wingspanCm!)}',
      if (trait?.lengthCm != null) 'Length: ${trait!.lengthCm!.round()} cm',
      if (trait?.massGrams != null) 'Weight: ${formatWeight(trait!.massGrams!)}',
      if (trait?.lifespanYears != null) 'Lifespan: ${trait!.lifespanYears!.toStringAsFixed(0)} years',
      if (trait?.bocc5 != null) 'UK BoCC5 status: ${trait!.bocc5}',
      if (trait?.ukBreeding != null) 'UK breeding pairs: ${trait!.ukBreeding}',
      if (trait?.ukWintering != null) 'UK wintering population: ${trait!.ukWintering}',
      if (trait?.ukMonths != null && trait!.ukMonths!.isNotEmpty)
        'Active UK months: ${trait.ukMonths!.map((m) => _monthNames[(m - 1).clamp(0, 11)]).join(', ')}',
      if (whereAdvice != null) 'Where and when to listen: $whereAdvice',
      if (likelihoodToday != null)
        'Local likelihood today (${geo.locationLabel ?? 'your area'}): ${GeoAdvisor.formatLikelihood(likelihoodToday)}',
      if (monthly != null && monthly.length == 12)
        'Peak local months: ${_peakMonthsLabel(monthly)}',
      if (nearestSighting != null)
        'Closest recent record: ${nearestSighting.distanceLabel}'
            '${nearestSighting.placeName.isNotEmpty ? ' near ${nearestSighting.placeName}' : ''}'
            '${nearestSighting.whenLabel.isNotEmpty ? ' (${nearestSighting.whenLabel})' : ''}'
            ' via ${nearestSighting.source}',
      if (nearestHabitat != null)
        'Nearest likely habitat: ${nearestHabitat.name} (${nearestHabitat.kind}, ${nearestHabitat.distanceKm.toStringAsFixed(1)} km away)',
      if (myDetections.isNotEmpty)
        'User walk records: heard ${myDetections.length} time${myDetections.length == 1 ? '' : 's'}, most recently ${_formatWhen(myLatest!.at)}'
            '${myLatestSession?.placeName?.isNotEmpty == true ? ' at ${myLatestSession!.placeName}' : ''}',
    ];

    final deterministic = _composeDeterministicSpeciesReply(
      species: species,
      trait: trait,
      focus: focus,
      whereAdvice: whereAdvice,
      likelihoodToday: likelihoodToday,
      nearestSighting: nearestSighting,
      nearestHabitat: nearestHabitat,
      myCount: myDetections.length,
      myLatest: myLatest,
      myLatestPlace: myLatestSession?.placeName,
    );

    final (finalText, usedLlm) = await _maybePhraseWithLocalModel(
      question: question,
      contextBlock: contextLines.join('\n'),
      fallback: deterministic,
    );

    return GuideAnswer(
      text: finalText,
      spokenText: formatGuideReplyForSpeech(finalText),
      species: species,
      sources: sources,
      usedLocalModel: usedLlm,
      correctedFrom: correctedFrom,
    );
  }

  Future<GuideAnswer> _answerForWalks(String question) async {
    final dets = _validDetections.toList();
    final sources = <String>['Your walks'];
    if (dets.isEmpty) {
      const emptyText =
          "You haven't recorded any bird detections on this device yet. Tap Listen to start a walk, and I can summarise what you hear.";
      return GuideAnswer(
        text: emptyText,
        spokenText: formatGuideReplyForSpeech(emptyText),
        sources: sources,
      );
    }

    final counts = <String, ({String common, int count})>{};
    Detection? latest;
    for (final d in dets) {
      final prev = counts[d.sci];
      counts[d.sci] = (common: d.common, count: (prev?.count ?? 0) + 1);
      if (latest == null || d.at.isAfter(latest.at)) latest = d;
    }
    final ranked = counts.entries.toList()..sort((a, b) => b.value.count.compareTo(a.value.count));
    final topNames = ranked
        .take(3)
        .map((e) => '${e.value.common} (${e.value.count})')
        .join(', ');

    final now = DateTime.now();
    final todaySpecies = <String>{};
    for (final d in dets) {
      if (d.at.year == now.year && d.at.month == now.month && d.at.day == now.day) {
        todaySpecies.add(d.common);
      }
    }
    final topRef = ranked.isNotEmpty
        ? (sci: ranked.first.key, common: ranked.first.value.common)
        : null;
    if (topRef != null) _activeSpecies = topRef;

    final contextLines = <String>[
      'Total detections recorded: ${dets.length} across ${counts.length} species and ${store.sessions.length} sessions.',
      if (todaySpecies.isNotEmpty) 'Species heard today (${todaySpecies.length}): ${todaySpecies.take(5).join(', ')}.',
      'Most frequently heard overall: $topNames.',
      if (latest != null) 'Most recent detection: ${latest.common} (${latest.sci}) ${_formatWhen(latest.at)}.',
    ];

    final deterministic = todaySpecies.isNotEmpty && question.toLowerCase().contains('today')
        ? 'Today you have heard ${todaySpecies.length} species, including ${todaySpecies.take(3).join(', ')}. Overall on this device, your most heard bird is ${ranked.first.value.common} with ${ranked.first.value.count} detections.'
        : 'Across ${counts.length} species on your walks, you have heard ${ranked.first.value.common} most often (${ranked.first.value.count} detections), followed by ${ranked.skip(1).take(2).map((e) => '${e.value.common} (${e.value.count})').join(' and ')}. Your latest detection was ${latest!.common} ${_formatWhen(latest.at)}.';

    final (finalText, usedLlm) = await _maybePhraseWithLocalModel(
      question: question,
      contextBlock: contextLines.join('\n'),
      fallback: deterministic,
    );

    return GuideAnswer(
      text: finalText,
      spokenText: formatGuideReplyForSpeech(finalText),
      species: topRef,
      sources: sources,
      usedLocalModel: usedLlm,
    );
  }

  Future<GuideAnswer> _answerGeneral(String question) async {
    final tokens = _extractContentTokens(question);
    final lookupQuery = tokens.isNotEmpty ? tokens.join(' ') : question;
    final wiki = await _fetchWikiFallback(lookupQuery);
    if (wiki != null) {
      final contextBlock = 'Wikipedia article: ${wiki.title}\nSummary: ${wiki.extract}';
      final (finalText, usedLlm) = await _maybePhraseWithLocalModel(
        question: question,
        contextBlock: contextBlock,
        fallback: wiki.extract,
      );
      return GuideAnswer(
        text: finalText,
        spokenText: formatGuideReplyForSpeech(finalText),
        sources: const ['Wikipedia'],
        usedLocalModel: usedLlm,
      );
    }

    const fallback =
        "I couldn't find a bird matching that question in the offline field guide yet. Try asking about a species like Tawny Owl or Robin, or ask what you've heard on your walks.";
    return GuideAnswer(
      text: fallback,
      spokenText: formatGuideReplyForSpeech(fallback),
    );
  }

  Future<(String, bool)> _maybePhraseWithLocalModel({
    required String question,
    required String contextBlock,
    required String fallback,
  }) async {
    try {
      if (!await _canUseLocalLlm()) return (fallback, false);
      final recentHistory = _history
          .take(math.max(0, _history.length - 1))
          .toList()
          .reversed
          .take(4)
          .toList()
          .reversed
          .map((t) => '${t.role == 'user' ? 'User' : 'Laura'}: ${t.text}')
          .join('\n');

      const systemPrompt =
          'You are Laura, a warm, knowledgeable British ornithologist and field-guide companion in birdsongs.ai. '
          'Answer in 2 to 4 crisp, natural sentences suitable for reading aloud. '
          'Use ONLY the supplied factual notes — never invent numbers, locations, or sightings. '
          'Use plain prose with no bullet points, no markdown, and no asterisks.';

      final promptBuffer = StringBuffer();
      if (recentHistory.isNotEmpty) {
        promptBuffer
          ..writeln('Recent conversation:')
          ..writeln(recentHistory)
          ..writeln();
      }
      promptBuffer
        ..writeln('Factual notes:')
        ..writeln(contextBlock)
        ..writeln()
        ..writeln('Question: $question');

      final raw = await _generateLocalLlm(
        systemPrompt: systemPrompt,
        prompt: promptBuffer.toString(),
      );
      if (raw != null && raw.trim().isNotEmpty) {
        final cleaned = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
        return (cleaned, true);
      }
    } catch (e) {
      debugPrint('bird_guide llm fallback: $e');
    }
    return (fallback, false);
  }

  String _composeDeterministicSpeciesReply({
    required GuideSpeciesRef species,
    required SpeciesTrait? trait,
    required _QueryFocus focus,
    required String? whereAdvice,
    required double? likelihoodToday,
    required NearbySighting? nearestSighting,
    required GuideHabitatSpot? nearestHabitat,
    required int myCount,
    required Detection? myLatest,
    required String? myLatestPlace,
  }) {
    final parts = <String>[];
    final common = species.common;

    if (focus == _QueryFocus.diet) {
      if (trait?.diet != null) {
        final friendlyDiet = _humaniseDiet(trait!.diet!);
        final isAsLabel = friendlyDiet.toLowerCase().startsWith('carnivore');
        parts.add(
          isAsLabel
              ? '$common primarily feeds as a ${friendlyDiet.toLowerCase()}.'
              : '$common primarily eats $friendlyDiet.',
        );
      } else if (trait?.wikiParagraph2 != null) {
        parts.add(_firstSentences(trait!.wikiParagraph2!, maxSentences: 2));
      }
      if (trait?.wikiBlurb != null && parts.isEmpty) {
        parts.add(_firstSentences(trait!.wikiBlurb!, maxSentences: 2));
      }
      if (whereAdvice != null) {
        parts.add('Look and listen in $whereAdvice.');
      }
    } else if (focus == _QueryFocus.sizeFacts) {
      final metrics = <String>[
        if (trait?.wingspanCm != null) 'a wingspan around ${formatWingspan(trait!.wingspanCm!)}',
        if (trait?.lengthCm != null) 'length about ${trait!.lengthCm!.round()} cm',
        if (trait?.massGrams != null) 'weight near ${formatWeight(trait!.massGrams!)}',
        if (trait?.lifespanYears != null) 'a typical lifespan of ${trait!.lifespanYears!.toStringAsFixed(0)} years',
      ];
      if (metrics.isNotEmpty) {
        parts.add('$common (${species.sci}) belongs to ${trait?.family ?? 'its avian family'}, with ${metrics.join(', ')}.');
      } else if (trait?.wikiBlurb != null) {
        parts.add(_firstSentences(trait!.wikiBlurb!, maxSentences: 2));
      }
      if (trait?.clutchMin != null || trait?.nestType != null) {
        final clutch = trait!.clutchMin != null
            ? (trait.clutchMax != null && trait.clutchMax != trait.clutchMin
                ? '${trait.clutchMin!.round()}–${trait.clutchMax!.round()} eggs'
                : '${trait.clutchMin!.round()} eggs')
            : null;
        final nest = trait.nestType != null ? '${trait.nestType} nests' : null;
        final breedBits = [if (clutch != null) 'clutches of $clutch', if (nest != null) nest].join(' in ');
        if (breedBits.isNotEmpty) parts.add('It raises $breedBits.');
      }
    } else if (focus == _QueryFocus.status) {
      final statusBits = <String>[
        if (trait?.bocc5 != null) 'on the UK ${trait!.bocc5} Conservation List',
        if (trait?.schedule1 == true) 'Schedule 1 protected',
        if (trait?.ukBreeding != null) '${trait!.ukBreeding} UK breeding territories',
        if (trait?.ukWintering != null) '${trait!.ukWintering} wintering in the UK',
      ];
      if (statusBits.isNotEmpty) {
        parts.add('$common is ${statusBits.join(', ')}.');
      } else if (trait?.wikiBlurb != null) {
        parts.add(_firstSentences(trait!.wikiBlurb!, maxSentences: 2));
      }
      if (likelihoodToday != null) {
        parts.add('In ${geo.locationLabel ?? 'your area'} today it is ${GeoAdvisor.likelihoodLabel(likelihoodToday).toLowerCase()}.');
      }
    } else if (focus == _QueryFocus.whereWhen) {
      if (whereAdvice != null) {
        parts.add('You are most likely to hear $common in $whereAdvice.');
      } else if (trait?.region != null) {
        parts.add('$common occurs across ${trait!.region}.');
      }
      if (nearestHabitat != null) {
        parts.add(
          'Nearby, try ${nearestHabitat.name} (${nearestHabitat.kind}, ${nearestHabitat.distanceKm.toStringAsFixed(1)} km away).',
        );
      }
      if (nearestSighting != null) {
        final where = nearestSighting.placeName.isNotEmpty ? ' near ${nearestSighting.placeName}' : '';
        final when = nearestSighting.whenLabel.isNotEmpty ? ' ${nearestSighting.whenLabel}' : '';
        parts.add('The closest recent sighting was ${nearestSighting.distanceLabel}$where$when.');
      }
      if (likelihoodToday != null) {
        parts.add('Local likelihood today is ${GeoAdvisor.formatLikelihood(likelihoodToday).toLowerCase()}.');
      }
    } else {
      // Overview: blend Wikipedia blurb + key RSPB/trait facts + where/when + personal/nearby.
      if (trait?.wikiBlurb?.isNotEmpty ?? false) {
        parts.add(_firstSentences(trait!.wikiBlurb!, maxSentences: 2));
      } else {
        parts.add(
          '$common (${species.sci})${trait?.family != null ? ', in the family ${trait!.family},' : ''} is ${trait?.region != null ? 'native to ${trait!.region}' : 'a species in the field guide'}.',
        );
      }
      final factBits = <String>[
        if (trait?.wingspanCm != null) 'wingspan ${formatWingspan(trait!.wingspanCm!)}',
        if (trait?.ukBreeding != null) '${trait!.ukBreeding} UK breeding pairs',
        if (trait?.bocc5 != null) 'BoCC5 ${trait!.bocc5} list',
      ];
      if (factBits.isNotEmpty) {
        parts.add('Key facts: ${factBits.join(', ')}.');
      }
      if (whereAdvice != null) {
        final placeTail = nearestHabitat != null
            ? ', such as ${nearestHabitat.name} (${nearestHabitat.distanceKm.toStringAsFixed(1)} km away)'
            : '';
        parts.add('Best chance to hear one: $whereAdvice$placeTail.');
      } else if (nearestSighting != null) {
        final where = nearestSighting.placeName.isNotEmpty ? ' near ${nearestSighting.placeName}' : '';
        parts.add('A recent record was logged ${nearestSighting.distanceLabel}$where.');
      }
      if (myCount > 0 && myLatest != null) {
        final place = myLatestPlace != null && myLatestPlace.isNotEmpty ? ' at $myLatestPlace' : '';
        parts.add('You have recorded it $myCount time${myCount == 1 ? '' : 's'} (latest ${_formatWhen(myLatest.at)}$place).');
      }
    }

    if (parts.isEmpty) {
      return '$common (${species.sci}) is in the local field guide, though detailed notes for this angle are limited.';
    }
    return parts.take(4).join(' ');
  }

  static bool _isWoodlandSpecies(SpeciesTrait? t) {
    final hay = '${t?.habitat ?? ''} ${t?.lifestyle ?? ''} ${t?.foragingStrata ?? ''}'.toLowerCase();
    return hay.contains('forest') || hay.contains('wood') || hay.contains('canopy');
  }

  static String? _listeningAdvice(GuideSpeciesRef species, SpeciesTrait? trait) {
    if (trait == null) return null;
    final habLower = (trait.habitat ?? '').toLowerCase();
    final actLower = (trait.activity ?? '').toLowerCase();
    final lifestyleLower = (trait.lifestyle ?? '').toLowerCase();

    String placePhrase;
    if (habLower.contains('forest') || habLower.contains('wood')) {
      placePhrase = 'mature woodlands, copses, and tree-lined parks';
    } else if (habLower.contains('wetland') || habLower.contains('marsh') || habLower.contains('river')) {
      placePhrase = 'wetlands, reedbeds, and sheltered riverbanks';
    } else if (habLower.contains('marine') || habLower.contains('coast')) {
      placePhrase = 'coastal cliffs, estuaries, and open shorelines';
    } else if (habLower.contains('grassland') || habLower.contains('shrub') || habLower.contains('heath')) {
      placePhrase = 'hedgerows, scrub, heathland, and open grassland';
    } else if (habLower.contains('human') || habLower.contains('urban')) {
      placePhrase = 'gardens, parks, and leafy town streets';
    } else if (lifestyleLower.isNotEmpty) {
      placePhrase = '${lifestyleLower.toLowerCase()} habitats';
    } else {
      return null;
    }

    String timePhrase;
    if (actLower.contains('nocturnal') || actLower.contains('night')) {
      timePhrase = 'at dusk and through the night';
    } else if (actLower.contains('crepuscular') || actLower.contains('dawn') || actLower.contains('dusk')) {
      timePhrase = 'around dawn and dusk';
    } else {
      timePhrase = 'around the dawn chorus and early morning';
    }

    return '$placePhrase $timePhrase';
  }

  static String _peakMonthsLabel(List<double> monthly) {
    final indexed = [for (var i = 0; i < monthly.length; i++) (month: i, score: monthly[i])]
      ..sort((a, b) => b.score.compareTo(a.score));
    return indexed.take(3).map((e) => _monthNames[e.month]).join(', ');
  }

  static String _firstSentences(String text, {int maxSentences = 2}) {
    final clean = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    final matches = RegExp(r'[^.!?]+[.!?]').allMatches(clean).toList();
    if (matches.isEmpty) return clean;
    final taken = matches.take(maxSentences).map((m) => m.group(0)!.trim()).join(' ');
    return taken.isNotEmpty ? taken : clean;
  }

  static String _formatWhen(DateTime dt) {
    final diff = DateTime.now().difference(dt);
    if (diff.inDays == 0) {
      final hh = dt.hour.toString().padLeft(2, '0');
      final mm = dt.minute.toString().padLeft(2, '0');
      return 'today at $hh:$mm';
    }
    if (diff.inDays == 1) return 'yesterday';
    if (diff.inDays < 7) return '${diff.inDays} days ago';
    return '${dt.day} ${_monthNames[dt.month - 1]}';
  }
}
