import 'dart:async';
import 'dart:collection' show LinkedHashMap, Queue;
import 'dart:io' show Directory, File, HttpClient, Platform;
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart' show PointerDeviceKind, PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart' show DeviceOrientation, LogicalKeyboardKey, SystemChrome;
import 'package:material_symbols_icons/symbols.dart';
import 'package:plate_share/plate_share.dart';

import '../app_state.dart';
import '../engine/scribble_trace.dart';
import '../main.dart' show caps, ink, madder, paper, rule, sepia, serif;
import '../settings.dart' show AppMode;
import '../store/detection_store.dart';
import '../ui/format.dart' show clock, dayMonth;
import '../ui/paper_surface.dart';
import '../ui/plate_buttons.dart' show ModernMenuItem, PlateNote, RecordButton, SourcePill, showModernMenu;
import 'collage_view.dart' show PlateImage;
import 'plate_library.dart' show PlateArt;
import 'song_scribble.dart';
import 'station_feed.dart' show StationCall, StationFeed, dayWords, ymd;

/// Full-screen sonograph modes:
/// - [live]: 60 s scrollable live HD sonograph with a `Now` button to jump back to live.
/// - [replay]: continuous horizontal visual history of saved detection clips (empty gaps collapsed).
enum SonographViewMode { live, replay }

class _SonographMarker {
  const _SonographMarker({
    required this.slice,
    required this.sci,
    required this.common,
  });

  final int slice;
  final String sci;
  final String common;
}

class _DecodedClip {
  const _DecodedClip({
    required this.image,
    required this.cols,
    required this.duration,
  });

  final ui.Image image;
  final int cols;
  final Duration duration;
}

/// Unified replay item representing either a local saved [Detection] or a
/// remote [StationCall] from a BirdNET-Go / BirdWeather station.
class _ReplayClip {
  const _ReplayClip({
    required this.key,
    required this.sci,
    required this.common,
    required this.at,
    required this.confidence,
    this.localDetection,
    this.remoteCall,
  });

  final String key;
  final String sci;
  final String common;
  final DateTime at;
  final double confidence;
  final Detection? localDetection;
  final StationCall? remoteCall;

  /// Optional sub-clip window in seconds (BirdWeather soundscapes, ±1s padding).
  (double, double)? get clipWindow {
    final c = remoteCall?.clip;
    if (c == null) return null;
    final start = math.max(0.0, c.$1 - 1.0);
    final end = math.max(start + 1.0, c.$2 + 1.0);
    return (start, end);
  }
}

/// Selects chronological remote [StationCall]s with audio for the sonograph.
///
/// When [maxPerSpecies] is set (default `2`), picks up to that many calls per
/// species — favouring the highest-confidence calls spaced at least 5 minutes
/// apart when available — so a busy remote station day showcases all species
/// cleanly before the user optionally turns the filter off.
List<StationCall> selectRemoteSonographCalls(
  List<StationCall> calls, {
  int? maxPerSpecies = 2,
  bool Function(String common, String sci)? isIgnored,
}) {
  final eligible = <StationCall>[
    for (final c in calls)
      if (c.audioUrl != null &&
          c.audioUrl!.isNotEmpty &&
          c.verified != 'false_positive' &&
          !(isIgnored?.call(c.common, c.sci) ?? false))
        c,
  ];
  if (maxPerSpecies == null || maxPerSpecies <= 0) {
    eligible.sort((a, b) => a.at.compareTo(b.at));
    return eligible;
  }

  final bySpecies = <String, List<StationCall>>{};
  for (final c in eligible) {
    (bySpecies[c.sci] ??= []).add(c);
  }

  final picked = <StationCall>[];
  for (final list in bySpecies.values) {
    if (list.length <= maxPerSpecies) {
      picked.addAll(list);
      continue;
    }
    // Sort by confidence descending (tie-break by earlier timestamp).
    final ranked = List<StationCall>.of(list)
      ..sort((a, b) {
        final cmp = b.confidence.compareTo(a.confidence);
        return cmp != 0 ? cmp : a.at.compareTo(b.at);
      });
    final chosen = <StationCall>[ranked.first];
    // Prefer calls spaced at least 5 minutes from already-chosen calls.
    for (final c in ranked.skip(1)) {
      if (chosen.length >= maxPerSpecies) break;
      final farEnough = chosen.every((prev) => c.at.difference(prev.at).abs() >= const Duration(minutes: 5));
      if (farEnough) chosen.add(c);
    }
    // Fill any remaining slots with the next highest-confidence calls.
    if (chosen.length < maxPerSpecies) {
      for (final c in ranked.skip(1)) {
        if (chosen.length >= maxPerSpecies) break;
        if (!chosen.contains(c)) chosen.add(c);
      }
    }
    picked.addAll(chosen);
  }

  picked.sort((a, b) => a.at.compareTo(b.at));
  return picked;
}

/// Full-screen sonograph view opened by tapping the bottom sonograph.
/// Rotates into landscape on mobile devices, supports scrolling back up to 60 s
/// in Live mode (with a `Now` button), and provides a Replay mode showing the
/// session's (or remote station's) recorded detections as a continuous
/// scrollable visual history (mouse, trackpad, keyboard, and touch) with empty
/// gaps collapsed.
class FullScreenSonograph extends StatefulWidget {
  const FullScreenSonograph({
    super.key,
    required this.app,
    this.feed,
    this.onOpenSpecies,
    this.onOpenCalendar,
    this.artOf,
    this.initialMode = SonographViewMode.live,
  });

  final AppState app;

  /// Optional remote station feed. When non-null, opens in Replay mode over
  /// the station's day calls (defaulting to 2 calls/species) with no remote
  /// Live mode, while keeping the Record / Live controls so the user can
  /// immediately switch to recording a local session.
  final StationFeed? feed;

  /// Optional callback when the user taps a detected bird's ticket.
  final void Function(String sci)? onOpenSpecies;

  /// Optional callback to open the session/station calendar picker while staying in sonograph view.
  final VoidCallback? onOpenCalendar;

  /// Optional lookup for a species' cut-out plate art to display bird
  /// thumbnails alongside labels in Live and Replay modes.
  final PlateArt? Function(String sci)? artOf;

  final SonographViewMode initialMode;

  @override
  State<FullScreenSonograph> createState() => _FullScreenSonographState();
}

class _FullScreenSonographState extends State<FullScreenSonograph> with SingleTickerProviderStateMixin {
  static const int _maxCachedClips = 28;
  static const double _pxPerSec = 100.0; // matches 1.0 px per 10 ms column in Live mode

  late final Ticker _ticker = createTicker(_frame);
  final SonographTexture _texture = SonographTexture();
  Duration _last = Duration.zero, _painted = Duration.zero;
  double _head = 0;

  /// How many 10 ms columns the user has scrolled back in Live mode (`0` = Now).
  double _scrollBackCols = 0;
  double _lastViewportWidth = 800;

  late SonographViewMode _mode = widget.feed != null ? SonographViewMode.replay : widget.initialMode;

  // Remote station state (when opened from a remote BirdNET-Go / BirdWeather station).
  bool _switchedToLocal = false;
  bool _limitPerSpecies = true;
  bool _remoteLoading = false;
  String? _remoteError;
  DateTime? _seenRemoteDay;
  int _remoteLoadRun = 0;
  List<StationCall> _remoteCalls = const [];
  final HttpClient _http = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  final LinkedHashMap<String, File> _remoteFileCache = LinkedHashMap<String, File>();
  final Map<String, Future<File?>> _remoteDownloads = {};
  int _activeDownloads = 0;
  final Queue<Completer<void>> _downloadWaiters = Queue<Completer<void>>();
  static const int _maxConcurrentDownloads = 3;
  static const int _maxRemoteDiskFiles = 32;

  StationFeed? get _activeFeed => _switchedToLocal ? null : widget.feed;
  bool get _isRemote => _activeFeed != null;

  // Live detection markers.
  final List<_SonographMarker> _markers = [];
  int _seenDetectionCount = 0;
  String? _lastMarkerSci;
  int _lastMarkerSlice = -1000;

  bool _disposed = false;
  bool _capturing = false;
  String? _seenSessionUuid;

  // Cached derived detection lists (invalidated only when store/settings change,
  // avoiding O(N log N) work on every 60 fps live animation frame).
  List<_ReplayClip>? _cachedReplayClips;
  List<({String sci, String common, int count, DateTime last})>? _cachedRecentSpecies;

  // Temporary live-tuning size for the bird images in both Live & Replay modes.
  double _birdArtSize = 150.0;
  late final TextEditingController _artSizeCtrl = TextEditingController(text: '150');

  // Branded PNG screenshot capture & share/save feedback.
  final GlobalKey _shotKey = GlobalKey();
  final GlobalKey _shareBtnKey = GlobalKey();
  String? _toast;
  Timer? _toastTimer;

  // Replay mode: horizontal scrollable session visual history + LRU decoded clips.
  final ScrollController _replayScroll = ScrollController();
  final LinkedHashMap<String, _DecodedClip> _clipCache = LinkedHashMap<String, _DecodedClip>();
  final Set<String> _decodingKeys = <String>{};
  final Set<String> _failedKeys = <String>{};

  // Dual pre-buffered players with a 350 ms crossfade overlap so consecutive
  // clips never drop to silence between detections.
  static const Duration _overlap = Duration(milliseconds: 350);
  final List<AudioPlayer?> _players = [null, null];
  final List<StreamSubscription<dynamic>> _playerSubs = [];
  Timer? _handoffTimer;
  Timer? _fadeTimer;
  int _activeSlot = 0;
  String? _preloadedKey;
  bool _advancing = false;
  String? _playingClipKey;
  bool _clipPlaying = false;
  Duration _clipPos = Duration.zero;
  Duration _clipDur = Duration.zero;
  Duration _clipStartOffset = Duration.zero;

  AppState get app => widget.app;
  ScribbleTrace get _trace => app.engine.scribble;

  bool get _isMobile => !kIsWeb && (Platform.isIOS || Platform.isAndroid);

  @override
  void initState() {
    super.initState();
    _head = _trace.sonographCount.toDouble();
    _seenSessionUuid = app.store.selected?.uuid;
    _seenDetectionCount = _currentDetections().length;
    if (_isMobile) {
      unawaited(SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]));
    }
    app.engine.addListener(_onChanged);
    app.store.addListener(_onStoreChanged);
    app.settings.addListener(_onChanged);
    widget.feed?.addListener(_onFeedChanged);
    if (_isRemote) {
      unawaited(_loadRemoteDay());
    }
    _syncTicker();
  }

  @override
  void dispose() {
    _disposed = true;
    app.engine.removeListener(_onChanged);
    app.store.removeListener(_onStoreChanged);
    app.settings.removeListener(_onChanged);
    widget.feed?.removeListener(_onFeedChanged);
    _http.close(force: true);
    _ticker.dispose();
    _texture.dispose();
    _replayScroll.dispose();
    _artSizeCtrl.dispose();
    for (final c in _clipCache.values) {
      c.image.dispose();
    }
    _clipCache.clear();
    _handoffTimer?.cancel();
    _fadeTimer?.cancel();
    _toastTimer?.cancel();
    for (final sub in _playerSubs) {
      unawaited(sub.cancel());
    }
    _playerSubs.clear();
    for (final p in _players) {
      unawaited(p?.dispose());
    }
    if (_isMobile) {
      unawaited(SystemChrome.setPreferredOrientations(const []));
    }
    super.dispose();
  }

  List<Detection> _currentDetections() {
    final ses = app.store.selected;
    if (ses == null) return const [];
    return app.store.forPlate(app.settings.plateModel, session: ses);
  }

  void _invalidateDerivedLists() {
    _cachedReplayClips = null;
    _cachedRecentSpecies = null;
  }

  DateTime _remoteDayOf(StationFeed feed) {
    final d = feed.day ?? DateTime.now();
    return DateTime(d.year, d.month, d.day);
  }

  void _resetReplayPlayback() {
    _handoffTimer?.cancel();
    _fadeTimer?.cancel();
    unawaited(_players[_activeSlot]?.stop());
    unawaited(_players[1 - _activeSlot]?.stop());
    _playingClipKey = null;
    _preloadedKey = null;
    _clipPlaying = false;
    _clipPos = Duration.zero;
    _clipDur = Duration.zero;
    _clipStartOffset = Duration.zero;
    if (_replayScroll.hasClients) _replayScroll.jumpTo(0);
  }

  void _onFeedChanged() {
    final feed = _activeFeed;
    if (feed == null || _disposed) return;
    final day = _remoteDayOf(feed);
    if (_seenRemoteDay != day) {
      _resetReplayPlayback();
      unawaited(_loadRemoteDay());
    } else if (mounted) {
      setState(() {});
    }
  }

  Future<void> _loadRemoteDay() async {
    final feed = _activeFeed;
    if (feed == null) return;
    final day = _remoteDayOf(feed);
    _seenRemoteDay = day;
    final run = ++_remoteLoadRun;
    if (mounted) {
      setState(() {
        _remoteLoading = true;
        _remoteError = null;
      });
    }
    try {
      final now = DateTime.now();
      final isToday = day.year == now.year && day.month == now.month && day.day == now.day;
      List<StationCall>? calls;
      if (!isToday && feed.archive != null) {
        calls = await feed.archive!.callsOn(day);
      }
      calls ??= await feed.callsOn(day);
      if (_disposed || !mounted || run != _remoteLoadRun || !_isRemote) return;
      _remoteCalls = calls;
      _invalidateDerivedLists();
      setState(() {
        _remoteLoading = false;
        _remoteError = null;
      });
    } catch (e) {
      if (_disposed || !mounted || run != _remoteLoadRun || !_isRemote) return;
      debugPrint('remote sonograph load: $e');
      _remoteCalls = const [];
      _invalidateDerivedLists();
      setState(() {
        _remoteLoading = false;
        _remoteError = "Couldn't load calls from ${feed.station.name}.";
      });
    }
  }

  int get _totalEligibleRemoteCalls {
    var n = 0;
    for (final c in _remoteCalls) {
      if (c.audioUrl != null &&
          c.audioUrl!.isNotEmpty &&
          c.verified != 'false_positive' &&
          !app.settings.isIgnoredSpecies(c.common, c.sci)) {
        n++;
      }
    }
    return n;
  }

  /// Clips shown in Replay mode, chronological (oldest -> newest).
  List<_ReplayClip> _replayClips() {
    final cached = _cachedReplayClips;
    if (cached != null) return cached;
    final List<_ReplayClip> list;
    if (_isRemote) {
      final picked = selectRemoteSonographCalls(
        _remoteCalls,
        maxPerSpecies: _limitPerSpecies ? 2 : null,
        isIgnored: app.settings.isIgnoredSpecies,
      );
      final dayKey = _seenRemoteDay != null ? ymd(_seenRemoteDay!) : '';
      final stationId = _activeFeed?.station.id ?? 'remote';
      list = [
        for (final c in picked)
          _ReplayClip(
            key: 'remote:$stationId:$dayKey:${c.id}:${c.at.millisecondsSinceEpoch}',
            sci: c.sci,
            common: c.common,
            at: c.at,
            confidence: c.confidence,
            remoteCall: c,
          ),
      ];
    } else {
      final dets = [
        for (final d in _currentDetections())
          if (d.hasClip && !app.settings.isIgnoredSpecies(d.common, d.sci)) d,
      ]..sort((a, b) => a.at.compareTo(b.at));
      list = [
        for (final d in dets)
          _ReplayClip(
            key: d.uuid,
            sci: d.sci,
            common: d.common,
            at: d.at,
            confidence: d.confidence,
            localDetection: d,
          ),
      ];
    }
    _cachedReplayClips = list;
    return list;
  }

  void _onStoreChanged() {
    _invalidateDerivedLists();
    final curSesUuid = app.store.selected?.uuid;
    if (curSesUuid != _seenSessionUuid) {
      _seenSessionUuid = curSesUuid;
      _handoffTimer?.cancel();
      _fadeTimer?.cancel();
      unawaited(_players[_activeSlot]?.stop());
      unawaited(_players[1 - _activeSlot]?.stop());
      _playingClipKey = null;
      _preloadedKey = null;
      _clipPlaying = false;
      _clipPos = Duration.zero;
      _clipDur = Duration.zero;
      _seenDetectionCount = _currentDetections().length;
      if (_replayScroll.hasClients) _replayScroll.jumpTo(0);
      if (mounted) setState(() {});
      return;
    }
    final dets = _currentDetections();
    if (dets.length > _seenDetectionCount) {
      final slice = _trace.sonographCount;
      for (var i = _seenDetectionCount; i < dets.length; i++) {
        final d = dets[i];
        if (app.settings.isIgnoredSpecies(d.common, d.sci)) continue;
        if (d.sci == _lastMarkerSci && (slice - _lastMarkerSlice) < 120) continue;
        _markers.add(_SonographMarker(slice: slice, sci: d.sci, common: d.common));
        _lastMarkerSci = d.sci;
        _lastMarkerSlice = slice;
      }
      final oldest = math.max(0, slice - _trace.sonographCapacity);
      _markers.removeWhere((m) => m.slice < oldest);
    }
    _seenDetectionCount = dets.length;
    if (mounted) setState(() {});
  }

  void _onChanged() {
    _invalidateDerivedLists();
    _syncTicker();
    if (mounted) setState(() {});
  }

  void _syncTicker() {
    final running = app.engine.running && _mode == SonographViewMode.live;
    if (running && !_ticker.isActive) {
      _last = Duration.zero;
      _head = _trace.sonographCount.toDouble();
      _ticker.start();
    } else if (!running && _ticker.isActive) {
      _ticker.stop();
      _head = _trace.sonographCount.toDouble();
    }
  }

  double _maxLiveScrollBack() {
    final shown = math.min(_trace.sonographCapacity - 32, math.max(32, _lastViewportWidth.round()));
    return math.max(0.0, (_trace.sonographCapacity - shown - 32).toDouble());
  }

  void _frame(Duration t) {
    final dt = _last == Duration.zero ? 0.0 : (t - _last).inMicroseconds / 1e6;
    _last = t;
    if (app.engine.running && _mode == SonographViewMode.live) {
      final prevHead = _head;
      final count = _trace.sonographCount.toDouble();
      _head = (_head + dt * 1000 / ScribbleTrace.sonographSliceMs).clamp(count - 24, count).toDouble();
      // If the user is scrolled back inspecting an earlier call, keep their
      // viewport anchored in time while live recording continues.
      if (_scrollBackCols > 0) {
        final delta = _head - prevHead;
        if (delta > 0) {
          _scrollBackCols = (_scrollBackCols + delta).clamp(0.0, _maxLiveScrollBack()).toDouble();
        }
      }
    } else {
      _ticker.stop();
      setState(() {});
      return;
    }
    if (t - _painted < const Duration(milliseconds: 15)) return;
    _painted = t;
    setState(() {});
  }

  void _panLive(double deltaCols) {
    final maxBack = _maxLiveScrollBack();
    final next = (_scrollBackCols + deltaCols).clamp(0.0, maxBack).toDouble();
    if ((next - _scrollBackCols).abs() < 0.01) return;
    setState(() => _scrollBackCols = next);
  }

  void _jumpToNow() {
    hapticTap();
    setState(() {
      _scrollBackCols = 0;
      _head = _trace.sonographCount.toDouble();
    });
  }

  void _switchToLocalLive({bool startRecording = false}) {
    _resetReplayPlayback();
    if (_isRemote) {
      _switchedToLocal = true;
      _invalidateDerivedLists();
      if (app.settings.mode != AppMode.listen || (app.settings.stationId?.isNotEmpty ?? false)) {
        app.settings.update((x) {
          x.mode = AppMode.listen;
          x.stationId = null;
        });
      }
    }
    setState(() {
      _mode = SonographViewMode.live;
      _scrollBackCols = 0;
    });
    _syncTicker();
    if (startRecording && !app.engine.running && !app.engine.starting) {
      unawaited(app.engine.start());
    }
  }

  void _setMode(SonographViewMode next) {
    if (next == SonographViewMode.live && _isRemote) {
      hapticTap();
      _switchToLocalLive(startRecording: false);
      return;
    }
    if (_mode == next) return;
    hapticTap();
    if (_mode == SonographViewMode.replay && _clipPlaying) {
      _handoffTimer?.cancel();
      _fadeTimer?.cancel();
      unawaited(_players[_activeSlot]?.pause());
      unawaited(_players[1 - _activeSlot]?.stop());
    }
    setState(() => _mode = next);
    _syncTicker();
  }

  double _segWidthFor(_ReplayClip clip) {
    final decoded = _clipCache[clip.key];
    return decoded != null
        ? (decoded.duration.inMilliseconds / 1000.0 * _pxPerSec).clamp(240.0, 900.0).toDouble()
        : 300.0;
  }

  double _offsetOfClip(List<_ReplayClip> clips, int index) {
    var x = 52.0; // matches left padding
    for (var i = 0; i < index && i < clips.length; i++) {
      if (i > 0) {
        final gap = clips[i].at.difference(clips[i - 1].at);
        x += gap.inSeconds >= 10 ? 42.0 : 10.0;
      }
      x += _segWidthFor(clips[i]);
    }
    if (index > 0 && index < clips.length) {
      final gap = clips[index].at.difference(clips[index - 1].at);
      x += gap.inSeconds >= 10 ? 42.0 : 10.0;
    }
    return x;
  }

  void _scrollToClip(List<_ReplayClip> clips, int index) {
    if (!_replayScroll.hasClients || index < 0 || index >= clips.length) return;
    final pos = _replayScroll.position;
    final x = _offsetOfClip(clips, index);
    // Keep the clip slightly inset from the left kHz labels.
    final target = (x - 64.0).clamp(pos.minScrollExtent, pos.maxScrollExtent).toDouble();
    unawaited(_replayScroll.animateTo(
      target,
      duration: const Duration(milliseconds: 360),
      curve: Curves.easeOutCubic,
    ));
  }

  void _scrollReplayBy(double deltaPx) {
    if (!_replayScroll.hasClients) return;
    final pos = _replayScroll.position;
    final target = (pos.pixels + deltaPx).clamp(pos.minScrollExtent, pos.maxScrollExtent).toDouble();
    unawaited(_replayScroll.animateTo(
      target,
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
    ));
  }

  void _toggleListen() {
    hapticTap();
    if (app.engine.running || app.engine.starting) {
      unawaited(app.engine.stop());
    } else {
      if (_isRemote || _mode != SonographViewMode.live) {
        _switchToLocalLive(startRecording: true);
      } else {
        unawaited(app.engine.start());
      }
    }
  }

  /// Recent distinct species heard in the current session, newest first.
  List<({String sci, String common, int count, DateTime last})> _recentSpecies() {
    final cached = _cachedRecentSpecies;
    if (cached != null) return cached;
    final dets = _currentDetections();
    final map = <String, ({String sci, String common, int count, DateTime last})>{};
    for (final d in dets) {
      if (app.settings.isIgnoredSpecies(d.common, d.sci)) continue;
      final prev = map[d.sci];
      if (prev == null) {
        map[d.sci] = (sci: d.sci, common: d.common, count: 1, last: d.at);
      } else {
        map[d.sci] = (
          sci: d.sci,
          common: d.common,
          count: prev.count + 1,
          last: d.at.isAfter(prev.last) ? d.at : prev.last,
        );
      }
    }
    final list = map.values.toList()..sort((a, b) => b.last.compareTo(a.last));
    _cachedRecentSpecies = list;
    return list;
  }

  // ---- Replay mode: lazy HD decoding & LRU cache ----------------------------

  static String _detectAudioExt(String url, String? contentType, Uint8List bytes) {
    final ct = (contentType ?? '').toLowerCase();
    if (ct.contains('wav')) return '.wav';
    if (ct.contains('flac')) return '.flac';
    if (ct.contains('mpeg') || ct.contains('mp3')) return '.mp3';
    if (ct.contains('mp4') || ct.contains('m4a') || ct.contains('aac')) return '.m4a';
    if (bytes.length >= 4) {
      if (bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46) return '.wav'; // RIFF
      if (bytes[0] == 0x66 && bytes[1] == 0x4C && bytes[2] == 0x61 && bytes[3] == 0x43) return '.flac'; // fLaC
      if (bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33) return '.mp3'; // ID3
      if (bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0) return '.mp3';
      if (bytes.length >= 8 &&
          bytes[4] == 0x66 &&
          bytes[5] == 0x74 &&
          bytes[6] == 0x79 &&
          bytes[7] == 0x70) {
        return '.m4a'; // ftyp
      }
    }
    final lower = Uri.tryParse(url)?.path.toLowerCase() ?? url.toLowerCase();
    for (final ext in const ['.wav', '.mp3', '.flac', '.m4a', '.aac']) {
      if (lower.endsWith(ext)) return ext;
    }
    return '.mp3';
  }

  Future<File?> _downloadRemoteAudio(String url) {
    final cached = _remoteFileCache.remove(url);
    if (cached != null) {
      if (cached.existsSync()) {
        _remoteFileCache[url] = cached;
        return Future.value(cached);
      }
    }
    final existing = _remoteDownloads[url];
    if (existing != null) return existing;
    final fut = _downloadRemoteAudioImpl(url);
    _remoteDownloads[url] = fut;
    fut.whenComplete(() => _remoteDownloads.remove(url));
    return fut;
  }

  Future<File?> _downloadRemoteAudioImpl(String url) async {
    while (_activeDownloads >= _maxConcurrentDownloads) {
      final waiter = Completer<void>();
      _downloadWaiters.add(waiter);
      await waiter.future;
      if (_disposed) return null;
    }
    _activeDownloads++;
    try {
      final uri = Uri.tryParse(url);
      if (uri == null || !uri.hasScheme) return null;
      final req = await _http.getUrl(uri).timeout(const Duration(seconds: 6));
      final res = await req.close().timeout(const Duration(seconds: 6));
      if (res.statusCode != 200) {
        await res.drain<void>().catchError((_) {});
        return null;
      }
      final bb = BytesBuilder(copy: false);
      const maxBytes = 20 * 1024 * 1024; // 20 MB cap
      await for (final chunk in res.timeout(const Duration(seconds: 8))) {
        if (_disposed) return null;
        bb.add(chunk);
        if (bb.length > maxBytes) return null;
      }
      final bytes = bb.takeBytes();
      if (bytes.length < 64) return null;
      final ext = _detectAudioExt(url, res.headers.contentType?.mimeType, bytes);
      final dir = Directory('${Directory.systemTemp.path}/birdsongs_remote_clips');
      if (!await dir.exists()) await dir.create(recursive: true);
      final name = '${url.hashCode.toUnsigned(32).toRadixString(16)}$ext';
      final file = File('${dir.path}/$name');
      await file.writeAsBytes(bytes, flush: true);
      while (_remoteFileCache.length >= _maxRemoteDiskFiles) {
        final oldKey = _remoteFileCache.keys.first;
        final oldFile = _remoteFileCache.remove(oldKey);
        if (oldFile != null && oldFile.path != file.path) {
          unawaited(oldFile.delete().catchError((_) => oldFile));
        }
      }
      _remoteFileCache[url] = file;
      return file;
    } catch (e) {
      debugPrint('remote clip download ($url): $e');
      return null;
    } finally {
      _activeDownloads--;
      if (_downloadWaiters.isNotEmpty) {
        _downloadWaiters.removeFirst().complete();
      }
    }
  }

  Future<File?> _resolveClipFile(_ReplayClip clip) async {
    final det = clip.localDetection;
    if (det != null) {
      final primary = app.store.clipFileOf(det);
      if (await primary.exists()) return primary;
      // Fallback: check the alternate extension (.m4a <-> .wav) in the same folder.
      final p = primary.path;
      final altPath = p.endsWith('.m4a')
          ? '${p.substring(0, p.length - 4)}.wav'
          : p.endsWith('.wav')
              ? '${p.substring(0, p.length - 4)}.m4a'
              : null;
      if (altPath != null) {
        final alt = File(altPath);
        if (await alt.exists()) return alt;
      }
      return null;
    }
    final url = clip.remoteCall?.audioUrl;
    if (url == null || url.isEmpty) return null;
    return _downloadRemoteAudio(url);
  }

  void _ensureClipDecoded(_ReplayClip clip) {
    final key = clip.key;
    if (_clipCache.containsKey(key)) {
      final existing = _clipCache.remove(key)!;
      _clipCache[key] = existing;
      return;
    }
    if (_decodingKeys.contains(key) || _failedKeys.contains(key) || _disposed) return;
    _decodingKeys.add(key);
    unawaited(_decodeClip(clip));
  }

  Future<void> _decodeClip(_ReplayClip clip) async {
    final key = clip.key;
    try {
      final file = await _resolveClipFile(clip);
      if (_disposed || !mounted) return;
      if (file == null) {
        _failedKeys.add(key);
        setState(() {});
        return;
      }
      var samples = await _decodeFileToFloat(file);
      if (_disposed || !mounted) return;
      if (samples == null || samples.isEmpty) {
        _failedKeys.add(key);
        setState(() {});
        return;
      }

      const rate = 48000;
      // Trim BirdWeather soundscape recordings down to the call's sub-clip window.
      final win = clip.clipWindow;
      if (win != null) {
        final startIdx = (win.$1 * rate).round().clamp(0, samples.length);
        final endIdx = (win.$2 * rate).round().clamp(startIdx, samples.length);
        if (endIdx > startIdx + 256) {
          samples = Float32List.sublistView(samples, startIdx, endIdx);
        }
      }

      final estCols = math.max(16, (samples.length / (rate * ScribbleTrace.sonographSliceMs / 1000)).ceil());
      final tmp = ScribbleTrace(capacity: 64, sonographCapacity: estCols + 32, sampleRate: rate);
      final startCol = tmp.sonographCount;
      tmp.add(samples);
      final produced = math.max(1, tmp.sonographCount - startCol);
      final spec = tmp.spectrumWindow(startCol, produced);

      const rows = ScribbleTrace.spectrumBins;
      final buf = Uint8List(produced * rows * 4);
      final words = buf.buffer.asUint32List();
      final isLittle = Endian.host == Endian.little;
      for (var y = 0; y < rows; y++) {
        final b = rows - 1 - y;
        final rowOff = y * produced;
        var src = b;
        for (var x = 0; x < produced; x++) {
          final v = spec[src];
          src += rows;
          final a = v == 0 ? 0 : (v * 246) ~/ 255;
          words[rowOff + x] = isLittle ? (a << 24) : a;
        }
      }

      final completer = Completer<ui.Image>();
      ui.decodeImageFromPixels(buf, produced, rows, ui.PixelFormat.rgba8888, completer.complete);
      final img = await completer.future;
      if (_disposed || !mounted) {
        img.dispose();
        return;
      }

      // Evict oldest LRU entry if cache is full.
      while (_clipCache.length >= _maxCachedClips) {
        final oldestKey = _clipCache.keys.first;
        if (oldestKey == _playingClipKey && _clipCache.length > 1) {
          final keep = _clipCache.remove(oldestKey)!;
          _clipCache[oldestKey] = keep;
          continue;
        }
        _clipCache.remove(oldestKey)?.image.dispose();
      }
      _clipCache[key] = _DecodedClip(
        image: img,
        cols: produced,
        duration: Duration(milliseconds: (samples.length * 1000 / rate).round()),
      );
      if (mounted) setState(() {});
    } catch (e) {
      debugPrint('replay decode clip ${clip.key}: $e');
      _failedKeys.add(key);
      if (mounted) setState(() {});
    } finally {
      _decodingKeys.remove(key);
    }
  }

  Future<Float32List?> _decodeFileToFloat(File file) async {
    Uint8List? pcm;
    if (PlateShare.supported) {
      pcm = await PlateShare.decodePcm(file.path, sampleRate: 48000);
    }
    if (pcm == null && file.path.toLowerCase().endsWith('.wav')) {
      final bytes = await file.readAsBytes();
      if (bytes.length > 44) pcm = bytes.sublist(44);
    }
    if (pcm == null || pcm.length < 2) return null;
    final n = pcm.length ~/ 2;
    final bd = ByteData.sublistView(pcm);
    final out = Float32List(n);
    for (var i = 0; i < n; i++) {
      out[i] = bd.getInt16(i * 2, Endian.little) / 32768.0;
    }
    return out;
  }

  AudioPlayer _ensureSlot(int slot) {
    final existing = _players[slot];
    if (existing != null) return existing;
    final p = AudioPlayer();
    _players[slot] = p;
    _playerSubs.add(p.onPositionChanged.listen((pos) {
      if (!mounted || slot != _activeSlot) return;
      final rel = pos > _clipStartOffset ? pos - _clipStartOffset : Duration.zero;
      setState(() => _clipPos = rel);
    }));
    _playerSubs.add(p.onDurationChanged.listen((dur) {
      if (!mounted || slot != _activeSlot || dur <= Duration.zero) return;
      // Preserve sub-clip window duration for BirdWeather soundscapes.
      if (_clipStartOffset == Duration.zero && _clipDur == Duration.zero) {
        setState(() => _clipDur = dur);
        if (_clipPlaying && !_advancing) {
          _scheduleHandoff(slot: slot, totalDur: dur, currentPos: _clipPos);
        }
      }
    }));
    _playerSubs.add(p.onPlayerStateChanged.listen((st) {
      if (!mounted || slot != _activeSlot) return;
      if (st == PlayerState.completed) {
        _handoffToNext(fromSlot: slot);
        return;
      }
      final playing = st == PlayerState.playing;
      setState(() => _clipPlaying = playing);
      if (playing && _clipDur > Duration.zero && !_advancing) {
        _scheduleHandoff(slot: slot, totalDur: _clipDur, currentPos: _clipPos);
      } else if (!playing) {
        _handoffTimer?.cancel();
      }
    }));
    return p;
  }

  /// Schedules the next clip to start [_overlap] before the current clip ends,
  /// using a millisecond-accurate timer instead of waiting on 200 ms position ticks.
  void _scheduleHandoff({required int slot, required Duration totalDur, required Duration currentPos}) {
    _handoffTimer?.cancel();
    if (_disposed || !mounted || slot != _activeSlot || !_clipPlaying) return;
    final remaining = totalDur - currentPos - _overlap;
    if (remaining <= Duration.zero) return;
    _handoffTimer = Timer(remaining, () {
      if (_disposed || !mounted || slot != _activeSlot || !_clipPlaying) return;
      _handoffToNext(fromSlot: slot);
    });
  }

  /// Pre-buffers the next chronological clip in the standby player at volume 0
  /// so it can fade in seamlessly over the last [_overlap] of the current clip.
  Future<void> _preloadNextAfter(String currentKey) async {
    final clips = _replayClips();
    final idx = clips.indexWhere((c) => c.key == currentKey);
    if (idx < 0 || idx + 1 >= clips.length) {
      _preloadedKey = null;
      return;
    }
    final next = clips[idx + 1];
    _ensureClipDecoded(next);
    if (_preloadedKey == next.key) return;
    final file = await _resolveClipFile(next);
    if (_disposed || !mounted || file == null) {
      _preloadedKey = null;
      return;
    }
    final standby = _ensureSlot(1 - _activeSlot);
    try {
      await standby.stop();
      await standby.setVolume(0.0);
      await standby.setSource(DeviceFileSource(file.path));
      final win = next.clipWindow;
      if (win != null && win.$1 > 0) {
        await standby.seek(Duration(milliseconds: (win.$1 * 1000).round()));
      }
      if (!_disposed && mounted && _playingClipKey == currentKey) {
        _preloadedKey = next.key;
      }
    } catch (e) {
      debugPrint('preload next clip: $e');
      _preloadedKey = null;
    }
  }

  /// Crossfades smoothly from the outgoing player to the pre-buffered standby
  /// player over ~280 ms so both clips overlap and there is never a silent gap.
  void _handoffToNext({required int fromSlot}) {
    if (_advancing || _disposed || !mounted || _mode != SonographViewMode.replay) return;
    if (fromSlot != _activeSlot) return;
    _handoffTimer?.cancel();
    final clips = _replayClips();
    final idx = _playingClipKey == null ? -1 : clips.indexWhere((c) => c.key == _playingClipKey);
    if (idx < 0 || idx + 1 >= clips.length) {
      setState(() {
        _clipPlaying = false;
        _clipPos = Duration.zero;
      });
      return;
    }

    _advancing = true;
    final next = clips[idx + 1];
    final nextSlot = 1 - _activeSlot;
    final preloadedReady = _preloadedKey == next.key && _players[nextSlot] != null;

    _scrollToClip(clips, idx + 1);
    if (preloadedReady) {
      final oldPlayer = _players[_activeSlot];
      final nextPlayer = _players[nextSlot]!;
      final cached = _clipCache[next.key];
      final win = next.clipWindow;
      final nextStart = win != null ? Duration(milliseconds: (win.$1 * 1000).round()) : Duration.zero;
      final nextDur = cached?.duration ??
          (win != null ? Duration(milliseconds: ((win.$2 - win.$1) * 1000).round()) : Duration.zero);
      _activeSlot = nextSlot;
      _preloadedKey = null;
      _clipStartOffset = nextStart;
      setState(() {
        _playingClipKey = next.key;
        _clipPlaying = true;
        _clipPos = Duration.zero;
        _clipDur = nextDur;
      });
      if (nextDur > Duration.zero) {
        _scheduleHandoff(slot: nextSlot, totalDur: nextDur, currentPos: Duration.zero);
      }
      // Start incoming clip while outgoing clip is still playing, then crossfade.
      unawaited(nextPlayer.resume().whenComplete(() {
        _advancing = false;
        _crossfade(outgoing: oldPlayer, incoming: nextPlayer, nextKey: next.key);
      }));
    } else {
      unawaited(_playOrSeekClip(next).whenComplete(() => _advancing = false));
    }
  }

  void _crossfade({required AudioPlayer? outgoing, required AudioPlayer incoming, required String nextKey}) {
    _fadeTimer?.cancel();
    const steps = 7;
    var step = 0;
    _fadeTimer = Timer.periodic(const Duration(milliseconds: 40), (t) {
      step++;
      final frac = (step / steps).clamp(0.0, 1.0);
      if (!_disposed) {
        unawaited(incoming.setVolume(frac));
        unawaited(outgoing?.setVolume(1.0 - frac));
      }
      if (step >= steps || _disposed) {
        t.cancel();
        _fadeTimer = null;
        if (!_disposed) {
          unawaited(outgoing?.stop().whenComplete(() {
            if (!_disposed && mounted && _playingClipKey == nextKey) {
              unawaited(_preloadNextAfter(nextKey));
            }
          }));
        }
      }
    });
  }

  Future<void> _playOrSeekClip(_ReplayClip clip, {double? seekFraction}) async {
    final p = _ensureSlot(_activeSlot);
    final file = await _resolveClipFile(clip);
    if (file == null) return;
    final key = clip.key;
    final cached = _clipCache[key];
    final win = clip.clipWindow;
    final startOff = win != null ? Duration(milliseconds: (win.$1 * 1000).round()) : Duration.zero;
    final winDur = win != null ? Duration(milliseconds: ((win.$2 - win.$1) * 1000).round()) : Duration.zero;
    final knownDur = cached?.duration ?? (winDur > Duration.zero ? winDur : _clipDur);

    if (_playingClipKey == key && _clipPlaying && seekFraction == null) {
      _handoffTimer?.cancel();
      _fadeTimer?.cancel();
      await p.pause();
      await _players[1 - _activeSlot]?.stop();
      return;
    }

    Duration? relStart;
    if (seekFraction != null && knownDur > Duration.zero) {
      relStart = Duration(milliseconds: (knownDur.inMilliseconds * seekFraction.clamp(0.0, 1.0)).round());
    }

    if (_playingClipKey == key && _clipPlaying && relStart != null) {
      await p.seek(startOff + relStart);
      if (knownDur > Duration.zero) {
        _scheduleHandoff(slot: _activeSlot, totalDur: knownDur, currentPos: relStart);
      }
      return;
    }

    _handoffTimer?.cancel();
    _fadeTimer?.cancel();
    _toastTimer?.cancel();
    _preloadedKey = null;
    _clipStartOffset = startOff;
    final targetDur = cached?.duration ?? winDur;
    setState(() {
      _playingClipKey = key;
      _clipPos = relStart ?? Duration.zero;
      _clipDur = targetDur;
    });
    await _players[1 - _activeSlot]?.stop();
    await p.stop();
    await p.setVolume(1.0);
    final absStart = startOff + (relStart ?? Duration.zero);
    await p.play(DeviceFileSource(file.path), position: absStart > Duration.zero ? absStart : null);
    if (targetDur > Duration.zero) {
      _scheduleHandoff(slot: _activeSlot, totalDur: targetDur, currentPos: relStart ?? Duration.zero);
    }
    unawaited(_preloadNextAfter(key));
  }

  Future<void> _pauseReplay() async {
    _handoffTimer?.cancel();
    _fadeTimer?.cancel();
    _toastTimer?.cancel();
    await _players[_activeSlot]?.pause();
    await _players[1 - _activeSlot]?.stop();
    if (mounted) setState(() => _clipPlaying = false);
  }

  Future<void> _resumeOrPlayReplay(List<_ReplayClip> clips) async {
    if (clips.isEmpty) return;
    if (_clipPlaying) return;
    if (_playingClipKey != null) {
      final current = clips.where((c) => c.key == _playingClipKey).firstOrNull;
      if (current != null && _players[_activeSlot] != null && _clipPos > Duration.zero) {
        final p = _players[_activeSlot]!;
        await p.setVolume(1.0);
        await p.resume();
        if (_clipDur > Duration.zero) {
          _scheduleHandoff(slot: _activeSlot, totalDur: _clipDur, currentPos: _clipPos);
        }
        unawaited(_preloadNextAfter(current.key));
        return;
      }
    }
    final target = _playingClipKey != null
        ? (clips.where((c) => c.key == _playingClipKey).firstOrNull ?? clips.first)
        : clips.first;
    final idx = clips.indexOf(target);
    if (idx >= 0) _scrollToClip(clips, idx);
    await _playOrSeekClip(target);
  }

  Future<void> _restartReplay(List<_ReplayClip> clips) async {
    if (clips.isEmpty) return;
    _handoffTimer?.cancel();
    _fadeTimer?.cancel();
    _toastTimer?.cancel();
    if (_replayScroll.hasClients) {
      unawaited(_replayScroll.animateTo(
        0,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      ));
    }
    await _playOrSeekClip(clips.first, seekFraction: 0.0);
  }

  Future<void> _skipReplay(List<_ReplayClip> clips, int delta) async {
    if (clips.isEmpty) return;
    final curIdx = _playingClipKey == null ? -1 : clips.indexWhere((c) => c.key == _playingClipKey);
    final nextIdx = curIdx < 0
        ? (delta > 0 ? 0 : clips.length - 1)
        : (curIdx + delta).clamp(0, clips.length - 1);
    _scrollToClip(clips, nextIdx);
    await _playOrSeekClip(clips[nextIdx], seekFraction: 0.0);
  }

  Future<void> _toggleSpacePlay(List<_ReplayClip> clips) async {
    if (clips.isEmpty) return;
    if (_clipPlaying) {
      await _pauseReplay();
    } else {
      await _resumeOrPlayReplay(clips);
    }
  }

  Future<Uint8List?> _captureSonographPng() async {
    try {
      final dpr = mounted ? MediaQuery.devicePixelRatioOf(context) : 2.0;
      if (mounted) {
        setState(() => _capturing = true);
        await WidgetsBinding.instance.endOfFrame;
      }
      final ctx = _shotKey.currentContext;
      if (ctx == null || !ctx.mounted) return null;
      final box = ctx.findRenderObject() as RenderRepaintBoundary?;
      if (box == null) return null;
      final img = await box.toImage(pixelRatio: dpr);
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      return data?.buffer.asUint8List();
    } catch (e) {
      debugPrint('sonograph screenshot: $e');
      return null;
    } finally {
      if (mounted) setState(() => _capturing = false);
    }
  }

  void _showToast(String message) {
    _toastTimer?.cancel();
    if (!mounted) return;
    setState(() => _toast = message);
    _toastTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _toast = null);
    });
  }

  Rect? _shareAnchorRect() {
    final box = _shareBtnKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  Future<void> _shareSonograph() async {
    final png = await _captureSonographPng();
    if (png == null) {
      _showToast("Couldn't capture the sonograph.");
      return;
    }
    await PlateShare.share(text: 'Sonograph from birdsongs.ai', from: _shareAnchorRect(), png: png);
  }

  Future<void> _saveSonograph() async {
    final png = await _captureSonographPng();
    if (png == null) {
      _showToast("Couldn't capture the sonograph.");
      return;
    }
    final res = await PlateShare.saveToPhotos(png: png);
    _showToast(switch (res) {
      'saved' => 'Saved to Photos.',
      'denied' => 'birdsongs.ai may not add to Photos: allow it in Settings.',
      _ => "Couldn't save the sonograph.",
    });
  }

  static String _formatGap(Duration gap) {
    final secs = gap.inSeconds;
    if (secs < 60) return '${secs}s';
    final mins = gap.inMinutes;
    if (mins < 60) return '${mins}m';
    final hrs = gap.inHours;
    final rem = mins % 60;
    return rem == 0 ? '${hrs}h' : '${hrs}h ${rem}m';
  }

  // ---- Build ----------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final running = app.engine.running;
    final starting = app.engine.starting;
    final liveSpecies = app.engine.liveSpecies;
    final recent = _mode == SonographViewMode.live ? _recentSpecies() : const <({String sci, String common, int count, DateTime last})>[];
    final clips = _mode == SonographViewMode.replay ? _replayClips() : const <_ReplayClip>[];
    final screenW = MediaQuery.sizeOf(context).width;

    // Session or remote station header label adapted to available width (shown bottom-left).
    final feed = _activeFeed;
    final ses = app.store.selected;
    final sesIdx = app.store.selectedIndex;
    final String? sessionLabel;
    if (feed != null) {
      final d = _remoteDayOf(feed);
      final now = DateTime.now();
      final isToday = d.year == now.year && d.month == now.month && d.day == now.day;
      final dayPart = isToday ? 'Today' : dayWords(d);
      sessionLabel = screenW >= 540 ? '${feed.station.name} · $dayPart' : dayPart;
    } else if (ses != null) {
      final numPart = sesIdx >= 0 ? '#${sesIdx + 1}' : '';
      if (screenW >= 620) {
        sessionLabel = numPart.isNotEmpty
            ? '$numPart · ${dayMonth(ses.start)}, ${clock(ses.start)}'
            : '${dayMonth(ses.start)}, ${clock(ses.start)}';
      } else if (screenW >= 460) {
        sessionLabel = numPart.isNotEmpty ? '$numPart · ${clock(ses.start)}' : clock(ses.start);
      } else {
        sessionLabel = numPart.isNotEmpty ? numPart : dayMonth(ses.start);
      }
    } else {
      sessionLabel = null;
    }
    final showStepNav = feed != null || app.store.sessions.length > 1;
    final canStepBack = feed != null ? feed.canStepBack : sesIdx > 0;
    final canStepForward = feed != null ? feed.canStepOn : (sesIdx >= 0 && sesIdx < app.store.sessions.length - 1);

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () => Navigator.of(context).maybePop(),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () {
          if (_mode == SonographViewMode.live) {
            _panLive(150); // 1.5 s back
          } else {
            _scrollReplayBy(-260);
          }
        },
        const SingleActivator(LogicalKeyboardKey.arrowRight): () {
          if (_mode == SonographViewMode.live) {
            _panLive(-150); // 1.5 s forward toward Now
          } else {
            _scrollReplayBy(260);
          }
        },
        const SingleActivator(LogicalKeyboardKey.home): () {
          if (_mode == SonographViewMode.live) {
            _panLive(_maxLiveScrollBack());
          } else if (_replayScroll.hasClients) {
            unawaited(_replayScroll.animateTo(0,
                duration: const Duration(milliseconds: 240), curve: Curves.easeOutCubic));
          }
        },
        const SingleActivator(LogicalKeyboardKey.end): () {
          if (_mode == SonographViewMode.live) {
            _jumpToNow();
          } else if (_replayScroll.hasClients) {
            unawaited(_replayScroll.animateTo(_replayScroll.position.maxScrollExtent,
                duration: const Duration(milliseconds: 240), curve: Curves.easeOutCubic));
          }
        },
        const SingleActivator(LogicalKeyboardKey.space): () {
          if (_mode == SonographViewMode.replay) {
            unawaited(_toggleSpacePlay(clips));
          }
        },
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: paper,
          body: SafeArea(
            child: Stack(
              fit: StackFit.expand,
              children: [
                // Branded capture area: paper background, top-left birdsongs.ai,
                // full-bleed sonograph (with large bird images), and bottom-left session # + date/time.
                RepaintBoundary(
                  key: _shotKey,
                  child: Container(
                    color: paper,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        // Main full-bleed sonograph area (Live or Replay).
                        Padding(
                          padding: const EdgeInsets.fromLTRB(0, 56, 0, 54),
                          child: _mode == SonographViewMode.live ? _buildLiveHd() : _buildReplayHistory(clips),
                        ),
                        // Top-left branding: birdsongs.ai title (same style as main page).
                        Positioned(
                          left: 16,
                          top: 14,
                          child: IgnorePointer(
                            child: Text(
                              'birdsongs.ai',
                              style: app.settings.nativeTitleCaps
                                  ? const TextStyle(
                                      fontFamily: caps,
                                      fontSize: 19,
                                      letterSpacing: 1.15,
                                      color: ink,
                                      height: 1.08,
                                    )
                                  : const TextStyle(
                                      fontFamily: serif,
                                      fontSize: 21,
                                      letterSpacing: -0.15,
                                      color: ink,
                                      height: 1.05,
                                    ),
                            ),
                          ),
                        ),
                        // Bottom-left: session # and date/time in black (ink) + < [calendar] > session nav.
                        if (sessionLabel != null || widget.onOpenCalendar != null)
                          Positioned(
                            left: 16,
                            bottom: 10,
                            height: 36,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (sessionLabel != null)
                                  Text(
                                    sessionLabel,
                                    style: const TextStyle(
                                      fontFamily: serif,
                                      fontSize: 13.5,
                                      color: ink,
                                    ),
                                  ),
                                if (!_capturing && (showStepNav || widget.onOpenCalendar != null)) ...[
                                  const SizedBox(width: 6),
                                  if (showStepNav)
                                    IconButton(
                                      constraints: const BoxConstraints.tightFor(width: 28, height: 32),
                                      padding: EdgeInsets.zero,
                                      iconSize: 18,
                                      tooltip: feed != null ? 'Previous day' : 'Earlier session',
                                      color: ink,
                                      icon: const Icon(Symbols.chevron_left),
                                      onPressed: canStepBack
                                          ? () {
                                              hapticTap();
                                              if (feed != null) {
                                                feed.stepDay(-1);
                                              } else {
                                                app.store.step(-1);
                                              }
                                            }
                                          : null,
                                    ),
                                  if (widget.onOpenCalendar != null)
                                    IconButton(
                                      constraints: const BoxConstraints.tightFor(width: 28, height: 32),
                                      padding: EdgeInsets.zero,
                                      iconSize: 17,
                                      tooltip: 'Calendar',
                                      color: ink,
                                      icon: const Icon(Symbols.calendar_today),
                                      onPressed: () {
                                        hapticTap();
                                        widget.onOpenCalendar!();
                                      },
                                    ),
                                  if (showStepNav)
                                    IconButton(
                                      constraints: const BoxConstraints.tightFor(width: 28, height: 32),
                                      padding: EdgeInsets.zero,
                                      iconSize: 18,
                                      tooltip: feed != null ? 'Next day' : 'Later session',
                                      color: ink,
                                      icon: const Icon(Symbols.chevron_right),
                                      onPressed: canStepForward
                                          ? () {
                                              hapticTap();
                                              if (feed != null) {
                                                feed.stepDay(1);
                                              } else {
                                                app.store.step(1);
                                              }
                                            }
                                          : null,
                                    ),
                                ],
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),

                // Top-middle: RecordButton directly to the left of the Live | Replay mode pill.
                Positioned(
                  left: 0,
                  right: 0,
                  top: 4,
                  height: SourcePill.rowHeight,
                  child: Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        RecordButton(
                          recording: running,
                          busy: starting,
                          onTap: _toggleListen,
                        ),
                        const SizedBox(width: 2),
                        Container(
                          height: SourcePill.height,
                          decoration: BoxDecoration(
                            color: paper.withValues(alpha: 0.85),
                            border: Border.all(color: ink.withValues(alpha: 0.45)),
                            borderRadius: BorderRadius.circular(SourcePill.height / 2 + 1),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _modeChip(
                                SonographViewMode.live,
                                Symbols.mic,
                                _isRemote ? 'Switch to local Live' : 'Live',
                                const BorderRadius.horizontal(left: Radius.circular(SourcePill.height / 2)),
                              ),
                              _modeChip(
                                SonographViewMode.replay,
                                Symbols.history,
                                'Replay',
                                const BorderRadius.horizontal(right: Radius.circular(SourcePill.height / 2)),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                // Top-right: X close button pinned fixed at far right.
                Positioned(
                  right: 14,
                  top: 10,
                  child: Semantics(
                    button: true,
                    label: 'Close full-screen sonograph',
                    child: Material(
                      color: paper.withValues(alpha: 0.92),
                      shape: const CircleBorder(side: BorderSide(color: rule)),
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () {
                          hapticTap();
                          Navigator.of(context).maybePop();
                        },
                        child: const SizedBox(
                          width: 36,
                          height: 36,
                          child: Icon(Symbols.close, size: 20, color: ink),
                        ),
                      ),
                    ),
                  ),
                ),

                // Bottom-middle: Replay playback controls (or Live summary).
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 10,
                  height: 36,
                  child: Center(
                    child: _mode == SonographViewMode.replay
                        ? _buildReplayBottomBar(clips)
                        : _buildLiveBottomBar(recent, liveSpecies, running),
                  ),
                ),

                // Bottom-right: live bird-size tuning box + Share sonograph screenshot button.
                Positioned(
                  right: 14,
                  bottom: 9,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextFieldTapRegion(
                        child: Container(
                          width: 56,
                          height: 30,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: paper.withValues(alpha: 0.88),
                            border: Border.all(color: ink.withValues(alpha: 0.45)),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: TextField(
                            controller: _artSizeCtrl,
                            keyboardType: TextInputType.number,
                            textAlign: TextAlign.center,
                            style: const TextStyle(fontFamily: serif, fontSize: 13, color: ink),
                            decoration: const InputDecoration(
                              isDense: true,
                              border: InputBorder.none,
                              contentPadding: EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                              hintText: 'px',
                            ),
                            onChanged: (v) {
                              final parsed = double.tryParse(v.trim());
                              if (parsed != null && parsed >= 24 && parsed <= 400) {
                                setState(() => _birdArtSize = parsed);
                              }
                            },
                          ),
                        ),
                      ),
                      if (PlateShare.supported) ...[
                        const SizedBox(width: 8),
                        Builder(
                          builder: (bc) => IconButton(
                            key: _shareBtnKey,
                            constraints: const BoxConstraints.tightFor(width: 40, height: 40),
                            padding: EdgeInsets.zero,
                            iconSize: 22,
                            tooltip: 'Share sonograph',
                            icon: const Icon(Symbols.ios_share, color: ink),
                            onPressed: () async {
                              hapticTap();
                              final picked = await showModernMenu<String>(
                                anchorContext: bc,
                                minWidth: 176,
                                items: const [
                                  ModernMenuItem(value: 'share', icon: Symbols.ios_share, label: 'Share'),
                                  ModernMenuItem(value: 'save', icon: Symbols.photo_library, label: 'Save to Photos'),
                                ],
                              );
                              if (picked == 'share') unawaited(_shareSonograph());
                              if (picked == 'save') unawaited(_saveSonograph());
                            },
                          ),
                        ),
                      ],
                    ],
                  ),
                ),

                // Optional save/share toast strip.
                if (_toast != null)
                  Positioned(
                    top: 60,
                    left: 0,
                    right: 0,
                    child: IgnorePointer(child: PlateNote(text: _toast!)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _modeChip(SonographViewMode m, IconData icon, String label, BorderRadius radius) {
    final active = _mode == m;
    final fg = active ? paper : ink.withValues(alpha: 0.65);
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        selected: active,
        label: label,
        child: Material(
          color: active ? ink : Colors.transparent,
          borderRadius: radius,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => _setMode(m),
            hoverColor: ink.withValues(alpha: 0.08),
            highlightColor: ink.withValues(alpha: 0.12),
            child: SizedBox(
              width: SourcePill.half,
              height: SourcePill.height,
              child: Icon(icon, size: 18, color: fg),
            ),
          ),
        ),
      ),
    );
  }

  // ---- Live Mode: 60 s scrollable HD sonograph + Now button -----------------

  Widget _buildLiveHd() {
    const minHz = ScribbleTrace.minHz;
    const maxHz = ScribbleTrace.maxHz;
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth;
      final h = box.maxHeight;
      _lastViewportWidth = w;
      final trace = _trace;
      final shown = math.min(trace.sonographCapacity - 32, math.max(32, w.round()));
      final maxBack = math.max(0.0, (trace.sonographCapacity - shown - 32).toDouble());
      final back = _scrollBackCols.clamp(0.0, maxBack).toDouble();
      final viewRight = _head - back;
      final from = viewRight - shown;
      final base = from.floor();
      _texture.update(
        trace,
        base,
        shown + 8,
        binStride: 1,
        onReady: () {
          if (mounted && !_ticker.isActive) setState(() {});
        },
      );
      final isScrolledBack = back > 10; // > 0.1 s behind live
      final backSec = (back * ScribbleTrace.sonographSliceMs / 1000).round();

      return Listener(
        onPointerSignal: (event) {
          if (event is PointerScrollEvent) {
            final d = event.scrollDelta.dx.abs() > 0.1 ? event.scrollDelta.dx : event.scrollDelta.dy;
            // Scrolling left/up moves back in time; scrolling right/down moves toward Now.
            _panLive(-d);
          }
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragUpdate: (details) {
            // Dragging right pulls older history into view (natural timeline drag).
            _panLive(details.delta.dx);
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              const IgnorePointer(child: CustomPaint(painter: _FrequencyGridPainter(minHz: minHz, maxHz: maxHz))),
              IgnorePointer(
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: SonographPainter(
                      image: _texture.image,
                      imageBase: _texture.imageBase,
                      imageCols: _texture.imageCols,
                      from: from,
                      span: shown.toDouble(),
                      showBaseline: false,
                      fadeEdges: false,
                      verticalPadding: 0,
                    ),
                  ),
                ),
              ),
              ..._scrollingMarkers(w, from, viewRight, shown),
              _khzLabels(h, minHz, maxHz),
              if (isScrolledBack)
                Positioned(
                  right: 14,
                  bottom: 12,
                  child: PaperSurface(
                    borderRadius: 18,
                    opacity: 0.95,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(18),
                      onTap: _jumpToNow,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '−${math.max(1, backSec)}s',
                              style: TextStyle(
                                fontFamily: serif,
                                fontStyle: FontStyle.italic,
                                fontSize: 12.5,
                                color: sepia,
                              ),
                            ),
                            const SizedBox(width: 8),
                            const Text(
                              'Now',
                              style: TextStyle(fontFamily: caps, fontSize: 12.5, color: madder),
                            ),
                            const SizedBox(width: 3),
                            const Icon(Symbols.arrow_forward, size: 15, color: madder),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    });
  }

  // ---- Replay Mode: continuous gap-collapsed session visual history ---------

  Widget _buildReplayHistory(List<_ReplayClip> clips) {
    const minHz = ScribbleTrace.minHz;
    const maxHz = ScribbleTrace.maxHz;
    if (_isRemote && _remoteLoading) {
      return Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(strokeWidth: 1.8, color: sepia),
            ),
            const SizedBox(width: 10),
            Text(
              'Loading ${_activeFeed!.station.name} calls…',
              style: const TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 15, color: sepia),
            ),
          ],
        ),
      );
    }
    if (_isRemote && _remoteError != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _remoteError!,
              style: const TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 15, color: sepia),
            ),
            const SizedBox(height: 10),
            TextButton(
              onPressed: () {
                hapticTap();
                unawaited(_loadRemoteDay());
              },
              child: const Text('Try again', style: TextStyle(fontFamily: caps, color: madder)),
            ),
          ],
        ),
      );
    }
    if (clips.isEmpty) {
      return Center(
        child: Text(
          _isRemote
              ? 'No recorded audio clips from ${_activeFeed!.station.name} for this day.'
              : 'No recorded detection clips in this session yet.',
          style: const TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 15, color: sepia),
        ),
      );
    }

    return LayoutBuilder(builder: (context, box) {
      final h = box.maxHeight;
      return Stack(
        fit: StackFit.expand,
        children: [
          const IgnorePointer(child: CustomPaint(painter: _FrequencyGridPainter(minHz: minHz, maxHz: maxHz))),
          Listener(
            onPointerSignal: (event) {
              if (event is PointerScrollEvent && _replayScroll.hasClients) {
                // Convert vertical mouse-wheel ticks into smooth horizontal scrolling.
                if (event.scrollDelta.dx.abs() < 0.1 && event.scrollDelta.dy.abs() > 0.1) {
                  final pos = _replayScroll.position;
                  final next = (pos.pixels + event.scrollDelta.dy)
                      .clamp(pos.minScrollExtent, pos.maxScrollExtent)
                      .toDouble();
                  _replayScroll.jumpTo(next);
                }
              }
            },
            child: ScrollConfiguration(
              behavior: ScrollConfiguration.of(context).copyWith(
                scrollbars: false,
                dragDevices: const {
                  PointerDeviceKind.touch,
                  PointerDeviceKind.mouse,
                  PointerDeviceKind.trackpad,
                  PointerDeviceKind.stylus,
                },
              ),
              child: Scrollbar(
                controller: _replayScroll,
                thumbVisibility: true,
                interactive: true,
                child: ListView.builder(
                  controller: _replayScroll,
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.only(left: 52, right: 24),
                  itemCount: clips.length,
                  itemBuilder: (context, i) {
                  final det = clips[i];
                  final prev = i > 0 ? clips[i - 1] : null;
                  final gap = prev == null ? Duration.zero : det.at.difference(prev.at);
                  _ensureClipDecoded(det);
                  final decoded = _clipCache[det.key];
                  final segWidth = _segWidthFor(det);
                  final isCurrent = _playingClipKey == det.key;
                  final isPlayingThis = isCurrent && _clipPlaying;
                  final totalDurMs = isCurrent && _clipDur.inMilliseconds > 0
                      ? _clipDur.inMilliseconds
                      : (decoded?.duration.inMilliseconds ?? 0);
                  final progress = isCurrent && totalDurMs > 0
                      ? (_clipPos.inMilliseconds / totalDurMs).clamp(0.0, 1.0).toDouble()
                      : 0.0;

                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (prev != null) _gapDivider(gap),
                      SizedBox(
                        width: segWidth,
                        height: h,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTapUp: (details) {
                            hapticTap();
                            final frac = segWidth > 0 ? (details.localPosition.dx / segWidth) : 0.0;
                            if (isPlayingThis) {
                              unawaited(_playOrSeekClip(det, seekFraction: frac));
                            } else {
                              unawaited(_playOrSeekClip(det));
                            }
                          },
                          child: MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                if (decoded != null)
                                  RepaintBoundary(
                                    child: CustomPaint(
                                      painter: _ClipSonographPainter(image: decoded.image),
                                    ),
                                  )
                                else if (_failedKeys.contains(det.key))
                                  Center(
                                    child: Text(
                                      'Clip unavailable',
                                      style: TextStyle(
                                        fontFamily: serif,
                                        fontStyle: FontStyle.italic,
                                        fontSize: 12.5,
                                        color: sepia.withValues(alpha: 0.7),
                                      ),
                                    ),
                                  )
                                else
                                  Center(
                                    child: Text(
                                      'Loading…',
                                      style: TextStyle(
                                        fontFamily: serif,
                                        fontStyle: FontStyle.italic,
                                        fontSize: 12.5,
                                        color: sepia.withValues(alpha: 0.6),
                                      ),
                                    ),
                                  ),
                                // Live madder playhead sweeping across this clip during playback
                                // (hidden when capturing a clean branded screenshot).
                                if (!_capturing && isCurrent && (isPlayingThis || _clipPos > Duration.zero))
                                  Positioned(
                                    left: (progress * segWidth).clamp(0.0, math.max(0.0, segWidth - 1.6)),
                                    top: 0,
                                    bottom: 0,
                                    child: IgnorePointer(
                                      child: Container(width: 1.6, color: madder.withValues(alpha: 0.9)),
                                    ),
                                  ),
                                // Species + time header badge (tap moves playhead & plays) with
                                // a larger cut-out bird plate directly underneath (tap opens BirdCard).
                                Positioned(
                                  left: 8,
                                  top: 8,
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      GestureDetector(
                                        onTap: () {
                                          hapticTap();
                                          unawaited(_playOrSeekClip(det, seekFraction: 0.0));
                                        },
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                          decoration: BoxDecoration(
                                            color: paper.withValues(alpha: 0.92),
                                            border: Border.all(
                                              color: isPlayingThis ? madder : rule,
                                              width: isPlayingThis ? 1.1 : 0.8,
                                            ),
                                            borderRadius: BorderRadius.circular(4),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                isPlayingThis ? Symbols.pause : Symbols.play_arrow,
                                                size: 14,
                                                color: isPlayingThis ? madder : ink,
                                              ),
                                              const SizedBox(width: 4),
                                              Text(
                                                det.common,
                                                style: const TextStyle(
                                                  fontFamily: serif,
                                                  fontStyle: FontStyle.italic,
                                                  fontSize: 13,
                                                  color: ink,
                                                ),
                                              ),
                                              const SizedBox(width: 6),
                                              Text(
                                                clock(det.at),
                                                style: TextStyle(
                                                  fontFamily: serif,
                                                  fontSize: 11.5,
                                                  color: sepia.withValues(alpha: 0.85),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                      if (widget.artOf?.call(det.sci) != null) ...[
                                        const SizedBox(height: 6),
                                        Tooltip(
                                          message: 'Open ${det.common}',
                                          child: GestureDetector(
                                            onTap: widget.onOpenSpecies == null
                                                ? null
                                                : () {
                                                    hapticTap();
                                                    widget.onOpenSpecies!(det.sci);
                                                  },
                                            child: MouseRegion(
                                              cursor: widget.onOpenSpecies != null
                                                  ? SystemMouseCursors.click
                                                  : SystemMouseCursors.basic,
                                              child: SizedBox(
                                                height: _birdArtSize,
                                                width: _birdArtSize,
                                                child: PlateImage(art: widget.artOf!(det.sci)!, width: _birdArtSize),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
              ),
            ),
          ),
          _khzLabels(h, minHz, maxHz),
        ],
      );
    });
  }

  /// Compact divider between consecutive detections — collapses long empty gaps
  /// into a clean vertical hairline with the elapsed time label (e.g. `4m`).
  Widget _gapDivider(Duration gap) {
    final showLabel = gap.inSeconds >= 10;
    return SizedBox(
      width: showLabel ? 42 : 10,
      child: Column(
        children: [
          if (showLabel) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
              decoration: BoxDecoration(
                color: paper.withValues(alpha: 0.88),
                borderRadius: BorderRadius.circular(3),
              ),
              child: Text(
                _formatGap(gap),
                style: TextStyle(
                  fontFamily: serif,
                  fontStyle: FontStyle.italic,
                  fontSize: 10.5,
                  color: sepia.withValues(alpha: 0.8),
                ),
              ),
            ),
            const SizedBox(height: 4),
          ],
          Expanded(
            child: Center(
              child: Container(
                width: 0.8,
                color: sepia.withValues(alpha: showLabel ? 0.30 : 0.18),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _transportBtn({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onTap,
    bool active = false,
    BorderRadius? radius,
  }) =>
      Tooltip(
        message: tooltip,
        child: Material(
          color: active ? ink : Colors.transparent,
          borderRadius: radius ?? BorderRadius.zero,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap == null
                ? null
                : () {
                    hapticTap();
                    onTap();
                  },
            hoverColor: ink.withValues(alpha: 0.08),
            highlightColor: ink.withValues(alpha: 0.12),
            child: SizedBox(
              width: 36,
              height: SourcePill.height,
              child: Icon(
                icon,
                size: 18,
                color: active
                    ? paper
                    : onTap == null
                        ? ink.withValues(alpha: 0.25)
                        : ink.withValues(alpha: 0.78),
              ),
            ),
          ),
        ),
      );

  Widget _buildReplayBottomBar(List<_ReplayClip> clips) {
    if (clips.isEmpty) return const SizedBox.shrink();
    final curIdx = _playingClipKey == null ? -1 : clips.indexWhere((c) => c.key == _playingClipKey);
    final activeDet = curIdx >= 0 ? clips[curIdx] : null;
    final hasPrev = curIdx > 0;
    final hasNext = curIdx < clips.length - 1;
    final totalRemote = _isRemote ? _totalEligibleRemoteCalls : 0;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Transport pill matching SourcePill style: Restart | Prev | Play | Pause | Next.
        Container(
          height: SourcePill.height,
          decoration: BoxDecoration(
            color: paper.withValues(alpha: 0.85),
            border: Border.all(color: ink.withValues(alpha: 0.45)),
            borderRadius: BorderRadius.circular(SourcePill.height / 2 + 1),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _transportBtn(
                icon: Symbols.replay,
                tooltip: 'Restart from beginning',
                onTap: () => unawaited(_restartReplay(clips)),
                radius: const BorderRadius.horizontal(left: Radius.circular(SourcePill.height / 2)),
              ),
              _transportBtn(
                icon: Symbols.skip_previous,
                tooltip: 'Previous detection',
                onTap: hasPrev ? () => unawaited(_skipReplay(clips, -1)) : null,
              ),
              _transportBtn(
                icon: Symbols.play_arrow,
                tooltip: 'Play',
                active: _clipPlaying,
                onTap: () => unawaited(_resumeOrPlayReplay(clips)),
              ),
              _transportBtn(
                icon: Symbols.pause,
                tooltip: 'Pause',
                active: !_clipPlaying && activeDet != null,
                onTap: _clipPlaying ? () => unawaited(_pauseReplay()) : null,
              ),
              _transportBtn(
                icon: Symbols.skip_next,
                tooltip: 'Next detection',
                onTap: hasNext ? () => unawaited(_skipReplay(clips, 1)) : null,
                radius: const BorderRadius.horizontal(right: Radius.circular(SourcePill.height / 2)),
              ),
            ],
          ),
        ),
        if (_isRemote && totalRemote > 0) ...[
          const SizedBox(width: 8),
          Tooltip(
            message: _limitPerSpecies
                ? '2 calls per species (${clips.length} of $totalRemote) — tap to show all'
                : 'Showing all $totalRemote calls — tap to filter to 2 per species',
            child: Material(
              color: _limitPerSpecies ? ink : paper.withValues(alpha: 0.85),
              shape: StadiumBorder(side: BorderSide(color: ink.withValues(alpha: 0.45))),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () {
                  hapticTap();
                  final nextFilter = !_limitPerSpecies;
                  setState(() {
                    _limitPerSpecies = nextFilter;
                    _invalidateDerivedLists();
                  });
                  final nextClips = _replayClips();
                  if (_playingClipKey != null && !nextClips.any((c) => c.key == _playingClipKey)) {
                    _resetReplayPlayback();
                    setState(() {});
                  }
                },
                child: SizedBox(
                  height: SourcePill.height,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Symbols.filter_list,
                          size: 15,
                          color: _limitPerSpecies ? paper : ink.withValues(alpha: 0.8),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          _limitPerSpecies ? '2 / sp' : 'All',
                          style: TextStyle(
                            fontFamily: caps,
                            fontSize: 11.5,
                            letterSpacing: 0.4,
                            color: _limitPerSpecies ? paper : ink.withValues(alpha: 0.85),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
        if (activeDet != null) ...[
          const SizedBox(width: 8),
          Text(
            '${curIdx + 1}/${clips.length}',
            style: TextStyle(
              fontFamily: serif,
              fontSize: 12,
              color: sepia.withValues(alpha: 0.85),
            ),
          ),
        ],
      ],
    );
  }

  // ---- Shared overlays ------------------------------------------------------

  List<Widget> _scrollingMarkers(double w, double from, double viewRight, int shown) {
    final visible = [
      for (final m in _markers)
        if (m.slice >= from - 20 && m.slice <= viewRight + 4) m,
    ];
    return [
      for (final m in visible)
        Positioned(
          left: (((m.slice - from) / shown) * w).clamp(48.0, math.max(48.0, w - 120)).toDouble(),
          top: 6,
          bottom: 0,
          child: IgnorePointer(
            ignoring: widget.onOpenSpecies == null,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                GestureDetector(
                  onTap: widget.onOpenSpecies == null
                      ? null
                      : () {
                          hapticTap();
                          widget.onOpenSpecies!(m.sci);
                        },
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: paper.withValues(alpha: 0.90),
                          border: Border.all(color: rule, width: 0.8),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          m.common,
                          style: const TextStyle(
                            fontFamily: serif,
                            fontStyle: FontStyle.italic,
                            fontSize: 12.5,
                            color: ink,
                          ),
                        ),
                      ),
                      if (widget.artOf?.call(m.sci) != null) ...[
                        const SizedBox(height: 4),
                        SizedBox(
                          height: _birdArtSize,
                          width: _birdArtSize,
                          child: PlateImage(art: widget.artOf!(m.sci)!, width: _birdArtSize),
                        ),
                      ],
                    ],
                  ),
                ),
                Expanded(
                  child: Container(
                    width: 0.8,
                    margin: const EdgeInsets.only(left: 4, top: 2),
                    color: sepia.withValues(alpha: 0.35),
                  ),
                ),
              ],
            ),
          ),
        ),
    ];
  }

  Widget _khzLabels(double h, double minHz, double maxHz) => IgnorePointer(
        child: Stack(
          children: [
            for (final khz in const [2, 4, 6, 8, 10])
              if (khz * 1000.0 >= minHz && khz * 1000.0 <= maxHz)
                Positioned(
                  left: 10,
                  top: (h * (1.0 - (khz * 1000.0 - minHz) / (maxHz - minHz)) - 8)
                      .clamp(2.0, math.max(2.0, h - 16))
                      .toDouble(),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                    decoration: BoxDecoration(
                      color: paper.withValues(alpha: 0.78),
                      borderRadius: BorderRadius.circular(3),
                    ),
                    child: Text(
                      '$khz kHz',
                      style: TextStyle(
                        fontFamily: serif,
                        fontSize: 11,
                        color: sepia.withValues(alpha: 0.85),
                      ),
                    ),
                  ),
                ),
          ],
        ),
      );

  Widget _buildLiveBottomBar(
    List<({String sci, String common, int count, DateTime last})> recent,
    Set<String> liveSpecies,
    bool running,
  ) {
    if (recent.isEmpty) {
      return Align(
        alignment: Alignment.centerLeft,
        child: Text(
          running ? 'Listening…' : 'Tap record to start',
          style: TextStyle(
            fontFamily: serif,
            fontStyle: FontStyle.italic,
            fontSize: 13,
            color: sepia.withValues(alpha: 0.8),
          ),
        ),
      );
    }
    return Align(
      alignment: Alignment.centerLeft,
      child: Text(
        '${recent.length} species',
        style: TextStyle(
          fontFamily: caps,
          fontSize: 12.5,
          color: sepia.withValues(alpha: 0.85),
        ),
      ),
    );
  }
}

/// Engraved horizontal kHz grid lines.
class _FrequencyGridPainter extends CustomPainter {
  const _FrequencyGridPainter({required this.minHz, required this.maxHz});

  final double minHz;
  final double maxHz;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = const Color(0x16000000)
      ..strokeWidth = 0.7;
    for (final khz in const [2, 4, 6, 8, 10]) {
      final hz = khz * 1000.0;
      if (hz < minHz || hz > maxHz) continue;
      final y = size.height * (1.0 - (hz - minHz) / (maxHz - minHz));
      canvas.drawLine(Offset(0, y), Offset(size.width, y), p);
    }
    final edge = Paint()
      ..color = const Color(0x26000000)
      ..strokeWidth = 0.75;
    canvas.drawLine(Offset.zero, Offset(size.width, 0), edge);
    canvas.drawLine(Offset(0, size.height), Offset(size.width, size.height), edge);
  }

  @override
  bool shouldRepaint(_FrequencyGridPainter old) => old.minHz != minHz || old.maxHz != maxHz;
}

/// Draws a decoded clip's full HD sonograph image in our black-ink-on-paper style.
class _ClipSonographPainter extends CustomPainter {
  const _ClipSonographPainter({required this.image});

  final ui.Image image;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final src = Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble());
    final dst = Rect.fromLTWH(0, 0, size.width, size.height);
    canvas.drawImageRect(image, src, dst, Paint()..filterQuality = FilterQuality.high);
  }

  @override
  bool shouldRepaint(_ClipSonographPainter old) => old.image != image;
}
