import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import '../settings.dart';
import '../store/detection_store.dart';
import 'classifier.dart';
import 'model_catalog.dart';
import 'model_manager.dart';

/// On-device Merlin-style species likelihood advisor powered by BirdNET's
/// 7.5 MB global geomodel ([GeoFilter]):
///
/// - Computes today's occurrence probability (`0.0..1.0`) for every species at
///   the user's current area (100% offline, zero API keys).
/// - Computes a 12-month (`Jan`–`Dec`) seasonality curve for any species on its
///   [BirdCard].
class GeoAdvisor extends ChangeNotifier {
  GeoAdvisor(this.settings, this.models, this.store) {
    models.addListener(_onModelsChanged);
    settings.addListener(_onSettingsChanged);
  }

  final Settings settings;
  final ModelManager models;
  final DetectionStore store;

  GeoFilter? _geo;
  Future<GeoFilter?>? _loadingGeo;
  Future<void>? _runningToday;
  Future<void>? _runningMonthly;

  double? _lat;
  double? _lon;
  String? _locationLabel;
  String? _todayKey;
  String? _monthlyKey;
  bool _busy = false;
  bool _monthlyBusy = false;
  String? _error;

  Map<String, double> _todayScores = const {};
  Map<String, List<double>> _monthlyScores = const {};

  double? get lat => _lat;
  double? get lon => _lon;
  (double, double)? get location => (_lat != null && _lon != null) ? (_lat!, _lon!) : null;
  String? get locationLabel => _locationLabel;
  bool get loading => _busy;
  bool get loadingMonthly => _monthlyBusy;
  String? get error => _error;
  bool get installed => models.isInstalled(geomodel);
  bool get downloading => models.isDownloading(geomodel);
  double? get downloadProgress => models.progress[geomodel.id];
  bool get ready => _todayScores.isNotEmpty;
  bool get seasonalReady => _monthlyScores.isNotEmpty;
  bool get hasLocation => _lat != null && _lon != null;
  Map<String, double> get todayScores => _todayScores;

  double? likelihoodToday(String sci) => _todayScores[sci];
  List<double>? monthlyLikelihood(String sci) => _monthlyScores[sci];

  /// Human-readable likelihood tier for a geomodel probability (`0.0..1.0`).
  static String likelihoodLabel(double score) {
    if (score >= 0.35) return 'Very likely';
    if (score >= 0.12) return 'Likely';
    if (score >= 0.03) return 'Uncommon';
    return 'Rare here today';
  }

  /// Formatted likelihood string for BirdCard particulars, e.g. `Very likely (48%)`.
  static String formatLikelihood(double score) {
    final pct = (score * 100).round();
    final p = pct == 0 && score > 0 ? '<1%' : '$pct%';
    return '${likelihoodLabel(score)} ($p)';
  }

  /// Downloads the 7.5 MB BirdNET+ Geomodel on demand.
  Future<void> installModel() => models.install(geomodel);

  void _onModelsChanged() {
    if (installed && _todayScores.isEmpty && _runningToday == null) {
      unawaited(ensureToday());
    }
    notifyListeners();
  }

  void _onSettingsChanged() {
    // Re-evaluate if the user updated manual coordinates in Settings.
    if (settings.latitude != null &&
        settings.longitude != null &&
        (settings.latitude != _lat || settings.longitude != _lon)) {
      _todayKey = null;
      _monthlyKey = null;
      if (installed) unawaited(ensureToday());
    }
  }

  Future<GeoFilter?> _ensureModel() {
    if (_geo != null) return Future.value(_geo);
    return _loadingGeo ??= () async {
      try {
        if (!installed) return null;
        final g = await GeoFilter.load(
          models.fileFor(geomodel.model),
          models.fileFor(geomodel.labels),
        );
        _geo = g;
        return g;
      } catch (e) {
        _error = 'Location model could not load: $e';
        debugPrint('geo_advisor load: $e');
        return null;
      } finally {
        _loadingGeo = null;
      }
    }();
  }

  Future<(double, double, String)?> _resolveLocation({
    (double, double)? stationPlace,
    String? stationName,
  }) async {
    if (settings.latitude != null && settings.longitude != null) {
      return (settings.latitude!, settings.longitude!, 'Saved location');
    }
    if (settings.mode == AppMode.station && stationPlace != null) {
      return (stationPlace.$1, stationPlace.$2, stationName ?? 'Station area');
    }
    try {
      final p = await Geolocator.checkPermission();
      if (p == LocationPermission.whileInUse || p == LocationPermission.always) {
        final last = await Geolocator.getLastKnownPosition();
        if (last != null) return (last.latitude, last.longitude, 'Your area');
        final cur = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(accuracy: LocationAccuracy.low, timeLimit: Duration(seconds: 4)),
        );
        return (cur.latitude, cur.longitude, 'Your area');
      }
    } catch (_) {}
    for (var i = store.sessions.length - 1; i >= 0; i--) {
      final ses = store.sessions[i];
      if (ses.hasPlace) {
        return (ses.lat!, ses.lon!, ses.placeName?.isNotEmpty == true ? ses.placeName! : 'Last walk');
      }
    }
    if (stationPlace != null) {
      return (stationPlace.$1, stationPlace.$2, stationName ?? 'Station area');
    }
    return null;
  }

  static String _cellKey(double lat, double lon) => '${lat.toStringAsFixed(1)},${lon.toStringAsFixed(1)}';

  /// Loads today's occurrence scores for the user's current area (cached per
  /// 0.1° cell and week).
  Future<void> ensureToday({(double, double)? stationPlace, String? stationName}) {
    return _runningToday ??= () async {
      if (!installed) return;
      final loc = await _resolveLocation(stationPlace: stationPlace, stationName: stationName);
      if (loc == null) return;
      final now = DateTime.now();
      final key = '${_cellKey(loc.$1, loc.$2)}|w${GeoFilter.weekOf(now)}';
      if (key == _todayKey && _todayScores.isNotEmpty) return;
      _busy = true;
      _error = null;
      notifyListeners();
      try {
        final geo = await _ensureModel();
        if (geo == null) return;
        final scores = await geo.scores(loc.$1, loc.$2, now);
        _lat = loc.$1;
        _lon = loc.$2;
        _locationLabel = loc.$3;
        _todayKey = key;
        _todayScores = scores;
      } catch (e) {
        _error = 'Could not compute local likelihood: $e';
        debugPrint('geo_advisor today: $e');
      } finally {
        _busy = false;
        _runningToday = null;
        notifyListeners();
      }
    }();
  }

  /// Computes the 12-month (`Jan`–`Dec`) likelihood profile for every species
  /// at the resolved location (cached per 0.1° cell).
  Future<void> ensureMonthly({(double, double)? stationPlace, String? stationName}) {
    return _runningMonthly ??= () async {
      await ensureToday(stationPlace: stationPlace, stationName: stationName);
      final lat = _lat, lon = _lon;
      if (!installed || lat == null || lon == null) return;
      final key = _cellKey(lat, lon);
      if (key == _monthlyKey && _monthlyScores.isNotEmpty) return;
      _monthlyBusy = true;
      notifyListeners();
      try {
        final geo = await _ensureModel();
        if (geo == null) return;
        _monthlyScores = await geo.monthlyScores(lat, lon);
        _monthlyKey = key;
      } catch (e) {
        debugPrint('geo_advisor monthly: $e');
      } finally {
        _monthlyBusy = false;
        _runningMonthly = null;
        notifyListeners();
      }
    }();
  }

  @override
  void dispose() {
    models.removeListener(_onModelsChanged);
    settings.removeListener(_onSettingsChanged);
    unawaited(_geo?.close());
    _geo = null;
    super.dispose();
  }
}
