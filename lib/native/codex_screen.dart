import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data' show Uint8List;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData, LogicalKeyboardKey;
import 'package:material_symbols_icons/symbols.dart';
import 'package:plate_share/plate_share.dart';

import '../app_state.dart';
import '../config/release_flags.dart';
import '../engine/geo_advisor.dart';
import '../main.dart' show caps, heartRed, ink, paper, paperDeep, rule, sepia, serif;
import '../store/ecological_export.dart';
import '../store/journal_store.dart';
import '../ui/paper_surface.dart';
import '../ui/plate_buttons.dart' show ModernMenuItem, PlateNote, showModernMenu;
import 'bird_card.dart';
import 'bird_records.dart' show RangeSeason;
import 'bird_tags.dart';
import 'codex_catalog.dart';
import 'collage_view.dart' show PaperBackground, PlateImage;
import 'plate_library.dart';
import 'reference_audio.dart';
import 'sonograph_grid.dart';
import 'sonograph_screen.dart';
import 'species_sort.dart';
import 'species_traits.dart';
import 'walk_summary_sheet.dart';

enum _CodexScope {
  all('all', 'All', Symbols.menu_book),
  likely('likely', 'Likely today', Symbols.visibility),
  heard('heard', 'Heard', Symbols.favorite),
  plates('plates', 'Vintage plates', Symbols.auto_awesome),
  curated('curated', 'Curated', Symbols.verified);

  const _CodexScope(this.id, this.label, this.icon);
  final String id;
  final String label;
  final IconData icon;

  static _CodexScope byId(String id) =>
      _CodexScope.values.firstWhere((s) => s.id == id, orElse: () => _CodexScope.all);
}

final _codexScopeOptions = <FilterScopeOption>[
  for (final s in _CodexScope.values)
    FilterScopeOption(s.id, s.label, s.icon, isDefault: s == _CodexScope.all),
];

/// Full species database museum gallery ("Codex"), opened from the Menu.
///
/// Renders 10,000+ species at 60 fps on a true virtualized 2D zoom-and-pan
/// museum canvas matching *No pecking order* (pinch/trackpad zoom, 2D drag &
/// kinetic scroll, deep zoom-out to 12–24 columns, full-res zoom into a single
/// bird), with one unified per-view Filters bar (Search + Scope + multi-select
/// Bird Tags + Labels + Sort) and a live species count badge beside the filter.
class CodexScreen extends StatefulWidget {
  const CodexScreen({
    super.key,
    required this.app,
    required this.lib,
    required this.traits,
    this.journalOnly = false,
    this.initialTagId,
    this.initialTagIds = const {},
    this.extraSpecies = const [],
    this.stationPlace,
    this.stationName,
    this.onOpenSpeciesMap,
    this.onOpenDiscoveredMap,
    this.onExport,
  });

  final AppState app;
  final PlateLibrary lib;
  final SpeciesTraits traits;
  final bool journalOnly;
  final String? initialTagId;
  final Set<String> initialTagIds;
  final List<({String sci, String common, int count, DateTime? last})> extraSpecies;
  final (double, double)? stationPlace;
  final String? stationName;
  final VoidCallback? onOpenDiscoveredMap;
  final Future<void> Function(BuildContext context)? onExport;
  final void Function(
    String sci,
    String common, {
    required bool nearby,
    required RangeSeason season,
    required List<({String sci, String common})> catalog,
  })? onOpenSpeciesMap;

  static Future<void> open(
    BuildContext context, {
    required AppState app,
    required PlateLibrary lib,
    required SpeciesTraits traits,
    bool journalOnly = false,
    String? initialTagId,
    Set<String> initialTagIds = const {},
    List<({String sci, String common, int count, DateTime? last})> extraSpecies = const [],
    (double, double)? stationPlace,
    String? stationName,
    VoidCallback? onOpenDiscoveredMap,
    Future<void> Function(BuildContext context)? onExport,
    void Function(
      String sci,
      String common, {
      required bool nearby,
      required RangeSeason season,
      required List<({String sci, String common})> catalog,
    })? onOpenSpeciesMap,
  }) {
    return Navigator.of(context).push(PageRouteBuilder<void>(
      fullscreenDialog: true,
      transitionDuration: const Duration(milliseconds: 200),
      reverseTransitionDuration: const Duration(milliseconds: 160),
      transitionsBuilder: (_, a, __, child) => FadeTransition(opacity: a, child: child),
      pageBuilder: (_, __, ___) => CodexScreen(
        app: app,
        lib: lib,
        traits: traits,
        journalOnly: journalOnly,
        initialTagId: initialTagId,
        initialTagIds: initialTagIds,
        extraSpecies: extraSpecies,
        stationPlace: stationPlace,
        stationName: stationName,
        onOpenDiscoveredMap: onOpenDiscoveredMap,
        onExport: onExport,
        onOpenSpeciesMap: onOpenSpeciesMap,
      ),
    ));
  }

  static Future<void> openJournal(
    BuildContext context, {
    required AppState app,
    required PlateLibrary lib,
    required SpeciesTraits traits,
    (double, double)? stationPlace,
    String? stationName,
    VoidCallback? onOpenDiscoveredMap,
    Future<void> Function(BuildContext context)? onExport,
    void Function(
      String sci,
      String common, {
      required bool nearby,
      required RangeSeason season,
      required List<({String sci, String common})> catalog,
    })? onOpenSpeciesMap,
  }) =>
      open(
        context,
        app: app,
        lib: lib,
        traits: traits,
        journalOnly: true,
        stationPlace: stationPlace,
        stationName: stationName,
        onOpenDiscoveredMap: onOpenDiscoveredMap,
        onExport: onExport,
        onOpenSpeciesMap: onOpenSpeciesMap,
      );

  @override
  State<CodexScreen> createState() => _CodexScreenState();
}

class _CodexScreenState extends State<CodexScreen> {
  List<CodexSpecies> _all = const [];
  bool _loading = true;
  late _CodexScope _scope;

  // Per-view Codex filter state (completely independent from Home & No pecking order).
  bool _filterOpen = false;
  SonographGridMode _sonographMode = SonographGridMode.off;
  bool _autoSummaryShown = false;
  bool _capturing = false;
  int _presetCycleIndex = 0;
  String _search = '';
  final Set<String> _tagIds = {};
  late bool _showLabels = widget.journalOnly;
  late String _sortKey;
  late bool _sortAsc;

  final _shotKey = GlobalKey();
  final _shareBtnKey = GlobalKey();
  final _canvasKey = GlobalKey<_ZoomableCodexCanvasState>();

  // Dual-lane, viewport-prioritized plate streamer with 60 ms coalesced repaints:
  // - Fast lane (disk-cached + Fugleramme CDN cut-outs): up to 14 concurrent
  // - Commons lane (Wikimedia API lookups): up to 4 concurrent so we never hit 429s
  final Map<String, PlateArt?> _art = {};
  final Map<String, PlateArt?> _pendingArt = {};
  final Set<String> _inFlightSci = {};
  List<CodexSpecies> _fastQueue = [];
  List<CodexSpecies> _commonsQueue = [];
  int _fastInFlight = 0;
  int _commonsInFlight = 0;
  Timer? _flushTimer;
  Timer? _noteTimer;
  String? _note;
  bool _noteShown = false;
  String _lastViewportKey = '';
  static const _maxFastConcurrent = 14;
  static const _maxCommonsConcurrent = 4;

  @override
  void dispose() {
    _flushTimer?.cancel();
    _noteTimer?.cancel();
    super.dispose();
  }

  void _say(String text, {int seconds = 2}) {
    if (!mounted) return;
    _noteTimer?.cancel();
    setState(() {
      _note = text;
      _noteShown = true;
    });
    _noteTimer = Timer(Duration(seconds: seconds), () {
      if (mounted) setState(() => _noteShown = false);
    });
  }

  AppState get app => widget.app;
  PlateStyle get _style => PlateStyle.named(app.settings.nativePlateStyle);

  @override
  void initState() {
    super.initState();
    if (widget.initialTagId != null) _tagIds.add(widget.initialTagId!);
    _tagIds.addAll(widget.initialTagIds);

    if (widget.journalOnly) {
      _scope = _CodexScope.heard;
      _sortKey = 'recent';
      _sortAsc = false;
    } else if (_tagIds.length == 1 && _tagIds.contains('likely')) {
      _scope = _CodexScope.likely;
      _tagIds.remove('likely');
      _sortKey = 'likely';
      _sortAsc = false;
    } else if (_tagIds.length == 1 && _tagIds.contains('heard')) {
      _scope = _CodexScope.heard;
      _tagIds.remove('heard');
      _sortKey = 'calls';
      _sortAsc = false;
    } else {
      _scope = _CodexScope.all;
      _sortKey = 'name';
      _sortAsc = true;
    }
    _initData();
  }

  List<CodexSpecies> _journalSpeciesList() {
    final counts = <String, int>{};
    final latest = <String, DateTime>{};
    final names = <String, String>{};
    for (final d in app.store.all) {
      final sci = d.sci.trim();
      if (sci.isEmpty || app.settings.isIgnoredSpecies(d.common, sci)) continue;
      counts[sci] = (counts[sci] ?? 0) + 1;
      final prev = latest[sci];
      if (prev == null || d.at.isAfter(prev)) latest[sci] = d.at;
      if (d.common.trim().isNotEmpty && d.common.trim() != sci) {
        names.putIfAbsent(sci, () => d.common.trim());
      }
    }
    final list = <CodexSpecies>[];
    for (final entry in app.journal.activeEntries(app.settings)) {
      final sci = entry.sci;
      final baseName = (entry.common.isNotEmpty && entry.common != sci)
          ? entry.common
          : (names[sci] ?? entry.common);
      final common = app.curation.commonName(sci, baseName);
      final count = math.max(entry.count, counts[sci] ?? 0);
      final storeLast = latest[sci];
      final last = (storeLast != null && storeLast.isAfter(entry.lastSeenAt))
          ? storeLast
          : entry.lastSeenAt;
      list.add(CodexSpecies(
        sci: sci,
        common: common,
        heardCount: count,
        lastHeard: last,
      ));
    }
    return list;
  }

  Future<void> _initData() async {
    await Future.wait([
      widget.lib.ensureManifest(),
      app.geo.ensureToday(stationPlace: widget.stationPlace, stationName: widget.stationName),
    ]);
    final loaded = widget.journalOnly
        ? _journalSpeciesList()
        : await CodexCatalog.load(
            models: app.models,
            store: app.store,
            extra: widget.extraSpecies,
          );
    if (!mounted) return;
    setState(() {
      _all = loaded;
      _loading = false;
    });
    if (widget.journalOnly &&
        app.settings.autoShowSummary &&
        loaded.isNotEmpty &&
        !_autoSummaryShown) {
      _autoSummaryShown = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openJournalSummary();
      });
    }
  }

  /// Replaces pending queues whenever the viewport moves so visible birds
  /// always stream first (with a 2-row lookahead buffer) and off-screen birds
  /// never clog the network queue.
  void _syncViewport(String key, List<CodexSpecies> visible, List<CodexSpecies> prefetch) {
    if (key == _lastViewportKey) return;
    _lastViewportKey = key;
    final nextFast = <CodexSpecies>[];
    final nextCommons = <CodexSpecies>[];
    final seen = <String>{};

    void enqueue(CodexSpecies sp) {
      if (!seen.add(sp.sci)) return;
      if (_art.containsKey(sp.sci) || _pendingArt.containsKey(sp.sci) || _inFlightSci.contains(sp.sci)) return;
      if (widget.lib.isFastLane(sp.sci)) {
        nextFast.add(sp);
      } else {
        nextCommons.add(sp);
      }
    }

    for (final sp in visible) {
      enqueue(sp);
    }
    for (final sp in prefetch) {
      enqueue(sp);
    }
    _fastQueue = nextFast;
    _commonsQueue = nextCommons;
    _drainPlates();
  }

  void _drainPlates() {
    while (_fastInFlight < _maxFastConcurrent && _fastQueue.isNotEmpty) {
      final sp = _fastQueue.removeAt(0);
      if (_art.containsKey(sp.sci) || !_inFlightSci.add(sp.sci)) continue;
      _fastInFlight++;
      widget.lib.plateFor(sp.sci, sp.common, _style).then((art) {
        _fastInFlight--;
        _inFlightSci.remove(sp.sci);
        _queueArtPaint(sp.sci, art);
        _drainPlates();
      });
    }
    while (_commonsInFlight < _maxCommonsConcurrent && _commonsQueue.isNotEmpty) {
      final sp = _commonsQueue.removeAt(0);
      if (_art.containsKey(sp.sci) || !_inFlightSci.add(sp.sci)) continue;
      _commonsInFlight++;
      widget.lib.plateFor(sp.sci, sp.common, _style).then((art) {
        _commonsInFlight--;
        _inFlightSci.remove(sp.sci);
        _queueArtPaint(sp.sci, art);
        _drainPlates();
      });
    }
  }

  void _queueArtPaint(String sci, PlateArt? art) {
    if (!mounted) return;
    _pendingArt[sci] = art;
    _flushTimer ??= Timer(const Duration(milliseconds: 60), () {
      _flushTimer = null;
      if (!mounted || _pendingArt.isEmpty) return;
      setState(() {
        _art.addAll(_pendingArt);
        _pendingArt.clear();
      });
    });
  }

  bool get _isDefaultFilter =>
      _search.trim().isEmpty &&
      _tagIds.isEmpty &&
      _sonographMode == SonographGridMode.off &&
      _showLabels == widget.journalOnly &&
      (widget.journalOnly ? _scope == _CodexScope.heard : _scope == _CodexScope.all) &&
      _sortKey == (widget.journalOnly ? 'recent' : 'name') &&
      _sortAsc == !widget.journalOnly;

  List<({String label, String sortKey, bool asc, Set<String> tags})> _presetCycle() {
    final presentTags = <String>{
      for (final s in _all)
        for (final t in tagsForSpecies(
          sci: s.sci,
          common: s.common,
          trait: widget.traits.of(s.sci),
          likelihoodToday: app.geo.likelihoodToday(s.sci),
          heardByMe: s.heard,
          starred: app.settings.isStarred(s.sci),
        ))
          t.id,
    };
    return [
      if (widget.journalOnly)
        (label: 'Latest', sortKey: 'recent', asc: false, tags: const {})
      else
        (label: 'Default', sortKey: 'name', asc: true, tags: const {}),
      (label: 'Calls', sortKey: 'calls', asc: false, tags: const {}),
      (label: 'Family', sortKey: 'family', asc: true, tags: const {}),
      if (presentTags.contains('bocc_red'))
        (label: 'Endangered', sortKey: 'recent', asc: false, tags: const {'bocc_red'}),
      (label: 'Wingspan', sortKey: 'wingspan', asc: false, tags: const {}),
      (label: 'Weight', sortKey: 'weight', asc: false, tags: const {}),
      (label: 'Rarity', sortKey: 'rare', asc: true, tags: const {}),
      if (presentTags.contains('raptors'))
        (label: 'Raptors', sortKey: 'calls', asc: false, tags: const {'raptors'}),
      if (presentTags.contains('owls'))
        (label: 'Owls', sortKey: 'calls', asc: false, tags: const {'owls'}),
      if (widget.journalOnly)
        (label: 'A–Z', sortKey: 'name', asc: true, tags: const {}),
    ];
  }

  void _cyclePreset() {
    final cycle = _presetCycle();
    _presetCycleIndex = (_presetCycleIndex + 1) % cycle.length;
    final next = cycle[_presetCycleIndex];
    setState(() {
      _sortKey = next.sortKey;
      _sortAsc = next.asc;
      _tagIds
        ..clear()
        ..addAll(next.tags);
    });
    _say(
      _presetCycleIndex == 0 && _isDefaultFilter ? 'Filter: Reset' : 'Filter: ${next.label}',
      seconds: 2,
    );
  }

  Future<void> _shareScreenshot() async {
    if (_capturing) return;
    final box = _shareBtnKey.currentContext?.findRenderObject() as RenderBox?;
    final from = box == null ? null : box.localToGlobal(Offset.zero) & box.size;
    Uint8List? png;
    setState(() => _capturing = true);
    try {
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) {
        final shot = _shotKey.currentContext?.findRenderObject();
        if (shot is RenderRepaintBoundary) {
          final ratio = screenshotPixelRatio(shot.size, MediaQuery.devicePixelRatioOf(context));
          final image = await shot.toImage(pixelRatio: ratio);
          try {
            final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
            png = bytes?.buffer.asUint8List();
          } finally {
            image.dispose();
          }
        }
      }
    } finally {
      if (mounted) setState(() => _capturing = false);
    }

    var ok = false;
    if (png != null && PlateShare.supported) {
      try {
        ok = await PlateShare.share(
          text: widget.journalOnly ? 'Field Notes from birdsongs.ai' : 'Codex from birdsongs.ai',
          from: from,
          png: png,
        );
      } catch (_) {}
    }
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Couldn't share screenshot.")),
      );
    }
  }

  Future<void> _saveScreenshot() async {
    if (_capturing) return;
    Uint8List? png;
    setState(() => _capturing = true);
    try {
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) {
        final shot = _shotKey.currentContext?.findRenderObject();
        if (shot is RenderRepaintBoundary) {
          final ratio = screenshotPixelRatio(shot.size, MediaQuery.devicePixelRatioOf(context));
          final image = await shot.toImage(pixelRatio: ratio);
          try {
            final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
            png = bytes?.buffer.asUint8List();
          } finally {
            image.dispose();
          }
        }
      }
    } finally {
      if (mounted) setState(() => _capturing = false);
    }

    if (!PlateShare.supported || !mounted) return;
    var res = 'failed';
    if (png != null) {
      try {
        res = await PlateShare.saveToPhotos(png: png);
      } catch (_) {}
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(switch (res) {
          'saved' => 'Saved to Photos.',
          'denied' => 'birdsongs.ai may not add to Photos: allow it in Settings.',
          _ => "Couldn't save screenshot.",
        }),
      ),
    );
  }

  Future<void> _openJournalSummary() async {
    final entries = app.journal.activeEntries(app.settings);
    final byUuid = {for (final s in app.store.sessions) s.uuid: s};
    final fallbackLocations = <String, ({double lat, double lon})>{};
    for (final d in app.store.all) {
      final lat = d.lat ?? (d.sessionUuid == null ? null : byUuid[d.sessionUuid!]?.lat);
      final lon = d.lon ?? (d.sessionUuid == null ? null : byUuid[d.sessionUuid!]?.lon);
      if (lat == null || lon == null) continue;
      fallbackLocations[d.sci] = (lat: lat, lon: lon);
    }
    final summary = FieldNoteSummary.fromJournal(
      entries: entries,
      fallbackLocations: fallbackLocations,
      traits: widget.traits,
      sessionCount: app.store.sessions.length,
      displayName: (sci, fallback) => app.curation.commonName(sci, fallback),
    );
    await WalkSummarySheet.show(
      context,
      summary: summary,
      artOf: (sci) => _art[sci],
      loadArt: (sci, common) => widget.lib.plateFor(sci, common, _style),
      onOpenSpecies: (sci) {
        final match = _all.where((s) => s.sci == sci).firstOrNull;
        if (match != null) _openCard(match);
      },
      onOpenMap: widget.onOpenDiscoveredMap,
      onSelectCategory: (tag) {
        setState(() {
          _tagIds
            ..clear()
            ..add(tag.id);
          _filterOpen = false;
        });
      },
    );
  }

  Future<void> _exportFieldNotes(BuildContext ctx) async {
    final entries = app.journal.activeEntries(app.settings)
      ..sort((a, b) => a.firstSeenAt.compareTo(b.firstSeenAt));
    if (entries.isEmpty) {
      _say('No Field Notes species to export yet.');
      return;
    }
    final byUuid = {for (final s in app.store.sessions) s.uuid: s};
    final fallbackLocations = <String, ({double lat, double lon})>{};
    for (final d in app.store.all) {
      final lat = d.lat ?? (d.sessionUuid == null ? null : byUuid[d.sessionUuid!]?.lat);
      final lon = d.lon ?? (d.sessionUuid == null ? null : byUuid[d.sessionUuid!]?.lon);
      if (lat == null || lon == null) continue;
      fallbackLocations.putIfAbsent(d.sci, () => (lat: lat, lon: lon));
    }
    final records = <EcologicalRecord>[];
    final checklist = <ChecklistSpecies>[];
    for (final e in entries) {
      final common = app.curation.commonName(e.sci, e.common);
      final fallback = fallbackLocations[e.sci];
      records.add(EcologicalRecord(
        occurrenceId: 'journal-${e.sci}',
        eventId: e.firstSessionUuid ?? 'field-notes',
        at: e.firstSeenAt,
        sci: e.sci,
        common: common,
        confidence: e.confidence ?? 1.0,
        model: 'Field Notes',
        lat: e.lat ?? fallback?.lat,
        lon: e.lon ?? fallback?.lon,
        samplingProtocol: 'Lifetime species journal',
      ));
      checklist.add(ChecklistSpecies(
        sci: e.sci,
        common: common,
        count: e.count,
        activeMinutes: 0,
      ));
    }
    await EcologicalExportDialog.show(
      ctx,
      records: records,
      locationName: 'Field Notes',
      dateLabel: 'All time',
      start: entries.first.firstSeenAt,
      species: checklist,
      hourlySpecies: null,
      hourlyActiveMinutes: null,
      hourlyCalls: null,
      verifierName: app.settings.verifierName,
    );
  }

  void _resetFilters({bool notify = false}) {
    setState(() {
      _presetCycleIndex = 0;
      _sonographMode = SonographGridMode.off;
      _scope = widget.journalOnly ? _CodexScope.heard : _CodexScope.all;
      _search = '';
      _tagIds.clear();
      _showLabels = widget.journalOnly;
      _sortKey = widget.journalOnly ? 'recent' : 'name';
      _sortAsc = widget.journalOnly ? false : true;
    });
    if (notify) _say('Filter: Reset', seconds: 2);
  }

  void _setScopeById(String id) {
    final next = _CodexScope.byId(id);
    setState(() {
      _scope = next;
      if (next == _CodexScope.likely && app.geo.ready) {
        _sortKey = 'likely';
        _sortAsc = false;
      } else if (next == _CodexScope.heard) {
        _sortKey = 'calls';
        _sortAsc = false;
      } else if (_sortKey == 'likely' && !app.geo.ready) {
        _sortKey = 'name';
        _sortAsc = true;
      }
    });
    if (next == _CodexScope.likely) {
      unawaited(app.geo.ensureToday(stationPlace: widget.stationPlace, stationName: widget.stationName));
    }
  }

  void _toggleTag(String id) {
    setState(() {
      if (!_tagIds.remove(id)) _tagIds.add(id);
    });
  }

  List<CodexSpecies> _visibleSpecies() {
    final geo = app.geo;
    // 1. Scope filter
    Iterable<CodexSpecies> list = switch (_scope) {
      _CodexScope.likely => geo.ready
          ? _all.where((s) => (geo.likelihoodToday(s.sci) ?? 0) >= 0.03)
          : const <CodexSpecies>[],
      _CodexScope.heard => _all.where((s) => s.heard),
      _CodexScope.plates => _all.where((s) => widget.lib.hasCutout(s.sci)),
      _CodexScope.curated => _all.where((s) => app.curation.of(s.sci) != null),
      _CodexScope.all => _all,
    };

    // 2. Multi-select Bird Tag filter
    if (_tagIds.isNotEmpty) {
      list = list.where((s) => speciesMatchesTags(
            tagIds: _tagIds,
            sci: s.sci,
            common: s.common,
            trait: widget.traits.of(s.sci),
            likelihoodToday: geo.likelihoodToday(s.sci),
            heardByMe: s.heard,
            starred: app.settings.isStarred(s.sci),
          ));
    }

    // 3. Per-view search query
    final q = _search.trim().toLowerCase();
    if (q.isNotEmpty) {
      final terms = q.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
      if (terms.isNotEmpty) {
        list = list.where((s) {
          final t = widget.traits.of(s.sci);
          final hay = [
            s.common,
            s.sci,
            t?.family ?? '',
            t?.order ?? '',
            t?.region ?? '',
            artistOfPlate(_art[s.sci]),
          ].join(' ').toLowerCase();
          return terms.every(hay.contains);
        });
      }
    }

    final out = list.toList();
    final dir = _sortAsc ? 1 : -1;

    int cmpOptNum(double? a, double? b, String fa, String fb) {
      if (a == null && b == null) return fa.toLowerCase().compareTo(fb.toLowerCase());
      if (a == null) return 1;
      if (b == null) return -1;
      final c = a.compareTo(b);
      return c != 0 ? c * dir : fa.toLowerCase().compareTo(fb.toLowerCase());
    }

    int cmpOptStr(String? a, String? b, String fa, String fb) {
      final aa = (a ?? '').trim().toLowerCase();
      final bb = (b ?? '').trim().toLowerCase();
      if (aa.isEmpty && bb.isEmpty) return fa.toLowerCase().compareTo(fb.toLowerCase());
      if (aa.isEmpty) return 1;
      if (bb.isEmpty) return -1;
      final c = aa.compareTo(bb);
      return c != 0 ? c * dir : fa.toLowerCase().compareTo(fb.toLowerCase());
    }

    // Lazily warm trait data for only the top visible slice when trait sorting is picked.
    if (const {'family', 'rare', 'weight', 'wingspan', 'region'}.contains(_sortKey) && out.isNotEmpty) {
      final slice = out.take(120).map((s) => s.sci);
      if (_sortKey == 'family') {
        widget.traits.wantGbif(slice);
      } else if (_sortKey == 'rare') {
        widget.traits.wantRarity(slice);
      } else {
        widget.traits.wantWikidata(slice);
      }
    }

    switch (_sortKey) {
      case 'likely':
        out.sort((a, b) => cmpOptNum(
            geo.likelihoodToday(a.sci), geo.likelihoodToday(b.sci), a.common, b.common));
      case 'calls':
        out.sort((a, b) {
          final c = a.heardCount.compareTo(b.heardCount);
          return c != 0 ? c * dir : a.common.toLowerCase().compareTo(b.common.toLowerCase());
        });
      case 'recent':
        out.sort((a, b) {
          final c = (a.lastHeard ?? DateTime(0)).compareTo(b.lastHeard ?? DateTime(0));
          return c != 0 ? c * dir : a.common.toLowerCase().compareTo(b.common.toLowerCase());
        });
      case 'family':
        out.sort((a, b) {
          final ka = widget.traits.of(a.sci)?.taxonomicKey(a.sci) ?? 'zzz|zzz|${a.sci.toLowerCase()}';
          final kb = widget.traits.of(b.sci)?.taxonomicKey(b.sci) ?? 'zzz|zzz|${b.sci.toLowerCase()}';
          return ka.compareTo(kb) * dir;
        });
      case 'rare':
        out.sort((a, b) => cmpOptNum(
            widget.traits.of(a.sci)?.rarityScore, widget.traits.of(b.sci)?.rarityScore, a.common, b.common));
      case 'weight':
        out.sort((a, b) => cmpOptNum(
            widget.traits.of(a.sci)?.massGrams, widget.traits.of(b.sci)?.massGrams, a.common, b.common));
      case 'wingspan':
        out.sort((a, b) => cmpOptNum(
            widget.traits.of(a.sci)?.wingspanCm, widget.traits.of(b.sci)?.wingspanCm, a.common, b.common));
      case 'region':
        out.sort((a, b) => cmpOptStr(
            widget.traits.of(a.sci)?.region, widget.traits.of(b.sci)?.region, a.common, b.common));
      case 'artist':
        out.sort((a, b) => cmpOptStr(
            artistOfPlate(_art[a.sci]), artistOfPlate(_art[b.sci]), a.common, b.common));
      default: // 'name'
        out.sort((a, b) => a.common.toLowerCase().compareTo(b.common.toLowerCase()) * dir);
    }
    return out;
  }

  void _openCard(CodexSpecies sp) {
    hapticTap();
    final store = app.store;
    final model = app.settings.plateModel;
    final allModel = [
      for (final d in store.forPlate(model))
        if (!app.settings.isIgnoredSpecies(d.common, d.sci)) d
    ];
    final mine = [for (final d in allModel) if (d.sci == sp.sci) d];
    final CardSource source = mine.isNotEmpty
        ? LocalCard(
            BirdFacts.of(sp.sci, sp.common, mine, allModel),
            clipOf: (d) => d.hasClip ? store.clipFileOf(d) : null,
            spectrogramOf: (d) => d.hasClip ? store.spectrogramFileOf(d) : null,
          )
        : (widget.journalOnly
            ? _JournalCard(sp, app.journal.of(sp.sci))
            : _CodexCard(sp));

    final catalogList = [for (final s in _all) (sci: s.sci, common: app.curation.commonName(s.sci, s.common))];
    BirdCard.show(
      context,
      BirdCard(
        lib: widget.lib,
        style: _style,
        source: source,
        art: _art[sp.sci],
        traits: widget.traits,
        geo: app.geo,
        curation: app.curation,
        referenceAudio: ReferenceAudio.forDir(app.dataDir),
        heardByMe: sp.heard,
        isStarred: app.settings.isStarred(sp.sci),
        onToggleStar: () => app.settings.toggleStarred(sp.sci),
        isRecording: () => app.engine.running || app.engine.starting,
        animatePlate: app.settings.nativeAnimatedPlates == 'all',
        speech: app.speech,
        onOpenDetectionSonograph: (rec, palette) {
          final commonName = app.curation.commonName(sp.sci, sp.common);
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
                sci: sp.sci,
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
        },
        stationPlace: widget.stationPlace,
        stationName: widget.stationName,
        onOpenNearby: widget.onOpenSpeciesMap == null
            ? null
            : () {
                widget.onOpenSpeciesMap!(
                  sp.sci,
                  app.curation.commonName(sp.sci, sp.common),
                  nearby: true,
                  season: RangeSeason.seasonal,
                  catalog: catalogList,
                );
              },
        onOpenFullMap: widget.onOpenSpeciesMap == null
            ? null
            : (season) {
                widget.onOpenSpeciesMap!(
                  sp.sci,
                  app.curation.commonName(sp.sci, sp.common),
                  nearby: false,
                  season: season,
                  catalog: catalogList,
                );
              },
        onSelectTag: (tag) {
          if (!mounted) return;
          setState(() {
            if (widget.journalOnly) {
              if (tag.id != 'heard') _tagIds.add(tag.id);
            } else if (tag.id == 'likely') {
              _scope = _CodexScope.likely;
            } else if (tag.id == 'heard') {
              _scope = _CodexScope.heard;
            } else {
              _tagIds.add(tag.id);
            }
          });
        },
        onChosen: (art) {
          if (mounted) setState(() => _art[sp.sci] = art);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pad = MediaQuery.paddingOf(context);
    final cornerTop = pad.top > 24 ? 18.0 : 10.0;
    final cornerLeft = pad.left > 16 ? math.max(14.0, pad.left - 10.0) : 12.0;
    final cornerRight = pad.right > 16 ? math.max(14.0, pad.right - 10.0) : 12.0;

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_filterOpen) {
            setState(() => _filterOpen = false);
          } else {
            Navigator.of(context).maybePop();
          }
        },
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: paper,
          body: PaperBackground(
            child: ListenableBuilder(
              listenable: Listenable.merge([
                app.geo,
                app.models,
                widget.traits,
                app.curation,
                app.journal,
                app.store,
                app.settings,
              ]),
              builder: (context, _) {
                if (widget.journalOnly && !_loading) {
                  _all = _journalSpeciesList();
                }
                final items = _visibleSpecies();
                final filterSig = '${_scope.id}|${_tagIds.toList()..sort()}|$_search|$_sortKey|$_sortAsc';
                final title = widget.journalOnly ? 'Field Notes' : 'Codex';
                final hasActivePills = _search.trim().isNotEmpty ||
                    _tagIds.isNotEmpty ||
                    (_showLabels != widget.journalOnly) ||
                    (!widget.journalOnly && _scope != _CodexScope.all);
                final showTitle =
                    !_filterOpen && (widget.journalOnly || !hasActivePills || MediaQuery.sizeOf(context).width >= 640);
                final titleTop = pad.top > 24 ? pad.top + 4.0 : cornerTop;
                final canvasTopPad = math.max(54.0, titleTop + 44.0);
                return Stack(
                  children: [
                    // Screenshot region: plate canvas + centred title/heart + top-left branding
                    Positioned.fill(
                      child: RepaintBoundary(
                        key: _shotKey,
                        child: PaperBackground(
                          child: Stack(
                            children: [
                              Positioned(
                                top: canvasTopPad,
                                left: 0,
                                right: 0,
                                bottom: 0,
                                child: ClipRect(
                                  child: _loading
                                      ? Center(
                                          child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              const SizedBox.square(
                                                  dimension: 22,
                                                  child: CircularProgressIndicator(strokeWidth: 2, color: ink)),
                                              const SizedBox(height: 12),
                                              Text(
                                                widget.journalOnly ? 'Opening Field Notes…' : 'Opening the Codex…',
                                                style: const TextStyle(
                                                    fontFamily: serif,
                                                    fontStyle: FontStyle.italic,
                                                    fontSize: 16,
                                                    color: sepia),
                                              ),
                                            ],
                                          ),
                                        )
                                      : (_scope == _CodexScope.likely && !app.geo.ready)
                                          ? _geoPrompt()
                                          : items.isEmpty
                                              ? _emptyState()
                                              : _sonographMode != SonographGridMode.off
                                                  ? SonographSpeciesGrid(
                                                      items: [
                                                        for (final sp in items)
                                                          SonographGridItem(sci: sp.sci, common: sp.common),
                                                      ],
                                                      referenceAudio: ReferenceAudio.forDir(app.dataDir),
                                                      curation: app.curation,
                                                      artOf: (sci) => _art[sci],
                                                      loadArt: (sci, common) => widget.lib.plateFor(sci, common, _style),
                                                      showLabels: _showLabels,
                                                      darkBackground: _sonographMode.palette?.isDark ?? true,
                                                      palette: _sonographMode.palette,
                                                      topPadding: 8,
                                                      bottomPadding: 56,
                                                      onTapItem: (it) {
                                                        final match = items.where((s) => s.sci == it.sci).firstOrNull;
                                                        if (match != null) _openCard(match);
                                                      },
                                                    )
                                                  : _ZoomableCodexCanvas(
                                                      key: _canvasKey,
                                                      items: items,
                                                      filterSignature: filterSig,
                                                      art: _art,
                                                      showLabels: _showLabels,
                                                      showLikelihood: _scope == _CodexScope.likely,
                                                      showHeardBadge: !widget.journalOnly,
                                                      animatePlates: app.settings.nativeAnimatedPlates == 'all',
                                                      initialFitAll: widget.journalOnly,
                                                      topPadding: 8,
                                                      likelihoodOf: app.geo.likelihoodToday,
                                                      onViewportChanged: _syncViewport,
                                                      onOpenCard: _openCard,
                                                    ),
                                ),
                              ),
                              if (showTitle)
                                Positioned(
                                  top: titleTop,
                                  left: 0,
                                  right: 0,
                                  height: 38,
                                  child: Center(
                                    child: GestureDetector(
                                      behavior: HitTestBehavior.opaque,
                                      onTap: widget.journalOnly ? _openJournalSummary : null,
                                      child: Padding(
                                        padding:
                                            EdgeInsets.symmetric(horizontal: titleTop >= cornerTop + 36 ? 24 : 92),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            AdaptiveContrast(
                                              child: Text(
                                                title,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontFamily: caps,
                                                  fontSize: 19,
                                                  letterSpacing: 1.4,
                                                  color: adaptiveInkSource,
                                                ),
                                              ),
                                            ),
                                            if (!_loading) ...[
                                              const SizedBox(width: 10),
                                              const Icon(Symbols.favorite, fill: 1.0, size: 17, color: heartRed),
                                              const SizedBox(width: 4),
                                              AdaptiveContrast(
                                                child: Text(
                                                  formatCompactCount(items.length),
                                                  style: const TextStyle(
                                                    fontFamily: caps,
                                                    fontSize: 14.5,
                                                    letterSpacing: 0.4,
                                                    color: adaptiveInkSource,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              if (_capturing)
                                Positioned(
                                  left: cornerLeft + 4,
                                  top: cornerTop + 8,
                                  child: const Text(
                                    'BIRDSONGS.AI',
                                    style: TextStyle(
                                      fontFamily: caps,
                                      fontSize: 13.5,
                                      letterSpacing: 1.8,
                                      color: ink,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    // Top-right fit-to-screen, optional dev tools, and close controls
                    if (!_capturing)
                      Positioned(
                        top: cornerTop,
                        right: cornerRight,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (kDevTools && widget.lib.diagnostics.isNotEmpty)
                              IconButton(
                                constraints: const BoxConstraints.tightFor(width: 34, height: 36),
                                padding: EdgeInsets.zero,
                                iconSize: 19,
                                tooltip: 'Plate lookup diagnostics (${widget.lib.diagnostics.length})',
                                icon: const AdaptiveContrast(
                                  child: Icon(Symbols.receipt_long, color: adaptiveInkSource),
                                ),
                                onPressed: () {
                                  hapticTap();
                                  _showDiagnosticsDialog();
                                },
                              ),
                            if (kDevTools && app.curation.curatedCount > 0)
                              Builder(
                                builder: (bc) => IconButton(
                                  constraints: const BoxConstraints.tightFor(width: 34, height: 36),
                                  padding: EdgeInsets.zero,
                                  iconSize: 19,
                                  tooltip: 'Export curation ledger (${app.curation.curatedCount} curated)',
                                  icon: const AdaptiveContrast(
                                    child: Icon(Symbols.ios_share, color: adaptiveInkSource),
                                  ),
                                  onPressed: () async {
                                    hapticTap();
                                    final json = app.curation.exportJson();
                                    var shared = false;
                                    if (PlateShare.supported) {
                                      final box = bc.findRenderObject() as RenderBox?;
                                      final from = box == null ? null : box.localToGlobal(Offset.zero) & box.size;
                                      try {
                                        shared = await PlateShare.shareText(json, from: from);
                                      } catch (_) {}
                                    }
                                    if (!shared) {
                                      await Clipboard.setData(ClipboardData(text: json));
                                      if (bc.mounted) {
                                        ScaffoldMessenger.of(bc).showSnackBar(
                                          SnackBar(
                                            content: Text(
                                                'Copied curation JSON (${app.curation.curatedCount} species) to clipboard.'),
                                          ),
                                        );
                                      }
                                    }
                                  },
                                ),
                              ),
                            IconButton(
                              constraints: const BoxConstraints.tightFor(width: 36, height: 38),
                              padding: EdgeInsets.zero,
                              iconSize: 20,
                              tooltip: 'Fit all to screen',
                              icon: const AdaptiveContrast(
                                child: Icon(Symbols.fit_screen, color: adaptiveInkSource),
                              ),
                              onPressed: () {
                                hapticTap();
                                _canvasKey.currentState?.fitAllToScreen();
                              },
                            ),
                            IconButton(
                              constraints: const BoxConstraints.tightFor(width: 38, height: 38),
                              padding: EdgeInsets.zero,
                              iconSize: 22,
                              tooltip: widget.journalOnly ? 'Close Field Notes' : 'Close Codex',
                              icon: const AdaptiveContrast(
                                child: Icon(Symbols.close, color: adaptiveInkSource),
                              ),
                              onPressed: () {
                                hapticTap();
                                Navigator.of(context).pop();
                              },
                            ),
                          ],
                        ),
                      ),
                    // Top-left unified Index-style controls: Filters (far left), Quick-cycle presets, Sonograph mode, Reset
                    if (!_capturing)
                      Positioned(
                        left: cornerLeft,
                        top: cornerTop,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            AdaptiveContrast(
                              child: IconButton(
                                constraints: const BoxConstraints.tightFor(width: 34, height: 36),
                                padding: EdgeInsets.zero,
                                iconSize: 20,
                                tooltip: _filterOpen ? 'Hide filters' : 'Filters',
                                icon: Icon(
                                  _filterOpen ? Symbols.close : Symbols.filter_list,
                                  color: adaptiveInkSource,
                                ),
                                onPressed: () {
                                  hapticTap();
                                  setState(() => _filterOpen = !_filterOpen);
                                },
                              ),
                            ),
                            AdaptiveContrast(
                              child: IconButton(
                                constraints: const BoxConstraints.tightFor(width: 32, height: 36),
                                padding: EdgeInsets.zero,
                                iconSize: 19,
                                tooltip: 'Cycle preset filters',
                                icon: const Icon(Symbols.lens_blur, color: adaptiveInkSource),
                                onPressed: () {
                                  hapticTap();
                                  _cyclePreset();
                                },
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.only(left: 2),
                              child: SonographModeButton(
                                mode: _sonographMode,
                                adaptive: true,
                                onTap: () {
                                  final next = _sonographMode.next;
                                  setState(() {
                                    _sonographMode = next;
                                    if (next != SonographGridMode.off) _showLabels = true;
                                  });
                                  _say(next.notificationLabel, seconds: 2);
                                },
                              ),
                            ),
                            if (!_isDefaultFilter)
                              AdaptiveContrast(
                                child: IconButton(
                                  constraints: const BoxConstraints.tightFor(width: 32, height: 36),
                                  padding: EdgeInsets.zero,
                                  iconSize: 19,
                                  tooltip: 'Reset filters & sort',
                                  icon: const Icon(Symbols.refresh, color: adaptiveInkSource),
                                  onPressed: () {
                                    hapticTap();
                                    _resetFilters(notify: true);
                                  },
                                ),
                              ),
                          ],
                        ),
                      ),
                    // Bottom-right Share / Save / Export menu
                    if (!_capturing && (PlateShare.supported || widget.journalOnly || widget.onExport != null))
                      Positioned(
                        right: cornerRight,
                        bottom: pad.bottom > 0 ? 18.0 : 12.0,
                        child: AdaptiveContrast(
                          child: Builder(
                            builder: (bc) => IconButton(
                              key: _shareBtnKey,
                              constraints: const BoxConstraints.tightFor(width: 38, height: 38),
                              padding: EdgeInsets.zero,
                              iconSize: 20,
                              tooltip: PlateShare.supported ? 'Share' : 'Export data',
                              icon: Icon(
                                PlateShare.supported ? Symbols.ios_share : Symbols.download,
                                color: adaptiveInkSource,
                              ),
                              onPressed: () async {
                                hapticTap();
                                final picked = await showModernMenu<String>(
                                  anchorContext: bc,
                                  minWidth: 184,
                                  items: [
                                    if (PlateShare.supported) ...const [
                                      ModernMenuItem(value: 'share', icon: Symbols.ios_share, label: 'Share'),
                                      ModernMenuItem(value: 'save', icon: Symbols.photo_library, label: 'Save to Photos'),
                                    ],
                                    if (widget.journalOnly || widget.onExport != null)
                                      const ModernMenuItem(value: 'export', icon: Symbols.download, label: 'Export data'),
                                  ],
                                );
                                if (picked == 'share') unawaited(_shareScreenshot());
                                if (picked == 'save') unawaited(_saveScreenshot());
                                if (picked == 'export' && bc.mounted) {
                                  if (widget.journalOnly) {
                                    unawaited(_exportFieldNotes(bc));
                                  } else if (widget.onExport != null) {
                                    unawaited(widget.onExport!(bc));
                                  }
                                }
                              },
                            ),
                          ),
                        ),
                      ),
                    // Centred frosted Filters modal matching Home & Finds
                    if (_filterOpen) ...[
                      Positioned.fill(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => setState(() => _filterOpen = false),
                          child: const ColoredBox(color: Color(0x3D2A241C)),
                        ),
                      ),
                      Center(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: 460,
                              maxHeight: MediaQuery.sizeOf(context).height * 0.86,
                            ),
                            child: SingleChildScrollView(
                              child: SpeciesSortBar(
                                open: true,
                                modal: true,
                                modalTitle: 'Filters',
                                showTrigger: false,
                                countBy: 'calls',
                                sortKey: _sortKey,
                                ascending: _sortAsc,
                                showLabels: _showLabels,
                                onToggleLabels: () => setState(() => _showLabels = !_showLabels),
                                searchQuery: _search,
                                onSearchChanged: (v) => setState(() => _search = v),
                                scopeOptions: widget.journalOnly ? const [] : _codexScopeOptions,
                                selectedScope: _scope.id,
                                onSelectScope: _setScopeById,
                                availableTags: widget.journalOnly
                                    ? [
                                        for (final t in allBirdTags)
                                          if (t.id != 'heard') t,
                                      ]
                                    : allBirdTags,
                                selectedTagIds: _tagIds,
                                onToggleTag: _toggleTag,
                                showLikely: app.geo.ready,
                                onReset: () => _resetFilters(notify: true),
                                onToggleOpen: () => setState(() => _filterOpen = false),
                                onClose: () => setState(() => _filterOpen = false),
                                onSelect: (key) {
                                  final opt = speciesSortOptions.firstWhere(
                                    (o) => o.key == key,
                                    orElse: () => speciesSortOptions.first,
                                  );
                                  setState(() {
                                    _sortKey = opt.key;
                                    _sortAsc = opt.defaultAsc;
                                    _filterOpen = false;
                                  });
                                },
                                onFlipDirection: () => setState(() => _sortAsc = !_sortAsc),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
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
                              ),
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
    );
  }

  Future<void> _showDiagnosticsDialog() async {
    final logs = widget.lib.diagnostics;
    final counts = <String, int>{};
    for (final d in logs) {
      counts[d.outcome] = (counts[d.outcome] ?? 0) + 1;
    }
    final failures = logs
        .where((d) => const {'commons_empty', 'http_429', 'rejected', 'error'}.contains(d.outcome))
        .toList();
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: paper,
        title: const Text('Plate lookup diagnostics'),
        content: SizedBox(
          width: 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final e in counts.entries)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: paperDeep.withValues(alpha: 0.6),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        '${e.key}: ${e.value}',
                        style: const TextStyle(fontSize: 12, color: ink),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                failures.isEmpty
                    ? 'No missing plates or network errors recorded this session.'
                    : 'Recent missing / rate-limited plates (${failures.length}):',
                style: const TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 13.5, color: sepia),
              ),
              if (failures.isNotEmpty) ...[
                const SizedBox(height: 8),
                Container(
                  constraints: const BoxConstraints(maxHeight: 240),
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: paperDeep.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: failures.length,
                    itemBuilder: (_, idx) {
                      final d = failures[idx];
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Text(
                          '[${d.outcome}] ${d.sci}${d.detail.isEmpty ? '' : ' — ${d.detail}'}',
                          style: const TextStyle(fontFamily: 'Menlo', fontSize: 11, color: ink),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          if (logs.isNotEmpty)
            TextButton(
              onPressed: () async {
                final text = [
                  for (final d in logs)
                    '${d.at.toIso8601String()} [${d.outcome}] ${d.sci}${d.detail.isEmpty ? '' : ' — ${d.detail}'}',
                ].join('\n');
                await Clipboard.setData(ClipboardData(text: text));
                if (c.mounted) {
                  ScaffoldMessenger.of(c).showSnackBar(
                    const SnackBar(content: Text('Copied plate diagnostics to clipboard.')),
                  );
                }
              },
              child: const Text('Copy log'),
            ),
          TextButton(
            onPressed: () => Navigator.of(c).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Widget _geoPrompt() {
    final geo = app.geo;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Symbols.visibility, size: 32, color: ink),
              const SizedBox(height: 12),
              Text(
                !geo.installed
                    ? 'Download the 7 MB location model to see which birds are likely near you today.'
                    : geo.loading
                        ? 'Working out which birds are likely in your area today…'
                        : 'Set a location in Settings or record a walk with GPS to see today\'s local birds.',
                textAlign: TextAlign.center,
                style: const TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 16, color: sepia),
              ),
              const SizedBox(height: 14),
              if (!geo.installed && !geo.downloading)
                FilledButton.icon(
                  onPressed: () => geo.installModel(),
                  icon: const Icon(Symbols.download, size: 18),
                  label: const Text('Download location model (7 MB)'),
                )
              else if (geo.downloading)
                SizedBox(
                  width: 200,
                  child: LinearProgressIndicator(value: geo.downloadProgress),
                ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: () => _setScopeById(_CodexScope.all.id),
                child: const Text('Show all species instead'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _emptyState() {
    final emptyJournal = widget.journalOnly && _search.isEmpty && _tagIds.isEmpty;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              emptyJournal
                  ? 'No species in Field Notes yet.\nRecord a walk to log your first bird.'
                  : (_scope == _CodexScope.heard && _search.isEmpty && _tagIds.isEmpty
                      ? 'No species heard yet. Record a walk to build your life list.'
                      : 'No species match the active filters.'),
              textAlign: TextAlign.center,
              style: const TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 16, color: sepia),
            ),
            if (!emptyJournal &&
                (_search.isNotEmpty || _tagIds.isNotEmpty || (!widget.journalOnly && _scope != _CodexScope.all))) ...[
              const SizedBox(height: 10),
              TextButton(onPressed: _resetFilters, child: const Text('Reset filters')),
            ],
          ],
        ),
      ),
    );
  }
}

/// True 2D virtualized zoom-and-pan museum canvas for the Codex.
///
/// Mirrors the *No pecking order* interaction model across 10,000+ birds at
/// 60 fps:
/// - Smooth two-finger pinch & macOS trackpad pinch anchored at focal point
/// - 1-finger drag / mouse drag / scroll-wheel & 2-finger trackpad panning
///   with kinetic momentum
/// - Deep zoom-out (up to 24 columns on desktop / 12 columns on mobile, or all
///   birds on one screen for smaller filtered sets)
/// - Deep optical zoom-in right into a single bird's native full-res PNG
/// - Double-tap to zoom in or reset
class _ZoomableCodexCanvas extends StatefulWidget {
  const _ZoomableCodexCanvas({
    super.key,
    required this.items,
    required this.filterSignature,
    required this.art,
    required this.showLabels,
    required this.showLikelihood,
    this.showHeardBadge = true,
    this.animatePlates = false,
    this.initialFitAll = false,
    this.topPadding = 54.0,
    required this.likelihoodOf,
    required this.onViewportChanged,
    required this.onOpenCard,
  });

  final List<CodexSpecies> items;
  final String filterSignature;
  final Map<String, PlateArt?> art;
  final bool showLabels;
  final bool showLikelihood;
  final bool showHeardBadge;
  final bool animatePlates;
  final bool initialFitAll;
  final double topPadding;
  final double? Function(String sci) likelihoodOf;
  final void Function(String key, List<CodexSpecies> visible, List<CodexSpecies> prefetch) onViewportChanged;
  final ValueChanged<CodexSpecies> onOpenCard;

  @override
  State<_ZoomableCodexCanvas> createState() => _ZoomableCodexCanvasState();
}

class _ZoomableCodexCanvasState extends State<_ZoomableCodexCanvas> with SingleTickerProviderStateMixin {
  static const double _cellW = 128.0;
  static const double _cellH = 144.0;
  static const double _padH = 12.0;
  static const double _padBottom = 24.0;

  double get _padTop => widget.topPadding;

  double _scale = 1.0;
  Offset _pan = Offset.zero;
  bool _initialized = false;
  Size _view = Size.zero;
  int _sheetCols = 8;

  // Gesture state
  double _startScale = 1.0;
  Offset _startPan = Offset.zero;
  Offset _startFocal = Offset.zero;
  Offset _lastTapPos = Offset.zero;

  // Kinetic deceleration after pan flick
  late final Ticker _ticker;
  Offset _velocity = Offset.zero;
  Duration _lastTick = Duration.zero;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
  }

  @override
  void didUpdateWidget(_ZoomableCodexCanvas old) {
    super.didUpdateWidget(old);
    if (old.filterSignature != widget.filterSignature || old.items.length != widget.items.length) {
      _stopMomentum();
      _initialized = false;
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  void _stopMomentum() {
    if (_ticker.isActive) _ticker.stop();
    _velocity = Offset.zero;
  }

  void _onTick(Duration elapsed) {
    final dt = _lastTick == Duration.zero
        ? 0.016
        : ((elapsed - _lastTick).inMicroseconds / 1e6).clamp(0.001, 0.05);
    _lastTick = elapsed;
    if (_velocity.distance < 18) {
      _stopMomentum();
      return;
    }
    final next = _clampPan(_pan + _velocity * dt, _scale, _view);
    final decay = math.pow(0.06, dt).toDouble(); // crisp natural friction
    setState(() {
      _pan = next;
      _velocity = _velocity * decay;
    });
  }

  int _colsFor(int count, Size view) {
    if (count <= 0) return 1;
    final wide = view.width >= 720;
    final maxCols = wide ? 28 : 14;
    final minCols = wide ? 4 : 3;
    final aspect = view.height > 0 ? (view.width / view.height).clamp(0.5, 2.0) : 1.0;
    final ideal = math.sqrt(count * aspect).ceil();
    return ideal.clamp(minCols, maxCols).clamp(1, count);
  }

  int get _sheetRows => widget.items.isEmpty ? 0 : (widget.items.length + _sheetCols - 1) ~/ _sheetCols;
  double get _sheetW => _sheetCols * _cellW;
  double get _sheetH => _sheetRows * _cellH;

  double _fitAllScaleFor(Size view) {
    final availW = math.max(80.0, view.width - _padH * 2);
    final availH = math.max(80.0, view.height - _padTop - _padBottom);
    return math.min(
      availW / math.max(1.0, _sheetW),
      availH / math.max(1.0, _sheetH),
    ).clamp(0.002, 2.0);
  }

  double _minScaleFor(Size view) {
    final fitAll = _fitAllScaleFor(view);
    final availW = math.max(80.0, view.width - _padH * 2);
    final fitW = availW / math.max(1.0, _sheetW);
    final floorPx = view.width >= 720 ? 28.0 : 22.0;
    final baseMin = math.max(fitAll, math.min(fitW, floorPx / _cellW)).clamp(0.08, 2.0);
    return math.min(baseMin, fitAll);
  }

  /// One-shot static zoom fitting every species on screen while keeping
  /// pinch/scroll/drag exploration available afterwards.
  void fitAllToScreen() {
    if (_view.isEmpty || widget.items.isEmpty) return;
    _stopMomentum();
    final targetScale = _fitAllScaleFor(_view);
    final contentW = _sheetW * targetScale;
    final contentH = _sheetH * targetScale;
    final availH = _view.height - _padTop - _padBottom;
    final rawPan = Offset(
      (_view.width - contentW) / 2,
      contentH <= availH ? _padTop + (availH - contentH) / 2 : _padTop,
    );
    setState(() {
      _scale = targetScale;
      _pan = _clampPan(rawPan, targetScale, _view);
    });
  }

  double _defaultScaleFor(Size view) {
    final minS = _minScaleFor(view);
    final availW = math.max(80.0, view.width - _padH * 2);
    final targetCols = view.width >= 1100 ? 9 : (view.width >= 720 ? 6 : 4);
    final cols = math.min(_sheetCols, targetCols);
    final desired = availW / (cols * _cellW);
    return desired.clamp(minS, _maxScaleFor(view));
  }

  double _maxScaleFor(Size view) {
    // Match No pecking order's deep optical zoom so users can inspect feathers,
    // eyes, and engraving brushwork well past full-screen size at native PNG res.
    final maxSide = math.max(view.width, view.height);
    return math.max(14.0, (maxSide * 3.5) / _cellW);
  }

  Offset _clampPan(Offset raw, double scale, Size view) {
    final contentW = _sheetW * scale;
    final contentH = _sheetH * scale;
    final availW = view.width - _padH * 2;
    final availH = view.height - _padTop - _padBottom;

    double x;
    if (contentW <= availW) {
      x = (view.width - contentW) / 2;
    } else {
      final minX = view.width - _padH - contentW;
      const maxX = _padH;
      x = raw.dx.clamp(minX, maxX);
    }

    double y;
    if (contentH <= availH) {
      y = _padTop + (availH - contentH) / 2;
    } else {
      final minY = view.height - _padBottom - contentH;
      final maxY = _padTop;
      y = raw.dy.clamp(minY, maxY);
    }
    return Offset(x, y);
  }

  void _ensureCamera(Size view) {
    final cols = _colsFor(widget.items.length, view);
    final resized = (_view.width - view.width).abs() > 1 || (_view.height - view.height).abs() > 1;
    if (!_initialized || cols != _sheetCols || resized) {
      _view = view;
      _sheetCols = cols;
      if (!_initialized) {
        _scale = widget.initialFitAll ? _fitAllScaleFor(view) : _defaultScaleFor(view);
        final contentW = _sheetW * _scale;
        final contentH = _sheetH * _scale;
        final availH = view.height - _padTop - _padBottom;
        _pan = _clampPan(
          Offset(
            (view.width - contentW) / 2,
            contentH <= availH ? _padTop + (availH - contentH) / 2 : _padTop,
          ),
          _scale,
          view,
        );
        _initialized = true;
      } else {
        _scale = _scale.clamp(_minScaleFor(view), _maxScaleFor(view));
        _pan = _clampPan(_pan, _scale, view);
      }
    }
  }

  /// Zoom smoothly about [focal] (defaults to viewport centre).
  void zoomBy(double factor, {Offset? focal}) {
    if (_view.isEmpty) return;
    _stopMomentum();
    final minS = _minScaleFor(_view);
    final maxS = _maxScaleFor(_view);
    final nextScale = (_scale * factor).clamp(minS, maxS);
    if ((nextScale - _scale).abs() < 1e-5) return;
    final anchor = focal ?? Offset(_view.width / 2, _view.height / 2);
    final ratio = nextScale / _scale;
    final nextPan = anchor - (anchor - _pan) * ratio;
    setState(() {
      _scale = nextScale;
      _pan = _clampPan(nextPan, nextScale, _view);
    });
  }

  void _handleDoubleTap() {
    if (_view.isEmpty) return;
    _stopMomentum();
    final defS = _defaultScaleFor(_view);
    final minS = _minScaleFor(_view);
    final maxS = _maxScaleFor(_view);
    final anchor = _lastTapPos == Offset.zero ? Offset(_view.width / 2, _view.height / 2) : _lastTapPos;
    double target;
    if (_scale > defS * 1.25) {
      target = defS;
    } else if (_scale < defS * 0.85) {
      target = defS;
    } else {
      target = (_scale * 2.4).clamp(minS, maxS);
    }
    final ratio = target / _scale;
    final nextPan = anchor - (anchor - _pan) * ratio;
    setState(() {
      _scale = target;
      _pan = _clampPan(nextPan, target, _view);
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final view = Size(box.maxWidth, box.maxHeight);
      if (view.isEmpty) return const SizedBox.shrink();
      _ensureCamera(view);

      final stepX = _cellW * _scale;
      final stepY = _cellH * _scale;
      final totalRows = _sheetRows;
      final c0 = ((-_pan.dx) / stepX).floor().clamp(0, math.max(0, _sheetCols - 1)).toInt();
      final c1 = ((view.width - _pan.dx) / stepX).ceil().clamp(0, math.max(0, _sheetCols - 1)).toInt();
      final r0 = ((-_pan.dy) / stepY).floor().clamp(0, math.max(0, totalRows - 1)).toInt();
      final r1 = ((view.height - _pan.dy) / stepY).ceil().clamp(0, math.max(0, totalRows - 1)).toInt();

      // High-res decode tier matches No pecking order: 0.0 decodes full native PNG!
      final double resScale = stepX >= 250 ? 0.0 : (stepX >= 140 ? 2.0 : 1.0);
      final showLabelNow = widget.showLabels && stepX >= 36;
      final padTile = (stepX * 0.045).clamp(1.0, 8.0);

      final visible = <CodexSpecies>[];
      final prefetch = <CodexSpecies>[];
      final children = <Widget>[];
      for (var r = r0; r <= r1; r++) {
        for (var c = c0; c <= c1; c++) {
          final idx = r * _sheetCols + c;
          if (idx >= widget.items.length) continue;
          final sp = widget.items[idx];
          visible.add(sp);
          final left = _pan.dx + c * stepX;
          final top = _pan.dy + r * stepY;
          children.add(Positioned(
            key: ValueKey(sp.sci),
            left: left + padTile,
            top: top + padTile,
            width: math.max(8.0, stepX - padTile * 2),
            height: math.max(8.0, stepY - padTile * 2),
            child: _CodexTile(
              species: sp,
              art: widget.art[sp.sci],
              loaded: widget.art.containsKey(sp.sci),
              width: math.max(8.0, stepX - padTile * 2),
              resolutionScale: resScale,
              showLabel: showLabelNow,
              showHeardBadge: widget.showHeardBadge,
              animate: widget.animatePlates,
              likelihood: widget.showLikelihood ? widget.likelihoodOf(sp.sci) : null,
              onTap: () => widget.onOpenCard(sp),
            ),
          ));
        }
      }

      // 2-row lookahead buffer above and below so scrolling reveals ready plates.
      final pr0 = math.max(0, r0 - 2);
      final pr1 = math.min(math.max(0, totalRows - 1), r1 + 2);
      for (var r = pr0; r <= pr1; r++) {
        if (r >= r0 && r <= r1) continue;
        for (var c = c0; c <= c1; c++) {
          final idx = r * _sheetCols + c;
          if (idx < widget.items.length) prefetch.add(widget.items[idx]);
        }
      }
      final vpKey = '${widget.filterSignature}|$r0-$r1|$c0-$c1';
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onViewportChanged(vpKey, visible, prefetch);
      });

      final minS = _minScaleFor(view);
      final maxS = _maxScaleFor(view);

      // Identical gestures to No pecking order's InteractiveViewer:
      // - Scroll wheel / trackpad pinch zooms smoothly around cursor (deep native PNG detail)
      // - Click-drag / 1-finger drag pans freely in 2D with kinetic momentum
      // - 2-finger pinch zooms smoothly around focal point
      // - Double-tap resets / toggles zoom
      return Listener(
        onPointerSignal: (event) {
          if (event is PointerScaleEvent) {
            zoomBy(event.scale, focal: event.localPosition);
          } else if (event is PointerScrollEvent) {
            _stopMomentum();
            final factor = math.exp(-event.scrollDelta.dy * 0.0045);
            zoomBy(factor, focal: event.localPosition);
          }
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onDoubleTapDown: (d) => _lastTapPos = d.localPosition,
          onDoubleTap: _handleDoubleTap,
          onScaleStart: (d) {
            _stopMomentum();
            _startScale = _scale;
            _startPan = _pan;
            _startFocal = d.localFocalPoint;
          },
          onScaleUpdate: (d) {
            final nextScale = (_startScale * d.scale).clamp(minS, maxS);
            final ratio = nextScale / _startScale;
            final focal = d.localFocalPoint;
            final nextPan = focal - (_startFocal - _startPan) * ratio;
            setState(() {
              _scale = nextScale;
              _pan = _clampPan(nextPan, nextScale, _view);
            });
          },
          onScaleEnd: (d) {
            final v = d.velocity.pixelsPerSecond;
            if (v.distance > 120) {
              _velocity = Offset(v.dx.clamp(-3200, 3200), v.dy.clamp(-3200, 3200));
              _lastTick = Duration.zero;
              if (!_ticker.isActive) _ticker.start();
            }
          },
          child: ClipRect(
            child: Stack(
              fit: StackFit.expand,
              children: children,
            ),
          ),
        ),
      );
    });
  }
}

class _CodexTile extends StatelessWidget {
  const _CodexTile({
    required this.species,
    required this.art,
    required this.loaded,
    required this.width,
    required this.resolutionScale,
    required this.showLabel,
    required this.showHeardBadge,
    this.animate = false,
    required this.likelihood,
    required this.onTap,
  });

  final CodexSpecies species;
  final PlateArt? art;
  final bool loaded;
  final double width;
  final double resolutionScale;
  final bool showLabel;
  final bool showHeardBadge;
  final bool animate;
  final double? likelihood;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final compact = width < 56;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Column(
          children: [
            Expanded(
              child: Stack(
                alignment: Alignment.center,
                children: [
                  if (art != null)
                    PlateImage(
                      art: art!,
                      width: resolutionScale == 0.0 ? 0 : width * resolutionScale,
                      animate: animate,
                    )
                  else
                    Center(
                      child: compact
                          ? Container(
                              width: math.max(8, width * 0.55),
                              height: math.max(8, width * 0.42),
                              decoration: BoxDecoration(
                                color: paperDeep.withValues(alpha: loaded ? 0.55 : 0.30),
                                borderRadius: BorderRadius.circular(12),
                              ),
                            )
                          : Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(
                                color: paperDeep.withValues(alpha: loaded ? 0.45 : 0.25),
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(color: rule.withValues(alpha: 0.55)),
                              ),
                              child: Text(
                                species.common,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontFamily: serif,
                                  fontStyle: FontStyle.italic,
                                  fontSize: (width * 0.11).clamp(9.5, 13.0),
                                  color: loaded ? ink : sepia.withValues(alpha: 0.7),
                                ),
                              ),
                            ),
                    ),
                  if (showHeardBadge && species.heard && !compact)
                    const Positioned(
                      top: 3,
                      right: 3,
                      child: Icon(Symbols.favorite, fill: 1.0, size: 12.5, color: heartRed),
                    ),
                ],
              ),
            ),
            if (showLabel) ...[
              const SizedBox(height: 2),
              Text(
                species.common,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: serif,
                  fontSize: (width * 0.105).clamp(7.5, 14.0),
                  height: 1.15,
                  color: ink,
                ),
              ),
              if (likelihood != null && width >= 88)
                Text(
                  GeoAdvisor.likelihoodLabel(likelihood!),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontFamily: serif,
                    fontStyle: FontStyle.italic,
                    fontSize: 10.5,
                    height: 1.15,
                    color: sepia,
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Card source for Journal entries whose walk recordings aren't loaded locally
/// yet (e.g. synced from another device via iCloud).
class _JournalCard implements CardSource {
  const _JournalCard(this.species, this.entry);

  final CodexSpecies species;
  final JournalEntry? entry;

  @override
  String get sci => species.sci;

  @override
  String get common => species.common;

  @override
  List<(String, String)> get rows => [
        if (entry != null) ('First heard', whenHeard(entry!.firstSeenAt)),
        if (entry?.placeName != null && entry!.placeName!.isNotEmpty) ('Place', entry!.placeName!),
        ('Calls logged', '${entry?.count ?? species.heardCount}'),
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

/// Card source for Codex species that have not been heard locally yet.
class _CodexCard implements CardSource {
  const _CodexCard(this.species);

  final CodexSpecies species;

  @override
  String get sci => species.sci;

  @override
  String get common => species.common;

  @override
  List<(String, String)> get rows => const [('Status', 'Not heard by you yet')];

  @override
  Future<List<(String, String)>> moreRows() async => const [];

  @override
  Future<({List<int> hours, String label})?> hours() async => null;

  @override
  Future<List<({DateTime day, int count})>?> trend() async => null;

  @override
  Future<List<CardRecording>> recordings() async => const [];
}
