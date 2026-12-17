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
import 'package:flutter/rendering.dart' show RenderRepaintBoundary, ScrollDirection;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart' show DeviceOrientation, LogicalKeyboardKey, SystemChrome;
import 'package:material_symbols_icons/symbols.dart';
import 'package:plate_share/plate_share.dart';

import '../app_state.dart';
import '../engine/scribble_trace.dart';
import '../main.dart' show caps, ink, madder, paper, sepia, serif;
import '../settings.dart' show AppMode;
import '../store/detection_store.dart';
import '../ui/format.dart' show clock, dayMonth;
import '../ui/paper_surface.dart';
import '../ui/plate_buttons.dart' show ModernMenuItem, PlateNote, RecordButton, SourcePill, showModernMenu;
import 'collage_view.dart' show PlateImage;
import 'bird_tags.dart';
import 'conservation_status.dart' show BoccStatus, boccStatusOf;
import 'plate_library.dart' show PlateArt;
import 'song_scribble.dart';
import 'sonograph_grid.dart' show SonographPalette, SpectrogramBand;
import 'species_sort.dart' show FilterPreset, SpeciesSortBar, artistOfPlate, speciesSortOptions;
import 'species_traits.dart' show SpeciesTraits;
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
    required this.spec,
    required this.cols,
    required this.duration,
    required this.palette,
  });

  final ui.Image image;
  final Uint8List spec;
  final int cols;
  final Duration duration;
  final SonographPalette palette;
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
    this.directFile,
    this.directUrl,
    this.directWindow,
  });

  final String key;
  final String sci;
  final String common;
  final DateTime at;
  final double confidence;

  /// Optional sub-clip window in seconds (BirdWeather soundscapes).
  /// `directWindow` is already padded by [StationFeed.recordings];
  /// `remoteCall?.clip` gets ±1s padding.
  (double, double)? get clipWindow {
    final direct = directWindow;
    if (direct != null) {
      final start = math.max(0.0, direct.$1);
      final end = math.max(start + 1.0, direct.$2);
      return (start, end);
    }
    final c = remoteCall?.clip;
    if (c == null) return null;
    final start = math.max(0.0, c.$1 - 1.0);
    final end = math.max(start + 1.0, c.$2 + 1.0);
    return (start, end);
  }

  final Detection? localDetection;
  final StationCall? remoteCall;
  final File? directFile;
  final String? directUrl;
  final (double, double)? directWindow;
}

/// Optional single detection focus passed when opening [FullScreenSonograph]
/// from a bird popup detection row so the sonograph filters to that recording.
class SonographFocusClip {
  const SonographFocusClip({
    required this.key,
    required this.sci,
    required this.common,
    required this.at,
    required this.confidence,
    this.detection,
    this.audioFile,
    this.audioUrl,
    this.clipWindow,
    this.spectrogramFile,
    this.spectrogramUrl,
  });

  final String key;
  final String sci;
  final String common;
  final DateTime at;
  final double confidence;
  final Detection? detection;
  final File? audioFile;
  final String? audioUrl;
  final (double, double)? clipWindow;
  final File? spectrogramFile;
  final String? spectrogramUrl;
}

/// Picks up to [maxPerSpecies] recordings per species when [maxPerSpecies]
/// is positive, preferring the highest detection confidence scores while
/// spacing strong calls at least 5 minutes apart when available, then returns
/// items in chronological order.
List<T> selectTopSonographClips<T>(
  List<T> items, {
  required String Function(T) sciOf,
  required double Function(T) confidenceOf,
  required DateTime Function(T) atOf,
  int? maxPerSpecies = 2,
}) {
  if (maxPerSpecies == null || maxPerSpecies <= 0) {
    return List<T>.of(items)..sort((a, b) => atOf(a).compareTo(atOf(b)));
  }

  final bySpecies = <String, List<T>>{};
  for (final item in items) {
    (bySpecies[sciOf(item)] ??= []).add(item);
  }

  final picked = <T>[];
  for (final list in bySpecies.values) {
    if (list.length <= maxPerSpecies) {
      picked.addAll(list);
      continue;
    }
    final ranked = List<T>.of(list)
      ..sort((a, b) {
        final cmp = confidenceOf(b).compareTo(confidenceOf(a));
        return cmp != 0 ? cmp : atOf(a).compareTo(atOf(b));
      });
    final chosen = <T>[ranked.first];
    final bestConf = confidenceOf(ranked.first);
    // Prefer strong calls spaced >= 5 minutes apart so we keep diversity
    // without sacrificing high-scoring detections to weak outliers.
    for (final c in ranked.skip(1)) {
      if (chosen.length >= maxPerSpecies) break;
      if (confidenceOf(c) < bestConf - 0.20) continue;
      final farEnough = chosen.every((prev) => atOf(c).difference(atOf(prev)).abs() >= const Duration(minutes: 5));
      if (farEnough) chosen.add(c);
    }
    if (chosen.length < maxPerSpecies) {
      for (final c in ranked.skip(1)) {
        if (chosen.length >= maxPerSpecies) break;
        if (!chosen.contains(c)) chosen.add(c);
      }
    }
    picked.addAll(chosen);
  }

  picked.sort((a, b) => atOf(a).compareTo(atOf(b)));
  return picked;
}

/// Selects chronological remote [StationCall]s with audio for the sonograph.
///
/// When [maxPerSpecies] is set (default `2`), picks up to that many calls per
/// species — favouring the highest detection scores — so a busy remote station
/// day showcases all species cleanly before the user optionally turns the filter off.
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
  return selectTopSonographClips(
    eligible,
    sciOf: (c) => c.sci,
    confidenceOf: (c) => c.confidence,
    atOf: (c) => c.at,
    maxPerSpecies: maxPerSpecies,
  );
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
    this.traits,
    this.onExport,
    this.initialMode = SonographViewMode.live,
    this.initialPalette,
    this.focusClip,
  });

  /// Compares two timestamps purely by time of day (seconds since midnight).
  static int compareTimeOfDay(DateTime a, DateTime b, {bool ascending = true}) {
    final sa = a.hour * 3600 + a.minute * 60 + a.second;
    final sb = b.hour * 3600 + b.minute * 60 + b.second;
    final c = sa.compareTo(sb);
    if (c != 0) return ascending ? c : -c;
    final full = a.compareTo(b);
    return ascending ? full : -full;
  }

  /// Rarity rank helper (smaller = rarer) with BoCC5 conservation fallback.
  static double? rarityRankFor(String sci, {double? traitRarity}) {
    if (traitRarity != null) return traitRarity;
    return switch (boccStatusOf(sci)) {
      BoccStatus.red => 100.0,
      BoccStatus.amber => 200.0,
      null => null,
    };
  }

  /// Consistent centred frequency-band rect leaving top/bottom UI controls
  /// clear and preserving natural FFT proportions (~1:1 with 464 native bins on
  /// standard widths) without vertical squashing.
  static ({double top, double height}) sonographBandRect(
    double viewportWidth,
    double viewportHeight, {
    double bottomReserve = 52.0,
  }) {
    final availH = math.max(0.0, viewportHeight - bottomReserve);
    final bandH = math.min((viewportWidth * 0.36).clamp(400.0, 520.0), availH);
    final centeredBottom = (viewportHeight + bandH) * 0.5;
    final bottom = math.min(viewportHeight - bottomReserve, centeredBottom);
    final top = math.max(0.0, bottom - bandH);
    return (top: top, height: bandH);
  }

  /// Fixed centre-left horizontal playhead position for Replay mode (clear of
  /// the left kHz labels while keeping the upcoming timeline visible ahead).
  static double replayPlayheadX(double viewportWidth) =>
      (viewportWidth * 0.35).clamp(110.0, 520.0);

  /// Maps a Replay horizontal scroll offset (relative to the fixed playhead)
  /// to the clip index and normalised position `[0.0, 0.995]` underneath it.
  static ({int index, double fraction}) clipAtReplayOffset(
    List<double> clipWidths,
    List<double> gapWidths,
    double offset,
  ) {
    if (clipWidths.isEmpty) return (index: 0, fraction: 0.0);
    if (offset <= 0) return (index: 0, fraction: 0.0);
    var cursor = 0.0;
    for (var i = 0; i < clipWidths.length; i++) {
      if (i > 0 && i - 1 < gapWidths.length) {
        cursor += gapWidths[i - 1];
        if (offset < cursor) return (index: i, fraction: 0.0);
      }
      final w = clipWidths[i];
      if (offset < cursor + w || i == clipWidths.length - 1) {
        final frac = w > 0 ? ((offset - cursor) / w).clamp(0.0, 0.995).toDouble() : 0.0;
        return (index: i, fraction: frac);
      }
      cursor += w;
    }
    return (index: clipWidths.length - 1, fraction: 0.995);
  }

  /// Hardware-locked clip position interpolation bounded by [maxExtrapolation].
  static Duration interpolateClipPosition({
    required Duration anchor,
    required DateTime? anchorAt,
    required DateTime now,
    required Duration duration,
    required bool playing,
    required bool clockMoving,
    Duration maxExtrapolation = const Duration(milliseconds: 120),
  }) {
    Duration clampDur(Duration d) {
      if (d < Duration.zero) return Duration.zero;
      if (duration > Duration.zero && d > duration) return duration;
      return d;
    }

    if (!playing || !clockMoving || anchorAt == null) {
      return clampDur(anchor);
    }
    var elapsed = now.difference(anchorAt);
    if (elapsed < Duration.zero) elapsed = Duration.zero;
    if (elapsed > maxExtrapolation) elapsed = maxExtrapolation;
    return clampDur(anchor + elapsed);
  }

  /// Precomputes exact horizontal start offsets and total content width for
  /// Replay clips relative to `playheadX`.
  static ({List<double> offsets, List<double> widths, List<double> gaps, double contentWidth})
      computeReplayLayout({
    required List<double> clipWidths,
    required List<double> gapWidths,
  }) {
    final offsets = List<double>.filled(clipWidths.length, 0.0);
    var cursor = 0.0;
    for (var i = 0; i < clipWidths.length; i++) {
      if (i > 0 && i - 1 < gapWidths.length) {
        cursor += gapWidths[i - 1];
      }
      offsets[i] = cursor;
      cursor += clipWidths[i];
    }
    return (
      offsets: offsets,
      widths: List<double>.of(clipWidths, growable: false),
      gaps: List<double>.of(gapWidths, growable: false),
      contentWidth: cursor,
    );
  }

  /// Binary-searches [offsets]/[widths] for the inclusive `(first, last)` clip
  /// indices intersecting `[scrollOffset - overscan, scrollOffset + viewportWidth + overscan]`.
  static (int, int) visibleReplayClipRange({
    required List<double> offsets,
    required List<double> widths,
    required double playheadX,
    required double scrollOffset,
    required double viewportWidth,
    double overscan = 400.0,
  }) {
    if (offsets.isEmpty || offsets.length != widths.length) return (-1, -1);
    final minX = scrollOffset - overscan;
    final maxX = scrollOffset + viewportWidth + overscan;

    // First index where right edge (playheadX + offsets[i] + widths[i]) >= minX.
    var lo = 0;
    var hi = offsets.length - 1;
    var first = offsets.length;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      final right = playheadX + offsets[mid] + widths[mid];
      if (right >= minX) {
        first = mid;
        hi = mid - 1;
      } else {
        lo = mid + 1;
      }
    }
    if (first >= offsets.length) return (-1, -1);

    // Last index where left edge (playheadX + offsets[i]) <= maxX.
    lo = first;
    hi = offsets.length - 1;
    var last = first - 1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      final left = playheadX + offsets[mid];
      if (left <= maxX) {
        last = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    if (last < first) return (-1, -1);
    return (first, last);
  }

  /// Reconciles hardware audio clock samples with the running visual clock
  /// without ever snapping backwards on minor negative channel jitter.
  static ({
    Duration anchor,
    DateTime? anchorAt,
    bool clockMoving,
    Duration lastHardwarePos,
    DateTime? lastAdvanceAt,
    bool changed,
  }) reconcileClockAnchor({
    required Duration visualPos,
    required Duration hardwarePos,
    required Duration? prevHardwarePos,
    required DateTime now,
    required DateTime? lastAdvanceAt,
    required Duration duration,
    required bool playing,
    Duration maxSnapThreshold = const Duration(milliseconds: 120),
    Duration stallThreshold = const Duration(milliseconds: 200),
  }) {
    Duration clampDur(Duration d) {
      if (d < Duration.zero) return Duration.zero;
      if (duration > Duration.zero && d > duration) return duration;
      return d;
    }

    final hw = clampDur(hardwarePos);
    if (!playing) {
      return (
        anchor: hw,
        anchorAt: null,
        clockMoving: false,
        lastHardwarePos: hw,
        lastAdvanceAt: null,
        changed: true,
      );
    }

    if (prevHardwarePos != null && hw == prevHardwarePos) {
      if (lastAdvanceAt == null || now.difference(lastAdvanceAt) > stallThreshold) {
        return (
          anchor: hw,
          anchorAt: null,
          clockMoving: false,
          lastHardwarePos: hw,
          lastAdvanceAt: lastAdvanceAt,
          changed: true,
        );
      }
      return (
        anchor: clampDur(visualPos),
        anchorAt: null,
        clockMoving: true,
        lastHardwarePos: hw,
        lastAdvanceAt: lastAdvanceAt,
        changed: false,
      );
    }

    final vis = clampDur(visualPos);
    final drift = hw - vis;
    if (drift.abs() > maxSnapThreshold || drift >= Duration.zero) {
      return (
        anchor: hw,
        anchorAt: now,
        clockMoving: true,
        lastHardwarePos: hw,
        lastAdvanceAt: now,
        changed: true,
      );
    }
    // Visual clock is slightly ahead (< maxSnapThreshold): hold anchor at
    // visualPos and shift anchorAt forward so visual freezes smoothly until
    // hardware audio catches up, preventing any backwards twitch.
    return (
      anchor: vis,
      anchorAt: now.add(-drift),
      clockMoving: true,
      lastHardwarePos: hw,
      lastAdvanceAt: now,
      changed: true,
    );
  }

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

  /// Optional ecological export callback surfaced inside the share menu.
  final Future<void> Function(BuildContext context)? onExport;

  /// Optional cut-out plate art lookup to display bird thumbnails above labels.
  final PlateArt? Function(String sci)? artOf;

  /// Optional species traits lookup used for taxonomic/rarity filtering & sorting.
  final SpeciesTraits? traits;

  final SonographViewMode initialMode;

  /// Initial colour palette (defaults to [SonographPalette.dark]).
  final SonographPalette? initialPalette;

  /// Optional single-detection focus from a BirdCard detection row.
  final SonographFocusClip? focusClip;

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

  late SonographViewMode _mode =
      (widget.feed != null || widget.focusClip != null) ? SonographViewMode.replay : widget.initialMode;

  // Remote station state (when opened from a remote BirdNET-Go / BirdWeather station).
  bool _switchedToLocal = false;
  bool get _limitPerSpecies => app.settings.sonographLimitPerSpecies;
  bool _remoteLoading = false;
  String? _remoteError;
  DateTime? _seenRemoteDay;
  String? _seenRemoteScope;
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

  static const double _birdArtSize = 96.0;
  bool _showBirdArt = false;
  bool _filterOpen = false;
  String _sortKey = 'recent';
  bool _sortAsc = true;
  String _searchQuery = '';
  final Set<String> _selectedTagIds = {};
  bool get _hasActiveFilter =>
      _selectedTagIds.isNotEmpty ||
      _searchQuery.trim().isNotEmpty ||
      _sortKey != 'recent' ||
      !_sortAsc;
  late SonographPalette _palette = widget.initialPalette ?? SonographPalette.dark;
  bool get _darkMode => _palette.isDark;
  Color get _bg => _palette.background;
  Color get _fg => _palette.isDark ? paper : ink;

  // Branded PNG screenshot capture & share/save feedback.
  final GlobalKey _shotKey = GlobalKey();
  final GlobalKey _shareBtnKey = GlobalKey();
  String? _toast;
  Timer? _toastTimer;

  // Replay mode: horizontal scrollable session visual history + LRU decoded clips.
  final ScrollController _replayScroll = ScrollController();
  final ValueNotifier<(int, int)> _visibleRangeNotifier = ValueNotifier((-1, -1));
  List<double> _replayOffsets = const [];
  List<double> _replayWidths = const [];
  double _replayPlayheadX = 280.0;
  bool _visibleRangeScheduled = false;
  double _lastReplayViewportWidth = 800;
  bool _programmaticReplayScroll = false;
  bool _userScrubbing = false;
  Timer? _scrubSettleTimer;
  final LinkedHashMap<String, _DecodedClip> _clipCache = LinkedHashMap<String, _DecodedClip>();
  final Map<String, Duration> _clipDurations = {};
  final Set<String> _decodingKeys = <String>{};
  final Set<String> _failedKeys = <String>{};

  // Dual pre-buffered players locked to hardware audio position.
  final List<AudioPlayer?> _players = [null, null];
  final List<StreamSubscription<dynamic>> _playerSubs = [];
  int _playSeq = 0;
  int _resolveSeq = 0;
  bool _playerBusy = false;
  bool _clipHasWindow = false;
  Timer? _posPollTimer;
  bool _pollingPos = false;
  Duration? _lastHardwarePos;
  DateTime? _lastHardwareAdvanceAt;
  bool _hardwareClockMoving = false;
  Duration? _pendingSeekTarget;
  DateTime? _pendingSeekAt;
  int _activeSlot = 0;
  String? _preloadedKey;
  bool _advancing = false;
  String? _playingClipKey;
  bool _clipPlaying = false;
  Duration _clipPos = Duration.zero;
  Duration _clipPosAnchor = Duration.zero;
  DateTime? _clipPosAnchorAt;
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
    widget.traits?.addListener(_onChanged);
    _replayScroll.addListener(_onReplayScrollChanged);
    if (_isRemote) {
      unawaited(_loadRemoteDay());
    }
    if (widget.focusClip != null) {
      final clips = _replayClips();
      if (clips.isNotEmpty) {
        _ensureClipDecoded(clips.first);
      }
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
    widget.traits?.removeListener(_onChanged);
    _http.close(force: true);
    _ticker.dispose();
    _texture.dispose();
    _replayScroll.removeListener(_onReplayScrollChanged);
    _replayScroll.dispose();
    _visibleRangeNotifier.dispose();
    for (final c in _clipCache.values) {
      c.image.dispose();
    }
    _clipCache.clear();
    _posPollTimer?.cancel();
    _scrubSettleTimer?.cancel();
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
    final d = feed.hourWindow?.$2 ?? feed.day ?? DateTime.now();
    return DateTime(d.year, d.month, d.day);
  }

  String _remoteScopeOf(StationFeed feed) =>
      feed.hourWindow != null ? 'hour:${feed.hourEnd?.millisecondsSinceEpoch ?? 'live'}' : ymd(_remoteDayOf(feed));

  void _resetReplayPlayback() {
    _playSeq++;
    _posPollTimer?.cancel();
    _scrubSettleTimer?.cancel();
    _userScrubbing = false;
    _playerBusy = false;
    _clipHasWindow = false;
    _pollingPos = false;
    _lastHardwarePos = null;
    _lastHardwareAdvanceAt = null;
    _hardwareClockMoving = false;
    _pendingSeekTarget = null;
    _pendingSeekAt = null;
    unawaited(_players[_activeSlot]?.stop());
    unawaited(_players[1 - _activeSlot]?.stop());
    _playingClipKey = null;
    _preloadedKey = null;
    _clipPlaying = false;
    _clipPos = Duration.zero;
    _clipPosAnchor = Duration.zero;
    _clipPosAnchorAt = null;
    _clipDur = Duration.zero;
    _clipStartOffset = Duration.zero;
    _syncTicker();
    _jumpReplayScroll(0);
  }

  void _onFeedChanged() {
    final feed = _activeFeed;
    if (feed == null || _disposed) return;
    final day = _remoteDayOf(feed);
    final scope = _remoteScopeOf(feed);
    if (_seenRemoteScope != scope) {
      final changed = _seenRemoteScope != null;
      _resetReplayPlayback();
      unawaited(_loadRemoteDay());
      if (changed) {
        final now = DateTime.now();
        final isToday = day.year == now.year && day.month == now.month && day.day == now.day;
        _showToast('Sonograph: ${feed.hourWindow != null ? feed.dates : (isToday ? 'Today' : dayWords(day))}');
      }
    } else if (feed.hourWindow != null && feed.hourEnd == null && !feed.loading && feed.dayCalls != null) {
      _remoteCalls = feed.dayCalls!;
      _invalidateDerivedLists();
      if (mounted) setState(() {});
    } else if (mounted) {
      setState(() {});
    }
  }

  Future<void> _loadRemoteDay() async {
    final feed = _activeFeed;
    if (feed == null) return;
    final day = _remoteDayOf(feed);
    _seenRemoteScope = _remoteScopeOf(feed);
    _seenRemoteDay = day;
    final run = ++_remoteLoadRun;
    if (mounted) {
      setState(() {
        _remoteLoading = true;
        _remoteError = null;
      });
    }
    try {
      final hw = feed.hourWindow;
      List<StationCall>? calls;
      if (hw != null) {
        calls = await feed.callsInHourWindow(hw.$1, hw.$2);
      } else {
        final now = DateTime.now();
        final isToday = day.year == now.year && day.month == now.month && day.day == now.day;
        if (!isToday && feed.archive != null) {
          calls = await feed.archive!.callsOn(day);
        }
        calls ??= await feed.callsOn(day);
      }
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

  /// All non-ignored clips in the current session / remote day prior to tag/search/2x filters.
  List<_ReplayClip> _allEligibleReplayClips() {
    final focus = widget.focusClip;
    if (focus != null) {
      return [
        _ReplayClip(
          key: focus.key,
          sci: focus.sci,
          common: focus.common,
          at: focus.at,
          confidence: focus.confidence,
          localDetection: focus.detection,
          directFile: focus.audioFile,
          directUrl: focus.audioUrl,
          directWindow: focus.clipWindow,
        ),
      ];
    }
    if (_isRemote) {
      final picked = selectRemoteSonographCalls(
        _remoteCalls,
        maxPerSpecies: null,
        isIgnored: app.settings.isIgnoredSpecies,
      );
      final dayKey = _seenRemoteDay != null ? ymd(_seenRemoteDay!) : '';
      final stationId = _activeFeed?.station.id ?? 'remote';
      return [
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
    }
    final dets = [
      for (final d in _currentDetections())
        if (d.hasClip && !app.settings.isIgnoredSpecies(d.common, d.sci)) d,
    ]..sort((a, b) => a.at.compareTo(b.at));
    return [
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

  Map<String, int> _speciesCountsOf(List<_ReplayClip> clips) {
    final counts = <String, int>{};
    for (final c in clips) {
      counts[c.sci] = (counts[c.sci] ?? 0) + 1;
    }
    return counts;
  }

  Map<String, double> _meanActiveHoursOf(List<_ReplayClip> clips) {
    final sums = <String, double>{};
    final counts = <String, int>{};
    for (final c in clips) {
      final h = c.at.hour + c.at.minute / 60.0;
      sums[c.sci] = (sums[c.sci] ?? 0.0) + h;
      counts[c.sci] = (counts[c.sci] ?? 0) + 1;
    }
    return {
      for (final e in sums.entries) e.key: e.value / counts[e.key]!,
    };
  }

  List<BirdTag> _availableReplayTags(
    List<_ReplayClip> eligible, {
    required Set<String> heardSet,
    required Map<String, double> meanHours,
  }) {
    final present = <String>{'starred', ..._selectedTagIds};
    final seenSci = <String>{};
    for (final c in eligible) {
      if (!seenSci.add(c.sci)) continue;
      for (final t in tagsForSpecies(
        sci: c.sci,
        common: c.common,
        trait: widget.traits?.of(c.sci),
        likelihoodToday: app.geo.likelihoodToday(c.sci),
        heardByMe: heardSet.contains(c.sci),
        meanActiveHour: meanHours[c.sci],
        starred: app.settings.isStarred(c.sci),
      )) {
        present.add(t.id);
      }
    }
    return [for (final t in allBirdTags) if (present.contains(t.id)) t];
  }

  /// Clips shown in Replay mode, filtered and sorted according to active controls.
  List<_ReplayClip> _replayClips() {
    final cached = _cachedReplayClips;
    if (cached != null) return cached;
    final focus = widget.focusClip;
    if (focus != null) {
      final single = _allEligibleReplayClips();
      _cachedReplayClips = single;
      return single;
    }

    final eligible = _allEligibleReplayClips();
    Iterable<_ReplayClip> out = eligible;
    final counts = _speciesCountsOf(eligible);
    final meanHours = _meanActiveHoursOf(eligible);
    final heardSet = {
      for (final d in app.store.all)
        if (!app.settings.isIgnoredSpecies(d.common, d.sci)) d.sci,
    };

    if (_selectedTagIds.isNotEmpty) {
      out = out.where((c) => speciesMatchesTags(
            tagIds: _selectedTagIds,
            sci: c.sci,
            common: c.common,
            trait: widget.traits?.of(c.sci),
            likelihoodToday: app.geo.likelihoodToday(c.sci),
            heardByMe: heardSet.contains(c.sci),
            meanActiveHour: meanHours[c.sci],
            starred: app.settings.isStarred(c.sci),
          ));
    }

    final q = _searchQuery.trim().toLowerCase();
    if (q.isNotEmpty) {
      final terms = q.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
      if (terms.isNotEmpty) {
        out = out.where((c) {
          final t = widget.traits?.of(c.sci);
          final haystack = [
            c.common,
            c.sci,
            t?.family ?? '',
            t?.order ?? '',
            t?.region ?? '',
            artistOfPlate(widget.artOf?.call(c.sci)),
          ].join(' ').toLowerCase();
          return terms.every(haystack.contains);
        });
      }
    }

    final filtered = selectTopSonographClips(
      out.toList(),
      sciOf: (c) => c.sci,
      confidenceOf: (c) => c.confidence,
      atOf: (c) => c.at,
      maxPerSpecies: _limitPerSpecies ? 2 : null,
    );

    final list = _sortReplayClips(filtered, counts: counts);
    _cachedReplayClips = list;
    return list;
  }

  List<_ReplayClip> _sortReplayClips(
    List<_ReplayClip> clips, {
    required Map<String, int> counts,
  }) {
    final out = List<_ReplayClip>.of(clips);
    final dir = _sortAsc ? 1 : -1;
    final traits = widget.traits;

    int cmpOptNum(double? a, double? b, _ReplayClip ca, _ReplayClip cb) {
      if (a == null && b == null) return ca.at.compareTo(cb.at);
      if (a == null) return 1;
      if (b == null) return -1;
      final c = a.compareTo(b);
      return c != 0 ? c * dir : ca.at.compareTo(cb.at);
    }

    int cmpOptStr(String? a, String? b, _ReplayClip ca, _ReplayClip cb) {
      final aa = (a ?? '').trim().toLowerCase();
      final bb = (b ?? '').trim().toLowerCase();
      if (aa.isEmpty && bb.isEmpty) return ca.at.compareTo(cb.at);
      if (aa.isEmpty) return 1;
      if (bb.isEmpty) return -1;
      final c = aa.compareTo(bb);
      return c != 0 ? c * dir : ca.at.compareTo(cb.at);
    }

    switch (_sortKey) {
      case 'recent':
        out.sort((a, b) => a.at.compareTo(b.at) * dir);
      case 'active':
        out.sort((a, b) => FullScreenSonograph.compareTimeOfDay(a.at, b.at, ascending: _sortAsc));
      case 'name':
        out.sort((a, b) {
          final c = a.common.toLowerCase().compareTo(b.common.toLowerCase()) * dir;
          return c != 0 ? c : a.at.compareTo(b.at);
        });
      case 'calls':
      case 'visits':
        out.sort((a, b) {
          final c = ((counts[a.sci] ?? 0).compareTo(counts[b.sci] ?? 0)) * dir;
          if (c != 0) return c;
          final sc = a.sci.compareTo(b.sci);
          return sc != 0 ? sc : a.at.compareTo(b.at);
        });
      case 'family':
        traits?.wantGbif(out.map((c) => c.sci));
        out.sort((a, b) {
          final ka = traits?.of(a.sci)?.taxonomicKey(a.sci) ?? 'zzz|zzz|${a.sci.toLowerCase()}';
          final kb = traits?.of(b.sci)?.taxonomicKey(b.sci) ?? 'zzz|zzz|${b.sci.toLowerCase()}';
          final c = ka.compareTo(kb) * dir;
          return c != 0 ? c : a.at.compareTo(b.at);
        });
      case 'rare':
        traits?.wantRarity(out.map((c) => c.sci));
        out.sort((a, b) => cmpOptNum(
              FullScreenSonograph.rarityRankFor(a.sci, traitRarity: traits?.of(a.sci)?.rarityScore),
              FullScreenSonograph.rarityRankFor(b.sci, traitRarity: traits?.of(b.sci)?.rarityScore),
              a,
              b,
            ));
      case 'weight':
        traits?.wantWikidata(out.map((c) => c.sci));
        out.sort((a, b) => cmpOptNum(
              traits?.of(a.sci)?.massGrams,
              traits?.of(b.sci)?.massGrams,
              a,
              b,
            ));
      case 'wingspan':
        traits?.wantWikidata(out.map((c) => c.sci));
        out.sort((a, b) => cmpOptNum(
              traits?.of(a.sci)?.wingspanCm,
              traits?.of(b.sci)?.wingspanCm,
              a,
              b,
            ));
      case 'region':
        traits?.wantWikidata(out.map((c) => c.sci));
        out.sort((a, b) => cmpOptStr(
              traits?.of(a.sci)?.region,
              traits?.of(b.sci)?.region,
              a,
              b,
            ));
      case 'artist':
        out.sort((a, b) => cmpOptStr(
              artistOfPlate(widget.artOf?.call(a.sci)),
              artistOfPlate(widget.artOf?.call(b.sci)),
              a,
              b,
            ));
      default:
        out.sort((a, b) => a.at.compareTo(b.at));
    }
    return out;
  }

  void _reconcileReplayAfterFilterChange() {
    final nextClips = _replayClips();
    if (_playingClipKey != null && !nextClips.any((c) => c.key == _playingClipKey)) {
      _resetReplayPlayback();
      if (mounted) setState(() {});
      return;
    }
    if (_clipPlaying) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncReplayScrollToPlayhead());
    } else if (_replayScroll.hasClients) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _updateVisibleReplayRange());
    }
  }

  void _updateFilter(VoidCallback fn) {
    setState(() {
      fn();
      _invalidateDerivedLists();
    });
    _reconcileReplayAfterFilterChange();
  }

  void _selectSort(String key) {
    final opt = speciesSortOptions.firstWhere(
      (o) => o.key == key,
      orElse: () => speciesSortOptions.first,
    );
    _updateFilter(() {
      _sortKey = opt.key;
      _sortAsc = opt.defaultAsc;
    });
  }

  void _flipSort() => _updateFilter(() => _sortAsc = !_sortAsc);

  void _toggleFilterPreset(FilterPreset preset) {
    final active = _sortKey == preset.sortKey &&
        _sortAsc == preset.ascending &&
        _selectedTagIds.length == preset.tagIds.length &&
        _selectedTagIds.containsAll(preset.tagIds);
    _updateFilter(() {
      if (active) {
        _selectedTagIds.clear();
        _sortKey = 'recent';
        _sortAsc = true;
      } else {
        _sortKey = preset.sortKey;
        _sortAsc = preset.ascending;
        _selectedTagIds
          ..clear()
          ..addAll(preset.tagIds);
      }
    });
  }

  void _resetFilters() {
    _updateFilter(() {
      _selectedTagIds.clear();
      _searchQuery = '';
      _sortKey = 'recent';
      _sortAsc = true;
      _filterOpen = false;
    });
    _showToast('Filter: Reset');
  }

  void _onStoreChanged() {
    _invalidateDerivedLists();
    final curSes = app.store.selected;
    final curSesUuid = curSes?.uuid;
    if (curSesUuid != _seenSessionUuid) {
      final changed = _seenSessionUuid != null && curSes != null;
      _seenSessionUuid = curSesUuid;
      _resetReplayPlayback();
      _seenDetectionCount = _currentDetections().length;
      if (changed) {
        _showToast('Sonograph: ${dayMonth(curSes.start)}');
      } else if (mounted) {
        setState(() {});
      }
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
    final activeLive = app.engine.running && _mode == SonographViewMode.live;
    final activeReplay = _mode == SonographViewMode.replay && _clipPlaying;
    if ((activeLive || activeReplay) && !_ticker.isActive) {
      _last = Duration.zero;
      _head = _trace.sonographCount.toDouble();
      _ticker.start();
    } else if (!activeLive && !activeReplay && _ticker.isActive) {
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
      if (t - _painted < const Duration(milliseconds: 15)) return;
      _painted = t;
      setState(() {});
    } else if (_mode == SonographViewMode.replay && _clipPlaying) {
      _syncReplayScrollToPlayhead();
    } else {
      _ticker.stop();
      setState(() {});
    }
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
      _showToast('Sonograph: Recording');
    } else {
      _showToast('Sonograph: Live');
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
    if (_mode == SonographViewMode.replay) {
      _playSeq++;
      _posPollTimer?.cancel();
      if (_clipPlaying) {
        _clipPos = _smoothClipPos();
      }
      _clipPosAnchor = _clipPos;
      _clipPosAnchorAt = null;
      _hardwareClockMoving = false;
      _clipPlaying = false;
      unawaited(_players[_activeSlot]?.stop());
      unawaited(_players[1 - _activeSlot]?.stop());
    }
    setState(() => _mode = next);
    _syncTicker();
    _showToast(next == SonographViewMode.live ? 'Sonograph: Live' : 'Sonograph: Historic playback');
  }

  Duration? _knownDurationFor(_ReplayClip clip) {
    final cached = _clipCache[clip.key]?.duration;
    if (cached != null && cached > Duration.zero) return cached;
    final stored = _clipDurations[clip.key];
    if (stored != null && stored > Duration.zero) return stored;
    final win = clip.clipWindow;
    if (win != null && win.$2 > win.$1) {
      return Duration(milliseconds: ((win.$2 - win.$1) * 1000).round());
    }
    return null;
  }

  double _segWidthFor(_ReplayClip clip) {
    final dur = _knownDurationFor(clip);
    return dur != null
        ? (dur.inMilliseconds / 1000.0 * _pxPerSec).clamp(240.0, 900.0).toDouble()
        : 300.0;
  }

  double _gapWidth(Duration gap) => 0.0;

  double _clipWidthFor(_ReplayClip clip, {required double viewportWidth}) {
    final seg = _segWidthFor(clip);
    if (widget.focusClip != null) {
      final avail = math.max(0.0, viewportWidth - FullScreenSonograph.replayPlayheadX(viewportWidth));
      return math.max(avail, seg);
    }
    return seg;
  }

  double _contentOffsetOfClip(
    List<_ReplayClip> clips,
    int index, {
    required double viewportWidth,
  }) {
    var x = 0.0;
    for (var i = 0; i < index && i < clips.length; i++) {
      if (i > 0) {
        x += _gapWidth(clips[i].at.difference(clips[i - 1].at));
      }
      x += _clipWidthFor(clips[i], viewportWidth: viewportWidth);
    }
    if (index > 0 && index < clips.length) {
      x += _gapWidth(clips[index].at.difference(clips[index - 1].at));
    }
    return x;
  }

  void _jumpReplayScroll(double offset) {
    if (!_replayScroll.hasClients) return;
    final pos = _replayScroll.position;
    final clamped = offset.clamp(pos.minScrollExtent, pos.maxScrollExtent).toDouble();
    if ((pos.pixels - clamped).abs() < 0.25) return;
    _programmaticReplayScroll = true;
    try {
      _replayScroll.jumpTo(clamped);
    } finally {
      _programmaticReplayScroll = false;
    }
  }

  ({int index, double fraction})? _currentPlayheadTarget(List<_ReplayClip> clips) {
    if (clips.isEmpty || !_replayScroll.hasClients) return null;
    final w = _lastReplayViewportWidth;
    final widths = [for (final c in clips) _clipWidthFor(c, viewportWidth: w)];
    final gaps = [
      for (var i = 1; i < clips.length; i++)
        _gapWidth(clips[i].at.difference(clips[i - 1].at)),
    ];
    return FullScreenSonograph.clipAtReplayOffset(widths, gaps, _replayScroll.position.pixels);
  }

  void _scheduleScrubSettle() {
    _scrubSettleTimer?.cancel();
    _scrubSettleTimer = Timer(const Duration(milliseconds: 160), _finishReplayScrub);
  }

  void _finishReplayScrub() {
    _scrubSettleTimer?.cancel();
    if (_disposed || !mounted) return;
    setState(() => _userScrubbing = false);
    if (_clipPlaying) {
      final clips = _replayClips();
      final hit = _currentPlayheadTarget(clips);
      if (hit != null && hit.index >= 0 && hit.index < clips.length) {
        unawaited(_playOrSeekClip(clips[hit.index], seekFraction: hit.fraction));
      }
    }
  }

  void _scrubReplayBy(double deltaPx) {
    if (!_replayScroll.hasClients) return;
    _userScrubbing = true;
    final pos = _replayScroll.position;
    _jumpReplayScroll(pos.pixels + deltaPx);
    _scheduleScrubSettle();
  }

  void _scrubReplayTo(double offset) {
    if (!_replayScroll.hasClients) return;
    _userScrubbing = true;
    _jumpReplayScroll(offset);
    _scheduleScrubSettle();
  }

  void _onReplayScrollChanged() {
    if (_disposed || !mounted) return;
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      if (_visibleRangeScheduled) return;
      _visibleRangeScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _visibleRangeScheduled = false;
        _updateVisibleReplayRange();
      });
      return;
    }
    _updateVisibleReplayRange();
  }

  void _updateVisibleReplayRange() {
    if (_disposed || !mounted || !_replayScroll.hasClients || _replayOffsets.isEmpty) return;
    final next = FullScreenSonograph.visibleReplayClipRange(
      offsets: _replayOffsets,
      widths: _replayWidths,
      playheadX: _replayPlayheadX,
      scrollOffset: _replayScroll.position.pixels,
      viewportWidth: _lastReplayViewportWidth,
    );
    if (next != _visibleRangeNotifier.value) {
      _visibleRangeNotifier.value = next;
    }
  }

  Duration _smoothClipPos() => FullScreenSonograph.interpolateClipPosition(
        anchor: _clipPosAnchor,
        anchorAt: _clipPosAnchorAt,
        now: DateTime.now(),
        duration: _clipDur,
        playing: _clipPlaying,
        clockMoving: _hardwareClockMoving,
      );

  void _syncReplayScrollToPlayhead() {
    if (_disposed || _userScrubbing || !_replayScroll.hasClients || _playingClipKey == null) return;
    final clips = _replayClips();
    final curIdx = clips.indexWhere((c) => c.key == _playingClipKey);
    if (curIdx < 0) return;
    final det = clips[curIdx];
    final known = _knownDurationFor(det);
    final totalDurMs = _clipDur.inMilliseconds > 0
        ? _clipDur.inMilliseconds
        : (known?.inMilliseconds ?? 0);
    final progress = totalDurMs > 0
        ? (_smoothClipPos().inMilliseconds / totalDurMs).clamp(0.0, 1.0).toDouble()
        : 0.0;
    final w = _lastReplayViewportWidth;
    final segWidth = _clipWidthFor(det, viewportWidth: w);
    final offset = _contentOffsetOfClip(clips, curIdx, viewportWidth: w) + progress * segWidth;
    _jumpReplayScroll(offset);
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
      if (_mode == SonographViewMode.live) {
        _showToast('Sonograph: Live');
      }
    } else {
      if (_isRemote || _mode != SonographViewMode.live) {
        _switchToLocalLive(startRecording: true);
      } else {
        unawaited(app.engine.start());
        _showToast('Sonograph: Recording');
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
    if (ct.contains('ogg') || ct.contains('opus')) return '.ogg';
    if (ct.contains('mpeg') || ct.contains('mp3')) return '.mp3';
    if (ct.contains('mp4') || ct.contains('m4a') || ct.contains('aac')) return '.m4a';
    if (bytes.length >= 4) {
      if (bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46) return '.wav'; // RIFF
      if (bytes[0] == 0x66 && bytes[1] == 0x4C && bytes[2] == 0x61 && bytes[3] == 0x43) return '.flac'; // fLaC
      if (bytes[0] == 0x4F && bytes[1] == 0x67 && bytes[2] == 0x67 && bytes[3] == 0x53) return '.ogg'; // OggS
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
    for (final ext in const ['.wav', '.mp3', '.flac', '.m4a', '.aac', '.ogg', '.opus']) {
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
      final req = await _http.getUrl(uri).timeout(const Duration(seconds: 12));
      final res = await req.close().timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) {
        await res.drain<void>().catchError((_) {});
        return null;
      }
      final bb = BytesBuilder(copy: false);
      const maxBytes = 40 * 1024 * 1024; // 40 MB cap
      await for (final chunk in res.timeout(const Duration(seconds: 15))) {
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

  Future<File?> _awaitLocalFile(File f) async {
    if (await f.exists()) return f;
    if (PlateShare.supported) {
      unawaited(PlateShare.icloudStartDownload(f.path));
      for (var i = 0; i < 12; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        if (_disposed) return null;
        if (await f.exists()) return f;
      }
    }
    return null;
  }

  Future<File?> _resolveClipFile(_ReplayClip clip) async {
    final directFile = clip.directFile;
    if (directFile != null) {
      final resolved = await _awaitLocalFile(directFile);
      if (resolved != null) return resolved;
    }
    final det = clip.localDetection;
    if (det != null) {
      final primary = app.store.clipFileOf(det);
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
      final resolved = await _awaitLocalFile(primary);
      if (resolved != null) return resolved;
    }
    final url = clip.directUrl ?? clip.remoteCall?.audioUrl;
    if (url == null || url.isEmpty) return null;
    return _downloadRemoteAudio(url);
  }

  void _ensureClipDecoded(_ReplayClip clip) {
    final key = clip.key;
    final cached = _clipCache[key];
    if (cached != null) {
      _clipCache.remove(key);
      _clipCache[key] = cached;
      if (cached.palette != _palette && !_decodingKeys.contains(key)) {
        _decodingKeys.add(key);
        unawaited(_recolorClipEntry(key, cached));
      }
      return;
    }
    if (_decodingKeys.contains(key) || _failedKeys.contains(key) || _disposed) return;
    _decodingKeys.add(key);
    unawaited(_decodeClip(clip));
  }

  Future<ui.Image> _encodeSpecImage(Uint8List spec, int cols, SonographPalette palette) async {
    const rows = ScribbleTrace.spectrumBins;
    final buf = Uint8List(cols * rows * 4);
    final words = buf.buffer.asUint32List();
    final lut = palette.rgbaLut(transparentZero: true);
    for (var y = 0; y < rows; y++) {
      final b = rows - 1 - y;
      final rowOff = y * cols;
      var src = b;
      for (var x = 0; x < cols; x++) {
        words[rowOff + x] = lut[spec[src]];
        src += rows;
      }
    }
    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(buf, cols, rows, ui.PixelFormat.rgba8888, completer.complete);
    return completer.future;
  }

  Future<void> _recolorClipEntry(String key, _DecodedClip existing) async {
    final targetPal = _palette;
    try {
      final img = await _encodeSpecImage(existing.spec, existing.cols, targetPal);
      if (_disposed || !mounted) {
        img.dispose();
        return;
      }
      final current = _clipCache[key];
      if (current != null && identical(current, existing)) {
        existing.image.dispose();
        _clipCache[key] = _DecodedClip(
          image: img,
          spec: existing.spec,
          cols: existing.cols,
          duration: existing.duration,
          palette: targetPal,
        );
        setState(() {});
      } else {
        img.dispose();
      }
    } catch (_) {
    } finally {
      _decodingKeys.remove(key);
    }
  }

  void _cyclePalette() {
    hapticTap();
    final next = _palette.next;
    final modeFlipped = next.isDark != _darkMode;
    setState(() {
      _palette = next;
      if (modeFlipped) _showBirdArt = !next.isDark;
    });
    _showToast('Sonograph: ${next.label}');
    for (final entry in _clipCache.entries.toList()) {
      if (entry.value.palette != next && !_decodingKeys.contains(entry.key)) {
        _decodingKeys.add(entry.key);
        unawaited(_recolorClipEntry(entry.key, entry.value));
      }
    }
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

      // Peak-normalise quiet field clips so faint bird calls render vividly
      // instead of disappearing under ScribbleTrace's fixed dB noise floor.
      var peak = 0.0;
      for (var i = 0; i < samples.length; i++) {
        final a = samples[i].abs();
        if (a > peak) peak = a;
      }
      if (peak > 1e-5 && peak < 0.65) {
        final gain = math.min(0.65 / peak, 32.0);
        final boosted = Float32List(samples.length);
        for (var i = 0; i < samples.length; i++) {
          boosted[i] = (samples[i] * gain).clamp(-1.0, 1.0);
        }
        samples = boosted;
      }

      final estCols = math.max(16, (samples.length / (rate * ScribbleTrace.sonographSliceMs / 1000)).ceil());
      final tmp = ScribbleTrace(capacity: 64, sonographCapacity: estCols + 32, sampleRate: rate);
      final startCol = tmp.sonographCount;
      tmp.add(samples);
      final produced = math.max(1, tmp.sonographCount - startCol);
      final spec = tmp.spectrumWindow(startCol, produced);

      final renderPal = _palette;
      final img = await _encodeSpecImage(spec, produced, renderPal);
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
      final decodedDur = Duration(milliseconds: (samples.length * 1000 / rate).round());
      _clipDurations[key] = decodedDur;
      _clipCache[key] = _DecodedClip(
        image: img,
        spec: spec,
        cols: produced,
        duration: decodedDur,
        palette: renderPal,
      );
      if (mounted) {
        setState(() {
          if (_playingClipKey == key && _clipDur == Duration.zero) {
            _clipDur = decodedDur;
          }
        });
        if (_clipPlaying) {
          WidgetsBinding.instance.addPostFrameCallback((_) => _syncReplayScrollToPlayhead());
        }
      }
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

  void _startPosPoller(int seq) {
    _posPollTimer?.cancel();
    _posPollTimer = Timer.periodic(const Duration(milliseconds: 80), (_) async {
      if (_disposed || !mounted || !_clipPlaying || _playerBusy || _userScrubbing || seq != _playSeq) return;
      if (_pollingPos) return;
      final slot = _activeSlot;
      final p = _players[slot];
      if (p == null) return;
      _pollingPos = true;
      try {
        final before = DateTime.now();
        final pos = await p.getCurrentPosition();
        final after = DateTime.now();
        if (pos != null) {
          final sampleTime = before.add(Duration(microseconds: after.difference(before).inMicroseconds ~/ 2));
          _onHardwarePosition(slot, pos, seq, sampleTime: sampleTime);
        }
      } catch (_) {
      } finally {
        _pollingPos = false;
      }
    });
  }

  void _onHardwarePosition(int slot, Duration pos, int seq, {DateTime? sampleTime}) {
    if (_disposed || !mounted || slot != _activeSlot || _playerBusy || seq != _playSeq) return;
    final now = DateTime.now();
    final rawRel = pos > _clipStartOffset ? pos - _clipStartOffset : Duration.zero;
    final hwPos = sampleTime != null && _clipPlaying
        ? rawRel + now.difference(sampleTime)
        : rawRel;

    final pending = _pendingSeekTarget;
    final pendingAt = _pendingSeekAt;
    if (pending != null && pendingAt != null) {
      final diff = (rawRel - pending).abs();
      if (diff > const Duration(milliseconds: 450) &&
          now.difference(pendingAt) < const Duration(milliseconds: 350)) {
        return;
      }
      _pendingSeekTarget = null;
      _pendingSeekAt = null;
      _lastHardwarePos = hwPos;
      _lastHardwareAdvanceAt = _clipPlaying ? now : null;
      _clipPos = hwPos;
      _clipPosAnchor = hwPos;
      _clipPosAnchorAt = _clipPlaying ? now : null;
      _hardwareClockMoving = _clipPlaying;
      if (_clipPlaying) {
        _syncReplayScrollToPlayhead();
      } else {
        setState(() {});
      }
      return;
    }

    if (_clipPlaying &&
        _clipHasWindow &&
        _clipDur > Duration.zero &&
        rawRel >= _clipDur - const Duration(milliseconds: 30)) {
      _clipPos = _clipDur;
      _clipPosAnchor = _clipDur;
      _clipPosAnchorAt = null;
      _hardwareClockMoving = false;
      _syncReplayScrollToPlayhead();
      _handoffToNext(fromSlot: slot);
      return;
    }

    if (_clipPlaying) {
      final prev = _lastHardwarePos;
      if (prev != null && hwPos < prev && (prev - hwPos) < const Duration(milliseconds: 250)) {
        return;
      }
      final res = FullScreenSonograph.reconcileClockAnchor(
        visualPos: _smoothClipPos(),
        hardwarePos: hwPos,
        prevHardwarePos: prev,
        now: now,
        lastAdvanceAt: _lastHardwareAdvanceAt,
        duration: _clipDur,
        playing: true,
      );
      if (res.changed) {
        _lastHardwarePos = res.lastHardwarePos;
        _lastHardwareAdvanceAt = res.lastAdvanceAt;
        _hardwareClockMoving = res.clockMoving;
        _clipPos = res.anchor;
        _clipPosAnchor = res.anchor;
        _clipPosAnchorAt = res.anchorAt;
      }
    } else {
      _hardwareClockMoving = false;
      _clipPos = rawRel;
      _clipPosAnchor = rawRel;
      _clipPosAnchorAt = null;
      setState(() {});
    }
  }

  AudioPlayer _ensureSlot(int slot) {
    final existing = _players[slot];
    if (existing != null) return existing;
    final p = AudioPlayer();
    _players[slot] = p;
    _playerSubs.add(p.onPositionChanged.listen((pos) {
      if (_posPollTimer?.isActive ?? false) return;
      _onHardwarePosition(slot, pos, _playSeq);
    }));
    _playerSubs.add(p.onDurationChanged.listen((dur) {
      if (!mounted || slot != _activeSlot || _playerBusy || dur <= Duration.zero) return;
      // Preserve sub-clip window duration for BirdWeather soundscapes.
      if (!_clipHasWindow) {
        final key = _playingClipKey;
        if (key != null) {
          _clipDurations.putIfAbsent(key, () => dur);
        }
        if (_clipDur == Duration.zero) {
          setState(() => _clipDur = dur);
        }
      }
    }));
    _playerSubs.add(p.onPlayerStateChanged.listen((st) {
      if (!mounted || slot != _activeSlot || _playerBusy) return;
      if (st == PlayerState.completed) {
        _handoffToNext(fromSlot: slot);
        return;
      }
      final playing = st == PlayerState.playing;
      if (playing) {
        setState(() => _clipPlaying = true);
        _syncTicker();
        _startPosPoller(_playSeq);
        _syncReplayScrollToPlayhead();
      } else {
        _posPollTimer?.cancel();
        _clipPos = _smoothClipPos();
        _clipPosAnchor = _clipPos;
        _clipPosAnchorAt = null;
        _hardwareClockMoving = false;
        setState(() => _clipPlaying = false);
        _syncTicker();
      }
    }));
    return p;
  }

  /// Pre-buffers the next chronological clip in the standby player so
  /// transitioning between adjacent clips has minimal decoder startup lag.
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
      await standby.setVolume(1.0);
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

  /// Advances to the next chronological clip when the current one finishes.
  void _handoffToNext({required int fromSlot}) {
    if (_advancing || _disposed || !mounted || _mode != SonographViewMode.replay) return;
    if (fromSlot != _activeSlot) return;
    _posPollTimer?.cancel();
    final clips = _replayClips();
    final idx = _playingClipKey == null ? -1 : clips.indexWhere((c) => c.key == _playingClipKey);
    if (idx < 0 || idx + 1 >= clips.length) {
      _playSeq++;
      unawaited(_players[_activeSlot]?.stop());
      unawaited(_players[1 - _activeSlot]?.stop());
      _clipPosAnchorAt = null;
      _hardwareClockMoving = false;
      setState(() {
        _clipPlaying = false;
        _clipPos = Duration.zero;
        _clipPosAnchor = Duration.zero;
      });
      _syncTicker();
      return;
    }

    _advancing = true;
    final next = clips[idx + 1];
    final nextSlot = 1 - _activeSlot;
    final preloadedReady = _preloadedKey == next.key && _players[nextSlot] != null;

    if (preloadedReady) {
      final seq = ++_playSeq;
      _posPollTimer?.cancel();
      _playerBusy = true;
      _hardwareClockMoving = false;
      _lastHardwarePos = Duration.zero;
      _lastHardwareAdvanceAt = null;
      _pendingSeekTarget = null;
      _pendingSeekAt = null;
      final oldPlayer = _players[_activeSlot];
      final nextPlayer = _players[nextSlot]!;
      final win = next.clipWindow;
      final nextStart = win != null ? Duration(milliseconds: (win.$1 * 1000).round()) : Duration.zero;
      final nextDur = _knownDurationFor(next) ?? Duration.zero;
      _activeSlot = nextSlot;
      _preloadedKey = null;
      _clipStartOffset = nextStart;
      _clipHasWindow = win != null;
      _clipPosAnchor = Duration.zero;
      _clipPosAnchorAt = null;
      setState(() {
        _playingClipKey = next.key;
        _clipPlaying = true;
        _clipPos = Duration.zero;
        _clipDur = nextDur;
      });
      _syncTicker();
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncReplayScrollToPlayhead());
      unawaited(() async {
        try {
          await oldPlayer?.stop();
          await nextPlayer.setVolume(1.0);
          await nextPlayer.resume();
          if (seq == _playSeq) _playerBusy = false;
          if (_disposed || !mounted || seq != _playSeq) return;
          if (!_clipHasWindow) {
            final actualDur = await nextPlayer.getDuration();
            if (_disposed || !mounted || seq != _playSeq) return;
            if (actualDur != null && actualDur > Duration.zero) {
              _clipDurations.putIfAbsent(next.key, () => actualDur);
              if (_clipDur == Duration.zero) {
                setState(() => _clipDur = actualDur);
              }
            }
          }
        } finally {
          if (seq == _playSeq) {
            _playerBusy = false;
            _advancing = false;
            if (!_disposed && mounted && _clipPlaying) {
              _startPosPoller(seq);
              unawaited(_preloadNextAfter(next.key));
            }
          } else {
            _advancing = false;
          }
        }
      }());
    } else {
      unawaited(_playOrSeekClip(next).whenComplete(() => _advancing = false));
    }
  }

  Future<void> _playOrSeekClip(_ReplayClip clip, {double? seekFraction}) async {
    if (widget.app.engine.running || widget.app.engine.starting) {
      _playSeq++;
      _posPollTimer?.cancel();
      _playerBusy = false;
      _hardwareClockMoving = false;
      _clipPosAnchorAt = null;
      await _players[_activeSlot]?.pause();
      await _players[1 - _activeSlot]?.stop();
      if (mounted) {
        setState(() => _clipPlaying = false);
        _syncTicker();
      }
      _showToast('Bird call playback is blocked until recording ends.');
      return;
    }
    final loadSeq = ++_resolveSeq;
    final playSeqBefore = _playSeq;
    final file = await _resolveClipFile(clip);
    if (_disposed || !mounted || loadSeq != _resolveSeq || playSeqBefore != _playSeq || file == null) {
      return;
    }
    if (widget.app.engine.running || widget.app.engine.starting) return;
    final seq = ++_playSeq;
    _posPollTimer?.cancel();
    final p = _ensureSlot(_activeSlot);
    final key = clip.key;
    final win = clip.clipWindow;
    final startOff = win != null ? Duration(milliseconds: (win.$1 * 1000).round()) : Duration.zero;
    final knownDur = _knownDurationFor(clip) ?? Duration.zero;

    if (_playingClipKey == key && _clipPlaying && seekFraction == null) {
      _playerBusy = true;
      try {
        _clipPos = _smoothClipPos();
        _clipPosAnchor = _clipPos;
        _clipPosAnchorAt = null;
        _hardwareClockMoving = false;
        await p.pause();
        await _players[1 - _activeSlot]?.stop();
      } finally {
        _playerBusy = false;
      }
      if (mounted) {
        setState(() => _clipPlaying = false);
        _syncTicker();
      }
      return;
    }

    Duration? relStart;
    if (seekFraction != null) {
      if (seekFraction <= 0.0) {
        relStart = Duration.zero;
      } else if (knownDur > Duration.zero) {
        relStart = Duration(milliseconds: (knownDur.inMilliseconds * seekFraction.clamp(0.0, 1.0)).round());
      }
    }

    if (_playingClipKey == key && _clipPlaying && relStart != null) {
      _playerBusy = true;
      _hardwareClockMoving = false;
      _clipPos = relStart;
      _clipPosAnchor = relStart;
      _clipPosAnchorAt = null;
      _syncReplayScrollToPlayhead();
      try {
        await p.seek(startOff + relStart);
        if (_disposed || !mounted || seq != _playSeq) return;
        _lastHardwarePos = relStart;
        _lastHardwareAdvanceAt = null;
        _pendingSeekTarget = relStart;
        _pendingSeekAt = DateTime.now();
      } finally {
        if (seq == _playSeq) _playerBusy = false;
      }
      if (!_disposed && mounted && seq == _playSeq) {
        _startPosPoller(seq);
      }
      return;
    }

    _preloadedKey = null;
    _playerBusy = true;
    _hardwareClockMoving = false;
    _clipStartOffset = startOff;
    _clipHasWindow = win != null;
    _clipPosAnchor = relStart ?? Duration.zero;
    _clipPosAnchorAt = null;
    _lastHardwarePos = relStart ?? Duration.zero;
    _lastHardwareAdvanceAt = null;
    _pendingSeekTarget = null;
    _pendingSeekAt = null;
    setState(() {
      _playingClipKey = key;
      _clipPlaying = true;
      _clipPos = relStart ?? Duration.zero;
      _clipDur = knownDur;
    });
    _syncTicker();
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncReplayScrollToPlayhead());
    var started = false;
    try {
      await _players[1 - _activeSlot]?.stop();
      await p.stop();
      if (_disposed || !mounted || seq != _playSeq) return;
      await p.setVolume(1.0);
      if (seekFraction != null && seekFraction > 0 && relStart == null) {
        await p.setSource(DeviceFileSource(file.path));
        if (_disposed || !mounted || seq != _playSeq) return;
        final actualDur = await p.getDuration();
        if (_disposed || !mounted || seq != _playSeq) return;
        if (actualDur != null && actualDur > Duration.zero) {
          if (!_clipHasWindow) _clipDurations.putIfAbsent(key, () => actualDur);
          final computed = Duration(milliseconds: (actualDur.inMilliseconds * seekFraction.clamp(0.0, 1.0)).round());
          relStart = computed;
          _clipPosAnchor = computed;
          _lastHardwarePos = computed;
          setState(() {
            if (_clipDur == Duration.zero) _clipDur = actualDur;
            _clipPos = computed;
          });
          WidgetsBinding.instance.addPostFrameCallback((_) => _syncReplayScrollToPlayhead());
          await p.seek(startOff + computed);
          if (_disposed || !mounted || seq != _playSeq) return;
        }
        await p.resume();
      } else {
        final absStart = startOff + (relStart ?? Duration.zero);
        await p.play(DeviceFileSource(file.path), position: absStart > Duration.zero ? absStart : null);
        if (_disposed || !mounted || seq != _playSeq) return;
        if (!_clipHasWindow) {
          final actualDur = await p.getDuration();
          if (_disposed || !mounted || seq != _playSeq) return;
          if (actualDur != null && actualDur > Duration.zero) {
            _clipDurations.putIfAbsent(key, () => actualDur);
            if (_clipDur == Duration.zero) {
              setState(() => _clipDur = actualDur);
            }
          }
        }
      }
      if (_disposed || !mounted || seq != _playSeq) return;
      if (relStart != null && relStart > Duration.zero) {
        _pendingSeekTarget = relStart;
        _pendingSeekAt = DateTime.now();
      }
      started = true;
    } catch (e) {
      debugPrint('replay playClip $key: $e');
      if (!_disposed && mounted && seq == _playSeq) {
        _hardwareClockMoving = false;
        _clipPosAnchorAt = null;
        setState(() => _clipPlaying = false);
        _syncTicker();
      }
    } finally {
      if (seq == _playSeq) _playerBusy = false;
    }
    if (started && !_disposed && mounted && seq == _playSeq) {
      _startPosPoller(seq);
      unawaited(_preloadNextAfter(key));
    }
  }

  Future<void> _pauseReplay() async {
    _playSeq++;
    _posPollTimer?.cancel();
    _playerBusy = true;
    try {
      _clipPos = _smoothClipPos();
      _clipPosAnchor = _clipPos;
      _clipPosAnchorAt = null;
      _hardwareClockMoving = false;
      await _players[_activeSlot]?.pause();
      await _players[1 - _activeSlot]?.stop();
    } finally {
      _playerBusy = false;
    }
    if (mounted) {
      setState(() => _clipPlaying = false);
      _syncTicker();
    }
  }

  Future<void> _resumeOrPlayReplay(List<_ReplayClip> clips) async {
    if (clips.isEmpty) return;
    if (_clipPlaying) return;
    if (widget.app.engine.running || widget.app.engine.starting) {
      _showToast('Bird call playback is blocked until recording ends.');
      return;
    }
    if (_playingClipKey != null && _replayScroll.hasClients) {
      final curIdx = clips.indexWhere((c) => c.key == _playingClipKey);
      if (curIdx >= 0) {
        final det = clips[curIdx];
        final known = _knownDurationFor(det);
        final totalDurMs = _clipDur.inMilliseconds > 0
            ? _clipDur.inMilliseconds
            : (known?.inMilliseconds ?? 0);
        final progress = totalDurMs > 0
            ? (_clipPos.inMilliseconds / totalDurMs).clamp(0.0, 1.0).toDouble()
            : 0.0;
        final w = _lastReplayViewportWidth;
        final expectedOffset = _contentOffsetOfClip(clips, curIdx, viewportWidth: w) +
            progress * _clipWidthFor(det, viewportWidth: w);
        if ((_replayScroll.position.pixels - expectedOffset).abs() > 4.0) {
          final hit = _currentPlayheadTarget(clips);
          if (hit != null && hit.index >= 0 && hit.index < clips.length) {
            await _playOrSeekClip(clips[hit.index], seekFraction: hit.fraction);
            return;
          }
        }
      }
    }
    if (_playingClipKey != null) {
      final current = clips.where((c) => c.key == _playingClipKey).firstOrNull;
      if (current != null && _players[_activeSlot] != null && _clipPos > Duration.zero) {
        final seq = ++_playSeq;
        _posPollTimer?.cancel();
        final p = _players[_activeSlot]!;
        _playerBusy = true;
        _hardwareClockMoving = false;
        _clipPosAnchor = _clipPos;
        _clipPosAnchorAt = null;
        _lastHardwarePos = _clipPos;
        _lastHardwareAdvanceAt = null;
        setState(() => _clipPlaying = true);
        _syncTicker();
        _syncReplayScrollToPlayhead();
        try {
          await p.setVolume(1.0);
          await p.resume();
        } finally {
          if (seq == _playSeq) _playerBusy = false;
        }
        if (!_disposed && mounted && seq == _playSeq) {
          _startPosPoller(seq);
          unawaited(_preloadNextAfter(current.key));
        }
        return;
      }
    }
    final hit = _currentPlayheadTarget(clips);
    if (hit != null && _replayScroll.hasClients && _replayScroll.position.pixels > 2.0) {
      await _playOrSeekClip(clips[hit.index], seekFraction: hit.fraction);
      return;
    }
    final target = _playingClipKey != null
        ? (clips.where((c) => c.key == _playingClipKey).firstOrNull ?? clips.first)
        : clips.first;
    await _playOrSeekClip(target);
  }

  Future<void> _restartReplay(List<_ReplayClip> clips) async {
    if (clips.isEmpty) return;
    _posPollTimer?.cancel();
    _jumpReplayScroll(0);
    await _playOrSeekClip(clips.first, seekFraction: 0.0);
  }

  Future<void> _skipReplay(List<_ReplayClip> clips, int delta) async {
    if (clips.isEmpty) return;
    final curIdx = _playingClipKey == null ? -1 : clips.indexWhere((c) => c.key == _playingClipKey);
    final nextIdx = curIdx < 0
        ? (delta > 0 ? 0 : clips.length - 1)
        : (curIdx + delta).clamp(0, clips.length - 1);
    final x = _contentOffsetOfClip(clips, nextIdx, viewportWidth: _lastReplayViewportWidth);
    _jumpReplayScroll(x);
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
      final img = await box.toImage(pixelRatio: screenshotPixelRatio(box.size, dpr));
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

  // ---- Build ----------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final running = app.engine.running;
    final starting = app.engine.starting;
    final liveSpecies = app.engine.liveSpecies;
    final recent = _mode == SonographViewMode.live ? _recentSpecies() : const <({String sci, String common, int count, DateTime last})>[];
    final clips = _mode == SonographViewMode.replay ? _replayClips() : const <_ReplayClip>[];
    final eligibleClips = _mode == SonographViewMode.replay && widget.focusClip == null
        ? _allEligibleReplayClips()
        : const <_ReplayClip>[];
    final totalEligible = eligibleClips.length;
    final screenW = MediaQuery.sizeOf(context).width;
    final pad = MediaQuery.paddingOf(context);
    final topPad = pad.top;
    final bottomPad = pad.bottom;
    final leftPad = pad.left;
    final rightPad = pad.right;
    final bg = _bg;
    final fg = _fg;

    // Session or remote station header label adapted to available width (shown bottom-left).
    final feed = _activeFeed;
    final focus = widget.focusClip;
    final ses = app.store.selected;
    final sesIdx = app.store.selectedIndex;
    String? sessionSource;
    String? sessionDate;
    if (focus != null) {
      sessionDate = dayMonth(focus.at);
    } else if (feed != null) {
      if (feed.hourWindow != null) {
        sessionDate = feed.dates;
      } else {
        final d = _remoteDayOf(feed);
        final now = DateTime.now();
        final isToday = d.year == now.year && d.month == now.month && d.day == now.day;
        sessionDate = isToday ? 'Today' : dayWords(d);
      }
      if (screenW >= 540) {
        sessionSource = feed.station.name;
      }
    } else if (ses != null) {
      final numPart = sesIdx >= 0 ? '${sesIdx + 1}' : '';
      if (numPart.isNotEmpty) sessionSource = numPart;
      sessionDate = dayMonth(ses.start);
    }
    final showStepNav = focus == null && (feed != null || app.store.sessions.length > 1);
    final showCalendarBar = !_capturing && focus == null && (showStepNav || widget.onOpenCalendar != null);
    final dateNextToCalendar = showCalendarBar && sessionDate != null;
    final showBottomLeftDate = sessionDate != null && !dateNextToCalendar;
    final hasSessionLabel = sessionSource != null || showBottomLeftDate;
    final canStepBack = feed != null ? feed.canStepBack : sesIdx > 0;
    final canStepForward = feed != null ? feed.canStepOn : (sesIdx >= 0 && sesIdx < app.store.sessions.length - 1);

    return CallbackShortcuts(
      bindings: _filterOpen
          ? {
              const SingleActivator(LogicalKeyboardKey.escape): () =>
                  setState(() => _filterOpen = false),
            }
          : {
        const SingleActivator(LogicalKeyboardKey.escape): () => Navigator.of(context).maybePop(),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () {
          if (_mode == SonographViewMode.live) {
            _panLive(150); // 1.5 s back
          } else if (_clipPlaying) {
            _scrubReplayBy(-260);
          } else {
            _scrollReplayBy(-260);
          }
        },
        const SingleActivator(LogicalKeyboardKey.arrowRight): () {
          if (_mode == SonographViewMode.live) {
            _panLive(-150); // 1.5 s forward toward Now
          } else if (_clipPlaying) {
            _scrubReplayBy(260);
          } else {
            _scrollReplayBy(260);
          }
        },
        const SingleActivator(LogicalKeyboardKey.home): () {
          if (_mode == SonographViewMode.live) {
            _panLive(_maxLiveScrollBack());
          } else if (_replayScroll.hasClients) {
            if (_clipPlaying) {
              _scrubReplayTo(0);
            } else {
              unawaited(_replayScroll.animateTo(0,
                  duration: const Duration(milliseconds: 240), curve: Curves.easeOutCubic));
            }
          }
        },
        const SingleActivator(LogicalKeyboardKey.end): () {
          if (_mode == SonographViewMode.live) {
            _jumpToNow();
          } else if (_replayScroll.hasClients) {
            if (_clipPlaying) {
              _scrubReplayTo(_replayScroll.position.maxScrollExtent);
            } else {
              unawaited(_replayScroll.animateTo(_replayScroll.position.maxScrollExtent,
                  duration: const Duration(milliseconds: 240), curve: Curves.easeOutCubic));
            }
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
          backgroundColor: bg,
          body: Stack(
            fit: StackFit.expand,
            children: [
              // Branded capture area: full-screen edge-to-edge sonograph with top-left
              // header and bottom-left session label rendered over it.
              RepaintBoundary(
                key: _shotKey,
                child: Container(
                  color: bg,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      // Full-screen sonograph area (Live or Replay).
                      Positioned.fill(
                        child: ColoredBox(
                          color: bg,
                          child: _mode == SonographViewMode.live
                              ? _buildLiveHd(topPad: topPad, bottomPad: bottomPad)
                              : _buildReplayHistory(clips, topPad: topPad, bottomPad: bottomPad),
                        ),
                      ),
                      // Top-left: "Sonograph" + dark/light + owl art toggle
                      // (reverts to birdsongs.ai wordmark during screenshots).
                      Positioned(
                        left: leftPad + 16,
                        top: topPad + 10,
                        height: 36,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IgnorePointer(
                              child: Text(
                                _capturing ? 'birdsongs.ai' : 'Sonograph',
                                style: app.settings.nativeTitleCaps
                                    ? TextStyle(
                                        fontFamily: caps,
                                        fontSize: 19,
                                        letterSpacing: 1.15,
                                        color: fg,
                                        height: 1.08,
                                      )
                                    : TextStyle(
                                        fontFamily: serif,
                                        fontSize: 21,
                                        letterSpacing: -0.15,
                                        color: fg,
                                        height: 1.05,
                                      ),
                              ),
                            ),
                            if (!_capturing) ...[
                              const SizedBox(width: 18),
                              IconButton(
                                constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                                padding: EdgeInsets.zero,
                                iconSize: 19,
                                tooltip: 'Style: ${_palette.label} — tap for ${_palette.next.label}',
                                icon: Icon(Symbols.contrast, color: fg),
                                onPressed: _cyclePalette,
                              ),
                              IconButton(
                                constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                                padding: EdgeInsets.zero,
                                tooltip: _showBirdArt ? 'Hide bird images' : 'Show bird images',
                                icon: Image.asset(
                                  'assets/icons/species/species.png',
                                  width: 20,
                                  height: 20,
                                  color: _showBirdArt ? fg : fg.withValues(alpha: 0.42),
                                  colorBlendMode: BlendMode.srcIn,
                                  filterQuality: FilterQuality.high,
                                ),
                                onPressed: () {
                                  hapticTap();
                                  setState(() => _showBirdArt = !_showBirdArt);
                                },
                              ),
                              if (focus == null && _mode == SonographViewMode.replay)
                                IconButton(
                                  constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                                  padding: EdgeInsets.zero,
                                  iconSize: 20,
                                  tooltip: _filterOpen ? 'Hide filters' : 'Filters',
                                  icon: Stack(
                                    clipBehavior: Clip.none,
                                    children: [
                                      Icon(
                                        _filterOpen
                                            ? Symbols.close
                                            : (_hasActiveFilter ? Symbols.filter_alt : Symbols.filter_list),
                                        color: fg,
                                      ),
                                      if (!_filterOpen && _hasActiveFilter)
                                        Positioned(
                                          right: -2,
                                          top: -2,
                                          child: Container(
                                            width: 7,
                                            height: 7,
                                            decoration: const BoxDecoration(
                                              color: madder,
                                              shape: BoxShape.circle,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                  onPressed: () {
                                    hapticTap();
                                    setState(() => _filterOpen = !_filterOpen);
                                  },
                                ),
                            ],
                          ],
                        ),
                      ),
                      // Bottom-left: session # and date/time.
                      if (hasSessionLabel)
                        Positioned(
                          left: leftPad + 16,
                          bottom: bottomPad + 10,
                          height: 36,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                feed != null ? Symbols.sensors : Symbols.mic,
                                size: 14,
                                color: fg,
                              ),
                              const SizedBox(width: 4),
                              if (sessionSource != null)
                                Text(
                                  sessionSource,
                                  style: TextStyle(
                                    fontFamily: serif,
                                    fontSize: 13.5,
                                    color: fg,
                                  ),
                                ),
                              if (sessionSource != null && showBottomLeftDate) ...[
                                const SizedBox(width: 10),
                                Text(
                                  '·',
                                  style: TextStyle(
                                    fontFamily: serif,
                                    fontSize: 13.5,
                                    color: fg,
                                  ),
                                ),
                                const SizedBox(width: 10),
                              ],
                              if (showBottomLeftDate)
                                Text(
                                  sessionDate,
                                  style: TextStyle(
                                    fontFamily: serif,
                                    fontSize: 13.5,
                                    color: fg,
                                  ),
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),

              // Top-centre: playback / live controls floating cleanly on top of the sonograph.
              Positioned(
                left: 0,
                right: 0,
                top: topPad + 10,
                height: SourcePill.height,
                child: Center(
                  child: _mode == SonographViewMode.replay
                      ? _buildReplayBottomBar(clips, totalEligible: totalEligible)
                      : _buildLiveBottomBar(recent, liveSpecies, running, floating: true),
                ),
              ),

              // Top-right: X close button pinned fixed at far right.
              Positioned(
                right: rightPad + 14,
                top: topPad + 10,
                child: Semantics(
                  button: true,
                  label: 'Close full-screen sonograph',
                  child: Material(
                    color: bg.withValues(alpha: 0.92),
                    shape: CircleBorder(side: BorderSide(color: fg.withValues(alpha: 0.35))),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () {
                        hapticTap();
                        Navigator.of(context).maybePop();
                      },
                      child: SizedBox(
                        width: 36,
                        height: 36,
                        child: Icon(Symbols.close, size: 20, color: fg),
                      ),
                    ),
                  ),
                ),
              ),

              // Right-hand side below X: vertical History | Live mode pill + Record.
              if (focus == null)
                Positioned(
                  right: rightPad + 12,
                  top: topPad + 58,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: SourcePill.height,
                        decoration: BoxDecoration(
                          color: bg.withValues(alpha: 0.85),
                          border: Border.all(color: fg.withValues(alpha: 0.45)),
                          borderRadius: BorderRadius.circular(SourcePill.height / 2 + 1),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _modeChip(
                              SonographViewMode.replay,
                              Symbols.history,
                              'Replay',
                              const BorderRadius.vertical(top: Radius.circular(SourcePill.height / 2)),
                              vertical: true,
                            ),
                            _modeChip(
                              SonographViewMode.live,
                              Symbols.mic,
                              _isRemote ? 'Switch to local Live' : 'Live',
                              const BorderRadius.vertical(bottom: Radius.circular(SourcePill.height / 2)),
                              vertical: true,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),
                      RecordButton(
                        recording: running,
                        busy: starting,
                        onTap: _toggleListen,
                      ),
                    ],
                  ),
                ),

              // Bottom-centre: < — [date] [calendar] — > session / day navigation.
              if (showCalendarBar)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: bottomPad + 10,
                  height: 36,
                  child: Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (showStepNav)
                          IconButton(
                            constraints: const BoxConstraints.tightFor(width: 30, height: 32),
                            padding: EdgeInsets.zero,
                            iconSize: 18,
                            tooltip: feed != null ? (feed.hourWindow != null ? 'Previous hour' : 'Previous day') : 'Earlier session',
                            color: fg,
                            disabledColor: fg.withValues(alpha: 0.3),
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
                        if (showStepNav && (widget.onOpenCalendar != null || sessionDate != null)) ...[
                          const SizedBox(width: 6),
                          Container(width: 24, height: 1, color: fg.withValues(alpha: 0.35)),
                          const SizedBox(width: 8),
                        ],
                        if (sessionDate != null)
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: widget.onOpenCalendar == null
                                ? null
                                : () {
                                    hapticTap();
                                    widget.onOpenCalendar!();
                                  },
                            child: MouseRegion(
                              cursor: widget.onOpenCalendar != null
                                  ? SystemMouseCursors.click
                                  : SystemMouseCursors.basic,
                              child: Padding(
                                padding: EdgeInsets.only(right: widget.onOpenCalendar != null ? 4 : 0),
                                child: Text(
                                  sessionDate,
                                  style: TextStyle(
                                    fontFamily: serif,
                                    fontSize: 13.5,
                                    color: fg,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        if (widget.onOpenCalendar != null)
                          IconButton(
                            constraints: const BoxConstraints.tightFor(width: 30, height: 32),
                            padding: EdgeInsets.zero,
                            iconSize: 17,
                            tooltip: 'Calendar',
                            color: fg,
                            icon: const Icon(Symbols.calendar_today),
                            onPressed: () {
                              hapticTap();
                              widget.onOpenCalendar!();
                            },
                          ),
                        if (showStepNav && (widget.onOpenCalendar != null || sessionDate != null)) ...[
                          const SizedBox(width: 6),
                          Container(width: 24, height: 1, color: fg.withValues(alpha: 0.35)),
                          const SizedBox(width: 6),
                        ],
                        if (showStepNav)
                          IconButton(
                            constraints: const BoxConstraints.tightFor(width: 30, height: 32),
                            padding: EdgeInsets.zero,
                            iconSize: 18,
                            tooltip: feed != null ? (feed.hourWindow != null ? 'Next hour' : 'Next day') : 'Later session',
                            color: fg,
                            disabledColor: fg.withValues(alpha: 0.3),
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
                    ),
                  ),
                ),

              // Bottom-right: Share sonograph screenshot button.
              if (PlateShare.supported)
                Positioned(
                  right: rightPad + 14,
                  bottom: bottomPad + 9,
                  child: Builder(
                    builder: (bc) => IconButton(
                      key: _shareBtnKey,
                      constraints: const BoxConstraints.tightFor(width: 40, height: 40),
                      padding: EdgeInsets.zero,
                      iconSize: 22,
                      tooltip: 'Share sonograph',
                      icon: Icon(Symbols.ios_share, color: fg),
                      onPressed: () async {
                        hapticTap();
                        final picked = await showModernMenu<String>(
                          anchorContext: bc,
                          minWidth: 184,
                          items: [
                            const ModernMenuItem(value: 'share', icon: Symbols.ios_share, label: 'Share'),
                            const ModernMenuItem(value: 'save', icon: Symbols.photo_library, label: 'Save to Photos'),
                            if (widget.onExport != null)
                              const ModernMenuItem(value: 'export', icon: Symbols.download, label: 'Export data'),
                          ],
                        );
                        if (picked == 'share') unawaited(_shareSonograph());
                        if (picked == 'save') unawaited(_saveSonograph());
                        if (picked == 'export' && widget.onExport != null && bc.mounted) {
                          unawaited(widget.onExport!(bc));
                        }
                      },
                    ),
                  ),
                ),

              // Frosted translucent Filters & Sort modal matching NativePlate / Codex.
              if (_filterOpen && focus == null && _mode == SonographViewMode.replay)
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => setState(() => _filterOpen = false),
                    child: ColoredBox(
                      color: const Color(0x522A241C),
                      child: Center(
                        child: GestureDetector(
                          onTap: () {},
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: 520,
                                maxHeight: MediaQuery.sizeOf(context).height * 0.82,
                              ),
                              child: SingleChildScrollView(
                                child: () {
                                  final meanHours = _meanActiveHoursOf(eligibleClips);
                                  final heardSet = {
                                    for (final d in app.store.all)
                                      if (!app.settings.isIgnoredSpecies(d.common, d.sci)) d.sci,
                                  };
                                  final availableTags = _availableReplayTags(
                                    eligibleClips,
                                    heardSet: heardSet,
                                    meanHours: meanHours,
                                  );
                                  final tagIdsPresent = {for (final t in availableTags) t.id};
                                  final sonographPresets = <FilterPreset>[
                                    const FilterPreset(
                                      id: 'sonograph_time_of_day',
                                      label: 'Time of day',
                                      countBy: 'calls',
                                      sortKey: 'active',
                                      ascending: true,
                                      icon: Symbols.wb_twilight,
                                    ),
                                    const FilterPreset(
                                      id: 'sonograph_rare',
                                      label: 'Rare',
                                      countBy: 'calls',
                                      sortKey: 'rare',
                                      ascending: true,
                                      icon: Symbols.diamond,
                                    ),
                                    if (tagIdsPresent.contains('owls'))
                                      const FilterPreset(
                                        id: 'sonograph_owls',
                                        label: 'Owls',
                                        countBy: 'calls',
                                        sortKey: 'recent',
                                        ascending: true,
                                        tagIds: {'owls'},
                                        speciesTagId: 'owls',
                                      ),
                                    if (tagIdsPresent.contains('bocc_red'))
                                      const FilterPreset(
                                        id: 'sonograph_endangered',
                                        label: 'Endangered',
                                        countBy: 'calls',
                                        sortKey: 'rare',
                                        ascending: true,
                                        tagIds: {'bocc_red'},
                                        icon: Symbols.pulse_alert,
                                      ),
                                    if (tagIdsPresent.contains('bats'))
                                      const FilterPreset(
                                        id: 'sonograph_bats',
                                        label: 'Bats',
                                        countBy: 'calls',
                                        sortKey: 'recent',
                                        ascending: true,
                                        tagIds: {'bats'},
                                        speciesTagId: 'bats',
                                      ),
                                  ];
                                  return SpeciesSortBar(
                                    open: true,
                                    modal: true,
                                    modalTitle: 'Filters',
                                    presets: sonographPresets,
                                    onTogglePreset: _toggleFilterPreset,
                                    sortKey: _sortKey,
                                    ascending: _sortAsc,
                                    searchQuery: _searchQuery,
                                    onSearchChanged: (v) => _updateFilter(() => _searchQuery = v),
                                    availableTags: availableTags,
                                    selectedTagIds: _selectedTagIds,
                                    onToggleTag: (id) => _updateFilter(() {
                                      if (!_selectedTagIds.remove(id)) _selectedTagIds.add(id);
                                    }),
                                    showLikely: false,
                                    onReset: _resetFilters,
                                    centered: false,
                                    showTrigger: false,
                                    onToggleOpen: () => setState(() => _filterOpen = false),
                                    onClose: () => setState(() => _filterOpen = false),
                                    onSelect: _selectSort,
                                    onFlipDirection: _flipSort,
                                  );
                                }(),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),

              // Centred notification overlay over faded backdrop (matching Home / Field Notes).
              if (_toast != null)
                Positioned.fill(
                  child: IgnorePointer(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        const ColoredBox(color: Color(0x3D2A241C)),
                        Center(
                          child: PlateNote(
                            alignment: Alignment.center,
                            text: _toast!,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _modeChip(
    SonographViewMode m,
    IconData icon,
    String label,
    BorderRadius radius, {
    bool vertical = false,
  }) {
    final active = _mode == m;
    final chipBg = _darkMode ? paper : ink;
    final chipFg = _darkMode ? ink : paper;
    final fg = active ? chipFg : chipBg.withValues(alpha: 0.68);
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        selected: active,
        label: label,
        child: Material(
          color: active ? chipBg : Colors.transparent,
          borderRadius: radius,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => _setMode(m),
            hoverColor: chipBg.withValues(alpha: 0.08),
            highlightColor: chipBg.withValues(alpha: 0.12),
            child: SizedBox(
              width: vertical ? SourcePill.height : SourcePill.half,
              height: vertical ? SourcePill.half : SourcePill.height,
              child: Icon(icon, size: 18, color: fg),
            ),
          ),
        ),
      ),
    );
  }

  // ---- Live Mode: 60 s scrollable HD sonograph + Now button -----------------

  Widget _buildLiveHd({double topPad = 0, double bottomPad = 0}) {
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth;
      final h = box.maxHeight;
      final band = FullScreenSonograph.sonographBandRect(w, h, bottomReserve: bottomPad + 52.0);
      final timelineY = math.max(topPad + 72.0, band.top - 18.0);
      final speciesTop = timelineY - 22.0;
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
        palette: _palette,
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
                      bandTop: band.top,
                      bandHeight: band.height,
                    ),
                  ),
                ),
              ),
              ..._scrollingMarkers(
                w,
                from,
                viewRight,
                shown,
                topOffset: speciesTop,
                minTop: topPad + 50.0,
              ),
              IgnorePointer(
                child: CustomPaint(
                  painter: _LiveTimelinePainter(
                    y: timelineY,
                    from: from,
                    span: shown.toDouble(),
                    color: _darkMode ? paper : ink,
                  ),
                ),
              ),
              if (isScrolledBack)
                Positioned(
                  right: 14,
                  bottom: bottomPad + 56,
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
                            const Icon(Symbols.arrow_forward, size: 15, color: ink),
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

  Widget _buildReplayHistory(List<_ReplayClip> clips, {double topPad = 0, double bottomPad = 0}) {
    final noteColor = _darkMode ? paper : sepia;
    if (_isRemote && _remoteLoading) {
      return Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(strokeWidth: 1.8, color: noteColor),
            ),
            const SizedBox(width: 10),
            Text(
              'Loading ${_activeFeed!.station.name} calls…',
              style: TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 15, color: noteColor),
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
              style: TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 15, color: noteColor),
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
      if (_hasActiveFilter) {
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'No recordings match the current filter.',
                style: TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 15, color: noteColor),
              ),
              const SizedBox(height: 10),
              TextButton(
                onPressed: () {
                  hapticTap();
                  _resetFilters();
                },
                child: const Text('Reset filters', style: TextStyle(fontFamily: caps, color: madder)),
              ),
            ],
          ),
        );
      }
      return Center(
        child: Text(
          _isRemote
              ? 'No recorded audio clips from ${_activeFeed!.station.name} for this day.'
              : 'No recorded detection clips in this session yet.',
          style: TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 15, color: noteColor),
        ),
      );
    }

    return LayoutBuilder(builder: (context, box) {
      final h = box.maxHeight;
      final w = box.maxWidth;
      _lastReplayViewportWidth = w;
      final band = FullScreenSonograph.sonographBandRect(w, h, bottomReserve: bottomPad + 52.0);
      final timelineY = math.max(topPad + 72.0, band.top - 18.0);
      final speciesTop = timelineY - 22.0;
      final maxArtH = speciesTop - (topPad + 50.0) - 4.0;
      final artSize = maxArtH >= 36.0 ? math.min(_birdArtSize, maxArtH) : 0.0;
      final playheadX = FullScreenSonograph.replayPlayheadX(w);
      final focus = widget.focusClip;
      final isFocus = focus != null;
      final visTop = band.top.clamp(0.0, h);
      final visBottom = (band.top + band.height).clamp(0.0, h);
      final visBandHeight = math.max(0.0, visBottom - visTop);
      final dropHeight = math.max(10.0, visTop - timelineY);
      final clipWidths = [for (final c in clips) _clipWidthFor(c, viewportWidth: w)];
      final gapWidths = [
        for (var i = 1; i < clips.length; i++)
          _gapWidth(clips[i].at.difference(clips[i - 1].at)),
      ];
      final layout = FullScreenSonograph.computeReplayLayout(
        clipWidths: clipWidths,
        gapWidths: gapWidths,
      );
      _replayOffsets = layout.offsets;
      _replayWidths = layout.widths;
      _replayPlayheadX = playheadX;
      final totalScrollWidth = playheadX + layout.contentWidth + math.max(0.0, w - playheadX);
      return Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            left: 0,
            right: 0,
            top: timelineY,
            height: 0.7,
            child: IgnorePointer(
              child: Container(
                color: (_darkMode ? paper : ink).withValues(alpha: 0.24),
              ),
            ),
          ),
          Listener(
            onPointerSignal: (event) {
              if (event is PointerScrollEvent && _replayScroll.hasClients) {
                if (event.scrollDelta.dx.abs() >= 0.1) {
                  _userScrubbing = true;
                  _scheduleScrubSettle();
                } else if (event.scrollDelta.dy.abs() > 0.1) {
                  // Convert vertical mouse-wheel ticks into smooth horizontal scrubbing.
                  _scrubReplayBy(event.scrollDelta.dy);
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
                thumbVisibility: !isFocus,
                interactive: !isFocus,
                child: NotificationListener<ScrollNotification>(
                  onNotification: (notification) {
                    if (_programmaticReplayScroll) return false;
                    if (notification is ScrollStartNotification) {
                      if (notification.dragDetails != null) {
                        _userScrubbing = true;
                        _scrubSettleTimer?.cancel();
                      }
                    } else if (notification is UserScrollNotification) {
                      if (notification.direction != ScrollDirection.idle) {
                        _userScrubbing = true;
                        _scrubSettleTimer?.cancel();
                      }
                    } else if (notification is ScrollUpdateNotification) {
                      if (notification.dragDetails != null || _userScrubbing) {
                        _userScrubbing = true;
                        _scrubSettleTimer?.cancel();
                      }
                    } else if (notification is ScrollEndNotification) {
                      if (_userScrubbing) {
                        _finishReplayScrub();
                      }
                    }
                    return false;
                  },
                  child: SingleChildScrollView(
                    controller: _replayScroll,
                    scrollDirection: Axis.horizontal,
                    child: SizedBox(
                      width: totalScrollWidth,
                      height: h,
                      child: ValueListenableBuilder<(int, int)>(
                        valueListenable: _visibleRangeNotifier,
                        builder: (context, _, __) {
                          final scrollPx = _replayScroll.hasClients ? _replayScroll.position.pixels : 0.0;
                          final range = FullScreenSonograph.visibleReplayClipRange(
                            offsets: layout.offsets,
                            widths: layout.widths,
                            playheadX: playheadX,
                            scrollOffset: scrollPx,
                            viewportWidth: w,
                          );
                          final first = range.$1;
                          final last = range.$2;
                          if (first >= 0 && last + 1 < clips.length) {
                            _ensureClipDecoded(clips[last + 1]);
                          }
                          final children = <Widget>[];
                          if (first >= 0 && last >= first) {
                            for (var i = first; i <= last; i++) {
                              final det = clips[i];
                              _ensureClipDecoded(det);
                              final decoded = _clipCache[det.key];
                              final segWidth = layout.widths[i];
                              final clipLeft = playheadX + layout.offsets[i];
                              final fallbackSpecFile = isFocus &&
                                      focus.spectrogramFile != null &&
                                      focus.spectrogramFile!.existsSync()
                                  ? focus.spectrogramFile
                                  : null;
                              final fallbackSpecUrl = isFocus &&
                                      focus.spectrogramUrl != null &&
                                      focus.spectrogramUrl!.isNotEmpty
                                  ? focus.spectrogramUrl
                                  : null;
                              final hasFallbackSpec = fallbackSpecFile != null || fallbackSpecUrl != null;

                              children.add(
                                Positioned(
                                  key: ValueKey('clip:${det.key}'),
                                  left: clipLeft,
                                  top: 0,
                                  width: segWidth,
                                  height: h,
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      if (decoded != null)
                                        RepaintBoundary(
                                          child: CustomPaint(
                                            painter: _ClipSonographPainter(
                                              image: decoded.image,
                                              bandTop: band.top,
                                              bandHeight: band.height,
                                            ),
                                          ),
                                        )
                                      else if (_failedKeys.contains(det.key))
                                        if (hasFallbackSpec)
                                          SpectrogramBand(
                                            file: fallbackSpecFile,
                                            url: fallbackSpecUrl,
                                            palette: _palette,
                                            darkBackground: _darkMode,
                                            height: h,
                                            padding: EdgeInsets.zero,
                                            imageAlignment: Alignment.center,
                                            allowFullscreen: false,
                                          )
                                        else
                                          Center(
                                            child: Text(
                                              'Clip unavailable',
                                              style: TextStyle(
                                                fontFamily: serif,
                                                fontStyle: FontStyle.italic,
                                                fontSize: 12.5,
                                                color: (_darkMode ? paper : sepia).withValues(alpha: 0.7),
                                              ),
                                            ),
                                          )
                                      else if (isFocus && hasFallbackSpec)
                                        SpectrogramBand(
                                          file: fallbackSpecFile,
                                          url: fallbackSpecUrl,
                                          palette: _palette,
                                          darkBackground: _darkMode,
                                          height: h,
                                          padding: EdgeInsets.zero,
                                          imageAlignment: Alignment.center,
                                          allowFullscreen: false,
                                        )
                                      else
                                        Center(
                                          child: Text(
                                            'Loading…',
                                            style: TextStyle(
                                              fontFamily: serif,
                                              fontStyle: FontStyle.italic,
                                              fontSize: 12.5,
                                              color: (_darkMode ? paper : sepia).withValues(alpha: 0.6),
                                            ),
                                          ),
                                        ),
                                      // Clip start/end brackets pointing down from timeline to sonograph.
                                      Positioned(
                                        left: 0,
                                        right: 0,
                                        top: timelineY - 4.0,
                                        height: dropHeight + 4.0,
                                        child: IgnorePointer(
                                          child: CustomPaint(
                                            size: Size(segWidth, dropHeight + 4.0),
                                            painter: _ClipTimelineBracketPainter(
                                              dropHeight: dropHeight,
                                              color: _darkMode ? paper : ink,
                                            ),
                                          ),
                                        ),
                                      ),
                                      // Tapping anywhere on the sonograph band starts playback at the beginning of this clip.
                                      Positioned(
                                        left: 0,
                                        right: 0,
                                        top: timelineY,
                                        bottom: 0,
                                        child: GestureDetector(
                                          behavior: HitTestBehavior.opaque,
                                          onTap: () {
                                            hapticTap();
                                            _jumpReplayScroll(layout.offsets[i]);
                                            unawaited(_playOrSeekClip(det, seekFraction: 0.0));
                                          },
                                          child: const MouseRegion(
                                            cursor: SystemMouseCursors.click,
                                            child: SizedBox.expand(),
                                          ),
                                        ),
                                      ),
                                      // Optional compact species illustration above the species name (<= 96 px).
                                      if (_showBirdArt && artSize > 0 && widget.artOf?.call(det.sci) != null)
                                        Positioned(
                                          left: 8,
                                          right: 8,
                                          top: speciesTop - artSize - 4.0,
                                          height: artSize,
                                          child: Center(
                                            child: Tooltip(
                                              message: 'Open ${det.common}',
                                              child: GestureDetector(
                                                behavior: HitTestBehavior.opaque,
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
                                                    height: artSize,
                                                    width: artSize,
                                                    child: PlateImage(
                                                      art: widget.artOf!(det.sci)!,
                                                      width: artSize,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      // Species label on the same row as time, clickable to open the bird popup.
                                      Positioned(
                                        left: 30,
                                        right: 30,
                                        top: speciesTop - 1.0,
                                        height: 22.0,
                                        child: Center(
                                          child: Tooltip(
                                            message: 'Open ${det.common}',
                                            child: GestureDetector(
                                              behavior: HitTestBehavior.opaque,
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
                                                child: Padding(
                                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                                  child: Text(
                                                    det.common,
                                                    textAlign: TextAlign.center,
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      fontFamily: serif,
                                                      fontStyle: FontStyle.italic,
                                                      fontSize: 14.0,
                                                      color: _darkMode ? paper : ink,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                              if (segWidth >= 56) {
                                children.add(
                                  Positioned(
                                    key: ValueKey('time:${det.key}'),
                                    left: clipLeft - 28.0,
                                    width: 56.0,
                                    top: speciesTop,
                                    height: 20.0,
                                    child: IgnorePointer(
                                      child: Center(
                                        child: Text(
                                          clock(det.at),
                                          maxLines: 1,
                                          softWrap: false,
                                          style: TextStyle(
                                            fontFamily: serif,
                                            fontSize: 13.5,
                                            color: (_darkMode ? paper : ink).withValues(alpha: 0.88),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                );
                              }
                            }
                          }
                          return Stack(children: children);
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (!_capturing &&
              visBandHeight > 0 &&
              ((_playingClipKey != null && (_clipPlaying || _clipPos > Duration.zero)) ||
                  _userScrubbing))
            Positioned(
              left: playheadX - 0.8,
              top: timelineY - 4.0,
              height: math.max(0.0, visBottom - (timelineY - 4.0)),
              child: IgnorePointer(
                child: Container(
                  width: 1.6,
                  color: (_darkMode ? paper : ink).withValues(alpha: 0.88),
                ),
              ),
            ),
        ],
      );
    });
  }

  Widget _transportBtn({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onTap,
    bool active = false,
  }) {
    final iconFg = _fg;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: active ? iconFg.withValues(alpha: 0.14) : Colors.transparent,
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap == null
              ? null
              : () {
                  hapticTap();
                  onTap();
                },
          hoverColor: iconFg.withValues(alpha: 0.10),
          highlightColor: iconFg.withValues(alpha: 0.16),
          child: SizedBox(
            width: 34,
            height: 34,
            child: Icon(
              icon,
              size: 20,
              fill: active ? 1.0 : 0.0,
              color: onTap == null ? iconFg.withValues(alpha: 0.28) : iconFg,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildReplayBottomBar(List<_ReplayClip> clips, {required int totalEligible}) {
    if (clips.isEmpty) return const SizedBox.shrink();
    final curIdx = _playingClipKey == null ? -1 : clips.indexWhere((c) => c.key == _playingClipKey);
    final activeDet = curIdx >= 0 ? clips[curIdx] : null;
    final hasPrev = curIdx > 0;
    final hasNext = curIdx < clips.length - 1;
    final counterFg = _fg;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _transportBtn(
          icon: Symbols.replay,
          tooltip: 'Restart from beginning',
          onTap: () => unawaited(_restartReplay(clips)),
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
        ),
        if (widget.focusClip == null && totalEligible > 0) ...[
          const SizedBox(width: 6),
          Tooltip(
            message: _limitPerSpecies
                ? 'Limiting to 2x species (highest scores) — tap to show all'
                : 'Showing all recordings — tap to limit to 2x species',
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: () {
                hapticTap();
                final nextFilter = !_limitPerSpecies;
                app.settings.update((x) => x.sonographLimitPerSpecies = nextFilter);
                _invalidateDerivedLists();
                _reconcileReplayAfterFilterChange();
                setState(() {});
                _showToast(nextFilter ? '2x species: On' : '2x species: Off');
              },
              child: SizedBox(
                width: 34,
                height: 34,
                child: Icon(
                  Symbols.filter_2,
                  size: 19,
                  color: _limitPerSpecies ? counterFg : counterFg.withValues(alpha: 0.42),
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
              color: counterFg.withValues(alpha: 0.88),
            ),
          ),
        ],
      ],
    );
  }

  // ---- Shared overlays ------------------------------------------------------

  List<Widget> _scrollingMarkers(
    double w,
    double from,
    double viewRight,
    int shown, {
    double topOffset = 64,
    double minTop = 50,
  }) {
    final visible = [
      for (final m in _markers)
        if (m.slice >= from - 20 && m.slice <= viewRight + 4) m,
    ];
    final maxArtH = topOffset - minTop - 4.0;
    final artSize = maxArtH >= 36.0 ? math.min(_birdArtSize, maxArtH) : 0.0;
    return [
      for (final m in visible)
        () {
          final hasArt = _showBirdArt && artSize > 0 && widget.artOf?.call(m.sci) != null;
          final markerTop = hasArt ? topOffset - artSize - 4.0 : topOffset;
          return Positioned(
            left: (((m.slice - from) / shown) * w).clamp(48.0, math.max(48.0, w - 120)).toDouble(),
            top: markerTop,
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
                    child: MouseRegion(
                      cursor: widget.onOpenSpecies != null
                          ? SystemMouseCursors.click
                          : SystemMouseCursors.basic,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (hasArt) ...[
                            SizedBox(
                              height: artSize,
                              width: artSize,
                              child: PlateImage(art: widget.artOf!(m.sci)!, width: artSize),
                            ),
                            const SizedBox(height: 4),
                          ],
                          Text(
                            m.common,
                            style: TextStyle(
                              fontFamily: serif,
                              fontStyle: FontStyle.italic,
                              fontSize: 12.5,
                              color: _darkMode ? paper : ink,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Expanded(
                    child: Container(
                      width: 0.8,
                      margin: const EdgeInsets.only(left: 4, top: 2),
                      color: (_darkMode ? paper : sepia).withValues(alpha: 0.35),
                    ),
                  ),
                ],
              ),
            ),
          );
        }(),
    ];
  }

  Widget _buildLiveBottomBar(
    List<({String sci, String common, int count, DateTime last})> recent,
    Set<String> liveSpecies,
    bool running, {
    bool floating = false,
  }) {
    final textColor = floating ? _fg.withValues(alpha: 0.88) : (_darkMode ? paper : sepia).withValues(alpha: 0.85);
    final label = recent.isEmpty
        ? Text(
            running ? 'Listening…' : 'Tap record to start',
            style: TextStyle(
              fontFamily: serif,
              fontStyle: FontStyle.italic,
              fontSize: 13,
              color: textColor,
            ),
          )
        : Text(
            '${recent.length} species',
            style: TextStyle(
              fontFamily: caps,
              fontSize: 12.5,
              color: floating ? _fg.withValues(alpha: 0.9) : (_darkMode ? paper : sepia).withValues(alpha: 0.9),
            ),
          );
    if (floating) return label;
    return Align(alignment: Alignment.centerLeft, child: label);
  }
}

/// Draws a decoded clip's full HD sonograph image vertically centred
/// left-to-right at natural FFT proportions without vertical squashing.
class _ClipSonographPainter extends CustomPainter {
  const _ClipSonographPainter({
    required this.image,
    required this.bandTop,
    required this.bandHeight,
  });

  final ui.Image image;
  final double bandTop;
  final double bandHeight;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final src = Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble());
    final dst = Rect.fromLTWH(0, bandTop, size.width, bandHeight);
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.drawImageRect(image, src, dst, Paint()..filterQuality = FilterQuality.medium);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ClipSonographPainter old) =>
      old.image != image || old.bandTop != bandTop || old.bandHeight != bandHeight;
}

/// Draws start and end clip brackets (`|`) pointing from the horizontal
/// timeline down to the top edge of the sonograph band.
class _ClipTimelineBracketPainter extends CustomPainter {
  const _ClipTimelineBracketPainter({
    required this.dropHeight,
    required this.color,
  });

  final double dropHeight;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0) return;
    final p = Paint()
      ..color = color.withValues(alpha: 0.36)
      ..strokeWidth = 0.8;
    const timelineLocalY = 4.0;
    final bottomY = timelineLocalY + dropHeight;
    canvas.drawLine(Offset(0.5, 0.0), Offset(0.5, bottomY), p);
    if (size.width > 16) {
      final endX = size.width - 0.5;
      canvas.drawLine(Offset(endX, timelineLocalY), Offset(endX, bottomY), p);
    }
  }

  @override
  bool shouldRepaint(_ClipTimelineBracketPainter old) =>
      old.dropHeight != dropHeight || old.color != color;
}

/// Scrolling time-of-history ruler above Live mode bird labels (`Now`, `−5s`, …).
class _LiveTimelinePainter extends CustomPainter {
  const _LiveTimelinePainter({
    required this.y,
    required this.from,
    required this.span,
    required this.color,
  });

  final double y;
  final double from;
  final double span;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || span <= 0) return;
    final line = Paint()
      ..color = color.withValues(alpha: 0.24)
      ..strokeWidth = 0.7;
    canvas.drawLine(Offset(0, y), Offset(size.width, y), line);

    final minor = Paint()
      ..color = color.withValues(alpha: 0.22)
      ..strokeWidth = 0.6;
    final major = Paint()
      ..color = color.withValues(alpha: 0.45)
      ..strokeWidth = 0.8;

    const colsPerSec = 1000 / ScribbleTrace.sonographSliceMs; // 100
    final viewRight = from + span;
    final maxSecs = (span / colsPerSec).ceil();
    for (var sec = 0; sec <= maxSecs; sec++) {
      final col = viewRight - sec * colsPerSec;
      final x = ((col - from) / span) * size.width;
      if (x < 0 || x > size.width) continue;
      final isMajor = sec % 5 == 0;
      if (isMajor) {
        canvas.drawLine(Offset(x, y - 3.0), Offset(x, y + 3.0), major);
        if (x >= 28 && x <= size.width - 12) {
          final label = sec == 0 ? 'Now' : '−${sec}s';
          final tp = TextPainter(
            text: TextSpan(
              text: label,
              style: TextStyle(
                fontFamily: serif,
                fontSize: 12.5,
                color: color.withValues(alpha: 0.80),
              ),
            ),
            textDirection: TextDirection.ltr,
          )..layout();
          tp.paint(canvas, Offset(math.min(size.width - tp.width - 6, x + 3), y - tp.height - 2));
        }
      } else {
        canvas.drawLine(Offset(x, y - 1.8), Offset(x, y + 1.5), minor);
      }
    }
  }

  @override
  bool shouldRepaint(_LiveTimelinePainter old) =>
      old.y != y || old.from != from || old.span != span || old.color != color;
}
