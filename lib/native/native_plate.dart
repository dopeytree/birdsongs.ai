import 'dart:async';
import 'dart:io' show File;
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart' show HapticFeedback, LogicalKeyboardKey;
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:material_symbols_icons/symbols.dart';
import 'package:plate_share/plate_share.dart';

import '../app_state.dart';
import '../config/release_flags.dart';
import '../engine/bird_guide.dart';
import '../engine/place_names.dart' show nearestPlace;
import '../engine/weather.dart' show fetchWeather;
import '../main.dart' show caps, heartRed, ink, madder, paper, rule, sepia, serif;
import '../settings.dart';
import '../store/detection_store.dart';
import '../store/ecological_export.dart';
import '../ui/ask_laura_sheet.dart';
import '../ui/bird_chime.dart';
import '../ui/format.dart';
import '../ui/paper_surface.dart';
import '../ui/plate_buttons.dart';
import 'bird_watch_screen.dart';
import 'song_scribble.dart';
import 'sonograph_screen.dart';
import '../ui/settings_button.dart';
import '../ui/station_editor.dart';
import 'bird_card.dart';
import 'bird_records.dart' show RangeSeason;
import 'bird_tags.dart';
import 'codex_screen.dart';
import 'collage_view.dart';
import 'conservation_status.dart';
import 'date_range_dialog.dart';
import 'day_picker.dart';
import 'index_view.dart';
import 'landmarks.dart';
import 'passed_view.dart';
import 'plate_library.dart';
import 'reference_audio.dart';
import 'sonograph_grid.dart';
import 'species_sort.dart';
import 'species_traits.dart';
import 'station_feed.dart';
import 'station_filter.dart';
import 'walk_map.dart';
import 'walk_names.dart' show areaOfWalk;
import 'walk_summary_sheet.dart';

/// The plate drawn by Flutter itself instead of the web page: a first
/// version, for Listen here. It has the heading, the collage, the Index of
/// species and a card for each bird, from the sessions on this device.
///
/// This is the web plate (assets/web/index.html) moved across, not a new
/// design: what the page does, this does, and where it does not yet, the
/// list below says so.
///
/// Plates still on their paper are treated one of three ways (Settings >
/// Experimental, PlateStyle): cut out on the device as the web plate does,
/// tinted (multiplied with the page's paper colour) or left as they come.
///
/// The collage (collage_view.dart) is the page's: its packing, its three
/// sizings (by a button), figures that fade in, grow under the pointer with
/// a label beside it, the mark on the latest heard, the glow on one being
/// heard, the page's paper behind, and a height that leaves the index on
/// the same screen. The index (index_view.dart) is the page's too, with the
/// app's fold and session arrows. A bird's card offers its other plates; the one picked
/// is kept.
///
/// The views a to g are the web plate's (Settings.plateMode, shared with
/// it), and the card is its card (bird_card.dart).
///
/// Pinch zoom is the app's (ZoomableCollage), and share and save take a
/// picture of the plate without the buttons, as on the web plate.
///
/// So are the caption, Limit species, and skulls, wings and eggs among a
/// bird's plates (Settings > Display).
///
/// The map button shows the walk on a map in the collage's place
/// (walk_map.dart), as the web plate's map mode.
///
/// Not moved across yet: the map's landmarks (Settings > Map, extras), and
/// remote stations (those still open the web plate).
class NativePlate extends StatefulWidget {
  const NativePlate({super.key, required this.app, required this.openSettings, this.onLoaded});

  final AppState app;
  final VoidCallback openSettings;
  final VoidCallback? onLoaded;

  @override
  State<NativePlate> createState() => _NativePlateState();
}

/// One line of the index: a species and how often it was heard.
class _Row {
  _Row(this.sci, this.common);

  final String sci;
  final String common;
  int count = 0;
  int rawCount = 0;
  int activeMinutes = 0;
  int visits = 0;
  int hoursHeard = 0;
  bool isBat = false;
  double? displayWeight;
  List<String> sources = const [];
  DateTime? last;
}

class _NativePlateState extends State<NativePlate> {
  PlateLibrary? _lib;
  SpeciesTraits? _traits;
  String? _pendingOpenSci;

  // the map's extras, shared by the map and "Passed on the way"
  final _landmarks = LandmarkLookup();

  // Each species' plate once found; null when there is none. A species not
  // in the map yet is still being looked for.
  final Map<String, PlateArt?> _art = {};
  final Set<String> _asking = {};

  // The style those plates were prepared in. A change of style (Settings >
  // Experimental) starts again; [_round] lets answers from before be told
  // apart and dropped.
  PlateStyle? _artStyle;
  bool _artParts = false;
  int _round = 0;

  // The collage on show, as "session|style", once every one of its plates
  // was ready: until then nothing is drawn, so the birds appear in their
  // places rather than arriving one by one and shuffling about.
  String? _revealed;

  // The height of everything but the collage (heading, index, padding),
  // measured after each frame, so the collage can take what is left of the
  // screen. Null until first measured.
  double? _others;
  final _allKey = GlobalKey(), _plateKey = GlobalKey(), _headKey = GlobalKey(), _indexKey = GlobalKey();

  // For the index alone (view c): the heading's and the index's heights.
  double _headH = 0, _indexH = 0;

  // The page stops scrolling while the collage is pinched or zoomed in: the
  // collage ("session|style") that asked. One left behind (a new session
  // while zoomed) asks nothing.
  String? _holdFor;
  static const _padTop = 16.0; // header{padding:1rem ... 0}

  // Room at the bottom for the share button, as the web plate makes for it
  // (--bs-ui-bottom), so the index rises clear of it.
  // Room at the bottom for the buttons there, so nothing sits under them:
  // one row (view and map at the left, calendar and share at the right), and
  // one more above it for the folded index's heading.
  // Set in each build.
  double _bottomRoom = 40 + 8 + 6;

  // How far the page fades out above the bottom buttons.
  static const double _fadeRoom = 20;

  // Below the top buttons (8 from the top, 48 tall), for a view without
  // the heading.
  static const double _buttonsTop = 8 + 48;
  final _shotKey = GlobalKey(), _shareKey = GlobalKey();

  /// The most species drawn on the plate; the rest are in the index only
  /// (the page's maxOnPlate).
  static const maxOnPlate = 200;

  PlateStyle get _style => PlateStyle.named(app.settings.nativePlateStyle);

  /// Which collage is on show: a new session, style, or offer of skulls,
  /// wings and eggs is a new one, prepared afresh before it is drawn.
  String _showingFor(Session? ses) {
    final f = _feed;
    final what = f == null
        ? '${ses?.id}'
        : () {
            final (from, to) = f.range;
            final hourKey = f.day == null && f.span == Span.hour ? ':${f.hourEnd?.millisecondsSinceEpoch ?? 'live'}' : '';
            return 'station:${f.station.id}:${f.span.name}:${ymd(from)}:${ymd(to)}:${f.light.name}$hourKey';
          }();
    return '$what|${_style.name}|${app.settings.nativeParts ? 'parts' : ''}';
  }

  // ---- a remote station ---------------------------------------------------

  /// What the station on show heard (station_feed.dart), while a remote
  /// station is shown; null in Listen here.
  StationFeed? _feed;

  StationFeed? _syncFeed() {
    final s = app.settings;
    final st = s.mode == AppMode.station ? s.station : null;
    final f = _feed;
    if (st == null) {
      f?.dispose();
      return _feed = null;
    }
    if (f != null && f.station.id == st.id && f.station.input == st.input) {
      f.updateStation(st);
      return f;
    }
    f?.dispose();
    // each day shown kept on the phone, as a session (station_archive.dart)
    // (the back days too, when allowed: a phone asks in the calendar)
    return _feed = StationFeed(st, root: app.store.root, keepPast: () => app.settings.keepPastOf(st) ?? false);
  }

  Future<void> _pickCustomRange(StationFeed f) async {
    final (from, to) = f.range;
    final picked = await DateRangeDialog.show(
      context,
      initialStart: from,
      initialEnd: to,
      firstDate: f.since,
      lastDate: DateTime.now(),
      hasData: f.archive == null ? null : (d) => (f.archive!.dayOf(d)?.calls ?? 0) > 0,
    );
    if (picked == null || !mounted) return;
    f.setCustomRange(picked.start, picked.end);
  }

  /// The periods (Hour, Today, Week, Month, All, Custom), as the plate's header
  /// has them: monochrome black ink, active word italic, Custom shown as
  /// the calendar-range icon.
  Widget _spanRow(StationFeed f, {bool short = false}) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final s in Span.values) ...[
            if (s != Span.values.first) SizedBox(width: short ? 10 : 22),
            () {
              final selected = f.day == null && f.span == s;
              final color = selected ? ink : ink.withValues(alpha: 0.72);
              return Semantics(
                button: true,
                label: s == Span.custom ? 'Choose custom date range' : s.label,
                selected: selected,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => s == Span.custom ? _pickCustomRange(f) : f.setSpan(s),
                  child: Padding(
                    padding: EdgeInsets.symmetric(vertical: short ? 6 : 1.6),
                    child: s == Span.custom
                        ? Tooltip(
                            message: 'Custom date range',
                            child: Icon(
                              Symbols.date_range,
                              size: short ? 16 : 17,
                              color: color,
                            ),
                          )
                        : Text(
                            s.short,
                            style: TextStyle(
                              fontFamily: serif,
                              fontSize: short ? 15 : 16,
                              fontStyle: FontStyle.italic,
                              color: selected ? ink : ink.withValues(alpha: 0.62),
                              decoration: selected ? TextDecoration.underline : null,
                              decorationColor: ink,
                            ),
                          ),
                  ),
                ),
              );
            }(),
          ],
        ],
      );

  /// On a phone in remote mode: the active period as a single tappable word
  /// under the weather that cycles Hour → Today → Week → Month → All (or returns to
  /// Hour from a single picked past day / Custom), paired with a Custom range icon.
  Widget _spanCycle(StationFeed f, TextStyle sub) {
    final isPickedPastDay = f.day != null && !sameDay(f.day!, DateTime.now());
    final activeSpan = f.day == null ? f.span : (isPickedPastDay ? null : Span.today);
    final label = activeSpan?.short ?? 'Day';
    final next = activeSpan?.next ?? Span.hour;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          button: true,
          label: 'Period: ${activeSpan?.label ?? f.showing}. Tap for ${next.label}',
          excludeSemantics: true,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              hapticTap();
              f.setSpan(next);
            },
            child: Padding(
              padding: const EdgeInsets.only(top: 2, bottom: 4, right: 8),
              child: Text(
                label,
                style: const TextStyle(
                  fontFamily: serif,
                  fontSize: 15,
                  fontStyle: FontStyle.italic,
                  color: ink,
                  height: 1.35,
                ),
              ),
            ),
          ),
        ),
        Semantics(
          button: true,
          label: 'Choose custom date range',
          excludeSemantics: true,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              hapticTap();
              _pickCustomRange(f);
            },
            child: Padding(
              padding: const EdgeInsets.fromLTRB(4, 2, 12, 4),
              child: Icon(
                Symbols.date_range,
                size: 16,
                color: activeSpan == Span.custom ? ink : ink.withValues(alpha: 0.72),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// The stations button, left of the pill on a remote station: modern
  /// translucent popover matching [SpeciesSortBar] to pick or add a station.
  Future<void> _stationsTap(BuildContext context) async {
    final s = app.settings;
    final current = s.mode == AppMode.station ? s.station?.id : null;
    final activeStation = s.mode == AppMode.station ? s.station : null;
    final picked = await showModernMenu<String>(
      anchorContext: context,
      minWidth: 210,
      items: [
        for (final st in s.stations)
          ModernMenuItem(
            value: st.id,
            icon: Symbols.sensors,
            label: st.name,
            subtitle: st.kind,
            selected: st.id == current,
          ),
        if (activeStation != null)
          const ModernMenuItem(
            value: 'edit_current',
            icon: Symbols.tune,
            label: 'Station filters',
          ),
        const ModernMenuItem(
          value: '+',
          icon: Symbols.add,
          label: 'Add a station',
        ),
      ],
    );
    if (picked == null || !mounted) return;
    if (picked == 'edit_current' && activeStation != null) {
      if (context.mounted) await editStation(context, s, station: activeStation);
      return;
    }
    if (picked == '+') {
      if (context.mounted) await editStation(context, s);
      return;
    }
    s.update((x) {
      x.mode = AppMode.station;
      x.stationId = picked;
      x.plateMode = defaultPlateMode;
      x.nativeSizeBy = 'calls';
    });
    _resetHomeFilters(forRemote: true);
  }

  /// Look for the plates of [rows] not asked for yet.
  void _ensure(List<_Row> rows) {
    final lib = _lib;
    if (lib == null) return;
    final style = _style, parts = app.settings.nativeParts;
    if (style != _artStyle || parts != _artParts) {
      _artStyle = style;
      _artParts = parts;
      lib.parts = parts;
      _round++;
      _art.clear();
      _asking.clear();
    }
    final round = _round;
    for (final r in rows) {
      if (_art.containsKey(r.sci) || !_asking.add(r.sci)) continue;
      lib.plateFor(r.sci, r.common, style).then((art) {
        if (!mounted || round != _round) return;
        _asking.remove(r.sci);
        setState(() => _art[r.sci] = art);
      });
    }
  }

  AppState get app => widget.app;

  int _seenPlateChoicesRev = 0;

  @override
  void initState() {
    super.initState();
    _homeSort = _defaultHomeSort();
    _homeSortAsc = false;
    _seenPlateChoicesRev = app.icloud.plateChoicesRevision;
    app.icloud.addListener(_onIcloudChanged);
    app.settings.addListener(_onSettingsChanged);
    PlateShare.setNotificationTapHandler(_openCardBySci);
    PlateLibrary.open(dataDir: app.dataDir).then((lib) {
      lib.curation = app.curation;
      lib.codexServerUrl = app.settings.codexServerBase;
      lib.familyLookup = (sci) => (_traits ?? SpeciesTraits.active)?.of(sci)?.family;
      if (mounted) {
        setState(() => _lib = lib);
        final pending = _pendingOpenSci;
        if (pending != null) {
          _pendingOpenSci = null;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _openCardBySci(pending);
          });
        }
      } else {
        lib.close();
      }
    });
    SpeciesTraits.open().then((traits) {
      if (mounted) {
        setState(() => _traits = traits);
      } else {
        traits.dispose();
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.onLoaded?.call();
      unawaited(app.geo.ensureToday());
      if (app.settings.recordWeather) {
        unawaited(app.store.backfillWeather(fetchWeather));
      }
    });
  }

  void _onIcloudChanged() {
    final rev = app.icloud.plateChoicesRevision;
    if (rev == _seenPlateChoicesRev) return;
    _seenPlateChoicesRev = rev;
    final lib = _lib;
    if (lib == null) return;
    lib.reloadChoices().then((changed) {
      if (!mounted || changed.isEmpty) return;
      setState(() {
        for (final sci in changed) {
          _art.remove(sci);
          _asking.remove(sci);
        }
      });
    });
  }

  void _onSettingsChanged() {
    final lib = _lib;
    if (lib == null) return;
    final nextUrl = app.settings.codexServerBase;
    if (lib.codexServerUrl != nextUrl) {
      lib.codexServerUrl = nextUrl;
      if (mounted) {
        setState(() {
          _round++;
          _art.clear();
          _asking.clear();
        });
      }
    }
  }

  @override
  void dispose() {
    PlateShare.setNotificationTapHandler(null);
    app.icloud.removeListener(_onIcloudChanged);
    app.settings.removeListener(_onSettingsChanged);
    _landmarks.dispose();
    _noteTimer?.cancel();
    _watchTimer?.cancel();
    _watchTick?.cancel();
    _feed?.dispose();
    _lib?.close();
    _traits?.dispose();
    super.dispose();
  }

  List<_Row> _rows(Session? ses) {
    final f = _feed;
    if (f != null) {
      return [
        for (final s in f.species ?? const <StationSpecies>[])
          if (!app.settings.isIgnoredSpecies(s.common, s.sci))
            _Row(s.sci, s.common)
              ..count = s.count
              ..rawCount = s.rawCount
              ..activeMinutes = s.activeMinutes
              ..visits = s.visits
              ..hoursHeard = distinctClockHoursOf(s.hourly)
              ..isBat = s.isBat
              ..displayWeight = s.displayWeight
              ..sources = s.sources
              ..last = s.last
      ];
    }
    if (ses == null) return [];
    final by = <String, _Row>{};
    final detsBySci = <String, List<Detection>>{};
    for (final d in app.store.forPlate(app.settings.plateModel, session: ses)) {
      if (app.settings.isIgnoredSpecies(d.common, d.sci)) continue;
      final r = by[d.sci] ??= _Row(d.sci, d.common);
      r.count++;
      r.rawCount++;
      if (r.last == null || d.at.isAfter(r.last!)) r.last = d.at;
      detsBySci.putIfAbsent(d.sci, () => []).add(d);
    }
    for (final e in detsBySci.entries) {
      final r = by[e.key]!;
      r.activeMinutes = activeMinutesForDetections(e.value);
      final times = [for (final d in e.value) d.at];
      r.visits = countBouts(times);
    }
    return by.values.toList()
      ..sort((a, b) => b.count != a.count ? b.count - a.count : a.common.compareTo(b.common));
  }

  // ---- notes at the top of the plate, as the web plate's ------------------
  String? _note;
  String? _noteAction;
  VoidCallback? _noteDo;
  bool _noteShown = false;
  Timer? _noteTimer;
  Timer? _watchTimer;
  Timer? _watchTick;
  DateTime? _watchEndsAt;

  /// When opening Finds or Map from Summary, closing it re-opens Summary.
  bool _returnToSummaryFromFinds = false;
  SonographGridMode _findsSonographMode = SonographGridMode.off;
  Session? _summaryReturnSession;

  /// Reverse-geocoded place names and nature/woodland areas for remote stations (by station id).
  final Map<String, String> _stationPlaceNames = {};
  final Map<String, String> _stationPlaceAreas = {};

  /// Resolution multiplier & live zoom scale for high-res decoding and crisp
  /// zoom-scaled labels on collages.
  double _zoomTier = 1.0;
  double _zoomScale = 1.0;

  /// The classic five-species Birdsong sample plate (assets/web/index.html),
  /// shown whenever there are no recordings yet (fresh install, empty session,
  /// or an error) alongside the status or error message.
  static List<_Row> _sampleRows() {
    final now = DateTime.now();
    const spec = [
      (common: 'Northern Cardinal', sci: 'Cardinalis cardinalis', count: 222, h: 13, m: 50),
      (common: 'Blue Jay', sci: 'Cyanocitta cristata', count: 44, h: 13, m: 53),
      (common: 'Snowy Owl', sci: 'Bubo scandiacus', count: 33, h: 13, m: 54),
      (common: 'European Greenfinch', sci: 'Chloris chloris', count: 22, h: 13, m: 55),
      (common: 'Eurasian Blue Tit', sci: 'Cyanistes caeruleus', count: 11, h: 13, m: 54),
    ];
    return [
      for (final s in spec)
        _Row(s.sci, s.common)
          ..count = s.count
          ..last = DateTime(now.year, now.month, now.day, s.h, s.m),
    ];
  }

  /// Whether the shared centred filter & sort modal is open.
  bool _indexSortOpen = false;
  bool _capturingPlate = false;

  /// Shared filter state across Home (View 1 + Index of Species) and No
  /// pecking order. Resets cleanly on launch, return Home, Local/Remote switch,
  /// or Calendar selection.
  String _homeCountBy = 'visits';
  String _homeSort = 'recent';
  bool _homeSortAsc = false;
  bool _homeLabels = false;
  bool _findsLabels = false;
  String _homeSearch = '';
  final Set<String> _homeTags = {};

  String _defaultHomeSort([bool? isRemote]) =>
      (isRemote ?? (app.settings.mode == AppMode.station)) ? 'visits' : 'recent';

  bool get _isHomeFilterDefault =>
      _homeCountBy == 'visits' &&
      _homeSort == _defaultHomeSort() &&
      !_homeSortAsc &&
      !_homeLabels &&
      _homeSearch.trim().isEmpty &&
      _homeTags.isEmpty;

  /// Cached dominant plumage colour key per species (for Colour sort).
  final Map<String, double> _colourKey = {};
  final Set<String> _colourLoading = {};

  /// Cached circular mean activity hour per species for Remote stations
  /// (keyed by "<stationScope>|<sci>").
  final Map<String, double?> _remoteActiveHour = {};
  final Set<String> _remoteActiveLoading = {};
  AppMode? _lastAppMode;

  // Heartbeat trigger: increments whenever a new detection arrives (local or
  // remote) so [_HeartCounter] plays a 2-second red heartbeat animation.
  String? _heartScope;
  int _heartSeenCalls = -1;
  int _heartBeatToken = 0;

  void _checkHeartPulse(String scope, int totalCalls) {
    if (_heartScope != scope) {
      _heartScope = scope;
      _heartSeenCalls = totalCalls;
      return;
    }
    if (totalCalls > _heartSeenCalls) {
      _heartSeenCalls = totalCalls;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _heartBeatToken++);
      });
    } else {
      _heartSeenCalls = totalCalls;
    }
  }

  String? _detectScope;
  final Map<String, ({int count, DateTime? last})> _detectSeen = {};
  final Map<String, int> _detectTriggers = {};
  Map<String, int> _detectTriggersSnapshot = const {};

  void _trackDetectedAnimations(
    String scope,
    List<_Row> all, {
    required bool isLive,
    required bool dataReady,
  }) {
    if (!isLive || !dataReady) {
      if (!isLive || _detectScope != scope) {
        _detectScope = null;
        _detectSeen.clear();
        _detectTriggers.clear();
        _detectTriggersSnapshot = const {};
      }
      return;
    }
    if (_detectScope != scope) {
      _detectScope = scope;
      _detectSeen.clear();
      _detectTriggers.clear();
      _detectTriggersSnapshot = const {};
      for (final r in all) {
        _detectSeen[r.sci] = (count: r.count, last: r.last);
      }
      return;
    }
    var changed = false;
    for (final r in all) {
      final prev = _detectSeen[r.sci];
      final isNewDetection = prev == null ||
          r.count > prev.count ||
          (r.last != null && (prev.last == null || r.last!.isAfter(prev.last!)));
      if (isNewDetection) {
        _detectTriggers[r.sci] = (_detectTriggers[r.sci] ?? 0) + 1;
        changed = true;
      }
      _detectSeen[r.sci] = (count: r.count, last: r.last);
    }
    if (changed) {
      _detectTriggersSnapshot = Map<String, int>.unmodifiable(_detectTriggers);
    }
  }

  String _remoteActivityScope(StationFeed f) {
    final (from, to) = f.range;
    final hourKey = f.day == null && f.span == Span.hour ? ':${f.hourEnd?.millisecondsSinceEpoch ?? 'live'}' : '';
    return '${f.station.id}:${ymd(from)}..${ymd(to)}:${f.light.name}$hourKey';
  }

  void _ensureRemoteActiveHours(StationFeed f, List<_Row> rows) {
    final scope = _remoteActivityScope(f);
    final todo = <StationSpecies>[];
    for (final r in rows) {
      final k = '$scope|${r.sci}';
      if (_remoteActiveHour.containsKey(k) || _remoteActiveLoading.contains(k)) continue;
      final sp = (f.species ?? const <StationSpecies>[]).where((x) => x.sci == r.sci).firstOrNull;
      if (sp != null) todo.add(sp);
    }
    if (todo.isEmpty) return;
    // Fetch up to 4 at a time so we don't flood the station API.
    for (final sp in todo.take(4)) {
      final k = '$scope|${sp.sci}';
      _remoteActiveLoading.add(k);
      f.hourly(sp).then((res) {
        _remoteActiveLoading.remove(k);
        final mean = res == null ? null : circularMeanHour(res.hours);
        _remoteActiveHour[k] = mean;
        if (mounted && _homeSort == 'active') setState(() {});
      }).catchError((Object e) {
        debugPrint('activeHour ${sp.sci}: $e');
        _remoteActiveLoading.remove(k);
        _remoteActiveHour[k] = null;
      });
    }
  }

  Map<String, double> _localActiveHours(Session? ses) {
    if (ses == null) return const {};
    final byHour = <String, List<int>>{};
    for (final d in app.store.forPlate(app.settings.plateModel, session: ses)) {
      if (app.settings.isIgnoredSpecies(d.common, d.sci)) continue;
      (byHour[d.sci] ??= List<int>.filled(24, 0))[d.at.hour]++;
    }
    final out = <String, double>{};
    for (final e in byHour.entries) {
      final m = circularMeanHour(e.value);
      if (m != null) out[e.key] = m;
    }
    return out;
  }

  void _selectHomeCountBy(String mode) {
    setState(() {
      _homeCountBy = mode;
      if (mode == 'visits' && _homeSort == 'calls') {
        _homeSort = 'visits';
      } else if (mode == 'calls' && _homeSort == 'visits') {
        _homeSort = 'calls';
      }
    });
  }

  void _selectHomeSort(String key) {
    final opt = speciesSortOptions.firstWhere(
      (o) => o.key == key,
      orElse: () => speciesSortOptions.first,
    );
    setState(() {
      _homeSort = opt.key;
      _homeSortAsc = opt.defaultAsc;
      if (opt.key == 'visits' || opt.key == 'calls') {
        _homeCountBy = opt.key;
      }
    });
  }

  void _toggleHomePreset(FilterPreset preset) {
    final active = _homeCountBy == preset.countBy &&
        _homeSort == preset.sortKey &&
        _homeSortAsc == preset.ascending &&
        _homeTags.length == preset.tagIds.length &&
        _homeTags.containsAll(preset.tagIds);
    setState(() {
      if (active) {
        _homeTags.clear();
        _homeCountBy = 'visits';
        _homeSort = _defaultHomeSort();
        _homeSortAsc = false;
      } else {
        _homeCountBy = preset.countBy;
        _homeSort = preset.sortKey;
        _homeSortAsc = preset.ascending;
        _homeTags
          ..clear()
          ..addAll(preset.tagIds);
      }
    });
  }

  void _flipHomeSort() => setState(() => _homeSortAsc = !_homeSortAsc);

  /// Resets Home (View 1 + Index of Species) filters to the active mode's
  /// default (`Count = Visits`, sorted by `Latest` locally or `Visits` on a
  /// remote station), clears labels/search/tags, and closes the filter modal.
  void _resetHomeFilters({bool? forRemote, bool notify = false}) {
    if (!mounted) return;
    final defSort = _defaultHomeSort(forRemote);
    if (_homeCountBy != 'visits' ||
        _homeSort != defSort ||
        _homeSortAsc ||
        _homeLabels ||
        _homeSearch.isNotEmpty ||
        _homeTags.isNotEmpty ||
        _findsSonographMode != SonographGridMode.off ||
        _indexSortOpen) {
      setState(() {
        _homeCountBy = 'visits';
        _homeSort = defSort;
        _homeSortAsc = false;
        _homeLabels = false;
        _findsLabels = false;
        _findsSonographMode = SonographGridMode.off;
        _homeSearch = '';
        _homeTags.clear();
        _indexSortOpen = false;
      });
    }
    if (notify) _say('Filter: Reset', seconds: 2);
  }

  void _cycleHomeFilter(Set<String> presentTagIds) {
    final isRemote = app.settings.mode == AppMode.station;
    final defSort = _defaultHomeSort(isRemote);
    final defLabel = isRemote ? 'Visits' : 'Visits · Latest';
    final cycle = <({String label, String countBy, String sortKey, bool asc, Set<String> tags})>[
      (label: defLabel, countBy: 'visits', sortKey: defSort, asc: false, tags: const {}),
      (label: 'Calls', countBy: 'calls', sortKey: 'calls', asc: false, tags: const {}),
      if (!isRemote)
        (label: 'Visits', countBy: 'visits', sortKey: 'visits', asc: false, tags: const {}),
      if (isRemote)
        (label: 'Visits · Latest', countBy: 'visits', sortKey: 'recent', asc: false, tags: const {}),
      (label: 'Wingspan', countBy: 'visits', sortKey: 'wingspan', asc: false, tags: const {}),
      (label: 'Weight', countBy: 'visits', sortKey: 'weight', asc: false, tags: const {}),
      if (presentTagIds.contains('bocc_red'))
        (label: 'Endangered', countBy: 'visits', sortKey: 'visits', asc: false, tags: const {'bocc_red'}),
      if (presentTagIds.contains('bats'))
        (label: 'Bats', countBy: 'visits', sortKey: 'visits', asc: false, tags: const {'bats'}),
      if (presentTagIds.contains('owls'))
        (label: 'Owls', countBy: 'visits', sortKey: 'visits', asc: false, tags: const {'owls'}),
      if (presentTagIds.contains('nocturnal'))
        (label: 'Nocturnal', countBy: 'visits', sortKey: 'visits', asc: false, tags: const {'nocturnal'}),
    ];
    final cur = cycle.indexWhere((e) =>
        _homeCountBy == e.countBy &&
        _homeSort == e.sortKey &&
        _homeSortAsc == e.asc &&
        _homeTags.length == e.tags.length &&
        _homeTags.containsAll(e.tags) &&
        _homeSearch.trim().isEmpty);
    final nextIdx = (cur + 1) % cycle.length;
    final next = cycle[nextIdx];
    setState(() {
      _homeCountBy = next.countBy;
      _homeSort = next.sortKey;
      _homeSortAsc = next.asc;
      _homeSearch = '';
      _homeTags
        ..clear()
        ..addAll(next.tags);
    });
    _say(nextIdx == 0 ? 'Filter: Reset' : 'Filter: ${next.label}', seconds: 2);
  }

  /// Tags present among [rows] (plus any currently selected tags so the user
  /// can always toggle them off).
  List<BirdTag> _availableTagsFor(List<_Row> rows, Set<String> heardSet, {Set<String> keepTagIds = const {}}) {
    final present = <String>{'starred', ...keepTagIds};
    for (final r in rows) {
      for (final t in tagsForSpecies(
        sci: r.sci,
        common: r.common,
        trait: _traits?.of(r.sci),
        likelihoodToday: app.geo.likelihoodToday(r.sci),
        heardByMe: heardSet.contains(r.sci),
        starred: app.settings.isStarred(r.sci),
      )) {
        present.add(t.id);
      }
    }
    return [for (final t in allBirdTags) if (present.contains(t.id)) t];
  }

  /// Per-view text + multi-select Bird Tag filter across common name,
  /// scientific name, taxonomic family & order, native region, and illustrator.
  List<_Row> _filterByQuery(List<_Row> rows, String query,
      {Set<String> tagIds = const {}, Set<String> heardSet = const {}}) {
    Iterable<_Row> out = rows;
    if (tagIds.isNotEmpty) {
      out = out.where((r) => speciesMatchesTags(
            tagIds: tagIds,
            sci: r.sci,
            common: r.common,
            trait: _traits?.of(r.sci),
            likelihoodToday: app.geo.likelihoodToday(r.sci),
            heardByMe: heardSet.contains(r.sci),
            starred: app.settings.isStarred(r.sci),
          ));
    }
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return out.toList();
    final terms = q.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
    if (terms.isEmpty) return out.toList();
    return [
      for (final r in out)
        if (() {
          final t = _traits?.of(r.sci);
          final haystack = [
            r.common,
            r.sci,
            t?.family ?? '',
            t?.order ?? '',
            t?.region ?? '',
            artistOfPlate(_art[r.sci]),
          ].join(' ').toLowerCase();
          return terms.every(haystack.contains);
        }())
          r,
    ];
  }

  void _openDiscoveredBirdsMap() {
    final entries = app.journal.activeEntries(app.settings);
    final byUuid = <String, Session>{
      for (final s in app.store.sessions) s.uuid: s,
    };
    final fallbackCoords = <String, ({double lat, double lon, DateTime when})>{};
    for (final d in app.store.all) {
      final lat = d.lat ?? (d.sessionUuid == null ? null : byUuid[d.sessionUuid!]?.lat);
      final lon = d.lon ?? (d.sessionUuid == null ? null : byUuid[d.sessionUuid!]?.lon);
      if (lat == null || lon == null) continue;
      final prev = fallbackCoords[d.sci];
      if (prev == null || d.at.isAfter(prev.when)) {
        fallbackCoords[d.sci] = (lat: lat, lon: lon, when: d.at);
      }
    }

    final birds = <WalkBird>[];
    final rows = <_Row>[];
    for (final e in entries) {
      final common = app.curation.commonName(e.sci, e.common);
      final row = _Row(e.sci, common)
        ..count = e.count
        ..last = e.lastSeenAt;
      rows.add(row);
      final fb = fallbackCoords[e.sci];
      final lat = e.lat ?? fb?.lat;
      final lon = e.lon ?? fb?.lon;
      if (lat != null && lon != null) {
        birds.add(WalkBird(e.sci, common, LatLng(lat, lon), e.lastSeenAt));
      }
    }
    birds.sort((a, b) => a.when.compareTo(b.when));

    final center = birds.isNotEmpty
        ? birds.last.at
        : (app.geo.location != null ? LatLng(app.geo.location!.$1, app.geo.location!.$2) : null);
    final walk = Walk(
      key: 'journal:${birds.length}',
      trail: const [],
      birds: birds,
      live: false,
      start: entries.isEmpty
          ? DateTime.now()
          : entries.map((e) => e.firstSeenAt).reduce((a, b) => a.isBefore(b) ? a : b),
      place: center,
    );
    _mapFullScreen(
      () => walk,
      rows,
      catalogSpecies: [for (final r in rows) (sci: r.sci, common: r.common)],
    );
  }

  void _openJournal() {
    final lib = _lib;
    final traits = _traits;
    if (lib == null || traits == null) return;
    final f = _feed;
    CodexScreen.openJournal(
      context,
      app: app,
      lib: lib,
      traits: traits,
      stationPlace: f?.place,
      stationName: f?.station.name,
      onOpenDiscoveredMap: _openDiscoveredBirdsMap,
      onExport: _openCurrentExport,
      onOpenSpeciesMap: (sci, common, {required bool nearby, required RangeSeason season, required List<({String sci, String common})> catalog}) {
        final rows = _rows(f == null ? app.store.selected : null);
        _openSpeciesOnMap(
          sci: sci,
          common: common,
          rows: rows,
          nearby: nearby,
          season: season,
          catalogSpecies: catalog,
        );
      },
    );
  }

  /// Tapping a Bird Tag on a BirdCard opens Field Notes for `Heard by me`,
  /// or loads matching species into No pecking order when present in this view.
  void _handleTagTap(BirdTag tag, List<_Row> currentRows, Set<String> heardSet) {
    if (tag.id == 'heard') {
      _openJournal();
      return;
    }
    final matches = _filterByQuery(currentRows, '', tagIds: {tag.id}, heardSet: heardSet);
    if (matches.isNotEmpty) {
      final equalIdx = plateModes.indexWhere((m) => m.key == 'equal') + 1;
      setState(() {
        _homeTags
          ..clear()
          ..add(tag.id);
        _homeSearch = '';
        _indexSortOpen = false;
        _zoomTier = 1.0;
        _zoomScale = 1.0;
      });
      if (equalIdx > 0) {
        app.settings.update((x) {
          x.plateMode = equalIdx;
          x.nativeSizeBy = 'equal';
        });
      }
    }
  }

  void _ensureColours(List<_Row> rows) {
    for (final r in rows) {
      if (_colourKey.containsKey(r.sci) || _colourLoading.contains(r.sci)) continue;
      final art = _art[r.sci];
      if (art == null) continue;
      _colourLoading.add(r.sci);
      unawaited(_computeColourKey(r.sci, art));
    }
  }

  Future<void> _computeColourKey(String sci, PlateArt art) async {
    try {
      final bytes = await art.file.readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes, targetWidth: 24);
      final frame = await codec.getNextFrame();
      final img = frame.image;
      final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      img.dispose();
      codec.dispose();
      if (data == null) {
        _colourKey[sci] = 999;
        return;
      }
      final px = data.buffer.asUint8List();
      // Weighted hue histogram (36 bins) + average lightness for achromatic birds.
      final bins = List<double>.filled(36, 0);
      var chromaSum = 0.0, lumSum = 0.0, count = 0.0;
      for (var i = 0; i + 3 < px.length; i += 4) {
        final a = px[i + 3];
        if (a < 128) continue;
        final r = px[i] / 255.0, g = px[i + 1] / 255.0, b = px[i + 2] / 255.0;
        final hi = math.max(r, math.max(g, b));
        final lo = math.min(r, math.min(g, b));
        final d = hi - lo;
        final l = (hi + lo) / 2;
        // Skip near-paper background pixels
        if (l > 0.90 && d < 0.10) continue;
        lumSum += l;
        count += 1;
        if (d > 0.12) {
          double h;
          if (hi == r) {
            h = ((g - b) / d) % 6;
          } else if (hi == g) {
            h = (b - r) / d + 2;
          } else {
            h = (r - g) / d + 4;
          }
          h = (h * 60 + 360) % 360;
          final bin = (h / 10).floor().clamp(0, 35);
          bins[bin] += d;
          chromaSum += d;
        }
      }
      double key;
      if (count == 0) {
        key = 999;
      } else if (chromaSum / count < 0.07) {
        // Dark/grey/white birds grouped cleanly at the end by lightness
        key = 400 + (lumSum / count) * 100;
      } else {
        var best = 0;
        for (var i = 1; i < 36; i++) {
          if (bins[i] > bins[best]) best = i;
        }
        key = best * 10.0 + (lumSum / count);
      }
      _colourKey[sci] = key;
      if (mounted && _homeSort == 'colour') setState(() {});
    } catch (e) {
      debugPrint('colour $sci: $e');
      _colourKey[sci] = 999;
    } finally {
      _colourLoading.remove(sci);
    }
  }

  String? _indexValueLabel(_Row r, {StationFeed? feed, Map<String, double>? localHours}) {
    switch (_homeSort) {
      case 'wingspan':
        final w = _traits?.of(r.sci)?.wingspanCm;
        return w != null ? formatWingspan(w) : '—';
      case 'weight':
        final g = _traits?.of(r.sci)?.massGrams;
        return g != null ? formatWeight(g) : '—';
      case 'recent':
        return r.last != null ? clock(r.last!) : '—';
      case 'active':
        double? h;
        if (feed != null) {
          final scope = _remoteActivityScope(feed);
          final k = '$scope|${r.sci}';
          if (_remoteActiveHour.containsKey(k)) {
            h = _remoteActiveHour[k];
          } else if (r.last != null) {
            h = r.last!.hour + r.last!.minute / 60.0;
          }
        } else {
          h = localHours?[r.sci];
        }
        if (h == null) return '—';
        final mins = ((h % 24) * 60).round() % (24 * 60);
        return '${(mins ~/ 60).toString().padLeft(2, '0')}:${(mins % 60).toString().padLeft(2, '0')}';
      case 'likely':
        final p = app.geo.likelihoodToday(r.sci);
        return p != null ? '${(p * 100).round()}%' : '—';
      case 'rare':
        final b = boccStatusOf(r.sci);
        if (b == BoccStatus.red) return 'Red';
        if (b == BoccStatus.amber) return 'Amber';
        return switch (_traits?.of(r.sci)?.iucnRank) {
          5 => 'CR',
          4 => 'EN',
          3 => 'VU',
          2 => 'NT',
          1 => 'LC',
          _ => null,
        };
      default:
        return null;
    }
  }

  /// Sort [rows] using the view's own sort key and direction.
  List<_Row> _sortRows(List<_Row> rows, {required String sort, required bool asc, Session? ses, StationFeed? feed}) {
    final dir = asc ? 1 : -1;
    final out = [...rows];
    int cmpOptNum(double? a, double? b, String fallbackA, String fallbackB) {
      if (a == null && b == null) return fallbackA.toLowerCase().compareTo(fallbackB.toLowerCase());
      if (a == null) return 1; // unknowns always stay at the end
      if (b == null) return -1;
      final c = a.compareTo(b);
      return c != 0 ? c * dir : fallbackA.toLowerCase().compareTo(fallbackB.toLowerCase());
    }

    int cmpOptStr(String? a, String? b, String fallbackA, String fallbackB) {
      final aa = (a ?? '').trim().toLowerCase();
      final bb = (b ?? '').trim().toLowerCase();
      if (aa.isEmpty && bb.isEmpty) return fallbackA.toLowerCase().compareTo(fallbackB.toLowerCase());
      if (aa.isEmpty) return 1;
      if (bb.isEmpty) return -1;
      final c = aa.compareTo(bb);
      return c != 0 ? c * dir : fallbackA.toLowerCase().compareTo(fallbackB.toLowerCase());
    }

    switch (sort) {
      case 'recent':
        out.sort((a, b) {
          final c = (a.last ?? DateTime(0)).compareTo(b.last ?? DateTime(0));
          return c != 0 ? c * dir : a.common.toLowerCase().compareTo(b.common.toLowerCase());
        });
      case 'active':
        if (feed != null) {
          _ensureRemoteActiveHours(feed, rows);
          final scope = _remoteActivityScope(feed);
          double? hourOf(_Row r) {
            final k = '$scope|${r.sci}';
            if (_remoteActiveHour.containsKey(k)) return _remoteActiveHour[k];
            final t = r.last;
            return t == null ? null : t.hour + t.minute / 60.0;
          }
          out.sort((a, b) => cmpOptNum(hourOf(a), hourOf(b), a.common, b.common));
        } else {
          final map = _localActiveHours(ses);
          out.sort((a, b) => cmpOptNum(map[a.sci], map[b.sci], a.common, b.common));
        }
      case 'name':
        out.sort((a, b) => a.common.toLowerCase().compareTo(b.common.toLowerCase()) * dir);
      case 'family':
        _traits?.wantGbif(rows.map((r) => r.sci));
        out.sort((a, b) {
          final ka = _traits?.of(a.sci)?.taxonomicKey(a.sci) ?? 'zzz|zzz|${a.sci.toLowerCase()}';
          final kb = _traits?.of(b.sci)?.taxonomicKey(b.sci) ?? 'zzz|zzz|${b.sci.toLowerCase()}';
          return ka.compareTo(kb) * dir;
        });
      case 'rare':
        _traits?.wantRarity(rows.map((r) => r.sci));
        out.sort((a, b) => cmpOptNum(
            _traits?.of(a.sci)?.rarityScore, _traits?.of(b.sci)?.rarityScore, a.common, b.common));
      case 'weight':
        _traits?.wantWikidata(rows.map((r) => r.sci));
        out.sort((a, b) => cmpOptNum(
            _traits?.of(a.sci)?.massGrams, _traits?.of(b.sci)?.massGrams, a.common, b.common));
      case 'wingspan':
        _traits?.wantWikidata(rows.map((r) => r.sci));
        out.sort((a, b) => cmpOptNum(
            _traits?.of(a.sci)?.wingspanCm, _traits?.of(b.sci)?.wingspanCm, a.common, b.common));
      case 'region':
        _traits?.wantWikidata(rows.map((r) => r.sci));
        out.sort((a, b) => cmpOptStr(
            _traits?.of(a.sci)?.region, _traits?.of(b.sci)?.region, a.common, b.common));
      case 'artist':
        out.sort((a, b) => cmpOptStr(
            artistOfPlate(_art[a.sci]), artistOfPlate(_art[b.sci]), a.common, b.common));
      case 'colour':
        _ensureColours(rows);
        out.sort((a, b) {
          final ta = _colourKey[a.sci];
          final tb = _colourKey[b.sci];
          final ka = (ta != null && ta != 999) ? ta : _traits?.of(a.sci)?.colourSortKey;
          final kb = (tb != null && tb != 999) ? tb : _traits?.of(b.sci)?.colourSortKey;
          return cmpOptNum(ka, kb, a.common, b.common);
        });
      case 'likely':
        out.sort((a, b) => cmpOptNum(
            app.geo.likelihoodToday(a.sci), app.geo.likelihoodToday(b.sci), a.common, b.common));
      case 'visits':
        out.sort((a, b) {
          final va = a.visits > 0 ? a.visits : a.count;
          final vb = b.visits > 0 ? b.visits : b.count;
          final c = va.compareTo(vb);
          if (c != 0) return c * dir;
          final cc = a.count.compareTo(b.count);
          return cc != 0 ? cc * dir : a.common.toLowerCase().compareTo(b.common.toLowerCase());
        });
      default: // 'calls'
        out.sort((a, b) {
          final c = a.count.compareTo(b.count);
          return c != 0 ? c * dir : a.common.toLowerCase().compareTo(b.common.toLowerCase());
        });
    }
    return out;
  }

  void _say(String text, {String? action, VoidCallback? onAction, int seconds = 3}) {
    if (!mounted) return;
    _noteTimer?.cancel();
    setState(() {
      _note = text;
      _noteAction = action;
      _noteDo = onAction;
      _noteShown = true;
    });
    _noteTimer = Timer(Duration(seconds: seconds), () {
      if (mounted) setState(() => _noteShown = false);
    });
  }

  // ---- the walk on a map, in place of the collage --------------------------

  void _goHome() {
    if (app.settings.mode == AppMode.listen && app.store.sessions.isNotEmpty) {
      app.store.select(app.store.sessions.last);
    } else if (_feed != null && (_feed!.day != null || _feed!.span != Span.hour || _feed!.hourEnd != null)) {
      _feed!.setSpan(Span.hour);
    }
    final defSort = _defaultHomeSort();
    if (_indexSortOpen || _zoomTier != 1.0 || _zoomScale != 1.0 ||
        _homeCountBy != 'visits' ||
        _homeSort != defSort || _homeSortAsc || _homeLabels || _homeSearch.isNotEmpty || _homeTags.isNotEmpty) {
      setState(() {
        _indexSortOpen = false;
        _homeCountBy = 'visits';
        _homeSort = defSort;
        _homeSortAsc = false;
        _homeLabels = false;
        _findsLabels = false;
        _homeSearch = '';
        _homeTags.clear();
        _zoomTier = 1.0;
        _zoomScale = 1.0;
      });
    }
    app.settings.update((x) {
      x.plateMode = defaultPlateMode;
      x.nativeSizeBy = x.mode == AppMode.station ? 'calls' : 'time';
    });
  }

  /// Jumps straight to the local session with the highest distinct species count.
  void _openBestSession() {
    final model = app.settings.plateModel;
    Session? best;
    var bestCount = 0;
    for (final ses in app.store.sessions) {
      final count = {
        for (final d in app.store.forPlate(model, session: ses))
          if (!app.settings.isIgnoredSpecies(d.common, d.sci)) d.sci
      }.length;
      if (count > bestCount || (count == bestCount && count > 0 && best != null && ses.start.isAfter(best.start))) {
        best = ses;
        bestCount = count;
      }
    }
    if (best != null) app.store.select(best);
    final defSort = _defaultHomeSort(false);
    if (_indexSortOpen || _zoomTier != 1.0 || _zoomScale != 1.0 ||
        _homeCountBy != 'visits' ||
        _homeSort != defSort || _homeSortAsc || _homeLabels || _homeSearch.isNotEmpty || _homeTags.isNotEmpty) {
      setState(() {
        _indexSortOpen = false;
        _homeCountBy = 'visits';
        _homeSort = defSort;
        _homeSortAsc = false;
        _homeLabels = false;
        _findsLabels = false;
        _homeSearch = '';
        _homeTags.clear();
        _zoomTier = 1.0;
        _zoomScale = 1.0;
      });
    }
    app.settings.update((x) {
      x.mode = AppMode.listen;
      x.plateMode = defaultPlateMode;
      x.nativeSizeBy = 'time';
    });
    if (best != null && app.settings.autoShowSummary) {
      final target = best;
      Future<void>.microtask(() {
        if (mounted && app.store.selected?.uuid == target.uuid) {
          unawaited(_openFieldSummary(localSession: target));
        }
      });
    }
  }

  /// Opens the full-screen sonograph (landscape on phones). For local sessions
  /// this opens in Live (when recording) or Replay mode; for remote stations it
  /// opens in Replay mode over the station's calls for the active day.
  Future<void> _openSonograph() {
    final activeFeed = _feed;
    return Navigator.of(context).push(PageRouteBuilder<void>(
      fullscreenDialog: true,
      transitionDuration: const Duration(milliseconds: 180),
      reverseTransitionDuration: const Duration(milliseconds: 140),
      transitionsBuilder: (_, a, __, child) => FadeTransition(opacity: a, child: child),
      pageBuilder: (context, _, __) => FullScreenSonograph(
        app: app,
        feed: activeFeed,
        initialMode: activeFeed != null
            ? SonographViewMode.replay
            : (app.engine.running ? SonographViewMode.live : SonographViewMode.replay),
        artOf: (sci) => _art[sci],
        onOpenCalendar: _pickDay,
        onExport: _openCurrentExport,
        traits: _traits,
        onOpenSpecies: _openCardBySci,
      ),
    ));
  }

  void _openCardBySci(String sci) {
    final cleanSci = sci.trim();
    if (!mounted || cleanSci.isEmpty) return;
    if (_lib == null) {
      _pendingOpenSci = cleanSci;
      return;
    }
    final ses = _feed == null ? app.store.selected : null;
    final hit = _rows(ses).where((r) => r.sci == cleanSci).firstOrNull;
    if (hit != null) {
      final dets = ses == null ? null : app.store.forPlate(app.settings.plateModel, session: ses);
      _openCard(hit, heard: dets);
      return;
    }
    final allMatches = [
      for (final d in app.store.all)
        if (d.sci == cleanSci) d,
    ]..sort((a, b) => b.at.compareTo(a.at));
    if (allMatches.isNotEmpty) {
      final latest = allMatches.first;
      final row = _Row(cleanSci, latest.common)
        ..count = allMatches.length
        ..last = latest.at;
      _openCard(row, heard: allMatches);
      return;
    }
    final j = app.journal.entries[cleanSci];
    final common = app.curation.commonName(cleanSci, j?.common ?? cleanSci);
    _openCard(_Row(cleanSci, common), isSample: j == null);
  }

  void _openFinds({bool returnToSummary = false, Session? summarySession}) {
    final idx = plateModes.indexWhere((m) => m.key == 'equal');
    if (idx < 0) return;
    _returnToSummaryFromFinds = returnToSummary;
    _summaryReturnSession = returnToSummary ? summarySession : null;
    app.settings.update((x) {
      x.plateMode = idx + 1;
      x.nativeSizeBy = 'equal';
    });
  }

  ({String sci, String common})? _rarestOf(Iterable<({String sci, String common, int count})> items) {
    final list = items.toList();
    if (list.isEmpty) return null;
    ({String sci, String common})? best;
    var bestScore = double.infinity;
    var bestCalls = 1 << 30;
    for (final it in list) {
      var score = _traits?.of(it.sci)?.rarityScore;
      if (score == null) {
        final bocc = boccStatusOf(it.sci);
        if (bocc == BoccStatus.red) {
          score = 100.0;
        } else if (bocc == BoccStatus.amber) {
          score = 200.0;
        } else {
          score = 500.0;
        }
      }
      if (score < bestScore || (score == bestScore && it.count < bestCalls)) {
        bestScore = score;
        bestCalls = it.count;
        best = (sci: it.sci, common: it.common);
      }
    }
    return best;
  }

  Future<void> _openStationExport(
    BuildContext ctx, {
    required Station station,
    required String dateLabel,
    required DateTime start,
    required List<StationSpecies> species,
    required List<StationCall>? calls,
    required (double, double)? place,
    required Map<String, dynamic>? weather,
  }) async {
    if (species.isEmpty && (calls == null || calls.isEmpty)) {
      _say('Nothing heard in this period yet.');
      return;
    }
    final records = [
      for (final c in calls ?? const <StationCall>[])
        EcologicalRecord.fromStationCall(c, station, place: place),
    ];
    final hourlySp = List<int>.filled(24, 0);
    final hourlyCalls = List<int>.filled(24, 0);
    final hourlyMinBins = List.generate(24, (_) => <int>{});
    var hasHourly = false;
    for (final s in species) {
      if (s.hourly != null && s.hourly!.length == 24) {
        hasHourly = true;
        for (var h = 0; h < 24; h++) {
          if (s.hourly![h] > 0) {
            hourlySp[h]++;
            hourlyCalls[h] += s.hourly![h];
          }
        }
      }
    }
    for (final c in calls ?? const <StationCall>[]) {
      hourlyMinBins[c.at.hour].add(c.at.millisecondsSinceEpoch ~/ 60000);
    }
    await EcologicalExportDialog.show(
      ctx,
      records: records,
      locationName: station.name,
      dateLabel: dateLabel,
      start: start,
      lat: place?.$1,
      lon: place?.$2,
      species: [
        for (final s in species)
          ChecklistSpecies(
            sci: s.sci,
            common: app.curation.commonName(s.sci, s.common),
            count: s.count,
            activeMinutes: s.activeMinutes,
            isBat: s.isBat,
          ),
      ],
      hourlySpecies: hasHourly ? hourlySp : null,
      hourlyActiveMinutes: calls != null ? [for (final b in hourlyMinBins) b.length] : null,
      hourlyCalls: hasHourly ? hourlyCalls : null,
      weather: weather,
      verifierName: app.settings.verifierName,
    );
  }

  Future<void> _openCurrentExport(BuildContext ctx, {Session? localSession}) async {
    final f = localSession != null ? null : _feed;
    if (f != null) {
      final species = [
        for (final s in f.species ?? const <StationSpecies>[])
          if (!app.settings.isIgnoredSpecies(s.common, s.sci)) s,
      ];
      final calls = f.dayCalls == null
          ? null
          : [
              for (final c in f.dayCalls!)
                if (!app.settings.isIgnoredSpecies(c.common, c.sci)) c,
            ];
      await _openStationExport(
        ctx,
        station: f.station,
        dateLabel: f.dates,
        start: f.hourWindow?.$1 ?? f.day ?? f.range.$1,
        species: species,
        calls: calls,
        place: f.place,
        weather: f.weather,
      );
      return;
    }

    final ses = localSession ?? app.store.selected;
    if (ses == null) {
      _say('Nothing recorded yet.');
      return;
    }
    final dets = [
      for (final d in app.store.forPlate(app.settings.plateModel, session: ses))
        if (!app.settings.isIgnoredSpecies(d.common, d.sci)) d,
    ];
    final records = [for (final d in dets) EcologicalRecord.fromLocal(d, ses)];
    final hourlySpSets = List.generate(24, (_) => <String>{});
    final hourlyCalls = List<int>.filled(24, 0);
    final hourlyMinBins = List.generate(24, (_) => <int>{});
    final bySci = <String, ({String common, int count, List<Detection> list})>{};
    for (final d in dets) {
      hourlyCalls[d.at.hour]++;
      final endAt = d.endAt != null && d.endAt!.isAfter(d.at) ? d.endAt! : d.at;
      final startMin = d.at.millisecondsSinceEpoch ~/ 60000;
      final endMin = endAt.millisecondsSinceEpoch ~/ 60000;
      for (var bin = startMin; bin <= endMin; bin++) {
        final h = DateTime.fromMillisecondsSinceEpoch(bin * 60000).hour;
        hourlySpSets[h].add(d.sci);
        hourlyMinBins[h].add(bin);
      }
      final prev = bySci[d.sci];
      if (prev == null) {
        bySci[d.sci] = (
          common: app.curation.commonName(d.sci, d.common),
          count: 1,
          list: [d],
        );
      } else {
        prev.list.add(d);
        bySci[d.sci] = (common: prev.common, count: prev.count + 1, list: prev.list);
      }
    }
    final end = ses.end ?? (dets.isEmpty ? ses.start : dets.map((d) => d.at).reduce((a, b) => a.isAfter(b) ? a : b));
    final path = [for (final p in ses.track) (p.lat, p.lon)];
    await EcologicalExportDialog.show(
      ctx,
      records: records,
      locationName: ses.placeName ?? 'Local walk',
      dateLabel: day(ses.start),
      start: ses.start,
      duration: end.difference(ses.start),
      distanceKm: path.length >= 2 ? trackDistanceKm(ses.track) : null,
      lat: ses.lat,
      lon: ses.lon,
      species: [
        for (final e in bySci.entries)
          ChecklistSpecies(
            sci: e.key,
            common: e.value.common,
            count: e.value.count,
            activeMinutes: activeMinutesForDetections(e.value.list),
          ),
      ],
      hourlySpecies: [for (final s in hourlySpSets) s.length],
      hourlyActiveMinutes: [for (final b in hourlyMinBins) b.length],
      hourlyCalls: hourlyCalls,
      weather: ses.weather,
      verifierName: app.settings.verifierName,
    );
  }

  ({String sci, String common, String reason, File? file, String? url, File? audioFile, String? audioUrl})?
      _pickFeaturedRemoteSonograph(
    FieldNoteSummary summary,
    List<StationCall>? calls,
  ) {
    if (calls == null || calls.isEmpty) return null;
    final candidates = <({String sci, String common, String reason})>[
      for (final s in summary.redListSpecies) (sci: s.sci, common: s.common, reason: 'Red-listed'),
      for (final s in summary.amberListSpecies) (sci: s.sci, common: s.common, reason: 'Amber-listed'),
      if (summary.rarestSpecies != null)
        (sci: summary.rarestSpecies!.sci, common: summary.rarestSpecies!.common, reason: 'Rarest'),
    ];
    for (final c in candidates) {
      for (final call in calls) {
        if (call.sci == c.sci && call.spectrogramUrl != null && call.spectrogramUrl!.isNotEmpty) {
          return (
            sci: c.sci,
            common: c.common,
            reason: c.reason,
            file: null,
            url: call.spectrogramUrl,
            audioFile: null,
            audioUrl: call.audioUrl,
          );
        }
      }
    }
    return null;
  }

  ({String sci, String common, String reason, File? file, String? url, File? audioFile, String? audioUrl})?
      _pickFeaturedLocalSonograph(
    FieldNoteSummary summary,
    List<Detection> dets,
  ) {
    final candidates = <({String sci, String common, String reason})>[
      for (final s in summary.redListSpecies) (sci: s.sci, common: s.common, reason: 'Red-listed'),
      for (final s in summary.amberListSpecies) (sci: s.sci, common: s.common, reason: 'Amber-listed'),
      if (summary.rarestSpecies != null)
        (sci: summary.rarestSpecies!.sci, common: summary.rarestSpecies!.common, reason: 'Rarest'),
    ];
    for (final c in candidates) {
      for (final d in dets) {
        if (d.sci == c.sci && d.hasClip) {
          final file = app.store.spectrogramFileOf(d);
          if (file.existsSync()) {
            final clipFile = app.store.clipFileOf(d);
            return (
              sci: c.sci,
              common: c.common,
              reason: c.reason,
              file: file,
              url: null,
              audioFile: clipFile.existsSync() ? clipFile : null,
              audioUrl: null,
            );
          }
        }
      }
    }
    return null;
  }

  Future<void> _openFieldSummary({Session? localSession}) async {
    final f = localSession != null ? null : _feed;
    if (f != null) {
      final species = [
        for (final s in f.species ?? const <StationSpecies>[])
          if (!app.settings.isIgnoredSpecies(s.common, s.sci)) s,
      ];
      if (species.isEmpty) {
        _say('Nothing heard in this period yet.');
        return;
      }
      final snapshotDates = f.dates;
      final snapshotWeather = f.weather;
      final snapshotPlace = f.place;
      final (rFrom, rTo) = f.range;
      final snapshotStart = f.hourWindow?.$1 ?? f.day ?? rFrom;
      final snapshotIsSingleDay = f.hourWindow != null || sameDay(rFrom, rTo);
      final snapshotDayCalls = f.dayCalls == null
          ? null
          : [
              for (final c in f.dayCalls!)
                if (!app.settings.isIgnoredSpecies(c.common, c.sci)) c,
            ];
      var stationPlaceName = _stationPlaceNames[f.station.id];
      var stationPlaceArea = _stationPlaceAreas[f.station.id];
      if (snapshotPlace != null && (stationPlaceName == null || stationPlaceArea == null)) {
        if (stationPlaceName == null) {
          final resolved = await nearestPlace(snapshotPlace.$1, snapshotPlace.$2);
          if (!mounted || _feed != f) return;
          if (resolved != null) {
            _stationPlaceNames[f.station.id] = resolved;
            stationPlaceName = resolved;
          }
        }
        if (stationPlaceArea == null) {
          final resolvedArea = await areaOfWalk([snapshotPlace]);
          if (!mounted || _feed != f) return;
          if (resolvedArea != null) {
            _stationPlaceAreas[f.station.id] = resolvedArea;
            stationPlaceArea = resolvedArea;
          }
        }
      }
      final rarest = _rarestOf([
        for (final s in species)
          (sci: s.sci, common: app.curation.commonName(s.sci, s.common), count: s.count),
      ]);
      final summary = FieldNoteSummary.fromStationDay(
        station: f.station,
        dateLabel: snapshotDates,
        species: species,
        calls: snapshotDayCalls,
        weather: snapshotWeather,
        stationPlace: snapshotPlace,
        placeName: stationPlaceName,
        placeArea: stationPlaceArea,
        rarestSpecies: rarest,
        isSingleDay: snapshotIsSingleDay,
        displayName: (sci, fallback) => app.curation.commonName(sci, fallback),
      );
      final featuredSonograph = _pickFeaturedRemoteSonograph(summary, snapshotDayCalls);
      if (!mounted) return;
      await WalkSummarySheet.show(
        context,
        summary: summary,
        artOf: (sci) => _art[sci],
        loadArt: _lib == null ? null : (sci, common) => _lib!.plateFor(sci, common, _style),
        featuredSonograph: featuredSonograph,
        loadSonograph: featuredSonograph != null
            ? null
            : (sci) async {
                final sp = species.where((s) => s.sci == sci).firstOrNull;
                if (sp == null) return null;
                final recs = await f.recordings(sp);
                final match = recs
                    .where((r) => r.spectrogramUrl != null && r.spectrogramUrl!.isNotEmpty)
                    .firstOrNull;
                if (match == null) return null;
                return (file: null, url: match.spectrogramUrl, audioFile: null, audioUrl: match.audioUrl);
              },
        onOpenSpecies: (sci) {
          final row = _rows(null).where((r) => r.sci == sci).firstOrNull;
          if (row != null) _openCard(row);
        },
        onOpenMap: () => unawaited(_openMap(f, _rows(null))),
        onOpenFinds: () => _openFinds(returnToSummary: true),
        canStepPrev: f.canStepBack,
        canStepNext: f.canStepOn,
        onStepPrev: () {
          f.stepDay(-1);
          unawaited(_openStationSummaryWhenReady(f, force: true));
        },
        onStepNext: () {
          f.stepDay(1);
          unawaited(_openStationSummaryWhenReady(f, force: true));
        },
        onOpenCalendar: () => unawaited(_pickDay(forceSummary: true, popExistingSummaryOnPick: true)),
        onExport: (ctx) => _openStationExport(
          ctx,
          station: f.station,
          dateLabel: snapshotDates,
          start: snapshotStart,
          species: species,
          calls: snapshotDayCalls,
          place: snapshotPlace,
          weather: snapshotWeather,
        ),
      );
      return;
    }

    final ses = localSession ?? app.store.selected;
    if (ses == null) {
      _say('Nothing recorded yet.');
      return;
    }
    final dets = [
      for (final d in app.store.forPlate(app.settings.plateModel, session: ses))
        if (!app.settings.isIgnoredSpecies(d.common, d.sci)) d,
    ];
    if (dets.isEmpty) {
      _say('No species recorded in this walk yet.');
      return;
    }
    var sessionChanged = false;
    if (ses.hasPlace && (ses.placeName == null || ses.placeName!.isEmpty)) {
      final resolved = await nearestPlace(ses.lat!, ses.lon!);
      if (!mounted) return;
      if (resolved != null && resolved.isNotEmpty) {
        ses.placeName = resolved;
        sessionChanged = true;
      }
    }
    if (ses.hasPlace && ses.placeArea == null) {
      final path = ses.track.isNotEmpty ? [for (final p in ses.track) (p.lat, p.lon)] : [(ses.lat!, ses.lon!)];
      final resolvedArea = await areaOfWalk(path);
      if (!mounted) return;
      if (resolvedArea != null) {
        ses.placeArea = resolvedArea;
        sessionChanged = true;
      }
    }
    if (ses.hasPlace && ses.weather == null && app.settings.recordWeather) {
      final w = await fetchWeather(ses.lat!, ses.lon!, at: ses.start);
      if (!mounted) return;
      if (w != null) {
        ses.weather = w;
        sessionChanged = true;
      }
    }
    if (sessionChanged) unawaited(app.store.saveSession(ses));
    final sesCounts = <String, ({String common, int count})>{};
    for (final d in dets) {
      final prev = sesCounts[d.sci];
      sesCounts[d.sci] = prev == null
          ? (common: app.curation.commonName(d.sci, d.common), count: 1)
          : (common: prev.common, count: prev.count + 1);
    }
    final rarest = _rarestOf([
      for (final e in sesCounts.entries) (sci: e.key, common: e.value.common, count: e.value.count),
    ]);
    final sesIndex = app.store.sessions.indexOf(ses);
    final sesCount = app.store.sessions.length;
    final summary = FieldNoteSummary.fromLocalSession(
      session: ses,
      detections: dets,
      journal: app.journal,
      sessionNumber: sesIndex >= 0 ? sesIndex + 1 : null,
      rarestSpecies: rarest,
      displayName: (sci, fallback) => app.curation.commonName(sci, fallback),
    );
    final featuredSonograph = _pickFeaturedLocalSonograph(summary, dets);
    if (!mounted) return;
    await WalkSummarySheet.show(
      context,
      summary: summary,
      artOf: (sci) => _art[sci],
      loadArt: _lib == null ? null : (sci, common) => _lib!.plateFor(sci, common, _style),
      featuredSonograph: featuredSonograph,
      onOpenSpecies: (sci) {
        final row = _rows(ses).where((r) => r.sci == sci).firstOrNull;
        if (row != null) _openCard(row, heard: dets);
      },
      onOpenMap: () => unawaited(_openMap(null, _rows(ses))),
      onOpenFinds: () => _openFinds(returnToSummary: true, summarySession: ses),
      canStepPrev: sesIndex > 0,
      canStepNext: sesIndex >= 0 && sesIndex < sesCount - 1,
      onStepPrev: () {
        app.store.step(-1);
        final next = app.store.selected;
        if (next != null) unawaited(_openFieldSummary(localSession: next));
      },
      onStepNext: () {
        app.store.step(1);
        final next = app.store.selected;
        if (next != null) unawaited(_openFieldSummary(localSession: next));
      },
      onOpenCalendar: () => unawaited(_pickDay(forceSummary: true, popExistingSummaryOnPick: true)),
      onExport: (ctx) => _openCurrentExport(ctx, localSession: ses),
    );
  }

  /// The map step of the view cycle (and Quick Launch -> Map): opens the walk
  /// or station in full-screen map mode, zoomed close to the trail. Closing
  /// returns to View 1, or back to Summary when opened from Summary.
  Future<void> _openMap(
    StationFeed? feed,
    List<_Row> rows, {
    bool returnToSummary = false,
    Session? summarySession,
  }) async {
    final store = app.store;
    if (feed == null && store.selected == null) {
      return;
    }
    if (app.settings.showMap) app.settings.update((x) => x.showMap = false);
    await _mapFullScreen(
      () => feed != null
          ? Walk.station(feed.station.name, feed.place)
          : (store.selected == null
              ? null
              : Walk.of(store, store.selected!, app.settings.plateModel,
                  ignore: app.settings.isIgnoredSpecies)),
      rows,
    );
    if (returnToSummary && mounted) {
      unawaited(_openFieldSummary(localSession: summarySession));
    }
  }

  /// The calendar button (day_picker.dart): picking a session or station day
  /// always opens the default view (Local or Remote) with Index of Species
  /// expanded and Home filters reset to off. Returns true when a day/session
  /// was selected.
  Future<bool> _pickDay({bool forceSummary = false, bool popExistingSummaryOnPick = false}) async {
    final f = _feed;
    if (f != null) {
      // a station: any day since its records began
      final st = f.station;
      final picked = await StationDayPicker.show(
        context,
        StationDayPicker(
          feed: f,
          keepPast: app.settings.keepPastOf(st),
          onKeepPast: (v) {
            app.settings.update((x) => x.stationKeepPast[st.id] = v);
            if (v) f.archive?.fill();
          },
        ),
      );
      if (picked == null || !mounted) return false;
      if (popExistingSummaryOnPick) {
        await Navigator.of(context).maybePop();
        if (!mounted) return false;
      }
      f.setDay(picked);
      setState(() {
        _indexSortOpen = false;
        _homeCountBy = 'visits';
        _homeSort = 'visits';
        _homeSortAsc = false;
        _homeLabels = false;
        _findsLabels = false;
        _homeSearch = '';
        _homeTags.clear();
        _zoomTier = 1.0;
        _zoomScale = 1.0;
      });
      app.settings.update((x) {
        x.plateMode = defaultPlateMode;
        x.nativeSizeBy = 'calls';
        x.nativeIndexFolded = false;
      });
      if (forceSummary || app.settings.autoShowSummary) {
        unawaited(_openStationSummaryWhenReady(f, force: forceSummary));
      }
      return true;
    }
    final store = app.store;
    final model = app.settings.plateModel;
    final picked = await DayPicker.show(
      context,
      DayPicker(
        store: store,
        shown: store.selected,
        speciesIn: (x) => {
          for (final d in store.forPlate(model, session: x))
            if (!app.settings.isIgnoredSpecies(d.common, d.sci)) d.sci
        }.length,
      ),
    );
    if (picked == null || !mounted) return false;
    if (popExistingSummaryOnPick) {
      await Navigator.of(context).maybePop();
      if (!mounted) return false;
    }
    store.select(picked);
    setState(() {
      _indexSortOpen = false;
      _homeCountBy = 'visits';
      _homeSort = 'recent';
      _homeSortAsc = false;
      _homeLabels = false;
      _findsLabels = false;
      _homeSearch = '';
      _homeTags.clear();
      _zoomTier = 1.0;
      _zoomScale = 1.0;
    });
    app.settings.update((x) {
      x.plateMode = defaultPlateMode;
      x.nativeSizeBy = 'time';
      x.nativeIndexFolded = false;
    });
    if (forceSummary || app.settings.autoShowSummary) {
      Future<void>.microtask(() {
        if (mounted && app.store.selected?.uuid == picked.uuid) {
          unawaited(_openFieldSummary(localSession: picked));
        }
      });
    }
    return true;
  }

  Future<void> _openStationSummaryWhenReady(StationFeed f, {bool force = false}) async {
    var timedOut = false;
    if (f.loading) {
      final done = Completer<void>();
      void onFeed() {
        if (!f.loading && !done.isCompleted) done.complete();
      }

      f.addListener(onFeed);
      try {
        await done.future.timeout(
          const Duration(seconds: 6),
          onTimeout: () {
            timedOut = true;
          },
        );
      } finally {
        f.removeListener(onFeed);
      }
    }
    if (timedOut || f.loading || !mounted || _feed != f || (!force && !app.settings.autoShowSummary)) {
      return;
    }
    final hasSpecies = (f.species ?? const <StationSpecies>[]).any(
      (s) => !app.settings.isIgnoredSpecies(s.common, s.sci),
    );
    if (hasSpecies) {
      await _openFieldSummary();
    }
  }

  /// A cross on the map: the bird's card, from this session's row when it
  /// has one, else from what the walk heard (a bird from another part of
  /// the same walk), as the web map's openBird.
  /// Opens the full-screen map focused on a specific species' seasonal range
  /// or nearby wild sightings (triggered from BirdCard in Home, No pecking
  /// order, or Codex).
  Future<void> _openSpeciesOnMap({
    required String sci,
    required String common,
    required List<_Row> rows,
    required bool nearby,
    RangeSeason season = RangeSeason.seasonal,
    List<({String sci, String common})> catalogSpecies = const [],
  }) {
    final f = _feed;
    final store = app.store;
    return _mapFullScreen(
      () {
        if (f != null) return Walk.station(f.station.name, f.place);
        if (store.selected != null) {
          return Walk.of(store, store.selected!, app.settings.plateModel,
              ignore: app.settings.isIgnoredSpecies);
        }
        final loc = app.geo.location;
        return loc == null ? null : Walk.station(app.geo.locationLabel ?? 'Here', loc);
      },
      rows,
      initialFocusSpecies: (sci: sci, common: common),
      initialSeason: season,
      initialShowNearby: nearby,
      initialWorldZoom: !nearby,
      catalogSpecies: catalogSpecies,
    );
  }

  /// The map on a page of its own, the whole screen (for small screens):
  /// the same walk (kept up to date while listening), extras and search;
  /// its button or Escape closes it, and a bird's cross opens the bird's
  /// card over it. "Passed on the way" sits on the map at the bottom and
  /// opens the list (Ed, 23 Nov).
  Future<void> _mapFullScreen(
    Walk? Function() walk,
    List<_Row> rows, {
    ({String sci, String common})? initialFocusSpecies,
    RangeSeason initialSeason = RangeSeason.seasonal,
    bool initialShowNearby = false,
    bool initialWorldZoom = false,
    List<({String sci, String common})> catalogSpecies = const [],
  }) {
    final mapShotKey = GlobalKey();
    final mapShareKey = GlobalKey();
    Future<Uint8List?> mapPicture() async {
      final box = mapShotKey.currentContext?.findRenderObject();
      if (box is! RenderRepaintBoundary) return null;
      final ratio = screenshotPixelRatio(box.size, MediaQuery.devicePixelRatioOf(context));
      final image = await box.toImage(pixelRatio: ratio);
      try {
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        return png?.buffer.asUint8List();
      } finally {
        image.dispose();
      }
    }

    Future<void> shareMap() async {
      final box = mapShareKey.currentContext?.findRenderObject() as RenderBox?;
      final from = box == null ? null : box.localToGlobal(Offset.zero) & box.size;
      var ok = false;
      try {
        final png = await mapPicture();
        if (png != null) ok = await PlateShare.share(text: 'Walk with birdsongs.ai', from: from, png: png);
      } catch (e) {
        debugPrint('map share: $e');
      }
      if (!ok && mounted) _say("Couldn't take a picture of the map.");
    }

    Future<void> saveMap() async {
      var r = 'failed';
      try {
        final png = await mapPicture();
        if (png != null) r = await PlateShare.saveToPhotos(png: png);
      } catch (e) {
        debugPrint('map save: $e');
      }
      if (!mounted) return;
      _say(switch (r) {
        'saved' => 'Saved to Photos.',
        'denied' => 'birdsongs.ai may not add to Photos: allow it in Settings.',
        _ => "Couldn't save the map.",
      });
    }

    return Navigator.of(context).push(PageRouteBuilder<void>(
      fullscreenDialog: true,
      transitionDuration: const Duration(milliseconds: 180),
      reverseTransitionDuration: const Duration(milliseconds: 140),
      transitionsBuilder: (_, a, __, child) => FadeTransition(opacity: a, child: child),
      pageBuilder: (context, _, __) => CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => Navigator.of(context).maybePop()},
        child: Focus(
          autofocus: true,
          child: Scaffold(
            backgroundColor: paper,
            body: ListenableBuilder(
              listenable: Listenable.merge([app.store, app.settings, _landmarks]),
              builder: (context, _) {
                final passed =
                    app.settings.mapExtras ? (_landmarks.walk?.passed ?? const <Passed>[]) : const <Passed>[];
                return Stack(children: [
                  Positioned.fill(
                    child: RepaintBoundary(
                      key: mapShotKey,
                      child: LayoutBuilder(
                        builder: (context, box) => WalkMap(
                          walk: walk(),
                          allBirds: app.settings.mapBirds == 'all',
                          size: box.biggest,
                          // the card opens over the full-screen map; closing it
                          // leaves the map full screen
                          onBird: (sci, common) => _openFromMap(sci, common, rows),
                          onHold: (_) {},
                          landmarks: app.settings.mapExtras ? _landmarks : null,
                          settings: app.settings,
                          pins: app.pins,
                          species: [for (final r in rows) (sci: r.sci, common: r.common)],
                          catalogSpecies: catalogSpecies,
                          initialFocusSpecies: initialFocusSpecies,
                          initialSeason: initialSeason,
                          initialShowNearby: initialShowNearby,
                          initialWorldZoom: initialWorldZoom,
                          fullScreen: true,
                          onPoi: passed.isNotEmpty
                              ? () => showPassed(context, _landmarks, about: app.settings.mapPassedAbout)
                              : null,
                        ),
                      ),
                    ),
                  ),
                  () {
                    final pad = MediaQuery.paddingOf(context);
                    final topEdge = pad.top > 24 ? math.max(16.0, pad.top - 14.0) : 10.0;
                    final bottomEdge = pad.bottom > 0 ? 18.0 : 12.0;
                    final rightEdge = pad.right > 16 ? math.max(14.0, pad.right - 10.0) : 12.0;
                    return Positioned.fill(
                      child: Stack(
                        children: [
                          // Top-right close button on the map: returns straight back to the
                          // active mode's main view (Local or Remote).
                          Positioned(
                            right: rightEdge,
                            top: topEdge,
                            child: PageCloseButton(
                              onClose: () => Navigator.of(context).maybePop(),
                            ),
                          ),
                          // Bottom-right share button on the map (modern style matching filter menu).
                          if (PlateShare.supported)
                            Positioned(
                              right: rightEdge,
                              bottom: bottomEdge,
                              child: _shareMenu(
                                key: mapShareKey,
                                tooltip: 'Share or save the map',
                                onShare: shareMap,
                                onSave: saveMap,
                                onExport: () => unawaited(_openCurrentExport(context)),
                              ),
                            ),
                        ],
                      ),
                    );
                  }(),
                ]);
              },
            ),
          ),
        ),
      ),
    ));
  }

  void _openFromMap(String sci, String common, List<_Row> rows) {
    for (final r in rows) {
      if (r.sci == sci) return _openCard(r);
    }
    final store = app.store, ses = store.selected;
    if (ses == null) return;
    final model = app.settings.plateModel;
    final walk = [
      for (final x in store.walkOf(ses))
        for (final d in store.forPlate(model, session: x))
          if (!app.settings.isIgnoredSpecies(d.common, d.sci)) d
    ];
    final r = _Row(sci, common);
    for (final d in walk) {
      if (d.sci != sci) continue;
      r.count++;
      if (r.last == null || d.at.isAfter(r.last!)) r.last = d.at;
    }
    _openCard(r, heard: walk);
  }

  // ---- share or save the plate, as the web plate does -------------------

  /// A picture of the plate as it is on screen, without the buttons.
  Future<Uint8List?> _picture() async {
    final modeIdx = (app.settings.plateMode - 1).clamp(0, plateModes.length - 1);
    final isEqual = plateModes[modeIdx].key == 'equal';
    final dpr = MediaQuery.devicePixelRatioOf(context);
    if (isEqual && mounted) {
      setState(() => _capturingPlate = true);
      await WidgetsBinding.instance.endOfFrame;
    }
    try {
      final box = _shotKey.currentContext?.findRenderObject();
      if (box is! RenderRepaintBoundary) return null;
      final ratio = screenshotPixelRatio(box.size, dpr);
      final image = await box.toImage(pixelRatio: ratio);
      try {
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        return png?.buffer.asUint8List();
      } finally {
        image.dispose();
      }
    } finally {
      if (isEqual && mounted) setState(() => _capturingPlate = false);
    }
  }

  Future<void> _share() async {
    final box = _shareKey.currentContext?.findRenderObject() as RenderBox?;
    final from = box == null ? null : box.localToGlobal(Offset.zero) & box.size;
    var ok = false;
    try {
      final png = await _picture();
      if (png != null) ok = await PlateShare.share(text: 'Heard with birdsongs.ai', from: from, png: png);
    } catch (_) {}
    if (!ok && mounted) _say("Couldn't take a picture of the plate.");
  }

  Future<void> _save() async {
    var r = 'failed';
    try {
      final png = await _picture();
      if (png != null) r = await PlateShare.saveToPhotos(png: png);
    } catch (_) {}
    if (!mounted) return;
    _say(switch (r) {
      'saved' => 'Saved to Photos.',
      'denied' => 'birdsongs.ai may not add to Photos: allow it in Settings.',
      _ => "Couldn't save the plate.",
    });
  }

  // The record button: a tap starts a new session, a tap while recording
  // stops it.
  Future<void> _record() async {
    final engine = app.engine;
    if (engine.starting) return;
    if (engine.running) {
      _watchTimer?.cancel();
      _watchTimer = null;
      _watchTick?.cancel();
      _watchTick = null;
      _watchEndsAt = null;
      final ended = engine.session ?? app.store.selected;
      await engine.stop();
      if (!mounted || ended == null) return;
      final hasBirds = app.store
          .forPlate(app.settings.plateModel, session: ended)
          .any((d) => !app.settings.isIgnoredSpecies(d.common, d.sci));
      if (hasBirds && app.settings.autoShowSummary) {
        unawaited(_openFieldSummary(localSession: ended));
      }
      return;
    }
    HapticFeedback.mediumImpact();
    await engine.start();
    if (!mounted || engine.error == null) return;
    final noModel = engine.error!.contains('Models');
    _say(engine.error!,
        action: noModel ? 'Models' : null,
        onAction: noModel ? widget.openSettings : null,
        seconds: 6);
  }

  Future<void> _openWeather() async {
    final f = _feed;
    final ses = f == null ? app.store.selected : null;
    final coordsFromSession = ses != null && ses.hasPlace;
    final coords = f?.place ?? (coordsFromSession ? (ses.lat!, ses.lon!) : null) ?? app.geo.location;
    final initialWeather = f?.weather ?? ses?.weather;
    final locLabel = [
      if (f != null && _stationPlaceNames[f.station.id] != null) _stationPlaceNames[f.station.id]!,
      if (ses?.placeName != null && ses!.placeName!.isNotEmpty) ses.placeName!,
      if (coords != null) place(coords.$1, coords.$2),
    ].firstWhere((s) => s.isNotEmpty, orElse: () => 'Location unavailable');

    Map<String, dynamic>? current = initialWeather;
    var loading = current == null && coords != null;
    var triedFetch = false;

    String compass(double deg) {
      const dirs = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
      return dirs[((deg % 360) / 45).round() % 8];
    }

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          if (loading && !triedFetch && coords != null) {
            triedFetch = true;
            fetchWeather(coords.$1, coords.$2, at: f?.day ?? ses?.start).then((w) {
              if (!ctx.mounted) return;
              if (w != null && coordsFromSession && ses.weather == null) {
                ses.weather = w;
                unawaited(app.store.saveSession(ses));
              }
              setDialogState(() {
                current = w;
                loading = false;
              });
            }).catchError((_) {
              if (ctx.mounted) setDialogState(() => loading = false);
            });
          }

          final w = current;
          final sym = w?['symbol'] as String?;
          final summaryText = weatherWords(w);
          final ws = (w?['windSpeedMs'] as num?)?.toDouble();
          final wd = (w?['windDirectionDeg'] as num?)?.toDouble();
          final hum = (w?['humidityPercent'] as num?)?.toDouble();
          final clouds = (w?['cloudCoverPercent'] as num?)?.toInt();
          final pressure = (w?['pressureHpa'] as num?)?.toDouble();
          final precip = (w?['precipitationMm'] as num?)?.toDouble();
          final obsRaw = w?['observedAt'] as String?;
          final obsTime = obsRaw == null ? null : DateTime.tryParse(obsRaw)?.toLocal();
          final src = w?['source'] as String?;

          Widget metricRow(String label, String value) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Text(label, style: const TextStyle(fontFamily: caps, fontSize: 12, color: sepia)),
                    const Spacer(),
                    Text(value, style: const TextStyle(fontFamily: serif, fontSize: 15, color: ink)),
                  ],
                ),
              );

          return AlertDialog(
            backgroundColor: paper,
            title: Row(
              children: [
                Icon(sym != null ? weatherIcon(sym) : Symbols.partly_cloudy_day, color: ink, size: 22),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text('Weather', style: TextStyle(fontFamily: caps, fontSize: 17, color: ink)),
                ),
                if (coords != null && !loading)
                  IconButton(
                    tooltip: 'Refresh weather',
                    icon: const Icon(Symbols.refresh, size: 19, color: ink),
                    onPressed: () {
                      hapticTap();
                      setDialogState(() {
                        loading = true;
                        triedFetch = false;
                      });
                    },
                  ),
              ],
            ),
            content: SizedBox(
              width: 340,
              child: loading
                  ? const Padding(
                      padding: EdgeInsets.symmetric(vertical: 20),
                      child: Center(child: CircularProgressIndicator(strokeWidth: 2, color: ink)),
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          locLabel,
                          style: const TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 13.5, color: sepia),
                        ),
                        const SizedBox(height: 10),
                        if (w == null || summaryText.isEmpty)
                          Text(
                            coords == null
                                ? 'No location available for a weather lookup.'
                                : 'Weather unavailable right now.',
                            style: const TextStyle(fontFamily: serif, fontSize: 15, color: ink),
                          )
                        else ...[
                          Text(summaryText, style: const TextStyle(fontFamily: serif, fontSize: 22, color: ink)),
                          const SizedBox(height: 10),
                          Divider(height: 1, color: rule.withValues(alpha: 0.6)),
                          const SizedBox(height: 8),
                          if (ws != null)
                            metricRow(
                              'Wind',
                              '${(ws * 3.6).round()} km/h${wd == null ? '' : ' ${compass(wd)}'}',
                            ),
                          if (hum != null) metricRow('Humidity', '${hum.round()}%'),
                          if (clouds != null) metricRow('Cloud cover', '$clouds%'),
                          if (precip != null) metricRow('Precipitation', '${precip.toStringAsFixed(1)} mm/h'),
                          if (pressure != null) metricRow('Pressure', '${pressure.round()} hPa'),
                          if (obsTime != null) metricRow('Observed', '${day(obsTime)} · ${clock(obsTime)}'),
                          if (src != null && src.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            Text(
                              src,
                              style: const TextStyle(
                                fontFamily: serif,
                                fontStyle: FontStyle.italic,
                                fontSize: 11.5,
                                color: sepia,
                              ),
                            ),
                          ],
                        ],
                      ],
                    ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('Close', style: TextStyle(fontFamily: caps, color: ink)),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _openBirdWatch() {
    return BirdWatchScreen.open(
      context,
      app: app,
      watchEndsAt: () => _watchEndsAt,
      blueJayArt: _art['Cyanocitta cristata'],
      blueJayFuture: _lib?.plateFor('Cyanocitta cristata', 'Blue Jay', _style),
      onStartWatch: () async {
        if (app.settings.mode != AppMode.listen) {
          app.settings.update((x) {
            x.mode = AppMode.listen;
            x.plateMode = defaultPlateMode;
            x.nativeSizeBy = 'time';
          });
        }
        if (!app.engine.running) {
          await _record();
        }
        if (!mounted || !app.engine.running) return;
        final ses = app.engine.session ?? app.store.selected;
        if (ses != null && !ses.isBirdWatch) {
          ses.isBirdWatch = true;
          unawaited(app.store.saveSession(ses));
        }
        _watchTimer?.cancel();
        _watchTick?.cancel();
        _watchEndsAt = DateTime.now().add(const Duration(hours: 1));
        _watchTick = Timer.periodic(const Duration(seconds: 1), (_) {
          if (!mounted) return;
          setState(() {});
        });
        _watchTimer = Timer(const Duration(hours: 1), () async {
          _watchEndsAt = null;
          _watchTimer = null;
          _watchTick?.cancel();
          _watchTick = null;
          if (!mounted) return;
          if (app.engine.running) {
            final ended = app.store.selected;
            // Stop recording completely BEFORE playing the gentle cuckoo chime.
            await app.engine.stop();
            await BirdChime.playCuckoo();
            if (!mounted) return;
            _say('Hour complete.');
            if (ended != null) {
              unawaited(_openFieldSummary(localSession: ended));
            }
          }
        });
        setState(() {});
      },
      onStopWatch: _record,
    );
  }

  // The pill's sensors half: show the remote station last shown, always
  // landing on the default view (Most heard). With none saved yet, ask for one.
  void _toRemote() {
    final s = app.settings;
    if (s.stations.isEmpty) {
      editStation(context, s);
      return;
    }
    _resetHomeFilters();
    s.update((x) {
      x.mode = AppMode.station;
      x.stationId = x.station!.id;
      x.plateMode = defaultPlateMode;
      x.nativeSizeBy = 'calls';
    });
  }

  Future<void> _openAskLaura({GuideSpeciesRef? initialSpecies}) {
    final model = app.settings.plateModel;
    final activeRows = _rows(_feed == null ? app.store.selected : null);
    return showAskLauraSheet(
      context,
      app: app,
      traits: _traits ?? SpeciesTraits.active,
      initialSpecies: initialSpecies,
      onOpenSpecies: (sci, common) {
        final match = activeRows.where((r) => r.sci == sci).firstOrNull;
        if (match != null) {
          _openCard(match);
          return;
        }
        final mine = [
          for (final d in app.store.forPlate(model))
            if (d.sci == sci && !app.settings.isIgnoredSpecies(d.common, d.sci)) d,
        ];
        _openCard(_Row(sci, common), heard: mine, isSample: mine.isEmpty, forceLocal: mine.isNotEmpty);
      },
    );
  }

  /// The bird's card (bird_card.dart), as the web plate's: what is on the
  /// plate (the session's) for the facts and recordings, and everything on
  /// this device for how long the bird has been known here.
  void _openCard(_Row r, {List<Detection>? heard, bool isSample = false, bool forceLocal = false}) {
    final lib = _lib;
    if (lib == null) return;
    final store = app.store, model = app.settings.plateModel;
    final f = _feed;
    final currentRows = _rows((f == null || forceLocal) ? store.selected : null);
    final heardSet = {
      for (final d in store.all)
        if (!app.settings.isIgnoredSpecies(d.common, d.sci)) d.sci
    };
    void onTag(BirdTag tag) => _handleTagTap(tag, currentRows, heardSet);
    final refAudio = ReferenceAudio.forDir(app.dataDir);
    void openNearby() => _openSpeciesOnMap(
          sci: r.sci,
          common: app.curation.commonName(r.sci, r.common),
          rows: currentRows,
          nearby: true,
        );
    void openFullMap(RangeSeason season) => _openSpeciesOnMap(
          sci: r.sci,
          common: app.curation.commonName(r.sci, r.common),
          rows: currentRows,
          nearby: false,
          season: season,
        );

    void ignoreSpecies() {
      final term = r.common.trim().isNotEmpty ? r.common.trim() : r.sci.trim();
      if (!app.settings.ignoredSpecies.any((x) => x.toLowerCase() == term.toLowerCase())) {
        app.settings.update((x) => x.ignoredSpecies = [...x.ignoredSpecies, term]);
      }
    }

    void openDetectionSonograph(CardRecording rec, SonographPalette palette) {
      final commonName = app.curation.commonName(r.sci, r.common);
      Navigator.of(context).push(PageRouteBuilder<void>(
        fullscreenDialog: true,
        transitionDuration: const Duration(milliseconds: 200),
        reverseTransitionDuration: const Duration(milliseconds: 160),
        transitionsBuilder: (_, a, __, child) => FadeTransition(opacity: a, child: child),
        pageBuilder: (_, __, ___) => FullScreenSonograph(
          app: app,
          artOf: (s) => _art[s],
          initialMode: SonographViewMode.replay,
          initialPalette: palette,
          focusClip: SonographFocusClip(
            key: rec.key,
            sci: r.sci,
            common: commonName,
            at: rec.at,
            confidence: rec.confidence,
            detection: rec.detection,
            audioFile: rec.file,
            audioUrl: rec.url,
            clipWindow: rec.clip,
            spectrogramFile: rec.spectrogramFile,
            spectrogramUrl: rec.spectrogramUrl,
          ),
        ),
      ));
    }

    if (isSample) {
      BirdCard.show(
        context,
        BirdCard(
          lib: lib,
          style: _style,
          source: _SampleCard(r),
          art: _art[r.sci],
          traits: _traits,
          geo: app.geo,
          curation: app.curation,
          referenceAudio: refAudio,
          heardByMe: heardSet.contains(r.sci),
          isStarred: app.settings.isStarred(r.sci),
          onToggleStar: () => app.settings.toggleStarred(r.sci),
          isRecording: () => app.engine.running || app.engine.starting,
          animatePlate: app.settings.nativeAnimatedPlates == 'all',
          speech: app.speech,
          onAskLaura: kEnableAskLaura
              ? () {
                  Navigator.of(context).pop();
                  unawaited(_openAskLaura(initialSpecies: (sci: r.sci, common: r.common)));
                }
              : null,
          onOpenDetectionSonograph: openDetectionSonograph,
          stationPlace: f?.place,
          stationName: f?.station.name,
          onSelectTag: onTag,
          onOpenNearby: openNearby,
          onOpenFullMap: openFullMap,
          onChosen: (art) {
            if (mounted) setState(() => _art[r.sci] = art);
          },
        ),
      );
      return;
    }
    if (f != null && !forceLocal) {
      final s = (f.species ?? const <StationSpecies>[]).where((x) => x.sci == r.sci).firstOrNull;
      if (s == null) return;
      BirdCard.show(
        context,
        BirdCard(
          lib: lib,
          style: _style,
          source: _StationCard(f, s),
          art: _art[r.sci],
          traits: _traits,
          geo: app.geo,
          curation: app.curation,
          referenceAudio: refAudio,
          heardByMe: heardSet.contains(r.sci),
          isStarred: app.settings.isStarred(r.sci),
          onToggleStar: () => app.settings.toggleStarred(r.sci),
          isRecording: () => app.engine.running || app.engine.starting,
          animatePlate: app.settings.nativeAnimatedPlates == 'all',
          speech: app.speech,
          onAskLaura: kEnableAskLaura
              ? () {
                  Navigator.of(context).pop();
                  unawaited(_openAskLaura(initialSpecies: (sci: r.sci, common: r.common)));
                }
              : null,
          onOpenDetectionSonograph: openDetectionSonograph,
          stationPlace: f.place,
          stationName: f.station.name,
          onSelectTag: onTag,
          onOpenNearby: openNearby,
          onOpenFullMap: openFullMap,
          onIgnoreSpecies: ignoreSpecies,
          onChosen: (art) {
            if (mounted) setState(() => _art[r.sci] = art);
          },
        ),
      );
      return;
    }
    heard ??= [
      for (final d in store.forPlate(model, session: store.selected))
        if (!app.settings.isIgnoredSpecies(d.common, d.sci)) d
    ];
    final allModel = [
      for (final d in store.forPlate(model))
        if (!app.settings.isIgnoredSpecies(d.common, d.sci)) d
    ];
    final cardSession = forceLocal ? null : store.selected;
    BirdCard.show(
      context,
      BirdCard(
        lib: lib,
        style: _style,
        source: LocalCard(
          BirdFacts.of(r.sci, r.common, heard, allModel),
          clipOf: (d) => d.hasClip ? store.clipFileOf(d) : null,
          spectrogramOf: (d) => d.hasClip ? store.spectrogramFileOf(d) : null,
        ),
        art: _art[r.sci],
        traits: _traits,
        geo: app.geo,
        curation: app.curation,
        referenceAudio: refAudio,
        heardByMe: heardSet.contains(r.sci),
        isStarred: app.settings.isStarred(r.sci),
        onToggleStar: () => app.settings.toggleStarred(r.sci),
        isRecording: () => app.engine.running || app.engine.starting,
        animatePlate: app.settings.nativeAnimatedPlates == 'all',
        speech: app.speech,
        onAskLaura: kEnableAskLaura
            ? () {
                Navigator.of(context).pop();
                unawaited(_openAskLaura(initialSpecies: (sci: r.sci, common: r.common)));
              }
            : null,
        onOpenDetectionSonograph: openDetectionSonograph,
        onSelectTag: onTag,
        onOpenNearby: openNearby,
        onOpenFullMap: openFullMap,
        onDeleteDetection: (d) => store.deleteDetection(d),
        onDeleteSpeciesFromSession: cardSession == null
            ? null
            : () async {
                final removed = await store.deleteSpeciesFromSession(cardSession, r.sci);
                if (mounted && removed > 0) {
                  _say('Removed ${r.common} from this session.');
                }
                return removed > 0;
              },
        onReviewDetection: (d, status) => store.setReview(
          d,
          status,
          reviewedBy: app.settings.verifierName,
        ),
        onIgnoreSpecies: ignoreSpecies,
        onChosen: (art) {
          if (mounted) setState(() => _art[r.sci] = art);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final feed = _syncFeed();
    return ListenableBuilder(
      listenable: Listenable.merge([
        app.settings,
        app.store,
        app.journal,
        app.engine,
        app.geo,
        app.curation,
        if (feed != null) feed,
        if (_traits != null) _traits!,
      ]),
      builder: (context, _) {
        final store = app.store, engine = app.engine;
        // Whenever Local / Remote mode swaps from anywhere (pill, station list,
        // Settings), guarantee we land on View 1 (Most recent / Most heard).
        final curMode = app.settings.mode;
        if (_lastAppMode != null && _lastAppMode != curMode) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            _resetHomeFilters(forRemote: curMode == AppMode.station);
            if (app.settings.plateMode != defaultPlateMode) {
              app.settings.update((x) {
                x.plateMode = defaultPlateMode;
                x.nativeSizeBy = x.mode == AppMode.station ? 'calls' : 'time';
              });
            }
          });
        }
        _lastAppMode = curMode;
        // a remote station has no sessions
        final ses = feed == null ? store.selected : null;
        final mode = plateModes[(app.settings.plateMode - 1).clamp(0, plateModes.length - 1)];
        final spotlight = mode.key == 'spotlight';
        final equal = mode.key == 'equal';
        // Limit species: the most heard only, on the plate and in the index.
        // Default view loads up to maxOnPlate (200); No pecking order loads all.
        final all = _rows(ses), limit = app.settings.nativeLimit;
        final rows = limit > 0 && all.length > limit ? all.sublist(0, limit) : all;
        // When there are no recordings yet (fresh install, empty session, or an
        // engine/station error), show the classic 5-bird sample plate alongside
        // the status or error message.
        final showSample = rows.isEmpty &&
            (feed == null || feed.error != null || (!feed.loading && feed.species != null));
        final displayRows = showSample ? _sampleRows() : rows;
        final heardSet = {
          for (final d in store.all)
            if (!app.settings.isIgnoredSpecies(d.common, d.sci)) d.sci
        };
        final activeQuery = spotlight ? '' : _homeSearch;
        final activeTagIds = spotlight ? const <String>{} : _homeTags;
        final filteredDisplay = _filterByQuery(displayRows, activeQuery, tagIds: activeTagIds, heardSet: heardSet);
        final onPlate = equal ? filteredDisplay : filteredDisplay.take(maxOnPlate).toList();
        _ensure(displayRows.take(equal ? displayRows.length : maxOnPlate).toList());
        final homeTags = _availableTagsFor(equal ? displayRows : rows, heardSet, keepTagIds: _homeTags);
        final homeTagIdsPresent = {for (final t in homeTags) t.id};
        final homePresets = <FilterPreset>[
          const FilterPreset(
            id: 'visits_top',
            label: 'Visits',
            countBy: 'visits',
            sortKey: 'visits',
            ascending: false,
            icon: Symbols.repeat,
          ),
          if (homeTagIdsPresent.contains('bats'))
            const FilterPreset(
              id: 'visits_bats',
              label: 'Visits · Bats',
              countBy: 'visits',
              sortKey: 'visits',
              ascending: false,
              tagIds: {'bats'},
              speciesTagId: 'bats',
            ),
          if (homeTagIdsPresent.contains('bocc_red'))
            const FilterPreset(
              id: 'visits_endangered',
              label: 'Visits · Endangered',
              countBy: 'visits',
              sortKey: 'visits',
              ascending: false,
              tagIds: {'bocc_red'},
              icon: Symbols.pulse_alert,
            ),
          if (homeTagIdsPresent.contains('owls'))
            const FilterPreset(
              id: 'visits_owls',
              label: 'Visits · Owls',
              countBy: 'visits',
              sortKey: 'visits',
              ascending: false,
              tagIds: {'owls'},
              speciesTagId: 'owls',
            ),
          const FilterPreset(
            id: 'visits_wingspan',
            label: 'Visits · Wingspan',
            countBy: 'visits',
            sortKey: 'wingspan',
            ascending: false,
            icon: Symbols.arrow_range,
          ),
        ];
        final sampleMessage = !showSample
            ? null
            : feed != null
                ? (feed.error ??
                    'Nothing heard ${switch (feed.light) {
                      Light.all => '',
                      Light.day => 'in the daytime ',
                      Light.night => 'at night ',
                    }}${feed.day != null ? 'that day' : feed.span == Span.hour ? 'in this hour' : 'in this period'}. Showing sample plate.')
                : (engine.error ??
                    (engine.running
                        ? 'Listening — birds appear here as they are heard.'
                        : 'Nothing recorded yet — tap record to listen. Showing sample plate.'));
        // the creature heard last (the page's newestSci)
        String? newest;
        String? newestCommon;
        DateTime? latest;
        for (final r in all) {
          if (r.last != null && (latest == null || r.last!.isAfter(latest))) {
            latest = r.last;
            newest = r.sci;
            newestCommon = r.common;
          }
        }
        ({String sci, String common, PlateArt? art})? latestMenuBird;
        VoidCallback? onOpenLatestMenuBird;
        final prefSource = app.settings.menuLatestBirdSource;
        ({String sci, String common, DateTime at})? localCand;
        if (prefSource == 'local' || prefSource == 'blend') {
          if (!showSample && feed == null && newest != null && latest != null) {
            localCand = (sci: newest, common: newestCommon ?? newest, at: latest);
          } else {
            Detection? latestLocal;
            for (final d in store.forPlate(app.settings.plateModel)) {
              if (app.settings.isIgnoredSpecies(d.common, d.sci)) continue;
              if (latestLocal == null || d.at.isAfter(latestLocal.at)) latestLocal = d;
            }
            if (latestLocal != null) {
              localCand = (
                sci: latestLocal.sci,
                common: app.curation.commonName(latestLocal.sci, latestLocal.common),
                at: latestLocal.at,
              );
            } else {
              final jEntries = app.journal.activeEntries(app.settings);
              if (jEntries.isNotEmpty) {
                final le = jEntries.reduce((a, b) => b.lastSeenAt.isAfter(a.lastSeenAt) ? b : a);
                localCand = (
                  sci: le.sci,
                  common: app.curation.commonName(le.sci, le.common),
                  at: le.lastSeenAt,
                );
              }
            }
          }
        }
        ({String sci, String common, DateTime at})? remoteCand;
        if ((prefSource == 'remote' || prefSource == 'blend') && feed != null) {
          for (final s in feed.species ?? const <StationSpecies>[]) {
            if (app.settings.isIgnoredSpecies(s.common, s.sci)) continue;
            if (s.last == null) continue;
            if (remoteCand == null || s.last!.isAfter(remoteCand.at)) {
              remoteCand = (
                sci: s.sci,
                common: app.curation.commonName(s.sci, s.common),
                at: s.last!,
              );
            }
          }
        }
        final pickedCand = switch (prefSource) {
          'local' => localCand,
          'remote' => remoteCand,
          _ => (localCand != null && remoteCand != null)
              ? (remoteCand.at.isAfter(localCand.at) ? remoteCand : localCand)
              : (localCand ?? remoteCand),
        };
        final pickedIsRemote = pickedCand != null &&
            switch (prefSource) {
              'local' => false,
              'remote' => true,
              _ => remoteCand != null &&
                  (localCand == null || remoteCand.at.isAfter(localCand.at)),
            };
        if (pickedCand != null) {
          latestMenuBird = (
            sci: pickedCand.sci,
            common: pickedCand.common,
            art: _art[pickedCand.sci],
          );
          final targetSci = pickedCand.sci;
          final targetCommon = pickedCand.common;
          final inActivePlate = !showSample ? rows.where((r) => r.sci == targetSci).firstOrNull : null;
          if (pickedIsRemote && feed != null) {
            onOpenLatestMenuBird = () => _openCard(
                  inActivePlate ?? _Row(targetSci, targetCommon),
                );
          } else if (!pickedIsRemote && feed == null && inActivePlate != null) {
            onOpenLatestMenuBird = () => _openCard(inActivePlate);
          } else {
            onOpenLatestMenuBird = () {
              final allLocal = [
                for (final d in store.forPlate(app.settings.plateModel))
                  if (!app.settings.isIgnoredSpecies(d.common, d.sci)) d,
              ];
              final mine = [for (final d in allLocal) if (d.sci == targetSci) d];
              if (mine.isNotEmpty) {
                _openCard(_Row(targetSci, targetCommon), heard: mine, forceLocal: true);
              } else {
                _openJournal();
              }
            };
          }
        }
        // Historical data (ended local sessions, past remote days/hours, or multi-day
        // remote ranges) never shows a live red dot or bottom detection ticket.
        final isLiveRemote = feed != null &&
            ((feed.day == null &&
                    (feed.span == Span.today || (feed.span == Span.hour && feed.hourEnd == null))) ||
                (feed.day != null && sameDay(feed.day!, DateTime.now())));
        final isHistorical = showSample || (feed == null ? (ses == null || !ses.live) : !isLiveRemote);
        final marked = (isHistorical || app.settings.nativeMarkAt == 'none') ? null : newest;
        WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
        final calls = all.fold<int>(0, (n, r) => n + r.count);
        _checkHeartPulse(_showingFor(ses), calls);
        final isLiveDetectScope = feed == null ? (ses != null && ses.live) : isLiveRemote;
        final detectDataReady = feed == null || (feed.species != null && !feed.loading);
        _trackDetectedAnimations(
          _showingFor(ses),
          all,
          isLive: isLiveDetectScope,
          dataReady: detectDataReady,
        );
        final i = store.selectedIndex, n = store.sessions.length;
        final showIndex = !equal;
        final showHeading = !equal;
        final showTopRight = !spotlight && !equal;
        final verticalPill = app.settings.verticalSourcePill;
        // Smart edge-to-edge corner insets: gives bottom/side controls clean
        // breathing room from curved phone bezels while still using the full
        // screen canvas without double SafeArea padding.
        final mediaPad = MediaQuery.paddingOf(context);
        final cornerTop = mediaPad.top > 24 ? 18.0 : 10.0;
        final rowTop = mediaPad.top > 24 ? math.max(16.0, mediaPad.top - 14.0) : 10.0;
        final cornerBottom = mediaPad.bottom > 0 ? 18.0 : 12.0;
        final cornerLeft = mediaPad.left > 16 ? math.max(14.0, mediaPad.left - 10.0) : 12.0;
        final cornerRight = mediaPad.right > 16 ? math.max(14.0, mediaPad.right - 10.0) : 12.0;
        final topInset = showTopRight ? rowTop : cornerTop;
        final fit = app.settings.nativeFit;
        // Reserve accurate room at the bottom for the bottom icon row (+ folded
        // Index of Species heading above it) so everything fits on one screen.
        final foldedInline = showIndex && !spotlight && app.settings.nativeIndexFolded;
        _bottomRoom = equal
            ? 0.0
            : (foldedInline ? (42.0 + 10.0 + 44.0 + 6.0) : (44.0 + 8.0));
        final platePad = equal
            ? EdgeInsets.zero
            : EdgeInsets.fromLTRB(
                mediaPad.left > 16 ? math.max(10.0, mediaPad.left - 12.0) : 0.0,
                rowTop,
                mediaPad.right > 16 ? math.max(10.0, mediaPad.right - 12.0) : 0.0,
                cornerBottom,
              );
        final filteredIndexRows = _filterByQuery(rows, _homeSearch, tagIds: _homeTags, heardSet: heardSet);
        final sortedIndex = _sortRows(filteredIndexRows, sort: _homeSort, asc: _homeSortAsc, ses: ses, feed: feed);
        final localHours = feed == null && _homeSort == 'active' ? _localActiveHours(ses) : null;
        IndexView index(double width, double screen, {bool inline = false}) => IndexView(
              entries: [
                for (final r in sortedIndex)
                  IndexEntry(
                    r.sci,
                    r.common,
                    (_homeCountBy == 'visits' || _homeSort == 'visits') && r.visits > 0 ? r.visits : r.count,
                    valueLabel: _indexValueLabel(r, feed: feed, localHours: localHours),
                    noPlate: _art.containsKey(r.sci) && _art[r.sci] == null,
                  ),
              ],
              width: width,
              fit: fit,
              narrow: screen <= 720,
              folded: app.settings.nativeIndexFolded,
              onFold: () => app.settings.update((x) => x.nativeIndexFolded = !x.nativeIndexFolded),
              foldable: true,
              inline: inline,
              species: (_homeSearch.trim().isNotEmpty || _homeTags.isNotEmpty) ? filteredIndexRows.length : all.length,
              newest: marked,
              // on a station the ‹ › step a day at a time
              steps: feed != null || n > 1,
              canPrev: feed?.canStepBack ?? i > 0,
              canNext: feed?.canStepOn ?? (i >= 0 && i < n - 1),
              onStep: feed?.stepDay ?? store.step,
              onOpen: (e) => _openCard(rows.firstWhere((r) => r.sci == e.sci)),
              onOpenSummary: null,
              filterOpen: _indexSortOpen,
              onToggleFilter: null,
              onCycleFilter: () => _cycleHomeFilter(homeTagIdsPresent),
              onResetFilter: _isHomeFilterDefault ? null : () => _resetHomeFilters(notify: true),
              showLabels: _homeLabels || app.settings.nativeAllNameTickets,
              onToggleLabels: null,
              headingStyleIndex: app.settings.indexCountMarker,
              sortBar: null,
            );
        return Stack(
          children: [
            // The plate itself, without the buttons over it: what share takes.
            RepaintBoundary(
              key: _shotKey,
              child: PaperBackground(
                child: Stack(
                  children: [
                    Padding(
                      padding: platePad,
                  child: spotlight
                      ? _spotlight(displayRows, showSample ? null : newest,
                          isSample: showSample, sampleMessage: sampleMessage)
                      // The heading stays put beside the buttons at the top; the
                      // rest scrolls between it and the buttons along the bottom,
                      // never under either, fading out at both edges.
                      : LayoutBuilder(builder: (context, outer) {
                          final headSide = (outer.maxWidth * .03).clamp(12.0, 48.0);
                          final headTop = outer.maxWidth <= 720 ? 8.0 : _padTop;
                          return Padding(
                            padding: EdgeInsets.only(bottom: _bottomRoom),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                // the index alone and the collage alone go without
                                // the heading: just room below the top buttons
                                if (showHeading)
                                  Padding(
                                    padding: EdgeInsets.fromLTRB(headSide, headTop, headSide, 0),
                                    child: MouseRegion(
                                      cursor: SystemMouseCursors.click,
                                      child: GestureDetector(
                                        behavior: HitTestBehavior.opaque,
                                        onTap: () {
                                          hapticTap();
                                          unawaited(_openFieldSummary());
                                        },
                                        child: ConstrainedBox(
                                          constraints: const BoxConstraints(minWidth: 160, minHeight: 56),
                                          child: _heading(ses, i, n, all.length, calls, outer.maxWidth - headSide,
                                              totals: mode.key != 'index',
                                              feed: feed,
                                              mobilePeriod: feed != null &&
                                                  showTopRight &&
                                                  MediaQuery.sizeOf(context).width < 900),
                                        ),
                                      ),
                                    ),
                                  )
                                else if (equal)
                                  SizedBox(height: (mediaPad.top > 24 ? mediaPad.top + 4.0 : cornerTop) + 40.0)
                                else if (!equal)
                                  const SizedBox(height: _buttonsTop),
                                Expanded(
                                  child: ShaderMask(
                            blendMode: BlendMode.dstIn,
                            shaderCallback: (r) {
                              final f = r.height <= 2 * _fadeRoom ? .5 : _fadeRoom / r.height;
                              return LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: const [
                                  Color(0x00000000),
                                  Color(0xFF000000),
                                  Color(0xFF000000),
                                  Color(0x00000000)
                                ],
                                stops: [0, f, 1 - f, 1],
                              ).createShader(r);
                            },
                            child: LayoutBuilder(builder: (context, box) {
                  final side = (box.maxWidth * (fit ? .03 : .04)).clamp(16.0, fit ? 32.0 : 48.0);
                  final plateSide = (box.maxWidth * .02).clamp(8.0, 32.0);
                  return SingleChildScrollView(
                    physics: (_holdFor != null && (_holdFor == _showingFor(ses) || _holdFor == 'map')) ||
                            (equal && _findsSonographMode != SonographGridMode.off)
                        ? const NeverScrollableScrollPhysics()
                        : null,
                    // room at both ends so the first and last lines sit clear of the fades
                    padding: EdgeInsets.symmetric(vertical: equal ? 0 : _fadeRoom),
                    child: Column(
                      key: _allKey,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (rows.isEmpty && !showSample)
                          Padding(
                            key: _plateKey,
                            padding: const EdgeInsets.symmetric(vertical: 80, horizontal: 24),
                            child: Center(
                              child: Text(
                                'Asking the station…',
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                    fontFamily: serif,
                                    fontStyle: FontStyle.italic,
                                    fontSize: 18,
                                    color: sepia),
                              ),
                            ),
                          )
                        else if (onPlate.isEmpty && (activeQuery.trim().isNotEmpty || activeTagIds.isNotEmpty))
                          Padding(
                            key: _plateKey,
                            padding: EdgeInsets.symmetric(vertical: equal ? 140 : 72, horizontal: 24),
                            child: Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    activeQuery.trim().isNotEmpty
                                        ? 'No species match "${activeQuery.trim()}".'
                                        : 'No species match the selected tags.',
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                      fontFamily: serif,
                                      fontStyle: FontStyle.italic,
                                      fontSize: 17,
                                      color: sepia,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  TextButton(
                                    onPressed: () => setState(() {
                                      _homeSearch = '';
                                      _homeTags.clear();
                                    }),
                                    child: const Text('Clear filters'),
                                  ),
                                ],
                              ),
                            ),
                          )
                        else
                          // Full-canvas plate (shows the classic 5-bird sample
                          // plate with status/error notice whenever there are
                          // no recordings yet).
                          Padding(
                            key: _plateKey,
                            padding: equal
                                ? EdgeInsets.only(top: (mediaPad.top > 24 ? mediaPad.top + 4.0 : cornerTop) + 46.0)
                                : EdgeInsets.fromLTRB(plateSide, 3.2, plateSide, 8.8),
                            child: (equal && _findsSonographMode != SonographGridMode.off)
                                ? ClipRect(
                                    child: SizedBox(
                                      width: box.maxWidth,
                                      height: math.max(
                                        200.0,
                                        box.maxHeight - ((mediaPad.top > 24 ? mediaPad.top + 4.0 : cornerTop) + 46.0),
                                      ),
                                      child: () {
                                        final fallbacks = <String, File>{};
                                        final fallbackAudioFiles = <String, File>{};
                                        final localDets = (!showSample && feed == null && ses != null)
                                            ? app.store.forPlate(app.settings.plateModel, session: ses)
                                            : null;
                                        if (localDets != null) {
                                          for (final d in localDets) {
                                            if (d.hasClip && !fallbacks.containsKey(d.sci)) {
                                              fallbacks[d.sci] = app.store.spectrogramFileOf(d);
                                              fallbackAudioFiles[d.sci] = app.store.clipFileOf(d);
                                            }
                                          }
                                        }
                                        return SonographSpeciesGrid(
                                          items: [
                                            for (final r in onPlate)
                                              SonographGridItem(
                                                sci: r.sci,
                                                common: r.common,
                                                fallbackFile: fallbacks[r.sci],
                                                fallbackAudioFile: fallbackAudioFiles[r.sci],
                                              ),
                                          ],
                                          referenceAudio: ReferenceAudio.forDir(app.dataDir),
                                          curation: app.curation,
                                          artOf: (sci) => _art[sci],
                                          loadArt: _lib == null ? null : (sci, common) => _lib!.plateFor(sci, common, _style),
                                          showLabels: _findsLabels || app.settings.nativeAllNameTickets,
                                          darkBackground: _findsSonographMode.palette?.isDark ?? true,
                                          palette: _findsSonographMode.palette,
                                          topPadding: 8,
                                          bottomPadding: 64,
                                          onTapItem: (it) {
                                            final match = onPlate.where((r) => r.sci == it.sci).firstOrNull;
                                            if (match != null) {
                                              _openCard(
                                                match,
                                                heard: localDets,
                                                isSample: showSample,
                                              );
                                            }
                                          },
                                        );
                                      }(),
                                    ),
                                  )
                                : (equal
                                    ? ClipRect(
                                        child: Padding(
                                          padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                                          child: Stack(
                                            alignment: Alignment.bottomCenter,
                                            children: [
                                              _collage(
                                                ses,
                                                onPlate,
                                                marked,
                                                math.max(100.0, box.maxWidth - 16),
                                                math.max(
                                                  140.0,
                                                  box.maxHeight -
                                                      ((mediaPad.top > 24 ? mediaPad.top + 4.0 : cornerTop) + 46.0) -
                                                      12,
                                                ),
                                                sizeBy: 'equal',
                                                isSample: showSample,
                                                searchQuery: activeQuery,
                                                tagIds: activeTagIds,
                                              ),
                                              if (sampleMessage != null)
                                                Positioned(
                                                  left: 12,
                                                  right: 12,
                                                  bottom: 56,
                                                  child: Center(
                                                    child: _sampleBanner(sampleMessage),
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ),
                                      )
                                    : Stack(
                                        alignment: Alignment.bottomCenter,
                                        children: [
                                          _collage(
                                            ses,
                                            onPlate,
                                            marked,
                                            box.maxWidth - 2 * plateSide,
                                            _plateHeight(box.maxWidth, box.maxHeight) - 12,
                                            sizeBy: feed != null ? 'calls' : 'time',
                                            isSample: showSample,
                                            searchQuery: activeQuery,
                                            tagIds: activeTagIds,
                                          ),
                                          if (sampleMessage != null)
                                            Positioned(
                                              left: 12,
                                              right: 12,
                                              bottom: 8,
                                              child: Center(
                                                child: _sampleBanner(sampleMessage),
                                              ),
                                            ),
                                        ],
                                      )),
                          ),
                        // The page's caption, under the plate; not when it is
                        // fitted on one screen (body.fit #caption) or on No pecking order.
                        if (!fit && !equal)
                          Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 704),
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(16, 9.6, 16, 0),
                                child: Text(
                                  'Each bird is drawn in proportion to how often it was heard. '
                                  'Select one to see its plate and its hours.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                      fontFamily: serif,
                                      fontStyle: FontStyle.italic,
                                      fontSize: (box.maxWidth <= 720 ? 16 : 18) * .98 * 16 / 18,
                                      height: 1.5,
                                      color: sepia),
                                ),
                              ),
                            ),
                          ),
                        // section{padding:2.2rem clamp(1rem,4vw,3rem) 2.5rem;max-width:78rem},
                        // closer when fitted on one screen
                        if (showIndex && !foldedInline)
                        Center(
                          key: _indexKey,
                          child: ConstrainedBox(
                            constraints: BoxConstraints(maxWidth: fit ? double.infinity : 1248),
                            child: Padding(
                              padding: EdgeInsets.fromLTRB(side, fit ? 8 : 35.2, side, fit ? 12.8 : 40),
                              child: index(math.min(box.maxWidth, fit ? double.infinity : 1248) - 2 * side, box.maxWidth),
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                }),
                                  ),
                                ),
                              ],
                            ),
                          );
                        }),
                    ),
                    if (equal)
                      Positioned(
                        top: mediaPad.top > 24 ? mediaPad.top + 4.0 : cornerTop,
                        left: 0,
                        right: 0,
                        height: 38,
                        child: const Center(
                          child: AdaptiveContrast(
                            child: Text(
                              'Finds',
                              style: TextStyle(
                                fontFamily: caps,
                                fontSize: 19,
                                letterSpacing: 1.4,
                                color: adaptiveInkSource,
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (equal && _capturingPlate)
                      Positioned(
                        left: cornerLeft + 4,
                        top: cornerTop + 8,
                        child: const AdaptiveContrast(
                          child: Text(
                            'BIRDSONGS.AI',
                            style: TextStyle(
                              fontFamily: caps,
                              fontSize: 13.5,
                              letterSpacing: 1.8,
                              color: adaptiveInkSource,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            Positioned.fill(
              child: Stack(
                children: [
                // Top-left adaptive trigger on No pecking order (opens the
                // shared centred filter & sort modal).
                if (equal)
                  Positioned(
                    left: cornerLeft,
                    top: cornerTop,
                    right: cornerRight + 52,
                    child: SpeciesSortBar(
                      open: false,
                      sortKey: _homeSort,
                      ascending: _homeSortAsc,
                      itemCount: onPlate.length,
                      showLabels: _findsLabels || app.settings.nativeAllNameTickets,
                      onToggleLabels: () {
                        if (app.settings.nativeAllNameTickets) {
                          app.settings.update((x) => x.nativeAllNameTickets = false);
                          setState(() => _findsLabels = false);
                        } else {
                          setState(() => _findsLabels = !_findsLabels);
                        }
                      },
                      searchQuery: _homeSearch,
                      onSearchChanged: (v) => setState(() => _homeSearch = v),
                      availableTags: homeTags,
                      selectedTagIds: _homeTags,
                      onToggleTag: (id) => setState(() {
                        if (!_homeTags.remove(id)) _homeTags.add(id);
                      }),
                      showLikely: false,
                      onReset: () => _resetHomeFilters(notify: true),
                      adaptiveTrigger: true,
                      extraTriggerAction: SonographModeButton(
                        mode: _findsSonographMode,
                        adaptive: true,
                        onTap: () {
                          final next = _findsSonographMode.next;
                          setState(() {
                            _findsSonographMode = next;
                            if (next != SonographGridMode.off) _findsLabels = true;
                          });
                          _say(next.notificationLabel, seconds: 2);
                        },
                      ),
                      onToggleOpen: () => setState(() => _indexSortOpen = !_indexSortOpen),
                      onClose: () => setState(() => _indexSortOpen = false),
                      onSelect: _selectHomeSort,
                      onFlipDirection: _flipHomeSort,
                    ),
                  ),
                // Top-right controls: either horizontal [Record/Stations] [Pill] [Menu]
                // with the heart counter below Menu, or swapped when verticalPill is on:
                // [Heart] [Menu] along the top and [Vertical Pill / Record / Stations]
                // stacked beneath Menu.
                Positioned(
                  right: cornerRight,
                  top: topInset,
                  child: (equal || spotlight)
                      ? PageCloseButton(
                          adaptiveContrast: equal,
                          onClose: () {
                            final reopenSummary = _returnToSummaryFromFinds;
                            final returnSes = _summaryReturnSession;
                            _returnToSummaryFromFinds = false;
                            _summaryReturnSession = null;
                            if (_indexSortOpen ||
                                _findsSonographMode != SonographGridMode.off ||
                                _findsLabels ||
                                _zoomTier != 1.0 ||
                                _zoomScale != 1.0) {
                              setState(() {
                                _indexSortOpen = false;
                                _findsSonographMode = SonographGridMode.off;
                                _findsLabels = false;
                                _zoomTier = 1.0;
                                _zoomScale = 1.0;
                              });
                            }
                            app.settings.update((x) {
                              x.plateMode = defaultPlateMode;
                              x.nativeSizeBy = x.mode == AppMode.station ? 'calls' : 'time';
                            });
                            if (reopenSummary && mounted) {
                              unawaited(_openFieldSummary(localSession: returnSes));
                            }
                          },
                        )
                      : Row(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            if (verticalPill)
                              Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: _HeartCounter(
                                  count: app.journal.activeCount(app.settings),
                                  beatToken: _heartBeatToken,
                                  adaptiveContrast: false,
                                  onTap: _openJournal,
                                ),
                              )
                            else if (showTopRight) ...[
                              // record in Listen here, or while a session records
                              if (feed == null || engine.running || engine.starting)
                                RecordButton(recording: engine.running, busy: engine.starting, onTap: _record),
                              // on a station: the list of stations, to choose or add one
                              if (feed != null)
                                Builder(
                                  builder: (bc) => IconButton(
                                    tooltip: 'Stations',
                                    constraints: const BoxConstraints.tightFor(
                                        width: SourcePill.rowHeight, height: SourcePill.rowHeight),
                                    icon: const Icon(Symbols.cell_tower, size: 20, color: ink),
                                    color: ink,
                                    onPressed: () {
                                      hapticTap();
                                      _stationsTap(bc);
                                    },
                                  ),
                                ),
                              SizedBox(
                                height: SourcePill.rowHeight,
                                child: Center(
                                  child: SourcePill(
                                    listen: feed == null,
                                    stationName: app.settings.station?.name,
                                    onListen: () {
                                      _resetHomeFilters();
                                      app.settings.update((x) {
                                        x.mode = AppMode.listen;
                                        x.plateMode = defaultPlateMode;
                                        x.nativeSizeBy = 'time';
                                      });
                                    },
                                    onRemote: _toRemote,
                                  ),
                                ),
                              ),
                            ],
                            SettingsButton(
                              app: app,
                              color: ink,
                              adaptiveContrast: false,
                              onGoHome: _goHome,
                              onOpenMap: () => _openMap(feed, rows),
                              onOpenCalendar: _pickDay,
                              onOpenSonograph: _openSonograph,
                              onOpenJournal: _openJournal,
                              onOpenSpotlight: () {
                                final idx = plateModes.indexWhere((m) => m.key == 'spotlight');
                                if (idx >= 0) app.settings.update((x) => x.plateMode = idx + 1);
                              },
                              onOpenGallery: _openFinds,
                              onOpenBestSession: _openBestSession,
                              onOpenSummary: _openFieldSummary,
                              onOpenFilters: () => setState(() => _indexSortOpen = true),
                              filtersActive: !_isHomeFilterDefault,
                              labelsOn: _homeLabels || app.settings.nativeAllNameTickets,
                              onToggleLabels: () {
                                if (app.settings.nativeAllNameTickets) {
                                  app.settings.update((x) => x.nativeAllNameTickets = false);
                                  setState(() => _homeLabels = false);
                                } else {
                                  setState(() => _homeLabels = !_homeLabels);
                                }
                              },
                              onOpenWeather: _openWeather,
                              onStartBirdWatch: _openBirdWatch,
                              watchRemaining: () => (engine.running &&
                                      _watchEndsAt != null &&
                                      _watchEndsAt!.isAfter(DateTime.now()))
                                  ? _watchEndsAt!.difference(DateTime.now())
                                  : null,
                              latestBird: latestMenuBird,
                              loadLatestArt: _lib == null
                                  ? null
                                  : (sci, common) => _lib!.plateFor(sci, common, _style),
                              onOpenLatestBird: onOpenLatestMenuBird,
                            ),
                          ],
                        ),
                ),
                // Vertical source pill + record dot / stations stacked under Menu
                // when [Settings.verticalSourcePill] is enabled; otherwise the
                // lifetime heart counter sits under Menu.
                if (verticalPill && showTopRight)
                  Positioned(
                    right: cornerRight,
                    top: topInset + SourcePill.rowHeight + 4,
                    child: SizedBox(
                      width: SourcePill.rowHeight,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          SourcePill(
                            vertical: true,
                            listen: feed == null,
                            stationName: app.settings.station?.name,
                            onListen: () {
                              _resetHomeFilters();
                              app.settings.update((x) {
                                x.mode = AppMode.listen;
                                x.plateMode = defaultPlateMode;
                                x.nativeSizeBy = 'time';
                              });
                            },
                            onRemote: _toRemote,
                          ),
                          const SizedBox(height: 6),
                          if (feed == null || engine.running || engine.starting)
                            RecordButton(recording: engine.running, busy: engine.starting, onTap: _record),
                          if (feed != null)
                            Builder(
                              builder: (bc) => IconButton(
                                tooltip: 'Stations',
                                constraints: const BoxConstraints.tightFor(
                                    width: SourcePill.rowHeight, height: SourcePill.rowHeight),
                                icon: const Icon(Symbols.cell_tower, size: 20, color: ink),
                                color: ink,
                                onPressed: () {
                                  hapticTap();
                                  _stationsTap(bc);
                                },
                              ),
                            ),
                        ],
                      ),
                    ),
                  )
                else if (!verticalPill && !equal && !spotlight)
                  Positioned(
                    right: cornerRight + 8,
                    top: topInset + SourcePill.rowHeight,
                    child: _HeartCounter(
                      count: app.journal.activeCount(app.settings),
                      beatToken: _heartBeatToken,
                      adaptiveContrast: false,
                      onTap: _openJournal,
                    ),
                  ),
                // A station's four periods, centred at the top on a wide
                // screen, as the web plate's header has them.
                if (feed != null && showTopRight && MediaQuery.sizeOf(context).width >= 900)
                  Positioned(
                    top: rowTop,
                    left: 0,
                    right: 0,
                    height: SourcePill.rowHeight,
                    child: Center(child: _spanRow(feed)),
                  ),
                // Bottom-left Sonograph (+ test-gated Ask Laura) triggers on the main view.
                if (!equal)
                  Positioned(
                    left: cornerLeft,
                    bottom: cornerBottom,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          constraints: const BoxConstraints.tightFor(width: 40, height: 40),
                          padding: EdgeInsets.zero,
                          iconSize: 22,
                          tooltip: 'Sonograph',
                          icon: const Icon(Symbols.graphic_eq, color: ink),
                          color: ink,
                          onPressed: () {
                            hapticTap();
                            _openSonograph();
                          },
                        ),
                        if (kEnableAskLaura) ...[
                          const SizedBox(width: 4),
                          IconButton(
                            constraints: const BoxConstraints.tightFor(width: 40, height: 40),
                            padding: EdgeInsets.zero,
                            iconSize: 21,
                            tooltip: 'Ask Laura',
                            icon: const Icon(Symbols.record_voice_over, weight: 400, color: ink),
                            color: ink,
                            onPressed: () {
                              hapticTap();
                              unawaited(_openAskLaura());
                            },
                          ),
                        ],
                      ],
                    ),
                  ),
                // The folded index's heading, on a row of its own just above
                // the buttons along the bottom.
                if (foldedInline)
                  Positioned(
                    left: cornerLeft,
                    right: cornerRight,
                    bottom: cornerBottom + 44 + 10,
                    height: 42,
                    child: index(
                        MediaQuery.sizeOf(context).width - cornerLeft - cornerRight, MediaQuery.sizeOf(context).width,
                        inline: true),
                  ),
                // Bottom song scribble + latest-detection ticket (live/today
                // data only — hidden on historical sessions and sample plate).
                if ((app.settings.songScribble || (!isHistorical && app.settings.nativeShowLatestDetection)) && !equal)
                  Positioned(
                    left: cornerLeft + (kEnableAskLaura ? 84 : 40) + 8,
                    right: (PlateShare.supported ? cornerRight + 40 : cornerRight) + 8,
                    bottom: cornerBottom,
                    height: 40,
                    child: SongScribble(
                      engine: engine,
                      showLine: app.settings.songScribble,
                      mode: app.settings.songScribbleMode,
                      remote: feed != null,
                      latestName: isHistorical ? null : newestCommon,
                      showLatest: !isHistorical && app.settings.nativeShowLatestDetection,
                      useTicket: app.settings.nativeBottomTicket,
                      labelOffsetX: foldedInline
                          ? (PlateShare.supported ? 0.0 : -20.0) +
                              IndexView.headingCenterOffset(
                                inlineMode: true,
                                rightButtons: 1 + (_isHomeFilterDefault ? 0 : 1),
                              )
                          : 0.0,
                      onTapLatest: isHistorical || newest == null
                          ? null
                          : () {
                              final row = rows.where((r) => r.sci == newest).firstOrNull;
                              if (row != null) _openCard(row);
                            },
                      onTapScope: _openSonograph,
                    ),
                  ),
                // Share or save, out of the way at the bottom right (auto-inverts on No pecking order).
                if (PlateShare.supported)
                  Positioned(
                    right: cornerRight,
                    bottom: cornerBottom,
                    child: _shareMenu(
                      key: _shareKey,
                      tooltip: 'Share or save the plate',
                      adaptiveContrast: equal,
                      onShare: _share,
                      onSave: _save,
                      onExport: () => unawaited(_openCurrentExport(context)),
                    ),
                  ),
                if (_indexSortOpen && !spotlight)
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => setState(() => _indexSortOpen = false),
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
                                  child: SpeciesSortBar(
                                    open: true,
                                    modal: true,
                                    modalTitle: 'Filters',
                                    countBy: _homeCountBy,
                                    onSelectCountBy: _selectHomeCountBy,
                                    presets: homePresets,
                                    onTogglePreset: _toggleHomePreset,
                                    sortKey: _homeSort,
                                    ascending: _homeSortAsc,
                                    showLabels: (equal ? _findsLabels : _homeLabels) || app.settings.nativeAllNameTickets,
                                    onToggleLabels: () {
                                      if (app.settings.nativeAllNameTickets) {
                                        app.settings.update((x) => x.nativeAllNameTickets = false);
                                        setState(() {
                                          if (equal) {
                                            _findsLabels = false;
                                          } else {
                                            _homeLabels = false;
                                          }
                                        });
                                      } else {
                                        setState(() {
                                          if (equal) {
                                            _findsLabels = !_findsLabels;
                                          } else {
                                            _homeLabels = !_homeLabels;
                                          }
                                        });
                                      }
                                    },
                                    searchQuery: _homeSearch,
                                    onSearchChanged: (v) => setState(() => _homeSearch = v),
                                    availableTags: homeTags,
                                    selectedTagIds: _homeTags,
                                    onToggleTag: (id) => setState(() {
                                      if (!_homeTags.remove(id)) _homeTags.add(id);
                                    }),
                                    showLikely: false,
                                    onReset: () => _resetHomeFilters(notify: true),
                                    centered: false,
                                    showTrigger: false,
                                    onToggleOpen: () => setState(() => _indexSortOpen = false),
                                    onClose: () => setState(() => _indexSortOpen = false),
                                    onSelect: _selectHomeSort,
                                    onFlipDirection: _flipHomeSort,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (_note != null)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: AnimatedOpacity(
                        opacity: _noteShown ? 1 : 0,
                        duration: const Duration(milliseconds: 250),
                        child: const ColoredBox(color: Color(0x3D2A241C)),
                      ),
                    ),
                  ),
                if (_note != null)
                  Positioned.fill(
                    child: IgnorePointer(
                      ignoring: !_noteShown,
                      child: AnimatedOpacity(
                        opacity: _noteShown ? 1 : 0,
                        duration: const Duration(milliseconds: 250),
                        child: Padding(
                          padding: EdgeInsets.symmetric(horizontal: cornerLeft),
                          child: PlateNote(
                            alignment: Alignment.center,
                            text: _note!,
                            action: _noteAction,
                            onAction: _noteDo == null
                                ? null
                                : () {
                                    setState(() => _noteShown = false);
                                    _noteDo!();
                                  },
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          ],
        );
      },
    );
  }

  /// The page's header as the app fills it in Listen here: the title with
  /// the session's number, then, each on its own line, when, where (just
  /// the position), the weather (its picture and the temperature), and,
  /// when switched on (Settings > Display, nativeTotals), the totals. Every line stops short of the buttons beside it
  /// (record, pill, menu). [width] is the room from the
  /// left padding to the screen's right edge.
  Widget _heading(Session? ses, int i, int n, int species, int calls, double width,
      {bool totals = true, StationFeed? feed, bool mobilePeriod = false}) {
    // #sub{font-style:italic;color:sepia;font-size:.95rem}, three block spans;
    // or, when chosen (Settings > Display, nativeTitleCaps), the whole
    // heading in small capitals as Index of Species is set
    final capsOn = app.settings.nativeTitleCaps;
    // the lines under the title in the title's ink, or in sepia when chosen
    // (Settings > Display, nativeHeadingInk)
    final lines = app.settings.nativeHeadingInk ? ink : sepia;
    final sub = capsOn
        ? TextStyle(fontFamily: caps, fontSize: 14.4, letterSpacing: 14.4 * .06, color: lines, height: 1.5)
        : TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 15.2, color: lines, height: 1.5);
    // record 44, pill 82, menu 48, and edge gap: the heading stops clear of them
    final row1Title = app.settings.verticalSourcePill ? 156.0 : 194.0;
    final row2Meta = !app.settings.nativeShowTitle
        ? row1Title
        : app.settings.verticalSourcePill
            ? (feed != null && feed.canLight ? 124.0 : 80.0)
            : 96.0;
    final tag = feed != null
        ? feed.station.name
        : (n > 0 && i >= 0 ? '${i + 1}' : null);
    final weather = feed != null ? feed.weather : ses?.weather;
    final temp = (weather?['temperatureC'] as num?)?.round();
    final sky = weather?['symbol'] as String?;
    // a station: its name on the same line as the dates shown (as a session's
    // number), then its place, its weather, and on a phone the tappable period
    // cycler under the weather.
    final when = feed != null
        ? feed.dates
        : ses == null
            ? 'Nothing recorded yet — tap record to listen.'
            : day(ses.start);
    final showTag = tag != null;
    final showWhen = app.settings.nativeShowDate;
    final watchActive = feed == null &&
        app.engine.running &&
        _watchEndsAt != null &&
        _watchEndsAt!.isAfter(DateTime.now());
    if (watchActive) {
      final rem = _watchEndsAt!.difference(DateTime.now());
      final remSec = math.max(0, rem.inSeconds);
      final mm = (remSec ~/ 60).toString().padLeft(2, '0');
      final ss = (remSec % 60).toString().padLeft(2, '0');
      return MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            hapticTap();
            unawaited(_openBirdWatch());
          },
          child: Column(
            key: _headKey,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: math.max(120, width - row1Title)),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    const Icon(Symbols.self_improvement, size: 22, color: ink),
                    const SizedBox(width: 8),
                    Text(
                      '$mm:$ss',
                      style: TextStyle(
                        fontFamily: capsOn ? caps : serif,
                        fontSize: ((width + 16) * .022).clamp(22.0, 29.0),
                        letterSpacing: 1.0,
                        color: ink,
                        height: 1.05,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 3.2),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: math.max(120, width - row2Meta)),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Image.asset(
                      'assets/icons/species/species.png',
                      width: 17,
                      height: 17,
                      color: ink,
                      colorBlendMode: BlendMode.srcIn,
                      filterQuality: FilterQuality.high,
                      errorBuilder: (_, __, ___) => const Icon(Symbols.flutter_dash, size: 17, color: ink),
                    ),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        species > 0
                            ? 'Hour · $species species'
                            : 'Hour · listening quietly…',
                        style: sub,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }
    return Column(
      key: _headKey,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (app.settings.nativeShowTitle) ...[
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: math.max(120, width - row1Title)),
          child: Text(
            'birdsongs.ai',
            // a little smaller than the page's h1 (clamp(1.6rem,2.6vw,2.2rem));
            // in small capitals like Index of Species when chosen
            style: capsOn
                ? TextStyle(
                    fontFamily: caps,
                    fontSize: ((width + 16) * .021).clamp(20.0, 27.0),
                    letterSpacing: ((width + 16) * .021).clamp(20.0, 27.0) * .06,
                    color: ink,
                    height: 1.1)
                : TextStyle(
                    fontFamily: serif,
                    fontSize: ((width + 16) * .022).clamp(22.0, 30.0),
                    letterSpacing: -.15,
                    color: ink,
                    height: 1.05),
          ),
        ),
        const SizedBox(height: 3.2),
        ],
        if (showWhen || (app.settings.nativeShowTitle && showTag))
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: math.max(120, width - row1Title)),
            child: Text.rich(
              TextSpan(
                style: sub,
                children: [
                  if (showTag) ...[
                    WidgetSpan(
                      alignment: PlaceholderAlignment.middle,
                      child: Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: Icon(
                          feed != null ? Symbols.sensors : Symbols.mic,
                          size: (sub.fontSize ?? 14) + 1.5,
                          weight: 500,
                          color: ink,
                        ),
                      ),
                    ),
                    TextSpan(text: tag, style: sub.copyWith(color: ink)),
                    if (showWhen) const TextSpan(text: ' · '),
                  ],
                  if (showWhen) TextSpan(text: when),
                ],
              ),
            ),
          ),
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: math.max(120, width - row2Meta)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (app.settings.nativeShowDate && species > 0)
                () {
                  final rate = totals && app.settings.nativeTotals && feed == null && ses != null
                      ? speciesPerHour(species, (ses.end ?? DateTime.now()).difference(ses.start))
                      : null;
                  final rateSuffix = rate == null ? '' : ' · ${formatRatePerHour(rate)}';
                  final speciesLine = (totals && app.settings.nativeTotals)
                      ? '$species species from ${thousands(calls)} ${calls == 1 ? 'call' : 'calls'}$rateSuffix.'
                      : '$species species';
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Image.asset(
                        'assets/icons/species/species.png',
                        width: 17,
                        height: 17,
                        color: ink,
                        colorBlendMode: BlendMode.srcIn,
                        filterQuality: FilterQuality.high,
                        errorBuilder: (_, __, ___) => Icon(Symbols.flutter_dash, size: 17, color: ink),
                      ),
                      const SizedBox(width: 5),
                      Flexible(child: Text(speciesLine, style: sub)),
                    ],
                  );
                }(),
              if (app.settings.nativeShowDate && (temp != null || sky != null))
                Tooltip(
                  message: weatherWords(weather),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (sky != null)
                        Padding(
                          padding: const EdgeInsets.only(right: 5),
                          child: Icon(weatherIcon(sky), size: 17, color: lines),
                        ),
                      if (temp != null) Text('$temp°C', style: sub),
                    ],
                  ),
                ),
              if (feed != null && mobilePeriod) _spanCycle(feed, sub),
              if (app.settings.nativeShowDate && feed != null && feed.lightNote != null && feed.light != Light.all)
                Text(feed.lightNote!, style: sub.copyWith(color: sepia)),
            ],
          ),
        ),
      ],
    );
  }

  /// The collage (collage_view.dart), once every plate of the session is
  /// ready, so the birds appear in their places; until then, the page's
  /// "Preparing the plate" and its rule. After that they only move when
  /// something asks them to: the sizing button, the window changing size, or
  /// a new bird joining while listening (it appears once its plate is
  /// ready, and the rest make room).
  Widget _sampleBanner(String message) {
    final openModels = message.contains('Models');
    return PaperSurface(
      borderRadius: 14,
      opacity: 0.90,
      padding: EdgeInsets.fromLTRB(14, 7, openModels ? 8 : 14, 7),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontFamily: serif,
                fontStyle: FontStyle.italic,
                fontSize: 14.5,
                height: 1.3,
                color: ink,
              ),
            ),
          ),
          if (openModels) ...[
            const SizedBox(width: 8),
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: madder,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                minimumSize: const Size(0, 28),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                textStyle: const TextStyle(fontFamily: caps, fontSize: 13),
              ),
              onPressed: widget.openSettings,
              child: const Text('Models'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _collage(Session? ses, List<_Row> rows, String? newest, double width, double height,
      {required String sizeBy,
      bool isSample = false,
      String searchQuery = '',
      Iterable<String> tagIds = const []}) {
    final baseShowing = isSample
        ? 'sample|${_style.name}|${app.settings.nativeParts ? 'parts' : ''}'
        : _showingFor(ses);
    final showing = collageShowingKey(
      baseShowing,
      sizeBy: sizeBy,
      searchQuery: searchQuery,
      tagIds: tagIds,
    );
    final ready = [for (final r in rows) if (_art.containsKey(r.sci)) r];
    // Not before the height is known either (_measure), or they would be
    // placed once and then again.
    if (_revealed != showing) {
      if (ready.length < rows.length || (sizeBy != 'equal' && app.settings.nativeFit && _others == null)) {
        return SizedBox(
          width: width,
          height: height,
          child: Center(child: PlateStatus(done: ready.length, of: rows.length)),
        );
      }
      _revealed = showing;
    }
    final ordered = _sortRows(ready, sort: _homeSort, asc: _homeSortAsc, ses: ses, feed: _feed);
    final preserveLocalTime = sizeBy == 'time' && _homeSort == 'recent' && !_homeSortAsc;
    final effectiveSizeBy = sizeBy == 'equal'
        ? 'equal'
        : (preserveLocalTime ? 'time' : 'calls');
    double? collageWeight(_Row r, int index, int total) {
      if (effectiveSizeBy == 'equal' || effectiveSizeBy == 'time') return r.displayWeight;
      if (!_homeSortAsc) {
        switch (_homeSort) {
          case 'visits':
            return r.displayWeight ?? (r.visits > 0 ? r.visits : r.count).toDouble();
          case 'calls':
            return r.displayWeight ?? r.count.toDouble();
          case 'wingspan':
            return _traits?.of(r.sci)?.wingspanCm ?? 0.5;
          case 'weight':
            final g = _traits?.of(r.sci)?.massGrams;
            return g != null && g > 0 ? math.sqrt(g) : 0.5;
          case 'likely':
            final p = app.geo.likelihoodToday(r.sci);
            return p != null ? math.max(0.5, p * 100) : 0.5;
        }
      }
      // Ascending sorts (smallest / lightest / fewest / oldest) and qualitative
      // sorts (Latest, Active, Rarity, Name, Species, Region, Colour, Artist)
      // promote `ordered.first` into the largest centre hero spot.
      if (_homeSort == 'recent' && !_homeSortAsc && _homeCountBy == 'visits') {
        return (r.visits > 0 ? r.visits : r.count).toDouble();
      }
      return (total - index).toDouble();
    }

    final showTickets = (sizeBy == 'equal' ? _findsLabels : _homeLabels) || app.settings.nativeAllNameTickets;
    final deepMaxScale = math.max(14.0, math.sqrt(ordered.length) * 2.0);
    final collage = CollageView(
      birds: [
        for (var idx = 0; idx < ordered.length; idx++)
          CollageBird(
            ordered[idx].sci,
            ordered[idx].common,
            ordered[idx].count,
            ordered[idx].last,
            displayWeight: collageWeight(ordered[idx], idx, ordered.length),
            activeMinutes: ordered[idx].activeMinutes,
          )
      ],
      art: _art,
      size: Size(width, height),
      sizeBy: effectiveSizeBy,
      markAt: app.settings.nativeMarkAt,
      newest: newest,
      live: isSample ? const <String>{} : app.engine.liveSpecies,
      detectionTriggers: isSample ? const <String, int>{} : _detectTriggersSnapshot,
      showHoverInfo: app.settings.nativeHoverInfo,
      showAllNameTickets: showTickets,
      allowDrag: false,
      liveGrace: isSample ? Duration.zero : const Duration(seconds: 5),
      animatedPlates: app.settings.nativeAnimatedPlates,
      sizeExponent: app.settings.nativeCollageScale,
      resolutionScale: _zoomTier,
      zoomScale: _zoomScale,
      onOpen: (b) {
        final row = rows.where((r) => r.sci == b.sci).firstOrNull;
        if (row != null) _openCard(row, isSample: isSample);
      },
    );
    return ZoomableCollage(
      // A new session or style is a new collage: nothing glides across from
      // the one before, and it starts unzoomed. High-res optical zoom + pan
      // work identically on both the home collage and No pecking order.
      key: ValueKey('$showing|$effectiveSizeBy|$_homeCountBy|$_homeSort|$_homeSortAsc'),
      size: Size(width, height),
      allPlatforms: true,
      maxScale: deepMaxScale,
      onScaleTier: (t) {
        if (mounted && t != _zoomTier) setState(() => _zoomTier = t);
      },
      onZoomChanged: (z) {
        if (mounted && (z - _zoomScale).abs() > 0.01) setState(() => _zoomScale = z);
      },
      onHold: (held) {
        final want = held ? baseShowing : null;
        if (want != _holdFor && mounted) setState(() => _holdFor = want);
      },
      child: collage,
    );
  }

  /// Modern translucent share / save / export popover matching [SpeciesSortBar].
  Widget _shareMenu({
    required Key key,
    required String tooltip,
    required VoidCallback onShare,
    required VoidCallback onSave,
    VoidCallback? onExport,
    bool adaptiveContrast = false,
  }) {
    final glyph = Icon(Symbols.ios_share, color: adaptiveContrast ? adaptiveInkSource : ink);
    return Builder(
      builder: (bc) => IconButton(
        key: key,
        constraints: const BoxConstraints.tightFor(width: 40, height: 40),
        padding: EdgeInsets.zero,
        iconSize: 22,
        tooltip: tooltip,
        icon: adaptiveContrast ? AdaptiveContrast(child: glyph) : glyph,
        color: ink,
        onPressed: () async {
          hapticTap();
          final picked = await showModernMenu<String>(
            anchorContext: bc,
            minWidth: 184,
            items: [
              const ModernMenuItem(value: 'share', icon: Symbols.ios_share, label: 'Share'),
              const ModernMenuItem(value: 'save', icon: Symbols.photo_library, label: 'Save to Photos'),
              if (onExport != null)
                const ModernMenuItem(value: 'export', icon: Symbols.download, label: 'Export data'),
            ],
          );
          if (picked == 'share') onShare();
          if (picked == 'save') onSave();
          if (picked == 'export') onExport?.call();
        },
      ),
    );
  }

  /// Combined Latest & Most heard view: stacked one above the other on mobile
  /// (width <= 720), side by side on larger screens.
  Widget _spotlight(List<_Row> rows, String? newest, {bool isSample = false, String? sampleMessage}) {
    if (rows.isEmpty) {
      return Center(
        child: Padding(
          padding: EdgeInsets.fromLTRB(24, 64, 24, 16 + _bottomRoom),
          child: const Text(
            'Asking the station…',
            textAlign: TextAlign.center,
            style: TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 18, color: sepia),
          ),
        ),
      );
    }
    var mostHeard = rows.first;
    for (final r in rows.skip(1)) {
      final rw = r.displayWeight ?? r.count.toDouble();
      final mw = mostHeard.displayWeight ?? mostHeard.count.toDouble();
      if (rw > mw) mostHeard = r;
    }
    final latestRow = rows.firstWhere((x) => x.sci == newest, orElse: () => rows.first);
    _ensure([latestRow, mostHeard]);

    final last = latestRow.last;
    final latestDetail = isSample
        ? 'Sample plate'
        : last == null
            ? ''
            : (sameDay(last, DateTime.now()) ? clock(last) : '${dayMonth(last)}, ${clock(last)}');
    final mostDetail = isSample
        ? '${calls(mostHeard.count)} (sample)'
        : (mostHeard.activeMinutes > 0 && mostHeard.displayWeight != null
            ? '${mostHeard.activeMinutes} active min · ${calls(mostHeard.count)}'
            : '${calls(mostHeard.count)} this session');

    return LayoutBuilder(
      builder: (context, box) {
        final narrow = box.maxWidth <= 720;
        final panelWidth = narrow ? box.maxWidth - 32 : (box.maxWidth - 65) / 2;
        final latestPanel = _spotlightPanel('Most recent', latestRow, latestDetail, panelWidth, narrow, isSample: isSample);
        final mostPanel = _spotlightPanel('Most heard', mostHeard, mostDetail, panelWidth, narrow, isSample: isSample);
        return Stack(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + _bottomRoom),
              child: narrow
                  ? Column(
                      children: [
                        Expanded(child: latestPanel),
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 10),
                          child: Divider(height: 1, color: rule),
                        ),
                        Expanded(child: mostPanel),
                      ],
                    )
                  : Row(
                      children: [
                        Expanded(child: latestPanel),
                        const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 16),
                          child: VerticalDivider(width: 1, color: rule),
                        ),
                        Expanded(child: mostPanel),
                      ],
                    ),
            ),
            if (sampleMessage != null)
              Positioned(
                left: 16,
                right: 16,
                bottom: 12 + _bottomRoom,
                child: Center(child: _sampleBanner(sampleMessage)),
              ),
          ],
        );
      },
    );
  }

  Widget _spotlightPanel(String heading, _Row r, String detail, double width, bool narrow, {bool isSample = false}) {
    final art = _art[r.sci];
    final titleSize = narrow ? (width * .052).clamp(18.0, 24.0) : (width * .048).clamp(20.0, 30.0);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _openCard(r, isSample: isSample),
      child: Semantics(
        button: true,
        label: '$heading: ${r.common}, open its card',
        child: Column(
          children: [
            Text(
              heading,
              textAlign: TextAlign.center,
              style: const TextStyle(fontFamily: caps, fontSize: 13, letterSpacing: 1.1, color: sepia),
            ),
            const SizedBox(height: 6),
            Expanded(
              child: art == null
                  ? const SizedBox.expand()
                  : SizedBox.expand(
                      child: PlateImage(
                        art: art,
                        width: width,
                        animate: app.settings.nativeAnimatedPlates == 'all',
                      ),
                    ),
            ),
            const SizedBox(height: 6),
            Text(
              r.common,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontFamily: serif, fontSize: titleSize, height: 1.18, color: ink),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 1.5),
              child: Text(
                r.sci,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontFamily: serif,
                    fontStyle: FontStyle.italic,
                    fontSize: narrow ? 14.5 : 17,
                    color: sepia),
              ),
            ),
            if (detail.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  detail,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontFamily: serif, fontSize: narrow ? 14.5 : 17, color: madder),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// How tall the collage is, with its margins. Fitted on one screen (the page's fitPlate): the
  /// screen less the heading and the index, and never under 140. Otherwise
  /// the page's own: the screen less 8.5rem and at least 420, or three wide
  /// to four tall on a narrow screen.
  double _plateHeight(double width, double screen) {
    if (app.settings.nativeFit) {
      final others = _others;
      // a first guess, only ever seen behind "Preparing the plate"
      return others == null ? math.max(140, screen * .5) : math.max(140, screen - others);
    }
    return width <= 720 ? width * 4 / 3 : math.max(420, screen - 136);
  }

  /// After each frame: the height of everything but the collage, for
  /// [_plateHeight].
  void _measure() {
    if (!mounted) return;
    final head = _headKey.currentContext?.size?.height, index = _indexKey.currentContext?.size?.height;
    if (head != null && index != null && ((head - _headH).abs() > .5 || (index - _indexH).abs() > .5)) {
      setState(() {
        _headH = head;
        _indexH = index;
      });
    }
    final all = _allKey.currentContext?.size?.height, plate = _plateKey.currentContext?.size?.height;
    if (all == null || plate == null) return;
    // and the scroll view's padding above and below
    final others = all - plate + 2 * _fadeRoom;
    if (_others == null || (others - _others!).abs() > .5) setState(() => _others = others);
  }
}

/// Lifetime-species heart indicator under the menu icon. Whenever [beatToken]
/// increments (a bird detection arrives), the heart turns red, fills in,
/// performs a 2-second lub-dub heartbeat animation, and returns cleanly to
/// the black Material outline. Tapping opens the Species Journal.
class _HeartCounter extends StatefulWidget {
  const _HeartCounter({
    required this.count,
    required this.beatToken,
    this.adaptiveContrast = false,
    this.onTap,
  });

  final int count;
  final int beatToken;
  final bool adaptiveContrast;
  final VoidCallback? onTap;

  @override
  State<_HeartCounter> createState() => _HeartCounterState();
}

class _HeartCounterState extends State<_HeartCounter> with SingleTickerProviderStateMixin {
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2000),
  )..addStatusListener((status) {
      if ((status == AnimationStatus.completed || status == AnimationStatus.dismissed) && mounted) {
        setState(() {});
      }
    });

  late final Animation<double> _scale = TweenSequence<double>([
    TweenSequenceItem(tween: Tween(begin: 1.0, end: 1.32).chain(CurveTween(curve: Curves.easeOut)), weight: 7),
    TweenSequenceItem(tween: Tween(begin: 1.32, end: 1.0).chain(CurveTween(curve: Curves.easeIn)), weight: 8),
    TweenSequenceItem(tween: Tween(begin: 1.0, end: 1.24).chain(CurveTween(curve: Curves.easeOut)), weight: 6),
    TweenSequenceItem(tween: Tween(begin: 1.24, end: 1.0).chain(CurveTween(curve: Curves.easeIn)), weight: 9),
    TweenSequenceItem(tween: ConstantTween(1.0), weight: 15),
    TweenSequenceItem(tween: Tween(begin: 1.0, end: 1.28).chain(CurveTween(curve: Curves.easeOut)), weight: 7),
    TweenSequenceItem(tween: Tween(begin: 1.28, end: 1.0).chain(CurveTween(curve: Curves.easeIn)), weight: 8),
    TweenSequenceItem(tween: Tween(begin: 1.0, end: 1.20).chain(CurveTween(curve: Curves.easeOut)), weight: 6),
    TweenSequenceItem(tween: Tween(begin: 1.20, end: 1.0).chain(CurveTween(curve: Curves.easeIn)), weight: 10),
    TweenSequenceItem(tween: ConstantTween(1.0), weight: 24),
  ]).animate(_anim);

  @override
  void didUpdateWidget(_HeartCounter old) {
    super.didUpdateWidget(old);
    if (widget.beatToken != old.beatToken && widget.beatToken > 0) {
      _anim.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: widget.onTap != null,
      label: 'Field Notes: ${thousands(widget.count)} species',
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          hoverColor: ink.withValues(alpha: 0.08),
          highlightColor: ink.withValues(alpha: 0.12),
          onTap: widget.onTap == null
              ? null
              : () {
                  hapticTap();
                  widget.onTap!();
                },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            child: AnimatedBuilder(
              animation: _anim,
              builder: (context, _) {
                final beating = _anim.isAnimating;
                final useAdaptive = widget.adaptiveContrast && !beating;
                final glyphColor = useAdaptive && !beating ? adaptiveInkSource : heartRed;
                final textColor = useAdaptive ? adaptiveInkSource : ink;
                final content = Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(right: 5),
                      child: Transform.scale(
                        scale: beating ? _scale.value : 1.0,
                        child: Icon(
                          Symbols.favorite,
                          fill: 1.0,
                          size: 16,
                          color: glyphColor,
                        ),
                      ),
                    ),
                    Text(
                      thousands(widget.count),
                      style: TextStyle(
                        fontFamily: serif,
                        fontSize: 15,
                        height: 1.2,
                        color: textColor,
                      ),
                    ),
                  ],
                );
                return useAdaptive ? AdaptiveContrast(child: content) : content;
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// A picture for MET Norway's weather symbol ("partlycloudy_day",
/// "lightrainshowers_night", ...), from Google's Material Symbols pack.
/// Moved to [ui/format.dart] so both plates and summaries can share it.

/// A bird's card from a remote station: the particulars its list gave,
/// then what the station says when asked (station_feed.dart).
class _StationCard implements CardSource {
  _StationCard(this.feed, this.s);

  final StationFeed feed;
  final StationSpecies s;

  @override
  String get sci => s.sci;
  @override
  String get common => s.common;

  @override
  List<(String, String)> get rows {
    final hours = distinctClockHoursOf(s.hourly);
    return [
      ('Heard', calls(s.count)),
      if (s.rawCount > s.count) ('Raw hits', thousands(s.rawCount)),
      if (s.activeMinutes > 0)
        ('Active minutes', s.activeMinutes == 1 ? '1 min' : '${thousands(s.activeMinutes)} min'),
      if (hours > 1) ('Hours heard', '$hours of 24 h'),
      if (s.visits > 1 && s.visits < s.count)
        ('Visits', thousands(s.visits)),
      if (s.first != null) ('First heard', whenHeard(s.first!)),
      if (s.maxConf > 0) ('Surest identification', inHundred(s.maxConf)),
      if (s.avgConf > 0) ('Usual confidence', inHundred(s.avgConf)),
      if (s.daysKnown > 0)
        ('Known at this station', s.daysKnown == 1 ? 'since yesterday' : 'for ${thousands(s.daysKnown)} days'),
    ];
  }

  @override
  Future<List<(String, String)>> moreRows() => feed.particulars(s);
  @override
  Future<({List<int> hours, String label})?> hours() => feed.hourly(s);
  @override
  Future<List<({DateTime day, int count})>?> trend() => feed.trend(s);
  @override
  Future<List<CardRecording>> recordings() async => [
        for (final r in await feed.recordings(s))
          CardRecording(
            key: '${r.at.millisecondsSinceEpoch}',
            at: r.at,
            confidence: r.confidence,
            weather: r.weather,
            url: r.audioUrl,
            clip: r.clip,
            spectrogramUrl: r.spectrogramUrl,
          )
      ];
}

/// Synthetic particulars for a bird tapped on the default sample plate.
class _SampleCard implements CardSource {
  _SampleCard(this.r);

  final _Row r;

  @override
  String get sci => r.sci;
  @override
  String get common => r.common;
  @override
  List<(String, String)> get rows => [
        ('Sample plate', calls(r.count)),
      ];
  @override
  Future<List<(String, String)>> moreRows() async => const [];
  @override
  Future<({List<int> hours, String label})?> hours() async => null;
  @override
  Future<List<({DateTime day, int count})>?> trend() async => null;
  @override
  Future<List<CardRecording>> recordings() async => const [];
}

/// Stable identity key for a collage view. Changes when the session, style,
/// view mode, or active search/tag filter changes — never merely because a
/// new species arrived during live recording.
String collageShowingKey(
  String baseShowing, {
  required String sizeBy,
  String searchQuery = '',
  Iterable<String> tagIds = const [],
}) {
  final q = searchQuery.trim().toLowerCase();
  final tags = [
    for (final t in tagIds)
      if (t.trim().isNotEmpty) t.trim().toLowerCase(),
  ]..sort();
  final filterKey = q.isEmpty && tags.isEmpty ? '' : '$q|${tags.join(",")}';
  if (sizeBy == 'equal') {
    return filterKey.isEmpty ? '$baseShowing|equal' : '$baseShowing|equal|$filterKey';
  }
  return filterKey.isEmpty ? baseShowing : '$baseShowing|q:$filterKey';
}
