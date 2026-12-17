import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:plate_share/plate_share.dart';

import '../store/codex_curation.dart';
import '../store/media.dart' show spectrogramBmp;
import 'bird_records.dart';
import 'bundled_slot1_audio.dart';
import 'bundled_sonographs.dart';
import 'species_traits.dart';

Uint8List _renderRefSpectrogramBmp(Float32List samples) =>
    spectrogramBmp(samples, 48000, fftSize: 2048, maxHz: 15000, maxWidth: 1280, height: 400);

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
    this.qualityScore = 0,
    this.startSec,
    this.endSec,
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
  final int qualityScore;
  final double? startSec;
  final double? endSec;

  Map<String, dynamic> toJson() => {
        'url': url,
        'label': label,
        'source': source,
        if (recordist.isNotEmpty) 'recordist': recordist,
        if (location.isNotEmpty) 'location': location,
        if (license.isNotEmpty) 'license': license,
        if (pageUrl != null && pageUrl!.isNotEmpty) 'pageUrl': pageUrl,
        if (qualityScore != 0) 'q': qualityScore,
        if (startSec != null) 'startSec': startSec,
        if (endSec != null) 'endSec': endSec,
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
      qualityScore: (j['q'] as num?)?.toInt() ?? 0,
      startSec: (j['startSec'] as num?)?.toDouble(),
      endSec: (j['endSec'] as num?)?.toDouble(),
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
  final Map<String, Future<File?>> _sonoFetching = {};
  final Map<String, Future<File?>> _bundledSonoFetching = {};
  final Set<String> _prefetched = {};
  final Map<String, ({int mtimeMs, Map<String, List<ReferenceClip>> bySlug})> _audioPackCache = {};
  bool _loaded = false;

  static const _ttlMs = 7 * 86400000;
  static const _cacheSchema = 2;
  static const _agent = 'BirdsongApp/0.1 (https://github.com/dopeytree/birdsongs.ai)';

  static ReferenceAudio? _instance;

  static ReferenceAudio forDir(Directory dataDir) =>
      _instance ??= ReferenceAudio._(dataDir, File('${dataDir.path}/reference_audio_cache.json'));

  @visibleForTesting
  ReferenceAudio.test(Directory dataDir)
      : this._(dataDir, File('${dataDir.path}/reference_audio_cache.json'));

  @visibleForTesting
  Future<void> loadCacheForTest() => _ensureLoaded();

  @visibleForTesting
  List<ReferenceClip>? cachedClipsForTest(String sci) => _cache[sci]?.clips;

  Directory get audioDir => Directory('${_dataDir.path}/reference_audio');

  /// Extracts bundled `asset:` clips or downloads & durably caches [clip]'s audio
  /// file under `<dataDir>/reference_audio/` so played recordings work offline.
  Future<File?> cachedFileFor(ReferenceClip clip) async {
    if (clip.url.startsWith('file:')) {
      final f = File(clip.url.substring(5));
      return await f.exists() ? f : null;
    }
    if (clip.url.startsWith('asset:')) {
      final assetPath = clip.url.substring(6);
      final dot = assetPath.lastIndexOf('.');
      final ext = dot > 0 ? assetPath.substring(dot + 1).toLowerCase() : 'm4a';
      final file = File('${audioDir.path}/${_hashUrl(clip.url)}.$ext');
      try {
        final data = await rootBundle.load(assetPath);
        if (await file.exists() && await file.length() == data.lengthInBytes) {
          return file;
        }
        await audioDir.create(recursive: true);
        final part = File('${file.path}.part');
        await part.writeAsBytes(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          flush: true,
        );
        return await part.rename(file.path);
      } catch (e) {
        debugPrint('bundled audio cache file $assetPath: $e');
        return null;
      }
    }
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

  /// Path where a clean HD (1280x400) reference-call sonograph BMP for [clip] is cached.
  File sonogramFileFor(ReferenceClip clip) =>
      File('${audioDir.path}/${_hashUrl(clip.url)}_hd2.bmp');

  /// Slices [pcm16Le] to the curated `[startSec, min(endSec, startSec + maxSeconds)]`
  /// window so clean BirdNET/VAD-verified call phrases render cleanly.
  @visibleForTesting
  static Float32List extractWindowFromPcm16(
    Uint8List pcm16Le, {
    required double startSec,
    required double endSec,
    int sampleRate = 48000,
    double maxSeconds = 6.0,
  }) {
    final total = pcm16Le.lengthInBytes ~/ 2;
    if (total <= 0) return Float32List(0);
    final clippedEnd = math.min(endSec, startSec + maxSeconds);
    final rawStart = (startSec * sampleRate).round();
    final rawEnd = (clippedEnd * sampleRate).round();
    if (rawStart < 0 || rawStart >= total - 2048 || rawEnd <= rawStart) {
      return extractPeakWindowFromPcm16(pcm16Le, sampleRate: sampleRate, maxSeconds: maxSeconds);
    }
    final endIdx = math.min(rawEnd, total);
    if (endIdx - rawStart < 2048) {
      return extractPeakWindowFromPcm16(pcm16Le, sampleRate: sampleRate, maxSeconds: maxSeconds);
    }
    final bd = ByteData.sublistView(pcm16Le);
    final out = Float32List(endIdx - rawStart);
    for (var i = 0; i < out.length; i++) {
      out[i] = bd.getInt16((rawStart + i) * 2, Endian.little) / 32768.0;
    }
    return out;
  }

  /// Verifies that [bytes] begins with a valid 24-bit BMP header of at least
  /// 32×32 pixels so cached broken 1×400 BMPs are automatically regenerated.
  @visibleForTesting
  static bool isValidSpectrogramBmp(Uint8List bytes) {
    if (bytes.lengthInBytes < 54 || bytes[0] != 0x42 || bytes[1] != 0x4D) {
      return false;
    }
    final bd = ByteData.sublistView(bytes);
    final width = bd.getInt32(18, Endian.little);
    final height = bd.getInt32(22, Endian.little).abs();
    return width >= 32 && height >= 32;
  }

  /// Extracts a contiguous up-to-[maxSeconds] window around the loudest 1-second
  /// energy blocks from 16-bit signed little-endian PCM bytes so leading silence
  /// or spoken announcements are skipped when rendering sonographs.
  static Float32List extractPeakWindowFromPcm16(
    Uint8List pcm16Le, {
    int sampleRate = 48000,
    double maxSeconds = 6.0,
  }) {
    final total = pcm16Le.lengthInBytes ~/ 2;
    if (total <= 0) return Float32List(0);
    final bd = ByteData.sublistView(pcm16Le);
    final all = Float32List(total);
    for (var i = 0; i < total; i++) {
      all[i] = bd.getInt16(i * 2, Endian.little) / 32768.0;
    }
    final maxSamples = (sampleRate * maxSeconds).round();
    if (total <= maxSamples) return all;

    // Score each 1-second block by mean-square energy and pick the hottest
    // contiguous window of length `windowBlocks`.
    final blockSamples = math.max(1, sampleRate);
    final numBlocks = (total / blockSamples).ceil();
    final blockEnergy = Float64List(numBlocks);
    for (var b = 0; b < numBlocks; b++) {
      final start = b * blockSamples;
      final end = math.min(total, start + blockSamples);
      var sum = 0.0;
      for (var i = start; i < end; i++) {
        final s = all[i];
        sum += s * s;
      }
      blockEnergy[b] = sum / math.max(1, end - start);
    }

    final windowBlocks = math.max(1, math.min(numBlocks, maxSeconds.round()));
    var bestStartBlock = 0;
    var windowSum = 0.0;
    for (var b = 0; b < windowBlocks; b++) {
      windowSum += blockEnergy[b];
    }
    var bestSum = windowSum;
    for (var b = windowBlocks; b < numBlocks; b++) {
      windowSum += blockEnergy[b] - blockEnergy[b - windowBlocks];
      if (windowSum > bestSum) {
        bestSum = windowSum;
        bestStartBlock = b - windowBlocks + 1;
      }
    }

    final startIdx = (bestStartBlock * blockSamples).clamp(0, total - 1);
    final endIdx = math.min(total, startIdx + maxSamples);
    return Float32List.sublistView(all, startIdx, endIdx);
  }

  /// Returns a cached vintage-paper sonograph BMP for [clip], decoding its
  /// downloaded reference recording via AVFoundation on Apple platforms and
  /// rendering it in the background on first request.
  Future<File?> ensureSonogramFor(ReferenceClip clip) async {
    final out = sonogramFileFor(clip);
    if (await out.exists() && await out.length() > 0) {
      try {
        final header = await out.openRead(0, 54).fold<List<int>>(
          <int>[],
          (buf, chunk) => buf..addAll(chunk),
        );
        if (isValidSpectrogramBmp(Uint8List.fromList(header))) {
          return out;
        }
        await out.delete();
      } catch (_) {
        try {
          await out.delete();
        } catch (_) {}
      }
    }
    if (!PlateShare.supported) return null;
    return _sonoFetching[clip.url] ??= () async {
      try {
        final audio = await cachedFileFor(clip);
        if (audio == null) return null;
        final pcm = await PlateShare.decodePcm(audio.path, sampleRate: 48000);
        if (pcm == null || pcm.lengthInBytes < 4096) return null;
        final samples = (clip.startSec != null && clip.endSec != null && clip.endSec! > clip.startSec!)
            ? extractWindowFromPcm16(pcm, startSec: clip.startSec!, endSec: clip.endSec!)
            : extractPeakWindowFromPcm16(pcm);
        if (samples.isEmpty) return null;
        final bmp = await compute(_renderRefSpectrogramBmp, samples);
        if (bmp.isEmpty) return null;
        await audioDir.create(recursive: true);
        final part = File('${out.path}.part');
        await part.writeAsBytes(bmp, flush: true);
        return await part.rename(out.path);
      } catch (e) {
        debugPrint('reference sonogram ${clip.url}: $e');
        return null;
      } finally {
        _sonoFetching.remove(clip.url);
      }
    }();
  }

  /// Extracts a bundled 2K UK sonograph WebP (`assets/sonographs/uk/<slug>.webp`)
  /// into `<audioDir>/bundled_<slug>.webp`, or resolves an optional downloaded
  /// NonUK sonograph pack file under `<dataDir>/sonographs/non_uk/<slug>.webp`.
  Future<File?> bundledSonogramFileFor(
    String sci, {
    BundledSonographs? bundledSonographs,
  }) async {
    final store = bundledSonographs ?? BundledSonographs.instance;
    await store.ensureLoaded();
    final entry = store.entryFor(sci);
    if (entry != null) {
      final file = File('${audioDir.path}/bundled_${entry.slug}.webp');
      return _bundledSonoFetching[entry.slug] ??= () async {
        try {
          final data = await rootBundle.load(entry.assetPath);
          if (await file.exists() && await file.length() == data.lengthInBytes) {
            return file;
          }
          await audioDir.create(recursive: true);
          final part = File('${file.path}.part');
          await part.writeAsBytes(
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
            flush: true,
          );
          return await part.rename(file.path);
        } catch (e) {
          debugPrint('bundled sonograph ${entry.assetPath}: $e');
          return null;
        } finally {
          _bundledSonoFetching.remove(entry.slug);
        }
      }();
    }
    for (final slug in BundledSonographs.candidateSlugsFor(sci)) {
      final packFile = File('${_dataDir.path}/sonographs/non_uk/$slug.webp');
      if (await packFile.exists() && await packFile.length() > 0) {
        return packFile;
      }
    }
    return null;
  }

  /// Returns the primary clean reference-call sonograph for [sci], preferring
  /// bundled 2K UK sonographs before fetching/rendering reference audio clips.
  Future<File?> primarySonogramFor(
    String sci, {
    CodexCurationStore? curation,
    BundledSonographs? bundledSonographs,
  }) async {
    final bundled = await bundledSonogramFileFor(sci, bundledSonographs: bundledSonographs);
    if (bundled != null) return bundled;
    final clips = await clipsFor(sci, limit: 2, curation: curation);
    for (final clip in clips) {
      final sono = await ensureSonogramFor(clip);
      if (sono != null) return sono;
    }
    return null;
  }

  Future<List<ReferenceClip>> _downloadedAudioClipsFor(String sci) async {
    final slugs = BundledSonographs.candidateSlugsFor(sci);
    if (slugs.isEmpty) return const [];
    final out = <ReferenceClip>[];
    for (final packSub in const ['audio_packs/uk', 'audio_packs/non_uk']) {
      final bySlug = await _loadDownloadedAudioPack(packSub);
      if (bySlug.isEmpty) continue;
      for (final slug in slugs) {
        final clips = bySlug[slug];
        if (clips != null && clips.isNotEmpty) {
          out.addAll(clips);
          break;
        }
      }
    }
    return out;
  }

  Future<Map<String, List<ReferenceClip>>> _loadDownloadedAudioPack(String packSub) async {
    final packDir = Directory('${_dataDir.path}/$packSub');
    final manifestFile = File('${packDir.path}/manifest.json');
    if (!await manifestFile.exists()) {
      _audioPackCache.remove(packSub);
      return const {};
    }
    final mtimeMs = (await manifestFile.lastModified()).millisecondsSinceEpoch;
    final cached = _audioPackCache[packSub];
    if (cached != null && cached.mtimeMs == mtimeMs) {
      return cached.bySlug;
    }
    try {
      final decoded = jsonDecode(await manifestFile.readAsString());
      if (decoded is! Map) return const {};
      final species = decoded['species'];
      if (species is! Map) return const {};
      final bySlug = <String, List<ReferenceClip>>{};
      for (final entry in species.entries) {
        final slug = entry.key.toString().trim().toLowerCase();
        final list = entry.value;
        if (slug.isEmpty || list is! List) continue;
        final clips = <ReferenceClip>[];
        for (final item in list) {
          if (item is! Map) continue;
          final fileName = (item['file'] as String?)?.trim() ?? '';
          if (fileName.isEmpty) continue;
          final qa = (item['qa_score'] as num?)?.round() ?? 90;
          clips.add(
            ReferenceClip(
              url: 'file:${packDir.path}/$fileName',
              label: (item['label'] as String?) ?? 'Song',
              source: (item['source'] as String?) ?? 'Xeno-canto',
              recordist: (item['recordist'] as String?) ?? '',
              location: (item['location'] as String?) ?? '',
              license: (item['license'] as String?) ?? '',
              pageUrl: item['page_url'] as String?,
              qualityScore: 180 + qa,
            ),
          );
        }
        if (clips.isNotEmpty) bySlug[slug] = clips;
      }
      _audioPackCache[packSub] = (mtimeMs: mtimeMs, bySlug: bySlug);
      return bySlug;
    } catch (e) {
      debugPrint('downloaded audio pack $packSub: $e');
      return const {};
    }
  }

  /// Returns both the primary clean reference-call sonograph and its
  /// corresponding playable audio file/URL for [sci] (resolving audio lazily
  /// via `primaryAudioFor` when no Slot 1 clip is bundled or downloaded).
  Future<({File sonogram, File? audioFile, String audioUrl})?> primaryMediaFor(
    String sci, {
    CodexCurationStore? curation,
    BundledSonographs? bundledSonographs,
    BundledSlot1Audio? bundledAudio,
  }) async {
    final bundledSono = await bundledSonogramFileFor(sci, bundledSonographs: bundledSonographs);
    if (bundledSono != null) {
      final audioStore = bundledAudio ?? BundledSlot1Audio.instance;
      await audioStore.ensureLoaded();
      final bundledClip = audioStore.clipFor(sci);
      if (bundledClip != null && !(curation?.isAudioRejected(sci, bundledClip.url) ?? false)) {
        final audioFile = await cachedFileFor(bundledClip);
        return (sonogram: bundledSono, audioFile: audioFile, audioUrl: bundledClip.url);
      }
      final packClips = await _downloadedAudioClipsFor(sci);
      for (final pc in packClips) {
        if (curation?.isAudioRejected(sci, pc.url) ?? false) continue;
        final audioFile = await cachedFileFor(pc);
        if (audioFile != null) {
          return (sonogram: bundledSono, audioFile: audioFile, audioUrl: pc.url);
        }
      }
      return (sonogram: bundledSono, audioFile: null, audioUrl: '');
    }
    final clips = await clipsFor(sci, limit: 2, curation: curation);
    for (final clip in clips) {
      final sono = await ensureSonogramFor(clip);
      if (sono != null) {
        final audioFile = await cachedFileFor(clip);
        return (sonogram: sono, audioFile: audioFile, audioUrl: clip.url);
      }
    }
    return null;
  }

  /// Resolves the playable audio file (if cached) or URL for the primary
  /// reference recording of [sci].
  Future<({File? file, String? url})?> primaryAudioFor(
    String sci, {
    CodexCurationStore? curation,
  }) async {
    final clips = await clipsFor(sci, limit: 2, curation: curation);
    if (clips.isEmpty) return null;
    for (final clip in clips) {
      final sono = sonogramFileFor(clip);
      if (await sono.exists() && await sono.length() > 0) {
        final cached = await cachedFileFor(clip);
        return (file: cached, url: clip.url);
      }
    }
    final first = clips.first;
    final cached = await cachedFileFor(first);
    return (file: cached, url: first.url);
  }

  /// Pre-downloads up to 2 reference clips (Song + Call) and builds the cached
  /// reference sonograph for [sci] in the background when a bird is detected.
  Future<void> prefetchForSpecies(
    String sci, {
    CodexCurationStore? curation,
  }) async {
    if (!_prefetched.add(sci)) return;
    var ready = false;
    try {
      final clips = await clipsFor(sci, limit: 2, curation: curation);
      if (clips.isEmpty) return;
      for (final clip in clips) {
        await cachedFileFor(clip);
      }
      for (final clip in clips) {
        final sono = await ensureSonogramFor(clip);
        if (sono != null) {
          ready = true;
          break;
        }
      }
    } catch (e) {
      debugPrint('prefetch reference audio $sci: $e');
    } finally {
      if (!ready) _prefetched.remove(sci);
    }
  }

  static String? _xcIdForClip(ReferenceClip clip) {
    for (final raw in [clip.pageUrl, clip.url]) {
      if (raw == null || raw.isEmpty) continue;
      final m = RegExp(r'xeno-canto\.org/(\d+)', caseSensitive: false).firstMatch(raw);
      if (m != null) return m.group(1);
    }
    return null;
  }

  /// Returns up to [limit] (default 2) public recordings for [sci], prioritising
  /// bundled Slot 1 audio, then pre-verified SQLite picks (`reference_audio`)
  /// before querying GBIF/iNaturalist, and skipping any URL marked `'wrong'` in
  /// [curation] or duplicate Xeno-canto IDs.
  Future<List<ReferenceClip>> clipsFor(
    String sci, {
    int limit = 2,
    CodexCurationStore? curation,
    SpeciesTraits? traits,
    BundledSlot1Audio? bundled,
  }) async {
    final bundledStore = bundled ?? BundledSlot1Audio.instance;
    await bundledStore.ensureLoaded();
    final seenUrls = <String>{};
    final seenXcIds = <String>{};
    final priorityClips = <ReferenceClip>[];

    void addPriorityClip(ReferenceClip clip) {
      if (curation?.isAudioRejected(sci, clip.url) ?? false) return;
      final xcId = _xcIdForClip(clip);
      if (!seenUrls.add(clip.url)) return;
      if (xcId != null && !seenXcIds.add(xcId)) return;
      priorityClips.add(clip);
    }

    final bundledClip = bundledStore.clipFor(sci);
    if (bundledClip != null) {
      addPriorityClip(bundledClip);
    }

    final packClips = await _downloadedAudioClipsFor(sci);
    for (final pc in packClips) {
      addPriorityClip(pc);
    }

    final curated = (traits ?? SpeciesTraits.active)?.referenceAudioFor(sci) ?? const <CuratedAudioClip>[];
    for (final c in curated) {
      addPriorityClip(
        ReferenceClip(
          url: c.url,
          label: c.label,
          source: c.source,
          recordist: c.recordist,
          location: c.location,
          license: c.license,
          pageUrl: c.pageUrl,
          qualityScore: 100 + c.qaScore.round(),
          startSec: c.startSec,
          endSec: c.endSec,
        ),
      );
    }
    if (priorityClips.length >= limit) {
      return priorityClips.take(limit).toList(growable: false);
    }

    await _ensureLoaded();
    final all = await _fetchPool(sci);
    final filtered = [
      for (final c in all)
        if (!seenUrls.contains(c.url) &&
            (_xcIdForClip(c) == null || !seenXcIds.contains(_xcIdForClip(c))) &&
            !(curation?.isAudioRejected(sci, c.url) ?? false))
          c,
    ];
    final remotePicks = pickDiverseClips(filtered, limit: limit - priorityClips.length);
    return [...priorityClips, ...remotePicks];
  }

  Future<List<ReferenceClip>> _fetchPool(String sci) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final hit = _cache[sci];
    if (hit != null && now - hit.fetchedAt < _ttlMs) {
      return hit.clips;
    }
    return _inflight[sci] ??= _queryRemote(sci).then((clips) {
      _inflight.remove(sci);
      if (clips.isEmpty && hit != null && hit.clips.isNotEmpty) {
        return hit.clips;
      }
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
          'limit': '40',
        }));
        if (raw is Map<String, dynamic>) {
          addAll(parseGbifSounds(raw));
        }
      } catch (e) {
        debugPrint('gbif sound $sci: $e');
      }
    }

    // 2. Always also query iNaturalist Research-Grade ordered by community votes so
    // well-regarded recordings can outrank noisy/ungraded GBIF clips, but bound the
    // supplementary wait when GBIF has already provided clips.
    final inatTimeout = pool.isNotEmpty ? const Duration(seconds: 4) : const Duration(seconds: 15);
    try {
      final raw = await _getJson(
        Uri.https('api.inaturalist.org', '/v1/observations', {
          'taxon_name': sci,
          'sounds': 'true',
          'quality_grade': 'research',
          'per_page': '10',
          'order_by': 'votes',
        }),
        timeout: inatTimeout,
      );
      if (raw is Map<String, dynamic>) {
        addAll(parseInatSounds(raw));
      }
    } catch (e) {
      debugPrint('inat sound $sci: $e');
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

  /// Heuristic quality score used to prefer clean, community-verified Song/Call
  /// clips over noisy, distant, nocturnal-flight-call, or low-grade recordings.
  @visibleForTesting
  static int scoreClipQuality({
    required String source,
    required String label,
    required String remarks,
    int votes = 0,
  }) {
    var score = 0;
    final low = remarks.toLowerCase();

    // Parse Xeno-canto quality grades when surfaced in remarks/properties.
    final gradeMatch = RegExp(r'(?:quality|grade)\s*[:=]?\s*([abcde])\b').firstMatch(low);
    if (gradeMatch != null) {
      score += switch (gradeMatch.group(1)) {
        'a' => 40,
        'b' => 25,
        'c' => -15,
        'd' || 'e' => -45,
        _ => 0,
      };
    }

    if (source == 'iNaturalist') {
      if (votes >= 3) {
        score += 30;
      } else if (votes >= 1) {
        score += 18;
      }
    }

    if (label == 'Song') {
      score += 12;
    } else if (label != 'Recording') {
      score += 8;
    }

    if (RegExp(r'\b(nocturnal|nfc|nocmig|distant|faint|far\s+away|noisy|wind|rain|traffic|background|uncertain|unidentified|poor|static)\b')
        .hasMatch(low)) {
      score -= 35;
    }

    return score;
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
      final remarks =
          '${item['occurrenceRemarks'] ?? ''} ${item['behavior'] ?? ''} ${item['eventRemarks'] ?? ''} ${item['fieldNotes'] ?? ''} ${item['dynamicProperties'] ?? ''}';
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
        final clipSource = url.contains('xeno-canto.org') ? 'Xeno-canto' : source;
        final label = inferLabel(mediaDesc);
        out.add(ReferenceClip(
          url: url,
          label: label,
          source: clipSource,
          recordist: rec,
          location: location,
          license: '${m['license'] ?? item['license'] ?? ''}'.trim(),
          pageUrl: page,
          qualityScore: scoreClipQuality(
            source: clipSource,
            label: label,
            remarks: mediaDesc,
          ),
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
      final votes = ((obs['faves_count'] as num?)?.toInt() ?? 0) +
          ((obs['cached_votes_total'] as num?)?.toInt() ?? 0) +
          ((obs['num_identification_agreements'] as num?)?.toInt() ?? 0);
      for (final s in sounds) {
        if (s is! Map) continue;
        final url = (s['file_url'] as String?)?.trim() ?? '';
        if (url.isEmpty || !url.startsWith('http')) continue;
        final mime = s['file_content_type'] as String?;
        if (!isApplePlayable(url, mime: mime)) continue;
        final label = inferLabel(desc);
        out.add(ReferenceClip(
          url: url,
          label: label,
          source: 'iNaturalist',
          recordist: recordist,
          location: location,
          license: '${s['license_code'] ?? ''}'.trim(),
          pageUrl: pageUrl,
          qualityScore: scoreClipQuality(
            source: 'iNaturalist',
            label: label,
            remarks: desc,
            votes: votes,
          ),
        ));
      }
    }
    return out;
  }

  /// Selects up to [limit] clips maximizing quality first, then vocalisation
  /// diversity (prefers 1 Song + 1 Call, preferring Xeno-canto on ties).
  @visibleForTesting
  static List<ReferenceClip> pickDiverseClips(List<ReferenceClip> pool, {int limit = 2}) {
    if (pool.isEmpty || limit <= 0) return const [];
    final sorted = List<ReferenceClip>.from(pool)
      ..sort((a, b) {
        final q = b.qualityScore.compareTo(a.qualityScore);
        if (q != 0) return q;
        final ax = a.source == 'Xeno-canto' ? 0 : 1;
        final bx = b.source == 'Xeno-canto' ? 0 : 1;
        return ax.compareTo(bx);
      });
    if (sorted.length <= limit) return sorted;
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

  Future<Object?> _getJson(Uri uri, {Duration timeout = const Duration(seconds: 15)}) async {
    final connectTimeout = timeout < const Duration(seconds: 10) ? timeout : const Duration(seconds: 10);
    final client = HttpClient()..connectionTimeout = connectTimeout;
    try {
      final req = await client.getUrl(uri).timeout(timeout);
      req.headers.set(HttpHeaders.userAgentHeader, _agent);
      final res = await req.close().timeout(timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(await res.transform(utf8.decoder).join().timeout(timeout));
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      if (!await _cacheFile.exists()) return;
      final decoded = jsonDecode(await _cacheFile.readAsString());
      if (decoded is! Map) return;
      final schemaMatches = decoded['schema'] == _cacheSchema;
      for (final e in decoded.entries) {
        if (e.key is! String || e.value is! Map) continue;
        final m = e.value as Map;
        final t = schemaMatches ? ((m['t'] as num?)?.toInt() ?? 0) : 0;
        final raw = m['v'];
        final clips = <ReferenceClip>[
          if (raw is List)
            for (final x in raw)
              if (x is Map) ...[
                if (ReferenceClip.fromJson(Map<String, dynamic>.from(x)) case final c?) c,
              ],
        ];
        if (clips.isNotEmpty || schemaMatches) {
          _cache[e.key as String] = (fetchedAt: t, clips: clips);
        }
      }
    } catch (e) {
      debugPrint('reference audio cache read: $e');
    }
  }

  void _saveCache() {
    final payload = <String, dynamic>{
      'schema': _cacheSchema,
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
