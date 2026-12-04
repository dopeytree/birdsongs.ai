import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';

import 'bird_records.dart';

/// One recent nearby wild observation of a species (from GBIF or iNaturalist).
class NearbySighting {
  const NearbySighting({
    required this.sci,
    required this.common,
    required this.at,
    required this.distanceKm,
    required this.source,
    this.observedOn,
    this.placeName = '',
    this.observer = '',
    this.pageUrl,
  });

  final String sci;
  final String common;
  final LatLng at;
  final double distanceKm;

  /// `'iNaturalist'` or `'GBIF'`.
  final String source;
  final DateTime? observedOn;
  final String placeName;
  final String observer;
  final String? pageUrl;

  String get distanceLabel => distanceKm < 1.0
      ? '${(distanceKm * 1000).round()} m'
      : (distanceKm < 10.0 ? '${distanceKm.toStringAsFixed(1)} km' : '${distanceKm.round()} km');

  String get whenLabel {
    final d = observedOn;
    if (d == null) return '';
    final days = DateTime.now().difference(d).inDays;
    if (days <= 0) return 'today';
    if (days == 1) return 'yesterday';
    if (days < 30) return '$days days ago';
    if (days < 365) return '${(days / 30).round()} mo ago';
    return '${d.year}';
  }
}

/// A nearby birding spot / reserve / hide shown alongside local sightings.
class NearbyHotspot {
  const NearbyHotspot({
    required this.name,
    required this.kind,
    required this.at,
    required this.distanceKm,
    this.link,
  });

  final String name;
  final String kind;
  final LatLng at;
  final double distanceKm;
  final String? link;

  String get distanceLabel => distanceKm < 1.0
      ? '${(distanceKm * 1000).round()} m'
      : (distanceKm < 10.0 ? '${distanceKm.toStringAsFixed(1)} km' : '${distanceKm.round()} km');
}

/// Zero-API-key service for discovering where a species has been seen/heard
/// nearby (GBIF + iNaturalist) and opening coordinate-centered birding spots
/// on Birdingplaces.eu.
class NearbyBirds {
  static const _agent = 'BirdsongApp/0.1 (https://github.com/dopeytree/birdsongs.ai)';
  static final Map<String, Future<List<NearbySighting>>> _cache = {};

  /// Builds a coordinate-centered Birdingplaces.eu search link so users can
  /// explore community birding guides around any map point without scraping.
  static Uri birdingplacesUrl(LatLng center, {int zoom = 11}) {
    final lat = center.latitude.toStringAsFixed(4);
    final lng = center.longitude.toStringAsFixed(4);
    return Uri.parse('https://www.birdingplaces.eu/en/find-a-birdingplace?lat=$lat&lng=$lng&zoom=$zoom');
  }

  /// Great-circle Haversine distance in kilometres between [a] and [b].
  static double distanceKm(LatLng a, LatLng b) {
    const r = 6371.0;
    final dLat = (b.latitude - a.latitude) * math.pi / 180;
    final dLon = (b.longitude - a.longitude) * math.pi / 180;
    final lat1 = a.latitude * math.pi / 180;
    final lat2 = b.latitude * math.pi / 180;
    final h = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1) * math.cos(lat2) * math.sin(dLon / 2) * math.sin(dLon / 2);
    return 2 * r * math.asin(math.sqrt(h.clamp(0.0, 1.0)));
  }

  /// Fetches recent nearby sightings of [sci] within [radiusKm] of [center]
  /// (cached per rounded 0.1° cell for the session).
  static Future<List<NearbySighting>> sightingsNear({
    required String sci,
    required String common,
    required LatLng center,
    double radiusKm = 40,
  }) {
    final key = '$sci|${(center.latitude * 10).round()}|${(center.longitude * 10).round()}|${radiusKm.round()}';
    return _cache[key] ??= _fetchSightings(sci, common, center, radiusKm).catchError((Object e) {
      debugPrint('nearby $sci: $e');
      _cache.remove(key);
      return const <NearbySighting>[];
    });
  }

  static Future<List<NearbySighting>> _fetchSightings(
    String sci,
    String common,
    LatLng center,
    double radiusKm,
  ) async {
    final out = <NearbySighting>[];

    // 1. iNaturalist recent research-grade observations (fast, rich place_guess + date)
    try {
      final raw = await _getJson(Uri.https('api.inaturalist.org', '/v1/observations', {
        'taxon_name': sci,
        'lat': center.latitude.toStringAsFixed(4),
        'lng': center.longitude.toStringAsFixed(4),
        'radius': radiusKm.round().toString(),
        'quality_grade': 'research',
        'order_by': 'observed_on',
        'order': 'desc',
        'per_page': '20',
      }));
      if (raw is Map<String, dynamic>) {
        out.addAll(parseInatSightings(raw, sci: sci, common: common, center: center));
      }
    } catch (e) {
      debugPrint('nearby inat $sci: $e');
    }

    // 2. GBIF occurrence search within bounding box (eBird/BTO/citizen records)
    final key = await BirdRecords.keyFor(sci);
    if (key != null && out.length < 18) {
      try {
        final dLat = radiusKm / 111.0;
        final dLon = radiusKm / (111.0 * math.cos(center.latitude * math.pi / 180).abs().clamp(0.15, 1.0));
        final minLat = (center.latitude - dLat).clamp(-89.9, 89.9).toStringAsFixed(3);
        final maxLat = (center.latitude + dLat).clamp(-89.9, 89.9).toStringAsFixed(3);
        final minLon = (center.longitude - dLon).clamp(-179.9, 179.9).toStringAsFixed(3);
        final maxLon = (center.longitude + dLon).clamp(-179.9, 179.9).toStringAsFixed(3);
        final minYear = DateTime.now().year - 4;
        final raw = await _getJson(Uri.https('api.gbif.org', '/v1/occurrence/search', {
          'taxonKey': '$key',
          'hasCoordinate': 'true',
          'decimalLatitude': '$minLat,$maxLat',
          'decimalLongitude': '$minLon,$maxLon',
          'year': '$minYear,${DateTime.now().year}',
          'limit': '25',
        }));
        if (raw is Map<String, dynamic>) {
          out.addAll(parseGbifSightings(raw, sci: sci, common: common, center: center));
        }
      } catch (e) {
        debugPrint('nearby gbif $sci: $e');
      }
    }

    return deduplicateAndSort(out);
  }

  @visibleForTesting
  static List<NearbySighting> parseInatSightings(
    Map<String, dynamic> json, {
    required String sci,
    required String common,
    required LatLng center,
  }) {
    final results = json['results'];
    if (results is! List) return const [];
    final out = <NearbySighting>[];
    for (final obs in results) {
      if (obs is! Map) continue;
      LatLng? pt;
      final geo = obs['geojson'];
      if (geo is Map && geo['coordinates'] is List && (geo['coordinates'] as List).length >= 2) {
        final c = geo['coordinates'] as List;
        final lon = (c[0] as num?)?.toDouble();
        final lat = (c[1] as num?)?.toDouble();
        if (lat != null && lon != null) pt = LatLng(lat, lon);
      }
      if (pt == null && obs['location'] is String) {
        final parts = (obs['location'] as String).split(',');
        if (parts.length == 2) {
          final lat = double.tryParse(parts[0].trim());
          final lon = double.tryParse(parts[1].trim());
          if (lat != null && lon != null) pt = LatLng(lat, lon);
        }
      }
      if (pt == null) continue;
      final user = obs['user'] is Map ? obs['user'] as Map : const {};
      final dt = DateTime.tryParse('${obs['observed_on'] ?? ''}');
      out.add(NearbySighting(
        sci: sci,
        common: common,
        at: pt,
        distanceKm: distanceKm(center, pt),
        source: 'iNaturalist',
        observedOn: dt,
        placeName: '${obs['place_guess'] ?? ''}'.trim(),
        observer: '${user['name'] ?? user['login'] ?? ''}'.trim(),
        pageUrl: obs['uri'] is String ? obs['uri'] as String : null,
      ));
    }
    return out;
  }

  @visibleForTesting
  static List<NearbySighting> parseGbifSightings(
    Map<String, dynamic> json, {
    required String sci,
    required String common,
    required LatLng center,
  }) {
    final results = json['results'];
    if (results is! List) return const [];
    final out = <NearbySighting>[];
    for (final r in results) {
      if (r is! Map) continue;
      final lat = (r['decimalLatitude'] as num?)?.toDouble();
      final lon = (r['decimalLongitude'] as num?)?.toDouble();
      if (lat == null || lon == null) continue;
      final pt = LatLng(lat, lon);
      final dt = DateTime.tryParse('${r['eventDate'] ?? ''}');
      final place = [
        '${r['locality'] ?? ''}'.trim(),
        '${r['stateProvince'] ?? ''}'.trim(),
      ].where((s) => s.isNotEmpty).join(', ');
      final key = r['key'];
      out.add(NearbySighting(
        sci: sci,
        common: common,
        at: pt,
        distanceKm: distanceKm(center, pt),
        source: 'GBIF',
        observedOn: dt,
        placeName: place,
        observer: '${r['recordedBy'] ?? ''}'.trim(),
        pageUrl: key != null ? 'https://www.gbif.org/occurrence/$key' : null,
      ));
    }
    return out;
  }

  /// Deduplicates sightings within ~200 m on the same day and sorts newest &
  /// closest first.
  @visibleForTesting
  static List<NearbySighting> deduplicateAndSort(List<NearbySighting> raw, {int limit = 25}) {
    final sorted = List<NearbySighting>.from(raw)
      ..sort((a, b) {
        // Bucket recency by fixed 7-day windows relative to epoch so the
        // comparator is strictly transitive and very close sightings win within
        // the same week.
        final epoch = DateTime(1970);
        final wa = (a.observedOn ?? epoch).difference(epoch).inDays ~/ 7;
        final wb = (b.observedOn ?? epoch).difference(epoch).inDays ~/ 7;
        if (wa != wb) return wb.compareTo(wa);
        return a.distanceKm.compareTo(b.distanceKm);
      });
    final kept = <NearbySighting>[];
    for (final s in sorted) {
      final dup = kept.any((k) =>
          (k.at.latitude - s.at.latitude).abs() < 0.002 &&
          (k.at.longitude - s.at.longitude).abs() < 0.002 &&
          k.observedOn?.year == s.observedOn?.year &&
          k.observedOn?.month == s.observedOn?.month &&
          k.observedOn?.day == s.observedOn?.day);
      if (!dup) {
        kept.add(s);
        if (kept.length >= limit) break;
      }
    }
    return kept;
  }

  static Future<Object?> _getJson(Uri uri) async {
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
}
