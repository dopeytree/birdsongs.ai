import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;

/// The weather where a session began: MET Norway's Locationforecast 2.0 when
/// listening live (within ~2 hours of now), and Open-Meteo's historical hourly
/// archive / forecast API for past walks or missed sessions.
///
/// Both sources are free, require no key, and are usable under CC BY 4.0.
/// Position is rounded to 0.1 degrees (~10 km) before leaving the device.
///
/// Returns null on any failure: weather never holds up a session.
Future<Map<String, dynamic>?> fetchWeather(double lat, double lon, {DateTime? at}) async {
  final now = DateTime.now().toUtc();
  final when = (at ?? now).toUtc();
  final rLat = (lat * 10).round() / 10, rLon = (lon * 10).round() / 10;

  if (now.difference(when).abs() <= const Duration(hours: 2)) {
    final live = await _fetchMetNorway(rLat, rLon, when);
    if (live != null) return live;
  }
  return _fetchOpenMeteoHistorical(rLat, rLon, when, now);
}

Future<Map<String, dynamic>?> _fetchMetNorway(double rLat, double rLon, DateTime when) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final uri = Uri.https('api.met.no', '/weatherapi/locationforecast/2.0/compact',
        {'lat': '$rLat', 'lon': '$rLon'});
    final req = await client.getUrl(uri).timeout(const Duration(seconds: 10));
    // MET requires an app name and a way to reach its maker.
    req.headers.set(HttpHeaders.userAgentHeader,
        'Birdsong/0.1 github.com/dopeytree/birdsong');
    final res = await req.close().timeout(const Duration(seconds: 10));
    if (res.statusCode != 200) return null;
    final body = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 10));
    final series = ((jsonDecode(body) as Map)['properties'] as Map)['timeseries'] as List;
    if (series.isEmpty) return null;

    // The step closest to when the session began.
    Map best = series.first as Map;
    var bestGap = const Duration(days: 999);
    for (final s in series) {
      final t = DateTime.parse((s as Map)['time'] as String);
      final gap = t.difference(when).abs();
      if (gap < bestGap) {
        best = s;
        bestGap = gap;
      }
    }
    if (bestGap > const Duration(hours: 3)) return null;
    final data = best['data'] as Map;
    final now = (data['instant'] as Map)['details'] as Map;
    final next = data['next_1_hours'] as Map?;
    double? num_(Object? v) => (v as num?)?.toDouble();
    return {
      'source': 'MET Norway Locationforecast 2.0 (CC BY 4.0)',
      // The forecast for the hour the session began, not a station reading.
      'kind': 'forecast',
      'fetchedAt': DateTime.now().toUtc().toIso8601String(),
      'observedAt': DateTime.parse(best['time'] as String).toUtc().toIso8601String(),
      'latitude': rLat,
      'longitude': rLon,
      if (now['air_temperature'] != null) 'temperatureC': num_(now['air_temperature']),
      if (next?['details']?['precipitation_amount'] != null)
        'precipitationMm': num_(next!['details']['precipitation_amount']),
      if (now['wind_speed'] != null) 'windSpeedMs': num_(now['wind_speed']),
      if (now['wind_from_direction'] != null)
        'windDirectionDeg': num_(now['wind_from_direction']),
      if (now['cloud_area_fraction'] != null)
        'cloudCoverPercent': num_(now['cloud_area_fraction'])!.round(),
      if (now['relative_humidity'] != null) 'humidityPercent': num_(now['relative_humidity']),
      if (now['air_pressure_at_sea_level'] != null)
        'pressureHpa': num_(now['air_pressure_at_sea_level']),
      if (next?['summary']?['symbol_code'] != null) 'symbol': next!['summary']['symbol_code'],
    };
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}

const _openMeteoHourlyVars =
    'temperature_2m,precipitation,wind_speed_10m,wind_direction_10m,'
    'cloud_cover,relative_humidity_2m,pressure_msl,weather_code,is_day';

String _ymdUtc(DateTime d) {
  final u = d.toUtc();
  final mm = u.month.toString().padLeft(2, '0');
  final dd = u.day.toString().padLeft(2, '0');
  return '${u.year}-$mm-$dd';
}

Future<Map<String, dynamic>?> _fetchOpenMeteoHistorical(
    double rLat, double rLon, DateTime when, DateTime now) async {
  final age = now.difference(when);
  if (age.isNegative && age.abs() > const Duration(hours: 2)) return null;
  final useRecent = age <= const Duration(days: 7);
  final uri = useRecent
      ? Uri.https('api.open-meteo.com', '/v1/forecast', {
          'latitude': '$rLat',
          'longitude': '$rLon',
          'past_days': '7',
          'forecast_days': '1',
          'hourly': _openMeteoHourlyVars,
          'wind_speed_unit': 'ms',
          'timezone': 'UTC',
        })
      : Uri.https('archive-api.open-meteo.com', '/v1/archive', {
          'latitude': '$rLat',
          'longitude': '$rLon',
          'start_date': _ymdUtc(when),
          'end_date': _ymdUtc(when),
          'hourly': _openMeteoHourlyVars,
          'wind_speed_unit': 'ms',
          'timezone': 'UTC',
        });

  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final req = await client.getUrl(uri).timeout(const Duration(seconds: 10));
    req.headers.set(HttpHeaders.userAgentHeader, 'Birdsong/0.1 github.com/dopeytree/birdsong');
    final res = await req.close().timeout(const Duration(seconds: 10));
    if (res.statusCode != 200) return null;
    final body = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 10));
    final decoded = jsonDecode(body);
    if (decoded is! Map) return null;
    return parseOpenMeteoHourly(
      decoded.cast<String, dynamic>(),
      when: when,
      rLat: rLat,
      rLon: rLon,
    );
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}

/// Maps a WMO weather interpretation code (`weather_code`) and [isDay] flag to
/// a MET Norway symbol string so `weatherWords()` and `weatherIcon()` handle both uniformly.
@visibleForTesting
String wmoWeatherSymbol(int code, {bool isDay = true}) {
  final tod = isDay ? 'day' : 'night';
  return switch (code) {
    0 => 'clearsky_$tod',
    1 => 'fair_$tod',
    2 => 'partlycloudy_$tod',
    3 => 'cloudy',
    45 || 48 => 'fog',
    51 || 53 || 56 || 61 || 66 => 'lightrain',
    55 || 57 || 63 => 'rain',
    65 || 67 => 'heavyrain',
    71 || 73 || 75 || 77 || 85 || 86 => 'snow',
    80 => 'lightrainshowers_$tod',
    81 || 82 => 'rainshowers_$tod',
    95 || 96 || 99 => 'heavyrainshowersandthunder_$tod',
    _ => 'cloudy',
  };
}

/// Extracts the nearest hourly weather snapshot to [when] from an Open-Meteo response.
@visibleForTesting
Map<String, dynamic>? parseOpenMeteoHourly(
  Map<String, dynamic> decoded, {
  required DateTime when,
  required double rLat,
  required double rLon,
}) {
  final hourly = decoded['hourly'];
  if (hourly is! Map) return null;
  final times = hourly['time'];
  if (times is! List || times.isEmpty) return null;

  var bestIdx = -1;
  var bestGap = const Duration(days: 999);
  DateTime? bestAt;
  for (var i = 0; i < times.length; i++) {
    final raw = times[i];
    if (raw is! String) continue;
    final parsed = DateTime.tryParse(raw.endsWith('Z') ? raw : '${raw}Z');
    if (parsed == null) continue;
    final gap = parsed.difference(when).abs();
    if (gap < bestGap) {
      bestGap = gap;
      bestIdx = i;
      bestAt = parsed.toUtc();
    }
  }
  if (bestIdx < 0 || bestAt == null || bestGap > const Duration(hours: 3)) return null;

  num? at(String key) {
    final list = hourly[key];
    if (list is! List || bestIdx >= list.length) return null;
    final v = list[bestIdx];
    return v is num && v.isFinite ? v : null;
  }

  final temp = at('temperature_2m')?.toDouble();
  final code = at('weather_code')?.round();
  final isDayNum = at('is_day')?.round();
  final isDay = isDayNum == null ? (bestAt.hour >= 6 && bestAt.hour < 20) : isDayNum == 1;
  if (temp == null && code == null) return null;

  return {
    'source': 'Open-Meteo (CC BY 4.0)',
    'kind': 'historical',
    'fetchedAt': DateTime.now().toUtc().toIso8601String(),
    'observedAt': bestAt.toIso8601String(),
    'latitude': rLat,
    'longitude': rLon,
    if (temp != null) 'temperatureC': temp,
    if (at('precipitation') != null) 'precipitationMm': at('precipitation')!.toDouble(),
    if (at('wind_speed_10m') != null) 'windSpeedMs': at('wind_speed_10m')!.toDouble(),
    if (at('wind_direction_10m') != null) 'windDirectionDeg': at('wind_direction_10m')!.toDouble(),
    if (at('cloud_cover') != null) 'cloudCoverPercent': at('cloud_cover')!.round(),
    if (at('relative_humidity_2m') != null) 'humidityPercent': at('relative_humidity_2m')!.toDouble(),
    if (at('pressure_msl') != null) 'pressureHpa': at('pressure_msl')!.toDouble(),
    if (code != null) 'symbol': wmoWeatherSymbol(code, isDay: isDay),
  };
}
