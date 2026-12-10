import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:plate_share/plate_share.dart';
import 'package:record/record.dart';

import '../settings.dart';
import '../store/detection_store.dart';
import '../store/journal_store.dart';
import '../native/reference_audio.dart';
import 'place_names.dart';
import 'silero_vad.dart';
import 'species_notifier.dart';
import 'weather.dart';
import '../store/media.dart';
import 'classifier.dart';
import 'labels.dart';
import 'model_catalog.dart';
import 'model_manager.dart';
import 'resampler.dart';
import 'ring_buffer.dart';
import 'scribble_trace.dart';

/// What one model made of the latest window.
class ModelReport {
  ModelReport(this.spec);
  final ModelSpec spec;
  int millis = 0;
  int runs = 0;
  int totalMillis = 0;
  List<(String name, double score)> top = const [];
  String? error;

  /// 'Core ML' or 'CPU': what the model is actually running on.
  String backend = 'CPU';

  int get averageMillis => runs == 0 ? 0 : totalMillis ~/ runs;
}

/// A session's plate holds at most this many species; the next new one
/// starts a fresh session.
const maxSessionSpecies = 42;

/// The map's trail: keep a position at most this often while moving...
const trackEvery = Duration(seconds: 30);

/// ...and only once the phone has moved this far (metres), so standing
/// still costs nothing. Rough is fine: the trail shows where the walk went.
const trackMetres = 15;

/// A detection takes the latest fix if it is no older than this.
const fixFreshFor = Duration(minutes: 2);

/// Whether [l] is a non-avian human vocalisation / speech class (matching
/// BirdNET+ / BirdNET-Go sound classes such as `"Human"`, `"Human vocal"`,
/// `"Human non-vocal"`, `"Human whistle"`, `"Speech"`, `"Conversation"`).
@visibleForTesting
bool isHumanVoiceLabel(SpeciesLabel l) {
  if (l.animal) return false;
  final c = '${l.common} ${l.sci}'.toLowerCase();
  return c.contains('human') ||
      c.contains('speech') ||
      c.contains('voice') ||
      c.contains('conversation');
}

/// True when any human speech/voice class in [scores] reaches [threshold]
/// (BirdNET-Go-style audio privacy trigger).
@visibleForTesting
bool hasHumanVoiceInScores(
  List<SpeciesLabel> labels,
  List<double> scores, {
  double threshold = 0.15,
}) {
  final n = math.min(labels.length, scores.length);
  for (var i = 0; i < n; i++) {
    if (scores[i] >= threshold && isHumanVoiceLabel(labels[i])) {
      return true;
    }
  }
  return false;
}

/// Listens to the microphone and runs every active model over it.
class ListenEngine extends ChangeNotifier {
  ListenEngine(this.settings, this.models, this.store, {this.journal, this.notifier});

  final Settings settings;
  final ModelManager models;
  final DetectionStore store;
  final JournalStore? journal;
  final SpeciesNotifier? notifier;

  static const captureRate = 48000;
  static const _keepSeconds = 20;

  AudioRecorder? _recorder;
  StreamSubscription<Uint8List>? _sub;
  Timer? _timer;
  bool _busy = false;

  bool running = false;
  bool starting = false;
  String? error;

  /// Input level, dBFS of the last chunk.
  double levelDb = -90;

  /// The sound's shape for the song scribble along the bottom of the plate.
  final scribble = ScribbleTrace(sampleRate: captureRate);

  /// Windows skipped because the models had not finished the last one.
  int skipped = 0;

  final _raw = RingBuffer(captureRate * _keepSeconds);
  final _to32 = Resampler(captureRate, 32000);
  final _at32 = RingBuffer(32000 * _keepSeconds);

  final List<LoadedModel> _loaded = [];
  final Map<String, ModelReport> reports = {};
  GeoFilter? _geo;
  SileroVad? _vad;
  final Set<Future<void>> _pendingClipSaves = {};
  bool _vadDownloading = false;
  double vadProb = 0.0;
  int vadMillis = 0;
  bool vadSpeech = false;
  int vadBlockedClips = 0;
  String? vadError;
  bool get vadActive => _vad != null;
  Map<String, double>? _geoScores;
  DateTime? _geoFor;

  // (model, species) to the detection still open for repeats.
  final Map<String, Detection> _open = {};

  /// The session being recorded, while listening.
  Session? session;

  // The trail: position updates while listening, the latest fix, and when
  // a point was last kept.
  StreamSubscription<Position>? _trackSub;
  Position? _fix;
  DateTime? _fixAt;
  DateTime? _keptAt;

  /// Location problems, for the Listen tab; listening carries on without.
  String? locationNote;

  // Species to when the plate's model last heard them above the threshold.
  final Map<String, DateTime> _lastHeard = {};
  final Map<String, String> _commonOf = {};
  DateTime? _lastHumanVoiceAt;

  /// Species heard in the last couple of windows by the model the plate
  /// draws: these glow on the plate.
  Set<String> get liveSpecies {
    if (!running) return const {};
    final keep = Duration(milliseconds: (settings.hopSeconds * 2000 + 1500).round());
    final now = DateTime.now();
    return {
      for (final e in _lastHeard.entries)
        if (now.difference(e.value) <= keep) e.key,
    };
  }

  /// The latest of [liveSpecies] to be heard, by its common name: the
  /// name in the song scribble.
  String? get liveName {
    if (!running) return null;
    final keep = Duration(milliseconds: (settings.hopSeconds * 2000 + 1500).round());
    final now = DateTime.now();
    MapEntry<String, DateTime>? best;
    for (final e in _lastHeard.entries) {
      if (now.difference(e.value) > keep) continue;
      if (best == null || e.value.isAfter(best.value)) best = e;
    }
    return best == null ? null : _commonOf[best.key];
  }

  double? get _lat => settings.latitude ?? session?.lat;
  double? get _lon => settings.longitude ?? session?.lon;

  Future<void> start() async {
    if (running || starting) return;
    starting = true;
    error = null;
    notifyListeners();
    try {
      await _loadModels();
      if (_loaded.isEmpty) {
        throw StateError('No active model is downloaded. Pick one under Models.');
      }
      final rec = _recorder ??= AudioRecorder();
      if (!await rec.hasPermission()) {
        throw StateError('Microphone access was refused. Allow it in Settings.');
      }
      _raw.clear();
      _at32.clear();
      scribble.reset();
      final headset = settings.micSource == 'headset';
      final stream =
          await rec.startStream(_recordConfig(headset, headset ? null : await _phoneMic(rec)));
      _sub = stream.listen(_onAudio, onError: (Object e) {
        error = 'Microphone: $e';
        notifyListeners();
      });
      _timer = Timer.periodic(
          Duration(milliseconds: (settings.hopSeconds * 1000).round()), (_) => _tick());
      running = true;
      _lastHeard.clear();
      _lastHumanVoiceAt = null;
      vadProb = 0.0;
      vadMillis = 0;
      vadSpeech = false;
      vadBlockedClips = 0;
      vadError = null;
      final ses = session = await store.startSession(
        settings: settings.listeningSnapshot,
        models: [for (final m in _loaded) _modelInfo(m)],
      );
      if (settings.notifyNewSpecies || settings.notifyAllSpecies) {
        unawaited(notifier?.ensurePermission());
      }
      unawaited(_locate(ses));
    } catch (e) {
      error = e.toString().replaceFirst('Bad state: ', '');
      await _unload();
    } finally {
      starting = false;
      notifyListeners();
    }
  }

  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    await _sub?.cancel();
    _sub = null;
    try {
      await _recorder?.stop();
    } catch (_) {}
    running = false;
    scribble.reset();
    await _stopTrack();
    // Wait for a window still in flight before closing its sessions.
    while (_busy) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    final ses = session;
    session = null;
    _lastHeard.clear();
    _lastHumanVoiceAt = null;
    if (ses != null) await store.endSession(ses, reason: 'manual');
    await _unload();
    notifyListeners();
  }

  Future<void> _loadModels() async {
    await _unload();
    Map<String, String> names = const {};
    final sharedFile = models.fileFor(sharedNames);
    if (await sharedFile.exists()) {
      names = namesOf(parseLabels(await sharedFile.readAsString()));
    }
    for (final id in settings.activeModels) {
      final spec = effectiveById(id, settings.modelOverrides);
      if (spec == null || !models.isInstalled(spec)) continue;
      final report = reports[id] = ModelReport(spec);
      Future<LoadedModel> load(bool coreMl) => LoadedModel.load(
            spec: spec,
            modelFile: models.fileFor(spec.model),
            labelsFile: models.fileFor(spec.labels),
            names: spec.namesFromSharedLabels ? names : const {},
            coreMl: coreMl,
          );
      try {
        if (settings.useCoreMl) {
          try {
            _loaded.add(await load(true));
            report.backend = 'Core ML';
          } catch (e) {
            debugPrint('${spec.id}: Core ML refused it, using the CPU ($e)');
            _loaded.add(await load(false));
            report.backend = 'CPU (Core ML could not load this model)';
          }
        } else {
          _loaded.add(await load(false));
        }
      } catch (e) {
        report.error = 'Could not load: $e';
      }
    }
    if (settings.useGeomodel && models.isInstalled(geomodel)) {
      try {
        _geo = await GeoFilter.load(
            models.fileFor(geomodel.model), models.fileFor(geomodel.labels));
      } catch (e) {
        error = 'Location filter did not load: $e';
      }
    }
    if (settings.humanVoicePrivacy) {
      await _ensureVadLoaded();
    }
  }

  Future<void> _ensureVadLoaded() async {
    final vadFile = models.fileFor(sileroVadModel);
    if (await vadFile.exists()) {
      try {
        _vad ??= await SileroVad.load(vadFile);
      } catch (e) {
        debugPrint('Silero VAD load failed: $e');
      }
      return;
    }
    if (_vadDownloading) return;
    _vadDownloading = true;
    unawaited(
      models.downloadFile(sileroVadModel).then((_) async {
        if (!running && !starting) return;
        await syncVadState();
      }).catchError((Object e) {
        debugPrint('Silero VAD download failed: $e');
      }).whenComplete(() => _vadDownloading = false),
    );
  }

  Future<void> _closeVadSafely() async {
    final vadToClose = _vad;
    _vad = null;
    if (_pendingClipSaves.isNotEmpty) {
      await Future.wait(List<Future<void>>.of(_pendingClipSaves));
    }
    try {
      await vadToClose?.close();
    } catch (_) {}
  }

  /// Loads or unloads Silero VAD live when the Human voice privacy toggle
  /// changes or after the VAD model finishes downloading.
  Future<void> syncVadState() async {
    if (!settings.humanVoicePrivacy) {
      await _closeVadSafely();
      vadProb = 0.0;
      vadMillis = 0;
      vadSpeech = false;
      vadError = null;
      notifyListeners();
      return;
    }
    if (!running && !starting) return;
    if (_vad != null) return;
    final vadFile = models.fileFor(sileroVadModel);
    if (await vadFile.exists()) {
      try {
        _vad ??= await SileroVad.load(vadFile);
        vadError = null;
      } catch (e) {
        vadError = e.toString();
        debugPrint('Silero VAD load failed: $e');
      }
      notifyListeners();
    }
  }

  Future<void> _unload() async {
    for (final m in _loaded) {
      try {
        await m.close();
      } catch (_) {}
    }
    _loaded.clear();
    try {
      await _geo?.close();
    } catch (_) {}
    _geo = null;
    await _closeVadSafely();
    vadProb = 0.0;
    vadMillis = 0;
    vadSpeech = false;
    vadError = null;
    _geoScores = null;
    _open.clear();
  }

  void _onAudio(Uint8List bytes) {
    final samples = pcm16ToFloat(bytes);
    if (samples.isEmpty) return;
    _raw.add(samples);
    scribble.add(samples);
    _at32.add(_to32.process(samples));
    var sum = 0.0;
    for (final s in samples) {
      sum += s * s;
    }
    final rms = math.sqrt(sum / samples.length);
    levelDb = rms <= 0 ? -90.0 : (20 * math.log(rms) / math.ln10).clamp(-90.0, 0.0).toDouble();
  }

  Future<void> _tick() async {
    if (_busy) {
      skipped++;
      return;
    }
    _busy = true;
    try {
      final now = DateTime.now();
      await _refreshGeo(now);
      for (final m in List<LoadedModel>.of(_loaded)) {
        if (!running) break;
        final ring = m.spec.sampleRate == captureRate ? _raw : _at32;
        final window = ring.latest(m.windowSamples);
        if (window == null) continue; // not enough audio yet
        final report = reports[m.spec.id]!;
        try {
          final p = await m.predict(window);
          report.millis = p.millis;
          report.runs++;
          report.totalMillis += p.millis;
          report.error = null;
          if (settings.humanVoicePrivacy && hasHumanVoiceInScores(m.labels, p.scores)) {
            _lastHumanVoiceAt = now;
          }
          final top = p.top(5, keep: (i) => _keep(m, i));
          report.top = [for (final s in top) (m.labels[s.index].common, s.value)];
          final ranked = [
            for (final s in top) (sci: m.labels[s.index].sci, confidence: s.value.toDouble())
          ];
          for (final s in top) {
            if (s.value < settings.threshold) break;
            await _detected(m, m.labels[s.index], s.value, now, ranked);
          }
        } catch (e) {
          report.error = e.toString();
        }
      }
      if (running && settings.humanVoicePrivacy && _vad != null) {
        final vadWindow = _raw.latest(captureRate);
        if (vadWindow != null) {
          try {
            final res = await _vad!.evaluate(vadWindow, sampleRate: captureRate, earlyExit: false);
            vadProb = res.maxProb;
            vadMillis = res.millis;
            vadSpeech = res.hasSpeech;
            vadError = null;
            if (res.hasSpeech) _lastHumanVoiceAt = now;
          } catch (e) {
            vadError = e.toString();
          }
        }
      }
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  bool _keep(LoadedModel m, int i) {
    final l = m.labels[i];
    if (!l.animal) return false;
    if (settings.isIgnoredSpecies(l.common, l.sci)) return false;
    final geo = _geoScores;
    if (geo != null) {
      final g = geo[l.sci];
      // Species the geomodel doesn't know are kept rather than guessed away.
      if (g != null && g < settings.geoThreshold) return false;
    }
    return true;
  }

  Future<void> _refreshGeo(DateTime now) async {
    final geo = _geo;
    final lat = _lat, lon = _lon;
    if (geo == null || lat == null || lon == null) return;
    final last = _geoFor;
    if (_geoScores != null && last != null && last.day == now.day) return;
    try {
      _geoScores = await geo.scores(lat, lon, now);
      _geoFor = now;
    } catch (e) {
      error = 'Location filter: $e';
    }
  }

  Future<void> _detected(LoadedModel m, SpeciesLabel l, double score, DateTime now,
      List<RankedScore> ranked) async {
    final plate = settings.plateModel;
    final onPlate = plate == 'all' || plate == m.spec.id;
    if (onPlate && _sessionFull(l.sci)) await _nextSession(now);
    final key = '${m.spec.id}|${l.sci}';
    if (onPlate) {
      _lastHeard[l.sci] = now;
      _commonOf[l.sci] = l.common;
    }
    final open = _open[key];
    if (open != null &&
        now.difference(open.endAt ?? open.at).inMilliseconds < settings.repeatSeconds * 1000) {
      var updated = false;
      if (now.isAfter(open.endAt ?? open.at)) {
        open.endAt = now;
        updated = true;
      }
      if (score > open.confidence) {
        open.confidence = score;
        open.scores = ranked;
        updated = true;
      }
      if (updated) await store.save(open);
      return;
    }
    final fix = _freshFix(now);
    if (fix != null) _keepFix(fix, now, always: true); // the trail passes each bird
    final ses = session;
    final detAt = (ses != null && now.isBefore(ses.start)) ? ses.start : now;
    final d = await store.add(
        model: m.spec.id,
        sci: l.sci,
        common: l.common,
        confidence: score,
        at: detAt,
        session: ses,
        windowSeconds: m.spec.windowSeconds.toDouble(),
        scores: ranked,
        lat: fix?.latitude,
        lon: fix?.longitude);
    _open[key] = d;
    if (onPlate && l.animal && !settings.isIgnoredSpecies(l.common, l.sci)) {
      final discovered = journal?.recordLiveDetection(
        d,
        settings: settings,
        placeName: ses?.placeName,
      );
      if (settings.notifyAllSpecies) {
        unawaited(notifier?.notifyAnySpecies(sci: d.sci, common: d.common));
      } else if (discovered != null) {
        unawaited(notifier?.notifyNewSpecies(sci: discovered.sci, common: discovered.common));
      }
      unawaited(ReferenceAudio.forDir(store.root).prefetchForSpecies(d.sci));
    }
    final skipAudioPrivacy = settings.humanVoicePrivacy &&
        _lastHumanVoiceAt != null &&
        now.difference(_lastHumanVoiceAt!) <= const Duration(seconds: 6);
    if (!skipAudioPrivacy) {
      late final Future<void> job;
      job = _saveClip(d, m).whenComplete(() => _pendingClipSaves.remove(job));
      _pendingClipSaves.add(job);
      unawaited(job);
    } else {
      vadBlockedClips++;
    }
  }

  /// A new species for this session, which already holds [maxSessionSpecies]
  /// on its plate?
  bool _sessionFull(String sci) {
    final ses = session;
    if (ses == null) return false;
    final heard = {
      for (final d in store.forPlate(settings.plateModel, session: ses))
        if (!settings.isIgnoredSpecies(d.common, d.sci)) d.sci
    };
    return !heard.contains(sci) && heard.length >= maxSessionSpecies;
  }

  /// Close the full session and carry on listening in a new one, at the same
  /// place, starting with the bird that didn't fit.
  Future<void> _nextSession(DateTime now) async {
    final old = session!;
    final hasAtNow = store.inSession(old).any((d) => !d.at.isBefore(now));
    final oldEnd = hasAtNow ? now : now.subtract(const Duration(milliseconds: 1));
    final nextStart = hasAtNow ? now.add(const Duration(milliseconds: 1)) : now;
    await store.endSession(old, at: oldEnd, reason: 'speciesLimit');
    session = await store.startSession(
        at: nextStart,
        lat: old.lat,
        lon: old.lon,
        settings: old.settings,
        models: old.models);
    session!
      ..weather = old.weather
      ..placeName = old.placeName
      ..locationSource = old.locationSource;
    // The walk goes on: start the new session's trail where the last left off.
    final fix = _fix;
    if (fix != null) _keepFix(fix, nextStart, always: true);
    _open.clear();
    _lastHeard.clear();
    notifyListeners();
  }

  /// 2 seconds of pre-record plus the detection window, saved as AAC 128 kbps
  /// (.m4a, default on Apple platforms) or WAV, alongside its spectrogram.
  Future<void> _saveClip(Detection d, LoadedModel m) async {
    try {
      final seconds = m.spec.windowSeconds + 2;
      final clip = _raw.latest((captureRate * seconds).round()) ??
          _raw.latest(_raw.available);
      if (clip == null) return;
      if (settings.humanVoicePrivacy) {
        final vad = _vad;
        if (vad == null) {
          vadBlockedClips++;
          notifyListeners();
          return;
        }
        final hasSpeech = await vad.containsSpeech(clip, sampleRate: captureRate);
        if (hasSpeech) {
          vadBlockedClips++;
          notifyListeners();
          return;
        }
      }
      final processed = normalizeClipAudio(clip, captureRate);
      final wav = encodeWav(processed, captureRate);
      final wavFile = store.clipFileOf(d); // audio/<id>.wav while clipExt == 'wav'
      await wavFile.writeAsBytes(wav, flush: true);
      if (settings.clipFormat == 'aac' && PlateShare.supported) {
        final m4aPath = wavFile.path.replaceFirst(RegExp(r'\.wav$'), '.m4a');
        final ok = await PlateShare.encodeAac(wavFile.path, m4aPath, bitrate: 128000);
        final m4aFile = File(m4aPath);
        if (ok && await m4aFile.exists() && await m4aFile.length() > 0) {
          d.clipExt = 'm4a';
          try {
            await wavFile.delete();
          } catch (e) {
            debugPrint('clip ${d.id} cleanup wav: $e');
          }
        }
      }
      final bmp = await compute(_spectrogram, processed);
      await store.spectrogramFileOf(d).writeAsBytes(bmp, flush: true);
      d.hasClip = true;
      await store.save(d);
    } catch (e) {
      debugPrint('clip ${d.id}: $e');
    }
  }

  /// Where this session is, for the plate and the location filter. Asks for
  /// permission the first time; listening goes on without it.
  Future<void> _locate(Session ses) async {
    try {
      final pos = await _gps();
      if (pos != null) {
        // Location is allowed: the map's trail starts here.
        _startTrack();
        _onFix(pos);
        ses.lat = pos.latitude;
        ses.lon = pos.longitude;
        ses.locationSource = 'gps';
        locationNote = null;
      } else if (settings.latitude != null && settings.longitude != null) {
        // No GPS: the place typed in Settings stands in, and says so.
        ses.lat = settings.latitude;
        ses.lon = settings.longitude;
        ses.locationSource = 'settings';
      } else {
        return;
      }
      _geoScores = null; // the location filter now knows where we are
      await store.saveSession(ses);
      // the nearest town or village, for the calendar
      nearestPlace(ses.lat!, ses.lon!).then((name) {
        if (name != null) {
          ses.placeName = name;
          store.saveSession(ses);
        }
      });
      if (settings.recordWeather) {
        final w = await fetchWeather(ses.lat!, ses.lon!, at: ses.start);
        if (w != null) {
          ses.weather = w;
          await store.saveSession(ses);
        }
      }
    } catch (e) {
      locationNote = 'Could not get a location: $e';
    } finally {
      notifyListeners();
    }
  }

  /// The phone's position, or null (with [locationNote] saying why).
  Future<Position?> _gps() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        locationNote = 'Location Services are off, so this session has no GPS place.';
        return null;
      }
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
      if (perm != LocationPermission.whileInUse && perm != LocationPermission.always) {
        locationNote = 'Location not allowed, so this session has no GPS place.';
        return null;
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.medium,
          timeLimit: Duration(seconds: 20),
        ),
      );
      return pos;
    } catch (e) {
      locationNote = 'Could not get a GPS place: $e';
      return null;
    }
  }

  // ---- the microphone ------------------------------------------------------

  /// How the microphone is opened. Either way other apps' audio (music, a
  /// podcast) keeps playing: on iPhone the session mixes with others, and on
  /// Android a recorder takes no audio focus.
  ///
  /// [headset] false, the phone's own microphone: on iPhone the category
  /// leaves out allowBluetooth (the hands-free profile), so Bluetooth
  /// headphones stay on A2DP for the music and can't become the input; on
  /// Android no Bluetooth SCO link is opened.
  ///
  /// [headset] true, the headphones' or headset's: Bluetooth microphones go
  /// over the hands-free profile, 16 kHz (24 kHz on recent AirPods) instead
  /// of the phone's 48 kHz, so higher songs are lost and music drops to call
  /// quality while listening.
  ///
  /// A wired headset's microphone (or a USB one) would otherwise take over by
  /// itself on both platforms, so with the phone's own chosen [device] names
  /// the built-in microphone ([_phoneMic]).
  ///
  /// If the microphone in use goes away (headphones taken out), recording
  /// carries on with the phone's own rather than pausing.
  static RecordConfig _recordConfig(bool headset, InputDevice? device) => RecordConfig(
        device: device,
        encoder: AudioEncoder.pcm16bits,
        sampleRate: captureRate,
        numChannels: 1,
        autoGain: false,
        echoCancel: false,
        noiseSuppress: false,
        audioRouteChange: AudioRouteChangeMode.follow,
        iosConfig: IosRecordConfig(categoryOptions: [
          IosAudioCategoryOption.mixWithOthers,
          IosAudioCategoryOption.defaultToSpeaker,
          IosAudioCategoryOption.allowBluetoothA2DP,
          if (headset) IosAudioCategoryOption.allowBluetooth,
        ]),
        androidConfig: AndroidRecordConfig(manageBluetooth: headset),
      );

  /// The phone's built-in microphone, or null to leave the choice to the
  /// system (it still won't be a Bluetooth one: see [_recordConfig]).
  ///
  /// On iPhone the plugin can only list inputs once the session can record,
  /// and if it isn't yet it sets a category of its own without mixing, which
  /// would pause the music; so the mixing category goes on first.
  static Future<InputDevice?> _phoneMic(AudioRecorder rec) async {
    try {
      switch (defaultTargetPlatform) {
        case TargetPlatform.iOS:
          await rec.ios?.setAudioSessionCategory(options: const [
            IosAudioCategoryOptions.mixWithOthers,
            IosAudioCategoryOptions.defaultToSpeaker,
            IosAudioCategoryOptions.allowBluetoothA2DP,
          ]);
        case TargetPlatform.android:
          break;
        default:
          return null;
      }
      for (final d in await rec.listInputDevices()) {
        if (d.type == InputDeviceType.builtIn) return d;
      }
    } catch (e) {
      debugPrint('microphone: $e');
    }
    return null;
  }

  // ---- the trail, for the map --------------------------------------------

  /// Position updates while listening: only after moving [trackMetres],
  /// kept at most every [trackEvery] (see [_onFix]). On iPhone they carry on
  /// with the screen locked, like the listening (UIBackgroundModes location;
  /// tool/patch_platforms.py).
  void _startTrack() {
    if (_trackSub != null || !running) return;
    final LocationSettings how;
    switch (defaultTargetPlatform) {
      case TargetPlatform.iOS:
        how = AppleSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: trackMetres,
          activityType: ActivityType.fitness,
          // Paused updates don't come back by themselves in the background,
          // which would cut the trail short; distanceFilter keeps it light.
          pauseLocationUpdatesAutomatically: false,
          allowBackgroundLocationUpdates: true,
          showBackgroundLocationIndicator: false,
        );
      case TargetPlatform.macOS:
        how = AppleSettings(accuracy: LocationAccuracy.high, distanceFilter: trackMetres);
      case TargetPlatform.android:
        how = AndroidSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: trackMetres,
          intervalDuration: trackEvery,
        );
      default:
        how = const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: trackMetres);
    }
    _trackSub = Geolocator.getPositionStream(locationSettings: how).listen(
      _onFix,
      onError: (Object e) => debugPrint('track: $e'),
    );
  }

  Future<void> _stopTrack() async {
    await _trackSub?.cancel();
    _trackSub = null;
    _fix = null;
    _fixAt = null;
    _keptAt = null;
  }

  void _onFix(Position p) {
    final now = DateTime.now();
    _fix = p;
    _fixAt = now;
    _keepFix(p, now);
  }

  /// Add [p] to the session's trail, unless one was kept under
  /// [trackEvery] ago ([always]: at a detection, or a new session).
  void _keepFix(Position p, DateTime at, {bool always = false}) {
    final ses = session;
    if (ses == null) return;
    final kept = _keptAt;
    if (!always && kept != null && at.difference(kept) < trackEvery) return;
    final last = ses.track.isEmpty ? null : ses.track.last;
    // The same fix again (a detection while standing still): nothing new.
    if (last != null && last.lat == p.latitude && last.lon == p.longitude) return;
    _keptAt = at;
    store.addTrackPoint(
        ses, TrackPoint(at: at, lat: p.latitude, lon: p.longitude, accuracy: p.accuracy));
  }

  /// The latest fix, if recent enough to say where a bird was heard.
  Position? _freshFix(DateTime now) {
    final f = _fix, at = _fixAt;
    if (f == null || at == null || now.difference(at) > fixFreshFor) return null;
    return f;
  }

  /// Disk used by recordings.
  Future<int> clipBytes() => store.clipBytes();

  /// What a session records about each model listening.
  static Map<String, dynamic> _modelInfo(LoadedModel m) => {
        'id': m.spec.id,
        'name': m.spec.name,
        'licence': m.spec.licence,
        'sampleRate': m.spec.sampleRate,
        'windowSeconds': m.spec.windowSeconds,
      };
}

Uint8List _spectrogram(Float32List clip) =>
    spectrogramBmp(clip, ListenEngine.captureRate);
