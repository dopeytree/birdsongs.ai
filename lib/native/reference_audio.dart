import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../store/codex_curation.dart';
import 'bird_records.dart';

/// One public reference audio recording for a species (e.g. a Song or Call
/// from Xeno-canto via GBIF Sound Media, or iNaturalist Research-Grade).
class ReferenceClip {
  const ReferenceClip({
    required this.url,
    required this.label,
    required this.source,
    this.recordist = '',
    this.location = '',
    this.license = '',
    this.pageUrl,
  });

  final String url;

  /// Short vocalisation label: `'Song'`, `'Call'`, or `'Recording'`.
  final String label;

  /// Source name (`'Xeno-canto'`, `'iNaturalist'`, `'GBIF'`).
  final String source;
  final String recordist;
  final String location;
  final String license;
  final String? pageUrl;

  Map<String, dynamic> toJson() => {
        'url': url,
        'label': label,
        'source': source,
        if (recordist.isNotEmpty) 'recordist': recordist,
        if (location.isNotEmpty) 'location': location,
        if (license.isNotEmpty) 'license': license,
        if (pageUrl != null && pageUrl!.isNotEmpty) 'pageUrl': pageUrl,
      };

  static ReferenceClip? fromJson(Map<String, dynamic> j) {
    final url = j['url'];
    if (url is! String || url.isEmpty) return null;
    return ReferenceClip(
      url: url,
      label: (j['label'] as String?) ?? 'Recording',
      source: (j['source'] as String?) ?? 'Public archive',
      recordist: (j['recordist'] as String?) ?? '',
      location: (j['location'] as String?) ?? '',
      license: (j['license'] as String?) ?? '',
      pageUrl: j['pageUrl'] is String ? j['pageUrl'] as String : null,
    );
  }
}

/// Zero-API-key reference audio fetcher returning up to 2 Apple-playable
/// (`.mp3` / `.m4a` / `.wav`) public recordings per species:
///
/// 1. **GBIF Occurrence Media (`mediaType=Sound`)** — surfaces Xeno-canto MP3
///    recordings with recordist, locality, license & source page.
/// 2. **iNaturalist Research-Grade (`sounds=true`)** — fallback/supplement in
///    `.m4a`/`.mp3` format.
///
/// Results are cached on disk (`reference_audio_cache.json`, 7-day TTL) and
/// automatically skip any URL flagged `'wrong'` in [CodexCurationStore].
class ReferenceAudio {
  ReferenceAudio._(this._dataDir, this._cacheFile);

  final Directory _dataDir;
  final File _cacheFile;
  final Map<String, ({int fetchedAt, List<ReferenceClip> clips})> _cache = {};
  final Map<String, Future<List<ReferenceClip>>> _inflight = {};
  final Map<String, Future<File?>> _audioFetching = {};
  bool _loaded = false;

  static const _ttlMs = 7 * 86400000;
  static const _agent = 'BirdsongApp/0.1 (https://github.com/dopeytree/birdsongs.ai)';

  static ReferenceAudio? _instance;

  static ReferenceAudio forDir(Directory dataDir) =>
      _instance ??= ReferenceAudio._(dataDir, File('${dataDir.path}/reference_audio_cache.json'));

  Directory get audioDir => Directory('${_dataDir.path}/reference_audio');

  /// Downloads & durably caches [clip]'s audio file under `<dataDir>/reference_audio/`
  /// so played reference recordings work offline and can be repackaged later.
  Future<File?> cachedFileFor(ReferenceClip clip) async {
    final ext = clip.url.toLowerCase().contains('.m4a')
        ? 'm4a'
        : clip.url.toLowerCase().contains('.wav')
            ? 'wav'
            : 'mp3';
    final file = File('${audioDir.path}/${_hashUrl(clip.url)}.$ext');
    if (await file.exists() && await file.length() > 0) return file;
    return _audioFetching[clip.url] ??= () async {
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
      try {
        await audioDir.create(recursive: true);
        final req = await client.getUrl(Uri.parse(clip.url));
        req.headers.set(HttpHeaders.userAgentHeader, _agent);
        final res = await req.close().timeout(const Duration(seconds: 25));
        if (res.statusCode != 200) {
          await res.drain<void>();
          return null;
        }
        final part = File('${file.path}.part');
        final sink = part.openWrite();
        await res.pipe(sink);
        return await part.rename(file.path);
      } catch (e) {
        debugPrint('reference audio cache file ${clip.url}: $e');
        return null;
      } finally {
        client.close();
        _audioFetching.remove(clip.url);
      }
    }();
  }

  static String _hashUrl(String url) {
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

  /// Returns up to [limit] (default 2) public recordings for [sci], skipping
  /// any URL marked `'wrong'` in [curation].
  Future<List<ReferenceClip>> clipsFor(
    String sci, {
    int limit = 2,
    CodexCurationStore? curation,
  }) async {
    await _ensureLoaded();
    final all = await _fetchPool(sci);
    final filtered = [
      for (final c in all)
        if (!(curation?.isAudioRejected(sci, c.url) ?? false)) c,
    ];
    return pickDiverseClips(filtered, limit: limit);
  }

  Future<List<ReferenceClip>> _fetchPool(String sci) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final hit = _cache[sci];
    if (hit != null && now - hit.fetchedAt < _ttlMs) {
      return hit.clips;
    }
    return _inflight[sci] ??= _queryRemote(sci).then((clips) {
      _inflight.remove(sci);
      _cache[sci] = (fetchedAt: DateTime.now().millisecondsSinceEpoch, clips: clips);
      _saveCache();
      return clips;
    }).catchError((Object e) {
      _inflight.remove(sci);
      debugPrint('reference audio $sci: $e');
      return hit?.clips ?? const <ReferenceClip>[];
    });
  }

  Future<List<ReferenceClip>> _queryRemote(String sci) async {
    final pool = <ReferenceClip>[];
    final seenUrls = <String>{};

    void addAll(List<ReferenceClip> items) {
      for (final c in items) {
        if (seenUrls.add(c.url)) pool.add(c);
      }
    }

    // 1. Primary: GBIF Occurrence Sound Media (includes Xeno-canto MP3s, zero API key)
    final key = await BirdRecords.keyFor(sci);
    if (key != null) {
      try {
        final raw = await _getJson(Uri.https('api.gbif.org', '/v1/occurrence/search', {
          'taxonKey': '$key',
          'mediaType': 'Sound',
          'limit': '25',
        }));
        if (raw is Map<String, dynamic>) {
          addAll(parseGbifSounds(raw));
        }
      } catch (e) {
        debugPrint('gbif sound $sci: $e');
      }
    }

    // 2. Fallback / supplement: iNaturalist Research-Grade M4A/MP3 observations
    if (pool.length < 4) {
      try {
        final raw = await _getJson(Uri.https('api.inaturalist.org', '/v1/observations', {
          'taxon_name': sci,
          'sounds': 'true',
          'quality_grade': 'research',
          'per_page': '10',
          'order_by': 'votes',
        }));
        if (raw is Map<String, dynamic>) {
          addAll(parseInatSounds(raw));
        }
      } catch (e) {
        debugPrint('inat sound $sci: $e');
      }
    }

    return pool;
  }

  /// Whether a sound URL/mime is natively playable on iOS & macOS AVPlayer
  /// (accepts MP3, M4A/AAC, WAV; rejects OGG/Opus/FLAC).
  @visibleForTesting
  static bool isApplePlayable(String url, {String? mime}) {
    final m = (mime ?? '').toLowerCase();
    final u = url.toLowerCase();
    if (u.contains('.ogg') || u.contains('.oga') || u.contains('.opus') || u.contains('.flac')) {
      return false;
    }
    if (m.contains('ogg') || m.contains('opus') || m.contains('flac')) return false;
    if (m.contains('mpeg') || m.contains('mp3') || m.contains('mp4') || m.contains('m4a') || m.contains('wav')) {
      return true;
    }
    if (u.contains('xeno-canto.org/') && (u.endsWith('/download') || u.contains('.mp3'))) {
      return true;
    }
    return RegExp(r'\.(mp3|m4a|mp4|wav|aac)(\?|$)').hasMatch(u);
  }

  /// Infers a clean vocalisation label (`'Song'`, `'Call'`, or `'Recording'`)
  /// from occurrence remarks / title metadata.
  @visibleForTesting
  static String inferLabel(String text) {
    final low = text.toLowerCase();
    if (RegExp(r'\bsong\b|\bsinging\b|\bsubsong\b|\bduet\b').hasMatch(low)) return 'Song';
    if (RegExp(r'\balarm\b').hasMatch(low)) return 'Alarm call';
    if (RegExp(r'\bflight\b').hasMatch(low)) return 'Flight call';
    if (RegExp(r'\bdrum').hasMatch(low)) return 'Drumming';
    if (RegExp(r'\bcall\b|\bchatter\b|\bscold\b|\bbegging\b').hasMatch(low)) return 'Call';
    return 'Recording';
  }

  @visibleForTesting
  static List<ReferenceClip> parseGbifSounds(Map<String, dynamic> json) {
    final results = json['results'];
    if (results is! List) return const [];
    final out = <ReferenceClip>[];
    for (final item in results) {
      if (item is! Map) continue;
      final media = item['media'];
      if (media is! List) continue;
      final dataset = '${item['datasetName'] ?? ''}'.toLowerCase();
      final isXc = dataset.contains('xeno-canto') || '${item['institutionCode'] ?? ''}'.toLowerCase() == 'xc';
      final source = isXc ? 'Xeno-canto' : 'GBIF';
      final recordist = '${item['recordedBy'] ?? ''}'.trim();
      final locParts = [
        '${item['locality'] ?? ''}'.trim(),
        '${item['country'] ?? ''}'.trim(),
      ].where((s) => s.isNotEmpty).toList();
      final location = locParts.join(', ');
      final remarks = '${item['occurrenceRemarks'] ?? ''} ${item['behavior'] ?? ''} ${item['eventRemarks'] ?? ''}';
      final occPage = item['references'] is String ? item['references'] as String : null;
      for (final m in media) {
        if (m is! Map) continue;
        final type = '${m['type'] ?? ''}'.toLowerCase();
        if (type.isNotEmpty && type != 'sound') continue;
        final url = (m['identifier'] as String?)?.trim() ?? '';
        if (url.isEmpty || !url.startsWith('http')) continue;
        final mime = m['format'] as String?;
        if (!isApplePlayable(url, mime: mime)) continue;
        final mediaDesc = '${m['title'] ?? ''} ${m['description'] ?? ''} $remarks';
        final rec = ('${m['creator'] ?? ''}'.trim().isNotEmpty) ? '${m['creator']}'.trim() : recordist;
        final page = (m['references'] is String && (m['references'] as String).isNotEmpty)
            ? m['references'] as String
            : occPage;
        out.add(ReferenceClip(
          url: url,
          label: inferLabel(mediaDesc),
          source: url.contains('xeno-canto.org') ? 'Xeno-canto' : source,
          recordist: rec,
          location: location,
          license: '${m['license'] ?? item['license'] ?? ''}'.trim(),
          pageUrl: page,
        ));
      }
    }
    return out;
  }

  @visibleForTesting
  static List<ReferenceClip> parseInatSounds(Map<String, dynamic> json) {
    final results = json['results'];
    if (results is! List) return const [];
    final out = <ReferenceClip>[];
    for (final obs in results) {
      if (obs is! Map) continue;
      final sounds = obs['sounds'];
      if (sounds is! List) continue;
      final user = obs['user'] is Map ? obs['user'] as Map : const {};
      final recordist = '${user['name'] ?? user['login'] ?? ''}'.trim();
      final location = '${obs['place_guess'] ?? ''}'.trim();
      final pageUrl = obs['uri'] is String ? obs['uri'] as String : null;
      final desc = '${obs['description'] ?? ''}';
      for (final s in sounds) {
        if (s is! Map) continue;
        final url = (s['file_url'] as String?)?.trim() ?? '';
        if (url.isEmpty || !url.startsWith('http')) continue;
        final mime = s['file_content_type'] as String?;
        if (!isApplePlayable(url, mime: mime)) continue;
        out.add(ReferenceClip(
          url: url,
          label: inferLabel(desc),
          source: 'iNaturalist',
          recordist: '${s['attribution'] ?? ''}'.trim().isNotEmpty ? recordist : recordist,
          location: location,
          license: '${s['license_code'] ?? ''}'.trim(),
          pageUrl: pageUrl,
        ));
      }
    }
    return out;
  }

  /// Selects up to [limit] clips maximizing vocalisation diversity (prefers
  /// 1 Song + 1 Call, preferring Xeno-canto first).
  @visibleForTesting
  static List<ReferenceClip> pickDiverseClips(List<ReferenceClip> pool, {int limit = 2}) {
    if (pool.length <= limit) return pool;
    final sorted = List<ReferenceClip>.from(pool)
      ..sort((a, b) {
        final ax = a.source == 'Xeno-canto' ? 0 : 1;
        final bx = b.source == 'Xeno-canto' ? 0 : 1;
        return ax.compareTo(bx);
      });
    final chosen = <ReferenceClip>[];
    ReferenceClip? song;
    ReferenceClip? call;
    for (final c in sorted) {
      if (song == null && c.label == 'Song') song = c;
      if (call == null && c.label != 'Song' && c.label != 'Recording') call = c;
    }
    if (song != null) chosen.add(song);
    if (call != null && chosen.length < limit && call.url != song?.url) chosen.add(call);
    for (final c in sorted) {
      if (chosen.length >= limit) break;
      if (chosen.every((e) => e.url != c.url)) chosen.add(c);
    }
    return chosen;
  }

  Future<Object?> _getJson(Uri uri) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.getUrl(uri);
      req.headers.set(HttpHeaders.userAgentHeader, _agent);
      final res = await req.close().timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) return null;
      return jsonDecode(await res.transform(utf8.decoder).join());
    } finally {
      client.close();
    }
  }

  Future<void> _ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      if (!await _cacheFile.exists()) return;
      final decoded = jsonDecode(await _cacheFile.readAsString());
      if (decoded is! Map) return;
      for (final e in decoded.entries) {
        if (e.key is! String || e.value is! Map) continue;
        final m = e.value as Map;
        final t = (m['t'] as num?)?.toInt() ?? 0;
        final raw = m['v'];
        final clips = <ReferenceClip>[
          if (raw is List)
            for (final x in raw)
              if (x is Map) ...[
                if (ReferenceClip.fromJson(Map<String, dynamic>.from(x)) case final c?) c,
              ],
        ];
        _cache[e.key as String] = (fetchedAt: t, clips: clips);
      }
    } catch (e) {
      debugPrint('reference audio cache read: $e');
    }
  }

  void _saveCache() {
    final payload = {
      for (final e in _cache.entries)
        e.key: {
          't': e.value.fetchedAt,
          'v': [for (final c in e.value.clips) c.toJson()],
        },
    };
    Future(() async {
      try {
        await _cacheFile.parent.create(recursive: true);
        final tmp = File('${_cacheFile.path}.pending');
        await tmp.writeAsString(jsonEncode(payload), flush: true);
        await tmp.rename(_cacheFile.path);
      } catch (_) {}
    });
  }
}
